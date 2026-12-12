import CryptoKit
import Foundation
import Metal
import simd

/// Headless `--selftest-ray-city <materials.metallib> <conversion.json> [--seconds t] [--out dir]`.
///
/// Geometry-and-drawing gate for the opt-in offscreen city rows (Windows `selectCity` trace expansion, 256 scene units).
/// At one city cue it proves, on the production tables and the production film pass:
///   1. selection accounting: the ordinary visible selection is unchanged by the expansion (the expanded table with the
///      added rows removed is byte-identical to the original table, and every draw batch maps to the same rows);
///   2. the added rows sit in no primary, glass or depth draw range, and lie outside the camera frustum;
///   3. rows the TLAS contains are hit by real hardware rays (RayReceiver.metal) that agree with a double-precision CPU
///      reference over the production vertex/index/instance data, and the same rays do not find them without the rows;
///   4. rendered frames: raster; expanded ray frame vs unexpanded ray frame (changes recorded, HDR finite, linear distance
///      exact); natural not-ready, forced and stale-refused frames all prepared WITH added rows and equal to raster.
/// Scope: city geometry routing and the listed frames at this cue. No lighting parity, timing or whole-film claim.
private struct CityRay { var originAndLimit: SIMD4<Float>; var directionAndMask: SIMD4<Float> }
private struct CityHit {
    var distance: Float; var instance: UInt32; var primitive: UInt32; var candidateInstance: UInt32
    var u: Float; var v: Float; var material: UInt32; var flags: UInt32; var meshId: UInt32
    var wx: Float; var wy: Float; var wz: Float
}
private typealias CV3 = SIMD3<Double>

func runRayCityGate(renderer: TaipeiRenderer, edition: FilmEdition, libraryURL: URL, conversionURL: URL,
                    seconds: Float, outDirectory: URL) throws {
    let film = try renderer.filmRenderer.receiverCheckRenderer()
    guard film.rayLighting == nil else { throw PreviewError("Ray lighting must start disabled.") }
    try FileManager.default.createDirectory(at: outDirectory, withIntermediateDirectories: true)
    let width = 640, height = 360
    var failures: [String] = []
    var receipt: [String: Any] = [:]
    func check(_ ok: Bool, _ message: @autoclosure () -> String) { if !ok { failures.append(message()) } }
    func diff<T: Equatable>(_ a: [T], _ b: [T]) -> Int { zip(a, b).reduce(0) { $0 + ($1.0 == $1.1 ? 0 : 1) } }
    func pixelDiff(_ a: [UInt16], _ b: [UInt16]) -> Int {
        var n = 0
        for p in 0..<(a.count / 4) where a[4 * p] != b[4 * p] || a[4 * p + 1] != b[4 * p + 1] || a[4 * p + 2] != b[4 * p + 2] { n += 1 }
        return n
    }
    func sameAll(_ a: FilmMeshRenderer.GateCapture, _ b: FilmMeshRenderer.GateCapture) -> Bool {
        a.output == b.output && a.canvasClean == b.canvasClean && a.hdr == b.hdr && a.distance == b.distance && a.dofDistance == b.dofDistance
    }
    func nonFinite(_ a: [UInt16]) -> Int { a.reduce(0) { $0 + (Float16(bitPattern: $1).isFinite ? 0 : 1) } }
    func queries(_ c: FilmMeshRenderer.GateCapture) -> UInt64 {
        FilmRayLighting.Variant.allCases.reduce(0) { $0 + UInt64(c.counters[$1]?[1] ?? 0) + UInt64(c.counters[$1]?[0] ?? 0) }
    }
    func capture() throws -> FilmMeshRenderer.GateCapture {
        let state = renderer.filmRenderer.sceneState(at: seconds)
        return try film.gateCapture(width: width, height: height, filmSeconds: Float(state.filmSeconds), sceneID: state.id, edition: edition)
    }
    guard let queue = film.device.makeCommandQueue(),
          let function = renderer.pipeline.makeFunction(named: "verifyReceiverRays") else {
        throw PreviewError("The Metal library is missing the receiver ray fixture.")
    }
    let pipeline = try film.device.makeComputePipelineState(function: function)
    let cpu = film.receiverCPU

    // ---- 1/2. Selection accounting and draw ranges (tables only; no GPU) ----------------------------------------------
    struct Row: Equatable { var mesh: UInt32, count: UInt32, cutout: Bool, twoSided: Bool, facade: Bool }
    func flatten(_ view: BooFilmFrameView, glass: Bool) -> [Int: Row] {
        var out: [Int: Row] = [:]
        let n = Int(glass ? view.glass_batch_count : view.batch_count)
        guard n > 0, let p = glass ? view.glass_batches : view.batches else { return out }
        for b in UnsafeBufferPointer(start: p, count: n) {
            for r in 0..<Int(b.count) { out[Int(b.first) + r] = Row(mesh: b.mesh_id, count: b.index_count, cutout: b.cutout, twoSided: b.two_sided, facade: b.media_facade) }
        }
        return out
    }
    let (origView, origTable) = try film.receiverFrame(filmSeconds: seconds, edition: edition, width: width, height: height)
    let origRows = Int(origView.instance_count)
    // Fail closed on inconsistent row accounting before any pointer, array or memcmp read below uses it.
    func rangesValid(_ view: BooFilmFrameView, rows: Int, glass: Bool) -> Bool {
        let n = Int(glass ? view.glass_batch_count : view.batch_count)
        if n == 0 { return true }
        guard let p = glass ? view.glass_batches : view.batches else { return false }
        return UnsafeBufferPointer(start: p, count: n).allSatisfy { Int($0.first) + Int($0.count) <= rows }
    }
    // The view's pointers die at the next prepare call, so the original frame is checked and flattened before it.
    guard rangesValid(origView, rows: origRows, glass: false), rangesValid(origView, rows: origRows, glass: true) else {
        throw PreviewError("City gate: an original-frame draw range lies outside its instance table.")
    }
    let origBatches = flatten(origView, glass: false), origGlass = flatten(origView, glass: true)
    let origVisible = Int(origView.city_visible_placement_count), origPlacements = Int(origView.city_placement_count)
    check(origView.ray_only_row_count == 0 && origView.city_ray_only_placement_count == 0, "default frame prepared ray-only rows")
    let (expView, expTable) = try film.receiverFrame(filmSeconds: seconds, edition: edition, width: width, height: height, rayOnly: true)
    let expRows = Int(expView.instance_count)
    guard rangesValid(expView, rows: expRows, glass: false), rangesValid(expView, rows: expRows, glass: true) else {
        throw PreviewError("City gate: an expanded-frame draw range lies outside its instance table.")
    }
    let addedCount = Int(expView.ray_only_row_count)
    guard addedCount > 0, let addedPointer = expView.ray_only_rows, expRows == origRows + addedCount else {
        throw PreviewError("City gate: expanded rows \(expRows) != original \(origRows) + added \(addedCount), or no added row list.")
    }
    let addedChecked = Array(UnsafeBufferPointer(start: addedPointer, count: addedCount))
    guard addedChecked.allSatisfy({ Int($0) < expRows }), Set(addedChecked).count == addedCount, addedChecked == addedChecked.sorted() else {
        throw PreviewError("City gate: added row IDs are not unique ascending table rows within \(expRows).")
    }
    let expBatches = flatten(expView, glass: false), expGlass = flatten(expView, glass: true)
    let added = addedChecked
    let addedSet = Set(added)
    check(!added.isEmpty, "expansion added no offscreen rows at \(seconds)s (choose another cue)")
    check(expRows == origRows + added.count, "expanded rows \(expRows) != original \(origRows) + added \(added.count)")
    check(Int(expView.city_visible_placement_count) == origVisible && Int(expView.city_placement_count) == origPlacements,
          "visible selection changed: \(expView.city_visible_placement_count)/\(expView.city_placement_count) vs \(origVisible)/\(origPlacements)")
    check(added == added.sorted() && added.count == Set(added).count && added.allSatisfy { Int($0) < expRows }, "added row IDs are not unique ascending table rows")
    // Original rows survive in order and byte-for-byte; every draw range maps to the same original rows.
    var shift = [Int](repeating: 0, count: expRows)  // expanded row -> original row (or -1)
    var next = 0
    for r in 0..<expRows { if addedSet.contains(UInt32(r)) { shift[r] = -1 } else { shift[r] = next; next += 1 } }
    let a = origTable.contents().assumingMemoryBound(to: UInt8.self), b = expTable.contents().assumingMemoryBound(to: UInt8.self)
    var identicalRows = 0
    for r in 0..<expRows where shift[r] >= 0 && memcmp(a + shift[r] * 112, b + r * 112, 112) == 0 { identicalRows += 1 }
    check(identicalRows == origRows, "only \(identicalRows)/\(origRows) original rows are byte-identical in the expanded table")
    func mapped(_ m: [Int: Row]) -> [Int: Row] { var o: [Int: Row] = [:]; for (k, v) in m where shift[k] >= 0 { o[shift[k]] = v }; return o }
    check(mapped(expBatches) == origBatches && mapped(expGlass) == origGlass, "draw ranges do not map to the original rows")
    let inDraw = added.filter { expBatches[Int($0)] != nil || expGlass[Int($0)] != nil }.count
    check(inDraw == 0, "\(inDraw) added rows are inside draw ranges")

    // Geometry bounds, world AABB per row.
    func vertex(_ i: UInt32) -> CV3 {
        let p = cpu.vertices.advanced(by: Int(i) * 64).assumingMemoryBound(to: Float.self)
        return CV3(Double(p[0]), Double(p[1]), Double(p[2]))
    }
    var boundsCache = [Int: (CV3, CV3)]()
    func bounds(_ g: Int) -> (CV3, CV3) {
        if let k = boundsCache[g] { return k }
        var lo = CV3(repeating: .infinity), hi = CV3(repeating: -.infinity)
        let first = Int(cpu.firstIndices[g])
        for i in first..<(first + Int(cpu.geometry[g].index_count)) { let p = vertex(cpu.indices[i]); lo = pointwiseMin(lo, p); hi = pointwiseMax(hi, p) }
        boundsCache[g] = (lo, hi)
        return (lo, hi)
    }
    func rowWorld(_ table: MTLBuffer, _ id: Int) -> [Double] {
        let p = table.contents().advanced(by: id * 112).assumingMemoryBound(to: Float.self)
        return (0..<12).map { Double(p[$0]) }
    }
    func rowWords(_ table: MTLBuffer, _ id: Int) -> (mesh: Int, material: UInt32, flags: UInt32) {
        let w = table.contents().advanced(by: id * 112 + 96).assumingMemoryBound(to: UInt32.self)
        return (Int(w[0]), w[1], w[3])
    }
    func xf(_ m: [Double], _ p: CV3) -> CV3 {
        CV3(m[0] * p.x + m[1] * p.y + m[2] * p.z + m[3], m[4] * p.x + m[5] * p.y + m[6] * p.z + m[7], m[8] * p.x + m[9] * p.y + m[10] * p.z + m[11])
    }
    func corners(_ table: MTLBuffer, _ id: Int) -> [CV3] {
        let w = rowWords(table, id), m = rowWorld(table, id), bb = bounds(w.mesh)
        return (0..<8).map { c in xf(m, CV3(c & 1 == 0 ? bb.0.x : bb.1.x, c & 2 == 0 ? bb.0.y : bb.1.y, c & 4 == 0 ? bb.0.z : bb.1.z)) }
    }
    // Camera frustum from the frame's own scene constants. A row is strictly outside when all 8 world-bound corners lie
    // beyond the same plane. (The selector tests a sphere, so this is a consistency measurement; failures need a real excess.)
    let sc = expView.scene_constants
    let eye = CV3(Double(sc.eye.0), Double(sc.eye.1), Double(sc.eye.2)), fwd = CV3(Double(sc.forward.0), Double(sc.forward.1), Double(sc.forward.2))
    let rgt = CV3(Double(sc.right.0), Double(sc.right.1), Double(sc.right.2)), upv = CV3(Double(sc.up.0), Double(sc.up.1), Double(sc.up.2))
    let tanY = tan(Double(sc.fov) * 0.5), tanX = tanY * Double(sc.aspect)
    func outsidePlane(_ pts: [CV3]) -> Bool {
        var near = true, far = true, l = true, r = true, d = true, u = true
        for p in pts {
            let q = p - eye, z = dot(q, fwd), x = dot(q, rgt), y = dot(q, upv)
            near = near && z < 0.1; far = far && z > 3200; l = l && x < -z * tanX; r = r && x > z * tanX; d = d && y < -z * tanY; u = u && y > z * tanY
        }
        return near || far || l || r || d || u
    }
    var strictlyOutside = 0
    for id in added where outsidePlane(corners(expTable, Int(id))) { strictlyOutside += 1 }
    var visibleOutside = 0   // control: ordinary rows should rarely be strictly outside; reported for scale
    for id in 0..<expRows where !addedSet.contains(UInt32(id)) && expBatches[id] != nil && outsidePlane(corners(expTable, id)) { visibleOutside += 1 }
    check(strictlyOutside * 2 >= added.count, "only \(strictlyOutside)/\(added.count) added rows are strictly outside the frustum")
    receipt["selection"] = [
        "cueSeconds": seconds, "cityPlacementsInKit": origPlacements, "visiblePlacementsOriginal": origVisible,
        "visiblePlacementsExpanded": Int(expView.city_visible_placement_count), "rayOnlyPlacements": Int(expView.city_ray_only_placement_count),
        "rowsOriginal": origRows, "rowsExpanded": expRows, "addedRows": added.count, "originalRowsByteIdentical": identicalRows,
        "addedRowsInPrimaryOrGlassDrawRanges": inDraw, "addedRowsStrictlyOutsideFrustum": strictlyOutside,
        "ordinaryDrawnRowsStrictlyOutsideFrustum": visibleOutside, "drawBatchesOriginal": Int(origView.batch_count), "drawBatchesExpanded": Int(expView.batch_count),
        "glassBatchesOriginal": Int(origView.glass_batch_count), "glassBatchesExpanded": Int(expView.glass_batch_count),
    ] as [String: Any]

    // ---- 3/4. Raster baseline, ray enable, natural not-ready ---------------------------------------------------------
    let r1 = try capture()
    check(r1.report == nil, "baseline has a ray report")
    check(nonFinite(r1.hdr) == 0, "raster HDR non-finite")
    let ray = try film.enableRayLighting(libraryURL: libraryURL, conversionURL: conversionURL)
    ray.captureCityRows = true
    let early = try capture()
    var naturalNote = "ray used (worker already finished)"
    if early.report?.usedRay == false {
        naturalNote = early.report?.fallbackReason ?? "fallback"
        check(early.report?.expandedOffscreen == false && early.report?.rayOnlyRowCount == 0 && early.report?.rayOnlyRows.isEmpty == true, "unready frame prepared offscreen rows")
        check(sameAll(early, r1) && queries(early) == 0, "unready frame is not identical raster")
    }
    let catalogue = try ray.atlas.diagnosticWait(timeout: 600)
    let atlas = ray.atlas
    func snapshot(_ table: MTLBuffer, _ rows: Int, _ command: MTLCommandBuffer) throws -> FilmRayReceiverAtlas.Snapshot {
        try atlas.encodeScene(catalogue: catalogue, instanceTable: table, count: rows, command: command)
    }

    // Targets: ready (TLAS-included) added rows, spread over the table and over distinct geometries first.
    guard let cmdExp = queue.makeCommandBuffer(), let cmdOrig = queue.makeCommandBuffer() else { throw PreviewError("No command buffer.") }
    let snapExp = try snapshot(expTable, expRows, cmdExp)
    let snapOrig = try snapshot(origTable, origRows, cmdOrig)
    let readyAdded = added.filter { snapExp.rowCovered[Int($0)] }
    check(!readyAdded.isEmpty, "no added row is eligible for the TLAS (declined \(snapExp.declined))")
    var picks: [UInt32] = [], seenMesh = Set<Int>()
    for id in readyAdded where picks.count < 24 && seenMesh.insert(rowWords(expTable, Int(id)).mesh).inserted { picks.append(id) }
    for id in readyAdded where picks.count < 24 && !picks.contains(id) { picks.append(id) }

    struct Boxed { var id: UInt32; var lo: CV3; var hi: CV3; var m: [Double]; var mask: UInt32; var g: Int }
    var boxes: [Boxed] = []
    for id in snapExp.included {
        let w = rowWords(expTable, Int(id)), m = rowWorld(expTable, Int(id))
        var lo = CV3(repeating: .infinity), hi = CV3(repeating: -.infinity)
        for c in corners(expTable, Int(id)) { lo = pointwiseMin(lo, c); hi = pointwiseMax(hi, c) }
        boxes.append(Boxed(id: id, lo: lo, hi: hi, m: m, mask: FilmRayReceiverAtlas.rayMask(material: w.material), g: w.mesh))
    }
    func cpuTrace(_ ray: CityRay) -> (t: Double, hits: [(UInt32, UInt32)], u: Double, v: Double)? {
        let o = CV3(Double(ray.originAndLimit.x), Double(ray.originAndLimit.y), Double(ray.originAndLimit.z))
        let d = CV3(Double(ray.directionAndMask.x), Double(ray.directionAndMask.y), Double(ray.directionAndMask.z))
        let tMax = Double(ray.originAndLimit.w), rayMask = UInt32(ray.directionAndMask.w)
        var best = tMax + 1, hits: [(UInt32, UInt32)] = [], bu = 0.0, bv = 0.0
        for box in boxes where box.mask & rayMask != 0 {
            var t0 = 0.0, t1 = min(best, tMax) + 1e-3
            for ax in 0..<3 {
                if d[ax] == 0 { if o[ax] < box.lo[ax] || o[ax] > box.hi[ax] { t1 = -1 }; continue }
                let inv = 1 / d[ax]
                var n = (box.lo[ax] - o[ax]) * inv, f = (box.hi[ax] - o[ax]) * inv
                if n > f { swap(&n, &f) }
                t0 = max(t0, n - 1e-6); t1 = min(t1, f + 1e-6)
            }
            if t0 > t1 { continue }
            let first = Int(cpu.firstIndices[box.g]), n = Int(cpu.geometry[box.g].index_count) / 3
            for tri in 0..<n {
                let bi = first + tri * 3
                let p0 = xf(box.m, vertex(cpu.indices[bi])), p1 = xf(box.m, vertex(cpu.indices[bi + 1])), p2 = xf(box.m, vertex(cpu.indices[bi + 2]))
                let e1 = p1 - p0, e2 = p2 - p0, pv = cross(d, e2), det = dot(e1, pv)
                if abs(det) < 1e-12 { continue }
                let inv = 1 / det, tv = o - p0, u = dot(tv, pv) * inv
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

    // One aimed ray per pick: from outside the largest-area triangle of the row, straight back at it.
    struct Aim { var id: UInt32; var tri: UInt32; var ray: CityRay }
    var aims: [Aim] = []
    for id in picks {
        let w = rowWords(expTable, Int(id)), m = rowWorld(expTable, Int(id))
        let first = Int(cpu.firstIndices[w.mesh]), n = Int(cpu.geometry[w.mesh].index_count) / 3
        var bestTri = -1, bestArea = 0.0
        for tri in 0..<n {
            let bi = first + tri * 3
            let p0 = xf(m, vertex(cpu.indices[bi])), p1 = xf(m, vertex(cpu.indices[bi + 1])), p2 = xf(m, vertex(cpu.indices[bi + 2]))
            let ar = length(cross(p1 - p0, p2 - p0)) / 2
            if ar > bestArea { bestArea = ar; bestTri = tri }
        }
        guard bestTri >= 0, bestArea > 1e-9 else { continue }
        let bi = first + bestTri * 3
        let p0 = xf(m, vertex(cpu.indices[bi])), p1 = xf(m, vertex(cpu.indices[bi + 1])), p2 = xf(m, vertex(cpu.indices[bi + 2]))
        let c3 = cross(p1 - p0, p2 - p0), normal = c3 / length(c3), centroid = (p0 + p1 + p2) / 3
        let off = min(2.0, max(0.02, 0.25 * bestArea.squareRoot()))
        let o = centroid + normal * off, dir = -normal
        aims.append(Aim(id: id, tri: UInt32(bestTri), ray: CityRay(
            originAndLimit: SIMD4(Float(o.x), Float(o.y), Float(o.z), 500),
            directionAndMask: SIMD4(Float(dir.x), Float(dir.y), Float(dir.z), Float(FilmRayReceiverAtlas.rayMask(material: w.material))))))
    }
    check(!aims.isEmpty, "no aimable added triangle")
    func dispatch(_ snap: FilmRayReceiverAtlas.Snapshot, _ table: MTLBuffer, _ rows: Int, _ command: MTLCommandBuffer) throws -> MTLBuffer {
        guard let rayBuffer = aims.map({ $0.ray }).withUnsafeBytes({ film.device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }),
              let hitBuffer = film.device.makeBuffer(length: aims.count * MemoryLayout<CityHit>.stride, options: .storageModeShared),
              let enc = command.makeComputeCommandEncoder() else { throw PreviewError("No ray fixture buffers.") }
        enc.setComputePipelineState(pipeline)
        enc.setAccelerationStructure(snap.scene, bufferIndex: 0)
        enc.setBuffer(rayBuffer, offset: 0, index: 1)
        enc.setBuffer(hitBuffer, offset: 0, index: 2)
        enc.setBuffer(table, offset: 0, index: 3)
        enc.setBuffer(atlas.firstIndicesBuffer, offset: 0, index: 4)
        enc.setBuffer(atlas.indexBuffer, offset: 0, index: 5)
        enc.setBuffer(atlas.vertexBuffer, offset: 0, index: 6)
        var n = UInt32(rows)
        enc.setBytes(&n, length: MemoryLayout<UInt32>.size, index: 7)
        snap.declareResidency(enc)
        enc.dispatchThreads(MTLSize(width: aims.count, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: min(aims.count, 32), height: 1, depth: 1))
        enc.endEncoding()
        return hitBuffer
    }
    let hitsExpBuf = try dispatch(snapExp, expTable, expRows, cmdExp)
    let hitsOrigBuf = try dispatch(snapOrig, origTable, origRows, cmdOrig)
    cmdExp.commit(); cmdOrig.commit(); cmdExp.waitUntilCompleted(); cmdOrig.waitUntilCompleted()
    check(cmdExp.status == .completed && cmdOrig.status == .completed, "ray command failed: \(String(describing: cmdExp.error)) \(String(describing: cmdOrig.error))")
    let gx = hitsExpBuf.contents().assumingMemoryBound(to: CityHit.self), go = hitsOrigBuf.contents().assumingMemoryBound(to: CityHit.self)
    var targeted = 0, agree = 0, gpuInAdded = 0, absentWithoutRows = 0, sample: [String: Any] = [:]
    for (i, aim) in aims.enumerated() {
        let g = gx[i], expected = cpuTrace(aim.ray)
        func fail(_ why: String) { failures.append("aim \(i) row \(aim.id): \(why)") }
        guard g.distance >= 0 else { fail("GPU missed"); continue }
        guard let x = expected else { fail("GPU hit row \(g.instance) at \(g.distance); CPU missed"); continue }
        guard snapExp.rowCovered.indices.contains(Int(g.instance)), snapExp.rowCovered[Int(g.instance)] else { fail("user ID \(g.instance) not an included row"); continue }
        let w = rowWords(expTable, Int(g.instance))
        guard x.hits.contains(where: { $0.0 == g.instance && $0.1 == g.primitive }) else { fail("GPU row \(g.instance) prim \(g.primitive) vs CPU \(x.hits[0]) (ties \(x.hits.count))"); continue }
        guard abs(Double(g.distance) - x.t) <= 1e-4 * (1 + x.t) else { fail("distance GPU \(g.distance) vs CPU \(x.t)"); continue }
        guard g.material == w.material, g.flags == w.flags, Int(g.meshId) == w.mesh else { fail("GPU table walk mismatch"); continue }
        let m = rowWorld(expTable, Int(g.instance)), tb = Int(cpu.firstIndices[w.mesh]) + Int(g.primitive) * 3
        let a0 = xf(m, vertex(cpu.indices[tb])), a1 = xf(m, vertex(cpu.indices[tb + 1])), a2 = xf(m, vertex(cpu.indices[tb + 2]))
        let bary = a0 * (1 - Double(g.u) - Double(g.v)) + a1 * Double(g.u) + a2 * Double(g.v), rebuilt = CV3(Double(g.wx), Double(g.wy), Double(g.wz))
        guard length(rebuilt - bary) <= 2e-4 * (1 + length(rebuilt)) else { fail("GPU world point \(rebuilt) vs CPU triangle \(bary)"); continue }
        agree += 1
        if addedSet.contains(g.instance) { gpuInAdded += 1 }
        if g.instance == aim.id && g.primitive == aim.tri && addedSet.contains(aim.id) {
            targeted += 1
            // Same ray, TLAS built from the original (unexpanded) table: it must not find this geometry at this distance.
            let o = go[i]
            let same = o.distance >= 0 && abs(o.distance - g.distance) <= 1e-4 * (1 + g.distance) && o.meshId == g.meshId
            if !same { absentWithoutRows += 1 }
            if sample.isEmpty {
                sample = ["row": g.instance, "primitive": g.primitive, "meshId": g.meshId, "placement": expView.ray_only_placements.map { Int($0[added.firstIndex(of: g.instance)!]) } ?? -1,
                          "gpuDistance": g.distance, "cpuDistance": x.t, "gpuWorld": [g.wx, g.wy, g.wz], "cpuTriangleBarycentricWorld": [bary.x, bary.y, bary.z],
                          "cpuTies": x.hits.count, "withoutRows": o.distance < 0 ? "miss" : "hit meshId \(o.meshId) row \(o.instance) distance \(o.distance)"]
            }
        }
    }
    check(agree == aims.count, "only \(agree)/\(aims.count) GPU hits agree with the CPU reference")
    check(targeted > 0, "no aimed ray hit its ray-only target (row, triangle)")
    check(absentWithoutRows == targeted, "\(targeted - absentWithoutRows) targeted geometries were already found without the added rows")
    receipt["gpuHits"] = [
        "tableDeclined": ["vertexDeformed": snapExp.declined.vertexDeformed, "rasterOnly": snapExp.declined.rasterOnly, "total": snapExp.declined.total],
        "addedRowsInTLAS": readyAdded.count, "addedRowsDeclinedFromTLAS": added.count - readyAdded.count, "aimedRays": aims.count,
        "gpuAgreesWithCPUReference": agree, "aimedRowAndTriangleHit": targeted, "hitsOnAddedRows": gpuInAdded,
        "sameRayWithoutAddedRowsDoesNotFindIt": absentWithoutRows, "distinctGeometries": seenMesh.count, "sample": sample,
    ] as [String: Any]

    // ---- 4. Frames ------------------------------------------------------------------------------------------------
    ray.forceFallback = true
    let forced = try capture()
    ray.forceFallback = false
    let fr = forced.report ?? FilmRayLighting.FrameReport()
    check(fr.expandedOffscreen && !fr.rayOnlyRows.isEmpty && fr.rayOnlyRowsInDrawRanges == 0, "forced frame did not carry prepared offscreen rows")
    check(!fr.usedRay && fr.fallbackReason?.hasPrefix("forced") == true && sameAll(forced, r1) && queries(forced) == 0,
          "forced fallback with prepared rows differs from raster (output \(diff(forced.output, r1.output)) bytes, hdr \(pixelDiff(forced.hdr, r1.hdr)) px)")

    let expanded = try capture()
    let er = expanded.report ?? FilmRayLighting.FrameReport()
    check(er.usedRay && er.expandedOffscreen && er.rayOnlyRows == added && er.rayOnlyRowsInDrawRanges == 0, "expanded ray frame: used \(er.usedRay) rows \(er.rayOnlyRows.count) (\(er.fallbackReason ?? "-"))")
    check(er.tableRows == expRows && er.includedRows + er.declined.total == er.tableRows, "expanded frame table accounting")
    let snapFrame = ray.lastSnapshot
    check(er.rayOnlyRows.allSatisfy { snapFrame?.rowCovered[Int($0)] == true || er.declined.total > 0 }, "added rows missing from the frame TLAS")
    check(nonFinite(expanded.hdr) == 0, "expanded ray HDR non-finite")
    check(diff(expanded.distance, r1.distance) == 0, "expanded ray linear distance differs from raster at \(diff(expanded.distance, r1.distance)) px")

    ray.offscreenCityRows = false
    let plain = try capture()
    ray.offscreenCityRows = true
    let pr = plain.report ?? FilmRayLighting.FrameReport()
    check(pr.usedRay && !pr.expandedOffscreen && pr.rayOnlyRows.isEmpty && pr.tableRows == origRows, "unexpanded ray frame: rows \(pr.tableRows) vs \(origRows)")
    check(nonFinite(plain.hdr) == 0, "unexpanded ray HDR non-finite")
    check(diff(plain.distance, r1.distance) == 0, "unexpanded ray linear distance differs from raster")
    check(pixelDiff(plain.hdr, r1.hdr) > 0, "ray frame equals raster")

    if let snapshot = ray.lastSnapshot, er.usedRay {
        ray.snapshotOverride = snapshot
        let stale = try capture()
        ray.snapshotOverride = nil
        let sr = stale.report ?? FilmRayLighting.FrameReport()
        check(sr.expandedOffscreen && !sr.rayOnlyRows.isEmpty && !sr.usedRay && sr.fallbackReason?.hasPrefix("stale TLAS refused") == true
              && sameAll(stale, r1) && queries(stale) == 0, "stale-refused frame with prepared rows differs from raster")
        receipt["staleGuard"] = sr.fallbackReason ?? "none"
    }
    var dMean = 0.0
    for p in 0..<(expanded.hdr.count / 4) {
        for k in 0..<3 { dMean += abs(Double(Float16(bitPattern: expanded.hdr[4 * p + k])) - Double(Float16(bitPattern: plain.hdr[4 * p + k]))) }
    }
    dMean /= Double(expanded.hdr.count / 4 * 3)
    func words(_ w: [UInt32]) -> String { w.withUnsafeBytes { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() } }
    receipt["frames"] = [
        "naturalNotReady": naturalNote,
        "forcedFallbackWithPreparedRows": ["rows": fr.rayOnlyRows.count, "tableRows": fr.tableRows, "identicalToRaster": sameAll(forced, r1), "rayQueries": queries(forced)],
        "expandedVsUnexpandedRay": ["hdrDifferingPixels": pixelDiff(expanded.hdr, plain.hdr), "hdrMeanAbsRGBDelta": dMean,
                                    "canvasCleanDifferingPixels": diff(expanded.canvasClean, plain.canvasClean), "outputBGRADifferingBytes": diff(expanded.output, plain.output),
                                    "distanceDifferingPixels": diff(expanded.distance, plain.distance), "dofDistanceDifferingPixels": diff(expanded.dofDistance, plain.dofDistance)],
        "expandedVsRaster": ["hdrDifferingPixels": pixelDiff(expanded.hdr, r1.hdr), "distanceDifferingPixels": diff(expanded.distance, r1.distance),
                             "dofDistanceDifferingPixels": diff(expanded.dofDistance, r1.dofDistance), "hdrNonFinite": nonFinite(expanded.hdr)],
        "unexpandedVsRaster": ["hdrDifferingPixels": pixelDiff(plain.hdr, r1.hdr), "distanceDifferingPixels": diff(plain.distance, r1.distance), "hdrNonFinite": nonFinite(plain.hdr)],
        "tlasRows": ["expanded": er.includedRows, "unexpanded": pr.includedRows], "rayQueries": ["expanded": queries(expanded), "unexpanded": queries(plain)],
        "rasterCanvasCleanSHA256": words(r1.canvasClean), "expandedCanvasCleanSHA256": words(expanded.canvasClean), "unexpandedCanvasCleanSHA256": words(plain.canvasClean),
    ] as [String: Any]
    receipt["failures"] = failures
    receipt["scope"] = "Offscreen city geometry routing and drawing at this cue only (opt-in ray path, 256-unit expansion). Not lighting parity, performance, other cues or the whole film."
    receipt["metalDebugLayer"] = ProcessInfo.processInfo.environment["MTL_DEBUG_LAYER"] ?? "unset"
    let data = try JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys])
    try data.write(to: outDirectory.appendingPathComponent("ray-city-gate.json"))
    print("selection: placements=\(origPlacements) visible \(origVisible)->\(expView.city_visible_placement_count) rayOnly=\(expView.city_ray_only_placement_count) | rows \(origRows)->\(expRows) (+\(added.count)) originalByteIdentical=\(identicalRows)/\(origRows) inDrawRanges=\(inDraw) strictlyOutsideFrustum=\(strictlyOutside)/\(added.count)")
    print("gpu: addedInTLAS=\(readyAdded.count)/\(added.count) rays=\(aims.count) cpuAgree=\(agree) aimedRowAndTriHit=\(targeted) absentWithoutRows=\(absentWithoutRows)")
    print("frames: forced(prepared \(fr.rayOnlyRows.count) rows)==raster:\(sameAll(forced, r1)) expandedVsPlain hdrDiffPx=\(pixelDiff(expanded.hdr, plain.hdr)) meanΔ=\(String(format: "%.6f", dMean)) canvasCleanDiffPx=\(diff(expanded.canvasClean, plain.canvasClean)) distDiff=\(diff(expanded.distance, r1.distance)) nonfinite=\(nonFinite(expanded.hdr))")
    if !failures.isEmpty {
        for line in failures.prefix(20) { print("FAIL \(line)") }
        throw PreviewError("Ray city gate failed (\(failures.count) problems).")
    }
    print("Ray city gate passed at \(seconds)s (offscreen city geometry only; no lighting, performance or whole-film claim). Report: \(outDirectory.path)/ray-city-gate.json")
}
