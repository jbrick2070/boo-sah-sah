import AppKit
import AVFoundation
import Metal
import MetalKit

struct PreviewError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
final class PlayerView: MTKView {
    override func layout() { super.layout(); resizeDrawable() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); resizeDrawable() }
    private func resizeDrawable() {
        let backing = convertToBacking(bounds).size
        let height = Int(min(1440, backing.height, backing.width * 9 / 16)) / 9 * 9
        guard height > 0 else { return }
        let newSize = CGSize(width: height * 16 / 9, height: height)
        if drawableSize != newSize { drawableSize = newSize }
    }
}

final class FilmPlayer: NSObject, MTKViewDelegate, NSApplicationDelegate {
    let pipeline: TaipeiPipeline
    let audio: FilmAudio
    let window: NSWindow
    let view: PlayerView
    let status = NSTextField(labelWithString: "Waiting for audio timing…")
    let play = NSButton(title: "Pause", target: nil, action: nil)
    let slider = NSSlider(value: 0, minValue: 0, maxValue: 360, target: nil, action: nil)
    let time = NSTextField(labelWithString: "0:00 / 6:00")
    var clockFrame: UInt64 = 0
    var clockAvailable = false
    var lastSubmittedFrame: UInt64 = 0
    var lastCompletedFrame: UInt64 = 0
    var renderedFrames = 0
    var completedFrames = 0
    var presentedFrames = 0
    var shadowCompletedFrames = 0
    var shadowPresentedFrames = 0
    var lastShadowCompletedFrame: UInt64 = 0
    var shadowGpuTimes: [Double] = []
    var clockSamples = 0
    var firstDrawError: String?
    var reportTimer: Timer?
    let verify: Bool
    let rayShadowEnabled: Bool

    init(muted: Bool, verify: Bool, rayShadowEnabled: Bool) throws {
        guard let resources = Bundle.main.resourceURL else { throw PreviewError("Resources unavailable") }
        let assetRootPath = try String(contentsOf: resources.appendingPathComponent("asset-root.txt"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !assetRootPath.isEmpty else { throw PreviewError("The experimental asset path is empty; rebuild the player.") }
        pipeline = try TaipeiPipeline(libraryURL: resources.appendingPathComponent("film.metallib"),
                                      useNeuralCaustics: true, assetRoot: URL(fileURLWithPath: assetRootPath, isDirectory: true),
                                      useRayShadow: rayShadowEnabled)
        audio = try FilmAudio(offline: false)
        audio.outputVolume = muted ? 0 : 1
        self.verify = verify
        self.rayShadowEnabled = rayShadowEnabled
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 620),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        view = PlayerView(frame: .zero, device: pipeline.device)
        super.init()
        window.title = "Boo Sah Sah — Experimental Film Player"
        window.minSize = NSSize(width: 640, height: 420)
        window.isReleasedWhenClosed = false
        window.delegate = self
        view.autoResizeDrawable = false
        view.colorPixelFormat = .bgra8Unorm
        view.preferredFramesPerSecond = 60
        view.delegate = self
        let note = NSTextField(wrappingLabelWithString: "Experimental: incomplete film visuals; procedural score only. Original soundtrack and A/V sync are not yet verified.")
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        play.target = self; play.action = #selector(togglePause(_:))
        slider.target = self; slider.action = #selector(seekSlider(_:))
        slider.isContinuous = false
        time.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        let controls = NSStackView(views: [play, slider, time])
        controls.orientation = .horizontal; controls.spacing = 10
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let box = NSView()
        for child in [view, note, status, controls] { child.translatesAutoresizingMaskIntoConstraints = false; box.addSubview(child) }
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: box.leadingAnchor), view.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            view.topAnchor.constraint(equalTo: box.topAnchor),
            view.heightAnchor.constraint(equalTo: view.widthAnchor, multiplier: 9.0/16.0).withPriority(.defaultHigh),
            note.topAnchor.constraint(equalTo: view.bottomAnchor, constant: 6), note.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 12),
            note.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -12),
            status.topAnchor.constraint(equalTo: note.bottomAnchor, constant: 2), status.leadingAnchor.constraint(equalTo: note.leadingAnchor),
            status.trailingAnchor.constraint(equalTo: note.trailingAnchor),
            controls.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 4), controls.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 12),
            controls.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -12), controls.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -8)
        ])
        window.contentView = box
        window.center()
        makeMenus()
    }

    func start() throws {
        try audio.start()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        reportTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in self?.refreshControls() }
        if verify { runVerification() }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
    func draw(in view: MTKView) {
        var estimate: UInt64 = 0
        if audio.estimatePresentedFrame(&estimate) {
            clockFrame = estimate; clockAvailable = true; clockSamples += 1
        } else { clockAvailable = false }
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let command = pipeline.queue.makeCommandBuffer() else { return }
        do {
            lastSubmittedFrame = clockFrame
            let submittedFrame = clockFrame
            let selectedRayShadow = pipeline.rayShadowSelected(at: Float(submittedFrame) / 48000)
            try pipeline.encode(command, to: pass, seconds: Float(clockFrame) / 48000)
            command.addCompletedHandler { [weak self] result in
                let elapsed = (result.gpuEndTime - result.gpuStartTime) * 1000
                DispatchQueue.main.async {
                    guard let self else { return }
                    if result.status == .completed {
                        self.completedFrames += 1; self.lastCompletedFrame = submittedFrame
                        if selectedRayShadow {
                            self.shadowCompletedFrames += 1; self.lastShadowCompletedFrame = submittedFrame
                            if self.verify && elapsed.isFinite && elapsed > 0 { self.shadowGpuTimes.append(elapsed) }
                        }
                    }
                    else if self.firstDrawError == nil { self.firstDrawError = result.error?.localizedDescription ?? "GPU command failed" }
                }
            }
            drawable.addPresentedHandler { [weak self] presented in
                guard presented.presentedTime > 0 else { return }
                DispatchQueue.main.async {
                    self?.presentedFrames += 1
                    if selectedRayShadow { self?.shadowPresentedFrames += 1 }
                }
            }
            command.present(drawable); command.commit(); renderedFrames += 1
        } catch {
            firstDrawError = String(describing: error)
            self.view.isPaused = true
            status.stringValue = "Rendering stopped: \(error)"
        }
    }
    @objc func togglePause(_ sender: Any?) { audio.isPaused.toggle(); refreshControls() }
    @objc func toggleMute(_ sender: Any?) { audio.isMuted.toggle(); refreshControls() }
    @objc func seekSlider(_ sender: NSSlider) { seek(seconds: sender.doubleValue) }
    func seek(seconds: Double) { audio.seek(toFrame: UInt64(max(0, min(359.999, seconds)) * 48000)) }
    @objc func stepBack(_ sender: Any?) { seek(seconds: Double(clockFrame) / 48000 - 5) }
    @objc func stepForward(_ sender: Any?) { seek(seconds: Double(clockFrame) / 48000 + 5) }
    func refreshControls() {
        let seconds = Int(clockFrame / 48000)
        time.stringValue = String(format: "%d:%02d / 6:00", seconds / 60, seconds % 60)
        slider.doubleValue = Double(clockFrame) / 48000
        play.title = audio.isPaused ? "Play" : "Pause"
        if firstDrawError == nil {
            status.stringValue = audio.presentationTimingInvalid ? "Audio timing unavailable; restart the player after an output change." :
                (clockAvailable ? (audio.isPaused ? "Paused" : "Playing · presentation time estimated") : "Waiting for audio timing…")
        }
    }
    @objc func showTechnologies(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = "Experimental film technologies"
        let route = filmBackgroundRoute(at: Float(lastSubmittedFrame) / 48000)
        let prototypeScene = route == .taipeiPrototype
        let background: String
        switch route {
        case .neutralPlaceholder: background = "Background — Placeholder: neutral slate; the original scene background is awaiting port."
        case .taipeiPrototype: background = "Background — Prototype: Taipei raster scene; seven-act visual parity is incomplete."
        case .dawnClearSky:
            let environment = pipeline.environmentUsesFallback ? "neutral HDRI fallback" : "original HDRI blend"
            let window = pipeline.dawnWindowActive ? "window transmission active" : "opaque window fallback"
            background = "Dawn — Partial: clear sky, \(environment), and \(window); clouds and full glass lighting await port."
        case .orbital: background = "Orbital scene — Selected: original screen-space station, Earth and stars; Windows image comparison pending."
        }
        let caustics = pipeline.usesNeuralCaustics
            ? (prototypeScene ? "GPU neural caustics — Selected: 64-layer SIREN in the Taipei prototype scene."
                               : "GPU neural caustics — Inactive: no field is dispatched in this scene.")
            : (prototypeScene ? "Caustics — Fallback: scalar field selected in the Taipei prototype scene."
                               : "Caustics — Inactive: no field is dispatched in this scene.")
        let rayShadowStatus: String
        if !rayShadowEnabled {
            rayShadowStatus = "Partial ray shadows — Off: optional orchid/cathedral shadows cover only 45–82 seconds."
        } else if let reason = pipeline.rayShadowUnavailableReason {
            rayShadowStatus = "Partial ray shadows — Fallback: \(reason)"
        } else if shadowCompletedFrames > 0 && pipeline.rayShadowSelected(at: Float(lastCompletedFrame) / 48000) {
            rayShadowStatus = shadowPresentedFrames > 0
                ? "Partial ray shadows — Presented: \(shadowPresentedFrames) callbacks observed for orchid/cathedral direct light; other geometry is excluded."
                : "Partial ray shadows — GPU-completed: orchid/cathedral direct light only; other geometry is excluded and onscreen verification remains pending."
        } else {
            rayShadowStatus = "Partial ray shadows — Configured: selected only from 45–82 seconds; other geometry is excluded."
        }
        alert.informativeText = [
            completedFrames > 0 ? "Metal graph — Probe passed: GPU command completion observed in this session." : "Metal graph — Configured: no GPU completion observed yet.",
            background,
            rayShadowStatus,
            "Path tracing — Awaiting port: not active in this player.",
            caustics,
            "Particles — Awaiting integration: a separate Metal simulation probe passed.",
            "Neural Engine director — Unverified: Core ML model matches the CPU reference; ANE execution is not established.",
            "H.264 hardware round trip — Probe passed: synthetic frames; not active in this player.",
            "Clean texture output — Probe passed: synthetic two-process handoff; not active in this player.",
            "MetalFX upscaling — Awaiting integration: not active in this graph.",
            "Mesh materials — Selected: experimental assets; lighting and geometry remain incomplete.",
            "HDR bloom — Selected: experimental graph.",
            audio.presentationTimingInvalid ? "Procedural score — Timing unavailable: output configuration changed or could not be monitored." :
                (audio.isPaused ? "Procedural score — Paused: 360-second synthesizer." : "Procedural score — Active: 360-second synthesizer; presentation time is estimated."),
            "Original soundtrack tracks — Awaiting port: procedural score only."
        ].joined(separator: "\n\n")
        alert.addButton(withTitle: "Close")
        alert.beginSheetModal(for: window)
    }
    func makeMenus() {
        let main = NSMenu(); NSApp.mainMenu = main
        let appItem = NSMenuItem(); main.addItem(appItem); let app = NSMenu(); appItem.submenu = app
        app.addItem(withTitle: "Quit Boo Sah Sah", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let playbackItem = NSMenuItem(); main.addItem(playbackItem); let playback = NSMenu(title: "Playback"); playbackItem.submenu = playback
        let pauseItem = NSMenuItem(title: "Play / Pause", action: #selector(togglePause(_:)), keyEquivalent: " "); pauseItem.target = self; playback.addItem(pauseItem)
        let muteItem = NSMenuItem(title: "Mute / Unmute", action: #selector(toggleMute(_:)), keyEquivalent: "m"); muteItem.keyEquivalentModifierMask = [.command, .shift]; muteItem.target = self; playback.addItem(muteItem)
        let back = NSMenuItem(title: "Back 5 seconds", action: #selector(stepBack(_:)), keyEquivalent: String(UnicodeScalar(NSLeftArrowFunctionKey)!)); back.keyEquivalentModifierMask = []; back.target = self; playback.addItem(back)
        let forward = NSMenuItem(title: "Forward 5 seconds", action: #selector(stepForward(_:)), keyEquivalent: String(UnicodeScalar(NSRightArrowFunctionKey)!)); forward.keyEquivalentModifierMask = []; forward.target = self; playback.addItem(forward)
        let technology = NSMenuItem(title: "Technologies", action: #selector(showTechnologies(_:)), keyEquivalent: "t"); technology.target = self; playback.addItem(technology)
    }
    func runVerification() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            guard self.clockSamples > 0, self.completedFrames > 0, self.clockFrame > 0, self.firstDrawError == nil else {
                fputs("PLAYER VERIFY FAIL: clock samples \(self.clockSamples), GPU completions \(self.completedFrames), clock frame \(self.clockFrame), error \(self.firstDrawError ?? "none")\n", stderr); exit(1)
            }
            self.audio.isPaused = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                let held = self.audio.renderedFrame
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    guard self.audio.renderedFrame == held, self.audio.isPaused else { fputs("PLAYER VERIFY FAIL: pause did not hold\n", stderr); exit(1) }
                    self.seek(seconds: 150)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        guard self.audio.renderedFrame == 150 * 48000 else { fputs("PLAYER VERIFY FAIL: paused seek\n", stderr); exit(1) }
                        self.audio.isPaused = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            guard self.audio.renderedFrame > 150 * 48000, self.clockFrame >= 150 * 48000,
                                  self.lastSubmittedFrame >= 150 * 48000, self.firstDrawError == nil else {
                                fputs("PLAYER VERIFY FAIL: seek/resume timing\n", stderr); exit(1)
                            }
                            self.seek(seconds: 298)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                                let completedTime = Float(self.lastCompletedFrame) / 48000
                                guard self.audio.renderedFrame >= 298 * 48000,
                                      filmBackgroundRoute(at: completedTime) == .orbital,
                                      self.firstDrawError == nil else {
                                    fputs("PLAYER VERIFY FAIL: no GPU-completed orbital frame after seek\n", stderr); exit(1)
                                }
                                if self.rayShadowEnabled {
                                    self.seek(seconds: 48)
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                        let shadowTime = Float(self.lastShadowCompletedFrame) / 48000
                                        let timings = self.shadowGpuTimes.sorted()
                                        guard self.shadowCompletedFrames > 0, shadowTime >= 48, shadowTime < 82,
                                              !timings.isEmpty, self.firstDrawError == nil else {
                                            fputs("PLAYER VERIFY FAIL: no GPU-completed partial shadow frame\n", stderr); exit(1)
                                        }
                                        let p95 = timings[(timings.count * 95 + 99) / 100 - 1]
                                        print(String(format:"PLAYER SHADOW VERIFY: %d GPU-completed, %d presented at %.2fs; %d GPU samples p95 %.2f ms",self.shadowCompletedFrames,self.shadowPresentedFrames,shadowTime,timings.count,p95))
                                        print("PLAYER VERIFY PASS: orbital and partial ray-shadow GPU frames, seek/resume, pause and audio estimates verified; presented frames \(self.presentedFrames)")
                                        fflush(stdout); self.audio.stop(); NSApp.terminate(nil)
                                    }
                                } else {
                                    print("PLAYER VERIFY PASS: \(self.renderedFrames) submitted, \(self.completedFrames) GPU-completed, \(self.presentedFrames) presented frames; \(self.clockSamples) audio estimates; paused at \(held), seek/resume and orbital GPU frame at \(completedTime)s")
                                    fflush(stdout); self.audio.stop(); NSApp.terminate(nil)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
extension FilmPlayer: NSWindowDelegate { func windowWillClose(_ notification: Notification) { audio.stop() } }
extension NSLayoutConstraint { func withPriority(_ value: NSLayoutConstraint.Priority) -> NSLayoutConstraint { priority = value; return self } }

do {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let flags = Set(CommandLine.arguments.dropFirst())
    guard flags.isSubset(of: ["--muted", "--verify", "--ray-shadow"]) else { throw PreviewError("Usage: FilmPlayer [--muted] [--verify] [--ray-shadow]") }
    let player = try FilmPlayer(muted: flags.contains("--muted"), verify: flags.contains("--verify"), rayShadowEnabled: flags.contains("--ray-shadow"))
    app.delegate = player
    try player.start()
    withExtendedLifetime(player) { app.run() }
} catch {
    fputs("Film player failed: \(error)\n", stderr)
    exit(1)
}
