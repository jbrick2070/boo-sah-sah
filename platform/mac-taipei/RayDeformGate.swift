import CryptoKit
import Foundation
import Metal
import simd

/// Headless `--selftest-ray-deform <materials.metallib> <conversion.json> [--out dir]`.
///
/// Proves that the opening banner (8 s) and the animated canopy (105 s) are in the opt-in ray scene at their CURRENT
/// pose. Every frame goes through `gateCapture` (the production blit + ray path); nothing here prepares a frame without
/// rendering it, so the CPU scene's deform state and the private live vertex buffer never desynchronize.
///
/// Per cue, immediately after the frame: (1) the live vertex range is read back and compared byte for byte with the
/// patch the renderer blitted; (2) GPU rays aimed at triangles of the rebuilt cloth are compared with a double precision CPU
/// reference built from that patch (instance, primitive, distance, barycentrics, and the world point the GPU rebuilds
/// by walking table -> meshFirstIndices -> indices -> live vertices); (3) the same rays aimed at the REST triangle
/// are shown to differ, so the immutable pose could not pass. Then a nearby pose is rendered, must differ, and a seek back must
/// reproduce the first frame bit for bit (BGRA, graded canvas, distances, HDR and GPU hit records).
private struct WitnessRay { var originAndLimit: SIMD4<Float>; var directionAndMask: SIMD4<Float> }
private struct WitnessHit {
    var distance: Float; var instance: UInt32; var primitive: UInt32; var candidateInstance: UInt32
    var u: Float; var v: Float; var material: UInt32; var flags: UInt32; var meshId: UInt32
    var wx: Float; var wy: Float; var wz: Float
}
private typealias V3 = SIMD3<Double>

private struct Aim {
    var row: UInt32; var tri: UInt32; var ray: WitnessRay
    var restDistance: Double?      // distance the same ray would see against the REST triangle (nil = miss)
}

private struct Witness {
    var rays: [WitnessRay]
    var hits: [WitnessHit]
    var hitDigest: String
    var patchBytesMatchLive: Bool
}

func runRayDeformGate(renderer: TaipeiRenderer, edition: FilmEdition, libraryURL: URL, conversionURL: URL,
                      outDirectory: URL) throws {
    let film = try renderer.filmRenderer.receiverCheckRenderer()
    guard film.rayLighting == nil else { throw PreviewError("Ray lighting must start disabled.") }
    try FileManager.default.createDirectory(at: outDirectory, withIntermediateDirectories: true)
    let device = film.device
    guard let witnessQueue = device.makeCommandQueue(),
          let function = renderer.pipeline.makeFunction(named: "verifyReceiverRays") else {
        throw PreviewError("The Metal library is missing the receiver ray fixture.")
    }
    let witnessPipeline = try device.makeComputePipelineState(function: function)
    let width = 640, height = 360
    var failures: [String] = []
    var receipt: [String: Any] = [:]
    func check(_ ok: Bool, _ message: @autoclosure () -> String) { if !ok { failures.append(message()) } }
    func shaBytes(_ b: [UInt8]) -> String { SHA256.hash(data: b).map { String(format: "%02x", $0) }.joined() }
    func shaWords(_ w: [UInt32]) -> String { w.withUnsafeBytes { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() } }
    func sameAll(_ a: FilmMeshRenderer.GateCapture, _ b: FilmMeshRenderer.GateCapture) -> Bool {
        a.output == b.output && a.canvasClean == b.canvasClean && a.hdr == b.hdr && a.distance == b.distance && a.dofDistance == b.dofDistance
    }
    func capture(_ t: Float) throws -> FilmMeshRenderer.GateCapture {
        let state = renderer.filmRenderer.sceneState(at: t)
        return try film.gateCapture(width: width, height: height, filmSeconds: Float(state.filmSeconds), sceneID: state.id, edition: edition)
    }
    func rayQueries(_ c: FilmMeshRenderer.GateCapture) -> UInt64 {
        FilmRayLighting.Variant.allCases.reduce(0) { $0 + UInt64(c.counters[$1]?[1] ?? 0) + UInt64(c.counters[$1]?[0] ?? 0) }
    }
    func pixelDiff(_ a: [UInt16], _ b: [UInt16]) -> Int {
        var n = 0
        for p in 0..<(a.count / 4) where a[4 * p] != b[4 * p] || a[4 * p + 1] != b[4 * p + 1] || a[4 * p + 2] != b[4 * p + 2] { n += 1 }
        return n
    }
    func nonFinite(_ a: [UInt16]) -> Int { a.reduce(0) { $0 + (Float16(bitPattern: $1).isFinite ? 0 : 1) } }

    // Static (rest) CPU copies; oracles only.
    let cpu = film.receiverCPU
    let geometryCount = Int(film.receiverGeometryCount)
    func restVertex(_ i: UInt32) -> V3 {
        let p = cpu.vertices.advanced(by: Int(i) * 64).assumingMemoryBound(to: Float.self)
        return V3(Double(p[0]), Double(p[1]), Double(p[2]))
    }
    func transform(_ m: [Double], _ p: V3) -> V3 {
        V3(m[0] * p.x + m[1] * p.y + m[2] * p.z + m[3], m[4] * p.x + m[5] * p.y + m[6] * p.z + m[7], m[8] * p.x + m[9] * p.y + m[10] * p.z + m[11])
    }
    /// Möller-Trumbore, two-sided, minimum distance 1e-5 (matches the receiver check and the kernel).
    func intersect(_ o: V3, _ d: V3, _ tMax: Double, _ p0: V3, _ p1: V3, _ p2: V3) -> (t: Double, u: Double, v: Double)? {
        let e1 = p1 - p0, e2 = p2 - p0, pv = cross(d, e2), det = dot(e1, pv)
        if abs(det) < 1e-12 { return nil }
        let inv = 1 / det, tv = o - p0, u = dot(tv, pv) * inv
        if u < 0 || u > 1 { return nil }
        let qv = cross(tv, e1), v = dot(d, qv) * inv
        if v < 0 || u + v > 1 { return nil }
        let t = dot(e2, qv) * inv
        if t < 1e-5 || t > tMax { return nil }
        return (t, u, v)
    }

    // 1. Raster baselines through the default path (ray never enabled), one per cue.
    let cues: [(name: String, t0: Float, t1: Float)] = [("banner", 8.0, 8.5), ("canopy", 105.0, 105.5)]
    var rasterBase: [String: FilmMeshRenderer.GateCapture] = [:]
    for cue in cues {
        let a = try capture(cue.t0), b = try capture(cue.t0)
        check(sameAll(a, b), "\(cue.name): raster baseline is not deterministic")
        check(a.report == nil, "\(cue.name): raster baseline unexpectedly has a ray report")
        rasterBase[cue.name] = a
    }

    // 2. Opt in. Natural not-ready first, then the published catalogue.
    let ray = try film.enableRayLighting(libraryURL: libraryURL, conversionURL: conversionURL)
    ray.captureDeformPatches = true
    let early = try capture(cues[0].t0)
    if early.report?.usedRay == false {
        check(sameAll(early, rasterBase["banner"]!) && rayQueries(early) == 0, "natural not-ready frame is not identical raster with zero queries")
    }
    receipt["naturalNotReadyFrame"] = early.report?.fallbackReason ?? "ray used (worker already finished)"
    let catalogue = try ray.atlas.diagnosticWait(timeout: 600)
    receipt["catalogue"] = ["blas": catalogue.builtCount, "eligibleGeometries": ray.atlas.eligibleCount, "geometries": ray.atlas.geometryCount]

    /// Builds targets from the frame's own patch data, fires them, and verifies against the CPU current-pose reference.
    func witness(label: String, cap: FilmMeshRenderer.GateCapture, reuse: [WitnessRay]?, verify: Bool) throws -> (Witness, [String: Any]) {
        guard let rep = cap.report, rep.usedRay, let snap = ray.lastSnapshot, snap.serial == rep.serial else {
            throw PreviewError("\(label): no ray snapshot for this frame (\(cap.report?.fallbackReason ?? "no report"))")
        }
        // CPU mirror of what the blit wrote: patch data over the rest stream.
        var overlay = [Int: V3]()
        for patch in rep.patchData {
            patch.bytes.withUnsafeBytes { raw in
                let f = raw.baseAddress!.assumingMemoryBound(to: Float.self)
                for v in 0..<patch.vertexCount { overlay[patch.firstVertex + v] = V3(Double(f[v * 16]), Double(f[v * 16 + 1]), Double(f[v * 16 + 2])) }
            }
        }
        func live(_ i: UInt32) -> V3 { overlay[Int(i)] ?? restVertex(i) }
        let table = snap.instanceTable.contents()
        func world(_ id: UInt32) -> [Double] {
            let p = table.advanced(by: Int(id) * 112).assumingMemoryBound(to: Float.self)
            return (0..<12).map { Double(p[$0]) }
        }
        func words(_ id: UInt32) -> (mesh: Int, material: UInt32, flags: UInt32) {
            let w = table.advanced(by: Int(id) * 112 + 96).assumingMemoryBound(to: UInt32.self)
            return (Int(w[0]), w[1], w[3])
        }
        let deformedMeshes = Set(snap.dynamicBLAS.keys)
        func vertexFor(_ mesh: Int) -> (UInt32) -> V3 { deformedMeshes.contains(mesh) ? live : restVertex }

        var aims: [Aim] = []
        var rays: [WitnessRay] = []
        var discriminating = 0, maxRestDelta = 0.0
        if let reuse {
            rays = reuse
        } else {
            let rows = snap.included.filter { deformedMeshes.contains(words($0).mesh) }
            check(!rows.isEmpty, "\(label): no deformed row is in the TLAS")
            let perRow = max(4, 48 / max(rows.count, 1))
            for id in rows {
                let w = words(id), m = world(id), g = w.mesh
                let first = Int(cpu.firstIndices[g]), n = Int(cpu.geometry[g].index_count) / 3
                var candidates: [(tri: Int, shift: Double)] = []
                for tri in 0..<n {
                    let b = first + tri * 3
                    var shift = 0.0
                    for k in 0..<3 { shift = max(shift, length(live(cpu.indices[b + k]) - restVertex(cpu.indices[b + k]))) }
                    candidates.append((tri, shift))
                }
                let moved = candidates.sorted { $0.shift > $1.shift }.prefix(perRow / 2).map { $0.tri }
                let spread = stride(from: 0, to: n, by: max(1, n / (perRow / 2))).prefix(perRow / 2)
                for tri in Set(moved).union(spread).sorted() {
                    let b = first + tri * 3
                    let p0 = transform(m, live(cpu.indices[b])), p1 = transform(m, live(cpu.indices[b + 1])), p2 = transform(m, live(cpu.indices[b + 2]))
                    let c3 = cross(p1 - p0, p2 - p0), area = length(c3) / 2
                    guard area > 1e-9 else { continue }
                    let normal = c3 / (2 * area), centroid = (p0 + p1 + p2) / 3
                    let offset = min(2.0, max(0.02, 0.25 * area.squareRoot()))
                    let o = centroid + normal * offset, dir = -normal
                    let mask = FilmRayReceiverAtlas.rayMask(material: w.material)
                    let ray = WitnessRay(originAndLimit: SIMD4<Float>(Float(o.x), Float(o.y), Float(o.z), 500),
                                         directionAndMask: SIMD4<Float>(Float(dir.x), Float(dir.y), Float(dir.z), Float(mask)))
                    // The same ray against the immutable REST triangle of the same row.
                    let r0 = transform(m, restVertex(cpu.indices[b])), r1 = transform(m, restVertex(cpu.indices[b + 1])), r2 = transform(m, restVertex(cpu.indices[b + 2]))
                    let rest = intersect(o, dir, 500, r0, r1, r2)
                    let live0 = intersect(o, dir, 500, p0, p1, p2)
                    if let l = live0 {
                        if rest == nil || abs(rest!.t - l.t) > 2e-3 * (1 + l.t) { discriminating += 1 }
                        if let r = rest { maxRestDelta = max(maxRestDelta, abs(r.t - l.t)) } else { maxRestDelta = max(maxRestDelta, offset) }
                    }
                    aims.append(Aim(row: id, tri: UInt32(tri), ray: ray, restDistance: rest?.t))
                    rays.append(ray)
                }
            }
            if verify { check(discriminating >= 8, "\(label): only \(discriminating) aimed triangles distinguish the current pose from rest") }
        }

        // One command: byte-compare the live range with the blitted patch, then fire the rays at THIS frame's TLAS.
        let patchTotal = rep.patchData.reduce(0) { $0 + $1.bytes.count }
        guard let rayBuffer = rays.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }),
              let hitBuffer = device.makeBuffer(length: rays.count * MemoryLayout<WitnessHit>.stride, options: .storageModeShared),
              let liveRead = device.makeBuffer(length: max(1, patchTotal), options: .storageModeShared),
              let command = witnessQueue.makeCommandBuffer() else { throw PreviewError("\(label): witness allocation failed") }
        if let blit = command.makeBlitCommandEncoder() {
            var at = 0
            for patch in rep.patchData {
                blit.copy(from: ray.atlas.vertexBuffer, sourceOffset: patch.firstVertex * 64, to: liveRead, destinationOffset: at, size: patch.bytes.count)
                at += patch.bytes.count
            }
            blit.endEncoding()
        }
        guard let enc = command.makeComputeCommandEncoder() else { throw PreviewError("\(label): no compute encoder") }
        enc.setComputePipelineState(witnessPipeline)
        enc.setAccelerationStructure(snap.scene, bufferIndex: 0)
        enc.setBuffer(rayBuffer, offset: 0, index: 1)
        enc.setBuffer(hitBuffer, offset: 0, index: 2)
        enc.setBuffer(snap.instanceTable, offset: 0, index: 3)
        enc.setBuffer(ray.atlas.firstIndicesBuffer, offset: 0, index: 4)
        enc.setBuffer(ray.atlas.indexBuffer, offset: 0, index: 5)
        enc.setBuffer(ray.atlas.vertexBuffer, offset: 0, index: 6)
        var rowCount = UInt32(snap.tableCount)
        enc.setBytes(&rowCount, length: 4, index: 7)
        snap.declareResidency(enc)
        enc.dispatchThreads(MTLSize(width: rays.count, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: min(rays.count, 32), height: 1, depth: 1))
        enc.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else { throw PreviewError("\(label): witness command failed: \(String(describing: command.error))") }
        let hits = Array(UnsafeBufferPointer(start: hitBuffer.contents().assumingMemoryBound(to: WitnessHit.self), count: rays.count))

        var bytesMatch = true
        var at = 0
        for patch in rep.patchData {
            let live = Data(bytes: liveRead.contents().advanced(by: at), count: patch.bytes.count)
            if live != patch.bytes { bytesMatch = false }
            at += patch.bytes.count
        }
        var info: [String: Any] = ["rays": rays.count, "dynamicGeometries": rep.dynamicGeometries, "dynamicRows": rep.dynamicRows,
                                   "patches": rep.patchData.map { ["firstVertex": $0.firstVertex, "vertexCount": $0.vertexCount] },
                                   "livePatchBytesEqualBlittedPatch": bytesMatch]
        if verify {
            check(!rep.patchData.isEmpty, "\(label): no patch was blitted")
            check(bytesMatch, "\(label): live vertex bytes differ from the blitted patch")
            // CPU nearest over every included instance, current pose for deformed rows.
            struct Box { var id: UInt32; var lo: V3; var hi: V3; var m: [Double]; var mask: UInt32; var g: Int }
            var boxes: [Box] = []
            for id in snap.included {
                let w = words(id), m = world(id), vf = vertexFor(w.mesh)
                var lo = V3(repeating: .infinity), hi = V3(repeating: -.infinity)
                let first = Int(cpu.firstIndices[w.mesh])
                for i in first..<(first + Int(cpu.geometry[w.mesh].index_count)) {
                    let p = transform(m, vf(cpu.indices[i]))
                    lo = pointwiseMin(lo, p); hi = pointwiseMax(hi, p)
                }
                boxes.append(Box(id: id, lo: lo, hi: hi, m: m, mask: FilmRayReceiverAtlas.rayMask(material: w.material), g: w.mesh))
            }
            func cpuTrace(_ ray: WitnessRay) -> (t: Double, hits: [(UInt32, UInt32)])? {
                let o = V3(Double(ray.originAndLimit.x), Double(ray.originAndLimit.y), Double(ray.originAndLimit.z))
                let d = V3(Double(ray.directionAndMask.x), Double(ray.directionAndMask.y), Double(ray.directionAndMask.z))
                let tMax = Double(ray.originAndLimit.w), rayMask = UInt32(ray.directionAndMask.w)
                var best = tMax + 1, found: [(UInt32, UInt32)] = []
                for box in boxes where box.mask & rayMask != 0 {
                    var t0 = 0.0, t1 = min(best, tMax) + 1e-3
                    for a in 0..<3 {
                        if d[a] == 0 { if o[a] < box.lo[a] || o[a] > box.hi[a] { t1 = -1 }; continue }
                        let inv = 1 / d[a]
                        var n = (box.lo[a] - o[a]) * inv, f = (box.hi[a] - o[a]) * inv
                        if n > f { swap(&n, &f) }
                        t0 = max(t0, n - 1e-6); t1 = min(t1, f + 1e-6)
                    }
                    if t0 > t1 { continue }
                    let vf = vertexFor(box.g), first = Int(cpu.firstIndices[box.g]), n = Int(cpu.geometry[box.g].index_count) / 3
                    for tri in 0..<n {
                        let b = first + tri * 3
                        guard let h = intersect(o, d, tMax, transform(box.m, vf(cpu.indices[b])), transform(box.m, vf(cpu.indices[b + 1])), transform(box.m, vf(cpu.indices[b + 2]))) else { continue }
                        let tol = 1e-4 * (1 + h.t)
                        if h.t < best - tol { best = h.t; found = [(box.id, UInt32(tri))] }
                        else if abs(h.t - best) <= tol { found.append((box.id, UInt32(tri))); best = min(best, h.t) }
                    }
                }
                return found.isEmpty ? nil : (best, found)
            }
            var agree = 0, targeted = 0, walkOK = 0, mismatchRest = 0
            for (i, aim) in aims.enumerated() {
                let gpu = hits[i], expected = cpuTrace(aim.ray)
                guard let x = expected, gpu.distance >= 0 else {
                    check(expected == nil && gpu.distance < 0, "\(label) ray \(i): GPU \(gpu.distance >= 0 ? "hit" : "miss") vs CPU \(expected == nil ? "miss" : "hit")")
                    continue
                }
                guard x.hits.contains(where: { $0.0 == gpu.instance && $0.1 == gpu.primitive }) else {
                    check(false, "\(label) ray \(i): GPU instance \(gpu.instance) prim \(gpu.primitive) vs CPU \(x.hits[0]) (ties \(x.hits.count))"); continue
                }
                guard abs(Double(gpu.distance) - x.t) <= 1e-4 * (1 + x.t) else { check(false, "\(label) ray \(i): distance GPU \(gpu.distance) vs CPU \(x.t)"); continue }
                let w = words(gpu.instance)
                guard gpu.material == w.material, gpu.flags == w.flags, Int(gpu.meshId) == w.mesh else { check(false, "\(label) ray \(i): GPU table row mismatch"); continue }
                // World point the GPU rebuilt from the LIVE vertex buffer vs the CPU triangle from the blitted patch.
                let tb = Int(cpu.firstIndices[w.mesh]) + Int(gpu.primitive) * 3, vf = vertexFor(w.mesh), m = world(gpu.instance)
                let a0 = transform(m, vf(cpu.indices[tb])), a1 = transform(m, vf(cpu.indices[tb + 1])), a2 = transform(m, vf(cpu.indices[tb + 2]))
                let bary = a0 * (1 - Double(gpu.u) - Double(gpu.v)) + a1 * Double(gpu.u) + a2 * Double(gpu.v)
                let rebuilt = V3(Double(gpu.wx), Double(gpu.wy), Double(gpu.wz))
                let o = V3(Double(aim.ray.originAndLimit.x), Double(aim.ray.originAndLimit.y), Double(aim.ray.originAndLimit.z))
                let dv = V3(Double(aim.ray.directionAndMask.x), Double(aim.ray.directionAndMask.y), Double(aim.ray.directionAndMask.z))
                let onRay = o + dv * Double(gpu.distance)
                let scale = 1 + max(length(onRay), length(rebuilt)) * 1e-5
                guard length(rebuilt - bary) <= 2e-4 * scale, length(rebuilt - onRay) <= 2e-3 * scale else {
                    check(false, "\(label) ray \(i): world point GPU \(rebuilt) vs CPU triangle \(bary) vs ray \(onRay)"); continue
                }
                walkOK += 1; agree += 1
                if gpu.instance == aim.row && gpu.primitive == aim.tri {
                    targeted += 1
                    if let r = aim.restDistance, abs(r - Double(gpu.distance)) <= 2e-3 * (1 + Double(gpu.distance)) { mismatchRest += 1 }
                }
            }
            check(targeted * 2 >= aims.count, "\(label): only \(targeted)/\(aims.count) aimed rays reached their own triangle")
            info["cpuAgree"] = agree; info["aimedTriangleHits"] = targeted; info["gpuTableWalkOK"] = walkOK
            info["aimedTrianglesIndistinguishableFromRest"] = mismatchRest
            info["aimedTrianglesDistinguishingCurrentFromRest"] = discriminating
            info["maxRestVsCurrentDistanceDelta"] = maxRestDelta
            info["aims"] = aims.count
        }
        let digest = shaWords(hits.flatMap { [$0.distance.bitPattern, $0.instance, $0.primitive, $0.u.bitPattern, $0.v.bitPattern, $0.wx.bitPattern, $0.wy.bitPattern, $0.wz.bitPattern] })
        info["hitRecordSHA256"] = digest
        return (Witness(rays: rays, hits: hits, hitDigest: digest, patchBytesMatchLive: bytesMatch), info)
    }

    /// Per-vertex position deltas between two captures' patch sets (same ranges).
    func poseDelta(_ a: [FilmMeshRenderer.GatePatchData], _ b: [FilmMeshRenderer.GatePatchData]) -> (vertices: Int, changed: Int, maxDelta: Double, sameRanges: Bool) {
        // Compare ranges present in both (a frame right after a cue change also carries a rest-restore patch for the
        // previously active surface); at least one range must be shared.
        var pairs: [(FilmMeshRenderer.GatePatchData, FilmMeshRenderer.GatePatchData)] = []
        for pa in a { if let pb = b.first(where: { $0.firstVertex == pa.firstVertex && $0.vertexCount == pa.vertexCount }) { pairs.append((pa, pb)) } }
        guard !pairs.isEmpty else { return (0, 0, 0, false) }
        var total = 0, changed = 0, maxDelta = 0.0
        for (pa, pb) in pairs {
            pa.bytes.withUnsafeBytes { ra in
                pb.bytes.withUnsafeBytes { rb in
                    let fa = ra.baseAddress!.assumingMemoryBound(to: Float.self), fb = rb.baseAddress!.assumingMemoryBound(to: Float.self)
                    for v in 0..<pa.vertexCount {
                        total += 1
                        let d = V3(Double(fa[v * 16] - fb[v * 16]), Double(fa[v * 16 + 1] - fb[v * 16 + 1]), Double(fa[v * 16 + 2] - fb[v * 16 + 2]))
                        let l = length(d)
                        if l > 0 { changed += 1; maxDelta = max(maxDelta, l) }
                    }
                }
            }
        }
        return (total, changed, maxDelta, true)
    }

    /// Vertex span used by a rebuilt dynamic geometry, from the real index stream.
    func vertexSpan(_ g: Int) -> ClosedRange<Int>? {
        let first = Int(cpu.firstIndices[g]), n = Int(cpu.geometry[g].index_count)
        guard n > 0 else { return nil }
        let used = UnsafeBufferPointer(start: cpu.indices + first, count: n)
        guard let lo = used.min(), let hi = used.max() else { return nil }
        return Int(lo)...Int(hi)
    }
    func ownsGeometry(_ p: (firstVertex: Int, vertexCount: Int), _ geoms: [Int]) -> Bool {
        geoms.contains { g in vertexSpan(g).map { p.firstVertex <= $0.lowerBound && $0.upperBound < p.firstVertex + p.vertexCount } ?? false }
    }

    // 3. Per cue: A (first), forced fallback, nearby pose B, stale guard, seek back A'.
    for cue in cues {
        let raster = rasterBase[cue.name]!
        let label = cue.name
        let a = try capture(cue.t0)
        let repA = a.report ?? FilmRayLighting.FrameReport()
        check(repA.usedRay, "\(label): ray frame fell back: \(repA.fallbackReason ?? "no reason")")
        guard repA.usedRay else { continue }
        check(repA.dynamicRows > 0 && !repA.dynamicGeometries.isEmpty, "\(label): no deformed row used a current-pose BLAS")
        check(repA.includedRows + repA.declined.total == repA.tableRows, "\(label): included + declined != table rows")
        let (wa, infoA) = try witness(label: "\(label)@\(cue.t0)", cap: a, reuse: nil, verify: true)
        let patchesA = repA.patchData

        // Ray frame vs raster: same geometry/distance, different lighting.
        let hdrDiff = pixelDiff(a.hdr, raster.hdr), outDiff = zip(a.output, raster.output).reduce(0) { $0 + ($1.0 == $1.1 ? 0 : 1) }
        let distDiff = zip(a.distance, raster.distance).reduce(0) { $0 + ($1.0 == $1.1 ? 0 : 1) }
        let cleanDiff = zip(a.canvasClean, raster.canvasClean).reduce(0) { $0 + ($1.0 == $1.1 ? 0 : 1) }
        check(hdrDiff > 0 && outDiff > 0 && cleanDiff > 0, "\(label): ray output equals raster")
        check(distDiff == 0, "\(label): linear distance differs from raster at \(distDiff) px")
        check(nonFinite(a.hdr) == 0, "\(label): ray HDR has non-finite components")
        check((a.counters[.opaque]?[1] ?? 0) > 0, "\(label): PSRay issued no ray queries")

        // Forced fallback must equal the default raster path bit for bit.
        ray.forceFallback = true
        let forced = try capture(cue.t0)
        ray.forceFallback = false
        check(forced.report?.usedRay == false && sameAll(forced, raster) && rayQueries(forced) == 0, "\(label): forced fallback differs from raster or ran queries")

        // Nearby pose B: the patch and the TLAS must follow it.
        let b = try capture(cue.t1)
        let repB = b.report ?? FilmRayLighting.FrameReport()
        check(repB.usedRay && repB.dynamicRows > 0, "\(label)@\(cue.t1): ray frame did not use current-pose BLAS (\(repB.fallbackReason ?? "ok"))")
        guard repB.usedRay else { continue }
        let (wb, infoB) = try witness(label: "\(label)@\(cue.t1)", cap: b, reuse: nil, verify: true)
        let delta = poseDelta(patchesA, repB.patchData)
        check(delta.sameRanges && delta.changed > 0, "\(label): nearby pose did not change the current vertices (\(delta))")
        // A's rays fired at B's scene: the aimed triangles moved, so the answers must change.
        let (crossWitness, _) = try witness(label: "\(label)@\(cue.t1) with \(cue.t0) rays", cap: b, reuse: wa.rays, verify: false)
        var changedAnswers = 0
        for (x, y) in zip(wa.hits, crossWitness.hits) where x.distance.bitPattern != y.distance.bitPattern || x.instance != y.instance || x.primitive != y.primitive { changedAnswers += 1 }
        check(changedAnswers > 0, "\(label): rays aimed at pose \(cue.t0) answer identically in pose \(cue.t1) (stale pose?)")

        // Seek back: everything must reproduce A bit for bit.
        let a2 = try capture(cue.t0)
        check(sameAll(a2, a), "\(label): seek-back frame differs from the first frame (BGRA/clean/HDR/distance)")
        let (wa2, infoA2) = try witness(label: "\(label)@\(cue.t0) seek-back", cap: a2, reuse: wa.rays, verify: false)
        check(wa2.hitDigest == wa.hitDigest, "\(label): seek-back GPU hit records differ")
        if wa2.hitDigest != wa.hitDigest {
            print("  hits \(wa.hits.count) vs \(wa2.hits.count), rays \(wa.rays.count) vs \(wa2.rays.count)")
            var shown = 0
            for (i, (x, y)) in zip(wa.hits, wa2.hits).enumerated() where shown < 4 && (x.distance.bitPattern != y.distance.bitPattern || x.instance != y.instance || x.primitive != y.primitive || x.u.bitPattern != y.u.bitPattern || x.v.bitPattern != y.v.bitPattern || x.wx.bitPattern != y.wx.bitPattern || x.wy.bitPattern != y.wy.bitPattern || x.wz.bitPattern != y.wz.bitPattern) {
                shown += 1; print("  hit \(i): A d=\(x.distance) inst=\(x.instance) prim=\(x.primitive) u=\(x.u) v=\(x.v) w=(\(x.wx),\(x.wy),\(x.wz)) | A' d=\(y.distance) inst=\(y.instance) prim=\(y.primitive) u=\(y.u) v=\(y.v) w=(\(y.wx),\(y.wy),\(y.wz))")
            }
        }
        // Seek-back patches: every range that rebuilds a dynamic geometry must match exactly with zero vertex deltas;
        // only a range owning no dynamic geometry (the rest-restore for the previous cue) may be unmatched.
        do {
            let patchesA2 = a2.report?.patchData ?? []
            let geoms = repA.dynamicGeometries
            var matchedOwners = 0
            func same(_ x: FilmMeshRenderer.GatePatchData, _ y: FilmMeshRenderer.GatePatchData) -> Bool { x.firstVertex == y.firstVertex && x.vertexCount == y.vertexCount }
            for pa in patchesA {
                if let pb = patchesA2.first(where: { same(pa, $0) }) {
                    check(poseDelta([pa], [pb]).changed == 0, "\(label): seek-back patch \(pa.firstVertex)+\(pa.vertexCount) vertices differ")
                    if ownsGeometry((pa.firstVertex, pa.vertexCount), geoms) { matchedOwners += 1 }
                } else {
                    check(!ownsGeometry((pa.firstVertex, pa.vertexCount), geoms), "\(label): seek-back lacks active range \(pa.firstVertex)+\(pa.vertexCount)")
                }
            }
            for pb in patchesA2 where !patchesA.contains(where: { same($0, pb) }) {
                check(!ownsGeometry((pb.firstVertex, pb.vertexCount), geoms), "\(label): seek-back has extra active range \(pb.firstVertex)+\(pb.vertexCount)")
            }
            check(matchedOwners > 0 && Set(a2.report?.dynamicGeometries ?? []) == Set(geoms), "\(label): seek-back dynamic ranges/geometries differ from the first frame")
        }

        // Stale TLAS guard at this cue.
        if let snap = ray.lastSnapshot {
            ray.snapshotOverride = snap
            let stale = try capture(cue.t0)
            ray.snapshotOverride = nil
            check(stale.report?.usedRay == false && stale.report?.fallbackReason?.hasPrefix("stale TLAS refused") == true && sameAll(stale, raster) && rayQueries(stale) == 0,
                  "\(label): stale TLAS not refused with raster output")
        }

        // Unproven-patch handling, on this cue's real table (encode only; these commands are never committed):
        // missing, dropped, partial, nonfinite and overlapping patches must each decline the affected rows to raster.
        var patchChecks: [String: Any] = [:]
        if let tableSnap = ray.lastSnapshot, tableSnap.dynamicRows > 0 {
            func plan(_ name: String, _ patches: [FilmRayReceiverAtlas.AppliedPatch], expectFewer: Bool) throws {
                guard let cmd = witnessQueue.makeCommandBuffer() else { throw PreviewError("no command buffer") }
                let s = try ray.atlas.encodeScene(catalogue: catalogue, instanceTable: tableSnap.instanceTable, count: tableSnap.tableCount, patches: patches, command: cmd)
                patchChecks[name] = ["dynamicRows": s.dynamicRows, "deformedDeclined": s.declined.vertexDeformed, "tlasRows": s.included.count]
                if expectFewer {
                    check(s.dynamicRows < tableSnap.dynamicRows && s.declined.vertexDeformed >= 1 && s.included.count + s.declined.total == tableSnap.tableCount,
                          "\(label): \(name) patches did not decline deformed rows (dyn \(s.dynamicRows) of \(tableSnap.dynamicRows), declined \(s.declined.vertexDeformed))")
                } else {
                    check(s.dynamicRows == tableSnap.dynamicRows && s.declined.vertexDeformed == 0, "\(label): \(name) patches changed deformed coverage")
                }
            }
            let all = repA.appliedPatches
            // Pick the applied patch that owns a rebuilt dynamic geometry (from the real index metadata) and whose upper half
            // holds used vertices, so the half-length "partial" patch really loses coverage.
            let target = all.firstIndex { p in
                repA.dynamicGeometries.contains { g in
                    vertexSpan(g).map { p.firstVertex <= $0.lowerBound && $0.upperBound < p.firstVertex + p.vertexCount && $0.upperBound >= p.firstVertex + p.vertexCount / 2 } ?? false
                }
            }
            guard let target else { failures.append("\(label): no applied patch owns a dynamic geometry; invalid-patch probe not run"); continue }
            try plan("full", all, expectFewer: false)
            try plan("none", [], expectFewer: true)
            var dropped = all; dropped.remove(at: target)
            try plan("dropped", dropped, expectFewer: true)
            var partial = all; partial[target] = .init(firstVertex: all[target].firstVertex, vertexCount: all[target].vertexCount / 2, finite: true)
            try plan("partial", partial, expectFewer: true)
            var nonfinite = all; nonfinite[target] = .init(firstVertex: all[target].firstVertex, vertexCount: all[target].vertexCount, finite: false)
            try plan("nonfinite", nonfinite, expectFewer: true)
            try plan("overlapping", all + [all[target]], expectFewer: true)
        } else {
            failures.append("\(label): no snapshot with dynamic rows for the patch-decline checks")
        }

        receipt[label] = [
            "declineChecks": patchChecks,
            "cue": cue.t0, "nearbyCue": cue.t1,
            "frame": ["usedRay": repA.usedRay, "tableRows": repA.tableRows, "tlasRows": repA.includedRows, "dynamicRows": repA.dynamicRows,
                      "dynamicGeometries": repA.dynamicGeometries, "declined": ["vertexDeformed": repA.declined.vertexDeformed, "sharesDeformedVertex": repA.declined.sharesDeformedVertex,
                                                                                   "rasterOnly": repA.declined.rasterOnly, "invalid": repA.declined.invalidGeometry],
                      "rasterRetainedBatches": ["opaque": repA.opaqueRasterBatches, "cutout": repA.cutoutRasterBatches],
                      "rayBatches": ["opaque": repA.opaqueRayBatches, "cutout": repA.cutoutRayBatches],
                      "appliedPatches": repA.appliedPatches.map { ["firstVertex": $0.firstVertex, "vertexCount": $0.vertexCount, "finite": $0.finite] }],
            "witnessPose": infoA, "witnessNearbyPose": infoB, "nearbyPoseRaysAtSeekBack": infoA2["hitRecordSHA256"] ?? "",
            "nearbyPoseVsFirst": ["vertices": delta.vertices, "changed": delta.changed, "maxVertexDelta": delta.maxDelta, "firstPoseRaysChangedAnswers": changedAnswers,
                                  "firstPoseHitDigest": wa.hitDigest, "nearbyPoseHitDigest": wb.hitDigest],
            "rayVsRaster": ["hdrDifferingPixels": hdrDiff, "outputBGRADifferingBytes": outDiff, "canvasCleanDifferingWords": cleanDiff, "distanceDifferingPixels": distDiff],
            "determinism": ["seekBackAllAttachmentsIdentical": sameAll(a2, a), "seekBackHitRecordsIdentical": wa2.hitDigest == wa.hitDigest,
                            "rayOutputBGRASHA256": shaBytes(a.output), "seekBackOutputBGRASHA256": shaBytes(a2.output), "rasterOutputBGRASHA256": shaBytes(raster.output),
                            "rayCanvasCleanSHA256": shaWords(a.canvasClean), "nearbyOutputBGRASHA256": shaBytes(b.output)],
            "fallbackIdenticalToRaster": ["forced": sameAll(forced, raster)],
        ] as [String: Any]
        print(String(format: "%@ %.1fs: dynamicRows=%d geoms=%@ tlas=%d/%d rasterRetained opaque=%d cutout=%d | aimed %@/%@ tableWalk=%@ restDistinct=%@ | pose %.1f→%.1f changedVerts=%d/%d maxΔ=%.4f raysChanged=%d | hdrDiffPx=%d distDiff=%d | seek-back identical=%@ hits=%@",
                     label, cue.t0, repA.dynamicRows, "\(repA.dynamicGeometries)", repA.includedRows, repA.tableRows, repA.opaqueRasterBatches, repA.cutoutRasterBatches,
                     "\(infoA["aimedTriangleHits"] ?? "?")", "\(infoA["aims"] ?? "?")", "\(infoA["gpuTableWalkOK"] ?? "?")", "\(infoA["aimedTrianglesDistinguishingCurrentFromRest"] ?? "?")",
                     cue.t0, cue.t1, delta.changed, delta.vertices, delta.maxDelta, changedAnswers, hdrDiff, distDiff,
                     sameAll(a2, a) ? "yes" : "NO", wa2.hitDigest == wa.hitDigest ? "yes" : "NO"))
    }

    receipt["geometryCount"] = geometryCount
    receipt["failures"] = failures
    receipt["scope"] = "Banner at 8 s and canopy at 105 s only: current-pose command-local BLAS from the live vertex buffer, exact geometry/distance/table-walk against a CPU reference built from the blitted patch, BGRA/canvas/distance determinism across a nearby pose and seek-back. Not scene-wide lighting, timing, other deforming cues, or default playback."
    let data = try JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys])
    try data.write(to: outDirectory.appendingPathComponent("ray-deform-gate.json"))
    if !failures.isEmpty {
        for line in failures.prefix(20) { print("FAIL \(line)") }
        throw PreviewError("Ray deform gate failed (\(failures.count) problems).")
    }
    print("Ray deform gate passed (banner 8 s, canopy 105 s; geometry/pose proof at the sampled cues only). Receipt: \(outDirectory.path)/ray-deform-gate.json")
}
