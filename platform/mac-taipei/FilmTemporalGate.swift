import Foundation
import Metal

func runFilmTemporalGate(_ film: FilmRenderer) throws {
    let mesh = try film.receiverCheckRenderer()
    typealias Frame = FilmMeshRenderer.GateCapture
    func check(_ ok: Bool, _ why: String) throws {
        if !ok { throw PreviewError("Temporal gate failed: \(why)") }
    }
    let old = (mesh.useMetalFX, mesh.renderHeightLimit, film.edition)
    defer {
        mesh.temporalEnabled = false
        mesh.useMetalFX = old.0
        mesh.renderHeightLimit = old.1
        film.edition = old.2
    }
    func frame(_ t: Double, height: Int = 540, secondary: Bool = false) throws -> Frame {
        try autoreleasepool {
            try mesh.gateCapture(width: height * 16 / 9, height: height, filmSeconds: t, sceneID: film.sceneState(at: t).id,
                                 edition: film.edition, captureScaledClean: true, canonical: !secondary, motionBlur: true)
        }
    }
    func equal(_ a: Frame, _ b: Frame) -> Bool {
        a.output == b.output && a.canvasClean == b.canvasClean && a.scaledClean == b.scaledClean && a.distance == b.distance
    }
    try check(mesh.supportsTemporal && mesh.supportsMetalFXSpatial && !mesh.temporalEnabled, "support or initial state")
    mesh.useMetalFX = true
    mesh.renderHeightLimit = 360
    let baseline = try frame(250)
    try check(mesh.lastFrameScaled && !baseline.scaledClean.isEmpty && mesh.lastTemporal == nil, "spatial control")
    mesh.temporalEnabled = true
    var moving = 0, independent = 0, offscreen = 0, occluded = 0, cloth = 0
    let step = 1.0 / 60
    let cues: [Double] = [8, 38, 85, 105, 154, 206, 250, 315]
    for t in cues {
        let first = try frame(t)
        guard let report = mesh.lastTemporal, let route = mesh.temporal else {
            throw PreviewError("Temporal unavailable at \(t)")
        }
        try check(report.reset && report.matched == 0, "seek to \(t)")
        if t == cues.first { _ = try route.verify(first, report: report, queue: mesh.queue) }
        let next = try frame(t + step)
        guard let live = mesh.lastTemporal else { throw PreviewError("Temporal lost \(t)") }
        print("\(t) s | reset \(live.reset) | matched \(live.matched) | previous vertices \(live.deformed)")
        try check(!live.reset && live.matched > 0 && live.jitter != report.jitter, "no history at \(t)")
        let evidence = try route.verify(next, report: live, queue: mesh.queue)
        moving += evidence.moving
        independent += evidence.independent
        offscreen += evidence.offscreen
        occluded += evidence.disocclusions
        cloth += live.deformed
        try check(next.scaledClean != first.scaledClean && next.scaledClean.count == 960*540, "stale output \(t)")
        // Rewinding must ignore every pixel accumulated before the cut.
        let replay = try frame(t)
        try check(mesh.lastTemporal?.reset == true && equal(first, replay), "backward replay \(t)")
    }
    print("Motion evidence | moving \(moving) | independent \(independent) | offscreen \(offscreen) | disocclusions \(occluded) | deform \(cloth)")
    try check(moving > 0 && independent > 0 && offscreen > 0 && occluded > 0 && cloth > 0, "missing motion class")
    for cut: Double in [82, 90, 150, 195, 245, 338.5] {
        _ = try frame(cut - step)
        _ = try frame(cut)
        try check(mesh.lastTemporal?.reset == true, "cut at \(cut)")
    }
    _ = try frame(298)
    try check(mesh.lastTemporal == nil && mesh.lastFrameScaled, "orbital should use spatial")
    let active = try frame(250)
    try check(mesh.lastTemporal?.reset == true && baseline.scaledClean != active.scaledClean, "temporal image impact")
    _ = try frame(250 + step, secondary: true)
    try check(mesh.lastTemporal == nil, "secondary view consumed temporal history")
    let movingFrame = try frame(250 + step)
    try check(mesh.lastTemporal?.reset == false, "secondary view replaced history")
    mesh.resetTemporal()
    _ = try frame(250)
    try check(equal(try frame(250 + step), movingFrame), "two-frame replay")
    mesh.temporal?.forceFallback = true
    try check(equal(try frame(250), baseline) && mesh.lastTemporal == nil, "spatial fallback or leaked jitter")
    mesh.temporal?.forceFallback = false
    try check(equal(try frame(250), active) && mesh.lastTemporal?.reset == true, "retry")
    _ = try frame(250 + step, height: 720)
    try check(mesh.lastTemporal?.reset == true, "output resize")
    _ = try frame(250 + 2*step, height: 360)
    try check(mesh.lastTemporal == nil && !mesh.lastFrameScaled, "native bypass")
    _ = try frame(250 + 3*step)
    try check(mesh.lastTemporal?.reset == true, "native resume")
    mesh.heldEnabled = true
    _ = try mesh.gateCapture(width: 960, height: 540, filmSeconds: 250 + 3*step,
                             sceneID: film.sceneState(at: 250).id, edition: film.edition, held: true)
    try check(mesh.lastTemporal == nil && mesh.lastFrameScaled, "held temporal bypass")
    mesh.heldEnabled = false
    _ = try frame(250 + 4*step)
    try check(mesh.lastTemporal?.reset == true, "resume after held request")
    film.edition = film.edition == .midnight ? .family : .midnight
    _ = try frame(250 + 5*step)
    try check(mesh.lastTemporal?.reset == true, "edition switch")
    film.edition = old.2
    // Exercise the three live ring slots without a per-frame CPU wait.
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 960, height: 540, mipmapped: false)
    d.storageMode = .shared
    d.usage = .renderTarget
    var draws = [(MTLCommandBuffer, MTLTexture)]()
    mesh.resetTemporal()
    for i in 0..<3 {
        guard let target = mesh.device.makeTexture(descriptor: d), let cmd = mesh.queue.makeCommandBuffer() else {
            throw PreviewError("Temporal in-flight target unavailable")
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].storeAction = .store
        _ = try mesh.encode(cmd, to: pass, filmSeconds: 250 + Double(i)*step, sceneID: film.sceneState(at: 250).id,
                            edition: film.edition)
        try check(mesh.lastTemporal?.reset == (i == 0), "ring reset \(i)")
        cmd.commit()
        draws.append((cmd, target))
    }
    draws.last?.0.waitUntilCompleted()
    try check(draws.allSatisfy { $0.0.status == .completed }, "in-flight command")
    mesh.resetTemporal()
    for (i, pair) in draws.enumerated() {
        var bytes = [UInt8](repeating: 0, count: 960*540*4)
        pair.1.getBytes(&bytes, bytesPerRow: 960*4, from: MTLRegionMake2D(0, 0, 960, 540), mipmapLevel: 0)
        try check(try frame(250 + Double(i)*step).output == bytes, "in-flight mismatch \(i)")
    }
    print("PASS: three submitted frames matched the serialized replay")
    mesh.temporalEnabled = false
    try check(equal(try frame(250), baseline), "spatial restore")
    print("PASS: cuts, orbital, seeks, secondary views, edition, resize, native, held bypass, fallback and restore")
    try temporalQuality(film, mesh, profile: ProcessInfo.processInfo.environment["BOO_TEMPORAL_PROFILE"] == "1")
    print("Temporal MetalFX passed | \(film.edition)")
}

/// Use actual final BGRA pixels, including particles and the authored grade.
/// Compare identical playheads after warm-up. No alteration of the rotor motion.
private func temporalQuality(_ film: FilmRenderer, _ mesh: FilmMeshRenderer, profile: Bool) throws {
    let h = profile ? 1440 : 540, w = h * 16 / 9
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
    desc.usage = .renderTarget
    desc.storageMode = .shared
    guard let out = mesh.device.makeTexture(descriptor: desc) else { throw PreviewError("No temporal profile target") }
    let input = profile ? 1080 : 360
    func pixels() -> [UInt8] {
        var result = [UInt8](repeating: 0, count: w*h*4)
        out.getBytes(&result, bytesPerRow: w*4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        return result
    }
    for t: Int in [105, 154, 197, 250] {
        var reference = [UInt8]()
        for mode in ["native", "spatial", "temporal"] {
            mesh.temporalEnabled = mode == "temporal"
            mesh.renderHeightLimit = mode == "native" ? h : input
            var ms = [Double](), resets = 0, reversals = 0, largest = 0
            var older = [UInt8](), last = [UInt8]()
            let half = profile ? (t == 250 ? 30 : 10) : 5
            for delta in (-half-3)...half {
                let seconds = Double(t*60 + delta) / 60
                let gpu = try autoreleasepool {
                    try film.renderFilmRasterAndWait(to: out, filmSeconds: seconds).gpuMilliseconds
                }
                guard gpu > 0, mesh.lastFrameScaled == (mode != "native"),
                      (mesh.lastTemporal != nil) == mesh.temporalEnabled else {
                    throw PreviewError("Profile route at \(seconds) in \(mode)")
                }
                if mesh.lastTemporal?.reset == true { resets += 1 }
                guard delta >= -half else { continue }
                ms.append(gpu)
                let now = pixels()
                if !older.isEmpty {
                    var count = 0
                    for p in stride(from: 1, to: now.count, by: 4) {
                        if abs(Int(now[p]) - Int(last[p])) > 48 && abs(Int(now[p]) - Int(older[p])) <= 6 { count += 1 }
                    }
                    reversals += count
                    largest = max(largest, count)
                }
                if delta == 0 {
                    if mode == "native" { reference = now }
                    var squared = 0.0, detail = 0.0, luma = 0.0
                    for i in stride(from: 0, to: now.count, by: 4) {
                        for c in 0..<3 {
                            let d = Double(now[i+c]) - Double(reference[i+c])
                            squared += d*d
                        }
                        luma += Double(now[i+1])
                        if (i / 4) % w > 0 { detail += abs(Double(now[i+1]) - Double(now[i-3])) }
                    }
                    let psnr = 10*log10(255*255*Double(w*h*3)/max(1,squared))
                    guard luma > 0, detail > 0 else { throw PreviewError("No detail at \(t)") }
                    print(String(format: "%d s %@ | %@ | mean green %.2f horizontal detail %.3f", t, mode,
                                 mode == "native" ? "reference" : String(format: "%.3f dB", psnr),
                                 luma/Double(w*h), detail/Double((w-1)*h)))
                    if !profile && (t == 154 || t == 250) {
                        var f = FilmMeshRenderer.GateCapture()
                        f.width = w; f.height = h; f.output = now
                        try f.saveGatePNG("\(mode)-\(t)")
                    }
                }
                older = last
                last = now
            }
            ms.sort()
            print(String(format: "%d s %@ %dp | %d samples | %d resets | reversals %d peak %d | GPU p50 %.3f p95 %.3f ms",
                         t, mode, h, ms.count, resets, reversals, largest, ms[ms.count/2], ms[(ms.count*95+99)/100-1]))
            if mode == "temporal" && resets != 1 { throw PreviewError("Unexpected reset at \(t)") }
        }
    }
}
