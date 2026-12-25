import AppKit
import MetalKit
import SwiftUI

private func verifyDemo(_ condition: Bool, _ message: String) throws {
    if !condition { throw PreviewError("Technology HUD: \(message)") }
}

@MainActor private func settleDemo(_ ready: () -> Bool) throws {
    // Cold compilation of the three ray fragments can take over a minute.
    let deadline = Date().addingTimeInterval(180)
    while !ready() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    try verifyDemo(ready(), "worker timeout")
}

private func verifyOrchid(_ result: OrchidResult, device: OrchidDevice) throws {
    print(String(format: "Glass Orchid | %@ | plan %@ | median %.3f ms | PSNR %.5f dB | %d bytes",
                 result.device.rawValue, result.plan, result.milliseconds, result.psnr, OrchidDecoder.payloadBytes))
    try verifyDemo(abs(result.psnr - 32.34565) < 0.05 && result.milliseconds > 0, "texture reconstruction")
    try verifyDemo(result.device == device || result.device == .cpu, "CPU control")
    for image in [result.original, result.decoded, result.errorMap] {
        try verifyDemo(image.width == 512 && image.height == 512, "texture dimensions")
    }
}

@MainActor func checkOrchid(resources: URL) throws {
    var outcome: Result<Void, Error>?
    Task {
        do {
            for device in OrchidDevice.allCases {
                try verifyOrchid(try await OrchidDecoder.run(resources: resources, device: device), device: device)
            }
            outcome = .success(())
        } catch { outcome = .failure(error) }
    }
    try settleDemo { outcome != nil }
    try outcome?.get()
}

/// Render the actual UI at a known logical size without displaying a window.
/// Opt-in screenshots go only to the caller's explicit diagnostic directory.
@MainActor private func captureDemo(_ hud: TechnologyHUD, _ name: String, film: [UInt8]? = nil) throws {
    guard let dir = ProcessInfo.processInfo.environment["BOO_HUD_CAPTURE_DIR"] else { return }
    let shot: CGImage? = film.flatMap { pixels in
        guard let provider = CGDataProvider(data: Data(pixels) as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB)
        else { return nil }
        let width = pixels.count == 2560 * 1440 * 4 ? 2560 : 960
        guard pixels.count == width * (width * 9 / 16) * 4 else { return nil }
        return CGImage(width: width, height: width * 9 / 16, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: space, bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue)],
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
    for (width, height) in (film == nil ? [(960, 540), (480, 270)] : [(960, 540)]) {
        let surface = DemoSurface(hud: hud).background {
            if let shot { Image(decorative: shot, scale: 1).resizable() }
        }.frame(width: CGFloat(width), height: CGFloat(height))
        let renderer = ImageRenderer(content: surface)
        renderer.scale = film == nil ? 2 : 1
        guard let image = renderer.cgImage,
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw PreviewError("HUD image unavailable")
        }
        try data.write(to: URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent("\(name)-\(width).png"))
    }
}

@MainActor func checkTechnologyHUD(renderer: TaipeiRenderer, strings: UiStringsCatalog) throws {
    _ = NSApplication.shared
    try CaptionView.verifyHUDLayout(resourcesURL: renderer.resourcesURL)
    for size in [CGSize(width: 960, height: 540), CGSize(width: 1280, height: 720), CGSize(width: 1920, height: 1080)] {
        let panel = DashboardLayout(in: size)
        let bottom = panel.margin + panel.panelSize.height
        try verifyDemo(panel.contentHeight * panel.scale <= panel.panelSize.height &&
                       bottom + 8 <= size.height - DashboardLayout.barHeight(size.width) - DashboardLayout.barInset(size.height),
                       "dashboard needs scrolling or overlaps the transport at \(size)")
    }
    try FilmMeshRenderer.verifyAutomaticResolutionBudget()
    try verifyDemo(FilmTiming.selfTest(), "frame timing, expiry or missing display timestamps")
    try verifyDemo(FilmPresentationAudit.selfTest(), "timed presentation accounting")
    print("PASS: missing, skipped, duplicate, delayed and out-of-order presentation timestamps, gaps and end frame")
    let film = renderer.filmRenderer
    try film.preloadFilmRaster()
    guard let mesh = film.demoMesh else { throw PreviewError("Missing film mesh") }
    let device = renderer.pipeline.device
    let playhead = SimulatedAudioPlayhead(duration: film.durationSeconds, initialTime: 105)
    renderer.transportClock = FilmTransportClock(playhead: playhead, sampleRate: film.sampleRate, durationSamples: film.durationSamples)
    let view = TaipeiView(frame: NSRect(x: 0, y: 0, width: 960, height: 540), device: device)
    view.isPaused = true
    view.autoResizeDrawable = false
    view.auditHeight = 1440
    view.needsLayout = true
    view.layoutSubtreeIfNeeded()
    try verifyDemo(view.drawableSize == CGSize(width: 2560, height: 1440), "timed output height")
    view.auditHeight = nil
    view.drawableSize = CGSize(width: 960, height: 540)
    renderer.liveView = view
    let hud = TechnologyHUD(renderer: renderer, strings: strings, details: {})
    hud.attach(to: view)
    let menu = NSMenu()
    hud.addMenuItems(to: menu)
    func key(_ code: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags = [], repeating: Bool = false) throws {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
              timestamp: 1, windowNumber: 0, context: nil, characters: chars, charactersIgnoringModifiers: chars,
              isARepeat: repeating, keyCode: code) else { throw PreviewError("Missing key event") }
        view.keyDown(with: event)
    }
    try key(4, "h")
    try verifyDemo(renderer.showOverlay && hud.rows.count == DemoEffect.allCases.count && view.subviews.count == 1,
                   "HUD did not open")
    let visibleRows = DashboardLayout.hardwareRows + DashboardLayout.effectRows
    let controlsInPanel = visibleRows + visibleRows.compactMap(\.comparison)
    try verifyDemo(controlsInPanel.count == hud.rows.count && Set(controlsInPanel) == Set(hud.rows.map(\.id)),
                   "dashboard omitted or duplicated a control")
    try verifyDemo(view.captionView.dashboardOnRight == strings.isRightToLeft, "initial caption side")
    hud.onRight = true
    try verifyDemo(view.captionView.dashboardOnRight == !strings.isRightToLeft, "caption side change")
    hud.onRight = false
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 960, height: 540, mipmapped: false)
    desc.usage = .renderTarget
    desc.storageMode = .shared
    guard let output = device.makeTexture(descriptor: desc) else { throw PreviewError("Missing HUD test target") }
    var controls = FilmLiveControls()
    controls.audioLow = 0.9
    controls.audioMid = 0.7
    controls.audioHigh = 0.8
    controls.audioBeat = 0.85
    controls.audioLevel = 0.95
    func frame(_ seconds: Double, progress: Bool = false) throws -> [UInt8] {
        try autoreleasepool {
            guard let cmd = renderer.pipeline.queue.makeCommandBuffer() else { throw PreviewError("HUD command") }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = output
            pass.colorAttachments[0].loadAction = .dontCare
            pass.colorAttachments[0].storeAction = .store
            let start = ProcessInfo.processInfo.systemUptime
            try film.encodeFilmRaster(cmd, to: pass, filmSeconds: seconds, showOverlay: progress, live: controls)
            let cpu = (ProcessInfo.processInfo.systemUptime - start) * 1000
            let evidence = DemoFrame(mesh: mesh, live: controls)
            cmd.commit()
            cmd.waitUntilCompleted()
            try verifyDemo(cmd.status == .completed, "frame failed: \(String(describing: cmd.error))")
            renderer.demoFrame = evidence.timed((cmd.gpuEndTime - cmd.gpuStartTime) * 1000)
            if progress { renderer.hudTiming?.record(cpuMS: cpu, gpuMS: (cmd.gpuEndTime - cmd.gpuStartTime) * 1000) }
            hud.refresh()
            var bytes = [UInt8](repeating: 0, count: 960 * 540 * 4)
            output.getBytes(&bytes, bytesPerRow: 960 * 4, from: MTLRegionMake2D(0, 0, 960, 540), mipmapLevel: 0)
            return bytes
        }
    }
    let reference = try frame(105)
    let measure = ProcessInfo.processInfo.environment["BOO_HUD_PROFILE"] == "1"
    if measure { try measureDemoRoute(film, name: "raster") }
    try key(34, "i")
    try verifyDemo(hud.level == .full && hud.sizeLine == "960×540 → 960×540", "render dimensions")
    try verifyDemo(hud.statistics.contains { $0.0 == hud.text("presented") && $0.1 == "— fps" }, "invented display FPS")
    try settleDemo { !hud.hardware.isEmpty }
    try verifyDemo(hud.hardware.count >= 12, "capability inventory")
    #if BOO_FILM_TEMPORAL
    let temporalAvailable = mesh.supportsTemporal && mesh.supportsMetalFXSpatial
    try verifyDemo(hud.hardware.contains { $0.name == FilmHardware.temporalName && $0.implemented == temporalAvailable }
                   && hud.rows.contains { $0.id == .temporal && $0.available == temporalAvailable && !$0.enabled && !$0.active },
                   "temporal availability or default")
    let denoiseAvailable = mesh.supportsDenoise && hud.rows.contains { $0.id == .rays && $0.available }
    try verifyDemo(hud.hardware.contains { $0.name == FilmHardware.denoiseName && $0.implemented == denoiseAvailable }
                   && hud.rows.contains { $0.id == .denoise && $0.available == denoiseAvailable && !$0.enabled && !$0.active },
                   "denoising availability or default")
    func denoiseLine() -> TechnologyLine? {
        let lines = technologies(for: renderer.pipeline, resourcesURL: renderer.resourcesURL, strings: strings,
                                 snapshot: renderer.liveSnapshot(), runProbes: false)
        return lines.first { $0.technology == hud.text("denoise") }
    }
    if !denoiseAvailable {
        hud.set(.denoise, true)
        try verifyDemo(!mesh.denoiseEnabled && denoiseLine()?.status == hud.unavailable, "unsupported denoise switch")
    }
    try verifyDemo(hud.hardware.contains { $0.name == FilmHardware.interpolationName &&
                       $0.implemented == mesh.supportsInterpolation } &&
                   hud.rows.contains { $0.id == .interpolation && $0.available == mesh.supportsInterpolation &&
                       !$0.enabled && !$0.active }, "interpolation availability or default")
    #endif
    print("Device \(hud.deviceName) | \(hud.hardware.filter(\.supported).count)/\(hud.hardware.count) supported | \(hud.hardware.filter { $0.supported && $0.implemented }.count) in build")
    let dashboard = try frame(105, progress: true)
    try verifyDemo(renderer.hudTiming?.snapshot().gpuMS != nil && renderer.hudTiming?.snapshot().displayFPS == nil,
                   "offscreen measurement is not presentation")
    try verifyDemo(try frame(105) == reference, "progress contaminated the clean frame")
    try captureDemo(hud, "hud", film: dashboard)
    #if BOO_FILM_CLEAN
    try key(31, "o")
    try key(31, "o", repeating: true)
    guard let feed = mesh.cleanFeed else { throw PreviewError("O did not enable clean output") }
    try verifyDemo(hud.rows.contains { $0.id == .clean && $0.enabled && !$0.active }, "premature XPC badge")
    try verifyDemo(try frame(105, progress: true) == dashboard, "XPC changed the displayed film")
    try settleDemo { feed.status.failure != nil || feed.needsHeldFrame || feed.status.active }
    if feed.needsHeldFrame { _ = try frame(105, progress: true) }
    try settleDemo { feed.status.failure != nil || feed.status.active }
    hud.refresh()
    try verifyDemo(hud.rows.contains { $0.id == .clean && $0.active }, feed.status.failure ?? "missing XPC badge")
    let report = technologies(for: renderer.pipeline, resourcesURL: renderer.resourcesURL, strings: strings,
                              snapshot: renderer.liveSnapshot(), runProbes: false)
    try verifyDemo(report.contains { $0.technology.hasSuffix("XPC") && $0.status == hud.active &&
        $0.evidence.contains("960×540") && $0.evidence.contains("ACK") }, "missing Technologies evidence")
    try key(31, "o")
    try verifyDemo(mesh.cleanFeed == nil && feed.publisher == nil, "clean output still attached")
    print("PASS: O, key repeat, XPC acknowledgement, Technologies and unchanged HUD pixels")
    #endif
    try key(48, "\t")
    try verifyDemo(hud.level == .compact && renderer.hudMinimized, "compact HUD")
    try verifyDemo(view.captionView.dashboardOnRight == nil, "caption area after minimizing HUD")
    _ = try frame(105)
    try captureDemo(hud, "compact", film: reference)
    #if BOO_FILM_CLEAN
    hud.set(.clean, true)
    hud.reset()
    try verifyDemo(mesh.cleanFeed == nil && hud.rows.contains { $0.id == .clean && !$0.enabled }, "reset XPC")
    #endif
    hud.onRight = true
    try key(48, "\t")
    try verifyDemo(hud.level == .tab && renderer.hudMinimized, "nested tab")
    try captureDemo(hud, "tab", film: reference)
    hud.onRight = false
    try key(50, String(UnicodeScalar(96)))
    try verifyDemo(!renderer.hudMinimized && menu.items.contains { $0.action == #selector(TechnologyHUD.fullScreen) },
                   "restore HUD or full-screen menu")
    let output1440 = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 2560, height: 1440, mipmapped: false)
    let captureScaling = ProcessInfo.processInfo.environment["BOO_HUD_CAPTURE_DIR"] != nil
    output1440.storageMode = captureScaling ? .shared : .private
    output1440.usage = .renderTarget
    guard let canvas = device.makeTexture(descriptor: output1440) else { throw PreviewError("Resolution test") }
    func scaleLine() throws -> TechnologyLine {
        let lines = technologies(for: renderer.pipeline, resourcesURL: renderer.resourcesURL, strings: strings,
                                 snapshot: renderer.liveSnapshot(), runProbes: false)
        let title = strings.text("mac.demo.spatialFX", fallback: "Spatial MetalFX")
        guard let line = lines.first(where: { $0.technology == title }) else { throw PreviewError("Missing scaler evidence") }
        return line
    }
    do {
        var measured = renderer.liveSnapshot()
        measured.displayMaxHz = 120
        measured.displayEDR = (1, 4)
        measured.timing = FilmTiming.Stats(renderFPS: 60, displayFPS: 60, cpuMS: 2, gpuMS: 11, gpuP95: 12.5)
        let lines = technologies(for: renderer.pipeline, resourcesURL: renderer.resourcesURL, strings: strings,
                                 snapshot: measured, runProbes: false)
        let contents = lines.map { "\($0.technology) \($0.status) \($0.evidence)" }.joined(separator: "\n")
        let windowsTerms = ["Direct3D", "DXR", "CUDA", "DLSS", "NVIDIA", "OpenVINO", "Spout", "MSIX", "Windows"]
        try verifyDemo(!windowsTerms.contains { contents.localizedCaseInsensitiveContains($0) },
                       "Mac technologies contain a Windows technology")
        try verifyDemo(lines.contains { $0.status == "120 Hz max" && $0.evidence.contains("SDR") } &&
                       lines.contains { $0.status == "p95 12.50 ms" && $0.evidence.contains("75%") },
                       "display output and GPU frame budget are not reported separately")
    }
    func resolutionFrame(_ height: Int) throws {
        let result = try film.renderFilmRasterAndWait(to: canvas, filmSeconds: 105)
        renderer.demoFrame = DemoFrame(mesh: mesh, live: FilmLiveControls()).timed(result.gpuMilliseconds)
        hud.refresh()
        let dims = renderer.demoFrame?.resolution
        try verifyDemo(dims?.height == height && dims?.width == height * 16 / 9 && dims?.outputHeight == 1440
                       && dims?.outputWidth == 2560, "resolution \(height)")
        // The attached view is still 960×540. Reporting its plan would lose
        // the completed command's 1440p output and the true scaling route.
        let live = renderer.liveSnapshot().live
        let fx = mesh.lastFrameScaled
        let fallback = height < 1440 && !fx
        try verifyDemo(live?.internalHeight == height && live?.outputHeight == 1440 &&
                       live?.scaledWithMetalFX == fx && live?.scaledWithoutMetalFX == fallback,
                       "completed resolution \(height)")
        #if BOO_FILM_TEMPORAL
        let temporal = mesh.lastTemporal != nil
        try verifyDemo(renderer.demoFrame?.temporal == temporal && (!temporal || fx) &&
                       hud.rows.contains { $0.id == .temporal && $0.active == temporal } &&
                       hud.rows.contains { $0.id == .metalFX && $0.active == (fx && !temporal) },
                       "spatial and temporal badges disagree with completed frame")
        #else
        try verifyDemo(hud.rows.contains { $0.id == .metalFX && $0.active == fx }, "HUD scaler activity")
        #endif
        if mesh.supportsMetalFXSpatial {
            let line = try scaleLine()
            let key: String
            if !film.useMetalFX {
                key = fallback ? "disabled_scaled" : "disabled"
                try verifyDemo(!fx && line.status == strings.text("mac.tech.status_disabled", fallback: "Disabled"),
                               "disabled scaler status")
            } else if fallback {
                key = "unavailable_scaled"
                try verifyDemo(line.status.contains("Catmull-Rom"), "missing Catmull-Rom fallback")
            } else {
                key = fx ? "scaled" : "native"
            }
            let expected = strings.format("mac.tech.ev.metalfx_" + key, fallback: "",
                                          ["in": String(height), "out": "1440"])
            try verifyDemo(!expected.isEmpty && line.evidence == expected, "Technologies scaler \(key)")
        }
    }
    for height in TechnologyHUD.heights {
        hud.setLimit(height)
        try verifyDemo(renderer.liveSnapshot().live == nil, "resolution published before completion")
        if mesh.supportsMetalFXSpatial {
            let waiting = strings.text("mac.tech.ev.render_waiting", fallback: "Waiting for the first film frame")
            try verifyDemo(try scaleLine().evidence == waiting, "stale scaler report after a resolution change")
        }
        try resolutionFrame(height)
        print("Resolution \(height * 16 / 9)×\(height) → 2560×1440 | MetalFX \(mesh.lastFrameScaled)")
        if height == 720 && mesh.supportsMetalFXSpatial {
            hud.set(.metalFX, false)
            try resolutionFrame(720)
            hud.set(.metalFX, true)
            // Exercise the actual >2× rejection in resolutionPlan without
            // disabling MetalFX or injecting a synthetic frame report.
            film.renderHeightLimit = 540
            try resolutionFrame(540)
            try verifyDemo(!mesh.lastFrameScaled && film.useMetalFX, "invalid scaling ratio accepted")
        }
    }
    _ = try frame(105)
    try verifyDemo(mesh.lastFrameResolution?.height == 540, "manual limit exceeded drawable")
    hud.reset()
    try verifyDemo(film.renderHeightLimit == nil, "Auto resolution")
    #if BOO_FILM_TEMPORAL
    func interpolationLine(_ snapshot: TechnologySnapshot) -> TechnologyLine? {
        technologies(for: renderer.pipeline, resourcesURL: renderer.resourcesURL, strings: strings,
                     snapshot: snapshot, runProbes: false).first { $0.technology == hud.text("interpolation") }
    }
    hud.set(.interpolation, true)
    try verifyDemo(renderer.interpolationEnabled == mesh.supportsInterpolation &&
                   hud.rows.contains { $0.id == .interpolation && $0.enabled == mesh.supportsInterpolation && !$0.active },
                   "premature interpolation badge")
    if mesh.supportsInterpolation {
        var simulated = renderer.liveSnapshot()
        try verifyDemo(interpolationLine(simulated)?.status == hud.text("idle"), "offscreen interpolation claim")
        // These constructed snapshots check presentation labels only. The
        // separate live gate must see real drawable callbacks to claim use.
        simulated.filmPlaying = true
        simulated.interpolationHz = 240
        simulated.interpolationNative = 123
        simulated.interpolationGenerated = 111
        try verifyDemo(interpolationLine(simulated)?.status != hud.active, "stale interpolation count")
        simulated.interpolationActive = true
        let line = interpolationLine(simulated)
        try verifyDemo(line?.status == hud.active && line?.evidence.contains("123") == true &&
                       line?.evidence.contains("111") == true && line?.evidence.contains("240 Hz") == true,
                       "split presentation counters")
        simulated.interpolationHz = 60
        try verifyDemo(interpolationLine(simulated)?.status == hud.text("idle") &&
                       simulated.interpolationDetail(strings) == "≥120 Hz", "60 Hz bypass")
        simulated.interpolationHz = 240
        simulated.rayMode = .rays
        try verifyDemo(!simulated.interpolationLive, "ray bypass")
        simulated.rayMode = .raster
        #if BOO_FILM_CODEC
        simulated.hardwareCodec = .idle
        try verifyDemo(!simulated.interpolationLive, "hardware codec bypass")
        simulated.hardwareCodec = nil
        #endif
        simulated.filmPlaying = false
        try verifyDemo(!simulated.interpolationLive, "pause bypass")
        hud.set(.interpolation, false)
        try verifyDemo(!renderer.interpolationEnabled, "interpolation disable")
        hud.set(.interpolation, true)
        hud.reset()
        try verifyDemo(!renderer.interpolationEnabled && !mesh.interpolate &&
                       hud.rows.contains { $0.id == .interpolation && !$0.enabled && !$0.active }, "interpolation reset")
        print("PASS: frame interpolation switch, simulated presentation labels, stale evidence, bypass and reset")
    } else {
        try verifyDemo(interpolationLine(renderer.liveSnapshot())?.status == hud.unavailable, "unsupported interpolation")
    }
    func temporalLine() throws -> TechnologyLine {
        let lines = technologies(for: renderer.pipeline, resourcesURL: renderer.resourcesURL, strings: strings,
                                 snapshot: renderer.liveSnapshot(), runProbes: false)
        guard let line = lines.first(where: { $0.technology == hud.text("temporal") }) else {
            throw PreviewError("Missing temporal scaler evidence")
        }
        return line
    }
    if temporalAvailable {
        hud.setLimit(1080)
        hud.set(.metalFX, false)
        hud.set(.temporal, true)
        try verifyDemo(try mesh.temporalEnabled && film.useMetalFX && renderer.demoFrame == nil &&
                       temporalLine().status != hud.active, "temporal dependency or premature activation")
        try resolutionFrame(1080)
        let activeLine = try temporalLine()
        let comparisonLine = try scaleLine()
        try verifyDemo(renderer.demoFrame?.temporal == true && activeLine.status == hud.active &&
                       activeLine.evidence.contains("1080p") && activeLine.evidence.contains("1440p") &&
                       comparisonLine.status.contains(hud.text("temporal")), "temporal scaler route")
        if captureScaling {
            var data = [UInt8](repeating: 0, count: 2560 * 1440 * 4)
            canvas.getBytes(&data, bytesPerRow: 2560 * 4, from: MTLRegionMake2D(0, 0, 2560, 1440), mipmapLevel: 0)
            try captureDemo(hud, "temporal", film: data)
        }
        hud.setLimit(1440)
        try verifyDemo(try temporalLine().status != hud.active, "stale temporal report after resize")
        try resolutionFrame(1440)
        try verifyDemo(try temporalLine().status == hud.text("idle") && mesh.lastTemporal == nil, "native temporal bypass")
        film.renderHeightLimit = 540
        try resolutionFrame(540)
        try verifyDemo(try temporalLine().status.contains("Catmull-Rom"), "temporal unsupported ratio")
        hud.setLimit(720)
        try resolutionFrame(720)
        try verifyDemo(mesh.lastTemporal != nil, "temporal restoration at 2×")
        hud.set(.temporal, false)
        try resolutionFrame(720)
        try verifyDemo(film.useMetalFX && mesh.lastFrameScaled && mesh.lastTemporal == nil, "spatial restoration")
        hud.set(.temporal, true)
        hud.set(.metalFX, false)
        try resolutionFrame(720)
        try verifyDemo(!mesh.temporalEnabled && !mesh.lastFrameScaled, "temporal left on without spatial fallback")
        hud.set(.temporal, true)
        hud.reset()
        try verifyDemo(!mesh.temporalEnabled && film.renderHeightLimit == nil && renderer.demoFrame == nil, "temporal reset")
        print("PASS: temporal MetalFX, 1080p and 720p, native bypass, Catmull-Rom, spatial and default restore")
    } else {
        hud.set(.temporal, true)
        try verifyDemo(try !mesh.temporalEnabled && temporalLine().status == hud.unavailable, "unsupported temporal switch")
    }
    #endif
    #if BOO_FILM_SHADING
    func shadingLine() -> TechnologyLine? {
        let lines = technologies(for: renderer.pipeline, resourcesURL: renderer.resourcesURL, strings: strings,
                                 snapshot: renderer.liveSnapshot(), runProbes: false)
        return lines.first { $0.technology == hud.text("shading") }
    }
    hud.set(.shading, true)
    try verifyDemo(shadingLine()?.status != hud.active && renderer.demoFrame == nil, "premature neural grade")
    let graded = try frame(105)
    try verifyDemo(graded != reference && shadingLine()?.status == hud.active &&
                   shadingLine()?.evidence.contains("PSNR") == true, "neural shading in Technologies")
    try verifyDemo(hud.rows.contains { $0.id == .shading && $0.active && $0.detail.contains("dB") },
                   "missing neural shading score")
    try captureDemo(hud, "neural-grade", film: graded)
    hud.set(.shadingSplit, true)
    let compared = try frame(105)
    try verifyDemo(compared != graded && compared != reference && shadingLine()?.evidence.contains("A/B") == true &&
                   hud.rows.contains { $0.id == .shadingSplit && $0.active }, "neural shading comparison")
    try captureDemo(hud, "neural-split", film: compared)
    _ = try frame(298)
    try verifyDemo(shadingLine()?.status != hud.active && renderer.demoFrame?.shading == nil &&
                   !hud.rows.contains { ($0.id == .shading || $0.id == .shadingSplit) && $0.active },
                   "stale orbital grade")
    hud.set(.shadingSplit, false)
    try verifyDemo(try frame(105) == graded, "comparison lost underlying neural grade")
    hud.set(.shading, false)
    try verifyDemo(try frame(105) == reference && shadingLine()?.status != hud.active, "neural grade disable")
    hud.set(.shadingSplit, true)
    try verifyDemo(try frame(105) == compared, "standalone comparison")
    try verifyDemo(hud.rows.contains { $0.id == .shading && $0.active && $0.enabled } &&
                   renderer.demoFrame?.shading?.tensor == renderer.pipeline.usesNeuralCaustics,
                   "incorrect comparison route or inactive neural network")
    hud.set(.shadingSplit, false)
    try verifyDemo(try frame(105) == reference, "standalone comparison restore")
    hud.set(.shading, true)
    hud.setLimit(1080)
    try resolutionFrame(1080)
    try verifyDemo(renderer.demoFrame?.shading?.pixels == 1920 * 1080, "grade did not precede scaling")
    hud.reset()
    try verifyDemo(try frame(105) == reference && !mesh.shadingRequest.requested, "neural grade reset")
    print("PASS: completed neural grade and comparison, pre-scale PSNR, Technologies, orbital idle and exact restores")
    func cacheLine() -> TechnologyLine? {
        let lines = technologies(for: renderer.pipeline, resourcesURL: renderer.resourcesURL, strings: strings,
                                 snapshot: renderer.liveSnapshot(), runProbes: false)
        return lines.first { $0.technology == hud.text("cache") }
    }
    hud.set(.cache, true)
    try verifyDemo(cacheLine()?.status != hud.active && renderer.demoFrame == nil, "premature cache report")
    try verifyDemo(try frame(105) == reference && cacheLine()?.status == hud.active &&
                   cacheLine()?.evidence.contains("Adam #1") == true, "cache changed normal image or lost count")
    try verifyDemo(hud.rows.contains { $0.id == .cache && $0.active && $0.detail.contains("dB") }, "cache score")
    hud.set(.shading, true)
    try verifyDemo(try frame(105) == graded && renderer.demoFrame?.cache?.step == 2, "grade and cache conflict")
    hud.set(.shadingSplit, true)
    try verifyDemo(try frame(105) == compared && renderer.demoFrame?.cache?.step == 3, "grade split and cache")
    hud.set(.cacheSplit, true)
    try verifyDemo(!mesh.shadingRequest.split && mesh.shadingRequest.enabled && mesh.cacheRequest.split,
                   "concurrent split selection")
    var learning = try frame(105)
    for _ in 0..<30 { learning = try frame(105) }
    try verifyDemo(learning != compared && learning != reference && renderer.demoFrame?.cache?.step == 34 &&
                   renderer.demoFrame?.shading == nil && cacheLine()?.evidence.contains("A/B") == true &&
                   hud.rows.contains { $0.id == .cacheSplit && $0.active }, "cache comparison evidence")
    try captureDemo(hud, "cache-split", film: learning)
    _ = try frame(298)
    try verifyDemo(cacheLine()?.status != hud.active && renderer.demoFrame?.cache == nil, "orbital cache badge")
    hud.set(.cacheSplit, false)
    try verifyDemo(try frame(105) == graded && renderer.demoFrame?.cache?.step == 35, "restore after cache solo")
    hud.set(.cache, false)
    hud.set(.shading, false)
    try verifyDemo(try frame(105) == reference && cacheLine()?.status != hud.active, "cache off")
    hud.set(.cacheSplit, true)
    try verifyDemo(try frame(105) != reference && renderer.demoFrame?.cache?.step == 36, "standalone cache solo")
    hud.set(.shadingSplit, true)
    try verifyDemo(!mesh.cacheRequest.requested && (try frame(105)) == compared, "switching comparison views")
    hud.reset()
    hud.set(.cache, true)
    try verifyDemo(try frame(105) == reference && renderer.demoFrame?.cache?.step == 1, "reset cache weights")
    hud.reset()
    print("PASS: cache training, PSNR and step, exclusive comparisons, restore and reset")
    #endif
    try key(45, "N", .shift)
    try verifyDemo(hud.comparing && !playhead.isPlaying && playhead.currentTime == 105, "Shift-N changed act")
    for device in OrchidDevice.allCases {
        if device != .neural { hud.runComparison(device) }
        try settleDemo { !hud.running }
        guard let result = hud.result else { throw PreviewError("Missing texture result") }
        try verifyOrchid(result, device: device)
        if device == .neural { try captureDemo(hud, "orchid") }
    }
    try key(53, "\u{1b}")
    try verifyDemo(playhead.isPlaying && !hud.comparing && playhead.currentTime == 105, "resume after comparison")
    let revision = renderer.demoRevision
    renderer.stepBack(nil)
    renderer.stepForward(nil)
    try verifyDemo(renderer.demoRevision == revision && playhead.currentTime == 105, "refused steps reset playback")
    renderer.togglePlayPause()
    hud.toggleComparison()
    hud.toggleComparison()
    try verifyDemo(!playhead.isPlaying && !hud.comparing, "paused comparison or cancellation")
    for effect in [DemoEffect.bloom, .grade, .focus, .particles, .reactive, .hijack] {
        let before = effect != .hijack
        var changed = false
        for t: Double in [105, 154, 213, 250, 16] {
            let baseline = t == 105 ? reference : try frame(t)
            hud.set(effect, !before)
            let other = try frame(t)
            hud.set(effect, before)
            let restored = try frame(t)
            try verifyDemo(restored == baseline, "\(effect.rawValue) left stale pixels at \(t)")
            if other != baseline {
                let delta = zip(other, baseline).reduce(0) { $0 + ($1.0 == $1.1 ? 0 : 1) }
                print("\(effect.rawValue) | \(t)s | changed \(delta) channel bytes, exact restore")
                changed = true
                break
            }
        }
        try verifyDemo(changed, "\(effect.rawValue) did not affect any checked cue")
    }
    if film.usesFilmTensorCaustics {
        defer { mesh.resetLiveBudgetForGate() }
        hud.set(.caustics, false)
        _ = try frame(105)
        try verifyDemo(!mesh.usesMetal4TensorCaustics, "scalar")
        if mesh.supportsMetalFXSpatial {
            let scene = film.sceneState(at: 105).id
            for _ in 0..<30 { _ = film.recordFilmGpuTime(sceneID: scene, outputHeight: 1440, gpuMs: 19) }
            let scalar = film.liveFilmState(outputWidth: 2560, outputHeight: 1440, filmSeconds: 105)
            try verifyDemo(scalar?.scaledWithMetalFX == true && scalar?.internalHeight == 900, "scaler")
            for i in 0..<30 {
                if let f = mesh.beginLiveFrame(sceneID: scene, outputHeight: 1440) {
                    mesh.recordMeasuredGpuTime(f, gpuMs: 19)
                }
                if i == 0 {
                    try verifyDemo(film.liveFilmState(outputWidth: 2560, outputHeight: 1440, filmSeconds: 105)?.internalHeight == 1080,
                                   "live scaler inherited the offscreen cap")
                }
            }
            let live = film.liveFilmState(outputWidth: 2560, outputHeight: 1440, filmSeconds: 105)
            try verifyDemo(live?.scaledWithMetalFX == true && live?.internalHeight == 900, "live scaler")
            hud.set(.metalFX, false)
            try verifyDemo(film.liveFilmState(outputWidth: 2560, outputHeight: 1440, filmSeconds: 105)?.scaledWithMetalFX == false,
                           "scaler disabled")
        }
        hud.reset()
        let returned = try frame(105)
        try verifyDemo(mesh.usesMetal4TensorCaustics && returned == reference, "tensor restore")
        try verifyDemo(film.liveFilmState(outputWidth: 2560, outputHeight: 1440, filmSeconds: 105)?.internalHeight == 1440,
                       "experimental samples changed the regular render budget")
    }
    #if BOO_FILM_DIRECTOR
    hud.set(.director, true)
    _ = try frame(154)
    try settleDemo { film.director?.isBusy != true }
    _ = try frame(154.05)
    try verifyDemo(film.director?.status == .active, "director")
    hud.set(.director, false)
    #endif
    #if BOO_FILM_CODEC
    hud.set(.codec, true)
    try verifyDemo(film.codec != nil, "codec enable")
    hud.set(.hijack, true)
    _ = try frame(250)
    hud.set(.codec, false)
    try verifyDemo(film.codec == nil && renderer.enableSignalHijack, "codec shader fallback")
    hud.set(.hijack, false)
    #endif
    if hud.rows.contains(where: { $0.id == .rays && $0.available }) {
        #if BOO_FILM_FOG
        hud.set(.fog, true)
        try verifyDemo(mesh.fogEnabled && renderer.demoRayPreparing && renderer.demoRayGlass, "fog preparation")
        hud.set(.fog, false)
        try verifyDemo(!mesh.fogEnabled && renderer.demoRayMode == .raster && !renderer.demoRayGlass,
                       "fog warmup cancellation")
        #endif
        #if BOO_FILM_TEMPORAL
        if denoiseAvailable {
            hud.set(.denoise, true)
            try verifyDemo(mesh.denoiseEnabled && renderer.demoRayPreparing && renderer.demoRayMode == .spatial &&
                           denoiseLine()?.status == hud.text("idle"), "denoising preparation")
            hud.set(.denoise, false)
            try verifyDemo(!mesh.denoiseEnabled && renderer.demoRayMode == .raster, "denoising warmup cancellation")
            hud.set(.denoise, true)
            hud.reset()
            try verifyDemo(!mesh.denoiseEnabled && renderer.demoRayMode == .raster, "denoising reset")
        }
        #endif
        hud.set(.spatial, true)
        hud.set(.glass, true)
        try verifyDemo(renderer.demoRayMode == .spatial && renderer.demoRayGlass, "glass dropped spatial request")
        hud.set(.rays, false)
        try verifyDemo(renderer.demoRayMode == .raster && !renderer.demoRayGlass && mesh.rayLighting == nil,
                       "warmup cancellation")
        hud.set(.glass, true)
        try settleDemo { !renderer.demoRayPreparing }
        guard let ray = mesh.rayLighting else { throw PreviewError("Ray preparation failed") }
        try verifyDemo(ray.traceGlass && renderer.demoRayMode == .rays, "glass dependency")
        func glassLine() -> TechnologyLine? {
            let lines = technologies(for: renderer.pipeline, resourcesURL: renderer.resourcesURL, strings: strings,
                                     snapshot: renderer.liveSnapshot(), runProbes: false)
            return lines.first { $0.technology == hud.text("glass") }
        }
        try verifyDemo(glassLine()?.status != hud.active, "premature glass badge")
        let glass = try frame(105)
        try verifyDemo(hud.rows.contains { $0.id == .glass && $0.active && $0.detail.contains("PSRay") },
                       "glass missing from HUD")
        try verifyDemo(glassLine()?.status == hud.active && glassLine()?.evidence.contains("PSRay") == true,
                       "glass missing from Technologies")
        try captureDemo(hud, "ray-glass", film: glass)
        if measure { try measureDemoRoute(film, name: "rays + glass") }
        hud.set(.glass, false)
        try verifyDemo(!ray.traceGlass && renderer.demoRayMode == .rays && (try frame(105)) != glass,
                       "glass disable")
        var previous = reference
        for effect in [DemoEffect.rays, .path, .spatial] {
            hud.set(effect, true)
            let pixels = try frame(105)
            guard let evidence = renderer.demoFrame else { throw PreviewError("Missing ray evidence") }
            try verifyDemo(evidence.rays && evidence.paths == (effect != .rays) && evidence.spatial == (effect == .spatial),
                           "unexpected ray route \(effect.rawValue)")
            try verifyDemo(pixels != previous, "no difference for \(effect.rawValue)")
            print(String(format: "%@ | %d opaque ray batches | 540p GPU %.2f ms", effect.rawValue, evidence.batches, evidence.gpuMS))
            if measure { try measureDemoRoute(film, name: effect.rawValue) }
            previous = pixels
        }
        #if BOO_FILM_TEMPORAL
        if denoiseAvailable && ray.splitResolve != nil {
            hud.set(.spatial, false)
            if temporalAvailable { hud.set(.temporal, true) }
            let priorFX = film.useMetalFX
            hud.set(.denoise, true)
            try verifyDemo(mesh.denoiseEnabled && !mesh.temporalEnabled && film.useMetalFX == priorFX &&
                           renderer.demoRayMode == .spatial && renderer.demoFrame == nil &&
                           denoiseLine()?.status == hud.text("idle"), "denoising dependencies or premature activity")
            let filtered = try frame(105)
            guard let report = renderer.demoFrame?.denoise, report.active, report.reset else {
                throw PreviewError("Missing denoising evidence")
            }
            try verifyDemo(filtered != previous && renderer.demoFrame?.paths == true &&
                           hud.rows.contains { $0.id == .denoise && $0.active && $0.detail.contains(String(report.changed)) } &&
                           hud.rows.contains { $0.id == .spatial && $0.enabled && !$0.active } &&
                           denoiseLine()?.status == hud.active && denoiseLine()?.evidence.contains("\(report.changed)/\(report.eligible)") == true,
                           "denoising image, HUD or Technologies")
            try captureDemo(hud, "denoise", film: filtered)
            mesh.denoiser?.forceFallback = true
            let fallback = try frame(105)
            mesh.denoiser?.forceFallback = false
            try verifyDemo(fallback == previous && renderer.demoFrame?.denoise == nil && renderer.demoFrame?.spatial == true &&
                           hud.rows.contains { $0.id == .denoise && $0.enabled && !$0.active && $0.detail == "16×" } &&
                           denoiseLine()?.status.contains(hud.text("spatial")) == true, "denoising spatial fallback")
            if ray.splitResolve?.supportsHistory == true {
                hud.set(.held, true)
                hud.set(.denoise, false)
                hud.set(.denoise, true)
                let saved = controls
                controls = FilmLiveControls(held: true)
                _ = try frame(105)
                try verifyDemo(mesh.denoiseEnabled && mesh.heldEnabled && renderer.demoFrame?.historySamples == 1 &&
                               renderer.demoFrame?.denoise == nil && denoiseLine()?.status == hud.text("idle"),
                               "denoising held bypass")
                controls = saved
                _ = try frame(105)
                try verifyDemo(renderer.demoFrame?.denoise?.active == true && renderer.demoFrame?.denoise?.reset == true,
                               "denoising restart after held frame")
                hud.set(.held, false)
            }
            if temporalAvailable {
                hud.set(.temporal, true)
                try verifyDemo(!mesh.denoiseEnabled && mesh.temporalEnabled, "double temporal processing")
                hud.set(.denoise, true)
            }
            hud.set(.spatial, false)
            try verifyDemo(!mesh.denoiseEnabled && renderer.demoRayMode == .path, "denoise without spatial guides")
            hud.set(.spatial, true)
            try verifyDemo(try frame(105) == previous, "spatial after denoising")
            print("PASS: ray denoising Δ \(report.changed)/\(report.eligible) px, dependencies, bypass and exact 16× restore")
        }
        #endif
        if ray.splitResolve?.supportsHistory == true {
            hud.set(.held, true)
            try verifyDemo(mesh.heldEnabled && ray.highDiffusePath && ray.splitGuides, "held dependencies")
            let moving = try frame(105)
            try verifyDemo(moving == previous && !mesh.canRefine, "paused mode changed moving samples")
            let saved = controls
            controls = FilmLiveControls(held: true)
            let firstHeld = try frame(105)
            try verifyDemo(try frame(105) != firstHeld && mesh.canRefine, "missing held refinement")
            try verifyDemo(hud.rows.contains { $0.id == .held && $0.active && $0.detail == "2 SPP" },
                           "held sample badge")
            if measure { try measureDemoRoute(film, name: "held", held: true) }
            renderer.resetDemoEvidence()
            try verifyDemo(mesh.historySamples == 0 && !mesh.canRefine, "seek survived")
            try verifyDemo(try frame(105) == firstHeld, "held restart")
            hud.set(.held, false)
            controls = saved
            try verifyDemo(try frame(105) == moving && !mesh.heldEnabled && mesh.historySamples == 0, "held exit")
            print("PASS: held switch, 2 SPP, seek restart, exact moving restore")
        }
        hud.set(.glass, true)
        try verifyDemo(try frame(105) != previous && renderer.demoFrame?.spatial == true &&
                       (renderer.demoFrame?.glassBatches ?? 0) > 0, "spatial glass")
        #if BOO_FILM_SHADING
        let beforeGrade = try frame(105)
        hud.set(.shading, true)
        try verifyDemo(try frame(105) != beforeGrade && renderer.demoFrame?.shading != nil &&
                       renderer.demoFrame?.spatial == true && (renderer.demoFrame?.glassBatches ?? 0) > 0,
                       "neural shading with spatial resolve and ray glass")
        hud.set(.shading, false)
        try verifyDemo(try frame(105) == beforeGrade, "neural shading changed ray glass after disable")
        print("PASS: neural shading after ray glass and spatial High with exact restore")
        #endif
        if measure { try measureDemoRoute(film, name: "spatial + glass") }
        _ = try frame(298)
        try verifyDemo(renderer.demoFrame?.rays == false && renderer.demoFrame?.particles == false &&
                       renderer.demoFrame?.glassBatches == 0 && renderer.demoFrame?.caustics == false,
                       "stale badges on orbital cutaway")
        _ = try frame(250)
        try verifyDemo(renderer.demoFrame?.spatial == true, "split did not resume after orbital cutaway")
        ray.forceFallback = true
        try verifyDemo(try frame(105) == reference, "glass fallback changed raster")
        try verifyDemo(hud.rows.contains { $0.id == .glass && $0.enabled && !$0.active && $0.detail == "Raster" },
                       "glass fallback badge")
        try verifyDemo(glassLine()?.status != hud.active && glassLine()?.evidence == "Raster", "glass fallback details")
        print("PASS: primary glass, spatial compatibility, Technologies and exact raster fallback")
        try verifyDemo(renderer.demoFrame?.rays == false && renderer.demoFrame?.spatial == false, "ray fallback badge")
        ray.forceFallback = false
        hud.set(.path, false)
        try verifyDemo(!ray.highDiffusePath && !ray.splitGuides && ray.traceGlass, "path dependencies")
        #if BOO_FILM_FOG
        func fogLine() -> TechnologyLine? {
            let lines = technologies(for: renderer.pipeline, resourcesURL: renderer.resourcesURL, strings: strings,
                                     snapshot: renderer.liveSnapshot(), runProbes: false)
            return lines.first { $0.technology == strings.text("mac.tech.row.froxel_fog", fallback: "") }
        }
        let analytic = try frame(250)
        renderer.demoFogFailed = true
        hud.set(.fog, true)
        try verifyDemo(!mesh.fogEnabled && fogLine()?.status == hud.unavailable, "unavailable fog")
        renderer.demoFogFailed = false
        hud.set(.fog, true)
        try verifyDemo(renderer.demoFrame == nil && fogLine()?.status != hud.active, "premature fog badge")
        let mist = try frame(250)
        try verifyDemo(mist != analytic && (renderer.demoFrame?.fog?.queries ?? 0) > 0 &&
                       hud.rows.contains { $0.id == .fog && $0.active } && fogLine()?.status == hud.active,
                       "fog evidence and image")
        try captureDemo(hud, "fog", film: mist)
        _ = try frame(85)
        try verifyDemo(renderer.demoFrame?.fog?.queries == 0 && renderer.demoFrame?.fog?.harbor == true &&
                       fogLine()?.status == hud.active, "harbor skylight")
        _ = try frame(105)
        try verifyDemo(renderer.demoFrame?.fog == nil && renderer.demoFrame?.fogFallback == false &&
                       fogLine()?.status != hud.active, "fog reported outside cue")
        ray.fog?.forceAllocationFailure = true
        try verifyDemo(try frame(250) == analytic && renderer.demoFrame?.fogFallback == true &&
                       fogLine()?.evidence.contains(hud.text("analyticFog")) == true &&
                       hud.rows.contains { $0.id == .fog && !$0.active && $0.detail == hud.text("analyticFog") },
                       "fog fallback")
        ray.fog?.forceAllocationFailure = false
        try verifyDemo(try frame(250) == mist && fogLine()?.status == hud.active, "fog retry")
        hud.set(.glass, false)
        try verifyDemo(!mesh.fogEnabled, "fog without glass")
        hud.set(.fog, true)
        try verifyDemo(mesh.fogEnabled && ray.traceGlass, "glass not restored for fog")
        print("PASS: fog with primary glass, harbor skylight, idle, analytic fallback and retry")
        #endif
        hud.set(.rays, false)
        try verifyDemo(!renderer.demoRayGlass, "orphaned glass switch")
        #if BOO_FILM_FOG
        try verifyDemo(!mesh.fogEnabled, "orphaned fog switch")
        #endif
    }
    hud.reset()
    try verifyDemo(try frame(105) == reference, "default restoration")
    for _ in 0..<3 { try key(48, "\t") }
    try verifyDemo(!renderer.showOverlay && view.subviews.isEmpty, "close HUD")
    print("Technology HUD passed | \(hud.rows.count) controls | \(strings.languageTag) | no window presented")
}

private func measureDemoRoute(_ film: FilmRenderer, name: String, held: Bool = false) throws {
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 2560, height: 1440, mipmapped: false)
    desc.usage = .renderTarget
    desc.storageMode = .private
    guard let target = film.pipeline.device.makeTexture(descriptor: desc) else { throw PreviewError("No profile target") }
    var samples = [Double]()
    let mode = try film.filmResolutionModeTag(outputWidth: 2560, outputHeight: 1440, sceneID: film.sceneState(at: 105).id)
    for i in -3..<21 {
        let time = try autoreleasepool {
            try film.renderFilmRasterAndWait(to: target, filmSeconds: held ? 105 : 105 + Double(i) / 60,
                                             live: held ? FilmLiveControls(held: true) : nil).gpuMilliseconds
        }
        guard let mesh = film.demoMesh else { throw PreviewError("Missing mesh") }
        if let ray = mesh.rayLighting {
            if held { try verifyDemo(mesh.historySamples == i + 4, "held sample count at 1440p") }
            let report = ray.lastReport
            try verifyDemo(report.usedRay && (report.highPathLevel == 3) == ray.highDiffusePath
                           && report.splitApplied == ray.splitGuides && report.opaqueRayBatches > 0
                           && (report.glassRayBatches > 0) == ray.traceGlass, "profile route changed")
        } else { try verifyDemo(name == "raster", "missing ray route") }
        if i >= 0 { samples.append(time) }
    }
    samples.sort()
    print(String(format: "%@ | %@ | 21 offscreen frames | median %.2f ms | p95 %.2f ms", name, mode, samples[10], samples[19]))
}
