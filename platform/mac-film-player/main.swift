import AppKit
import AVFoundation
import Metal
import MetalKit

struct PreviewError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
// A portable bundle uses its own assets. Development builds retain the
// checkout path written by build.sh until a bundle is explicitly assembled.
func filmAssetRoot(resources: URL) throws -> URL {
    let bundled=resources.appendingPathComponent("assets",isDirectory:true)
    var directory: ObjCBool = false
    if FileManager.default.fileExists(atPath:bundled.path,isDirectory:&directory) {
        guard directory.boolValue else {throw PreviewError("Bundled assets are not a directory.")}
        return bundled
    }
    let path=try String(contentsOf:resources.appendingPathComponent("asset-root.txt"),encoding:.utf8).trimmingCharacters(in:.whitespacesAndNewlines)
    guard !path.isEmpty, path.hasPrefix("/") else {throw PreviewError("The development asset path is invalid; rebuild the player.")}
    return URL(fileURLWithPath:path,isDirectory:true)
}

// Optional verified source-shader builds can travel with the app; the default
// remains the established experimental renderer unless explicitly selected.
func configureBundledOriginalShaders(resources: URL) throws {
    let env=ProcessInfo.processInfo.environment
#if BOO_ORIGINAL_RAY_OVERLAY
    configureBundledRayShaders(resources, env:env)
    configureBundledResolve(resources, env:env)
#endif
    guard env["BOO_USE_BUNDLED_ORIGINAL"] == "1", (env["BOO_ORIGINAL_OPAQUE_DIR"] ?? "").isEmpty else {return}
    let directory=resources.appendingPathComponent("original-shaders",isDirectory:true)
    for name in ["raster.metallib","metal-bindings.json"] {
        guard FileManager.default.fileExists(atPath:directory.appendingPathComponent(name).path) else {throw PreviewError("Bundled original shaders are unavailable: \(name)")}
    }
    setenv("BOO_ORIGINAL_OPAQUE_DIR",directory.path,1)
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
    let assetRoot: URL
    let navigation: FilmNavigation
    let codecView: FilmCodecView?
    let codecInitFailure: String?
    let syphon: FilmSyphonOutput
    let audio: FilmAudioCoordinator
    let window: NSWindow
    let view: PlayerView
    let caption = NSTextField(wrappingLabelWithString: "")
    var captionsEnabled = true
    let status = NSTextField(labelWithString: "Waiting for audio timing…")
    let play = NSButton(title: "Pause", target: nil, action: nil)
    let slider = NSSlider(value: 0, minValue: 0, maxValue: 360, target: nil, action: nil)
    let time = NSTextField(labelWithString: "0:00 / 6:00")
    let soundtrack = NSPopUpButton()
    var soundtrackNames = ["Procedural RTX Synth Score", "1. Neon Orchid", "2. Acid Lotus", "3. Velvet Cipher", "4. Glass Dragon"]
    var clockFrame: UInt64 = 0
    // Experimental opt-in: hold the soundtrack until an actual opening-frame
    // presentation. Every drawable still goes through the normal audit hooks.
    let firstPresentationGateEnabled = ProcessInfo.processInfo.environment["BOO_FIRST_PRESENT_GATE"] == "1"
    var firstPresentationGate = StartupGate()
    var firstPresentationAudioStarted = false
    // Repeated controls must advance from the latest requested seek, even if
    // the audio presentation callback has not acknowledged it yet.
    var navigationSeek = NavigationSeekState()
#if BOO_ORIGINAL_RAY_OVERLAY
    var rayPlayerStatus = RayPlayerStatus()
    let sourceSpatialEnvironment:[String:String]
#endif
    var clockTimeline: UInt64 = 0
    var clockAvailable = false
    var directorPilot: FilmDirectorPilot?
    var liveScenePilot: FilmLiveScene?
    let sourceLiveRequested = ProcessInfo.processInfo.environment["BOO_ORIGINAL_LIVE_SCENE"] == "1"
    var lastLiveScene = FilmLiveSceneResult()
    var directorEnabled = false
    var directorInitFailure: String?
    var lastDirectorResult = FilmDirectorPilotResult()
    var lastDirectorTick: TimeInterval?
    var lastSubmittedFrame: UInt64 = 0
    var lastCompletedFrame: UInt64 = 0
    var lastCompletedParticleStatus: FilmParticleStatus = .pending
    var lastCompletedCodecStatus: FilmCodecStatus = .off
    var codecMode: FilmCodecMode = .off
    var codecEpoch: UInt64 = 0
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
    let verifyAudio: Bool
    let rayShadowEnabled: Bool

    init(muted: Bool, verify: Bool, verifyAudio: Bool, rayShadowEnabled: Bool) throws {
        guard let resources = Bundle.main.resourceURL else { throw PreviewError("Resources unavailable") }
        let root = try filmAssetRoot(resources:resources)
        try configureBundledOriginalShaders(resources:resources)
#if BOO_ORIGINAL_RAY_OVERLAY
        sourceSpatialEnvironment=ProcessInfo.processInfo.environment
#endif
        assetRoot = root
        navigation = try FilmNavigation(url: root.appendingPathComponent("cues/film_360s.json"))
        pipeline = try TaipeiPipeline(libraryURL: resources.appendingPathComponent("film.metallib"),
                                      useNeuralCaustics: true, assetRoot: root,
                                      useRayShadow: rayShadowEnabled)
        syphon = FilmSyphonOutput(device: pipeline.device)
        do {
            let library=try pipeline.device.makeLibrary(URL:resources.appendingPathComponent("film.metallib"))
            codecView=try FilmCodecView(device:pipeline.device,library:library); codecInitFailure=nil
        } catch { codecView=nil; codecInitFailure=String(describing:error) }
        audio = try FilmAudioCoordinator(assetRoot: root, offline: false)
        audio.outputVolume = muted ? 0 : 1
        self.verify = verify
        self.verifyAudio = verifyAudio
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
        // Syphon needs a readable canvas even when the codec view is disabled.
        view.framebufferOnly = false
        view.preferredFramesPerSecond = 60
        view.delegate = self
        // AppKit composes this after the Metal image, leaving Syphon's clean
        // pre-overlay texture and the codec's source texture untouched.
        caption.translatesAutoresizingMaskIntoConstraints=false
        caption.alignment = .center; caption.textColor = .white
        caption.font = .boldSystemFont(ofSize: 16)
        caption.wantsLayer=true;caption.layer?.backgroundColor=NSColor.black.withAlphaComponent(0.72).cgColor
        caption.layer?.cornerRadius=4;caption.isHidden=true
        view.addSubview(caption)
        NSLayoutConstraint.activate([
            caption.centerXAnchor.constraint(equalTo:view.centerXAnchor),
            caption.widthAnchor.constraint(lessThanOrEqualTo:view.widthAnchor,multiplier:0.86),
            caption.bottomAnchor.constraint(equalTo:view.bottomAnchor,constant:-24)
        ])
        let note = NSTextField(wrappingLabelWithString: "Experimental: incomplete film visuals. Soundtrack playback and film timing are under test; A/V sync is not verified.")
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        play.target = self; play.action = #selector(togglePause(_:))
        slider.target = self; slider.action = #selector(seekSlider(_:))
        slider.isContinuous = false
        soundtrack.addItems(withTitles: soundtrackNames)
        soundtrack.selectItem(at: 1)
        soundtrack.target = self; soundtrack.action = #selector(selectSoundtrack(_:))
        time.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        let controls = NSStackView(views: [play, slider, time, soundtrack])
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
        pipeline.prewarmSourceGlass()
        if !firstPresentationGateEnabled { try audio.start(); firstPresentationAudioStarted=true }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        reportTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in self?.refreshControls() }
        if verify { runVerification() }
        if verifyAudio { runAudioVerification() }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
    func draw(in view: MTKView) {
        var presented=FilmPresentedTime()
        if audio.estimatePresentedTime(&presented) {
            if presented.looped.boolValue {
                codecEpoch &+= 1;codecView?.invalidate();syphon.invalidateForSeek()
                lastCompletedCodecStatus=codecMode == .off ? .off : .fallback("Waiting for a frame after loop")
                directorPilot?.beginSeek(presented.timelineSequence);liveScenePilot?.beginSeek(presented.timelineSequence)
                lastDirectorResult=FilmDirectorPilotResult();lastLiveScene=FilmLiveSceneResult()
            }
            clockFrame = presented.filmFrame; clockTimeline = presented.timelineSequence; clockAvailable = true; clockSamples += 1
            navigationSeek.acknowledged(timeline:presented.timelineSequence)
        } else { clockAvailable = false }
        updateCaption()
        // The transport can hold exactly at 360s; the renderer's domain is
        // half-open, so keep displaying its final valid sample.
        let renderFrame=min(clockFrame,360*48000-1)
        let renderSeconds=Float(Double(renderFrame)/48000)
        if !clockAvailable && directorEnabled { directorPilot?.invalidateTiming(); liveScenePilot?.invalidateTiming(); lastDirectorResult=FilmDirectorPilotResult(); lastLiveScene=FilmLiveSceneResult() }
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let command = pipeline.queue.makeCommandBuffer() else { return }
        do {
            let now=ProcessInfo.processInfo.systemUptime
            let dt=lastDirectorTick.map { max(0,now-$0) } ?? 0
            lastDirectorTick=now
            var mood: FilmDirectorMood?
            var liveScene: FilmLiveSceneResult?
            if directorEnabled {
                var bands=FilmAudioBandSnapshot()
                let hasBands=clockAvailable && audio.readBandSnapshot(&bands)
                if let liveScenePilot, let target=pass.colorAttachments[0].texture {
                    lastLiveScene=liveScenePilot.updateFrame(renderFrame,timelineSequence:clockTimeline,timingValid:clockAvailable,
                        dtSeconds:dt,paused:audio.isPaused || audio.filmEnded,muted:audio.isMuted,reducedFlash:false,midnight:false,hasBands:hasBands,bands:bands,
                        width:UInt32(target.width),height:UInt32(target.height),motionScale:1,quality:1,effectsDetail:1,scalarTensor:!pipeline.usesNeuralCaustics)
                    if lastLiveScene.valid.boolValue {
                        liveScene=lastLiveScene
                        mood=FilmDirectorMood(lightTension:lastLiveScene.lightTension,bloom:lastLiveScene.bloom,spectralShift:lastLiveScene.spectralShift)
                    }
                } else if let directorPilot, clockAvailable {
                    lastDirectorResult=directorPilot.updateFrame(renderFrame,timelineSequence:clockTimeline,
                                                                 dtSeconds:dt,paused:audio.isPaused || audio.filmEnded,hasBands:hasBands,bands:bands)
                    if lastDirectorResult.valid.boolValue {
                        mood=FilmDirectorMood(lightTension:lastDirectorResult.lightTension,bloom:lastDirectorResult.bloom,
                                              spectralShift:lastDirectorResult.spectralShift)
                    }
                }
            }
            lastSubmittedFrame = renderFrame
            let submittedFrame = renderFrame
            let selectedRayShadow = pipeline.rayShadowSelected(at: Float(submittedFrame) / 48000)
            let submittedCodecStatus: FilmCodecStatus
            var cleanTexture: MTLTexture?
            if let codecView {
                submittedCodecStatus=try codecView.encode(command,destination:pass,filmFrame:Int64(clamping:renderFrame),mode:codecMode) { cleanPass in
                    try pipeline.encode(command,to:cleanPass,seconds:renderSeconds,filmSample:Int64(clamping:renderFrame),filmTimeline:clockAvailable ? clockTimeline : nil,directorMood:mood,liveScene:liveScene)
                    cleanTexture=cleanPass.colorAttachments[0].texture
                }
            } else {
                try pipeline.encode(command,to:pass,seconds:renderSeconds,filmSample:Int64(clamping:renderFrame),filmTimeline:clockAvailable ? clockTimeline : nil,directorMood:mood,liveScene:liveScene)
                cleanTexture=pass.colorAttachments[0].texture
                submittedCodecStatus=codecMode == .off ? .off : .fallback(codecInitFailure ?? "Codec view unavailable; clean canvas displayed")
            }
            if let cleanTexture { syphon.publish(cleanTexture,on:command) }
            let submittedParticleStatus = pipeline.particleStatus
            let submittedCodecEpoch=codecEpoch
#if BOO_ORIGINAL_RAY_OVERLAY
            let rayTimeline: UInt64? = clockAvailable ? clockTimeline : nil
            let pathReceipt=pipeline.originalPathEvidence
            let rayToken = rayPlayerStatus.submit(sample:submittedFrame,timeline:rayTimeline,encoded:pipeline.originalRayEncoded,
                detail:"Raster fallback. \(pipeline.originalRayStatus)",pathLevel:pipeline.originalPathLevel,
                spatial:playerSpatialFrame(sourceSpatialEnvironment,encoded:pipeline.sourceSpatialEncoded,rayEncoded:pipeline.originalRayEncoded,detail:pipeline.sourceResolveStatus,rayDetail:pipeline.originalRayStatus))
#endif
            command.addCompletedHandler { [weak self] result in
                let elapsed = (result.gpuEndTime - result.gpuStartTime) * 1000
                DispatchQueue.main.async {
                    guard let self else { return }
#if BOO_ORIGINAL_RAY_OVERLAY
                    self.rayPlayerStatus.finish(rayToken,
                        error:result.status == .completed ? nil : (result.error?.localizedDescription ?? "Metal command failed"),
                        pathMarker:pathReceipt?.fourPathMarker(for:result))
#endif
                    if result.status == .completed {
                        self.completedFrames += 1; self.lastCompletedFrame = submittedFrame
                        self.lastCompletedParticleStatus = submittedParticleStatus
                        if submittedCodecEpoch == self.codecEpoch { self.lastCompletedCodecStatus=submittedCodecStatus }
                        if selectedRayShadow {
                            self.shadowCompletedFrames += 1; self.lastShadowCompletedFrame = submittedFrame
                            if self.verify && elapsed.isFinite && elapsed > 0 { self.shadowGpuTimes.append(elapsed) }
                        }
                    }
                    else if self.firstDrawError == nil { self.firstDrawError = result.error?.localizedDescription ?? "GPU command failed" }
                }
            }
            drawable.addPresentedHandler { [weak self] presented in
                let presentedTime=presented.presentedTime
                guard presentedTime.isFinite && presentedTime > 0 else { return }
                DispatchQueue.main.async {
                    guard let self else { return }
                    if self.firstDrawError != nil { self.firstPresentationGate.cancel() }
                    if self.firstPresentationGateEnabled && self.firstPresentationGate.observePresentedTime(presentedTime) {
                        if submittedFrame != 0 || self.audio.filmFrame != 0 || self.audio.trackFrame != 0 {
                            self.failFirstPresentationStartup("Opening frame or soundtrack advanced before the first presentation")
                        } else {
                            if let frame=self.firstPresentationGate.takeDeferredSeek() { self.seek(frame:frame) }
                            if self.firstPresentationGate.wantsPlayback { self.startAudioAfterFirstPresentation() }
                            else { self.audio.isPaused=true;self.refreshControls() }
                        }
                    }
                    self.presentedFrames += 1
                    if selectedRayShadow { self.shadowPresentedFrames += 1 }
                }
            }
            command.present(drawable); command.commit(); renderedFrames += 1
        } catch {
#if BOO_ORIGINAL_RAY_OVERLAY
            rayPlayerStatus.reset()
            _ = rayPlayerStatus.submit(sample:lastSubmittedFrame,timeline:nil,encoded:false,detail:"Frame was not submitted. \(error)",spatial:spatialRequested(sourceSpatialEnvironment) ? .fallback("No spatial frame submitted. \(error)") : .off)
#endif
            firstDrawError = String(describing: error)
            self.view.isPaused = true
            status.stringValue = "Rendering stopped: \(error)"
        }
    }
    @objc func togglePause(_ sender: Any?) {
        if firstPresentationGateEnabled && firstPresentationGate.state == .cancelled { return }
        if firstPresentationGateEnabled && firstPresentationGate.state == .waiting {
            firstPresentationGate.toggleBeforePresentation();audio.isPaused = !firstPresentationGate.wantsPlayback;refreshControls();return
        }
        if firstPresentationGateEnabled && firstPresentationGate.state == .released && !firstPresentationAudioStarted {
            startAudioAfterFirstPresentation();refreshControls();return
        }
        if audio.filmEnded { seek(seconds:0); audio.isPaused=false }
        else { audio.isPaused.toggle() }
        refreshControls()
    }
    func failFirstPresentationStartup(_ reason:String) {
        firstPresentationGate.cancel();firstDrawError=reason;view.isPaused=true;status.stringValue="Playback stopped: \(reason)"
    }
    func startAudioAfterFirstPresentation() {
        guard firstPresentationGate.state == .released && !firstPresentationAudioStarted else { return }
        do { audio.isPaused=false;try audio.start();firstPresentationAudioStarted=true }
        catch { failFirstPresentationStartup("Audio could not start: \(error)") }
    }
    @objc func toggleLoop(_ sender: Any?) { audio.isLooping.toggle(); refreshControls() }
    @objc func toggleCaptions(_ sender: Any?) { captionsEnabled.toggle(); updateCaption();refreshControls() }
    func updateCaption() {
        var result=FilmCaption()
        FilmCaptionEvaluate(clockFrame,captionsEnabled ? 1 : 0,&result)
        let visible=result.active != 0 && result.alpha > 0.005 && result.text != nil
        if visible,let text=result.text {
            let value=String(cString:text)
            if caption.stringValue != value { caption.stringValue=value }
            let size=max(14,min(34,view.bounds.width/60))
            if abs((caption.font?.pointSize ?? 0)-size)>0.5 { caption.font = .boldSystemFont(ofSize:size) }
            let alpha=CGFloat(result.alpha)
            if abs(caption.alphaValue-alpha)>0.0005 { caption.alphaValue=alpha }
        }
        if caption.isHidden == visible { caption.isHidden = !visible }
    }
    @objc func toggleMute(_ sender: Any?) { audio.isMuted.toggle(); refreshControls() }
    @objc func volumeDown(_ sender: Any?) { audio.outputVolume=FilmPlaybackVolume.adjusting(audio.outputVolume,direction:-1); refreshControls() }
    @objc func volumeUp(_ sender: Any?) { audio.outputVolume=FilmPlaybackVolume.adjusting(audio.outputVolume,direction:1); refreshControls() }
    @objc func selectSoundtrack(_ sender: NSPopUpButton) {
        guard sender.indexOfSelectedItem >= 0, audio.selectSlot(UInt(sender.indexOfSelectedItem)) else { refreshControls(); return }
        audio.isMuted = false; refreshControls()
    }
    @objc func nextSoundtrack(_ sender: Any?) { _ = audio.cycleForward(); audio.isMuted = false; refreshControls() }
    @objc func previousSoundtrack(_ sender: Any?) { _ = audio.cycleBackward(); audio.isMuted = false; refreshControls() }
    @objc func openSoundtrack(_ sender: Any?) {
        let panel=NSOpenPanel();panel.title="Choose Custom Soundtrack";panel.canChooseFiles=true;panel.canChooseDirectories=false;panel.allowsMultipleSelection=false
        panel.beginSheetModal(for:window) { [weak self] response in
            guard let self=self, response == .OK, let url=panel.url else { return }
            self.status.stringValue="Checking \(url.lastPathComponent)…"
            self.audio.loadExternalURL(url) { [weak self] error in
                guard let self=self else { return }
                if let error=error { self.status.stringValue="Custom soundtrack: \(error.localizedDescription)" }
                else { self.audio.isMuted=false;self.refreshControls() }
            }
        }
    }
    @objc func seekSlider(_ sender: NSSlider) { seek(seconds: sender.doubleValue) }
    func seek(seconds: Double) {
        guard seconds.isFinite else { return }
        seek(frame: UInt64(max(0, min(360, seconds)) * 48000))
    }
    func seek(frame: UInt64) {
        if firstPresentationGateEnabled && firstPresentationGate.state == .cancelled { return }
        if firstPresentationGateEnabled && firstPresentationGate.deferSeek(frame) { return }
        codecEpoch &+= 1; codecView?.invalidate()
        syphon.invalidateForSeek()
#if BOO_ORIGINAL_RAY_OVERLAY
        rayPlayerStatus.reset()
#endif
        lastCompletedCodecStatus = codecMode == .off ? .off : .fallback("Waiting for a frame after seek")
        let frame=min(frame,navigation.sheet.duration - 1)
        let sequence=audio.requestFilmSeek(toFrame: frame)
        navigationSeek.requested(frame:frame,timeline:sequence)
        if firstPresentationGateEnabled && !firstPresentationAudioStarted { clockFrame=frame;refreshControls() }
        directorPilot?.beginSeek(sequence); liveScenePilot?.beginSeek(sequence); lastDirectorResult=FilmDirectorPilotResult(); lastLiveScene=FilmLiveSceneResult()
    }
    func setCodecMode(_ mode:FilmCodecMode) {
        codecEpoch &+= 1; codecView?.invalidate(); codecMode=mode
        lastCompletedCodecStatus = mode == .off ? .off : .fallback("Waiting for a completed frame")
        refreshControls()
    }
    @objc func toggleCodecFullscreen(_ sender:Any?) { setCodecMode(codecMode == .fullscreen ? .off : .fullscreen) }
    @objc func toggleCodecMonitor(_ sender:Any?) { setCodecMode(codecMode == .monitor ? .off : .monitor) }
    @objc func toggleSyphon(_ sender:Any?) { syphon.setEnabled(!syphon.enabled); refreshControls() }
    @objc func toggleDirector(_ sender:Any?) {
        if directorEnabled {
            directorEnabled=false; directorPilot?.invalidateTiming(); liveScenePilot?.invalidateTiming(); lastDirectorResult=FilmDirectorPilotResult(); lastLiveScene=FilmLiveSceneResult()
        } else {
            do {
                if (sourceLiveRequested && liveScenePilot == nil) || (!sourceLiveRequested && directorPilot == nil) {
                    guard let resources=Bundle.main.resourceURL else { throw PreviewError("Resources unavailable") }
                    let cue=assetRoot.appendingPathComponent("cues/film_360s.json").path
                    let model=resources.appendingPathComponent("madame_n_director.mlmodelc").path
                    if sourceLiveRequested { liveScenePilot=try FilmLiveScene(cuePath:cue,modelPath:model) }
                    else { directorPilot=try FilmDirectorPilot(cuePath:cue,modelPath:model) }
                }
                directorEnabled=true; directorInitFailure=nil; lastDirectorTick=nil
            } catch { directorInitFailure=String(describing:error); directorEnabled=false }
        }
        refreshControls()
    }
    func codecLabel(_ value:FilmCodecStatus) -> String {
        switch value {
        case .off: return "Codec off"
        case .waitingForCue: return "Codec cue monitor waiting for 4:05–4:35"
        case .fallback: return codecView == nil ? "Codec unavailable · clean frame" : "Codec shader fallback"
        case .hardware(_,let age): return "Codec hardware · \(age)-frame-old result"
        }
    }
    var navigationFrame: UInt64 { navigationSeek.frame(presented:clockFrame) }
    @objc func stepBack(_ sender: Any?) { seek(frame:navigation.offsetTarget(frame:navigationFrame,samples:-2 * 48000)) }
    @objc func stepForward(_ sender: Any?) { seek(frame:navigation.offsetTarget(frame:navigationFrame,samples:2 * 48000)) }
    @objc func seekBackLong(_ sender: Any?) { seek(frame:navigation.offsetTarget(frame:navigationFrame,samples:-10 * 48000)) }
    @objc func seekForwardLong(_ sender: Any?) { seek(frame:navigation.offsetTarget(frame:navigationFrame,samples:10 * 48000)) }
    @objc func previousAct(_ sender: Any?) { seek(frame:navigation.actTarget(frame:navigationFrame,direction:-1)) }
    @objc func nextAct(_ sender: Any?) { seek(frame:navigation.actTarget(frame:navigationFrame,direction:1)) }
    @objc func previousFrame(_ sender: Any?) { if let frame=navigation.stepTarget(frame:navigationFrame,direction:-1,paused:audio.isPaused) { seek(frame:frame) } }
    @objc func nextFrame(_ sender: Any?) { if let frame=navigation.stepTarget(frame:navigationFrame,direction:1,paused:audio.isPaused) { seek(frame:frame) } }
    @objc func restartFilm(_ sender: Any?) { seek(frame:0) }
    func refreshControls() {
        let seconds = Int(clockFrame / 48000)
        time.stringValue = String(format: "%d:%02d / 6:00", seconds / 60, seconds % 60)
        slider.doubleValue = Double(clockFrame) / 48000
        let userPaused = firstPresentationGateEnabled && firstPresentationGate.state == .waiting ? !firstPresentationGate.wantsPlayback : audio.isPaused
        play.title = audio.filmEnded ? "Play Again" : (userPaused ? "Play" : "Pause")
        let selected = Int(audio.selectedSlot), active = Int(audio.activeSlot)
        let customName=audio.customTrackName ?? ((selected == 5 && active != 5) ? "Custom soundtrack" : nil)
        if let customName=customName {
            let title="Custom: \(customName)"
            if soundtrackNames.count == 5 { soundtrackNames.append(title); soundtrack.addItem(withTitle:title) }
            else if soundtrackNames[5] != title { soundtrackNames[5]=title; soundtrack.item(at:5)?.title=title }
        } else if soundtrackNames.count>5 { soundtrackNames.removeLast();soundtrack.removeItem(at:5) }
        if selected < soundtrack.numberOfItems { soundtrack.selectItem(at: selected) }
        if firstDrawError == nil {
            let timing = firstPresentationGateEnabled && firstPresentationGate.state == .waiting ? "Waiting for first presented frame" :
                (firstPresentationGateEnabled && !firstPresentationAudioStarted && audio.isPaused ? "Paused · waiting to start audio" :
                (audio.presentationTimingInvalid ? "Audio timing unavailable; restart after an output change" :
                (clockAvailable ? (audio.filmEnded ? "Ended · Play Again" : (audio.isPaused ? "Paused" : "Playing · presentation time estimated")) : "Waiting for audio timing")))
            let track = selected == active ? (active < soundtrackNames.count ? soundtrackNames[active] : "Custom soundtrack") : "Preparing \(selected < soundtrackNames.count ? soundtrackNames[selected] : "soundtrack")"
            let failures = audio.decoderFailures > 0 || audio.underrunFrames > 0 ? " · audio errors \(audio.decoderFailures), underrun frames \(audio.underrunFrames)" : ""
            let volume=Int((audio.outputVolume * 100).rounded())
            status.stringValue = "\(timing) · \(audio.isLooping ? "loop on" : "one-shot") · \(track) · volume \(volume)%\(audio.isMuted ? " · muted" : "")\(failures)\(audio.customImportError.map { " · \($0)" } ?? "") · \(codecLabel(lastCompletedCodecStatus))"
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
            background = "Dawn — Partial: clear sky, procedural clouds, \(environment), and \(window); cloud tint fallback, scene fog and full glass lighting await port."
        case .sanctuarySky:
            let hasDirector = directorEnabled && (sourceLiveRequested ? lastLiveScene.valid.boolValue : lastDirectorResult.valid.boolValue)
            let hazeInput = hasDirector ? "director haze inputs selected" : "neutral director fallback"
            background = pipeline.sanctuaryUnavailableReason == nil
                ? "Taipei night sky — Partial: source sky and clouds; sanctuary spotlight haze at 150–195s; \(hazeInput); neutral cloud tint."
                : "Taipei night sky — Fallback: neutral background; \(pipeline.sanctuaryUnavailableReason!)."
        case .shanghaiSky:
            background = pipeline.shanghaiUnavailableReason == nil
                ? "Shanghai river sky — Partial: source night sky and clouds; neutral tensor tint; water, fog and full lighting await port."
                : "Shanghai river sky — Fallback: neutral background; \(pipeline.shanghaiUnavailableReason!)."
        case .shenzhenSky:
            background = pipeline.shenzhenUnavailableReason == nil
                ? "Shenzhen night sky — Partial: source sky and clouds; full city rendering is incomplete."
                : "Shenzhen night sky — Fallback: neutral background; \(pipeline.shenzhenUnavailableReason!)."
        case .orbital: background = "Orbital scene — Selected: original screen-space station, Earth and stars; Windows image comparison pending."
        }
        let caustics: String
        if pipeline.originalOpaqueStatus.hasPrefix("Encoded") {
            caustics = "Source overlay caustic field — \(pipeline.originalTensorStatus). Dispatch and binding encoded; GPU completion is not separately tracked."
        } else if prototypeScene {
            caustics = pipeline.usesNeuralCaustics
                ? "GPU neural caustics — Selected: 64-layer SIREN in the Taipei prototype scene."
                : "Caustics — Fallback: scalar field selected in the Taipei prototype scene."
        } else {
            caustics = "Caustics — Inactive: no field is dispatched in the selected scene."
        }
        let rayShadowStatus: String
        if !rayShadowEnabled {
            rayShadowStatus = "Partial ray shadows — Off: moving orchid shadows await a matching ray structure."
        } else if let reason = pipeline.rayShadowUnavailableReason {
            rayShadowStatus = "Partial ray shadows — Fallback: \(reason)"
        } else if shadowCompletedFrames > 0 && pipeline.rayShadowSelected(at: Float(lastCompletedFrame) / 48000) {
            rayShadowStatus = shadowPresentedFrames > 0
                ? "Partial ray shadows — Presented: \(shadowPresentedFrames) callbacks observed for orchid/cathedral direct light; other geometry is excluded."
                : "Partial ray shadows — GPU-completed: orchid/cathedral direct light only; other geometry is excluded and onscreen verification remains pending."
        } else {
            rayShadowStatus = "Partial ray shadows — Configured: selected only from 45–82 seconds; other geometry is excluded."
        }
        let particles: String
        switch lastCompletedParticleStatus {
        case .drawn(let count):
            particles = "Particles — GPU-completed at \(String(format:"%.2f",Double(lastCompletedFrame)/48000))s: \(count) Metal-simulated rain/motes; Windows CUDA parity remains unverified."
        case .rotorWash:
            particles = "Rotor wash — GPU-completed at \(String(format:"%.2f",Double(lastCompletedFrame)/48000))s: Metal-simulated Shenzhen wake; Windows CUDA and onscreen parity remain unverified."
        case .skipped(let reason): particles = "Particles — Inactive at \(String(format:"%.2f",Double(lastCompletedFrame)/48000))s: \(reason)."
        case .unavailable(let reason): particles = "Particles — Fallback: \(reason)."
        case .disabled: particles = "Particles — Inactive: particle pass is disabled."
        case .pending:
            if case .unavailable(let reason) = pipeline.particleStatus { particles = "Particles — Fallback: \(reason)." }
            else { particles = "Particles — Configured: awaiting a GPU-completed frame." }
        }
        let codec: String
        switch lastCompletedCodecStatus {
        case .off: codec="H.264 codec — Off: hardware probe passed separately; this view is disabled."
        case .waitingForCue: codec="H.264 codec — Waiting: cue monitor runs only from 245 to 275 seconds."
        case .fallback(let reason): codec="H.264 codec — Fallback: \(reason); \(codecView == nil ? "clean canvas" : "shader substitute") selected."
        case .hardware(_,let age): codec="H.264 codec — GPU-completed: hardware encoder and decoder returned a \(age)-frame-old image; onscreen presentation remains unverified."
        }
#if BOO_ORIGINAL_RAY_OVERLAY
        let config = sourceRayConfiguration(ProcessInfo.processInfo.environment,directorEnabled:directorEnabled,graphStatus:pipeline.originalRayStatus)
        let sourceRay = config ?? rayPlayerStatus.description
        let cityRay = pipeline.originalRayCityStatus
        let sourceSpatial = spatialRequested(sourceSpatialEnvironment) ? (config ?? rayPlayerStatus.spatialDescription) : "Off."
        let sourcePath = pipeline.originalPathConfigurationError ?? (pipeline.originalPathLevel == 0 ? "Off." : (config ?? rayPlayerStatus.pathDescription))
#else
        let cityRay = "Unavailable in this build. Original ray support was omitted."
        let sourceSpatial = "Unavailable in this build. Original ray support was omitted."
        let sourceRay = "Unavailable in this build. The original ray renderer was omitted."
        let sourcePath = "Unavailable in this build. Original ray support was omitted."
#endif
        alert.informativeText = [
            completedFrames > 0 ? "Metal graph — Probe passed: GPU command completion observed in this session." : "Metal graph — Configured: no GPU completion observed yet.",
            background,
            rayShadowStatus,
            "Original ray shader — \(sourceRay)",
            "Original diffuse path tracing — \(sourcePath)",
            "Original spatial resolve — \(sourceSpatial)",
            "Original city ray shader — \(cityRay)",
            "Baked cloth — \(pipeline.bakedClothStatus).",
            caustics,
            particles,
            directorTechnologyStatus(),
            sourceLiveRequested ? "Original live Scene — \(pipeline.originalLiveStatus)." : "Original live Scene — Off: optional source-scene pilot disabled.",
            codec,
            syphon.technologyStatus,
            "MetalFX upscaling — Awaiting integration: not active in this graph.",
            "Extended glass — \(pipeline.extendedGlassStatus)",
            "Original glass shader — \(pipeline.originalGlassStatus). GPU completion for this specific pass is not tracked.",
            "Original opaque shader — \(pipeline.originalOpaqueStatus). GPU completion for this specific pass is not tracked.",
            "Original media façades — \(pipeline.originalFacadeStatus).",
            "Original city motion — \(pipeline.originalCityMotionStatus).",
            "Original city shader — \(pipeline.originalCityStatus). GPU completion for this specific pass is not tracked.",
            "Original city cache — \(pipeline.originalCityCacheStatus).",
            "Mesh materials — Selected: experimental assets; lighting and geometry remain incomplete.",
            "HDR bloom — Selected: experimental graph.",
            "Captions — \(captionsEnabled ? "On" : "Off"): original Family cues; closing card always enabled. Onscreen presentation remains unverified.",
            audio.presentationTimingInvalid ? "Soundtrack — Timing unavailable: output configuration changed or could not be monitored." :
                (audio.filmEnded ? "Soundtrack — Ended: film fade completed; Play Again is available." : (audio.isPaused ? "Soundtrack — Paused: \(Int(audio.activeSlot) < soundtrackNames.count ? soundtrackNames[Int(audio.activeSlot)] : "Custom soundtrack")." : "Soundtrack — Selected: \(Int(audio.activeSlot) < soundtrackNames.count ? soundtrackNames[Int(audio.activeSlot)] : "Custom soundtrack"); presentation time is estimated.")),
            "Soundtrack switching — Available: bundled FLACs, procedural score and custom audio import; Windows reverb parity and audible playback remain unverified."
        ].joined(separator: "\n\n")
        alert.addButton(withTitle: "Close")
        alert.beginSheetModal(for: window)
    }
    func directorTechnologyStatus() -> String {
        if let directorInitFailure { return "Director pilot — Unavailable: \(directorInitFailure)." }
        if sourceLiveRequested && directorEnabled, liveScenePilot != nil {
            guard lastLiveScene.valid.boolValue else { return "Director pilot — Waiting for valid film timing; ANE execution is unverified." }
            let source=lastLiveScene.modelSample.boolValue ? "Core ML sample" : "scripted fallback"
            let audioSource=lastLiveScene.liveBands.boolValue ? "source-block audio" : "analytical audio fallback"
            return "Director pilot — \(source), \(audioSource); source-scene integration is guarded by shared-camera compatibility. ANE execution is unverified."
        }
        guard directorEnabled, let directorPilot else { return "Director pilot — Off: optional Core ML sanctuary-spotlight pilot is disabled; ANE execution is unverified." }
        guard lastDirectorResult.valid.boolValue else { return "Director pilot — Waiting: \(directorPilot.statusDescription); neutral spotlight selected. ANE execution is unverified." }
        let source=lastDirectorResult.neural.boolValue ? "Core ML sample" : "scripted fallback"
        let audioSource=lastDirectorResult.liveAudio.boolValue ? "live source-block RMS" : "analytical RMS fallback"
        let time=Double(lastSubmittedFrame)/48000
        let scene=time>=150 && time<195 && pipeline.sanctuaryUnavailableReason == nil ? "sanctuary spotlight selected" : "no connected scene consumer at this time"
        return "Director pilot — \(source), \(audioSource); \(scene). \(directorPilot.statusDescription). ANE execution is unverified."
    }
#if BOO_ORIGINAL_RAY_OVERLAY
    @objc func selectSourcePath(_ sender: NSMenuItem) {
        guard pipeline.setOriginalPathLevel(sender.tag) else { return }
        rayPlayerStatus.reset()
        for item in sender.menu?.items ?? [] { item.state = item.tag == sender.tag ? .on : .off }
    }
#endif
    func makeMenus() {
        let main = NSMenu(); NSApp.mainMenu = main
        let appItem = NSMenuItem(); main.addItem(appItem); let app = NSMenu(); appItem.submenu = app
        app.addItem(withTitle: "Quit Boo Sah Sah", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let playbackItem = NSMenuItem(); main.addItem(playbackItem); let playback = NSMenu(title: "Playback"); playbackItem.submenu = playback
        let captionItem=NSMenuItem(title:"Captions On / Off",action:#selector(toggleCaptions(_:)),keyEquivalent:"k");captionItem.keyEquivalentModifierMask=[];captionItem.target=self;playback.addItem(captionItem)
        let importItem=NSMenuItem(title:"Open Custom Soundtrack…",action:#selector(openSoundtrack(_:)),keyEquivalent:"o");importItem.keyEquivalentModifierMask=[.command];importItem.target=self;playback.addItem(importItem)
        let pauseItem = NSMenuItem(title: "Play / Pause", action: #selector(togglePause(_:)), keyEquivalent: " "); pauseItem.keyEquivalentModifierMask = []; pauseItem.target = self; playback.addItem(pauseItem)
        let loopItem = NSMenuItem(title: "Film Loop On / Off", action: #selector(toggleLoop(_:)), keyEquivalent: "l"); loopItem.keyEquivalentModifierMask = []; loopItem.target=self; playback.addItem(loopItem)
        let muteItem = NSMenuItem(title: "Mute / Unmute", action: #selector(toggleMute(_:)), keyEquivalent: "m"); muteItem.keyEquivalentModifierMask = [.command, .shift]; muteItem.target = self; playback.addItem(muteItem)
        for (title,action,key) in [("Volume Down",#selector(volumeDown(_:)),String(UnicodeScalar(NSDownArrowFunctionKey)!)),("Volume Up",#selector(volumeUp(_:)),String(UnicodeScalar(NSUpArrowFunctionKey)!)),("Volume Down (Minus)",#selector(volumeDown(_:)),"-"),("Volume Up (Equals)",#selector(volumeUp(_:)),"=")] {
            let item=NSMenuItem(title:title,action:action,keyEquivalent:key); item.keyEquivalentModifierMask=[]; item.target=self; playback.addItem(item)
        }
        let next = NSMenuItem(title: "Next Soundtrack", action: #selector(nextSoundtrack(_:)), keyEquivalent: "z"); next.keyEquivalentModifierMask = []; next.target = self; playback.addItem(next)
        let previous = NSMenuItem(title: "Previous Soundtrack", action: #selector(previousSoundtrack(_:)), keyEquivalent: "Z"); previous.keyEquivalentModifierMask = [.shift]; previous.target = self; playback.addItem(previous)
        let codecFull = NSMenuItem(title: "Codec Full-screen On / Off", action: #selector(toggleCodecFullscreen(_:)), keyEquivalent: "v"); codecFull.keyEquivalentModifierMask = []; codecFull.target=self; playback.addItem(codecFull)
        let codecMonitor = NSMenuItem(title: "Codec Cue Monitor On / Off", action: #selector(toggleCodecMonitor(_:)), keyEquivalent: "v"); codecMonitor.keyEquivalentModifierMask = [.option]; codecMonitor.target=self; playback.addItem(codecMonitor)
        let syphonItem = NSMenuItem(title: "Syphon Clean Output On / Off", action: #selector(toggleSyphon(_:)), keyEquivalent: "y"); syphonItem.keyEquivalentModifierMask = [.command, .shift]; syphonItem.target=self; playback.addItem(syphonItem)
        let directorItem = NSMenuItem(title: "Director Spotlight Pilot On / Off", action: #selector(toggleDirector(_:)), keyEquivalent: "d"); directorItem.keyEquivalentModifierMask = [.command, .shift]; directorItem.target=self; playback.addItem(directorItem)
        let back = NSMenuItem(title: "Back 2 seconds", action: #selector(stepBack(_:)), keyEquivalent: String(UnicodeScalar(NSLeftArrowFunctionKey)!)); back.keyEquivalentModifierMask = []; back.target = self; playback.addItem(back)
        let forward = NSMenuItem(title: "Forward 2 seconds", action: #selector(stepForward(_:)), keyEquivalent: String(UnicodeScalar(NSRightArrowFunctionKey)!)); forward.keyEquivalentModifierMask = []; forward.target = self; playback.addItem(forward)
        let backLong = NSMenuItem(title: "Back 10 seconds", action: #selector(seekBackLong(_:)), keyEquivalent: String(UnicodeScalar(NSLeftArrowFunctionKey)!)); backLong.keyEquivalentModifierMask = [.shift]; backLong.target = self; playback.addItem(backLong)
        let forwardLong = NSMenuItem(title: "Forward 10 seconds", action: #selector(seekForwardLong(_:)), keyEquivalent: String(UnicodeScalar(NSRightArrowFunctionKey)!)); forwardLong.keyEquivalentModifierMask = [.shift]; forwardLong.target = self; playback.addItem(forwardLong)
        for (title,action,key) in [("Previous Act",#selector(previousAct(_:)),"p"),("Next Act",#selector(nextAct(_:)),"n"),("Previous Frame (paused)",#selector(previousFrame(_:)),","),("Next Frame (paused)",#selector(nextFrame(_:)),"."),("Restart Film",#selector(restartFilm(_:)),"r")] {
            let item=NSMenuItem(title:title,action:action,keyEquivalent:key); item.keyEquivalentModifierMask=[]; item.target=self; playback.addItem(item)
        }
#if BOO_ORIGINAL_RAY_OVERLAY
        if ProcessInfo.processInfo.environment["BOO_ALLOW_PARTIAL_RAY_SCENE"] == "1" {
            let item=NSMenuItem(title:"Original Diffuse Path",action:nil,keyEquivalent:"")
            let sub=NSMenu(title:item.title); item.submenu=sub; playback.addItem(item)
            for (n,label) in ["Off","Low (1 path)","Medium (2 paths)","High (4 paths)"].enumerated() {
                let option=NSMenuItem(title:label,action:#selector(selectSourcePath(_:)),keyEquivalent:"")
                option.tag=n; option.target=self; option.state=pipeline.originalPathLevel == n ? .on : .off; sub.addItem(option)
            }
        }
#endif
        let technology = NSMenuItem(title: "Technologies", action: #selector(showTechnologies(_:)), keyEquivalent: "t"); technology.target = self; playback.addItem(technology)
    }
    func runVerification() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            guard self.clockSamples > 0, self.completedFrames > 0, self.clockFrame > 0, self.firstDrawError == nil,
                  self.audio.activeSlot == 1, self.audio.selectedSlot == 1, self.audio.trackFrame > 0 else {
                fputs("PLAYER VERIFY FAIL: clock samples \(self.clockSamples), GPU completions \(self.completedFrames), clock frame \(self.clockFrame), error \(self.firstDrawError ?? "none")\n", stderr); exit(1)
            }
            self.audio.isPaused = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                let held = self.audio.filmFrame
                let songHeld = self.audio.trackFrame
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    guard self.audio.filmFrame == held, self.audio.isPaused else { fputs("PLAYER VERIFY FAIL: pause did not hold\n", stderr); exit(1) }
                    self.seek(seconds: 150)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        guard self.audio.filmFrame == 150 * 48000, self.audio.trackFrame == songHeld else { fputs("PLAYER VERIFY FAIL: paused seek or song continuity\n", stderr); exit(1) }
                        self.audio.isPaused = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            guard self.audio.filmFrame > 150 * 48000, self.audio.trackFrame > songHeld, self.audio.trackFrame < songHeld + 48000,
                                  self.clockFrame >= 150 * 48000,
                                  self.lastSubmittedFrame >= 150 * 48000, self.firstDrawError == nil else {
                                fputs("PLAYER VERIFY FAIL: seek/resume timing\n", stderr); exit(1)
                            }
                            self.seek(seconds: 298)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                                let completedTime = Float(self.lastCompletedFrame) / 48000
                                guard self.audio.filmFrame >= 298 * 48000,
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
                                        self.verifySoundtrackActions()
                                    }
                                } else {
                                    self.verifySoundtrackActions()
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    func verifySoundtrackActions() {
        soundtrack.selectItem(at: 2); selectSoundtrack(soundtrack)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard self.audio.selectedSlot == 2, self.audio.activeSlot == 2 else { fputs("PLAYER VERIFY FAIL: select soundtrack\n", stderr); exit(1) }
            self.nextSoundtrack(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                guard self.audio.selectedSlot == 3, self.audio.activeSlot == 3 else { fputs("PLAYER VERIFY FAIL: next soundtrack\n", stderr); exit(1) }
                self.previousSoundtrack(nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    guard self.audio.selectedSlot == 2, self.audio.activeSlot == 2 else { fputs("PLAYER VERIFY FAIL: previous soundtrack\n", stderr); exit(1) }
                    self.soundtrack.selectItem(at: 0); self.selectSoundtrack(self.soundtrack)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        guard self.audio.selectedSlot == 0, self.audio.activeSlot == 0,
                              self.audio.underrunFrames == 0, self.audio.decoderFailures == 0 else {
                            fputs("PLAYER VERIFY FAIL: procedural selection or audio error\n", stderr); exit(1)
                        }
                        print("PLAYER VERIFY PASS: \(self.renderedFrames) submitted, \(self.completedFrames) GPU-completed, \(self.presentedFrames) presented; \(self.clockSamples) audio estimates; pause, song-continuous seek, orbital frame and soundtrack actions passed")
                        fflush(stdout); self.audio.stop(); NSApp.terminate(nil)
                    }
                }
            }
        }
    }
    func runAudioVerification() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            var estimate: UInt64 = 0
            guard self.audio.estimatePresentedFilmFrame(&estimate), estimate > 0,
                  self.audio.activeSlot == 1, self.audio.trackFrame > 0 else { fputs("PLAYER AUDIO VERIFY FAIL: initial timing or soundtrack\n", stderr); exit(1) }
            self.audio.isPaused = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                let songHeld = self.audio.trackFrame
                self.seek(seconds: 150)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    guard self.audio.filmFrame == 150 * 48000, self.audio.trackFrame == songHeld else { fputs("PLAYER AUDIO VERIFY FAIL: paused scene seek or track continuity\n", stderr); exit(1) }
                    self.audio.isPaused = false
                    self.soundtrack.selectItem(at: 2); self.selectSoundtrack(self.soundtrack)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        guard self.audio.selectedSlot == 2, self.audio.activeSlot == 2 else { fputs("PLAYER AUDIO VERIFY FAIL: track selection\n", stderr); exit(1) }
                        self.nextSoundtrack(nil)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                            guard self.audio.selectedSlot == 3, self.audio.activeSlot == 3 else { fputs("PLAYER AUDIO VERIFY FAIL: next track\n", stderr); exit(1) }
                            self.previousSoundtrack(nil)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                                guard self.audio.selectedSlot == 2, self.audio.activeSlot == 2 else { fputs("PLAYER AUDIO VERIFY FAIL: previous track\n", stderr); exit(1) }
                                self.soundtrack.selectItem(at: 0); self.selectSoundtrack(self.soundtrack)
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                                    guard self.audio.selectedSlot == 0, self.audio.activeSlot == 0,
                                          self.audio.filmFrame > 150 * 48000,
                                          self.audio.underrunFrames == 0, self.audio.decoderFailures == 0 else { fputs("PLAYER AUDIO VERIFY FAIL: synth selection or audio error\n", stderr); exit(1) }
                                    print("PLAYER AUDIO VERIFY PASS: muted audio clock, pause, song-continuous seek, track actions and synth selection; drawables and audible output not tested")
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
extension FilmPlayer: NSWindowDelegate { func windowWillClose(_ notification: Notification) { firstPresentationGate.cancel();syphon.setEnabled(false); audio.stop() } }
extension NSLayoutConstraint { func withPriority(_ value: NSLayoutConstraint.Priority) -> NSLayoutConstraint { priority = value; return self } }

// Handle the ray verification flag before any window or audio output is created,
// including when a caller requests it from a feature-off build.
if CommandLine.arguments == [CommandLine.arguments[0], "--verify-bundled-rays"] {
#if BOO_ORIGINAL_RAY_OVERLAY
    do {
        guard let resources = Bundle.main.resourceURL else { throw PreviewError("Bundle resources unavailable") }
        try configureBundledOriginalShaders(resources:resources)
        try verifyBundledRayPlayer(resources:resources,assets:filmAssetRoot(resources:resources))
        exit(0)
    } catch { fputs("BUNDLED RAY VERIFY FAIL: \(error)\n",stderr); exit(1) }
#else
    fputs("BUNDLED RAY VERIFY FAIL: original ray overlay was omitted from this build.\n",stderr); exit(1)
#endif
}

// Runs only when requested by the local packaging verifier; creates no window,
// uses the bundled model and assets, and renders offscreen without audio output.
if CommandLine.arguments == [CommandLine.arguments[0], "--verify-bundle"] {
    do {
        guard let resources=Bundle.main.resourceURL else {throw PreviewError("Bundle resources unavailable")}
        let root=try filmAssetRoot(resources:resources)
        try configureBundledOriginalShaders(resources:resources)
        let sourceRequested=ProcessInfo.processInfo.environment["BOO_USE_BUNDLED_ORIGINAL"] == "1"
        guard root.standardizedFileURL == resources.appendingPathComponent("assets",isDirectory:true).standardizedFileURL else {throw PreviewError("Verification requires bundled assets")}
        let graph=try TaipeiPipeline(libraryURL:resources.appendingPathComponent("film.metallib"),useNeuralCaustics:true,assetRoot:root)
        if sourceRequested && !graph.originalOpaqueStatus.hasPrefix("Configured") {throw PreviewError("Bundled source shaders unavailable: \(graph.originalOpaqueStatus)")}
        let audio=try FilmAudioCoordinator(assetRoot:root,offline:true)
        try audio.start()
        guard let format=AVAudioFormat(standardFormatWithSampleRate:48000,channels:2),let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:512) else {throw PreviewError("Could not allocate offline audio buffer")}
        var audioError: NSError?
        let audioStatus=audio.renderOffline(512,to:buffer,error:&audioError)
        guard audioStatus == .success else {throw PreviewError("Offline audio render failed: \(String(describing:audioError))") }
        audio.stop()
        let director=try FilmDirectorPilot(cuePath:root.appendingPathComponent("cues/film_360s.json").path,modelPath:resources.appendingPathComponent("madame_n_director.mlmodelc").path)
        let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:320,height:180,mipmapped:false)
        desc.storageMode = .shared;desc.usage = .renderTarget
        guard let texture=graph.device.makeTexture(descriptor:desc) else {throw PreviewError("Could not allocate smoke-test frame")}
        for seconds: Float in [30,86,105,175,250,300,350] {
            _ = try graph.renderAndWait(to:texture,seconds:seconds,filmSample:Int64(seconds*48000))
            if sourceRequested && [Float(105),250,350].contains(seconds) {
                guard graph.originalOpaqueStatus.hasPrefix("Encoded"), graph.originalCityStatus.hasPrefix("Encoded") else {throw PreviewError("Bundled source scene failed at \(seconds)s: \(graph.originalOpaqueStatus); \(graph.originalCityStatus)")}
                if seconds != 250 && !graph.originalGlassStatus.hasPrefix("Encoded") {throw PreviewError("Bundled source glass failed at \(seconds)s: \(graph.originalGlassStatus)")}
            }
            var bytes=[UInt8](repeating:0,count:320*180*4)
            texture.getBytes(&bytes,bytesPerRow:320*4,from:MTLRegionMake2D(0,0,320,180),mipmapLevel:0)
            guard stride(from:4,to:bytes.count,by:4).contains(where:{bytes[$0] != bytes[0] || bytes[$0+1] != bytes[1] || bytes[$0+2] != bytes[2]}) else {throw PreviewError("Blank smoke-test frame at \(seconds)s")}
            print("Bundled smoke frame \(seconds)s GPU-completed")
        }
        withExtendedLifetime(director) {}
        print("PASS bundled assets, four FLAC headers, offline audio, Core ML model and seven offscreen frames; \(sourceRequested ? "source opaque/city/glass encoded; " : "")playback and parity not established")
        exit(0)
    } catch {fputs("BUNDLE VERIFY FAIL: \(error)\n",stderr);exit(1)}
}

do {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let flags = Set(CommandLine.arguments.dropFirst())
    guard flags.isSubset(of: ["--muted", "--verify", "--verify-audio", "--ray-shadow"]),
          !(flags.contains("--verify") && flags.contains("--verify-audio")),
          !flags.contains("--verify-audio") || flags.contains("--muted") else { throw PreviewError("Usage: FilmPlayer [--muted] [--verify | --verify-audio] [--ray-shadow]; --verify-audio requires --muted") }
    let player = try FilmPlayer(muted: flags.contains("--muted"), verify: flags.contains("--verify"), verifyAudio: flags.contains("--verify-audio"), rayShadowEnabled: flags.contains("--ray-shadow"))
    app.delegate = player
    try player.start()
    withExtendedLifetime(player) { app.run() }
} catch {
    fputs("Film player failed: \(error)\n", stderr)
    if !CommandLine.arguments.contains("--verify") && !CommandLine.arguments.contains("--verify-audio") {
        let alert = NSAlert(); alert.messageText = "The experimental player could not start"
        alert.informativeText = "\(error)\n\nCheck that the original soundtrack assets are available, then rebuild the player if the checkout moved."
        alert.runModal()
    }
    exit(1)
}
