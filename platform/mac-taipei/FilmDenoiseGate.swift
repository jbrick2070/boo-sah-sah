import Foundation
import Metal

/// The two High branches use different lighting weights and samples. Keep
/// the raw bit-18 image as the control for MetalFX in addition to spatial High.
func runFilmDenoiseGate(_ film: FilmRenderer) throws {
    typealias Frame = FilmMeshRenderer.GateCapture
    let mesh = try film.receiverCheckRenderer()
    let root = film.resourcesURL
    let old = (mesh.rayLighting, mesh.heldEnabled, mesh.particlesEnabled, mesh.renderHeightLimit, mesh.useMetalFX)
    defer {
        mesh.denoiseEnabled = false
        mesh.temporalEnabled = false
        mesh.fogEnabled = false
        mesh.heldEnabled = old.1
        mesh.particlesEnabled = old.2
        mesh.renderHeightLimit = old.3
        mesh.useMetalFX = old.4
        mesh.installDemoRays(old.0)
    }
    func check(_ yes: Bool, _ label: String) throws {
        if !yes { throw PreviewError("Denoise gate failed: \(label)") }
    }
    func frame(_ t: Double, held: Bool = false, width: Int = 640) throws -> Frame {
        try autoreleasepool {
            try mesh.gateCapture(width: width, height: width * 9 / 16, filmSeconds: t, sceneID: film.sceneState(at: t).id,
                                 edition: film.edition, captureScaledClean: true, held: held)
        }
    }
    func same(_ a: Frame, _ b: Frame) -> Bool {
        a.hdr == b.hdr && a.distance == b.distance && a.dofDistance == b.dofDistance &&
        a.canvasClean == b.canvasClean && a.output == b.output && a.scaledClean == b.scaledClean
    }
    func compareReset(_ a: Frame, _ b: Frame, _ label: String) throws {
        var different = 0, peak = 0, maxHDR = 0.0, energy = 0.0
        for i in a.hdr.indices where a.hdr[i] != b.hdr[i] {
            let x = Double(Float16(bitPattern: a.hdr[i]))
            let y = Double(Float16(bitPattern: b.hdr[i]))
            maxHDR = max(maxHDR, abs(x-y) / max(1, abs(x)))
            different += 1
        }
        for (a, b) in zip(a.output, b.output) {
            let d = abs(Int(a) - Int(b))
            peak = max(peak, d)
            energy += Double(d*d)
        }
        let rms = sqrt(energy / Double(a.width * a.height * 3))
        print("Reset \(label) | HDR \(different) max \(maxHDR) | BGRA max \(peak) RGB RMS \(rms) | depth \(a.distance == b.distance) focus \(a.dofDistance == b.dofDistance)")
        try check(same(a,b), label)
    }
    try check(!mesh.denoiseEnabled && mesh.supportsDenoise, "support and default")
    mesh.useMetalFX = true
    mesh.particlesEnabled = false
    mesh.installDemoRays(nil)
    let raster = try frame(250)
    let ray = try mesh.makeDemoRays(libraryURL: root.appendingPathComponent("ray-materials/boo-ray-materials.metallib"),
                                    conversionURL: root.appendingPathComponent("ray-materials/conversion.json"))
    try ray.enableSplitResolve(device: mesh.device, historyDirectory: root.appendingPathComponent("ray-history"),
                               rasterCompanion: mesh.splitRasterCompanionSource())
    _ = try ray.atlas.diagnosticWait(timeout: 60)
    mesh.installDemoRays(ray)
    ray.highDiffusePath = true
    ray.splitGuides = true
    mesh.heldEnabled = true
    let dt = 1.0 / 60
    func validate(_ f: Frame, reset: Bool) throws -> FilmDenoise.Report {
        guard let sample = mesh.lastDenoise?.afterCompletion(), let result = f.report,
              result.denoiseApplied && !result.splitApplied, result.highPathLevel == 3,
              result.splitBatches > 0, f.splitCounters.count >= 2, f.splitCounters[1] > 0 else {
            throw PreviewError("Missing ray denoise route \(String(describing: f.report?.splitSkipped))")
        }
        let count = UInt32(f.width * f.height)
        try check(sample.reset == reset && sample.valid == sample.eligible + sample.depthRejected + sample.excluded &&
                  sample.valid + sample.absent + sample.invalid == count && sample.changed <= sample.eligible,
                  "counter coverage \(sample)")
        try check(sample.active, "no reconstructed pixels \(sample)")
        return sample
    }

    let profile = ProcessInfo.processInfo.environment["BOO_DENOISE_PROFILE"] == "1"
    let study: [Double] = [105, 154, 206, 250, 8, 85, 95, 315]
    let cues = profile ? study + [120, 218, 266, 327] : study
    for t in cues {
        ray.traceGlass = t == 154 || t == 250
        let spatial = try frame(t)
        try check(spatial.report?.splitApplied == true, "missing spatial control")
        mesh.denoiseEnabled = true
        let first = try frame(t - 7*dt)
        _ = try validate(first, reset: true)
        guard let filter = mesh.denoiser else { throw PreviewError("Denoiser missing") }
        var moving = first
        for i in 1...7 {
            filter.captureForGate = i == 7
            moving = try frame(t - Double(7-i)*dt)
            let r = try validate(moving, reset: false)
            if i == 7 {
                print("\(t)s | glass \(ray.traceGlass) | ray/raster \(moving.report!.splitBatches)/\(moving.report!.splitRasterBatches) | \(moving.splitCounters[1]) queries | \(r)")
            }
        }
        let buffers = filter.gateBuffers
        try check(!buffers.isEmpty, "guide capture missing")
        let camera = FilmDenoiseCamera(filter.gateScene)
        let error = try camera.verify(filter.gateScene, jitter: .zero)
        print(String(format: "Camera max error %.8f", error))
        try verifyDenoiseGuides(moving, scene: filter.gateScene, buffers: buffers)
        let motion = try filter.verifyMotion(moving, queue: mesh.queue)
        try check(motion.cameraChecked > 0 && motion.moving > 0, "no motion evidence \(t)")
        filter.captureForGate = false
        try check(moving.canvasClean != spatial.canvasClean && moving.distance == spatial.distance, "depth or image \(t)")
        if t == 250 { try check(moving.report!.splitRasterBatches > 0, "missing mixed-coverage control") }
        var held = try frame(t, held: true)
        try check(mesh.lastDenoise == nil && mesh.historySamples == 1 && held.report?.splitApplied == true, "held bypass")
        for _ in 1..<8 { held = try frame(t, held: true) }
        try check(mesh.historySamples == 8, "held reference")
        let raw = Array(UnsafeBufferPointer(start: buffers[0].contents().assumingMemoryBound(to: UInt16.self),
                                            count: moving.hdr.count))
        let mask = buffers[8].contents().assumingMemoryBound(to: UInt8.self)
        try measureDenoiseQuality(t, raw: raw, spatial: spatial.hdr, result: moving.hdr, reference: held.hdr, mask: mask)
        for (label, capture) in [("spatial", spatial), ("denoised", moving), ("held", held)] {
            try capture.saveGatePNG("\(label)-\(Int(t))")
        }
        let resumed = try frame(t - 7*dt)
        _ = try validate(resumed, reset: true)
        try check(mesh.historySamples == 0, "held state persisted")
        try compareReset(first, resumed, "resume after held \(t)")
        mesh.denoiseEnabled = false
        try check(same(try frame(t), spatial), "exact switch restore \(t)")
    }
    print("PASS: original albedos, visible depth, excluded silhouettes, material coverage, held and exact spatial return")
    ray.traceGlass = true
    let spatial = try frame(250)
    mesh.denoiseEnabled = true
    guard let filter = mesh.denoiser else { throw PreviewError("Lost denoiser") }
    filter.forceFallback = true
    try check(same(try frame(250), spatial) && mesh.lastDenoise == nil, "denoiser fallback")
    filter.forceFallback = false
    let restored = try frame(250)
    _ = try validate(restored, reset: true)
    ray.forceFallback = true
    try check(same(try frame(250), raster) && mesh.lastDenoise == nil, "ray fallback")
    ray.forceFallback = false
    ray.forceSplitPreflightFailure = true
    let plain = try frame(250)
    try check(mesh.lastDenoise == nil && plain.report?.highPathLevel == 3, "missing guides")
    ray.forceSplitPreflightFailure = false
    _ = try frame(298)
    try check(mesh.lastDenoise == nil, "orbital bypass")
    try compareReset(try frame(250), restored, "retry after rejected draws")
    for cut: Double in [150, 195] {
        _ = try frame(cut - dt)
        _ = try validate(frame(cut), reset: true)
    }
    _ = try validate(frame(105), reset: true)
    _ = try validate(frame(105 + dt, width: 768), reset: true)
    mesh.renderHeightLimit = 360
    mesh.temporalEnabled = true
    let scaled = try frame(105, width: 960)
    _ = try validate(scaled, reset: true)
    try check(mesh.lastTemporal == nil && mesh.lastFrameScaled && !scaled.scaledClean.isEmpty, "double temporal")
    mesh.denoiseEnabled = false
    let temporal = try frame(105, width: 960)
    try check(temporal.report?.splitApplied == true && temporal.report?.highPathLevel == 3 &&
              mesh.lastTemporal?.reset == true, "ordinary temporal lost High")
    mesh.temporalEnabled = false
    mesh.denoiseEnabled = true
    mesh.particlesEnabled = true
    mesh.fogEnabled = true
    _ = try validate(frame(250, width: 960), reset: true)
    try check(mesh.lastFrameDrewParticles && (mesh.lastFog?.afterCompletion().queries ?? 0) > 0, "fog and particles")
    mesh.fogEnabled = false
    print("PASS: fallback, cuts, orbital, native/resize, ordinary temporal High, fog and particles")
    if profile {
        try profileDenoise(film, mesh)
    }
    print("MetalFX ray denoising passed | \(film.edition)")
}

private func measureDenoiseQuality(_ t: Double, raw: [UInt16], spatial: [UInt16], result: [UInt16],
                                   reference: [UInt16], mask: UnsafeMutablePointer<UInt8>) throws {
    func psnr(_ a: [UInt16]) throws -> Double {
        func display(_ u: UInt16) -> Double {
            let v = max(0, Double(Float16(bitPattern: u)))
            return v / (1 + v)
        }
        var sum = 0.0, n = 0
        for i in stride(from: 0, to: a.count, by: 4) where mask[i/4] == 0 {
            for c in 0..<3 {
                let d = display(a[i+c]) - display(reference[i+c])
                sum += d*d
            }
            n += 3
        }
        guard n > 0 && sum.isFinite else { throw PreviewError("Denoise quality reference missing") }
        return 10*log10(Double(n) / max(sum, 1e-12))
    }
    print(String(format: "%.0f s | eligible RGB vs 8 held frames | raw %.3f spatial %.3f denoised %.3f dB",
                 t, try psnr(raw), try psnr(spatial), try psnr(result)))
}

private func profileDenoise(_ film: FilmRenderer, _ mesh: FilmMeshRenderer) throws {
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 2560, height: 1440, mipmapped: false)
    d.storageMode = .private
    d.usage = .renderTarget
    guard let target = mesh.device.makeTexture(descriptor: d) else { throw PreviewError("No denoise profile target") }
    for t: Double in [105, 250] {
        for (height, enabled) in [(1440, false), (1440, true), (720, true)] {
            mesh.renderHeightLimit = height
            mesh.denoiseEnabled = enabled
            var ms = [Double]()
            for i in -3..<21 {
                let gpu = try autoreleasepool {
                    try film.renderFilmRasterAndWait(to: target, filmSeconds: t + Double(i)/60).gpuMilliseconds
                }
                guard gpu > 0, mesh.lastFrameResolution?.height == height,
                      mesh.lastFrameScaled == (height < 1440), mesh.lastTemporal == nil,
                      mesh.rayLighting?.lastReport.splitApplied == !enabled,
                      (mesh.lastDenoise?.afterCompletion().active == true) == enabled else {
                    throw PreviewError("Denoise profile route at \(t)")
                }
                if i >= 0 { ms.append(gpu) }
            }
            ms.sort()
            print(String(format: "%.0f s | High + glass %@ %dp → 1440p | 21 moving GPU p50 %.3f p95 %.3f max %.3f ms",
                         t, enabled ? "MetalFX denoise" : "16 tap", height, ms[10], ms[19], ms[20]))
        }
    }
}
