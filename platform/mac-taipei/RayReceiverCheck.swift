import Foundation
import Metal
import simd

/// Headless `--selftest-ray-receivers`: builds the receiver TLAS from the production film scene at several film
/// times, traces rays on the GPU and compares every result with a double-precision CPU intersection over the
/// same instance table and index/vertex streams. Geometry only; no lighting, material shading or image output.
private struct CheckRay {
    var originAndLimit: SIMD4<Float>
    var directionAndMask: SIMD4<Float>
}
private struct CheckHit {
    var distance: Float
    var instance: UInt32
    var primitive: UInt32
    var candidateInstance: UInt32
    var u: Float
    var v: Float
    var material: UInt32
    var flags: UInt32
    var meshId: UInt32
    var wx: Float
    var wy: Float
    var wz: Float
}
private struct Expect {
    var label: String
    var ray: CheckRay
    var target: UInt32?       // instance the ray was aimed at
    var targetPrimitive: UInt32?
    var mustNotHit: UInt32?   // instance that the mask or limit must exclude
    var mustNotPrimitive: UInt32? // with mustNotHit: only this triangle is excluded (other triangles of the instance may be nearer)
}

private typealias V3 = SIMD3<Double>

func runReceiverGeometryCheck(renderer: TaipeiRenderer, edition: FilmEdition, times: [Double]) throws {
    let film = try renderer.filmRenderer.receiverCheckRenderer()
    let device = film.device
    guard let queue = device.makeCommandQueue(),
          let function = renderer.pipeline.makeFunction(named: "verifyReceiverRays") else {
        throw PreviewError("The Metal library is missing the receiver ray fixture.")
    }
    let pipeline = try device.makeComputePipelineState(function: function)
    let atlas = try film.makeReceiverAtlas()
    let catalogue = try atlas.diagnosticWait(timeout: 600)   // headless only: the draw path never waits
    let cpu = film.receiverCPU
    let geometryCount = Int(film.receiverGeometryCount)
    var failures: [String] = []
    var totals = (rays: 0, exact: 0, tie: 0, targeted: 0, misses: 0, masks: 0, cutoutHits: 0, walk: 0)

    // Object-space bounds per geometry for CPU culling.
    var boundsCache = [Int: (V3, V3)]()
    func vertex(_ index: UInt32) -> V3 {
        let p = cpu.vertices.advanced(by: Int(index) * 64).assumingMemoryBound(to: Float.self)
        return V3(Double(p[0]), Double(p[1]), Double(p[2]))
    }
    func bounds(_ g: Int) -> (V3, V3) {
        if let known = boundsCache[g] { return known }
        var lo = V3(repeating: .infinity), hi = V3(repeating: -.infinity)
        let first = Int(cpu.firstIndices[g]), n = Int(cpu.geometry[g].index_count)
        for i in first..<(first + n) {
            let p = vertex(cpu.indices[i])
            lo = pointwiseMin(lo, p); hi = pointwiseMax(hi, p)
        }
        boundsCache[g] = (lo, hi)
        return (lo, hi)
    }

    for seconds in times {
        let (view, table) = try film.receiverFrame(filmSeconds: seconds, edition: edition)
        guard let command = queue.makeCommandBuffer() else { throw PreviewError("No command buffer.") }
        let snap = try atlas.encodeScene(catalogue: catalogue, instanceTable: table, count: Int(view.instance_count), command: command)
        let rows = table.contents()
        func world(_ id: UInt32) -> [Double] {
            let p = rows.advanced(by: Int(id) * 112).assumingMemoryBound(to: Float.self)
            return (0..<12).map { Double(p[$0]) }
        }
        func words(_ id: UInt32) -> (mesh: Int, material: UInt32, flags: UInt32) {
            let w = rows.advanced(by: Int(id) * 112 + 96).assumingMemoryBound(to: UInt32.self)
            return (Int(w[0]), w[1], w[3])
        }
        func transform(_ m: [Double], _ p: V3) -> V3 {
            V3(m[0] * p.x + m[1] * p.y + m[2] * p.z + m[3],
               m[4] * p.x + m[5] * p.y + m[6] * p.z + m[7],
               m[8] * p.x + m[9] * p.y + m[10] * p.z + m[11])
        }
        func mask(_ id: UInt32) -> UInt32 { FilmRayReceiverAtlas.rayMask(material: words(id).material) }

        // World-space AABB per included instance.
        struct Box { var id: UInt32; var lo: V3; var hi: V3; var m: [Double]; var mask: UInt32; var g: Int }
        var boxes: [Box] = []
        for id in snap.included {
            let w = words(id), m = world(id), b = bounds(w.mesh)
            var lo = V3(repeating: .infinity), hi = V3(repeating: -.infinity)
            for c in 0..<8 {
                let p = transform(m, V3(c & 1 == 0 ? b.0.x : b.1.x, c & 2 == 0 ? b.0.y : b.1.y, c & 4 == 0 ? b.0.z : b.1.z))
                lo = pointwiseMin(lo, p); hi = pointwiseMax(hi, p)
            }
            boxes.append(Box(id: id, lo: lo, hi: hi, m: m, mask: mask(id), g: w.mesh))
        }

        // CPU nearest hit, with the set of triangles tied within tolerance. Two-sided, minimum distance 1e-5.
        func cpuTrace(_ ray: CheckRay) -> (t: Double, hits: [(UInt32, UInt32)], u: Double, v: Double)? {
            let o = V3(Double(ray.originAndLimit.x), Double(ray.originAndLimit.y), Double(ray.originAndLimit.z))
            let d = V3(Double(ray.directionAndMask.x), Double(ray.directionAndMask.y), Double(ray.directionAndMask.z))
            let tMax = Double(ray.originAndLimit.w), rayMask = UInt32(ray.directionAndMask.w)
            var best = tMax + 1, hits: [(UInt32, UInt32)] = [], bu = 0.0, bv = 0.0
            for box in boxes where box.mask & rayMask != 0 {
                var t0 = 0.0, t1 = min(best, tMax) + 1e-3
                for a in 0..<3 {
                    let inv = 1 / d[a]
                    var n = (box.lo[a] - o[a]) * inv, f = (box.hi[a] - o[a]) * inv
                    if n > f { swap(&n, &f) }
                    if d[a] == 0 { if o[a] < box.lo[a] || o[a] > box.hi[a] { t1 = -1 }; continue }
                    t0 = max(t0, n - 1e-6); t1 = min(t1, f + 1e-6)
                }
                if t0 > t1 { continue }
                let first = Int(cpu.firstIndices[box.g]), n = Int(cpu.geometry[box.g].index_count) / 3
                for tri in 0..<n {
                    let b = first + tri * 3
                    let p0 = transform(box.m, vertex(cpu.indices[b])), p1 = transform(box.m, vertex(cpu.indices[b + 1])),
                        p2 = transform(box.m, vertex(cpu.indices[b + 2]))
                    let e1 = p1 - p0, e2 = p2 - p0
                    let pv = cross(d, e2), det = dot(e1, pv)
                    if abs(det) < 1e-12 { continue }
                    let inv = 1 / det, tv = o - p0
                    let u = dot(tv, pv) * inv
                    if u < 0 || u > 1 { continue }
                    let qv = cross(tv, e1), v = dot(d, qv) * inv
                    if v < 0 || u + v > 1 { continue }
                    let t = dot(e2, qv) * inv
                    if t < 1e-5 || t > tMax { continue }
                    let tol = 1e-4 * (1 + t)
                    if t < best - tol { best = t; hits = [(box.id, UInt32(tri))]; bu = u; bv = v }
                    else if abs(t - best) <= tol { hits.append((box.id, UInt32(tri))); if t < best { best = t; bu = u; bv = v } }
                }
            }
            return hits.isEmpty ? nil : (best, hits, bu, bv)
        }

        // Probe rays. Targets: evenly spaced stable receivers plus the first cutout and the first mask-2 instance.
        var targets: [UInt32] = []
        let stride = max(1, snap.included.count / 24)
        for i in Swift.stride(from: 0, to: snap.included.count, by: stride) { targets.append(snap.included[i]) }
        for c in snap.included.filter({ FilmRayReceiverAtlas.isCutout(material: words($0).material) }).prefix(12) where !targets.contains(c) { targets.append(c) }
        if let g = snap.included.first(where: { mask($0) == 2 }) { targets.append(g) }
        var expects: [Expect] = []
        for id in targets {
            let w = words(id), m = world(id), g = w.mesh
            let n = Int(cpu.geometry[g].index_count) / 3
            let tri = UInt32(n / 2)
            let b = Int(cpu.firstIndices[g]) + Int(tri) * 3
            let p0 = transform(m, vertex(cpu.indices[b])), p1 = transform(m, vertex(cpu.indices[b + 1])),
                p2 = transform(m, vertex(cpu.indices[b + 2]))
            let cross3 = cross(p1 - p0, p2 - p0)
            let area = length(cross3) / 2
            guard area > 1e-9 else { continue }
            let normal = cross3 / (2 * area), centroid = (p0 + p1 + p2) / 3
            let offset = min(2.0, max(0.02, 0.25 * area.squareRoot()))
            let o = centroid + normal * offset, dir = -normal
            func ray(_ mask: UInt32, limit: Double) -> CheckRay {
                let origin4 = SIMD4<Float>(Float(o.x), Float(o.y), Float(o.z), Float(limit))
                let direction4 = SIMD4<Float>(Float(dir.x), Float(dir.y), Float(dir.z), Float(mask))
                return CheckRay(originAndLimit: origin4, directionAndMask: direction4)
            }
            let own = mask(id), other: UInt32 = own == 1 ? 2 : 1
            expects.append(Expect(label: "aim", ray: ray(own, limit: 500), target: id, targetPrimitive: tri, mustNotHit: nil, mustNotPrimitive: nil))
            expects.append(Expect(label: "wrong-mask", ray: ray(other, limit: 500), target: nil, targetPrimitive: nil, mustNotHit: id, mustNotPrimitive: nil))
            expects.append(Expect(label: "short-limit", ray: ray(0xFF, limit: offset * 0.5), target: nil, targetPrimitive: nil, mustNotHit: id, mustNotPrimitive: tri))
        }
        expects.append(Expect(label: "sky-miss", ray: CheckRay(originAndLimit: SIMD4(0, 1.0e6, 0, 1000), directionAndMask: SIMD4(0, 1, 0, 255)),
                              target: nil, targetPrimitive: nil, mustNotHit: nil, mustNotPrimitive: nil))

        guard let rayBuffer = expects.map({ $0.ray }).withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }),
              let hitBuffer = device.makeBuffer(length: expects.count * MemoryLayout<CheckHit>.stride, options: .storageModeShared),
              let encoder = command.makeComputeCommandEncoder() else { throw PreviewError("No ray fixture buffers.") }
        encoder.setComputePipelineState(pipeline)
        encoder.setAccelerationStructure(snap.scene, bufferIndex: 0)
        encoder.setBuffer(rayBuffer, offset: 0, index: 1)
        encoder.setBuffer(hitBuffer, offset: 0, index: 2)
        encoder.setBuffer(table, offset: 0, index: 3)                      // sceneInstances (112 B rows)
        encoder.setBuffer(atlas.firstIndicesBuffer, offset: 0, index: 4)   // meshFirstIndices
        encoder.setBuffer(atlas.indexBuffer, offset: 0, index: 5)          // indices
        encoder.setBuffer(atlas.vertexBuffer, offset: 0, index: 6)         // vertices (64 B)
        var instanceRows = UInt32(view.instance_count)
        encoder.setBytes(&instanceRows, length: MemoryLayout<UInt32>.size, index: 7) // sceneInstances row count
        snap.declareResidency(encoder)
        encoder.dispatchThreads(MTLSize(width: expects.count, height: 1, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: min(expects.count, 32), height: 1, depth: 1))
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else { throw PreviewError("Receiver ray command failed: \(String(describing: command.error))") }

        let hits = hitBuffer.contents().assumingMemoryBound(to: CheckHit.self)
        var frameWalk = 0, frameExact = 0, frameTargeted = 0, frameCutoutHits = 0, frameMisses = 0, frameMasks = 0
        for (i, e) in expects.enumerated() {
            let gpu = hits[i], expected = cpuTrace(e.ray)
            totals.rays += 1
            func fail(_ why: String) { failures.append("t=\(seconds)s ray \(i) \(e.label): \(why)") }
            if gpu.distance < 0 {
                if let x = expected { fail("GPU missed; CPU hit instance \(x.hits[0].0) prim \(x.hits[0].1) at \(x.t)") } else {
                    if e.label == "sky-miss" || e.label == "short-limit" { frameMisses += 1; totals.misses += 1 }
                    if e.label == "wrong-mask" { frameMasks += 1; totals.masks += 1 }
                    frameExact += 1; totals.exact += 1
                }
                continue
            }
            guard let x = expected else { fail("GPU hit instance \(gpu.instance) at \(gpu.distance); CPU missed"); continue }
            // Table cross-check: user ID is a row of the table and the primitive lies in that row's submesh range.
            if !snap.included.contains(gpu.instance) { fail("user ID \(gpu.instance) is not an included table row"); continue }
            let w = words(gpu.instance)
            if w.mesh < 0 || w.mesh >= geometryCount { fail("table row \(gpu.instance) names geometry \(w.mesh) outside 0..<\(geometryCount)"); continue }
            if Int(gpu.primitive) >= Int(cpu.geometry[w.mesh].index_count) / 3 { fail("primitive \(gpu.primitive) outside geometry \(w.mesh)"); continue }
            let isTie = x.hits.contains { $0.0 == gpu.instance && $0.1 == gpu.primitive }
            if !isTie { fail("GPU instance \(gpu.instance) prim \(gpu.primitive) vs CPU \(x.hits[0]) (ties \(x.hits.count))"); continue }
            if x.hits.count > 1 { totals.tie += 1 }
            if abs(Double(gpu.distance) - x.t) > 1e-4 * (1 + x.t) { fail("distance GPU \(gpu.distance) vs CPU \(x.t)"); continue }
            if x.hits.count == 1, abs(Double(gpu.u) - x.u) > 5e-3 || abs(Double(gpu.v) - x.v) > 5e-3 {
                fail("barycentrics GPU (\(gpu.u),\(gpu.v)) vs CPU (\(x.u),\(x.v))"); continue
            }
            // GPU-side table walk: the row fields the kernel read through the 112-byte stride, and the hit point it
            // rebuilt via meshFirstIndices -> indices -> 64-byte vertices -> world rows.
            if gpu.material != w.material || gpu.flags != w.flags || Int(gpu.meshId) != w.mesh {
                fail("GPU table row (mesh \(gpu.meshId), material \(gpu.material), flags \(gpu.flags)) vs CPU (\(w.mesh), \(w.material), \(w.flags))"); continue
            }
            let o = V3(Double(e.ray.originAndLimit.x), Double(e.ray.originAndLimit.y), Double(e.ray.originAndLimit.z))
            let dv = V3(Double(e.ray.directionAndMask.x), Double(e.ray.directionAndMask.y), Double(e.ray.directionAndMask.z))
            let onRay = o + dv * Double(gpu.distance), rebuilt = V3(Double(gpu.wx), Double(gpu.wy), Double(gpu.wz))
            let tb = Int(cpu.firstIndices[w.mesh]) + Int(gpu.primitive) * 3
            let m = world(gpu.instance)
            let a0 = transform(m, vertex(cpu.indices[tb])), a1 = transform(m, vertex(cpu.indices[tb + 1])), a2 = transform(m, vertex(cpu.indices[tb + 2]))
            let bary = a0 * (1 - Double(gpu.u) - Double(gpu.v)) + a1 * Double(gpu.u) + a2 * Double(gpu.v)
            let scale = 1 + max(length(onRay), length(rebuilt)) * 1e-5
            if length(rebuilt - bary) > 2e-4 * scale || length(rebuilt - onRay) > 2e-3 * scale {
                fail("GPU world point \(rebuilt) vs CPU triangle \(bary) vs ray \(onRay)"); continue
            }
            frameWalk += 1; totals.walk += 1
            let isCutout = FilmRayReceiverAtlas.isCutout(material: w.material)
            if isCutout != (gpu.candidateInstance == gpu.instance) { fail("nonopaque candidate flag does not match material \(w.material)") ; continue }
            if isCutout { frameCutoutHits += 1; totals.cutoutHits += 1 }
            if let m = e.mustNotHit, gpu.instance == m, e.mustNotPrimitive == nil || e.mustNotPrimitive == gpu.primitive { fail("mask or limit failed to exclude instance \(m)"); continue }
            if e.label == "aim", e.target == gpu.instance, e.targetPrimitive == gpu.primitive { frameTargeted += 1; totals.targeted += 1 }
            if e.label == "wrong-mask" { frameMasks += 1; totals.masks += 1 }
            frameExact += 1; totals.exact += 1
        }
        let d = snap.declined
        if d.alphaMismatch > 0 {
            var shown = 0
            for id in 0..<snap.tableCount where !snap.included.contains(UInt32(id)) && shown < 3 {
                let w = words(UInt32(id)); shown += 1
                print("  declined row \(id): mesh \(w.mesh) instanceMaterial \(w.material) geometryMaterial \(cpu.geometry[w.mesh].material) flags \(w.flags & 0xFFFF)")
            }
        }
        print(String(format: "t=%.2fs table=%d included=%d declined=%d (deformed %d, rasterOnly %d, facade %d, invalid %d, alphaMismatch %d, nonfinite %d) cutouts=%d mask2=%d blasUsed=%d catalogueBLAS=%d tlas=%dB",
                     seconds, snap.tableCount, snap.included.count, d.total, d.vertexDeformed, d.rasterOnly, 0, d.invalidGeometry,
                     d.alphaMismatch, d.nonfiniteTransform, snap.cutouts, snap.maskTwo, snap.referenced.count, catalogue.builtCount, snap.tlasBytes))
        print("  rays=\(expects.count) agree=\(frameExact) aimedHits=\(frameTargeted)/\(targets.count) misses=\(frameMisses) maskExclusions=\(frameMasks) cutoutCandidateHits=\(frameCutoutHits) gpuTableWalkOK=\(frameWalk)")
    }
    // Decline-path coverage: tables only (no rays), every 10 s of the film.
    var sweepEmpty: [String] = [], sweepDeformed: [String] = [], sweepFrames = 0, sweepIncluded = 0, sweepTable = 0
    for seconds in stride(from: 0.0, through: 350, by: 10) {
        let (view, table): (BooFilmFrameView, MTLBuffer)
        do {
            (view, table) = try film.receiverFrame(filmSeconds: seconds, edition: edition)
        } catch is FilmMeshRenderer.EmptyReceiverFrame {
            sweepEmpty.append("\(Int(seconds))s"); continue  // no instance table (e.g. the orbital insert)
        }
        guard let command = queue.makeCommandBuffer() else { throw PreviewError("No command buffer.") }
        let snap = try atlas.encodeScene(catalogue: catalogue, instanceTable: table, count: Int(view.instance_count), command: command)
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else { throw PreviewError("Sweep TLAS build failed: \(String(describing: command.error))") }
        sweepFrames += 1; sweepIncluded += snap.included.count; sweepTable += snap.tableCount
        if snap.declined.vertexDeformed > 0 { sweepDeformed.append("\(Int(seconds))s:\(snap.declined.vertexDeformed)") }
        if snap.declined.invalidGeometry + snap.declined.alphaMismatch + snap.declined.nonfiniteTransform + snap.declined.sharesDeformedVertex > 0 {
            failures.append("sweep t=\(seconds)s unexpected declines \(snap.declined)")
        }
    }
    print("SWEEP frames=\(sweepFrames) tableRows=\(sweepTable) included=\(sweepIncluded) vertexDeformedDeclined=[\(sweepDeformed.joined(separator: " "))] emptyTables=[\(sweepEmpty.joined(separator: " "))]")
    print("TOTAL rays=\(totals.rays) agree=\(totals.exact) aimedExact=\(totals.targeted) misses=\(totals.misses) maskExclusions=\(totals.masks) cutoutCandidateHits=\(totals.cutoutHits) gpuTableWalkOK=\(totals.walk) ties=\(totals.tie) failures=\(failures.count) builtBLAS=\(catalogue.builtCount) eligible=\(atlas.eligibleCount)/\(atlas.geometryCount) workerSeconds=\(String(format: "%.2f", catalogue.buildSeconds))")
    if !failures.isEmpty {
        for line in failures.prefix(20) { print("FAIL \(line)") }
        throw PreviewError("Receiver geometry check failed (\(failures.count) mismatches).")
    }
    print("Receiver geometry check passed (geometry only; no scene lighting verified).")
}
