import AppKit
import UniformTypeIdentifiers
import AVFoundation
import Darwin
import Metal
import MetalFX
import MetalKit

let processLaunchNanos: UInt64 = DispatchTime.now().uptimeNanoseconds

func processMemoryFootprintMB() -> (currentMB: Double, peakMB: Double) {
    var info = rusage_info_v4()
    let rc: Int32 = withUnsafeMutablePointer(to: &info) { ptr in
        ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
            proc_pid_rusage(getpid(), RUSAGE_INFO_V4, rebound)
        }
    }
    guard rc == 0 else { return (0, 0) }
    let bytesPerMB = 1024.0 * 1024.0
    return (Double(info.ri_phys_footprint) / bytesPerMB,
            Double(info.ri_lifetime_max_phys_footprint) / bytesPerMB)
}

struct PreviewError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

final class PreviewAppDelegate: NSObject, NSApplicationDelegate {
    var timedRunPending = false
    var onWillTerminate: (() -> Void)?
    func applicationWillTerminate(_ notification: Notification) {
        onWillTerminate?()
        if timedRunPending {
            fputs("Timed playback ended before the presentation audit finished.\n", stderr)
            exit(1)
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    @objc func showAboutPanel(_ sender: Any?) {
        var options: [NSApplication.AboutPanelOptionKey: Any] = [
            .credits: AppCredits.attributedText(),
        ]
        let info = Bundle.main.infoDictionary ?? [:]
        if let appName = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String), !appName.isEmpty {
            options[.applicationName] = appName
        }
        if let shortVersion = info["CFBundleShortVersionString"] as? String, !shortVersion.isEmpty {
            options[.applicationVersion] = shortVersion
        }
        if let buildVersion = info["CFBundleVersion"] as? String, !buildVersion.isEmpty {
            options[.version] = buildVersion
        }
        NSApplication.shared.orderFrontStandardAboutPanel(options: options)
    }
}

final class TaipeiView: MTKView {
    /// Timed diagnostics can target a fixed output independent of the window backing size.
    var auditHeight: Int?
    var onTogglePlayPause: (() -> Void)?
    var onScrub: ((Double) -> Void)?
    var onJumpToScene: ((Int) -> Void)?
    var onToggleOverlay: (() -> Void)?
    var onCycleHUD: (() -> Void)?
    var onCycleDashboard: (() -> Void)?
    var onToggleNeuralTextures: (() -> Void)?
    var onShowStatistics: (() -> Void)?
    var onDismissHUD: (() -> Bool)?
    var onToggleSignalHijack: (() -> Void)?
    #if BOO_FILM_CLEAN
    var onToggleCleanOutput: (() -> Void)?
    #endif
    var onChangeTrack: ((Bool) -> Void)?
    var onToggleCaptions: (() -> Void)?
    var onFilmKey: ((Selector) -> Void)?
    /// The picture may need a fresh render (size, screen, visibility or window changed).
    var onNeedsRedraw: (() -> Void)?
    let captionView = CaptionView(frame: .zero)

    override var acceptsFirstResponder: Bool { true }

    override func layout() {
        super.layout()
        resizeDrawable()
        captionView.layoutCaption()
        onNeedsRedraw?()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        resizeDrawable()
        onNeedsRedraw?()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onNeedsRedraw?()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        onNeedsRedraw?()
    }

    /// The typed character, or the US key at that position on non-Latin layouts.
    static func commandCharacter(typed: String?, keyCode: UInt16) -> String {
        let typed = typed?.lowercased() ?? ""
        if typed.first?.isASCII == true { return typed }
        let positions: [UInt16: String] = [3: "f", 4: "h", 6: "z", 9: "v", 15: "r", 31: "o", 34: "i", 35: "p", 40: "k", 43: ",", 45: "n", 47: "."]
        return positions[keyCode] ?? typed
    }

    override func keyDown(with event: NSEvent) {
        let disallowed = event.modifierFlags.intersection([.command, .control, .option])
        guard disallowed.isEmpty else {
            super.keyDown(with: event)
            return
        }
        let character = Self.commandCharacter(typed: event.charactersIgnoringModifiers, keyCode: event.keyCode)
        if event.keyCode == 53, onDismissHUD?() == true { return }
        if character == String(UnicodeScalar(96)) || event.keyCode == 50 {
            if !event.isARepeat { onCycleDashboard?() }
            return
        }
        if character == "f" || character == "i" {
            if !event.isARepeat {
                if character == "i" { onShowStatistics?() } else { window?.toggleFullScreen(nil) }
            }
            return
        }
        if character == "n", event.modifierFlags.contains(.shift) {
            if !event.isARepeat { onToggleNeuralTextures?() }
            return
        }
        if event.keyCode == 49 || event.charactersIgnoringModifiers == " " {
            if !event.isARepeat {
                onTogglePlayPause?()
            }
            return
        }
        if event.keyCode == 123 || event.specialKey == .leftArrow {
            onScrub?(event.modifierFlags.contains(.shift) ? -30.0 : -5.0)
            return
        }
        if event.keyCode == 124 || event.specialKey == .rightArrow {
            onScrub?(event.modifierFlags.contains(.shift) ? 30.0 : 5.0)
            return
        }
        if !event.modifierFlags.contains(.shift),
           let chars = event.charactersIgnoringModifiers,
           chars.count == 1,
           let sceneNumber = Int(chars),
           (1...7).contains(sceneNumber) {
            onJumpToScene?(sceneNumber)
            return
        }
        if event.keyCode == 48 || event.keyCode == 122 {
            if !event.isARepeat { onCycleHUD?() }
            return
        }
        if character == "h" {
            if !event.isARepeat {
                onToggleOverlay?()
            }
            return
        }
        let command: Selector?
        switch (event.keyCode, character) {
        case (126, _), (_, "="), (_, "+"): command = #selector(TaipeiRenderer.volumeUp(_:))
        case (125, _), (_, "-"): command = #selector(TaipeiRenderer.volumeDown(_:))
        case (115, _), (_, "r"): command = #selector(TaipeiRenderer.restartFilm(_:))
        case (_, "n"): command = #selector(TaipeiRenderer.nextAct(_:))
        case (_, "p"): command = #selector(TaipeiRenderer.previousAct(_:))
        case (_, ","): command = #selector(TaipeiRenderer.stepBack(_:))
        case (_, "."): command = #selector(TaipeiRenderer.stepForward(_:))
        default: command = nil
        }
        if let command {
            onFilmKey?(command)
            return
        }
        if character == "k" {
            if !event.isARepeat {
                onToggleCaptions?()
            }
            return
        }
        if character == "z" {
            if !event.isARepeat {
                onChangeTrack?(!event.modifierFlags.contains(.shift))
            }
            return
        }
        #if BOO_FILM_CLEAN
        if character == "o" {
            if !event.isARepeat { onToggleCleanOutput?() }
            return
        }
        #endif
        if character == "v" {
            if !event.isARepeat {
                onToggleSignalHijack?()
            }
            return
        }
        super.keyDown(with: event)
    }

    private func resizeDrawable() {
        let backing = convertToBacking(bounds).size
        // 1440p leaves GPU headroom for 60 Hz on the M6 with caustics enabled.
        let height = auditHeight ?? Int(min(1440, backing.height, backing.width * 9 / 16)) / 9 * 9
        guard height > 0 else { return }
        let size = CGSize(width: height * 16 / 9, height: height)
        if drawableSize != size { drawableSize = size }
    }
}

final class TaipeiRenderer: NSObject, MTKViewDelegate, NSMenuItemValidation {
    let filmRenderer: FilmRenderer
    let resourcesURL: URL
    var pipeline: TaipeiPipeline { filmRenderer.pipeline }
    var score: AVAudioPlayer?
    var soundtrack: SoundtrackDeck?
    var captionStrings: UiStringsCatalog?
    var customSongMenuItem: NSMenuItem?
    var showCaptions = true
    private var volumeNoticeUntil = Date.distantPast
    var transportClock: FilmTransportClock?
    var familyEditionMenuItem: NSMenuItem?
    var midnightEditionMenuItem: NSMenuItem?
    var useM1Slice = false
    var showOverlay = false
    var hudMinimized = false
    var hudTiming: FilmTiming?
    private var showProgress: Bool { showOverlay && !hudMinimized }
    var flipFilmRaster = false
    var presentationAudit: FilmPresentationAudit?
    private var submissionSerial: UInt64 = 0
    private var heldRetries = 0
    var isMuted = false
    var demoRevision = 0
    var demoFrame: DemoFrame?
    var textureEvidence: String?
    var demoRayMode = DemoRayMode.raster
    var demoRayGlass = false
    var comparingTextures = false
    var demoRayPreparing = false
    #if BOO_FILM_TEMPORAL
    private(set) var interpolationEnabled = false
    private(set) var interpolationTiming = FilmInterpolationTiming()
    private var endpoint: FilmInterpolation.Pair?
    private var nextRender: Double?
    private var slowUntil = 0.0
    private var cadenceStart = 0.0
    private var ticks = 0
    func setInterpolation(_ enabled: Bool) {
        guard enabled != interpolationEnabled else { return }
        interpolationEnabled = enabled
        slowUntil = 0
        resetDemoEvidence()
        if !enabled { liveView?.preferredFramesPerSecond = 60 }
    }
    private func resetInterpolation() {
        endpoint = nil
        nextRender = nil
        ticks = 0
        cadenceStart = 0
        interpolationTiming = FilmInterpolationTiming()
        filmRenderer.demoMesh?.showInterpolatedFrame = false
        filmRenderer.demoMesh?.interpolate = false
    }

    /// Request one callback per display slot. Keep the film on its audio
    /// clock and reject a driver that actually schedules only 60 callbacks.
    private func interpolationReady(_ view: MTKView, playing: Bool) -> Bool {
        guard let mesh = filmRenderer.demoMesh else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        if mesh.interpolation?.failed == true { slowUntil = now + 5 }
        let available = interpolationEnabled && mesh.supportsInterpolation && playing &&
            !flipFilmRaster && !useM1Slice && demoRayMode == .raster && !demoRayPreparing &&
            filmRenderer.codec == nil && !comparingTextures && !view.inLiveResize &&
            view.window?.occlusionState.contains(.visible) == true &&
            (view.window?.screen?.maximumFramesPerSecond ?? 0) >= 120 && now >= slowUntil
        if available {
            if cadenceStart == 0 { cadenceStart = now }
            if view.preferredFramesPerSecond != 120 { view.preferredFramesPerSecond = 120 }
            ticks += 1
            if ticks >= 32 {
                let hz = Double(ticks - 1) / max(0.001, now - cadenceStart)
                cadenceStart = now
                ticks = 1
                if hz < 95 { slowUntil = now + 5 }
            }
        }
        if !available || now < slowUntil {
            if mesh.interpolate || cadenceStart != 0 { resetInterpolation() }
            if view.preferredFramesPerSecond != 60 { view.preferredFramesPerSecond = 60 }
            return false
        }
        mesh.interpolate = true
        mesh.showInterpolatedFrame = true
        return true
    }
    #endif
    #if BOO_FILM_FOG
    var demoFogFailed = false
    #endif
    var onTransport: (() -> Void)?
    var onSettingsChanged: (() -> Void)?
    private let inFlightSemaphore = DispatchSemaphore(value: 3)
    // Written by Metal's completion queue and read on main, always under the lock.
    private let liveTimingLock = NSLock()
    private var liveGpuMilliseconds: [Double] = []
    private var firstLiveFrameNanos: UInt64?
    private var completedLiveFrames = 0
    private var liveCommandFailure: String?
    private var hasShownRenderErrorAlert = false

    /// Unchanged frames need no draw except during requested refinement
    /// or a deferred submission to the clean receiver.
    private struct FrameKey: Equatable {
        let sample: Int64
        let width: Int
        let height: Int
        let edition: FilmEdition
        let overlay: Bool
        let signalHijack: Bool
        let m1Slice: Bool
        let metalFX: Bool
        let flip: Bool
        let live: FilmLiveControls
    }
    private var lastFrameKey: FrameKey?
    var reducedFlash = false
    var reducedMotion = false
    private let audioDrive = LiveAudioDrive()

    /// The next draw renders even if nothing in the frame key changed (window shown again, screen changed...).
    func invalidateFrame() {
        lastFrameKey = nil
        heldRetries = 0
        #if BOO_FILM_TEMPORAL
        if interpolationEnabled || nextRender != nil { resetInterpolation() }
        #endif
        #if BOO_FILM_CODEC
        filmRenderer.codec?.invalidate()
        #endif
    }

    /// A snapshot for the Technologies panel; never touches the GPU.
    func liveSnapshot() -> TechnologySnapshot {
        liveTimingLock.lock()
        let frames = completedLiveFrames
        let failure = liveCommandFailure
        liveTimingLock.unlock()
        var snapshot = TechnologySnapshot()
        snapshot.liveFilm = transportClock != nil
        snapshot.framesCompleted = frames
        snapshot.commandFailure = failure
        snapshot.filmPlaying = transportClock?.isPlaying ?? false
        let screen = liveView?.window?.screen
        snapshot.displayMaxHz = screen?.maximumFramesPerSecond
        snapshot.displayEDR = screen.map {
            ($0.maximumExtendedDynamicRangeColorComponentValue, $0.maximumPotentialExtendedDynamicRangeColorComponentValue)
        }
        snapshot.timing = hudTiming?.snapshot()
        snapshot.scorePlaying = score?.isPlaying ?? false
        snapshot.muted = isMuted
        snapshot.songSlot = soundtrack?.slot ?? 0
        snapshot.metalFXEnabled = useMetalFX
        snapshot.m1Slice = useM1Slice
        snapshot.signalHijack = enableSignalHijack
        snapshot.demo = demoFrame
        snapshot.rayMode = demoRayMode
        snapshot.rayGlass = demoRayGlass
        #if BOO_FILM_TEMPORAL
        snapshot.temporalEnabled = filmRenderer.demoMesh?.temporalEnabled == true
        snapshot.temporalSupported = filmRenderer.demoMesh?.supportsTemporal
        snapshot.denoiseEnabled = filmRenderer.demoMesh?.denoiseEnabled == true
        snapshot.denoiseSupported = filmRenderer.demoMesh?.supportsDenoise
        snapshot.interpolationSupported = filmRenderer.demoMesh?.supportsInterpolation == true
        snapshot.interpolationEnabled = interpolationEnabled
        snapshot.interpolationHz = snapshot.displayMaxHz ?? 0
        if interpolationEnabled {
            let stats = interpolationTiming.snapshot()
            snapshot.interpolationNative = stats.nativeShown
            snapshot.interpolationGenerated = stats.generatedShown
            snapshot.interpolationActive = snapshot.filmPlaying && snapshot.interpolationHz >= 120 &&
                filmRenderer.demoMesh?.displayedPair != nil && stats.generatedRecent > 0
        }
        #endif
        #if BOO_FILM_FOG
        snapshot.fogEnabled = filmRenderer.demoMesh?.fogEnabled == true
        snapshot.fogFailed = demoFogFailed
        #endif
        snapshot.preparingRays = demoRayPreparing
        snapshot.textureEvidence = textureEvidence
        snapshot.particlesEnabled = filmRenderer.particlesEnabled
        snapshot.bloomEnabled = filmRenderer.bloomEnabled
        snapshot.gradeEnabled = filmRenderer.filmGradeEnabled
        #if BOO_FILM_SHADING
        snapshot.shadingRequest = filmRenderer.demoMesh?.shadingRequest ?? .init()
        snapshot.cacheRequest = filmRenderer.demoMesh?.cacheRequest ?? .init()
        #endif
        snapshot.focusEnabled = filmRenderer.depthOfFieldEnabled
        snapshot.audioResponse = filmRenderer.reactiveAudioEnabled
        #if BOO_FILM_CLEAN
        snapshot.clean = filmRenderer.demoMesh?.cleanFeed?.status
        #endif
        #if BOO_FILM_CODEC
        snapshot.hardwareCodec = filmRenderer.codec?.status
        #endif
        #if BOO_FILM_DIRECTOR
        snapshot.director = filmRenderer.director?.status
        #endif
        snapshot.tensorCaustics = useM1Slice ? pipeline.usesNeuralCaustics : filmRenderer.usesFilmTensorCaustics
        snapshot.reducedFlash = reducedFlash
        snapshot.reducedMotion = reducedMotion
        snapshot.live = filmRenderer.completedFilmState(demoFrame)
        return snapshot
    }
    weak var liveView: MTKView?

    var useMetalFX: Bool {
        get { filmRenderer.useMetalFX }
        set { filmRenderer.useMetalFX = newValue }
    }

    var enableSignalHijack: Bool {
        get { filmRenderer.enableSignalHijack }
        set { filmRenderer.enableSignalHijack = newValue }
    }

    var edition: FilmEdition {
        get { filmRenderer.edition }
        set {
            let changed = (filmRenderer.edition != newValue)
            filmRenderer.edition = newValue
            updateEditionMenuStates()
            if changed { resetDemoEvidence() }
            if changed, transportClock != nil {
                swapScoreForEdition(newValue)
            }
        }
    }

    init(libraryURL: URL, resourcesURL: URL, useNeuralCaustics: Bool, edition: FilmEdition = .family) throws {
        self.resourcesURL = resourcesURL
        let pipeline = try TaipeiPipeline(libraryURL: libraryURL, useNeuralCaustics: useNeuralCaustics)
        filmRenderer = try FilmRenderer(pipeline: pipeline, resourcesURL: resourcesURL, edition: edition)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    @objc func toggleMute(_ sender: Any?) {
        isMuted.toggle()
        if let soundtrack {
            soundtrack.muted = isMuted
        } else {
            score?.volume = isMuted ? 0 : 1
        }
    }

    @objc func toggleReducedFlash(_ sender: Any?) {
        reducedFlash.toggle()
        resetDemoEvidence()
    }
    @objc func toggleReducedMotion(_ sender: Any?) {
        reducedMotion.toggle()
        resetDemoEvidence()
    }

    // Choosing a track keeps the user's mute setting.
    private func changeTrack(_ change: (SoundtrackDeck) -> Bool) {
        guard let soundtrack else { return }
        _ = change(soundtrack)
    }

    /// Every transport action reaches the song at once; the deck's timer is only a backup and the fade.
    private func transport(seeking: Bool = true, _ action: (FilmTransportClock) -> Bool) {
        // After a render failure the picture is frozen for good; sound must not restart over it.
        guard let clock = transportClock, recordedLiveCommandFailure() == nil else { return }
        let pausing = !seeking && clock.isPlaying
        guard action(clock) else { return }
        onTransport?()
        var reset = seeking || demoRayMode == .held
        #if BOO_FILM_TEMPORAL
        reset = reset || interpolationEnabled || filmRenderer.demoMesh?.temporalEnabled == true ||
            filmRenderer.demoMesh?.denoiseEnabled == true
        #endif
        if reset { resetDemoEvidence() }
        else if pausing { filmRenderer.demoMesh?.resetMotionBlur() }
        #if BOO_FILM_DIRECTOR
        if seeking, let director = filmRenderer.director {
            director.reset()
            invalidateFrame()
        }
        #endif
        #if BOO_FILM_CODEC
        if filmRenderer.codec != nil { invalidateFrame() }
        #endif
        soundtrack?.apply()
    }

    @objc func playOrPause(_ sender: Any?) { togglePlayPause() }
    @objc func nextAct(_ sender: Any?) { transport { $0.jumpAct(1) != nil } }
    @objc func previousAct(_ sender: Any?) { transport { $0.jumpAct(-1) != nil } }
    @objc func restartFilm(_ sender: Any?) { transport { $0.restart(); return true } }
    @objc func stepBack(_ sender: Any?) { transport { $0.stepFrame(-1) } }
    @objc func stepForward(_ sender: Any?) { transport { $0.stepFrame(1) } }
    @objc func volumeUp(_ sender: Any?) { changeVolume(0.05) }
    @objc func volumeDown(_ sender: Any?) { changeVolume(-0.05) }

    private func changeVolume(_ delta: Float) {
        guard let soundtrack else { return }
        soundtrack.volume = max(0, min(1, ((soundtrack.volume + delta) * 20).rounded() / 20))
        volumeNoticeUntil = Date(timeIntervalSinceNow: 1.5)
    }

    @objc func toggleCaptions(_ sender: Any?) {
        showCaptions.toggle()
    }

    private func updateCaption(in view: MTKView, seconds: Double) {
        guard let view = view as? TaipeiView, let captionStrings else { return }
        let caption = FilmCaptions.evaluate(seconds: seconds,
                                            midnight: edition == .midnight, enabled: showCaptions)
        view.captionView.raised = showProgress
        // The volume level briefly takes the caption's place, except over the closing card.
        if volumeNoticeUntil > Date(), caption?.key != FilmCaptions.endCardKey, let soundtrack {
            let level = Int((soundtrack.volume * 100).rounded())
            view.captionView.show(isMuted ? "🔇 \(level)%" : "🔊 \(level)%", alpha: 1)
            return
        }
        view.captionView.show(caption.map { captionStrings.text($0.key, fallback: "") } ?? "",
                              alpha: caption?.alpha ?? 0)
    }

    @objc func openSong(_ sender: Any?) {
        guard let soundtrack, let window = NSApp.mainWindow ?? NSApp.windows.first(where: { $0.contentView is TaipeiView }),
              window.attachedSheet == nil else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.beginSheetModal(for: window) { [weak self, weak soundtrack] response in
            guard response == .OK, let url = panel.url, let self, let soundtrack else { return }
            do {
                try soundtrack.loadCustom(url)
                self.audioDrive.invalidateAnalysis(for: url)
                self.customSongMenuItem?.title = url.deletingPathExtension().lastPathComponent
                self.customSongMenuItem?.isHidden = false
            } catch {
                fputs("Could not play \(url.lastPathComponent): \(error)\n", stderr)
                let alert = NSAlert()
                alert.messageText = self.captionStrings?.text("mac.alert.song_failed",
                                                              fallback: "That file could not be played.") ?? ""
                alert.informativeText = url.lastPathComponent
                DispatchQueue.main.async { alert.beginSheetModal(for: window) }
            }
        }
    }

    @objc func nextTrack(_ sender: Any?) { changeTrack { $0.next() } }
    @objc func previousTrack(_ sender: Any?) { changeTrack { $0.previous() } }
    @objc func selectTrack(_ sender: NSMenuItem) { changeTrack { $0.select(sender.tag) } }

    private func swapScoreForEdition(_ newEdition: FilmEdition) {
        guard let clock = transportClock else { return }
        let targetVolume: Float = isMuted ? 0 : (score?.volume ?? 1)
        do {
            let newScore = try loadScorePlayer(
                for: newEdition,
                resourcesURL: resourcesURL,
                expectedDuration: filmRenderer.durationSeconds,
                volume: targetVolume
            )
            clock.replacePlayhead(newScore)
            score = newScore
            soundtrack?.apply()
        } catch {
            fputs("Failed to switch score to \(newEdition.rawValue): \(error)\n", stderr)
        }
    }

    @objc func selectFamilyEdition(_ sender: Any?) {
        edition = .family
    }

    @objc func selectMidnightEdition(_ sender: Any?) {
        edition = .midnight
    }

    func updateEditionMenuStates() {
        familyEditionMenuItem?.state = (edition == .family) ? .on : .off
        midnightEditionMenuItem?.state = (edition == .midnight) ? .on : .off
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(selectFamilyEdition(_:)) {
            menuItem.state = (edition == .family) ? .on : .off
        } else if menuItem.action == #selector(selectMidnightEdition(_:)) {
            menuItem.state = (edition == .midnight) ? .on : .off
        } else if menuItem.action == #selector(selectTrack(_:)) {
            menuItem.state = (soundtrack?.slot == menuItem.tag) ? .on : .off
        } else if menuItem.action == #selector(toggleCaptions(_:)) {
            menuItem.state = showCaptions ? .on : .off
        } else if menuItem.action == #selector(toggleReducedFlash(_:)) {
            menuItem.state = reducedFlash ? .on : .off
        } else if menuItem.action == #selector(toggleReducedMotion(_:)) {
            menuItem.state = reducedMotion ? .on : .off
        }
        return true
    }

    func togglePlayPause() {
        transport(seeking: false) { $0.togglePlayPause(); return true }
    }

    func scrub(by deltaSeconds: Double) {
        transport { $0.seek(by: deltaSeconds); return true }
    }

    func jumpToScene(_ oneBasedIndex: Int) {
        transport { $0.jumpToScene(oneBasedIndex) != nil }
    }

    @objc func toggleOverlay() {
        showOverlay.toggle()
        hudMinimized = false
        hudTiming = showOverlay ? FilmTiming() : nil
        onSettingsChanged?()
    }

    func toggleSignalHijack() {
        enableSignalHijack.toggle()
        resetDemoEvidence()
        onSettingsChanged?()
    }

    func resetDemoEvidence() {
        demoRevision &+= 1
        #if BOO_FILM_TEMPORAL
        resetInterpolation()
        #endif
        demoFrame = nil
        filmRenderer.demoMesh?.resetHistory()
        filmRenderer.demoMesh?.resetMotionBlur()
        #if BOO_FILM_TEMPORAL
        filmRenderer.demoMesh?.resetTemporal()
        #endif
        #if BOO_FILM_CLEAN
        filmRenderer.demoMesh?.cleanFeed?.invalidate()
        #endif
        if hudTiming != nil { hudTiming = FilmTiming() }
        invalidateFrame()
    }

    func recordedLiveGpuTimings() -> (timings: [Double], firstFrameNanos: UInt64?) {
        liveTimingLock.lock()
        defer { liveTimingLock.unlock() }
        return (liveGpuMilliseconds, firstLiveFrameNanos)
    }

    func recordedLiveCommandFailure() -> String? {
        liveTimingLock.lock()
        defer { liveTimingLock.unlock() }
        return liveCommandFailure
    }

    private func liveControls(clock: FilmTransportClock, seconds: Double) -> FilmLiveControls {
        // The measured bands follow whatever is audible: the viewer's / bundled song, else the film score.
        let source: (url: URL, time: Double) = soundtrack?.audibleSong
            ?? (resourcesURL.appendingPathComponent(edition.scoreFileName), seconds)
        let audio = audioDrive.update(source: source, playing: clock.isPlaying, muted: isMuted || soundtrack?.volume == 0,
                                     reducedFlash: reducedFlash,
                                     customMaxSeconds: soundtrack?.slot == SoundtrackDeck.customSlot
                                         ? 3_600 : nil)
        var controls = FilmLiveControls()
        controls.reducedFlash = reducedFlash
        controls.reducedMotion = reducedMotion
        controls.paused = !clock.isPlaying
        controls.held = demoRayMode == .held && !clock.isPlaying && !clock.isAtEnd && !comparingTextures
        if !controls.held {
            controls.audioLow = audio.low
            controls.audioMid = audio.mid
            controls.audioHigh = audio.high
            controls.audioBeat = audio.beat
            controls.audioLevel = audio.level
        }
        #if BOO_FILM_DIRECTOR
        if filmRenderer.director != nil {
            controls.directorPlaying = clock.isPlaying
            controls.directorEnvelope = controls.directorPlaying ? audioDrive.directorEnvelope : nil
        }
        #endif
        return controls
    }

    /// A failed command buffer (reported asynchronously by Metal) or a failed encode: stop drawing, pause the
    /// film score and the song, report once, and make a timed run fail.
    private func handleRenderFailure(_ error: Error, view: MTKView?) {
        lastFrameKey = nil
        filmRenderer.demoMesh?.resetHistory()
        #if BOO_FILM_TEMPORAL
        filmRenderer.demoMesh?.resetTemporal()
        #endif
        #if BOO_FILM_CLEAN
        filmRenderer.demoMesh?.cleanFeed?.stop()
        #endif
        liveTimingLock.lock()
        if liveCommandFailure == nil { liveCommandFailure = String(describing: error) }
        liveTimingLock.unlock()
        view?.isPaused = true
        transportClock?.pause()
        soundtrack?.apply()
        fputs("\(error)\n", stderr)
        if presentationAudit != nil {
            exit(1)
        }
        if !hasShownRenderErrorAlert {
            hasShownRenderErrorAlert = true
            let errorMessage = String(describing: error)
            DispatchQueue.main.async {
                let alert = NSAlert()
                alert.alertStyle = .critical
                alert.messageText = "Rendering Error"
                alert.informativeText = errorMessage
                alert.addButton(withTitle: "OK")
                alert.runModal()
            }
        }
    }

    func draw(in view: MTKView) {
        guard let clock = transportClock else { return }
        // One sample for the picture, its text, the clean output and the frame key.
        let sample = clock.currentSample
        let seconds = Double(sample) / Double(clock.sampleRate)
        updateCaption(in: view, seconds: seconds)
        // Keep the held picture and its clean output intact under the comparison.
        if comparingTextures && demoRayMode == .held { return }
        let live = liveControls(clock: clock, seconds: seconds)
        #if BOO_FILM_CODEC
        if let codec = filmRenderer.codec, codec.playing != clock.isPlaying {
            codec.playing = clock.isPlaying
            invalidateFrame() // Paused draws use the shader, with no new codec submission.
        }
        #endif
        let key = FrameKey(
            sample: sample,
            width: Int(view.drawableSize.width), height: Int(view.drawableSize.height),
            edition: edition, overlay: showProgress, signalHijack: enableSignalHijack,
            m1Slice: useM1Slice, metalFX: useMetalFX, flip: flipFilmRaster, live: live)
        // Paused, finished or otherwise unchanged: the presented frame is still right. Captions and the volume
        // notice are views, updated above.
        #if BOO_FILM_CLEAN
        if let mesh = filmRenderer.demoMesh, let feed = mesh.cleanFeed {
            let suspended = view.inLiveResize || view.window?.isMiniaturized == true || NSApp.isHidden
            if mesh.suspendCleanFeed != suspended {
                mesh.suspendCleanFeed = suspended
                if !suspended { lastFrameKey = nil }
            }
            if feed.needsHeldFrame { lastFrameKey = nil }
        }
        #endif
        if live.held && filmRenderer.demoMesh?.refining == true { return }
        if key == lastFrameKey {
            guard live.held, filmRenderer.demoMesh?.canRefine == true, !view.inLiveResize,
                  view.window?.occlusionState.contains(.visible) == true else { return }
        }
        #if BOO_FILM_TEMPORAL
        let interpolating = interpolationReady(view, playing: clock.isPlaying)
        if interpolating, let deadline = nextRender, endpoint == nil, seconds < deadline - 0.003 {
            return
        }
        let saved = interpolating ? endpoint : nil
        let sourceRender = saved == nil
        #else
        let interpolating = false
        let sourceRender = true
        #endif
        guard inFlightSemaphore.wait(timeout: .now()) == .success else { return }
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let command = pipeline.queue.makeCommandBuffer() else {
            inFlightSemaphore.signal()
            return
        }
        let sem = inFlightSemaphore
        let audit = presentationAudit
        let moving = clock.isPlaying
        let sampleBudget = moving && !view.inLiveResize && !interpolating && demoRayMode == .raster
        let state = filmRenderer.sceneState(at: seconds)
        let useRasterThisFrame = !useM1Slice
        let overlayThisFrame = showProgress
        let timing = hudTiming
        let cpuStart = timing == nil ? 0 : ProcessInfo.processInfo.systemUptime
        let outputHeight = pass.colorAttachments[0].texture?.height ?? Int(view.drawableSize.height)
        let budgetFrame = useRasterThisFrame && sourceRender
            ? filmRenderer.demoMesh?.beginLiveFrame(sceneID: state.id, outputHeight: outputHeight,
                                                    measured: sampleBudget) : nil
        do {
            #if BOO_FILM_TEMPORAL
            if let saved {
                try filmRenderer.presentEndpoint(command, pass: pass, pair: saved, overlay: overlayThisFrame)
                endpoint = nil
            }
            #endif
            if useRasterThisFrame && sourceRender {
                try filmRenderer.encodeFilmRaster(command, to: pass, filmSeconds: seconds,
                                                  flipVertical: flipFilmRaster, showOverlay: overlayThisFrame,
                                                  live: live)
            } else if !useRasterThisFrame {
                try filmRenderer.encode(command, to: pass, filmSeconds: seconds, showOverlay: overlayThisFrame)
            }
            #if BOO_FILM_TEMPORAL
            let counters = interpolating ? interpolationTiming : nil
            if interpolating && sourceRender {
                let prior = nextRender ?? seconds
                nextRender = (abs(prior - seconds) < 0.006 ? prior : seconds) + 1.0 / 60
                endpoint = filmRenderer.demoMesh?.displayedPair
            }
            let generated = interpolating && sourceRender && endpoint != nil
            let shownSeconds = saved?.seconds ?? endpoint?.middleSeconds ?? seconds
            counters?.submit(generated: generated)
            #else
            let shownSeconds = seconds
            #endif
            let revision = demoRevision
            let evidence = DemoFrame(mesh: useRasterThisFrame ? filmRenderer.demoMesh : nil, live: live)
            let cpuMS = timing == nil ? 0 : (ProcessInfo.processInfo.systemUptime - cpuStart) * 1000
            submissionSerial &+= 1
            let serial = submissionSerial
            if moving { heldRetries = 0 }
            let ticket = audit?.submit(film: interpolating ? shownSeconds : seconds)
            if timing != nil || audit != nil || !moving || interpolating {
                drawable.addPresentedHandler { [weak self, weak view] shown in
                    let t = shown.presentedTime
                    #if BOO_FILM_TEMPORAL
                    counters?.present(t, generated: generated)
                    #endif
                    timing?.present(t)
                    if let ticket { audit?.present(ticket, at: t) }
                    // A discarded last drawable must not strand a paused or
                    // final image. Never invalidate a newer frame or seek.
                    if !moving && !(t > 0 && t.isFinite) {
                        DispatchQueue.main.async {
                            guard let self, let view, self.submissionSerial == serial,
                                  self.demoRevision == revision, self.heldRetries < 2,
                                  self.transportClock?.isPlaying == false, !view.isPaused,
                                  view.window?.occlusionState.contains(.visible) == true else { return }
                            self.heldRetries += 1
                            self.lastFrameKey = nil
                        }
                    }
                }
            }
            command.addCompletedHandler { [weak self, weak view] cmd in
                let failure: Error? = cmd.status == .error
                    ? (cmd.error ?? PreviewError("The Metal command buffer failed.")) : nil
                #if BOO_FILM_TEMPORAL
                if cmd.status == .completed { counters?.complete(rendered: sourceRender) }
                #endif
                if sourceRender, cmd.status == .completed, let self {
                    self.liveTimingLock.lock()
                    self.completedLiveFrames += 1
                    if audit != nil, cmd.gpuEndTime > cmd.gpuStartTime, cmd.gpuStartTime > 0 {
                        let completedNanos = DispatchTime.now().uptimeNanoseconds
                        if self.firstLiveFrameNanos == nil {
                            self.firstLiveFrameNanos = completedNanos
                            StartupTrace.report(launch: processLaunchNanos, through: "first live frame")
                        }
                        self.liveGpuMilliseconds.append((cmd.gpuEndTime - cmd.gpuStartTime) * 1000.0)
                    }
                    self.liveTimingLock.unlock()
                    if useRasterThisFrame {
                        // The render budget state is also read by encode() every frame on main; update it there.
                        let ms = cmd.gpuStartTime > 0 && cmd.gpuEndTime > cmd.gpuStartTime
                            ? (cmd.gpuEndTime - cmd.gpuStartTime) * 1000.0 : 0
                        timing?.record(cpuMS: cpuMS, gpuMS: ms)
                        DispatchQueue.main.async { [weak self] in
                            guard let self, revision == self.demoRevision else { return }
                            self.demoFrame = evidence.timed(ms)
                            // Keep the optional ray workload out of the raster resolution budget.
                            if sampleBudget, let budgetFrame, ms > 0 {
                                self.filmRenderer.demoMesh?.recordMeasuredGpuTime(budgetFrame, gpuMs: ms)
                            }
                        }
                    }
                }
                if cmd.status == .completed { audit?.complete() }
                sem.signal()
                if let failure {
                    DispatchQueue.main.async { [weak self] in self?.handleRenderFailure(failure, view: view) }
                }
            }
            #if BOO_FILM_TEMPORAL
            // Allow tolerance so two refreshes at 240 Hz do not round up to three.
            if interpolating {
                command.present(drawable, afterMinimumDuration: 0.007)
            } else { command.present(drawable) }
            #else
            command.present(drawable)
            #endif
            command.commit()
            lastFrameKey = key
        } catch {
            // Command buffer was not committed; release the in-flight semaphore slot once before dropping it.
            sem.signal()
            handleRenderFailure(error, view: view)
        }
    }

    /// `lead` draws that many 60 fps frames first, so motion blur has motion to use.
    func capture(seconds: Double, height: Int, lead: Int = 0, to url: URL) throws {
        let width = height * 16 / 9
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .renderTarget
        guard let output = pipeline.device.makeTexture(descriptor: descriptor) else {
            throw PreviewError("Could not create the capture target.")
        }
        let gpuMilliseconds: Double
        let scene: FilmSceneState
        var hdrNonFinite = 0
        let useRaster = !useM1Slice
        if useRaster {
            for frame in stride(from: lead, to: 0, by: -1) {
                _ = try filmRenderer.renderFilmRasterAndWait(to: output, filmSeconds: seconds - Double(frame) / 60)
            }
            let res = try filmRenderer.renderFilmRasterCaptureAndWait(
                to: output, filmSeconds: seconds, flipVertical: flipFilmRaster, showOverlay: showOverlay)
            gpuMilliseconds = res.gpuMilliseconds
            scene = res.scene
            hdrNonFinite = res.hdrNonFiniteComponents
        } else {
            let res = try filmRenderer.renderAndWait(to: output, filmSeconds: seconds, showOverlay: showOverlay)
            gpuMilliseconds = res.gpuMilliseconds
            scene = res.scene
        }

        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        rgba.withUnsafeMutableBytes {
            output.getBytes($0.baseAddress!, bytesPerRow: width * 4,
                            from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        for pixel in stride(from: 0, to: rgba.count, by: 4) { rgba.swapAt(pixel, pixel + 2) }

        var lumaNote = ""
        if useRaster {
            let pixelCount = max(1, width * height)
            var minLuma = 1.0
            var maxLuma = 0.0
            var sumLuma = 0.0
            for pixel in stride(from: 0, to: rgba.count, by: 4) {
                let r = Double(rgba[pixel]) / 255.0
                let g = Double(rgba[pixel + 1]) / 255.0
                let b = Double(rgba[pixel + 2]) / 255.0
                let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
                if y < minLuma { minLuma = y }
                if y > maxLuma { maxLuma = y }
                sumLuma += y
            }
            let meanLuma = sumLuma / Double(pixelCount)
            if maxLuma - minLuma <= 1e-3 {
                throw PreviewError(String(format: "Film raster output is uniform (luma min=%.4f max=%.4f).", minLuma, maxLuma))
            }
            let modeTag = flipFilmRaster ? "film-raster-flip" : "film-raster"
            let causticsTag = filmRenderer.demoMesh?.lastFrameSampledCaustics == true
                ? (filmRenderer.usesFilmTensorCaustics ? "tensor" : "scalar") : "idle"
            let resTag = (try? filmRenderer.filmResolutionModeTag(outputWidth: width, outputHeight: height, sceneID: scene.id)) ?? "\(height)p"
            lumaNote = String(format: " | %@ | caustics=%@ | scale=%@ | hdr_nonfinite=%d | luma min=%.4f max=%.4f mean=%.4f",
                              modeTag, causticsTag, resTag, hdrNonFinite, minLuma, maxLuma, meanLuma)
        }

        guard let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: width * 4, bitsPerPixel: 32),
              let destination = image.bitmapData else {
            throw PreviewError("Could not create the PNG image.")
        }
        destination.update(from: rgba, count: rgba.count)
        guard let png = image.representation(using: .png, properties: [:]) else {
            throw PreviewError("Could not encode the PNG image.")
        }
        try png.write(to: url)
        print("\(pipeline.device.name) | \(width)x\(height) | t=\(seconds)s | scene=\(scene.id)\(lumaNote) | GPU \(gpuMilliseconds) ms | \(url.path)")
    }

    func profile(heights: [Int]) throws {
        print("\(pipeline.device.name) | \(pipeline.usesNeuralCaustics ? "Metal 4 SIREN" : "scalar caustic field")")
        let moments: [Float] = [1, 4, 12, 18, 22, 30, 38, 42, 46, 48, 54, 58]
        for height in heights {
            let width = height * 16 / 9
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
            descriptor.storageMode = .private
            descriptor.usage = .renderTarget
            guard let output = pipeline.device.makeTexture(descriptor: descriptor) else {
                throw PreviewError("Could not create the profile target.")
            }
            for seconds in moments {
                _ = try pipeline.renderAndWait(to: output, seconds: seconds)
            }
            let timings = try (0..<5).flatMap { _ in
                try moments.map { try pipeline.renderAndWait(to: output, seconds: $0) }
            }.sorted()
            let median = timings[timings.count / 2]
            let p95 = timings[(timings.count * 95 + 99) / 100 - 1]
            print(String(format: "%dx%d | %d frames | median %.2f ms | p95 %.2f ms | max %.2f ms",
                         width, height, timings.count, median, p95, timings[timings.count - 1]))
        }
    }

    /// `explicitSeconds` plays 120 consecutive film frames from that time, as playback would. Without it, the nine fixed
    /// moments are measured. GPU time is the command buffer's own; CPU time is the encode call alone.
    func profileFilmRaster(heights: [Int], explicitSeconds: Double? = nil, rays: Bool = false) throws {
        try filmRenderer.preloadFilmRaster()
        let moments: [Double]
        let labelNote: String
        if let t = explicitSeconds {
            moments = (0..<120).map { t + Double($0) / 60 }
            labelNote = String(format: "t=%.2fs, 120 frames", t)
        } else {
            moments = [16, 64, 118, 166, 213, 256, 284, 298, 326]
            labelNote = "9 film moments"
        }
        if rays, let mesh = filmRenderer.demoMesh {
            let root = resourcesURL.appendingPathComponent("ray-materials")
            let ray = try StartupTrace.span("ray lighting, all") {
                let ray = try mesh.makeDemoRays(libraryURL: root.appendingPathComponent("boo-ray-materials.metallib"),
                                                conversionURL: root.appendingPathComponent("conversion.json"))
                // As in the HUD: a refused spatial resolve is reported and the Ray tracing switch still works.
                do {
                    try ray.enableSplitResolve(device: mesh.device, historyDirectory: resourcesURL.appendingPathComponent("ray-history"),
                                               rasterCompanion: mesh.splitRasterCompanionSource())
                } catch { print("spatial resolve unavailable: \(error)") }
                _ = try StartupTrace.span("ray wait for structures") { try ray.atlas.diagnosticWait(timeout: 60) }
                return ray
            }
            // The HUD's Ray tracing switch on its own: rays, without paths, traced glass or the spatial resolve.
            ray.highDiffusePath = false
            ray.traceGlass = false
            ray.splitGuides = false
            mesh.installDemoRays(ray)
        }
        let passes = explicitSeconds != nil ? 1 : 4
        let causticsMode = filmRenderer.usesFilmTensorCaustics ? "Metal 4 SIREN" : "scalar SIREN fallback"
        print("\(pipeline.device.name) | film-raster (\(labelNote)) | \(causticsMode)\(rays ? " | ray tracing" : "")")
        func percentiles(_ values: [Double]) -> (median: Double, p95: Double, max: Double) {
            let v = values.sorted()
            return (v[v.count / 2], v[(v.count * 95 + 99) / 100 - 1], v[v.count - 1])
        }
        var reported = false
        for height in heights {
            let width = height * 16 / 9
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
            descriptor.storageMode = .private
            descriptor.usage = .renderTarget
            guard let output = pipeline.device.makeTexture(descriptor: descriptor) else {
                throw PreviewError("Could not create the film raster profile target.")
            }
            for seconds in moments {
                try autoreleasepool {
                    if reported {
                        _ = try filmRenderer.renderFilmRasterAndWait(to: output, filmSeconds: seconds)
                    } else {
                        _ = try StartupTrace.span("first frame") { try filmRenderer.renderFilmRasterAndWait(to: output, filmSeconds: seconds) }
                        StartupTrace.report(launch: processLaunchNanos, through: "first frame")
                        reported = true
                    }
                }
            }
            var gpu: [Double] = [], cpu: [Double] = [], rayFrames = 0
            for _ in 0..<passes {
                for seconds in moments {
                    try autoreleasepool {
                        let frame = try filmRenderer.renderFilmRasterAndWait(to: output, filmSeconds: seconds)
                        gpu.append(frame.gpuMilliseconds)
                        cpu.append(frame.cpuMilliseconds)
                        if filmRenderer.demoMesh?.rayLighting?.lastReport.usedRay == true { rayFrames += 1 }
                    }
                }
            }
            let g = percentiles(gpu), c = percentiles(cpu)
            print(String(format: "%dx%d | %d frames | median %.2f ms | p95 %.2f ms | max %.2f ms | CPU median %.3f ms | CPU p95 %.3f ms%@",
                         width, height, gpu.count, g.median, g.p95, g.max, c.median, c.p95,
                         rays ? " | \(rayFrames) ray frames" : ""))
        }
        let mem = processMemoryFootprintMB()
        print(String(format: "footprint %.1f MB (peak %.1f MB)", mem.currentMB, mem.peakMB))
    }

    @discardableResult
    func profileFilmBudget(launchStartNanos: UInt64) throws -> Bool {
        try filmRenderer.preloadFilmRaster()
        let width = 2560
        let height = 1440
        let budgetMs = 16.6
        let warmupFrames = 60
        let measuredFrames = 240

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.storageMode = .private
        descriptor.usage = .renderTarget
        guard let output = pipeline.device.makeTexture(descriptor: descriptor) else {
            throw PreviewError("Could not create the 1440p --profile-film target.")
        }

        // 3 samples per scene (7 scenes = 21 samples), avoiding scene boundaries,
        // including each scene's heaviest moment (e.g. neural_velvet 118 s, particle_mutiny 213 s, orbital cutaway 298 s).
        let samples: [(scene: String, seconds: Double)] = [
            ("taipei_intro", 16),
            ("taipei_intro", 27),
            ("taipei_intro", 38),
            ("mirror_intelligence", 51),
            ("mirror_intelligence", 78),
            ("mirror_intelligence", 86),
            ("neural_velvet", 105),
            ("neural_velvet", 118),
            ("neural_velvet", 143),
            ("madame_n", 155),
            ("madame_n", 166),
            ("madame_n", 188),
            ("particle_mutiny", 200),
            ("particle_mutiny", 213),
            ("particle_mutiny", 225),
            ("signal_hijack", 248),
            ("signal_hijack", 256),
            ("signal_hijack", 271),
            ("silicon_rebellion", 284),
            ("silicon_rebellion", 298),
            ("silicon_rebellion", 347),
        ]

        // Render first frame to measure launch-to-first-frame loading cost.
        _ = try StartupTrace.span("first frame") {
            try filmRenderer.renderFilmRasterAndWait(to: output, filmSeconds: samples[0].seconds)
        }
        let firstFrameNanos = DispatchTime.now().uptimeNanoseconds
        StartupTrace.report(launch: launchStartNanos, through: "first frame")
        let launchToFirstFrameMs = Double(firstFrameNanos &- launchStartNanos) / 1_000_000.0

        let causticsMode = filmRenderer.usesFilmTensorCaustics ? "Metal 4 SIREN" : "scalar SIREN fallback"
        let fxMode = useMetalFX ? "MetalFX spatial auto" : "MetalFX disabled"
        print("\(pipeline.device.name) | \(width)x\(height) | \(causticsMode) | \(fxMode)")
        print(String(format: "launch to first frame: %.1f ms | %d samples (7 scenes x 3) | %d warm-up + %d measured frames/sample | budget p95 <= %.1f ms",
                     launchToFirstFrameMs, samples.count, warmupFrames, measuredFrames, budgetMs))
        print("scene                |   time | median ms |   p95 ms |   max ms | mode")
        print("---------------------+--------+-----------+----------+----------+------------------------")
        fflush(stdout)

        var overRows = 0
        var worstP95 = 0.0
        var allMedians: [Double] = []
        allMedians.reserveCapacity(samples.count)

        for (idx, sample) in samples.enumerated() {
            let state = filmRenderer.sceneState(at: sample.seconds)
            guard state.id == sample.scene else {
                throw PreviewError("Profile sample t=\(sample.seconds)s resolved to scene '\(state.id)', expected '\(sample.scene)'.")
            }
            let remainingWarmup = (idx == 0) ? max(0, warmupFrames - 1) : warmupFrames
            var switchedToMetalFX = false
            for _ in 0..<remainingWarmup {
                let res = try filmRenderer.renderFilmRasterAndWait(to: output, filmSeconds: sample.seconds)
                if filmRenderer.recordFilmGpuTime(sceneID: sample.scene, outputHeight: height, gpuMs: res.gpuMilliseconds) {
                    switchedToMetalFX = true
                }
            }
            if switchedToMetalFX {
                // Re-warm the newly activated 1080p -> 1440p MetalFX spatial scaler path before measuring 240 frames.
                for _ in 0..<warmupFrames {
                    _ = try filmRenderer.renderFilmRasterAndWait(to: output, filmSeconds: sample.seconds)
                }
            }
            var timings: [Double] = []
            timings.reserveCapacity(measuredFrames)
            for _ in 0..<measuredFrames {
                let res = try filmRenderer.renderFilmRasterAndWait(to: output, filmSeconds: sample.seconds)
                timings.append(res.gpuMilliseconds)
            }
            timings.sort()
            let median = timings[timings.count / 2]
            let p95 = timings[(timings.count * 95 + 99) / 100 - 1]
            let maxMs = timings[timings.count - 1]
            allMedians.append(median)
            if p95 > worstP95 { worstP95 = p95 }
            let isOver = p95 > budgetMs
            if isOver { overRows += 1 }
            let resTag = try filmRenderer.filmResolutionModeTag(outputWidth: width, outputHeight: height, sceneID: sample.scene)
            let flag = isOver ? " OVER" : ""
            let scenePadded = sample.scene.padding(toLength: 20, withPad: " ", startingAt: 0)
            print(String(format: "%@ | %5.0fs | %9.2f | %8.2f | %8.2f | %@%@",
                         scenePadded, Double(sample.seconds), median, p95, maxMs, resTag, flag))
            fflush(stdout)
        }

        let mem = processMemoryFootprintMB()
        let sortedMedians = allMedians.sorted()
        let overallMedian = sortedMedians[sortedMedians.count / 2]
        print(String(format: "summary | median-of-medians %.2f ms | worst p95 %.2f ms | launch-to-first-frame %.1f ms | footprint %.1f MB (peak %.1f MB)",
                     overallMedian, worstP95, launchToFirstFrameMs, mem.currentMB, mem.peakMB))
        if overRows == 0 {
            print("PROFILE FILM OK")
            fflush(stdout)
            return true
        } else {
            print("PROFILE FILM OVER (\(overRows) rows)")
            fflush(stdout)
            return false
        }
    }
}

func renderHeight(_ argument: String) throws -> Int {
    guard let height = Int(argument), (180...2160).contains(height), height.isMultiple(of: 9) else {
        throw PreviewError("Render height must be a multiple of 9 from 180 to 2160.")
    }
    return height
}

func checkFilmSeconds(_ seconds: Double) throws {
    let info = boo_timeline_info()
    let duration = Double(info.duration_samples) / Double(info.sample_rate)
    guard (0...duration).contains(seconds) else {
        throw PreviewError("Film seconds \(seconds) out of range 0...\(duration).")
    }
}

func writeScore(to url: URL, edition: FilmEdition = .family) throws {
    let sampleRate = Double(TaipeiSampleRate)
    let chunkSeconds = Int(TaipeiDurationSeconds)
    let chunkFrames = chunkSeconds * Int(TaipeiSampleRate)
    let filmChunkCount = 6 // 6 x 60 s = 360 s full film clock
    let totalFrames = chunkFrames * filmChunkCount
    guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
                                     channels: 2, interleaved: true),
          let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunkFrames)) else {
        throw PreviewError("Could not allocate the Taipei score buffer.")
    }
    var fullPcm = [Float](repeating: 0, count: totalFrames * 2)
    let editionCode: UInt32 = (edition == .midnight) ? 1 : 0
    fullPcm.withUnsafeMutableBufferPointer { buf in
        taipeiRenderScoreEdition(buf.baseAddress, Int32(totalFrames), editionCode)
    }
    guard let samples = buffer.mutableAudioBufferList.pointee.mBuffers.mData else {
        throw PreviewError("Could not access the Taipei score samples.")
    }
    let fileSettings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: sampleRate,
        AVNumberOfChannelsKey: 2,
        AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false
    ]
    let file = try AVAudioFile(forWriting: url, settings: fileSettings,
                               commonFormat: .pcmFormatFloat32, interleaved: true)
    let dst = samples.assumingMemoryBound(to: Float.self)
    let floatsPerChunk = chunkFrames * 2
    try fullPcm.withUnsafeBufferPointer { srcBuf in
        guard let base = srcBuf.baseAddress else {
            throw PreviewError("Could not read rendered Taipei score samples.")
        }
        for chunk in 0..<filmChunkCount {
            dst.update(from: base.advanced(by: chunk * floatsPerChunk), count: floatsPerChunk)
            buffer.frameLength = AVAudioFrameCount(chunkFrames)
            try file.write(from: buffer)
        }
    }
}

func loadScorePlayer(
    for edition: FilmEdition,
    resourcesURL: URL,
    expectedDuration: Double,
    volume: Float
) throws -> AVAudioPlayer {
    let url = resourcesURL.appendingPathComponent(edition.scoreFileName)
    let player = try AVAudioPlayer(contentsOf: url)
    guard abs(player.duration - expectedDuration) < 0.01, player.prepareToPlay() else {
        throw PreviewError("Could not prepare the \(Int(expectedDuration))-second \(edition.rawValue) film score.")
    }
    player.numberOfLoops = 0
    player.volume = volume
    return player
}

func sceneStartSeconds(for sceneID: String) throws -> Double {
    let info = boo_timeline_info()
    let sampleRate = Double(info.sample_rate)
    let count = boo_timeline_scene_count()
    var available: [String] = []
    available.reserveCapacity(Int(count))
    for i in 0..<count {
        let scene = boo_timeline_scene(i)
        let id = scene.id.map { String(cString: $0) } ?? ""
        available.append(id)
        if id == sceneID {
            return Double(scene.start_sample) / sampleRate
        }
    }
    throw PreviewError("Unknown scene '\(sceneID)'. Available scenes: \(available.joined(separator: ", "))")
}

func runBirdsDump(seconds: Double, edition: UInt32) throws {
    @inline(__always)
    func fmt9g(_ value: Float) -> String {
        let clean: Float = (value == 0.0) ? 0.0 : value
        return String(format: "%.9g", Double(clean))
    }

    var probe = BooFilmBirdsResult()
    guard boo_film_evaluate_birds(seconds, edition, 0, nil, 0, &probe) else {
        throw PreviewError("Failed to evaluate film birds at \(seconds)s.")
    }

    let total = Int(probe.total_count)
    var birds = [BooFilmBirdPose](repeating: BooFilmBirdPose(), count: max(1, total))
    var result = BooFilmBirdsResult()
    let ok = birds.withUnsafeMutableBufferPointer { buf in
        boo_film_evaluate_birds(seconds, edition, 0, buf.baseAddress, UInt32(total), &result)
    }
    guard ok else {
        throw PreviewError("Failed to evaluate film birds at \(seconds)s.")
    }

    print("time=\(fmt9g(result.film_time)) act=\(result.act) count=\(result.count)")

    let jointNames = ["body", "wing_l_inner", "wing_r_inner", "wing_l_outer", "wing_r_outer"]
    for i in 0..<Int(result.count) {
        var bird = birds[i]
        let id: String
        switch bird.role {
        case 0: id = "city_\(bird.index)"
        case 1: id = "mirror_witness_\(bird.index)"
        case 2: id = "kettle_\(bird.index)"
        case 3: id = "dawn_egret_\(bird.index)"
        default: id = "bird_\(bird.role)_\(bird.index)"
        }
        let species: String
        switch bird.species {
        case 0: species = "black_kite"
        case 1: species = "great_egret"
        case 2: species = "night_heron"
        default: species = "unknown_\(bird.species)"
        }
        print("bird \(id) species=\(species) pos=\(fmt9g(bird.center.0)) \(fmt9g(bird.center.1)) \(fmt9g(bird.center.2)) orient=\(fmt9g(bird.yaw)) \(fmt9g(bird.pitch)) \(fmt9g(bird.roll)) scale=\(fmt9g(bird.scale)) wing=\(fmt9g(bird.wing_lift)) \(fmt9g(bird.wing_flex))")

        withUnsafeBytes(of: &bird.transforms) { raw in
            let floats = raw.bindMemory(to: Float.self)
            for j in 0..<5 {
                let base = j * 12
                var parts: [String] = []
                parts.reserveCapacity(12)
                for k in 0..<12 {
                    parts.append(fmt9g(floats[base + k]))
                }
                print("  \(jointNames[j])=\(parts.joined(separator: " "))")
            }
        }
    }
}

func runSandboxSelfTest(renderer: TaipeiRenderer, resourcesURL: URL, edition: FilmEdition, muted: Bool) throws {
    let sandboxContainer = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"]
    let sandboxTag = (sandboxContainer?.isEmpty == false) ? "active" : "inactive"

    // 1. Verify bundled localized strings across all 24+ languages.
    let stringsDir = resourcesURL.appendingPathComponent("assets/strings", isDirectory: true)
    let langFiles = try FileManager.default.contentsOfDirectory(
        at: stringsDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
    ).filter { $0.pathExtension.lowercased() == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    guard langFiles.count >= 24 else {
        throw PreviewError("Sandbox self-test expected >= 24 language files, found \(langFiles.count).")
    }
    for file in langFiles {
        let tag = file.deletingPathExtension().lastPathComponent
        let catalog = UiStringsCatalog(resourcesURL: resourcesURL, preferredLanguage: tag)
        let title = catalog.text("mac.window_title", fallback: "")
        guard !title.isEmpty else {
            throw PreviewError("Sandbox self-test failed to load mac.window_title for language '\(tag)'.")
        }
    }

    // 2. Verify all bundled manifest assets (SHA-256) and load the full Metal film raster pipeline.
    let catalog = try AssetCatalog(resourcesURL: resourcesURL, device: renderer.pipeline.device, queue: renderer.pipeline.queue)
    var verifiedAssets = 0
    for entry in catalog.manifest.assets {
        let candidate = resourcesURL.appendingPathComponent(entry.path)
        if FileManager.default.fileExists(atPath: candidate.path) {
            let check = try catalog.verifySHA256(relativePath: entry.path, fileURL: candidate)
            guard check.matched else {
                throw PreviewError("Sandbox self-test SHA-256 mismatch for \(entry.path).")
            }
            verifiedAssets += 1
        }
    }
    guard verifiedAssets >= 21 else {
        throw PreviewError("Sandbox self-test expected >= 21 verified bundled assets, got \(verifiedAssets).")
    }
    try renderer.filmRenderer.preloadFilmRaster()

    // 3. Verify MetalFX spatial scaler creation inside the sandbox when supported by the GPU.
    let supportsMetalFX = MTLFXSpatialScalerDescriptor.supportsDevice(renderer.pipeline.device)
    if supportsMetalFX {
        let fxDesc = MTLFXSpatialScalerDescriptor()
        fxDesc.inputWidth = 1920
        fxDesc.inputHeight = 1080
        fxDesc.outputWidth = 2560
        fxDesc.outputHeight = 1440
        fxDesc.colorTextureFormat = .rgba16Float
        fxDesc.outputTextureFormat = .rgba16Float
        fxDesc.colorProcessingMode = .hdr
        guard fxDesc.makeSpatialScaler(device: renderer.pipeline.device) != nil else {
            throw PreviewError("Sandbox self-test could not create MTLFXSpatialScaler.")
        }
    }

    // 4. Render 3 representative film frames in-memory (no external filesystem writes).
    let width = 1280
    let height = 720
    let texDesc = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false
    )
    texDesc.storageMode = .private
    texDesc.usage = .renderTarget
    guard let target = renderer.pipeline.device.makeTexture(descriptor: texDesc) else {
        throw PreviewError("Sandbox self-test could not allocate render target.")
    }
    let testMoments: [Double] = [16.0, 118.0, 298.0]
    var frameTimesMs: [Double] = []
    for t in testMoments {
        let res = try renderer.filmRenderer.renderFilmRasterAndWait(to: target, filmSeconds: t)
        frameTimesMs.append(res.gpuMilliseconds)
    }

    // 5. Initialize AVAudioPlayer, play >= 2 s of audio, and exercise scene jump (key 4) + scrub (+5 s).
    let score = try loadScorePlayer(
        for: edition,
        resourcesURL: resourcesURL,
        expectedDuration: renderer.filmRenderer.durationSeconds,
        volume: muted ? 0 : 1
    )
    let clock = FilmTransportClock(
        playhead: score,
        sampleRate: renderer.filmRenderer.sampleRate,
        durationSamples: renderer.filmRenderer.durationSamples
    )
    guard clock.resume() else {
        throw PreviewError("Sandbox self-test could not start AVAudioPlayer.")
    }
    Thread.sleep(forTimeInterval: 1.0)
    guard score.isPlaying else {
        throw PreviewError("Sandbox self-test AVAudioPlayer stopped unexpectedly before jump.")
    }
    clock.jumpToScene(4)
    let afterJump = clock.currentSeconds
    Thread.sleep(forTimeInterval: 0.5)
    clock.seek(by: 5.0)
    let afterScrub = clock.currentSeconds
    Thread.sleep(forTimeInterval: 0.7)
    let finalTime = clock.currentSeconds
    let stillPlaying = score.isPlaying

    clock.pause()
    clock.restart()
    var actsReached = 0
    for act in 1..<7 where abs((clock.jumpAct(1) ?? -1) - clock.currentSeconds) < 0.02 {
        if Int(boo_timeline_scene_at(clock.currentSample + 480)) == act { actsReached += 1 }
    }
    let beforeStep = clock.currentSeconds
    clock.stepFrame(1)
    let steppedBy = clock.currentSeconds - beforeStep
    guard actsReached == 6, abs(steppedBy - 1.0 / 60.0) < 0.002 else {
        throw PreviewError("Sandbox self-test acts/step failed (acts \(actsReached), step \(steppedBy)).")
    }
    clock.resume()

    // The bundled songs must open from inside the app and follow the real clock (muted).
    let deck = SoundtrackDeck(resourcesURL: resourcesURL)
    deck.muted = true
    deck.filmState = { (clock.isPlaying, clock.durationSeconds - clock.currentSeconds) }
    var songsPlayed = 0
    for slot in 1...SoundtrackDeck.songFiles.count {
        deck.select(slot)
        Thread.sleep(forTimeInterval: 0.4)
        if deck.slot == slot, deck.player?.isPlaying == true, (deck.player?.currentTime ?? 0) > 0.1 { songsPlayed += 1 }
    }
    clock.pause()
    deck.apply()
    let songStopped = deck.player?.isPlaying == false
    deck.select(0)
    score.stop()
    guard songsPlayed == SoundtrackDeck.songFiles.count, songStopped else {
        throw PreviewError("Sandbox self-test songs failed (played \(songsPlayed), stopped with film: \(songStopped)).")
    }

    guard stillPlaying, afterJump >= 145.0, afterScrub >= afterJump + 4.5, finalTime >= afterScrub + 0.3 else {
        throw PreviewError(String(
            format: "Sandbox self-test transport/audio mismatch (playing=%@, jump=%.2f, scrub=%.2f, final=%.2f).",
            String(stillPlaying), afterJump, afterScrub, finalTime
        ))
    }

    let causticsTag = renderer.filmRenderer.usesFilmTensorCaustics ? "Metal 4 tensor" : "scalar"
    let fxTag = supportsMetalFX ? "MetalFX OK" : "MetalFX N/A"
    print(String(
        format: "sandbox=%@ | assets=%d | languages=%d | %@ | %@ | 3 frames (%.2f, %.2f, %.2f ms) | audio 2.2s jump4=%.1fs scrub+5=%.1fs final=%.1fs",
        sandboxTag, verifiedAssets, langFiles.count, causticsTag, fxTag,
        frameTimesMs[0], frameTimesMs[1], frameTimesMs[2], afterJump, afterScrub, finalTime
    ))
    print("songs \(songsPlayed)/\(SoundtrackDeck.songFiles.count) played and paused with the film")
    print("SANDBOX OK")
    fflush(stdout)
}

func printHelp() {
    let text = """
    Usage: TaipeiPreview [options] [seconds output.png [height]]

    Default playback and CLI captures use the full 360 s film raster pipeline for all
    film times (0-360 s). Interactive parity previews open with the HUD.

    Options:
      -h, --help                   Show this help text and exit
      --edition family|midnight    Select Family (default) or Midnight edition
      --overlay / --no-overlay     Start with the HUD shown / hidden
      --m1-slice                   Use the legacy 60 s M1 Taipei slice renderer
      --film-raster                No-op alias (film raster is now the default)
      --no-film-raster             Alias for --m1-slice
      --film-raster-flip           Flip film raster output vertically (diagnostic)
      --no-tensor, --scalar        Use scalar Metal compute instead of Metal 4 tensors
      --no-metalfx                 Disable MetalFX spatial upscaling
      --enable-signal-hijack       Enable Signal Hijack shader codec substitute
      --lang <tag>                 Override UI language tag (e.g. en-US)
      --muted                      Start live playback muted
      --duration <seconds>         Audit live GPU and display timings, fail on missing presentation, exit
      --show-technologies          Open the Technologies window at launch
      --scene <id>                 Start live playback or capture at scene <id>
      --seconds <t>                Film time (0 to <360 for launch, 0 to 360 for capture)
      --out <path.png>             Render a single PNG frame and exit
      --export-clean               Write packed RGB10A2 to --out before presentation and exit
      --lead <n>                   Draw n frames (1-60) before --out, so motion blur shows
      --height <h>                 PNG height (180-2160) or timed output (180-1440), multiple of 9

    Diagnostics & self-tests:
      --credits                    Print third-party credits and attributions and exit
      --technologies               Print the localized technology table (standalone probes, not the live film)
      --timeline                   Print the 7 scenes and durations from film_360s.json
      --assets                     Verify all bundled .bmesh/.btex assets against manifest
      --bphys-dump <track> <t>     Dump baked physics transform at <t> s
      --birds-dump <t>             Dump authored bird poses at <t> s
      --constants-dump <t>         Dump SceneConstants and active parts at <t> s
      --selftest-film-core         Run film core layout and part-window self-tests
      --selftest-transport         Run audio-clock transport self-tests
      --selftest-soundtrack        Run silent checks of the bundled songs
      --selftest-motion-blur       Check when the film blurs and when it stays sharp
      --selftest-captions          Run checks of caption timing and translations
      --selftest-sandbox           Verify assets, languages, Metal/MetalFX, 3 frames, 2s audio
      --selftest-live-input        With --duration, dispatch scene jump (4) and +5s scrub keys
      --profile-film               Profile 21 film samples at 1440p against 16.6 ms p95
      --profile <h>...             Profile render heights (film raster; --m1-slice for M1) and print the
                                   start-up stages; --seconds <t> plays 120 frames from <t>
      --profile-rays               With --profile, light with Metal rays (needs the parity preview's libraries)

    Live controls:
      Space                        Play / Pause
      Left / Right                 Scrub -5 s / +5 s (hold Shift for +/-30 s)
      1-7                          Jump to scene 1-7
      H                            Show the full HUD or hide it for clean cinema
      Tab / F1                     Cycle full HUD, compact strip, docked tab and clean cinema
      Backtick                     Cycle full, compact and docked like Windows
      I                            Show live statistics and resolution choices
      F / Ctrl-Cmd-F               Enter or leave full screen
      Shift-N                      Compare neural textures, original and error
      Esc                          Return to the film or close the HUD
      V                            Toggle Signal Hijack shader codec substitute
      Cmd-T                        Open Technologies panel
      Cmd-Shift-M                  Toggle mute
      Film menu                    Reduce Flashing / Reduce Motion (both off by default)
    """
    print(text)
    print("  --selftest-tech-hud          Check demo switches, fallback, film frames and neural texture quality")
    #if BOO_FILM_CLEAN
    print("  --clean-output               Send clean RGB10A2 to the bundled XPC receiver (O toggles)")
    print("  --selftest-clean-output      Verify receiver hashes, resets, HUD and codec isolation")
    #endif
    print("  --trace-orchid               Profile Glass Orchid and the CPU control in Instruments")
    #if BOO_FILM_DIRECTOR
    print("  --coreml-director           Enable the Madame N director for live playback")
    print("  --selftest-held-history     Check paused High HDR accumulation and invalidation")
    print("  --selftest-ray-glass        Check primary glass queries, split shading and raster fallback")
    #if BOO_FILM_TEMPORAL
    print("  --selftest-temporal         Check motion, temporal MetalFX, fallback, cuts and clean output")
    print("  --selftest-denoise          Check High ray guides, temporal denoising, motion and exact bypass")
    print("  --selftest-interpolation    Compare MetalFX midpoints with real frames and check bypass")
    #endif
    #if BOO_FILM_FOG
    print("  --selftest-froxel-fog       Check volume injection, lighting, integration, composite and fallback")
    #endif
    print("  --selftest-film-director    Check model fidelity and scene modulation offscreen")
    #endif
    #if BOO_FILM_SHADING
    print("  --selftest-neural-shading   Check neural HDR grading, PSNR, split and scalar fallback")
    print("  --selftest-radiance-cache   Check online learning, half-resolution inference and split comparison")
    print("  --selftest-live-hud         Exercise a muted window, mouse targets, full screen and live effects")
    print("  --selftest-live-interpolation  Measure source and generated display timestamps in a muted window")
    #endif
    #if BOO_FILM_CODEC
    print("  --hardware-codec             Try hardware H.264 during live Signal Hijack")
    print("  --selftest-film-codec        Check clean canvas and hardware delivery offscreen")
    #endif
}

/// Keep the application loop servicing presentation callbacks during shutdown.
@MainActor private func awaitFilmEvents(until deadline: DispatchTime, ready: @escaping @MainActor () -> Bool,
                                        then finish: @escaping @MainActor () -> Void) {
    if ready() || DispatchTime.now() >= deadline { finish(); return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
        awaitFilmEvents(until: deadline, ready: ready, then: finish)
    }
}

@MainActor func runPreview() throws {
    let rawArguments = Array(CommandLine.arguments.dropFirst())
    if rawArguments.contains("--help") || rawArguments.contains("-h") {
        printHelp()
        return
    }
    if rawArguments.contains("--credits") {
        print(AppCredits.text)
        return
    }
    if rawArguments.contains("--render-score") {
        var scoreEdition: FilmEdition = .family
        var renderScoreArgs: [String] = []
        var i = 0
        while i < rawArguments.count {
            let arg = rawArguments[i]
            if arg == "--render-score" {
                i += 1
            } else if arg == "--edition" {
                guard i + 1 < rawArguments.count, let parsed = FilmEdition(cliValue: rawArguments[i + 1]) else {
                    throw PreviewError("Invalid --edition value for --render-score (expected family or midnight).")
                }
                scoreEdition = parsed
                i += 2
            } else if arg.hasPrefix("--edition=") {
                let val = String(arg.dropFirst("--edition=".count))
                guard let parsed = FilmEdition(cliValue: val) else {
                    throw PreviewError("Invalid --edition value for --render-score (expected family or midnight).")
                }
                scoreEdition = parsed
                i += 1
            } else {
                guard !arg.hasPrefix("--") else {
                    throw PreviewError("Usage: TaipeiPreview --render-score [family|midnight] <output.wav>")
                }
                renderScoreArgs.append(arg)
                i += 1
            }
        }
        let outPath: String
        if renderScoreArgs.count == 1 {
            outPath = renderScoreArgs[0]
        } else if renderScoreArgs.count == 2 {
            if let parsed = FilmEdition(cliValue: renderScoreArgs[0]) {
                scoreEdition = parsed
                outPath = renderScoreArgs[1]
            } else if let parsed = FilmEdition(cliValue: renderScoreArgs[1]) {
                scoreEdition = parsed
                outPath = renderScoreArgs[0]
            } else {
                throw PreviewError("Usage: TaipeiPreview --render-score [family|midnight] <output.wav>")
            }
        } else {
            throw PreviewError("Usage: TaipeiPreview --render-score [family|midnight] <output.wav>")
        }
        try writeScore(to: URL(fileURLWithPath: outPath), edition: scoreEdition)
        return
    }

    let usage = "Usage: TaipeiPreview [--help] [--credits] [--no-tensor|--scalar] [--no-metalfx] [--edition family|midnight] [--overlay] [--m1-slice] [--film-raster] [--film-raster-flip] [--enable-signal-hijack] [[--muted] [--duration s] [--show-technologies] [--scene id] [--seconds t --out output.png [--height h]] | --technologies | --timeline | --assets | --bphys-dump <track> <seconds> | --birds-dump <seconds> | --constants-dump <film-seconds> | --selftest-film-core | --selftest-transport | --profile-film | --profile heights... | seconds output.png [height]]"
    var useNeuralCaustics = true
    var useMetalFX = true
    var edition: FilmEdition = .family
    var preferredLanguage: String?
    var arguments: [String] = []
    var argIndex = 0
    while argIndex < rawArguments.count {
        let arg = rawArguments[argIndex]
        if arg == "--scalar" || arg == "--no-tensor" {
            useNeuralCaustics = false
            argIndex += 1
        } else if arg == "--no-metalfx" {
            useMetalFX = false
            argIndex += 1
        } else if arg == "--lang" {
            guard argIndex + 1 < rawArguments.count, !rawArguments[argIndex + 1].isEmpty,
                  !rawArguments[argIndex + 1].hasPrefix("--") else {
                throw PreviewError("Missing language tag after --lang.")
            }
            preferredLanguage = rawArguments[argIndex + 1]
            argIndex += 2
        } else if arg.hasPrefix("--lang=") {
            guard arg != "--lang=", !arg.hasPrefix("--lang=--") else { throw PreviewError("Missing language tag after --lang.") }
            preferredLanguage = String(arg.dropFirst("--lang=".count))
            argIndex += 1
        } else if arg == "--edition" {
            guard argIndex + 1 < rawArguments.count else {
                throw PreviewError("Missing value after --edition (expected family or midnight).")
            }
            let value = rawArguments[argIndex + 1]
            guard let parsed = FilmEdition(cliValue: value) else {
                throw PreviewError("Unknown edition '\(value)' (expected family or midnight).")
            }
            edition = parsed
            argIndex += 2
        } else if arg.hasPrefix("--edition=") {
            let value = String(arg.dropFirst("--edition=".count))
            guard let parsed = FilmEdition(cliValue: value) else {
                throw PreviewError("Unknown edition '\(value)' (expected family or midnight).")
            }
            edition = parsed
            argIndex += 1
        } else {
            arguments.append(arg)
            argIndex += 1
        }
    }

    let resources: URL
    if let bundleResources = Bundle.main.resourceURL {
        resources = bundleResources
    } else {
        let executable = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).standardizedFileURL
        resources = executable.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources")
    }
    let timelineURL = resources.appendingPathComponent("film_360s.json")
    guard StartupTrace.span("cue timeline", { boo_timeline_load(timelineURL.path) }) else {
        throw PreviewError("Could not load cue timeline at \(timelineURL.path).")
    }
    if arguments == ["--selftest-captions"] {
        guard let resourcesURL = Bundle.main.resourceURL else { throw PreviewError("No app resources.") }
        try runCaptionSelfTest(resourcesURL: resourcesURL)
        return
    }
    if arguments == ["--selftest-soundtrack"] {
        guard let resourcesURL = Bundle.main.resourceURL else { throw PreviewError("No app resources.") }
        try runSoundtrackSelfTest(resourcesURL: resourcesURL)
        return
    }
    if arguments == ["--selftest-transport"] {
        try runTransportSelfTest()
        return
    }
    if arguments == ["--timeline"] {
        let info = boo_timeline_info()
        let sampleRate = Double(info.sample_rate)
        let count = boo_timeline_scene_count()
        var totalSeconds = 0.0
        for i in 0..<count {
            let scene = boo_timeline_scene(i)
            let midSample = scene.start_sample + (scene.end_sample - scene.start_sample) / 2
            guard boo_timeline_scene_at(midSample) == i else {
                throw PreviewError("Timeline lookup mismatch for scene index \(i).")
            }
            let id = scene.id.map { String(cString: $0) } ?? ""
            let startSeconds = Double(scene.start_sample) / sampleRate
            let endSeconds = Double(scene.end_sample) / sampleRate
            let durationSeconds = endSeconds - startSeconds
            totalSeconds += durationSeconds
            print(String(format: "%@ | %.2fs - %.2fs | %.2fs", id, startSeconds, endSeconds, durationSeconds))
        }
        let filmSeconds = Double(info.duration_samples) / sampleRate
        print(String(format: "total | %d scenes | %.2fs (film %.2fs) | %d Hz | edition=%@ | seed=%llu",
                     count, totalSeconds, filmSeconds, info.sample_rate, edition.rawValue, info.seed))
        return
    }
    if arguments == ["--assets"] {
        try runAssetsReport(resourcesURL: resources)
        return
    }
    if !arguments.isEmpty, arguments[0] == "--bphys-dump" {
        guard arguments.count == 3,
              let seconds = Double(arguments[2]), seconds.isFinite else {
            throw PreviewError("Usage: TaipeiPreview --bphys-dump <track> <seconds>")
        }
        try checkFilmSeconds(seconds)
        try runBakedPhysicsDump(resourcesURL: resources, track: arguments[1], seconds: Float(seconds))
        return
    }
    if !arguments.isEmpty, arguments[0] == "--birds-dump" {
        guard arguments.count == 2,
              let seconds = Double(arguments[1]), seconds.isFinite else {
            throw PreviewError("Usage: TaipeiPreview --birds-dump <seconds>")
        }
        try checkFilmSeconds(seconds)
        let editionCode: UInt32 = (edition == .midnight) ? 1 : 0
        try runBirdsDump(seconds: seconds, edition: editionCode)
        return
    }
    if arguments == ["--selftest-film-core"] {
        guard boo_film_scene_constants_size() == 160,
              boo_film_cbuffer_asserts_compiled(),
              boo_film_run_selftest(resources.path) else {
            throw PreviewError("Film core self-test failed.")
        }
        return
    }
    if !arguments.isEmpty, arguments[0] == "--constants-dump" {
        guard arguments.count == 2,
              let seconds = Double(arguments[1]), seconds.isFinite else {
            throw PreviewError("Usage: TaipeiPreview --constants-dump <film-seconds>")
        }
        try checkFilmSeconds(seconds)
        let editionCode: UInt32 = (edition == .midnight) ? 1 : 0
        guard boo_film_dump_constants(seconds, editionCode, resources.path) else {
            throw PreviewError("Failed to dump SceneConstants at \(seconds)s.")
        }
        return
    }
    let strings = StartupTrace.span("strings") { UiStringsCatalog(resourcesURL: resources, preferredLanguage: preferredLanguage) }
    if arguments == ["--trace-orchid"] {
        try checkOrchid(resources: resources)
        return
    }
    let renderer = try TaipeiRenderer(libraryURL: resources.appendingPathComponent("Taipei.metallib"),
                                      resourcesURL: resources,
                                      useNeuralCaustics: useNeuralCaustics,
                                      edition: edition)
    #if BOO_FILM_CLEAN
    if arguments == ["--selftest-clean-output"] {
        try runFilmCleanGate(renderer.filmRenderer)
        return
    }
    var cleanOutput = false
    #endif
    #if BOO_FILM_SHADING
    if arguments == ["--selftest-neural-shading"] {
        try runFilmShadingGate(renderer.filmRenderer)
        return
    }
    if arguments == ["--selftest-radiance-cache"] {
        try runFilmRadianceGate(renderer.filmRenderer)
        return
    }
    #endif
    if arguments == ["--selftest-tech-hud"] {
        try checkTechnologyHUD(renderer: renderer, strings: strings)
        return
    }
    #if BOO_FILM_CODEC
    if arguments == ["--selftest-film-codec"] {
        try runFilmCodecGate(renderer.filmRenderer)
        return
    }
    var hardwareCodec = false
    #endif
    #if BOO_FILM_DIRECTOR
    if arguments == ["--selftest-held-history"] {
        try runFilmHistoryGate(renderer.filmRenderer)
        return
    }
    if arguments == ["--selftest-ray-glass"] {
        try runFilmGlassGate(renderer.filmRenderer)
        return
    }
    #if BOO_FILM_TEMPORAL
    if arguments == ["--selftest-temporal"] {
        try runFilmTemporalGate(renderer.filmRenderer)
        return
    }
    if arguments == ["--selftest-denoise"] {
        try runFilmDenoiseGate(renderer.filmRenderer)
        return
    }
    if arguments == ["--selftest-interpolation"] {
        try runFilmInterpolationGate(renderer.filmRenderer)
        return
    }
    #endif
    #if BOO_FILM_FOG
    if arguments == ["--selftest-froxel-fog"] {
        try runFilmFogGate(renderer.filmRenderer)
        return
    }
    #endif
    if arguments == ["--selftest-film-director"] {
        try runDirectorGate(renderer.filmRenderer)
        return
    }
    var coreMLDirector = false
    #endif
    if arguments == ["--selftest-motion-blur"] {
        try runFilmMotionBlurGate(renderer.filmRenderer)
        return
    }
    if arguments == ["--technologies"] {
        var snapshot = TechnologySnapshot()
        snapshot.metalFXEnabled = useMetalFX
        snapshot.tensorCaustics = renderer.filmRenderer.usesFilmTensorCaustics
        let report = technologies(for: renderer.pipeline, resourcesURL: resources, strings: strings,
                                  snapshot: snapshot, runProbes: true)
        for line in report { print("\(line.technology) | \(line.status) | \(line.evidence)") }
        if report.contains(where: { $0.failed }) {
            throw PreviewError("A Metal technology probe failed.")
        }
        return
    }

    #if BOO_FILM_SHADING
    let testLiveHUD = arguments == ["--selftest-live-hud"]
    let testLiveInterpolation = arguments == ["--selftest-live-interpolation"]
    if testLiveInterpolation { arguments = ["--muted", "--seconds", "102", "--no-overlay"] }
    if testLiveHUD { arguments = ["--muted", "--seconds", "95", "--overlay"] }
    #endif
    var muted = false
    var showTechnologies = false
    var useM1Slice = false
    var showOverlay = false
    var flipFilmRaster = false
    var enableSignalHijack = false
    var startSceneID: String?
    var explicitSeconds: Double?
    var explicitOutPath: String?
    var exportClean = false
    var explicitHeight: Int?
    var captureLead = 0
    var liveDurationSeconds: Double?
    var profileHeights: [Int]?
    var runProfileFilm = false
    var profileRays = false
    var runReceiverCheck = false
    var rayLightingGate: (library: URL, conversion: URL)?
    var rayDeformGate: (library: URL, conversion: URL)?
    var rayHighPathGate: (library: URL, conversion: URL)?
    var raySplitGate: (library: URL, conversion: URL, history: URL)?
    var rayCityGate: (library: URL, conversion: URL)?
    var runSandboxTest = false
    var runLiveInputTest = false
    var positional: [String] = []
    var index = 0
    while index < arguments.count {
        let arg = arguments[index]
        switch arg {
        case "--muted":
            muted = true
            index += 1
        case "--show-technologies", "--technologies":
            showTechnologies = true
            index += 1
        case "--overlay":
            showOverlay = true
            index += 1
        case "--no-overlay":
            showOverlay = false
            index += 1
        case "--m1-slice", "--no-film-raster":
            useM1Slice = true
            index += 1
        case "--film-raster":
            useM1Slice = false
            index += 1
        case "--film-raster-flip":
            useM1Slice = false
            flipFilmRaster = true
            index += 1
        #if BOO_FILM_CLEAN
        case "--clean-output":
            cleanOutput = true
            index += 1
        #endif
        #if BOO_FILM_CODEC
        case "--hardware-codec":
            hardwareCodec = true
            index += 1
        #endif
        #if BOO_FILM_DIRECTOR
        case "--coreml-director":
            coreMLDirector = true
            index += 1
        #endif
        case "--enable-signal-hijack":
            enableSignalHijack = true
            index += 1
        case "--profile-film":
            runProfileFilm = true
            index += 1
        case "--profile-rays":
            profileRays = true
            index += 1
        case "--selftest-ray-receivers":
            runReceiverCheck = true
            index += 1
        case "--selftest-ray-lighting":
            guard index + 2 < arguments.count else {
                throw PreviewError("Usage: --selftest-ray-lighting <materials.metallib> <conversion.json> [--seconds t] [--out dir]")
            }
            rayLightingGate = (URL(fileURLWithPath: arguments[index + 1]), URL(fileURLWithPath: arguments[index + 2]))
            index += 3
        case "--selftest-ray-city":
            guard index + 2 < arguments.count else {
                throw PreviewError("Usage: --selftest-ray-city <materials.metallib> <conversion.json> [--seconds t] [--out dir]")
            }
            rayCityGate = (URL(fileURLWithPath: arguments[index + 1]), URL(fileURLWithPath: arguments[index + 2]))
            index += 3
        case "--selftest-ray-high-path":
            guard index + 2 < arguments.count else {
                throw PreviewError("Usage: --selftest-ray-high-path <materials.metallib> <conversion.json> [--seconds t] [--out dir]")
            }
            rayHighPathGate = (URL(fileURLWithPath: arguments[index + 1]), URL(fileURLWithPath: arguments[index + 2]))
            index += 3
        case "--selftest-ray-split":
            guard index + 3 < arguments.count else {
                throw PreviewError("Usage: --selftest-ray-split <materials.metallib> <conversion.json> <history-dir> [--seconds t] [--out dir]")
            }
            raySplitGate = (URL(fileURLWithPath: arguments[index + 1]), URL(fileURLWithPath: arguments[index + 2]), URL(fileURLWithPath: arguments[index + 3], isDirectory: true))
            index += 4
        case "--selftest-ray-deform":
            guard index + 2 < arguments.count else {
                throw PreviewError("Usage: --selftest-ray-deform <materials.metallib> <conversion.json> [--out dir]")
            }
            rayDeformGate = (URL(fileURLWithPath: arguments[index + 1]), URL(fileURLWithPath: arguments[index + 2]))
            index += 3
        case "--selftest-sandbox":
            runSandboxTest = true
            index += 1
        case "--selftest-live-input":
            runLiveInputTest = true
            index += 1
        case "--duration":
            guard index + 1 < arguments.count,
                  let dur = Double(arguments[index + 1]), dur.isFinite, dur > 0 else {
                throw PreviewError("Missing or invalid positive seconds after --duration.")
            }
            liveDurationSeconds = dur
            index += 2
        case "--profile":
            index += 1
            var heights: [Int] = []
            while index < arguments.count, !arguments[index].hasPrefix("--") {
                heights.append(try renderHeight(arguments[index]))
                index += 1
            }
            guard !heights.isEmpty else {
                throw PreviewError("Missing height value(s) after --profile.")
            }
            profileHeights = heights
        case "--scene":
            guard index + 1 < arguments.count else {
                throw PreviewError("Missing scene id after --scene.")
            }
            guard !arguments[index + 1].hasPrefix("--") else { throw PreviewError(usage) }
            startSceneID = arguments[index + 1]
            index += 2
        case "--seconds":
            guard index + 1 < arguments.count,
                  let t = Double(arguments[index + 1]), t.isFinite else {
                throw PreviewError("Missing or invalid float value after --seconds.")
            }
            explicitSeconds = t
            index += 2
        case "--out":
            guard index + 1 < arguments.count else {
                throw PreviewError("Missing output path after --out.")
            }
            guard !arguments[index + 1].hasPrefix("--") else { throw PreviewError(usage) }
            explicitOutPath = arguments[index + 1]
            index += 2
        case "--export-clean":
            exportClean = true
            index += 1
        case "--lead":
            guard index + 1 < arguments.count, let n = Int(arguments[index + 1]), (1...60).contains(n) else {
                throw PreviewError("--lead takes 1 to 60 frames.")
            }
            captureLead = n
            index += 2
        case "--height":
            guard index + 1 < arguments.count else {
                throw PreviewError("Missing height value after --height.")
            }
            explicitHeight = try renderHeight(arguments[index + 1])
            index += 2
        default:
            if arg.hasPrefix("--scene=") {
                startSceneID = String(arg.dropFirst("--scene=".count))
                index += 1
            } else if arg.hasPrefix("--seconds=") {
                let raw = String(arg.dropFirst("--seconds=".count))
                guard let t = Double(raw), t.isFinite else {
                    throw PreviewError("Invalid float value in \(arg).")
                }
                explicitSeconds = t
                index += 1
            } else if arg.hasPrefix("--out=") {
                guard !arg.hasPrefix("--out=--") else { throw PreviewError(usage) }
                explicitOutPath = String(arg.dropFirst("--out=".count))
                index += 1
            } else if arg.hasPrefix("--height=") {
                explicitHeight = try renderHeight(String(arg.dropFirst("--height=".count)))
                index += 1
            } else if arg.hasPrefix("--duration=") {
                let raw = String(arg.dropFirst("--duration=".count))
                guard let dur = Double(raw), dur.isFinite, dur > 0 else {
                    throw PreviewError("Invalid positive duration in \(arg).")
                }
                liveDurationSeconds = dur
                index += 1
            } else {
                guard !arg.hasPrefix("--") else { throw PreviewError(usage) }
                positional.append(arg)
                index += 1
            }
        }
    }
    let filmDuration = renderer.filmRenderer.durationSeconds
    let diagnostic = runSandboxTest || runProfileFilm || profileHeights != nil || runReceiverCheck ||
        rayCityGate != nil || raySplitGate != nil || rayHighPathGate != nil || rayDeformGate != nil || rayLightingGate != nil
    guard !diagnostic || positional.isEmpty else { throw PreviewError(usage) }
    if let explicitSeconds, explicitOutPath != nil || diagnostic { try checkFilmSeconds(explicitSeconds) }
    renderer.useM1Slice = useM1Slice
    if useM1Slice { try renderer.pipeline.prepareSlice() }
    renderer.showOverlay = showOverlay
    renderer.flipFilmRaster = flipFilmRaster
    renderer.enableSignalHijack = enableSignalHijack
    renderer.useMetalFX = useMetalFX
    if exportClean && (explicitOutPath == nil || (explicitSeconds == nil && startSceneID == nil) ||
                       useM1Slice || flipFilmRaster || showOverlay || enableSignalHijack ||
                       liveDurationSeconds != nil || diagnostic) {
        throw PreviewError("--export-clean requires an offscreen film capture with --out and --seconds or --scene.")
    }
    #if BOO_FILM_CODEC
    if exportClean && hardwareCodec {
        throw PreviewError("--hardware-codec is for playback. Clean export captures the source canvas.")
    }
    #endif
    #if BOO_FILM_DIRECTOR
    if exportClean && coreMLDirector {
        throw PreviewError("--coreml-director is for playback. Clean export uses the scripted director.")
    }
    #endif
    #if BOO_FILM_CLEAN
    if cleanOutput && (useM1Slice || !positional.isEmpty || explicitOutPath != nil || diagnostic) {
        throw PreviewError("--clean-output requires live film playback. Use --selftest-clean-output for offscreen tests.")
    }
    #endif

    var inputDelays: (jump: Double, scrub: Double)?
    if runLiveInputTest {
        guard let dur = liveDurationSeconds, positional.isEmpty, explicitOutPath == nil, !diagnostic else {
            throw PreviewError("--selftest-live-input requires live playback with --duration.")
        }
        let jumpDelay = min(5.0, max(1.0, dur * 0.15))
        let scrubDelay = min(10.0, max(jumpDelay + 2.0, dur * 0.30))
        guard dur > scrubDelay else {
            throw PreviewError("--duration \(dur)s must extend past the Right key at \(scrubDelay)s.")
        }
        inputDelays = (jumpDelay, scrubDelay)
    }

    if runSandboxTest {
        try runSandboxSelfTest(renderer: renderer, resourcesURL: resources, edition: edition, muted: muted)
        return
    }

    if let gate = rayCityGate {
        let out = URL(fileURLWithPath: explicitOutPath ?? ".build/ray-city-gate", isDirectory: true)
        try runRayCityGate(renderer: renderer, edition: edition, libraryURL: gate.library, conversionURL: gate.conversion,
                           seconds: explicitSeconds ?? 250.0, outDirectory: out)
        return
    }

    if let gate = raySplitGate {
        let out = URL(fileURLWithPath: explicitOutPath ?? ".build/ray-split-gate", isDirectory: true)
        try runRaySplitGate(renderer: renderer, edition: edition, libraryURL: gate.library, conversionURL: gate.conversion,
                            historyDirectory: gate.history, cues: explicitSeconds.map { [$0] } ?? [105.0, 250.0], outDirectory: out)
        return
    }

    if let gate = rayHighPathGate {
        let out = URL(fileURLWithPath: explicitOutPath ?? ".build/ray-high-path-gate", isDirectory: true)
        try runRayHighPathGate(renderer: renderer, edition: edition, libraryURL: gate.library, conversionURL: gate.conversion,
                               seconds: explicitSeconds ?? 105.0, outDirectory: out)
        return
    }

    if let gate = rayDeformGate {
        let out = URL(fileURLWithPath: explicitOutPath ?? ".build/ray-deform-gate", isDirectory: true)
        try runRayDeformGate(renderer: renderer, edition: edition, libraryURL: gate.library, conversionURL: gate.conversion, outDirectory: out)
        return
    }

    if let gate = rayLightingGate {
        let out = URL(fileURLWithPath: explicitOutPath ?? ".build/ray-lighting-gate", isDirectory: true)
        try runRayLightingGate(renderer: renderer, edition: edition, libraryURL: gate.library, conversionURL: gate.conversion,
                               seconds: explicitSeconds ?? 154.0, outDirectory: out)
        return
    }

    if runReceiverCheck {
        try runReceiverGeometryCheck(renderer: renderer, edition: edition, times: [154.0, 156.5, 262.0])
        return
    }

    if runProfileFilm {
        let passed = try renderer.profileFilmBudget(launchStartNanos: processLaunchNanos)
        if !passed {
            exit(1)
        }
        return
    }

    if let profileHeights {
        if !useM1Slice {
            let profSec: Double?
            if let explicitSeconds {
                profSec = explicitSeconds
            } else if let startSceneID {
                profSec = try sceneStartSeconds(for: startSceneID)
            } else {
                profSec = nil
            }
            try renderer.profileFilmRaster(heights: profileHeights, explicitSeconds: profSec, rays: profileRays)
        } else {
            try renderer.profile(heights: profileHeights)
        }
        return
    }

    if captureLead > 0, explicitOutPath == nil || exportClean || useM1Slice {
        throw PreviewError("--lead goes with a film capture (--out).")
    }
    if let outPath = explicitOutPath {
        guard positional.isEmpty, !muted, !showTechnologies else {
            throw PreviewError(usage)
        }
        if let startSceneID {
            _ = try sceneStartSeconds(for: startSceneID)
        }
        let captureSeconds: Double
        if let explicitSeconds {
            captureSeconds = explicitSeconds
        } else if let startSceneID {
            captureSeconds = try sceneStartSeconds(for: startSceneID)
        } else {
            throw PreviewError("Missing --seconds (or --scene) with --out.")
        }
        guard captureSeconds * 60 >= Double(captureLead) else { throw PreviewError("--lead starts before the film.") }
        let height = explicitHeight ?? 540
        let destination = URL(fileURLWithPath: outPath)
        if exportClean {
            try renderer.filmRenderer.exportCleanFrame(seconds: captureSeconds, height: height, to: destination)
        } else {
            try renderer.capture(seconds: captureSeconds, height: height, lead: captureLead, to: destination)
        }
    } else if !positional.isEmpty {
        guard explicitSeconds == nil, explicitHeight == nil else {
            throw PreviewError(usage)
        }
        if let startSceneID {
            guard (1...2).contains(positional.count), !muted, !showTechnologies else {
                throw PreviewError(usage)
            }
            let startSeconds = try sceneStartSeconds(for: startSceneID)
            let height = positional.count == 2 ? try renderHeight(positional[1]) : 540
            try renderer.capture(seconds: startSeconds, height: height, to: URL(fileURLWithPath: positional[0]))
        } else {
            guard (2...3).contains(positional.count), !muted, !showTechnologies,
                  let seconds = Double(positional[0]), seconds.isFinite,
                  (0..<filmDuration).contains(seconds) else {
                throw PreviewError(usage)
            }
            let height = positional.count == 3 ? try renderHeight(positional[2]) : 540
            try renderer.capture(seconds: seconds, height: height, to: URL(fileURLWithPath: positional[1]))
        }
    } else {
        let startSeconds: Double
        if let explicitSeconds {
            startSeconds = explicitSeconds
        } else if let startSceneID {
            startSeconds = try sceneStartSeconds(for: startSceneID)
        } else {
            startSeconds = 0.0
        }
        guard startSeconds >= 0,
              let startSample = Int64(exactly: (startSeconds * Double(renderer.filmRenderer.sampleRate)).rounded()),
              startSample < renderer.filmRenderer.durationSamples else {
            throw PreviewError("Live playback starts from 0 to less than 360 seconds. Use --out to capture the endpoint.")
        }
        if let height = explicitHeight, liveDurationSeconds == nil || height > 1440 {
            throw PreviewError("Use --height with --out or a timed run (--duration, maximum output height 1440).")
        }
        // The score opens while the film loads.
        let expectedDuration = renderer.filmRenderer.durationSeconds
        let scoreVolume: Float = muted ? 0 : 1
        let scoreLoading = Background { [edition] in
            try StartupTrace.span("film score player") {
                try loadScorePlayer(for: edition, resourcesURL: resources, expectedDuration: expectedDuration, volume: scoreVolume)
            }
        }
        if !useM1Slice {
            try renderer.filmRenderer.preloadFilmRaster()
            #if BOO_FILM_CLEAN
            if cleanOutput { renderer.filmRenderer.demoMesh?.cleanFeed = FilmCleanFeed() }
            #endif
            #if BOO_FILM_DIRECTOR
            // Make the HUD discoverable on a regular double-click of the demo.
            // CLI captures, timed audits and the standard player keep their defaults.
            if liveDurationSeconds == nil && !arguments.contains("--no-overlay") {
                renderer.showOverlay = true
            }
            #endif
            #if BOO_FILM_CODEC
            if hardwareCodec { try renderer.filmRenderer.enableHardwareCodec() }
            #endif
            #if BOO_FILM_DIRECTOR
            if coreMLDirector {
                renderer.filmRenderer.director = FilmDirector(url: resources.appendingPathComponent("MadameN.mlmodelc"),
                                                             seed: renderer.filmRenderer.seed)
            }
            #endif
        }
        if liveDurationSeconds != nil {
            renderer.presentationAudit = FilmPresentationAudit()
        }
        let score = try scoreLoading.value()
        let transportClock = FilmTransportClock(playhead: score,
                                                sampleRate: renderer.filmRenderer.sampleRate,
                                                durationSamples: renderer.filmRenderer.durationSamples)
        if startSample > 0 {
            transportClock.seek(to: Double(startSample) / Double(transportClock.sampleRate))
        }
        renderer.isMuted = muted
        renderer.score = score
        renderer.transportClock = transportClock
        let soundtrack = SoundtrackDeck(resourcesURL: resources)
        soundtrack.muted = muted
        soundtrack.scorePlayer = { [weak renderer] in renderer?.score }
        soundtrack.filmState = { [weak renderer] in
            guard let clock = renderer?.transportClock else { return (false, 0) }
            return (clock.isPlaying, clock.durationSeconds - clock.currentSeconds)
        }
        renderer.soundtrack = soundtrack
        renderer.captionStrings = strings
        StartupTrace.span("first song player") { soundtrack.select(1) }
        let app = NSApplication.shared
        let delegate = PreviewAppDelegate()
        delegate.timedRunPending = liveDurationSeconds != nil
        // Closing the window also ends here. Pausing releases the display before the process goes.
        delegate.onWillTerminate = { [weak renderer] in renderer?.transportClock?.pause() }
        transportClock.keepsDisplayAwake = true
        let technologyPanel = TechnologyPanel(pipeline: renderer.pipeline,
                                              resourcesURL: resources,
                                              strings: strings,
                                              snapshot: { [weak renderer] in renderer?.liveSnapshot() ?? TechnologySnapshot() })
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        let menuBar = NSMenu()
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        let aboutItem = appMenu.addItem(withTitle: "About BOO SAH SAH",
                                        action: #selector(PreviewAppDelegate.showAboutPanel(_:)),
                                        keyEquivalent: "")
        aboutItem.target = delegate
        appMenu.addItem(.separator())
        let muteItem = appMenu.addItem(withTitle: strings.text("mac.menu.toggle_mute", fallback: "Toggle Mute"),
                                       action: #selector(TaipeiRenderer.toggleMute(_:)), keyEquivalent: "m")
        muteItem.target = renderer
        muteItem.keyEquivalentModifierMask = [.command, .shift]
        let captionsItem = appMenu.addItem(withTitle: strings.text("mac.menu.captions", fallback: "Captions"),
                                           action: #selector(TaipeiRenderer.toggleCaptions(_:)), keyEquivalent: "k")
        captionsItem.keyEquivalentModifierMask = []
        captionsItem.target = renderer
        let technologyItem = appMenu.addItem(withTitle: strings.text("mac.menu.technologies", fallback: "Technologies…"),
                                             action: #selector(TechnologyPanel.show(_:)),
                                             keyEquivalent: "t")
        technologyItem.target = technologyPanel
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: strings.text("mac.menu.hide", fallback: "Hide BOO SAH SAH"),
                        action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: strings.text("mac.menu.hide_others", fallback: "Hide Others"),
                                         action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: strings.text("mac.menu.show_all", fallback: "Show All"),
                        action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: strings.text("mac.menu.quit", fallback: "Quit BOO SAH SAH"),
                        action: #selector(NSApplication.terminate(_:)),
                        keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        menuBar.addItem(appMenuItem)

        let viewMenuItem = NSMenuItem()
        let viewMenu = NSMenu(title: strings.text("mac.menu.view", fallback: "View"))
        let hud = TechnologyHUD(renderer: renderer, strings: strings, details: { technologyPanel.show(nil) })
        hud.addMenuItems(to: viewMenu)
        viewMenu.addItem(.separator())
        let familyItem = viewMenu.addItem(withTitle: strings.text("mac.menu.edition_family", fallback: "Family Edition"),
                                          action: #selector(TaipeiRenderer.selectFamilyEdition(_:)),
                                          keyEquivalent: "")
        familyItem.target = renderer
        let midnightItem = viewMenu.addItem(withTitle: strings.text("mac.menu.edition_midnight", fallback: "Midnight Edition"),
                                            action: #selector(TaipeiRenderer.selectMidnightEdition(_:)),
                                            keyEquivalent: "")
        midnightItem.target = renderer
        renderer.familyEditionMenuItem = familyItem
        renderer.midnightEditionMenuItem = midnightItem
        renderer.updateEditionMenuStates()
        viewMenuItem.submenu = viewMenu
        menuBar.addItem(viewMenuItem)

        let filmMenuItem = NSMenuItem()
        let filmMenu = NSMenu(title: strings.text("mac.menu.film", fallback: "Film"))
        let filmCommands: [(String, String, Selector, String)] = [
            ("mac.menu.play_pause", "Play / Pause", #selector(TaipeiRenderer.playOrPause(_:)), " "),
            ("mac.menu.restart", "Restart", #selector(TaipeiRenderer.restartFilm(_:)), "r"),
            ("mac.menu.next_act", "Next Act", #selector(TaipeiRenderer.nextAct(_:)), "n"),
            ("mac.menu.prev_act", "Previous Act", #selector(TaipeiRenderer.previousAct(_:)), "p"),
            ("mac.menu.step_back", "Step Back One Frame", #selector(TaipeiRenderer.stepBack(_:)), ","),
            ("mac.menu.step_forward", "Step Forward One Frame", #selector(TaipeiRenderer.stepForward(_:)), "."),
            ("mac.menu.volume_up", "Volume Up", #selector(TaipeiRenderer.volumeUp(_:)), "="),
            ("mac.menu.volume_down", "Volume Down", #selector(TaipeiRenderer.volumeDown(_:)), "-")
        ]
        for (key, fallback, action, equivalent) in filmCommands {
            let item = filmMenu.addItem(withTitle: strings.text(key, fallback: fallback),
                                        action: action, keyEquivalent: equivalent)
            item.keyEquivalentModifierMask = []
            item.target = renderer
        }
        filmMenu.addItem(.separator())
        let accessibilityCommands: [(String, String, Selector)] = [
            ("mac.menu.reduced_flash", "Reduce Flashing", #selector(TaipeiRenderer.toggleReducedFlash(_:))),
            ("mac.menu.reduced_motion", "Reduce Motion", #selector(TaipeiRenderer.toggleReducedMotion(_:))),
        ]
        for (key, fallback, action) in accessibilityCommands {
            let title = strings.text(key, fallback: fallback)
            let item = filmMenu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = renderer
            item.setAccessibilityLabel(title)
        }
        filmMenuItem.submenu = filmMenu
        menuBar.addItem(filmMenuItem)

        let soundtrackMenuItem = NSMenuItem()
        let soundtrackMenu = NSMenu(title: strings.text("mac.menu.soundtrack", fallback: "Soundtrack"))
        let nextItem = soundtrackMenu.addItem(withTitle: strings.text("mac.menu.next_track", fallback: "Next Track"),
                                              action: #selector(TaipeiRenderer.nextTrack(_:)), keyEquivalent: "z")
        nextItem.keyEquivalentModifierMask = []
        nextItem.target = renderer
        let previousItem = soundtrackMenu.addItem(withTitle: strings.text("mac.menu.prev_track", fallback: "Previous Track"),
                                                  action: #selector(TaipeiRenderer.previousTrack(_:)), keyEquivalent: "Z")
        previousItem.keyEquivalentModifierMask = []
        previousItem.target = renderer
        soundtrackMenu.addItem(.separator())
        let trackTitles = SoundtrackDeck.songTitles.enumerated().map { ($0.offset + 1, $0.element) }
            + [(0, strings.text("mac.menu.film_score", fallback: "Film Score"))]
        for (slot, title) in trackTitles {
            let item = soundtrackMenu.addItem(withTitle: title,
                                              action: #selector(TaipeiRenderer.selectTrack(_:)), keyEquivalent: "")
            item.tag = slot
            item.target = renderer
        }
        let customItem = soundtrackMenu.addItem(withTitle: "", action: #selector(TaipeiRenderer.selectTrack(_:)),
                                                keyEquivalent: "")
        customItem.tag = SoundtrackDeck.customSlot
        customItem.target = renderer
        customItem.isHidden = true
        renderer.customSongMenuItem = customItem
        soundtrackMenu.addItem(.separator())
        let openItem = soundtrackMenu.addItem(withTitle: strings.text("mac.menu.open_song", fallback: "Open Song…"),
                                              action: #selector(TaipeiRenderer.openSong(_:)), keyEquivalent: "o")
        openItem.target = renderer
        soundtrackMenuItem.submenu = soundtrackMenu
        menuBar.addItem(soundtrackMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: strings.text("mac.menu.window", fallback: "Window"))
        windowMenu.addItem(withTitle: strings.text("mac.menu.minimize", fallback: "Minimize"),
                           action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: strings.text("mac.menu.zoom", fallback: "Zoom"),
                           action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(withTitle: strings.text("mac.menu.close", fallback: "Close"),
                           action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenuItem.submenu = windowMenu
        menuBar.addItem(windowMenuItem)
        app.mainMenu = menuBar
        app.windowsMenu = windowMenu
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 540),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = strings.text("mac.window_title", fallback: "BOO SAH SAH — Mac Film Player")
        window.contentAspectRatio = NSSize(width: 16, height: 9)
        window.contentMinSize = NSSize(width: 480, height: 270)
        window.backgroundColor = .black
        window.tabbingMode = .disallowed
        window.collectionBehavior.insert(.fullScreenPrimary)
        let view = TaipeiView(frame: window.contentLayoutRect, device: renderer.pipeline.device)
        view.autoResizeDrawable = false
        view.auditHeight = explicitHeight
        #if BOO_FILM_TEMPORAL
        if testLiveInterpolation {
            let h = Int(ProcessInfo.processInfo.environment["BOO_INTERPOLATION_HEIGHT"] ?? "") ?? 1080
            guard [720,1080,1440].contains(h) else { throw PreviewError("Interpolation test height") }
            view.auditHeight = h
            renderer.filmRenderer.renderHeightLimit = min(h, 1080)
        }
        #endif
        // Vertical flip ends with a blit into the drawable.
        view.framebufferOnly = !(flipFilmRaster && !useM1Slice)
        view.wantsLayer = true
        view.layer?.contentsGravity = .resizeAspect
        view.layer?.backgroundColor = NSColor.black.cgColor
        view.needsLayout = true
        view.colorPixelFormat = .bgra8Unorm
        view.preferredFramesPerSecond = 60
        view.delegate = renderer
        view.onTogglePlayPause = { [weak renderer] in renderer?.togglePlayPause() }
        view.onScrub = { [weak renderer] delta in renderer?.scrub(by: delta) }
        view.onJumpToScene = { [weak renderer] sceneNumber in renderer?.jumpToScene(sceneNumber) }
        view.onToggleSignalHijack = { [weak renderer] in renderer?.toggleSignalHijack() }
        view.onChangeTrack = { [weak renderer] forward in
            if forward { renderer?.nextTrack(nil) } else { renderer?.previousTrack(nil) }
        }
        view.addSubview(view.captionView)
        view.onToggleCaptions = { [weak renderer] in renderer?.toggleCaptions(nil) }
        view.onFilmKey = { [weak renderer] command in _ = renderer?.perform(command, with: nil) }
        view.onNeedsRedraw = { [weak renderer] in renderer?.invalidateFrame() }
        renderer.liveView = view
        hud.attach(to: view)
        window.contentView = view
        // Closing the film window quits, even if the Technologies panel is still open.
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                                               object: window, queue: .main) { _ in
            MainActor.assumeIsolated { NSApplication.shared.terminate(nil) }
        }
        #if BOO_FILM_CODEC || BOO_FILM_CLEAN
        // Look up the current outputs. Either may have been toggled after launch.
        let stopOutputs: @MainActor @Sendable () -> Void = { [weak renderer] in
            #if BOO_FILM_CODEC
            renderer?.filmRenderer.codec?.stop()
            #endif
            #if BOO_FILM_CLEAN
            renderer?.filmRenderer.demoMesh?.cleanFeed?.stop()
            #endif
        }
        for name in [NSWindow.didMiniaturizeNotification, NSWindow.willCloseNotification, NSApplication.didHideNotification] {
            NotificationCenter.default.addObserver(forName: name, object: name == NSApplication.didHideNotification ? nil : window,
                                                   queue: .main) { _ in
                MainActor.assumeIsolated { stopOutputs() }
            }
        }
        #endif
        // The presented picture can be lost or stale after the window is hidden, shown or moved: draw once more.
        let redraw: @MainActor @Sendable () -> Void = { [weak renderer] in renderer?.invalidateFrame() }
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didDeminiaturizeNotification,
                     NSWindow.didChangeScreenNotification, NSWindow.didEndLiveResizeNotification,
                     NSWindow.didChangeBackingPropertiesNotification] {
            NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { _ in
                MainActor.assumeIsolated { redraw() }
            }
        }
        for name in [NSApplication.didUnhideNotification, NSApplication.didBecomeActiveNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { redraw() }
            }
        }
        window.center()
        StartupTrace.span("window on screen") { window.makeKeyAndOrderFront(nil) }
        window.makeFirstResponder(view)
        guard StartupTrace.span("audio start", { transportClock.resume() }) else { throw PreviewError("Could not start the film score.") }
        soundtrack.apply()
        soundtrack.startFollowing()
        app.activate()
        #if BOO_FILM_TEMPORAL
        if testLiveInterpolation {
            delegate.timedRunPending = true
            Task { @MainActor in
                do {
                    try await checkLiveInterpolation(renderer, view)
                    delegate.timedRunPending = false
                    app.terminate(nil)
                } catch {
                    fputs("\(error)\n", stderr)
                    exit(1)
                }
            }
        }
        #endif
        #if BOO_FILM_SHADING
        if testLiveHUD {
            delegate.timedRunPending = true
            renderer.presentationAudit = FilmPresentationAudit()
            Task { @MainActor in
                do {
                    try await checkLiveHUD(renderer: renderer, hud: hud, view: view, window: window, clock: transportClock)
                    delegate.timedRunPending = false
                    app.terminate(nil)
                } catch {
                    fputs("\(error)\n", stderr)
                    exit(1)
                }
            }
        }
        #endif
        if showTechnologies { technologyPanel.show(nil) }
        if let dur = liveDurationSeconds, let audit = renderer.presentationAudit {
            #if BOO_FILM_CLEAN
            let checkCleanOutput = cleanOutput
            #endif
            var jumped = false, scrubbed = false
            // Where the last key left the film, and when.
            var lastKey: (film: Double, uptime: Double)?
            if let delays = inputDelays {
                let rate = Int64(transportClock.sampleRate)
                let tolerance = rate / 4
                let onTransport = renderer.onTransport
                // Presses a key. The film plays on meanwhile, so its position may be ahead by the time that took.
                @MainActor func press(_ name: String, _ characters: String, _ keyCode: UInt16) -> (before: Int64, after: Int64, took: Int64) {
                    guard let ev = NSEvent.keyEvent(
                        with: .keyDown,
                        location: .zero,
                        modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber,
                        context: nil,
                        characters: characters,
                        charactersIgnoringModifiers: characters,
                        isARepeat: false,
                        keyCode: keyCode
                    ) else {
                        fputs("Live input failed to create the key \(name).\n", stderr)
                        exit(1)
                    }
                    var handled = false
                    renderer.onTransport = { handled = true; onTransport?() }
                    let begin = ProcessInfo.processInfo.systemUptime, before = transportClock.currentSample
                    view.keyDown(with: ev)
                    renderer.onTransport = onTransport
                    let playing = transportClock.isPlaying, after = transportClock.currentSample
                    let end = ProcessInfo.processInfo.systemUptime
                    guard handled, playing else {
                        fputs("Live input key \(name): handled=\(handled), playing afterwards=\(playing).\n", stderr)
                        exit(1)
                    }
                    lastKey = (Double(after) / Double(rate), end)
                    return (before, after, Int64((end - begin) * Double(rate)))
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + delays.jump) {
                    let key = press("4", "4", 21)
                    let t = Double(key.after) / Double(rate)
                    guard (-tolerance...tolerance + key.took).contains(key.after - 150 * rate) else {
                        fputs("Live input key 4: expected 150s, got \(t)s.\n", stderr)
                        exit(1)
                    }
                    jumped = true
                    let sceneID = renderer.filmRenderer.sceneState(at: t).id
                    print(String(format: "live input | key 4 -> scene=%@ t=%.2fs", sceneID, t))
                    fflush(stdout)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + delays.scrub) {
                    let key = press("Right", String(UnicodeScalar(NSRightArrowFunctionKey)!), 124)
                    let delta = key.after - key.before
                    guard (-tolerance...tolerance + key.took).contains(delta - 5 * rate) else {
                        fputs("Live input Right: expected +\(5 * rate) samples, got \(delta).\n", stderr)
                        exit(1)
                    }
                    scrubbed = true
                    let t = Double(key.after) / Double(rate)
                    let sceneID = renderer.filmRenderer.sceneState(at: t).id
                    print(String(format: "live input | key Right (+5s) -> scene=%@ t=%.2fs", sceneID, t))
                    fflush(stdout)
                }
            }
            let requiredThrough = runLiveInputTest ? nil : min(startSeconds + dur, expectedDuration)
            let requireEnd = requiredThrough == expectedDuration
            DispatchQueue.main.asyncAfter(deadline: .now() + dur) {
                if inputDelays != nil && (!jumped || !scrubbed) {
                    fputs("Live input incomplete after \(dur)s (key 4=\(jumped), Right=\(scrubbed)).\n", stderr)
                    exit(1)
                }
                let filmNow = transportClock.currentSeconds
                if let lastKey {
                    let passed = ProcessInfo.processInfo.systemUptime - lastKey.uptime
                    guard transportClock.isPlaying, abs(filmNow - lastKey.film - passed) <= 0.5 else {
                        fputs(String(format: "Live input: %.2fs after the last key the film had gone on by %.2fs.\n",
                                     passed, filmNow - lastKey.film), stderr)
                        exit(1)
                    }
                }
                awaitFilmEvents(until: .now() + 2, ready: {
                    !requireEnd || (transportClock.isAtEnd && audit.reached(expectedDuration))
                }) {
                    let ended = transportClock.isAtEnd
                    view.isPaused = true
                    transportClock.pause()
                    renderer.score?.stop()
                    renderer.soundtrack?.apply()
                    awaitFilmEvents(until: .now() + 2, ready: { audit.drained }) {
                        finishAudit(ended, inputThrough: lastKey == nil ? nil : filmNow)
                    }
                }
            }
            @MainActor func finishAudit(_ ended: Bool, inputThrough: Double?) {
                if let failure = renderer.recordedLiveCommandFailure() {
                    fputs("Live dry-run had a failed Metal command buffer: \(failure)\n", stderr)
                    exit(1)
                }
                let stats = audit.report()
                print(String(format: "Display | %d submitted, %d completed, %d distinct presentations | %d skipped, %d duplicates, %d missing | %.2f fps | p95 gap %.2f ms, max %.2f ms | film %.3f–%.3f s, largest step %.3f s",
                             stats.submitted, stats.completed, stats.distinct, stats.skipped, stats.duplicates, stats.missing,
                             stats.fps, stats.p95Gap * 1000, stats.maxGap * 1000, stats.firstFilm, stats.lastFilm, stats.largestFilmGap))
                if let issue = stats.issue(from: startSeconds, through: requiredThrough, requireEnd: requireEnd) {
                    fputs("Live playback failed: \(issue)\n", stderr)
                    exit(1)
                }
                if requireEnd && !ended {
                    fputs("Live playback failed: score never reached its end.\n", stderr)
                    exit(1)
                }
                if let inputThrough, stats.lastFilm < inputThrough - 1 {
                    fputs(String(format: "Live input: the last picture shows %.2fs, the film had reached %.2fs.\n",
                                 stats.lastFilm, inputThrough), stderr)
                    exit(1)
                }
                let recorded = renderer.recordedLiveGpuTimings()
                let timings = recorded.timings.sorted()
                if timings.isEmpty {
                    fputs("Live dry-run completed with 0 rendered frames.\n", stderr)
                    exit(1)
                }
                #if BOO_FILM_CLEAN
                if checkCleanOutput {
                    let status = renderer.filmRenderer.demoMesh?.cleanFeed?.status
                    guard let clean = status, clean.connected, clean.failure == nil, clean.received > 0 else {
                        fputs("Clean output dry-run failed: \(status?.failure ?? "no receiver acknowledgement")\n", stderr)
                        exit(1)
                    }
                    print("Clean output | \(clean.width)×\(clean.height) RGB10A2 | \(clean.received) ACKs at this size")
                }
                #endif
                let median = timings[timings.count / 2]
                let p95 = timings[(timings.count * 95 + 99) / 100 - 1]
                let maxMs = timings[timings.count - 1]
                let drawableSize = view.drawableSize
                let launchMs = recorded.firstFrameNanos.map { Double($0 &- processLaunchNanos) / 1_000_000.0 } ?? 0.0
                let mem = processMemoryFootprintMB()
                print(String(format: "live dry-run | %.1fs | %dx%d | %d GPU timings | median %.2f ms | p95 %.2f ms | max %.2f ms | launch-to-first-GPU-completion %.1f ms | footprint %.1f MB (peak %.1f MB)",
                             dur, Int(drawableSize.width), Int(drawableSize.height), timings.count, median, p95, maxMs, launchMs, mem.currentMB, mem.peakMB))
                fflush(stdout)
                delegate.timedRunPending = false
                NSApplication.shared.terminate(nil)
            }
        }
        withExtendedLifetime((delegate, technologyPanel, hud, window, renderer)) { app.run() }
    }
}

do {
    try MainActor.assumeIsolated { try runPreview() }
} catch {
    fputs("\(error)\n", stderr)
    exit(1)
}
