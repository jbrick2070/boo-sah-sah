import AppKit
import CryptoKit
import Foundation
import Metal

/// Headless `--selftest-ray-lighting <materials.metallib> <conversion.json> [--seconds t] [--out dir]`.
///
/// Renders the same cue through the production FilmMeshPass path five ways and compares them:
///   1. raster (ray lighting never enabled), twice, to prove the baseline is deterministic;
///   2. opted in but the BLAS catalogue is still building (natural not-ready) and with the fallback forced;
///   3. opted in with a published catalogue (diagnostic wait, off the draw path): the ray frame;
///   4. the ray frame's own TLAS offered again to the next frame, which must be refused as stale.
/// It checks the HLSL `verified` counters per fragment variant, the HDR/linear-distance/DoF-distance attachments,
/// non-finite HDR, and that every fallback frame is byte-identical to raster with zero ray queries.
/// This proves the wiring of the ray fragments in the real pass at the sampled cue(s). It does not prove scene-wide
/// lighting parity, timing, or default playback.
func runRayLightingGate(renderer: TaipeiRenderer, edition: FilmEdition, libraryURL: URL, conversionURL: URL,
                        seconds: Float, outDirectory: URL, extraCues: [Float] = [100, 16, 20]) throws {
    let film = try renderer.filmRenderer.receiverCheckRenderer()
    guard film.rayLighting == nil else { throw PreviewError("Ray lighting must start disabled.") }
    try FileManager.default.createDirectory(at: outDirectory, withIntermediateDirectories: true)
    let width = 640, height = 360
    var failures: [String] = []
    var receipt: [String: Any] = [:]
    func check(_ ok: Bool, _ message: @autoclosure () -> String) { if !ok { failures.append(message()) } }
    func sha(_ bytes: [UInt8]) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
    func diff<T: Equatable>(_ a: [T], _ b: [T]) -> Int { zip(a, b).reduce(0) { $0 + ($1.0 == $1.1 ? 0 : 1) } }
    func pixelDiff(_ a: [UInt16], _ b: [UInt16]) -> Int {
        var n = 0
        for p in 0..<(a.count / 4) where a[4 * p] != b[4 * p] || a[4 * p + 1] != b[4 * p + 1] || a[4 * p + 2] != b[4 * p + 2] { n += 1 }
        return n
    }
    func sameAll(_ a: FilmMeshRenderer.GateCapture, _ b: FilmMeshRenderer.GateCapture) -> Bool {
        a.output == b.output && a.canvasClean == b.canvasClean && a.hdr == b.hdr && a.distance == b.distance && a.dofDistance == b.dofDistance
    }
    func shaWords(_ words: [UInt32]) -> String { words.withUnsafeBytes { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() } }
    func nonFinite(_ a: [UInt16]) -> Int { a.reduce(0) { $0 + (Float16(bitPattern: $1).isFinite ? 0 : 1) } }
    func writePNG(_ bgra: [UInt8], _ name: String) throws {
        var rgba = bgra
        for p in stride(from: 0, to: rgba.count, by: 4) { rgba.swapAt(p, p + 2) }
        guard let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                           bytesPerRow: width * 4, bitsPerPixel: 32), let dst = image.bitmapData else {
            throw PreviewError("Could not create \(name).")
        }
        dst.update(from: rgba, count: rgba.count)
        guard let png = image.representation(using: .png, properties: [:]) else { throw PreviewError("Could not encode \(name).") }
        try png.write(to: outDirectory.appendingPathComponent(name))
    }
    func capture(_ t: Float) throws -> FilmMeshRenderer.GateCapture {
        let state = renderer.filmRenderer.sceneState(at: t)
        return try film.gateCapture(width: width, height: height, filmSeconds: Float(state.filmSeconds), sceneID: state.id, edition: edition)
    }
    func counters(_ c: FilmMeshRenderer.GateCapture, _ v: FilmRayLighting.Variant) -> (pixels: UInt32, queries: UInt32, flags: UInt32) {
        let w = c.counters[v] ?? [0, 0, 0]
        return (w[0], w[1], w[2])
    }
    func queriesTotal(_ c: FilmMeshRenderer.GateCapture) -> UInt64 {
        FilmRayLighting.Variant.allCases.reduce(0) { $0 + UInt64(counters(c, $1).queries) + UInt64(counters(c, $1).pixels) }
    }

    // 1. Raster baseline, twice.
    let r1 = try capture(seconds), r2 = try capture(seconds)
    check(sameAll(r1, r2),
          "raster baseline is not deterministic (png \(diff(r1.output, r2.output)) bytes, hdr \(pixelDiff(r1.hdr, r2.hdr)) px)")
    check(nonFinite(r1.hdr) == 0, "raster HDR has non-finite components")
    check(r1.report == nil, "raster baseline unexpectedly has a ray report")
    receipt["evidenceLabels"] = "output/bgra = presented BGRA8 offscreen bytes; canvasClean = graded rgb10a2 graph target before presentation (raw 32-bit words)."
    receipt["rasterOutputBGRASHA256"] = sha(r1.output)
    receipt["rasterCanvasCleanSHA256"] = shaWords(r1.canvasClean)
    try writePNG(r1.output, "raster-\(Int(seconds * 10)).png")

    // 2. Opt in. First frame races the worker (natural not-ready) when the worker is still building.
    let ray = try film.enableRayLighting(libraryURL: libraryURL, conversionURL: conversionURL)
    receipt["materialLibrarySHA256"] = ray.libraryDigest
    let early = try capture(seconds)
    let earlyReason = early.report?.fallbackReason ?? "ray used (worker already finished)"
    if early.report?.usedRay == false {
        check(sameAll(early, r1) && queriesTotal(early) == 0, "natural not-ready frame is not identical raster with zero queries")
    }
    receipt["naturalNotReadyFrame"] = earlyReason
    ray.forceFallback = true
    let forced = try capture(seconds)
    ray.forceFallback = false
    check(forced.report?.usedRay == false && forced.report?.fallbackReason?.hasPrefix("forced") == true, "forced fallback was not reported")
    check(sameAll(forced, r1),
          "forced fallback differs from raster in some attachment (output/bgra \(diff(forced.output, r1.output)) bytes)")
    check(queriesTotal(forced) == 0, "forced fallback ran ray queries")

    // 3. Published catalogue (diagnostic wait is the only wait, and it is outside the draw path).
    let catalogue = try ray.atlas.diagnosticWait(timeout: 600)
    receipt["catalogue"] = ["blas": catalogue.builtCount, "eligibleGeometries": ray.atlas.eligibleCount,
                            "geometries": ray.atlas.geometryCount, "workerSeconds": catalogue.buildSeconds]

    struct CueResult { var cue: Float; var sky: Int; var skyQueries: UInt32; var cutout: UInt32; var opaque: UInt32 }
    var cueResults: [CueResult] = []

    func evaluate(cue: Float, baseline: FilmMeshRenderer.GateCapture, label: String) throws -> CueResult {
        let y = try capture(cue)
        let rep = y.report ?? FilmRayLighting.FrameReport()
        check(rep.usedRay, "\(label): ray frame fell back: \(rep.fallbackReason ?? "no reason")")
        let o = counters(y, .opaque), c = counters(y, .cutout), s = counters(y, .sky)
        check(rep.opaqueRayBatches > 0, "\(label): no opaque batch ran the ray fragment")
        // verified[0] = coarse sampled any-hit counter (can legitimately be zero for sparse or fully occluded cutout/sky
        // coverage); verified[1] = ray queries issued. Positive per-variant query counts are the execution proof.
        check(o.queries > 0, "\(label): PSRay issued no ray queries")
        check(rep.cutoutRayBatches == 0 || c.queries > 0, "\(label): cutout batches ran but PSRayCutout issued no ray queries")
        // Sky coverage: pixels the sky fragment owns (distance == kSceneFar, i.e. never covered by geometry). The sky
        // fragment only traces light shafts when froxel fog is off, so zero sky queries is reported, not failed.
        var skyPixels = 0, skyHDRDiff = 0
        for p in 0..<y.distance.count where Float(bitPattern: y.distance[p]) >= 3000 {
            skyPixels += 1
            if y.hdr[4 * p] != baseline.hdr[4 * p] || y.hdr[4 * p + 1] != baseline.hdr[4 * p + 1] || y.hdr[4 * p + 2] != baseline.hdr[4 * p + 2] { skyHDRDiff += 1 }
        }
        check(!rep.skyRay || skyPixels > 0, "\(label): sky ray draw ran but the frame has no sky pixels")
        let hdrPixels = pixelDiff(y.hdr, baseline.hdr), pngBytes = diff(y.output, baseline.output)
        check(hdrPixels > 0 && pngBytes > 0, "\(label): ray output equals raster (no actual output difference)")
        check(nonFinite(y.hdr) == 0, "\(label): ray HDR has non-finite components")
        let distDiff = diff(y.distance, baseline.distance), dofDiff = diff(y.dofDistance, baseline.dofDistance)
        check(distDiff == 0, "\(label): linear distance attachment differs from raster at \(distDiff) pixels")
        // Authored optical delta, kept as authored: the M2_RT branch of PSMain (assets/shaders/m2_mesh.hlsl, ~4455-4464) gives
        // mirror materials 12/34 and transmission material 40 their own virtual DoF distance from the traced hit. The
        // shader is not altered for this gate. Required: exact physical linear distance (above) and finite focus values;
        // the focus delta itself is measured and reported, not thresholded.
        var dofChangedLinearMoved = 0, dofNonFinite = 0, dofMaxDelta = 0.0
        for p in 0..<y.dofDistance.count where y.dofDistance[p] != baseline.dofDistance[p] {
            let focus = Float(bitPattern: y.dofDistance[p]), was = Float(bitPattern: baseline.dofDistance[p])
            if y.distance[p] != baseline.distance[p] { dofChangedLinearMoved += 1 }
            if !focus.isFinite { dofNonFinite += 1 } else if was.isFinite { dofMaxDelta = max(dofMaxDelta, Double(abs(focus - was))) }
        }
        check(dofChangedLinearMoved == 0 && dofNonFinite == 0,
              "\(label): focus changed where linear distance also moved (\(dofChangedLinearMoved)) or became non-finite (\(dofNonFinite))")
        let cleanDiff = diff(y.canvasClean, baseline.canvasClean)
        check(cleanDiff > 0, "\(label): ray canvasClean equals raster canvasClean")
        check(rep.includedRows + rep.declined.total == rep.tableRows, "\(label): included + declined != table rows")
        let name = "ray-\(Int(cue * 10))"
        try writePNG(y.output, "\(name).png")
        var meanDelta = 0.0
        for p in 0..<(y.hdr.count / 4) {
            for k in 0..<3 { meanDelta += abs(Double(Float16(bitPattern: y.hdr[4 * p + k])) - Double(Float16(bitPattern: baseline.hdr[4 * p + k]))) }
        }
        meanDelta /= Double(y.hdr.count / 4 * 3)
        receipt["cue\(Int(cue * 10))"] = [
            "usedRay": rep.usedRay, "serial": rep.serial,
            "variantsExecuted": ["PSRay": rep.opaqueRayBatches, "PSRayCutout": rep.cutoutRayBatches, "PSRaySky": rep.skyRay ? 1 : 0],
            "rasterRetainedBatches": ["opaque": rep.opaqueRasterBatches, "cutout": rep.cutoutRasterBatches],
            "verifiedCountersSampledAnyHitTests_rayQueries_flags": ["PSRay": [o.pixels, o.queries, o.flags], "PSRayCutout": [c.pixels, c.queries, c.flags],
                                 "PSRaySky": [s.pixels, s.queries, s.flags]],
            "tableRows": rep.tableRows, "tlasRows": rep.includedRows, "referencedBLAS": rep.referencedBLAS, "tlasBytes": rep.tlasBytes,
            "declined": ["vertexDeformed": rep.declined.vertexDeformed, "rasterOnly": rep.declined.rasterOnly,
                         "sharesDeformedVertex": rep.declined.sharesDeformedVertex, "invalid": rep.declined.invalidGeometry,
                         "alphaMismatch": rep.declined.alphaMismatch, "nonfinite": rep.declined.nonfiniteTransform],
            "hdrDifferingPixels": hdrPixels, "hdrMeanAbsRGBDelta": meanDelta, "outputBGRADifferingBytes": pngBytes,
            "distanceDifferingPixels": distDiff, "dofDistanceDifferingPixels": dofDiff, "dofMaxAbsDelta": dofMaxDelta,
            "dofOpticalDeltaNote": "authored M2_RT virtual DoF distance for mirror 12/34 and transmission 40; measured, not thresholded",
            "canvasCleanDifferingPixels": cleanDiff, "rasterCanvasCleanSHA256": shaWords(baseline.canvasClean), "rayCanvasCleanSHA256": shaWords(y.canvasClean),
            "rasterOutputBGRASHA256": sha(baseline.output),
            "skyPixels": skyPixels, "skyHDRDifferingPixels": skyHDRDiff,
            "hdrNonFinite": nonFinite(y.hdr), "rayOutputBGRASHA256": sha(y.output), "gpuMs": y.gpuMilliseconds,
        ] as [String: Any]
        print(String(format: "cue %.1fs ray: PSRay batches=%d anyHitSamples=%u queries=%u | PSRayCutout batches=%d anyHitSamples=%u queries=%u | PSRaySky draw=%@ anyHitSamples=%u queries=%u skyPx=%d skyHdrDiffPx=%d | raster-retained opaque=%d cutout=%d | tlas=%d/%d rows (declined %d) | hdrDiffPx=%d meanΔ=%.5f | distDiff=%d dofDiff=%d dofMaxΔ=%.4f canvasCleanDiffPx=%d | nonfinite=%d",
                     cue, rep.opaqueRayBatches, o.pixels, o.queries, rep.cutoutRayBatches, c.pixels, c.queries,
                     rep.skyRay ? "yes" : "no", s.pixels, s.queries, skyPixels, skyHDRDiff, rep.opaqueRasterBatches, rep.cutoutRasterBatches,
                     rep.includedRows, rep.tableRows, rep.declined.total, hdrPixels, meanDelta, distDiff, dofDiff, dofMaxDelta, cleanDiff, nonFinite(y.hdr)))
        return CueResult(cue: cue, sky: skyPixels, skyQueries: s.queries, cutout: c.queries, opaque: o.queries)
    }

    cueResults.append(try evaluate(cue: seconds, baseline: r1, label: "t=\(seconds)"))

    // 4. Stale-slot guard: offer this frame's TLAS to the next frame; it must be refused with raster output.
    if let snapshot = ray.lastSnapshot {
        ray.snapshotOverride = snapshot
        let stale = try capture(seconds)
        ray.snapshotOverride = nil
        let rep = stale.report ?? FilmRayLighting.FrameReport()
        check(!rep.usedRay && rep.fallbackReason?.hasPrefix("stale TLAS refused") == true, "stale TLAS was not refused (\(rep.fallbackReason ?? "no reason"))")
        check(sameAll(stale, r1),
              "stale-refused frame differs from raster in some attachment (output/bgra \(diff(stale.output, r1.output)) bytes)")
        check(queriesTotal(stale) == 0, "stale-refused frame ran ray queries")
        receipt["staleGuard"] = rep.fallbackReason ?? "none"
    } else {
        failures.append("no snapshot available for the stale-slot guard")
    }

    // Extra cues only until every claimed variant has been observed (positive query count) at some cue. The default
    // 154 s cue legitimately has colored sky and zero sky queries (sanctuary branch of rtLightShafts); 100 s reaches PSRaySky.
    func missing() -> [String] {
        var m: [String] = []
        if !cueResults.contains(where: { $0.opaque > 0 }) { m.append("PSRay") }
        if !cueResults.contains(where: { $0.cutout > 0 }) { m.append("PSRayCutout") }
        if !cueResults.contains(where: { $0.skyQueries > 0 }) { m.append("PSRaySky") }
        return m
    }
    for cue in extraCues where !missing().isEmpty && cue != seconds {
        ray.forceFallback = true
        let base = try capture(cue)
        ray.forceFallback = false
        check(base.report?.usedRay == false && queriesTotal(base) == 0, "t=\(cue): fallback baseline ran ray queries")
        cueResults.append(try evaluate(cue: cue, baseline: base, label: "t=\(cue)"))
    }
    var observedAt: [String: Float] = [:]
    for r in cueResults {
        if r.opaque > 0 && observedAt["PSRay"] == nil { observedAt["PSRay"] = r.cue }
        if r.cutout > 0 && observedAt["PSRayCutout"] == nil { observedAt["PSRayCutout"] = r.cue }
        if r.skyQueries > 0 && observedAt["PSRaySky"] == nil { observedAt["PSRaySky"] = r.cue }
    }
    for name in missing() { failures.append("variant \(name) never issued ray queries at any sampled cue (\(cueResults.map { $0.cue }))") }
    receipt["variantFirstObservedAtCue"] = observedAt
    receipt["cuesSampled"] = cueResults.map { $0.cue }
    let skyDraw = cueResults.contains { $0.sky > 0 }, cutoutExercised = cueResults.contains { $0.cutout > 0 }
    let skyQueries = cueResults.reduce(0) { $0 + UInt64($1.skyQueries) }
    receipt["skyDrawExecuted"] = skyDraw
    receipt["skyRayQueries"] = skyQueries
    receipt["skyRayPathExercised"] = skyQueries > 0
    receipt["skyRayPathNote"] = "PSRaySky traces only when froxel fog is off AND rtLightShafts takes its marched branch (m2_mesh.hlsl:2954-2995); the sanctuary/tutti and harbor branches add analytic haze with no rays, which also explains sky pixels that differ with zero queries."
    receipt["cutoutExercised"] = cutoutExercised
    receipt["failures"] = failures
    receipt["scope"] = "Wiring of PSRay/PSRayCutout/PSRaySky in the production color pass at the sampled cue(s) only; not scene-wide lighting, timing or default playback."
    let data = try JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys])
    try data.write(to: outDirectory.appendingPathComponent("ray-lighting-gate.json"))
    print("variants executed: PSRay=yes PSRayCutout=\(cutoutExercised ? "yes" : "no") PSRaySky draw=\(skyDraw ? "yes" : "no") skyRayQueries=\(skyQueries) skyRayPathExercised=\(skyQueries > 0 ? "yes" : "NO")")
    print("fallback: natural not-ready=\(earlyReason); forced and stale-refused frames matched raster with zero queries (see failures)")
    if !failures.isEmpty {
        for line in failures.prefix(20) { print("FAIL \(line)") }
        throw PreviewError("Ray lighting gate failed (\(failures.count) problems).")
    }
    print("Ray lighting gate passed at sampled cue(s) \(cueResults.map { String($0.cue) }.joined(separator: ", ")) (wiring only; no scene-wide lighting, timing or default-playback claim). Receipt: \(outDirectory.path)/ray-lighting-gate.json")
}

/// Headless `--selftest-ray-high-path <materials.metallib> <conversion.json> [--seconds t] [--out dir]` (default 105 s).
///
/// Paired same-frame check of the opt-in authored High four-sample diffuse path (source level 3 in the opaque ray fragment's
/// Scene interFlags bits 15-16). Every capture uses the same cue and frame inputs; the diagnostic benchmark bit 19 is set on
/// the ordinary and High ray captures so `verified[2]` bit 0 (the source four-path marker) is a meaningful on/off signal.
///   raster baseline; ordinary ray; High; opt-in Off again (must equal ordinary, no marker); forced fallback with High
///   requested (must equal raster, zero queries, no marker).
/// Run with Metal API validation (`MTL_DEBUG_LAYER=1`); the gate refuses to run without it. It proves the integrator wiring at
/// this cue only: not denoising, split guides, timing, or any default.
func runRayHighPathGate(renderer: TaipeiRenderer, edition: FilmEdition, libraryURL: URL, conversionURL: URL,
                        seconds: Float, outDirectory: URL) throws {
    guard ProcessInfo.processInfo.environment["MTL_DEBUG_LAYER"] == "1" else {
        throw PreviewError("The High path gate must run with Metal API validation (MTL_DEBUG_LAYER=1).")
    }
    let film = try renderer.filmRenderer.receiverCheckRenderer()
    guard film.rayLighting == nil else { throw PreviewError("Ray lighting must start disabled.") }
    try FileManager.default.createDirectory(at: outDirectory, withIntermediateDirectories: true)
    let width = 640, height = 360
    var failures: [String] = []
    func check(_ ok: Bool, _ message: @autoclosure () -> String) { if !ok { failures.append(message()) } }
    func sha(_ bytes: [UInt8]) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
    func shaWords(_ words: [UInt32]) -> String { words.withUnsafeBytes { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() } }
    func diff<T: Equatable>(_ a: [T], _ b: [T]) -> Int { zip(a, b).reduce(0) { $0 + ($1.0 == $1.1 ? 0 : 1) } }
    func pixelDiff(_ a: [UInt16], _ b: [UInt16]) -> Int {
        var n = 0
        for p in 0..<(a.count / 4) where a[4 * p] != b[4 * p] || a[4 * p + 1] != b[4 * p + 1] || a[4 * p + 2] != b[4 * p + 2] { n += 1 }
        return n
    }
    func nonFinite(_ a: [UInt16]) -> Int { a.reduce(0) { $0 + (Float16(bitPattern: $1).isFinite ? 0 : 1) } }
    func sameAll(_ a: FilmMeshRenderer.GateCapture, _ b: FilmMeshRenderer.GateCapture) -> Bool {
        a.output == b.output && a.canvasClean == b.canvasClean && a.hdr == b.hdr && a.distance == b.distance && a.dofDistance == b.dofDistance
    }
    func capture() throws -> FilmMeshRenderer.GateCapture {
        let state = renderer.filmRenderer.sceneState(at: seconds)
        return try film.gateCapture(width: width, height: height, filmSeconds: Float(state.filmSeconds), sceneID: state.id, edition: edition)
    }
    func opaque(_ c: FilmMeshRenderer.GateCapture) -> (pixels: UInt32, queries: UInt32, flags: UInt32) {
        let w = c.counters[.opaque] ?? [0, 0, 0]
        return (w[0], w[1], w[2])
    }
    func totalQueries(_ c: FilmMeshRenderer.GateCapture) -> UInt64 {
        FilmRayLighting.Variant.allCases.reduce(0) { $0 + UInt64((c.counters[$1] ?? [0, 0, 0])[1]) }
    }

    let raster = try capture()
    check(raster.report == nil && nonFinite(raster.hdr) == 0, "raster baseline unexpectedly has a ray report or non-finite HDR")
    let ray = try film.enableRayLighting(libraryURL: libraryURL, conversionURL: conversionURL)
    check(!ray.highDiffusePath && !ray.diagnosticFourPathMarker, "opt-in High path must default to Off")
    _ = try ray.atlas.diagnosticWait(timeout: 600)
    ray.diagnosticFourPathMarker = true

    let ordinary = try capture()
    ray.highDiffusePath = true
    let high = try capture()
    ray.highDiffusePath = false
    let optOff = try capture()
    ray.highDiffusePath = true
    ray.forceFallback = true
    let forced = try capture()
    ray.forceFallback = false
    ray.highDiffusePath = false
    ray.diagnosticFourPathMarker = false

    let oRep = ordinary.report ?? FilmRayLighting.FrameReport(), hRep = high.report ?? FilmRayLighting.FrameReport()
    let oq = opaque(ordinary), hq = opaque(high)
    check(oRep.usedRay && oRep.opaqueRayBatches > 0 && oq.queries > 0, "ordinary ray frame did not run opaque ray queries (\(oRep.fallbackReason ?? "ray used"))")
    check(oRep.highPathLevel == 0 && oq.flags & 1 == 0, "ordinary ray frame shows the four-path marker or level (level \(oRep.highPathLevel), flags \(oq.flags))")
    check(hRep.usedRay && hRep.opaqueRayBatches > 0 && hq.queries > 0, "High frame did not run opaque ray queries (\(hRep.fallbackReason ?? "ray used"))")
    check(hRep.highPathLevel == 3 && hRep.highPathSkipped == nil, "High level was not applied (\(hRep.highPathSkipped ?? "no reason"))")
    check(hq.flags & 1 == 1, "High frame did not report the source four-path marker (verified[2]=\(hq.flags))")
    check(hq.queries > oq.queries, "High opaque ray queries (\(hq.queries)) did not exceed ordinary (\(oq.queries))")
    check(nonFinite(high.hdr) == 0 && nonFinite(ordinary.hdr) == 0, "ray HDR has non-finite components")
    let hdrPixels = pixelDiff(high.hdr, ordinary.hdr), cleanDiff = diff(high.canvasClean, ordinary.canvasClean), pngBytes = diff(high.output, ordinary.output)
    check(hdrPixels > 0 && cleanDiff > 0 && pngBytes > 0, "High equals ordinary ray (HDR \(hdrPixels) px, graded \(cleanDiff) px, bgra \(pngBytes) bytes)")
    let distDiff = diff(high.distance, ordinary.distance), dofDiff = diff(high.dofDistance, ordinary.dofDistance)
    check(distDiff == 0, "physical linear distance differs between ordinary and High at \(distDiff) pixels")
    var dofMoved = 0, dofNonFinite = 0
    for p in 0..<high.dofDistance.count where high.dofDistance[p] != ordinary.dofDistance[p] {
        if high.distance[p] != ordinary.distance[p] { dofMoved += 1 }
        if !Float(bitPattern: high.dofDistance[p]).isFinite { dofNonFinite += 1 }
    }
    check(dofMoved == 0 && dofNonFinite == 0, "focus distance moved with physical distance (\(dofMoved)) or became non-finite (\(dofNonFinite))")

    let offRep = optOff.report ?? FilmRayLighting.FrameReport()
    check(offRep.usedRay && offRep.highPathLevel == 0 && opaque(optOff).flags & 1 == 0, "opt-in Off frame produced the High level or marker")
    check(sameAll(optOff, ordinary), "opt-in Off frame differs from the ordinary ray frame (bgra \(diff(optOff.output, ordinary.output)) bytes)")
    let fRep = forced.report ?? FilmRayLighting.FrameReport()
    check(!fRep.usedRay && fRep.fallbackReason?.hasPrefix("forced") == true && fRep.highPathLevel == 0, "forced fallback did not report a plain raster frame")
    check(opaque(forced).flags & 1 == 0 && totalQueries(forced) == 0, "forced fallback ran ray queries or produced the High marker")
    check(sameAll(forced, raster), "forced fallback with High requested differs from raster (bgra \(diff(forced.output, raster.output)) bytes)")

    var meanDelta = 0.0
    for p in 0..<(high.hdr.count / 4) {
        for k in 0..<3 { meanDelta += abs(Double(Float16(bitPattern: high.hdr[4 * p + k])) - Double(Float16(bitPattern: ordinary.hdr[4 * p + k]))) }
    }
    meanDelta /= Double(high.hdr.count / 4 * 3)
    let receipt: [String: Any] = [
        "cue": seconds, "metalAPIValidation": true, "materialLibrarySHA256": ray.libraryDigest,
        "ordinary": ["serial": oRep.serial, "opaqueBatches": oRep.opaqueRayBatches, "opaqueRayQueries": oq.queries, "verified2": oq.flags,
                     "outputBGRASHA256": sha(ordinary.output), "canvasCleanSHA256": shaWords(ordinary.canvasClean), "gpuMs": ordinary.gpuMilliseconds],
        "high": ["serial": hRep.serial, "level": hRep.highPathLevel, "opaqueBatches": hRep.opaqueRayBatches, "opaqueRayQueries": hq.queries,
                 "verified2": hq.flags, "fourPathMarker": hq.flags & 1 == 1,
                 "outputBGRASHA256": sha(high.output), "canvasCleanSHA256": shaWords(high.canvasClean), "gpuMs": high.gpuMilliseconds],
        "hdrDifferingPixels": hdrPixels, "hdrMeanAbsRGBDelta": meanDelta, "canvasCleanDifferingPixels": cleanDiff, "outputBGRADifferingBytes": pngBytes,
        "hdrNonFinite": nonFinite(high.hdr), "distanceDifferingPixels": distDiff, "dofDistanceDifferingPixels": dofDiff,
        "optInOffEqualsOrdinary": sameAll(optOff, ordinary), "forcedFallbackEqualsRaster": sameAll(forced, raster),
        "forcedFallbackQueries": totalQueries(forced), "failures": failures,
        "scope": "Original unsplit High diffuse integrator wiring at one cue; not denoising, split guides, timing or default playback.",
    ]
    try JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys])
        .write(to: outDirectory.appendingPathComponent("ray-high-path-gate.json"))
    print(String(format: "cue %.1fs opaque queries ordinary=%u High=%u | marker verified[2] ordinary=%u High=%u | hdrDiffPx=%d meanΔ=%.5f canvasCleanDiffPx=%d | distDiff=%d dofDiff=%d | optOff==ordinary %@ forced==raster %@",
                 seconds, oq.queries, hq.queries, oq.flags, hq.flags, hdrPixels, meanDelta, cleanDiff, distDiff, dofDiff,
                 sameAll(optOff, ordinary) ? "yes" : "NO", sameAll(forced, raster) ? "yes" : "NO"))
    if !failures.isEmpty {
        for line in failures.prefix(20) { print("FAIL \(line)") }
        throw PreviewError("Ray High path gate failed (\(failures.count) problems).")
    }
    print("Ray High path gate passed at \(seconds) s (integrator wiring only). Receipt: \(outDirectory.path)/ray-high-path-gate.json")
}

/// Headless `--selftest-ray-split <materials.metallib> <conversion.json> <history-dir> [--seconds t] [--out dir]` (default 105 s).
///
/// Opt-in source split guides + authored 16-tap spatial resolve on the High opaque draw. One cue, Metal API validation required.
///   raster; ordinary ray; unsplit High (U); split at spatial scale 0 (S0); split at the authored scale 1 (S1);
///   split requested with a failed preflight (must equal U); split off again (must equal U);
///   split without High (must equal ordinary); forced fallback with High+split requested (must equal raster).
/// Scale 0 must recombine to U within half-float rounding; the recombination errors are measured in half ULPs, never against a
/// loose threshold. Scale 1 must change eligible pixels, reach the graded output, and leave distance, focus and every uncovered or
/// ineligible pixel exactly as U.
func runRaySplitGate(renderer: TaipeiRenderer, edition: FilmEdition, libraryURL: URL, conversionURL: URL, historyDirectory: URL,
                     seconds: Float, outDirectory: URL) throws {
    guard ProcessInfo.processInfo.environment["MTL_DEBUG_LAYER"] == "1" else {
        throw PreviewError("The split gate must run with Metal API validation (MTL_DEBUG_LAYER=1).")
    }
    let film = try renderer.filmRenderer.receiverCheckRenderer()
    guard film.rayLighting == nil else { throw PreviewError("Ray lighting must start disabled.") }
    try FileManager.default.createDirectory(at: outDirectory, withIntermediateDirectories: true)
    let width = 640, height = 360
    var failures: [String] = []
    func check(_ ok: Bool, _ message: @autoclosure () -> String) { if !ok { failures.append(message()) } }
    func sha(_ bytes: [UInt8]) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
    func shaWords(_ words: [UInt32]) -> String { words.withUnsafeBytes { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() } }
    func diff<T: Equatable>(_ a: [T], _ b: [T]) -> Int { zip(a, b).reduce(0) { $0 + ($1.0 == $1.1 ? 0 : 1) } }
    func nonFinite(_ a: [UInt16]) -> Int { a.reduce(0) { $0 + (Float16(bitPattern: $1).isFinite ? 0 : 1) } }
    func sameAll(_ a: FilmMeshRenderer.GateCapture, _ b: FilmMeshRenderer.GateCapture) -> Bool {
        a.output == b.output && a.canvasClean == b.canvasClean && a.hdr == b.hdr && a.distance == b.distance && a.dofDistance == b.dofDistance
    }
    func pixelDiff(_ a: [UInt16], _ b: [UInt16]) -> Int {
        var n = 0
        for p in 0..<(a.count / 4) where a[4 * p] != b[4 * p] || a[4 * p + 1] != b[4 * p + 1] || a[4 * p + 2] != b[4 * p + 2] || a[4 * p + 3] != b[4 * p + 3] { n += 1 }
        return n
    }
    /// Half-float ordered integer key: adjacent representable values differ by exactly 1.
    func key(_ bits: UInt16) -> Int { bits & 0x8000 != 0 ? 0x8000 - Int(bits & 0x7FFF) : 0x8000 + Int(bits) }
    func capture() throws -> FilmMeshRenderer.GateCapture {
        let state = renderer.filmRenderer.sceneState(at: seconds)
        return try film.gateCapture(width: width, height: height, filmSeconds: Float(state.filmSeconds), sceneID: state.id, edition: edition,
                                    capturePreGlass: true)
    }
    func opaque(_ c: FilmMeshRenderer.GateCapture) -> (pixels: UInt32, queries: UInt32, flags: UInt32) {
        let w = c.counters[.opaque] ?? [0, 0, 0]
        return (w[0], w[1], w[2])
    }
    func totalQueries(_ c: FilmMeshRenderer.GateCapture) -> UInt64 {
        FilmRayLighting.Variant.allCases.reduce(0) { $0 + UInt64((c.counters[$1] ?? [0, 0, 0])[1]) }
    }

    let raster = try capture()
    check(raster.report == nil && nonFinite(raster.hdr) == 0, "raster baseline unexpectedly has a ray report or non-finite HDR")
    let ray = try film.enableRayLighting(libraryURL: libraryURL, conversionURL: conversionURL)
    check(!ray.splitGuides && ray.splitResolve == nil, "split opt-in must default to Off")
    _ = try ray.atlas.diagnosticWait(timeout: 600)
    ray.diagnosticFourPathMarker = true
    let ordinary = try capture()
    ray.highDiffusePath = true
    let unsplit = try capture()

    // A bad history directory must be refused without disturbing ray or High lighting.
    var badRefused = false
    do { try ray.enableSplitResolve(device: film.device, historyDirectory: outDirectory) } catch { badRefused = true }
    check(badRefused && ray.splitResolve == nil, "an unverified history directory was accepted")
    try ray.enableSplitResolve(device: film.device, historyDirectory: historyDirectory)
    guard let resolve = ray.splitResolve else { throw PreviewError("Split resolve was not enabled.") }
    resolve.captureForGate = true

    ray.splitGuides = true
    resolve.spatialScale = 0; resolve.centerClamp = false
    let s0 = try capture()
    resolve.spatialScale = 1; resolve.centerClamp = true
    let s1 = try capture()
    ray.forceSplitPreflightFailure = true
    let failedPreflight = try capture()
    ray.forceSplitPreflightFailure = false
    ray.splitGuides = false
    let splitOff = try capture()
    ray.highDiffusePath = false
    ray.splitGuides = true
    let noHigh = try capture()
    ray.highDiffusePath = true
    ray.forceFallback = true
    let forced = try capture()
    ray.forceFallback = false
    ray.splitGuides = false; ray.highDiffusePath = false; ray.diagnosticFourPathMarker = false

    let uRep = unsplit.report ?? FilmRayLighting.FrameReport()
    check(uRep.usedRay && uRep.highPathLevel == 3 && !uRep.splitRequested && !uRep.splitApplied, "unsplit High reference is not a plain High frame")
    check(opaque(unsplit).flags & 1 == 1, "unsplit High reference lacks the four-path marker")

    struct Stats { var covered = 0, uncovered = 0, eligible = 0, ineligible = 0
        var uncoveredDiff = 0, uncoveredGuideBad = 0, ineligibleDiff = 0, eligibleChanged = 0
        var meanAbs = 0.0, maxAbs = 0.0, maxULP = 0, meanULP = 0.0 }
    /// Compares a split capture to U over the private-base coverage classes. Coverage and eligibility come from the exact
    /// split draw's own base alpha and packed view depth.
    func classify(_ c: FilmMeshRenderer.GateCapture, against ref: FilmMeshRenderer.GateCapture) -> Stats {
        var st = Stats()
        var sumAbs = 0.0, sumULP = 0.0, channels = 0
        for p in 0..<(width * height) {
            let covered = c.splitBase[4 * p + 3] != 0
            let viewZ = Float(bitPattern: c.splitModulation[4 * p + 3])
            // Exactness classes use the pre-glass snapshot: refractive glass legitimately samples changed neighbours.
            let same = (0..<4).allSatisfy { c.preGlassHDR[4 * p + $0] == ref.preGlassHDR[4 * p + $0] }
            if !covered {
                st.uncovered += 1
                if !same { st.uncoveredDiff += 1 }
                if c.splitModulation[4 * p + 3] != FilmRaySplitResolve.farViewDepthBits || c.splitModulation[4 * p] != 0 || c.splitModulation[4 * p + 1] != 0 || c.splitModulation[4 * p + 2] != 0 { st.uncoveredGuideBad += 1 }
                continue
            }
            st.covered += 1
            if viewZ < 500 {
                st.eligible += 1
                if !same { st.eligibleChanged += 1 }
                for k in 0..<3 {
                    let a = Float16(bitPattern: c.preGlassHDR[4 * p + k]), b = Float16(bitPattern: ref.preGlassHDR[4 * p + k])
                    let e = abs(Double(a) - Double(b)), u = abs(key(c.preGlassHDR[4 * p + k]) - key(ref.preGlassHDR[4 * p + k]))
                    sumAbs += e; sumULP += Double(u); channels += 1
                    st.maxAbs = max(st.maxAbs, e); st.maxULP = max(st.maxULP, u)
                }
            } else {
                st.ineligible += 1
                if !same { st.ineligibleDiff += 1 }
            }
        }
        st.meanAbs = channels > 0 ? sumAbs / Double(channels) : 0
        st.meanULP = channels > 0 ? sumULP / Double(channels) : 0
        return st
    }
    // Single shading: a split frame runs NO unsplit opaque ray draw. Its only opaque ray queries are the split draw's.
    for (name, c) in [("S0", s0), ("S1", s1)] {
        let o = opaque(c)
        check(o.pixels == 0 && o.queries == 0 && o.flags == 0, "\(name): unsplit opaque shading still ran (pixels \(o.pixels), queries \(o.queries), flags \(o.flags))")
    }
    for (name, c) in [("S0", s0), ("S1", s1)] {
        let r = c.report ?? FilmRayLighting.FrameReport()
        check(r.usedRay && r.splitRequested && r.splitApplied && r.splitSkipped == nil && r.splitBatches > 0, "\(name): split was not applied (\(r.splitSkipped ?? "no reason"))")
        check(r.opaqueRasterBatches == 0 && r.opaqueRayBatches == r.splitBatches, "\(name): opaque coverage is not full (raster fallback \(r.opaqueRasterBatches), ray \(r.opaqueRayBatches), split \(r.splitBatches))")
        check(c.splitBase.count == width * height * 4 && c.splitModulation.count == width * height * 4, "\(name): no private target readback")
        check(c.splitCounters.count == 16 && c.splitCounters[1] > 0 && c.splitCounters[2] & 1 == 1, "\(name): exact split draw shows no ray queries or four-path marker (\(c.splitCounters.prefix(3)))")
        check(nonFinite(c.hdr) == 0, "\(name): non-finite HDR")
        check(c.distance == unsplit.distance && c.dofDistance == unsplit.dofDistance,
              "\(name): physical distance/focus differ from unsplit High (dist \(diff(c.distance, unsplit.distance)) px, focus \(diff(c.dofDistance, unsplit.dofDistance)) px)")
    }
    let readbackCount = width * height * 4
    guard s0.splitBase.count == readbackCount, s1.splitBase.count == readbackCount,
          s0.splitModulation.count == readbackCount, s1.splitModulation.count == readbackCount,
          s0.preGlassHDR.count == readbackCount, s1.preGlassHDR.count == readbackCount, unsplit.preGlassHDR.count == readbackCount
    else { throw PreviewError("Missing private or pre-glass readback.") }
    let z = classify(s0, against: unsplit), n = classify(s1, against: unsplit), moved = classify(s1, against: s0)
    check(z.eligible > 0 && z.covered > z.eligible && z.uncovered > 0, "scene lacks eligible/ineligible/uncovered classes (eligible \(z.eligible), covered \(z.covered), uncovered \(z.uncovered))")
    check(z.uncoveredDiff == 0 && n.uncoveredDiff == 0, "uncovered pixels differ from unsplit High (S0 \(z.uncoveredDiff), S1 \(n.uncoveredDiff))")
    check(z.uncoveredGuideBad == 0 && n.uncoveredGuideBad == 0, "uncovered guides are not the far sentinel (\(z.uncoveredGuideBad))")
    check(z.ineligibleDiff == 0 && n.ineligibleDiff == 0, "covered ineligible pixels differ from unsplit High (S0 \(z.ineligibleDiff), S1 \(n.ineligibleDiff))")
    // Half-float rationale (bound derived, not tuned): every term of the recombination is non-negative, and the split path
    // rounds the base, each guide, each packed modulation and the final add to half (u = 2^-11 relative each) where unsplit
    // rounds once: diffuse and specular terms carry <= 2u apiece and the base and blend add <= u apiece, so the total relative
    // error is <= 4u = 2^-9. One half ULP is between 2^-11 and 2^-10 of the value, so the bound is at most 8 ULP.
    let ulpBound = 8
    check(z.maxULP <= ulpBound, "zero-radius recombination exceeds the half-precision bound: max \(z.maxULP) ULP > \(ulpBound)")
    check(n.eligibleChanged > 0 && moved.eligibleChanged > 0, "authored spatial scale changed no eligible pixel (vs U \(n.eligibleChanged), vs S0 \(moved.eligibleChanged))")
    let cleanS1vsU = diff(s1.canvasClean, unsplit.canvasClean), cleanS1vsS0 = diff(s1.canvasClean, s0.canvasClean), cleanS0vsU = diff(s0.canvasClean, unsplit.canvasClean)
    check(cleanS1vsS0 > 0 && cleanS1vsU > 0 && diff(s1.output, s0.output) > 0, "spatial filter did not reach the graded clean output (S1 vs S0 \(cleanS1vsS0), S1 vs U \(cleanS1vsU))")

    let fRep = failedPreflight.report ?? FilmRayLighting.FrameReport()
    check(fRep.splitRequested && !fRep.splitApplied && fRep.splitSkipped?.hasPrefix("forced split preflight") == true, "failed preflight was not reported")
    check(sameAll(failedPreflight, unsplit), "failed split preflight differs from unsplit High (bgra \(diff(failedPreflight.output, unsplit.output)) bytes)")
    check(sameAll(splitOff, unsplit), "opt-in off frame differs from unsplit High")
    let nRep = noHigh.report ?? FilmRayLighting.FrameReport()
    check(nRep.splitRequested && !nRep.splitApplied && sameAll(noHigh, ordinary), "split without High did not leave the ordinary ray frame (\(nRep.splitSkipped ?? "none"))")
    let fb = forced.report ?? FilmRayLighting.FrameReport()
    check(!fb.usedRay && !fb.splitApplied && totalQueries(forced) == 0 && forced.splitCounters.isEmpty && sameAll(forced, raster), "forced fallback with High+split differs from raster or ran ray work")

    // Fixed-cue evidence from the previous (duplicate-shading) validated run, /tmp/boo-parity-9df4354/ray-spatial-74b0f0e.json.
    // Only this cue (105 s, 640x360) has expectations; the single-shading frame must reproduce them bit for bit.
    let evidenceChecked = seconds == 105
    if evidenceChecked {
        func expect<T: Equatable>(_ got: T, _ want: T, _ what: String) { check(got == want, "evidence: \(what) is \(got), expected \(want)") }
        for (name, c) in [("S0", s0), ("S1", s1)] {
            expect(c.report?.splitBatches ?? -1, 233, "\(name) split batches")
            expect(c.report?.opaqueRayBatches ?? -1, 233, "\(name) opaque ray batches")
            expect(c.splitCounters.count == 16 ? c.splitCounters[1] : 0, UInt32(1_904_782), "\(name) source split queries")
            expect(c.splitCounters.count == 16 ? c.splitCounters[2] & 1 : 0, UInt32(1), "\(name) four-path marker")
        }
        expect(opaque(unsplit).queries, UInt32(1_904_782), "unsplit High queries")
        expect(sha(unsplit.output), "19d4430c33b057a7cc840770d347ad897f427fc2c7d76bd0dee2e499a564507d", "unsplit High BGRA hash")
        expect(shaWords(unsplit.canvasClean), "846a4c1b022bb7cbda4a028cffdb690cd511af80da34793d99f8a1463e18ecaf", "unsplit High clean hash")
        expect(sha(s0.output), "767818083b17e3866343df8a40502ec86f5133989d8423744d3b68035f4d1cd6", "split S0 BGRA hash")
        expect(shaWords(s0.canvasClean), "c310b09ed532fd1e63869bd916a613f7c2940f5832392501c0e0efdb896c75b2", "split S0 clean hash")
        expect(sha(s1.output), "a20017e0edf5edbf53550de91c3e1f519405da31bb68c4adecd0b9e1e98c6412", "split S1 BGRA hash")
        expect(shaWords(s1.canvasClean), "f5e68ba9f8701a40ca98dd2ee5f243bb85318cb3fece29f38879db9439577e0c", "split S1 clean hash")
        expect([z.covered, z.uncovered, z.eligible, z.ineligible], [196_863, 33_537, 164_690, 32_173], "pre-glass coverage classes (covered, uncovered, eligible, ineligible)")
        expect([z.eligibleChanged, z.maxULP], [144_776, 3], "scale-0 energy (eligible changed pixels, max half ULP)")
        expect([n.eligibleChanged, moved.eligibleChanged], [156_255, 102_264], "authored-scale changed eligible pixels (vs U, vs S0)")
        expect([cleanS0vsU, cleanS1vsS0, cleanS1vsU], [38_629, 97_405, 113_627], "graded clean differences (S0 vs U, S1 vs S0, S1 vs U)")
    }

    func caps(_ c: FilmMeshRenderer.GateCapture) -> [String: Any] {
        let r = c.report ?? FilmRayLighting.FrameReport()
        return ["gpuMs": c.gpuMilliseconds, "opaquePassQueries": opaque(c).queries, "opaquePassMarker": opaque(c).flags & 1 == 1,
                "splitBatches": r.splitBatches, "splitDrawQueries": c.splitCounters.count == 16 ? c.splitCounters[1] : 0,
                "splitDrawMarker": c.splitCounters.count == 16 ? c.splitCounters[2] & 1 == 1 : false,
                "outputBGRASHA256": sha(c.output), "canvasCleanSHA256": shaWords(c.canvasClean)]
    }
    func st(_ s: Stats) -> [String: Any] {
        ["covered": s.covered, "uncovered": s.uncovered, "eligible": s.eligible, "ineligible": s.ineligible,
         "uncoveredHDRDiff": s.uncoveredDiff, "uncoveredGuideNotFar": s.uncoveredGuideBad, "ineligibleHDRDiff": s.ineligibleDiff,
         "eligibleChangedPixels": s.eligibleChanged, "eligibleMeanAbsRGB": s.meanAbs, "eligibleMaxAbsRGB": s.maxAbs,
         "eligibleMeanULP": s.meanULP, "eligibleMaxULP": s.maxULP]
    }
    let receipt: [String: Any] = [
        "cue": seconds, "size": "\(width)x\(height)", "metalAPIValidation": true, "materialLibrarySHA256": ray.libraryDigest,
        "historyLibrarySHA256": resolve.libraryDigest, "unverifiedHistoryRefused": badRefused,
        "unsplitHigh": caps(unsplit), "split0": caps(s0), "split1": caps(s1),
        "scale0VsUnsplit": st(z), "authoredScaleVsUnsplit": st(n), "authoredScaleVsScale0": st(moved),
        "halfULPBound": ulpBound,
        "ulpRationale": "non-negative terms; base, guide, packed modulation and final add each round to half (u=2^-11): <=4u relative = 2^-9 <= 8 half ULP",
        "hdrNonFiniteS0": nonFinite(s0.hdr), "hdrNonFiniteS1": nonFinite(s1.hdr),
        "distanceDiffS0": diff(s0.distance, unsplit.distance), "distanceDiffS1": diff(s1.distance, unsplit.distance),
        "focusDiffS0": diff(s0.dofDistance, unsplit.dofDistance), "focusDiffS1": diff(s1.dofDistance, unsplit.dofDistance),
        "hdrDifferingPixelsS1VsU": pixelDiff(s1.hdr, unsplit.hdr), "hdrDifferingPixelsS0VsU": pixelDiff(s0.hdr, unsplit.hdr),
        "canvasCleanDiffS0VsU": cleanS0vsU, "canvasCleanDiffS1VsU": cleanS1vsU, "canvasCleanDiffS1VsS0": cleanS1vsS0,
        "failedPreflightEqualsUnsplit": sameAll(failedPreflight, unsplit), "failedPreflightReason": fRep.splitSkipped ?? "",
        "opaqueRasterFallbackBatchesS0": (s0.report?.opaqueRasterBatches ?? -1), "opaqueRasterFallbackBatchesS1": (s1.report?.opaqueRasterBatches ?? -1),
        "opaqueRayBatchesS1": (s1.report?.opaqueRayBatches ?? -1),
        "splitOffEqualsUnsplit": sameAll(splitOff, unsplit), "splitWithoutHighEqualsOrdinary": sameAll(noHigh, ordinary),
        "forcedFallbackEqualsRaster": sameAll(forced, raster), "failures": failures,
        "singleShading": "each covered opaque batch is shaded once per split frame by the private split draw, which also writes the original distance and focus; opaquePassQueries must be 0 on split frames",
        "evidenceChecked": evidenceChecked,
        "scope": "One cue, spatial resolve only; no held accumulation/history, no default or UI change. Depth is not read back directly: unchanged distance, focus and uncovered pixels prove it indirectly.",
    ]
    try JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys])
        .write(to: outDirectory.appendingPathComponent("ray-split-gate.json"))
    print(String(format: "cue %.1fs eligible=%d covered=%d uncovered=%d | S0 vs U: max %.6f mean %.7f maxULP=%d meanULP=%.4f | S1 changed eligible=%d graded px S1vsU=%d S1vsS0=%d | split queries %u (unsplit opaque queries %u) marker=%@",
                 seconds, z.eligible, z.covered, z.uncovered, z.maxAbs, z.meanAbs, z.maxULP, z.meanULP, n.eligibleChanged, cleanS1vsU, cleanS1vsS0,
                 s1.splitCounters.count == 16 ? s1.splitCounters[1] : 0, opaque(s1).queries, (s1.splitCounters.count == 16 && s1.splitCounters[2] & 1 == 1) ? "yes" : "NO"))
    if !failures.isEmpty {
        for line in failures.prefix(20) { print("FAIL \(line)") }
        throw PreviewError("Ray split gate failed (\(failures.count) problems).")
    }
    print("Ray split gate passed at \(seconds) s. Receipt: \(outDirectory.path)/ray-split-gate.json")
}
