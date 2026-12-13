import AppKit
import MetalKit

/// Exercise only this player's own NSWindow and responders. There is no
/// screen capture, system-wide input injection or Accessibility permission.
@MainActor func checkLiveHUD(renderer: TaipeiRenderer, hud: TechnologyHUD, view: TaipeiView,
                             window: NSWindow, clock: FilmTransportClock) async throws {
    let film = renderer.filmRenderer
    guard let mesh = film.demoMesh, renderer.isMuted, renderer.showOverlay else {
        throw PreviewError("Live HUD requires the muted parity player")
    }
    func wait(_ label: String, seconds: Double = 5, until ready: () -> Bool) async throws {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        while !ready() {
            guard ProcessInfo.processInfo.systemUptime < end, window.isVisible else {
                let rates = renderer.hudTiming?.snapshot()
                print("Key \(window.isKeyWindow) visible \(window.isVisible) occlusion \(window.occlusionState.rawValue) " +
                      "render \(rates?.renderFPS ?? 0) presented \(rates?.displayFPS ?? 0) " +
                      "distinct \(renderer.presentationAudit?.report().distinct ?? 0) " +
                      "size \(view.drawableSize) limit \(hud.limit ?? 0) playhead \(clock.currentSeconds)")
                throw PreviewError("Live HUD timed out at \(label)")
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
    func key(_ code: UInt16, _ text: String, _ modifiers: NSEvent.ModifierFlags = []) throws {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code) else {
            throw PreviewError("Live HUD key \(code)")
        }
        if modifiers.contains(.command) {
            guard NSApp.mainMenu?.performKeyEquivalent(with: event) == true else {
                throw PreviewError("Missing live menu shortcut \(text)")
            }
        } else { view.keyDown(with: event) }
    }
    // Points in the full dashboard, independent of screen position or backing scale.
    func click(_ x: CGFloat, _ y: CGFloat) async throws {
        let layout = DashboardLayout(in: view.bounds.size)
        let right = hud.onRight != hud.strings.isRightToLeft
        let panel = layout.frame(in: view.bounds, right: right)
        let localX = hud.strings.isRightToLeft ? 360 - x : x
        let p = view.convert(NSPoint(x: panel.minX + localX * layout.scale,
                                     y: panel.maxY - y * layout.scale), to: nil)
        for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [],
                  timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                  context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) else {
                throw PreviewError("Live HUD mouse event")
            }
            window.sendEvent(event)
        }
        try await Task.sleep(for: .milliseconds(90))
    }
    func clickRow(_ effect: DemoEffect, comparison: Bool = false) async throws {
        let hardware = DashboardLayout.hardwareRows
        let rows = hardware + DashboardLayout.effectRows
        guard let index = rows.firstIndex(of: effect), !comparison || effect.comparison != nil else {
            throw PreviewError("Missing dashboard control \(effect)")
        }
        let headers: CGFloat = index < hardware.count ? 27 : 27 + 20
        try await click(comparison ? 331 : 80, headers + (CGFloat(index) + 0.5) * DashboardLayout.rowHeight)
    }

    try await wait("positive presentations") {
        (renderer.hudTiming?.snapshot().displayFPS ?? 0) > 0 && renderer.demoFrame != nil
    }
    try await Task.sleep(for: .milliseconds(900))
    guard let timing = renderer.hudTiming?.snapshot(), let render = timing.renderFPS,
          let presented = timing.displayFPS, let size = renderer.demoFrame?.resolution else {
        throw PreviewError("No live frame statistics")
    }
    print(String(format: "Live HUD | %dx%d → %dx%d | render %.2f presented %.2f fps",
                 size.width, size.height, size.outputWidth, size.outputHeight, render, presented))
    try await clickRow(.cache)
    try await wait("cache row") { (renderer.demoFrame?.cache?.step ?? 0) >= 4 }
    try await clickRow(.cache, comparison: true)
    try await wait("cache A/B") { renderer.demoFrame?.cache?.split == true }
    try await clickRow(.shading, comparison: true)
    try await wait("neural grade A/B") { renderer.demoFrame?.shading?.split == true && renderer.demoFrame?.cache?.split == false }
    try await clickRow(.shading, comparison: true)
    try await wait("A/B restore") { renderer.demoFrame?.shading == nil && renderer.demoFrame?.cache != nil }
    try await clickRow(.cache)
    try await wait("training off") { !mesh.cacheRequest.requested && renderer.demoFrame != nil }
    try await clickRow(.shading)
    try await wait("grade on") { renderer.demoFrame?.shading != nil }
    try await clickRow(.shading, comparison: true)
    try await wait("grade comparison") { renderer.demoFrame?.shading?.split == true }
    try await clickRow(.shading, comparison: true)
    try await wait("previous grade") { renderer.demoFrame?.shading?.split == false }
    try await clickRow(.shading)
    try await wait("grade off") { !mesh.shadingRequest.requested }
    try await click(112, 27 + CGFloat(DashboardLayout.rowCount) * DashboardLayout.rowHeight + 20 + 22 + 19 + 16 + 11)
    try await wait("720p") {
        guard let r = renderer.demoFrame?.resolution else { return false }
        return hud.limit == 720 && r.height == min(720, r.outputHeight)
    }
    print("PASS: live mouse targets, both comparisons, training, restored switches and 720p ceiling")
    #if BOO_FILM_TEMPORAL
    if mesh.supportsTemporal && mesh.supportsMetalFXSpatial {
        let originalFX = film.useMetalFX
        try await clickRow(.temporal)
        try await wait("temporal MetalFX row") {
            guard let frame = renderer.demoFrame, let r = frame.resolution else { return false }
            return mesh.temporalEnabled && film.useMetalFX && frame.temporal == (r.height < r.outputHeight) &&
                hud.rows.contains { $0.id == .temporal && $0.enabled && $0.active == frame.temporal }
        }
        let temporalActive = renderer.demoFrame?.temporal == true
        try await clickRow(.metalFX)
        try await wait("temporal dependency release") {
            !mesh.temporalEnabled && !film.useMetalFX && renderer.demoFrame?.scaled == false
        }
        if originalFX {
            try await clickRow(.metalFX)
            try await wait("spatial MetalFX restore") {
                guard let frame = renderer.demoFrame, let r = frame.resolution else { return false }
                return film.useMetalFX && !frame.temporal && frame.scaled == (r.height < r.outputHeight)
            }
        }
        print("PASS: temporal MetalFX mouse target, \(temporalActive ? "scaled" : "native bypass") and restoration")
    }
    if mesh.supportsInterpolation {
        try await clickRow(.interpolation)
        try await wait("interpolation request") { renderer.interpolationEnabled }
        if (window.screen?.maximumFramesPerSecond ?? 0) >= 120 {
            try await wait("generated frame presentations", seconds: 8) {
                renderer.interpolationTiming.snapshot().generatedShown >= 15 &&
                hud.rows.contains { $0.id == .interpolation && $0.active }
            }
            try await Task.sleep(for: .milliseconds(850))
            let s = renderer.interpolationTiming.snapshot()
            print("PASS: high-refresh HUD, \(s.nativeShown) rendered and \(s.generatedShown) generated presentations")
        } else {
            try await wait("refresh bypass") { !mesh.interpolate && !renderer.liveSnapshot().interpolationActive }
        }
        try await clickRow(.interpolation)
        try await wait("interpolation restore") {
            !renderer.interpolationEnabled && !mesh.interpolate && view.preferredFramesPerSecond == 60
        }
    }
    #endif
    try key(50, String(UnicodeScalar(96)))
    try await wait("compact") { hud.level == .compact }
    try key(50, String(UnicodeScalar(96)))
    try await wait("docked") { hud.level == .tab }
    try key(34, "i")
    try await wait("full dashboard") { hud.level == .full }
    try key(17, "t", .command)
    try await wait("Command-T") { NSApp.windows.contains { $0 is NSPanel && $0.isVisible && $0.title == hud.strings.text("mac.tech.title", fallback: "") } }
    NSApp.windows.first { $0 is NSPanel && $0.title == hud.strings.text("mac.tech.title", fallback: "") }?.close()
    try key(45, "N", .shift)
    try await wait("Glass Orchid") { hud.comparing && !clock.isPlaying && hud.result != nil }
    try key(53, "\u{1b}")
    try await wait("resume") { !hud.comparing && clock.isPlaying }
    print("PASS: mini, docked, full, Command-T panel, Glass Orchid and resume")
    try key(3, "f")
    try await wait("full screen") { window.styleMask.contains(.fullScreen) && view.bounds.width > 960 }
    try await Task.sleep(for: .milliseconds(900))
    try key(3, "f")
    try await wait("windowed") { !window.styleMask.contains(.fullScreen) && view.bounds.width == 960 }
    try await Task.sleep(for: .milliseconds(800))
    print("PASS: native full screen and window restore")

    try key(49, " ")
    hud.set(.glass, true)
    try await wait("ray compilation", seconds: 120) { !renderer.demoRayPreparing }
    for t: Double in [95, 105, 154, 197] {
        renderer.scrub(by: t - clock.currentSeconds)
        try await wait("glass at \(t)") { (renderer.demoFrame?.glassBatches ?? 0) > 0 }
        print("PASS: \(clock.currentSeconds) s | \(renderer.demoFrame?.glassBatches ?? 0) ray glass batches")
    }
    renderer.scrub(by: 250 - clock.currentSeconds)
    try await wait("glass before fog") { (renderer.demoFrame?.glassBatches ?? 0) > 0 }
    try await clickRow(.fog)
    try await wait("froxel fog") { (renderer.demoFrame?.fog?.queries ?? 0) > 0 }
    print("PASS: fog row | \(renderer.demoFrame?.fog?.queries ?? 0) volume shadow queries")
    #if BOO_FILM_TEMPORAL
    let testDenoise = mesh.supportsDenoise && mesh.rayLighting?.splitResolve != nil
    if testDenoise {
        try await clickRow(.denoise)
        try await wait("MetalFX ray denoising row", seconds: 15) {
            mesh.denoiseEnabled && renderer.demoFrame?.denoise?.active == true && renderer.demoFrame?.spatial == false &&
            hud.rows.contains { $0.id == .denoise && $0.enabled && $0.active } &&
            hud.rows.contains { $0.id == .spatial && $0.enabled && !$0.active }
        }
    }
    #endif
    hud.set(.held, true)
    try await wait("held refinement") { (renderer.demoFrame?.historySamples ?? 0) >= 2 && renderer.demoFrame?.fog == nil }
    #if BOO_FILM_TEMPORAL
    if testDenoise {
        try await wait("held denoising bypass") {
            mesh.denoiseEnabled && renderer.demoFrame?.denoise == nil && renderer.demoFrame?.spatial == true &&
            hud.rows.contains { $0.id == .denoise && $0.enabled && !$0.active }
        }
    }
    #endif
    try key(49, " ")
    #if BOO_FILM_TEMPORAL
    if testDenoise {
        try await wait("denoising after pause") {
            clock.isPlaying && renderer.demoFrame?.historySamples == 0 && renderer.demoFrame?.denoise?.active == true &&
            (renderer.demoFrame?.fog?.queries ?? 0) > 0
        }
        let changed = renderer.demoFrame?.denoise?.changed ?? 0
        try await clickRow(.denoise)
        try await wait("denoising off") { !mesh.denoiseEnabled && renderer.demoFrame?.denoise == nil }
        print("PASS: ray denoising mouse target, held bypass and moving restart Δ \(changed) px")
    }
    #endif
    try await wait("moving spatial") {
        clock.isPlaying && renderer.demoFrame?.historySamples == 0 && renderer.demoFrame?.spatial == true &&
        (renderer.demoFrame?.fog?.queries ?? 0) > 0
    }
    hud.set(.rays, false)
    print("PASS: held refinement, fog bypass and return to moving volumetrics")
    renderer.scrub(by: 154 - clock.currentSeconds)
    hud.set(.director, true)
    try await wait("Core ML") { renderer.liveSnapshot().director == .active }
    hud.set(.director, false)
    renderer.scrub(by: 250 - clock.currentSeconds)
    hud.set(.codec, true)
    try await wait("hardware monitor") { renderer.liveSnapshot().hardwareCodec == .hardware && !renderer.enableSignalHijack }
    try key(9, "v")
    try await wait("V") { renderer.enableSignalHijack && renderer.liveSnapshot().hardwareCodec == .hardware }
    try key(31, "o")
    try await wait("O") { renderer.liveSnapshot().clean?.active == true }
    try key(31, "o")
    try key(9, "v")
    hud.reset()
    try await wait("restore") { renderer.demoFrame != nil && renderer.liveSnapshot().clean == nil && !renderer.enableSignalHijack }
    print("PASS: Core ML director, hardware monitor and V, clean output O and restore. Muted playback.")
}

@MainActor func checkLiveInterpolation(_ renderer: TaipeiRenderer, _ view: TaipeiView) async throws {
    guard renderer.isMuted, let clock = renderer.transportClock, let mesh = renderer.filmRenderer.demoMesh,
          mesh.supportsInterpolation, let screen = view.window?.screen else {
        throw PreviewError("No live interpolation target")
    }
    try await Task.sleep(for: .milliseconds(500))
    print("Live interpolation | \(screen.localizedName) \(screen.maximumFramesPerSecond) Hz | \(view.drawableSize) | muted")
    renderer.setInterpolation(true)
    try await Task.sleep(for: .milliseconds(450))
    if screen.maximumFramesPerSecond < 120 {
        guard !mesh.interpolate, renderer.interpolationTiming.snapshot().generatedShown == 0 else {
            throw PreviewError("Generated a frame on an ineligible monitor")
        }
        print("PASS: display bypass, no generated presentations")
        return
    }
    let start = clock.currentSeconds
    let probe = renderer.interpolationTiming
    try await Task.sleep(for: .milliseconds(3600))
    let span = clock.currentSeconds - start
    view.isPaused = true
    try await Task.sleep(for: .milliseconds(85))
    let s = probe.snapshot()
    print("Live | submitted \(s.submitted) incl \(s.generatedSubmitted) generated, completed \(s.completed) incl \(s.rendered) renders")
    print("Display | \(s.nativeShown) real, \(s.generatedShown) generated, \(s.skipped) skipped, \(s.duplicates) duplicates")
    print(String(format: "Recent distinct displays | source %.2f Hz, combined %.2f Hz, p95 gap %.3f ms, film %.3f s",
                 s.renderFPS, s.displayFPS, s.p95GapMS, span))
    guard probe === renderer.interpolationTiming, s.rendered > 100, s.generatedShown > 100,
          s.completed == s.submitted, s.nativeShown + s.generatedShown + s.skipped + s.duplicates == s.submitted,
          s.generatedShown <= s.generatedSubmitted, s.displayFPS > 75, (3.3...4.1).contains(span),
          renderer.recordedLiveCommandFailure() == nil else { throw PreviewError("Live interpolation counters") }
    view.isPaused = false
    renderer.togglePlayPause()
    try await Task.sleep(for: .milliseconds(160))
    guard !clock.isPlaying, !mesh.interpolate, !renderer.liveSnapshot().interpolationActive else {
        throw PreviewError("Interpolated frame survived pause")
    }
    renderer.togglePlayPause()
    try await Task.sleep(for: .milliseconds(450))
    guard clock.isPlaying, renderer.interpolationTiming.snapshot().generatedShown > 0 else {
        throw PreviewError("Frame interpolation failed to restart")
    }
    renderer.setInterpolation(false)
    try await Task.sleep(for: .milliseconds(200))
    guard !mesh.interpolate, view.preferredFramesPerSecond == 60, !renderer.liveSnapshot().interpolationActive else {
        throw PreviewError("Live interpolation restore")
    }
    print("PASS: generated and original presentations, real-time clock and 60 Hz restore")
}
