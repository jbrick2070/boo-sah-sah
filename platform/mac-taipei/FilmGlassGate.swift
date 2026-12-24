import AppKit
import Metal

/// Production depth, PSRay and resolve passes. The only extra binding is a
/// private counter for primary glass so other materials can't satisfy the test.
func runFilmGlassGate(_ film: FilmRenderer) throws {
    typealias Frame = FilmMeshRenderer.GateCapture
    let mesh = try film.receiverCheckRenderer()
    let root = film.resourcesURL
    let old = (mesh.rayLighting, mesh.heldEnabled)
    defer {
        mesh.resetHistory()
        mesh.installDemoRays(old.0)
        mesh.heldEnabled = old.1
    }
    func check(_ test: Bool, _ label: String) throws {
        if !test { throw PreviewError("Ray glass failed: \(label)") }
    }
    func frame(_ t: Double, held: Bool = false, snapshot: Bool = false) throws -> Frame {
        try autoreleasepool {
            try mesh.gateCapture(width: 640, height: 360, filmSeconds: t, sceneID: film.sceneState(at: t).id,
                                 edition: film.edition, capturePreGlass: snapshot, held: held)
        }
    }
    func identical(_ a: Frame, _ b: Frame) -> Bool {
        a.output == b.output && a.canvasClean == b.canvasClean && a.hdr == b.hdr &&
        a.distance == b.distance && a.dofDistance == b.dofDistance
    }

    mesh.installDemoRays(nil)
    let raster = try frame(105), orbit = try frame(298)
    let ray = try mesh.makeDemoRays(libraryURL: root.appendingPathComponent("ray-materials/boo-ray-materials.metallib"),
                                    conversionURL: root.appendingPathComponent("ray-materials/conversion.json"))
    try ray.enableSplitResolve(device: mesh.device, historyDirectory: root.appendingPathComponent("ray-history"),
                               rasterCompanion: mesh.splitRasterCompanionSource())
    guard let split = ray.splitResolve,
          let counter = mesh.device.makeBuffer(length: 64, options: .storageModeShared) else {
        throw PreviewError("No split resolve or glass counter")
    }
    split.captureForGate = true
    func queries() -> UInt32 { counter.contents().assumingMemoryBound(to: UInt32.self)[1] }
    ray.gateGlassVerified = counter
    ray.captureCityRows = true
    _ = try ray.atlas.diagnosticWait(timeout: 60)
    mesh.installDemoRays(ray)
    try check(!ray.traceGlass, "glass should start off")
    let cues: [Double] = [8, 95, 105, Double(8999) / 60, 150, 154, Double(11699) / 60, 195, 197, 250, 336]
    for t in cues {
        ray.traceGlass = false
        let hybrid = try frame(t)
        try check(queries() == 0 && hybrid.report?.glassRayBatches == 0, "hybrid \(t)")
        ray.traceGlass = true
        let glass = try frame(t)
        let q = queries()
        guard let report = glass.report, let ref = hybrid.report else { throw PreviewError("Missing report at \(t)") }
        let changed = zip(hybrid.canvasClean, glass.canvasClean).reduce(0) { $0 + ($1.0 == $1.1 ? 0 : 1) }
        print("\(t)s | snapshot \(ref.glassRasterBatches) | primary \(report.glassRayBatches) | fallback \(report.glassRasterBatches) | glass queries \(q) | changed \(changed)")
        try check(report.rayOnlyRowsInDrawRanges == 0 && report.glassRasterBatches == 0, "routing \(t)")
        try check(glass.hdr.allSatisfy { Float16(bitPattern: $0).isFinite } &&
                  glass.distance.allSatisfy { Float(bitPattern: $0).isFinite } &&
                  glass.dofDistance.allSatisfy { Float(bitPattern: $0).isFinite }, "non-finite \(t)")
        try check(q > 0 && report.glassRayBatches > 0 && changed > 0, "missing queries or image impact \(t)")
        if [95, 105, 154, 197, 250].contains(t) {
            try hybrid.saveGatePNG("hybrid-\(Int(t))")
            try glass.saveGatePNG("glass-\(Int(t))")
        }
        try check(identical(try frame(t), glass) && queries() == q, "repeat \(t)")
        ray.traceGlass = false
        try check(identical(try frame(t), hybrid) && queries() == 0, "restore \(t)")
    }
    ray.traceGlass = true
    ray.highDiffusePath = true
    // Keep the same partial TLAS on both sides. Only the request for
    // primary glass changes. Ray lighting elsewhere should still run.
    ray.splitGuides = true
    let full = try frame(105)
    let view = try mesh.receiverFrame(filmSeconds: 105, edition: film.edition, width: 640, height: 360, rayOnly: true).view
    guard view.glass_batch_count > 0, let pane = view.glass_batches?.pointee,
          let complete = full.report else { throw PreviewError("No glass to decline") }
    ray.gateRasterRow = Int(pane.first)
    let partial = try frame(105)
    try check(partial.report?.includedRows == complete.includedRows - 1 && partial.report?.splitApplied == true &&
              partial.report?.glassRayBatches == 0 && partial.report?.glassRasterBatches == Int(view.glass_batch_count) &&
              queries() == 0, "incomplete pane coverage")
    ray.traceGlass = false
    try check(identical(try frame(105), partial), "incomplete coverage changed snapshot glass")
    ray.gateRasterRow = nil
    ray.traceGlass = true
    try check(identical(try frame(105), full) && queries() > 0, "pane recovery")
    print("PASS: one missing pane retained High spatial lighting with exact snapshot refraction")
    for t: Double in [105, 250] {
        ray.splitGuides = false
        let high = try frame(t, snapshot: true), q = queries()
        ray.splitGuides = true
        let resolved = try frame(t, snapshot: true)
        try check(resolved.report?.splitApplied == true && resolved.report?.glassRasterBatches == 0 &&
                  high.distance == resolved.distance && high.dofDistance == resolved.dofDistance &&
                  q > 0 && q == queries(), "High vs split \(t)")
        try check(resolved.splitModulation.count == 640 * 360 * 4 && resolved.preGlassHDR.count == 640 * 360 * 4,
                  "missing guides \(t)")
        var excluded = 0
        for p in stride(from: 0, to: resolved.splitModulation.count, by: 4)
            where Float(bitPattern: resolved.splitModulation[p + 3]) > 500 {
            try check((0..<3).allSatisfy { resolved.preGlassHDR[p + $0] == high.preGlassHDR[p + $0] },
                      "spatial leakage at \(t) pixel \(p / 4)")
            excluded += 1
        }
        print("High \(t)s | glass queries \(q) | \(excluded) excluded pixels unchanged by split")
        try check(excluded > 0, "no exclusions \(t)")
    }
    guard let snapshot = ray.lastSnapshot else { throw PreviewError("No prior TLAS") }
    ray.snapshotOverride = snapshot
    let stale = try frame(105)
    try check(stale.report?.fallbackReason?.hasPrefix("stale TLAS refused") == true && queries() == 0 &&
              identical(stale, raster), "stale frame")
    ray.snapshotOverride = nil
    ray.forceFallback = true
    let fallback = try frame(105)
    try check(identical(fallback, raster) && queries() == 0 && (fallback.report?.glassRasterBatches ?? 0) > 0, "raster fallback")
    ray.forceFallback = false
    try check(identical(try frame(298), orbit) && queries() == 0, "orbital cutaway")
    mesh.heldEnabled = true
    let first = try frame(105, held: true)
    _ = try frame(105, held: true)
    try check(mesh.historySamples == 2, "held accumulation")
    ray.traceGlass = false
    _ = try frame(105, held: true)
    try check(mesh.historySamples == 1 && queries() == 0, "glass toggle held reset")
    ray.traceGlass = true
    try check(identical(try frame(105, held: true), first) && mesh.historySamples == 1, "held restore")
    print("Ray glass passed | \(cues.count) query-positive cues | stale, forced, orbital and held restores")
}

// Native-size BGRA diagnostics, only when an explicit capture directory is supplied.
extension FilmMeshRenderer.GateCapture {
    func saveGatePNG(_ name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["BOO_HUD_CAPTURE_DIR"] else { return }
        let url = URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent(name + ".png")
        guard output.count == width * height * 4,
              let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                           bytesPerRow: width * 4, bitsPerPixel: 32), let dst = image.bitmapData else {
            throw PreviewError("No native gate image for \(name)")
        }
        dst.update(from: output, count: output.count)
        for i in stride(from: 0, to: output.count, by: 4) {
            let b = dst[i]
            dst[i] = dst[i + 2]
            dst[i + 2] = b
        }
        guard let png = image.representation(using: .png, properties: [:]) else { throw PreviewError("No PNG for \(name)") }
        try png.write(to: url)
    }
}
