import AppKit
import SwiftUI
import MetalKit

enum DemoRayMode: Int, Comparable {
    case raster, rays, path, spatial, held
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Capture evidence during encoding. Publish it only after that same command
/// completes, and only if it still belongs to the selected settings.
struct DemoFrame {
    let rays, paths, spatial, particles, rotorWash, caustics, audio, focus, scaled: Bool
    let batches, glassBatches, rasterPanes, historySamples: Int
    let resolution: (width: Int, height: Int, outputWidth: Int, outputHeight: Int)?
    var gpuMS: Double = 0
    #if BOO_FILM_TEMPORAL
    let temporal: Bool
    private var denoiseSample: FilmDenoise.Sample?
    private(set) var denoise: FilmDenoise.Report?
    #endif
    #if BOO_FILM_FOG
    private var fogSample: FilmFog.Sample?
    private(set) var fog: FilmFog.Report?
    let fogFallback: Bool
    #endif
    #if BOO_FILM_SHADING
    private var shadingSample: FilmShading.Sample?
    private(set) var shading: FilmShading.Result?
    private(set) var shadingFailed: Bool
    private var cacheSample: FilmRadiance.Sample?
    private(set) var cache: FilmRadiance.Result?
    private(set) var cacheFailed: Bool
    #endif

    init(mesh: FilmMeshRenderer?, live: FilmLiveControls) {
        let report = mesh?.rayLighting?.lastReport
        resolution = mesh?.lastFrameResolution
        rays = report?.usedRay == true
        batches = report?.opaqueRayBatches ?? 0
        glassBatches = report?.glassRayBatches ?? 0
        rasterPanes = report?.glassRasterBatches ?? 0
        paths = rays && batches > 0 && report?.highPathLevel == 3
        spatial = paths && report?.splitApplied == true
        historySamples = spatial ? mesh?.historySamples ?? 0 : 0
        rotorWash = mesh?.lastFrameRotorWash == true
        particles = rotorWash || mesh?.lastFrameDrewParticles == true
        caustics = mesh?.lastFrameSampledCaustics == true
        audio = live.audioLevel > 0 || live.audioBeat > 0
        focus = mesh?.lastFrameFocus == true
        scaled = mesh?.lastFrameScaled == true
        #if BOO_FILM_TEMPORAL
        temporal = mesh?.lastTemporal != nil
        denoiseSample = mesh?.lastDenoise
        #endif
        #if BOO_FILM_FOG
        fogSample = mesh?.lastFog
        fogFallback = mesh?.fogFallback == true
        #endif
        #if BOO_FILM_SHADING
        shadingSample = mesh?.lastShading
        shadingFailed = mesh?.shadingFailed == true
        cacheSample = mesh?.lastCache
        cacheFailed = mesh?.cacheFailed == true
        #endif
    }
    func timed(_ ms: Double) -> Self {
        var copy = self
        copy.gpuMS = ms
        #if BOO_FILM_TEMPORAL
        copy.denoise = denoiseSample?.afterCompletion()
        copy.denoiseSample = nil
        #endif
        #if BOO_FILM_FOG
        copy.fog = fogSample?.afterCompletion()
        copy.fogSample = nil
        #endif
        #if BOO_FILM_SHADING
        if let sample = shadingSample {
            copy.shading = sample.afterCompletion()
            copy.shadingFailed = copy.shading == nil
            copy.shadingSample = nil
        }
        if let sample = cacheSample {
            copy.cache = sample.afterCompletion()
            copy.cacheFailed = copy.cache == nil
            copy.cacheSample = nil
        }
        #endif
        return copy
    }
}

enum DemoEffect: String, CaseIterable, Identifiable {
    case rays, glass, path, spatial, held, metalFX, caustics, particles, bloom, focus, grade
    #if BOO_FILM_TEMPORAL
    case temporal, denoise, interpolation
    #endif
    #if BOO_FILM_SHADING
    case shading, shadingSplit, cache, cacheSplit
    #endif
    case director, reactive, hijack, codec
    #if BOO_FILM_FOG
    case fog
    #endif
    #if BOO_FILM_CLEAN
    case clean
    #endif
    var id: Self { self }
    var comparison: Self? {
        #if BOO_FILM_SHADING
        if self == .shading { return .shadingSplit }
        if self == .cache { return .cacheSplit }
        #endif
        return nil
    }
    var short: String {
        switch self {
        case .rays: return "RT"
        case .glass: return "GLASS"
        #if BOO_FILM_FOG
        case .fog: return "FOG"
        #endif
        case .path: return "PT"
        case .spatial: return "16×"
        case .held: return "SPP"
        case .metalFX: return "FX"
        #if BOO_FILM_TEMPORAL
        case .temporal: return "TFX"
        case .denoise: return "DNR"
        case .interpolation: return "FG"
        #endif
        case .caustics: return "SIREN"
        case .particles: return "PART"
        case .bloom: return "HDR"
        case .focus: return "DoF"
        case .grade: return "CDL"
        #if BOO_FILM_SHADING
        case .shading: return "MLP"
        case .shadingSplit: return "M A/B"
        case .cache: return "NRC"
        case .cacheSplit: return "R A/B"
        #endif
        case .director: return "ML"
        case .reactive: return "AUDIO"
        case .hijack: return "V"
        case .codec: return "H.264"
        #if BOO_FILM_CLEAN
        case .clean: return "XPC"
        #endif
        }
    }
}

struct DemoRow: Identifiable {
    let id: DemoEffect
    let title, detail: String
    let enabled, available, active: Bool
}

enum HUDLevel { case full, compact, tab }

/// The SwiftUI dashboard and the AppKit captions need the same bounds, including
/// the scroll viewport when the full dashboard is taller than the window.
struct DashboardLayout {
    let margin, width, scale, contentHeight: CGFloat
    let panelSize: CGSize
    static func barHeight(_ width: CGFloat) -> CGFloat { width < 690 ? 26 : 34 }
    static func barInset(_ height: CGFloat) -> CGFloat { height * 0.036 }
    // Keep hit testing and the dashboard in the same order across build variants.
    static let hardwareRows: [DemoEffect] = {
        var rows: [DemoEffect] = []
        rows += [.rays, .glass, .particles, .caustics, .codec, .director]
        #if BOO_FILM_SHADING
        rows += [.shading, .cache]
        #endif
        #if BOO_FILM_CLEAN
        rows.append(.clean)
        #endif
        #if BOO_FILM_FOG
        rows.append(.fog)
        #endif
        return rows
    }()
    static let effectRows: [DemoEffect] = {
        var rows: [DemoEffect] = [.path, .spatial, .held, .metalFX]
        #if BOO_FILM_TEMPORAL
        rows += [.temporal, .denoise, .interpolation]
        #endif
        rows += [.bloom, .focus, .grade, .reactive, .hijack]
        return rows
    }()
    static let rowCount = hardwareRows.count + effectRows.count
    // The 960×540 window has room for 560 unscaled points above transport,
    // of which the headers, resolution controls and statistics take 235.
    static let rowHeight: CGFloat = min(18, (325 / CGFloat(rowCount)).rounded(.down))

    init(in size: CGSize) {
        margin = min(16, max(6, size.height * 0.023))
        width = min(440, max(284, size.width * 0.365))
        // Each comparison shares its network's row in the full dashboard.
        contentHeight = 235 + Self.rowHeight * CGFloat(Self.rowCount)
        // Keep the complete panel visible at 960×540. Borrow empty space
        // above the transport before scrolling, including on the right.
        let clearance = Self.barHeight(size.width) + Self.barInset(size.height) + 8
        let available = size.height - clearance - margin
        let height = max(0, min(available, max(size.height * 0.84 - margin, contentHeight * 0.83)))
        scale = min(width / 360, max(0.83, height / contentHeight))
        panelSize = CGSize(width: 360 * scale, height: min(contentHeight * scale, height))
    }

    func frame(in bounds: CGRect, right: Bool) -> CGRect {
        CGRect(x: right ? bounds.maxX - margin - panelSize.width : bounds.minX + margin,
               y: bounds.maxY - margin - panelSize.height, width: panelSize.width, height: panelSize.height)
    }
}

/// The player owns the switches. The view only mirrors actual player state,
/// including changes made by V, the menu, a scene cut or a late codec result.
@MainActor final class TechnologyHUD: NSObject, ObservableObject {
    private let renderer: TaipeiRenderer
    let strings: UiStringsCatalog
    let details: () -> Void
    private weak var view: TaipeiView?
    private weak var host: NSHostingView<DemoSurface>? // Owned by the film view; its root view holds this object.
    private var ticker: Timer?
    @Published private(set) var level: HUDLevel = .full
    @Published var onRight = false { didSet { positionCaptions() } }
    @Published private(set) var statistics = [(String, String)]()
    @Published private(set) var hardware = [(name: String, supported: Bool, implemented: Bool)]()
    private var scanning = false
    @Published private(set) var sizeLine = ""
    static let heights = [720, 900, 1080, 1440]
    var limit: Int? { film.renderHeightLimit }
    var deviceName: String { renderer.pipeline.device.name }
    var playing: Bool { renderer.transportClock?.isPlaying == true }
    var muted: Bool { renderer.isMuted }
    var soundtrack: String {
        let slot = renderer.soundtrack?.slot ?? 0
        if (1...4).contains(slot) { return SoundtrackDeck.songTitles[slot - 1] }
        return slot == 0 ? strings.text("mac.menu.film_score", fallback: "Film score") : text("audio")
    }
    func transport(_ command: Selector) {
        _ = renderer.perform(command, with: nil)
        view?.window?.makeFirstResponder(view)
        refresh()
    }
    private var cachedRay: FilmRayLighting?
    private var rayTask: Task<Void, Never>?
    private var orchidTask: Task<Void, Never>?
    private var resumeFilm = false
    private var rayError = false
    private let raySupport: Bool
    #if BOO_FILM_TEMPORAL
    private var beforeDenoisePreparation: DemoRayMode?
    #endif
    #if BOO_FILM_FOG
    private let fogSupport: Bool
    private var beforeFogPreparation: (mode: DemoRayMode, glass: Bool)?
    #endif
    private let initialTensor, initialMetalFX: Bool
    @Published private(set) var rows: [DemoRow] = []
    @Published private(set) var telemetry = ""
    @Published private(set) var comparing = false
    @Published private(set) var orchidDevice: OrchidDevice = .neural
    @Published private(set) var result: OrchidResult?
    @Published private(set) var running = false
    @Published private(set) var failed = false
    @Published private(set) var fault: DemoEffect?
    private var film: FilmRenderer { renderer.filmRenderer }

    init(renderer: TaipeiRenderer, strings: UiStringsCatalog, details: @escaping () -> Void) {
        self.renderer = renderer
        self.strings = strings
        self.details = details
        initialTensor = renderer.filmRenderer.neuralCausticsEnabled
        initialMetalFX = renderer.useMetalFX
        #if BOO_FILM_FOG
        fogSupport = FilmFog.supported(renderer.pipeline.device, renderer.resourcesURL)
        #endif
        raySupport = renderer.pipeline.device.supportsRaytracingFromRender &&
            FileManager.default.fileExists(atPath: renderer.resourcesURL.appendingPathComponent(
                "ray-materials/boo-ray-materials.metallib").path)
        super.init()
    }

    func text(_ key: String) -> String { strings.text("mac.demo." + key, fallback: key) }
    var unavailable: String { strings.text("mac.tech.status_unavailable", fallback: "Unavailable") }
    var active: String { strings.text("mac.tech.status_active", fallback: "Active") }

    func addMenuItems(to menu: NSMenu) {
        let toggle = menu.addItem(withTitle: text("title"), action: #selector(toggleHUD), keyEquivalent: "h")
        toggle.keyEquivalentModifierMask = []
        toggle.target = self
        let stats = menu.addItem(withTitle: text("full"), action: #selector(showFullHUD), keyEquivalent: "i")
        stats.keyEquivalentModifierMask = []
        stats.target = self
        let neural = menu.addItem(withTitle: text("textures"), action: #selector(toggleComparison), keyEquivalent: "n")
        neural.keyEquivalentModifierMask = [.shift]
        neural.target = self
        let full = menu.addItem(withTitle: text("fullscreen"), action: #selector(fullScreen), keyEquivalent: "f")
        full.keyEquivalentModifierMask = [.control, .command]
        full.target = self
    }

    func attach(to view: TaipeiView) {
        self.view = view
        #if BOO_FILM_SHADING
        // Prepare the small immutable model and pipeline before the transport
        // starts. Toggling the grade during playback never recompiles them.
        film.demoMesh?.prepareShading(allowTensor: initialTensor)
        film.demoMesh?.prepareCache(allowTensor: initialTensor)
        #endif
        if renderer.showOverlay { renderer.hudTiming = FilmTiming() }
        view.onToggleOverlay = { [weak self] in self?.toggleHUD() }
        view.onCycleHUD = { [weak self] in self?.cycle() }
        view.onCycleDashboard = { [weak self] in
            guard let self else { return }
            if self.level == .tab { self.resize(.full) } else { self.cycle() }
        }
        view.onShowStatistics = { [weak self] in self?.showFullHUD() }
        view.onToggleNeuralTextures = { [weak self] in self?.toggleComparison() }
        #if BOO_FILM_CLEAN
        view.onToggleCleanOutput = { [weak self] in
            guard let self else { return }
            self.set(.clean, self.film.demoMesh?.cleanFeed == nil)
        }
        #endif
        view.onDismissHUD = { [weak self] in
            guard let self, self.comparing || self.renderer.showOverlay else { return false }
            self.toggleHUD()
            return true
        }
        renderer.onSettingsChanged = { [weak self] in self?.updateHost() }
        renderer.onTransport = { [weak self] in
            guard let self, self.comparing else { return }
            self.resumeFilm = false
            self.endComparison()
        }
        updateHost()
    }

    @objc func toggleHUD() {
        if comparing { endComparison() }
        else {
            level = .full
            renderer.toggleOverlay()
        }
    }

    @objc func fullScreen() { view?.window?.toggleFullScreen(nil) }

    @objc func showFullHUD() {
        if comparing { endComparison() }
        if !renderer.showOverlay { renderer.toggleOverlay() }
        resize(.full)
        refresh()
    }

    func resize(_ new: HUDLevel) {
        level = new
        renderer.hudMinimized = new != .full
        positionCaptions()
        renderer.invalidateFrame()
        view?.window?.makeFirstResponder(view)
    }

    func cycle() {
        if comparing || !renderer.showOverlay || renderer.useM1Slice { toggleHUD(); return }
        switch level {
        case .full: resize(.compact)
        case .compact: resize(.tab)
        case .tab: toggleHUD()
        }
    }

    func setLimit(_ limit: Int?) {
        guard limit == nil || Self.heights.contains(limit ?? 0) else { return }
        film.renderHeightLimit = limit
        changed()
    }

    private func requestHardware() {
        guard hardware.isEmpty && !scanning else { return }
        scanning = true
        let device = renderer.pipeline.device
        Task { [weak self] in
            let capabilities = await Task.detached(priority: .utility) {
                FilmHardware.capabilities(device)
            }.value
            guard let self else { return }
            self.hardware = capabilities.map { row in
                var implemented = row.implemented
                if row.name.hasPrefix("Metal RT") && !self.raySupport { implemented = false }
                #if BOO_FILM_TEMPORAL
                if row.name == FilmHardware.temporalName { implemented = self.temporalAvailable }
                if row.name == FilmHardware.denoiseName { implemented = self.denoiseAvailable }
                if row.name == FilmHardware.interpolationName { implemented = self.film.demoMesh?.supportsInterpolation == true }
                #endif
                #if !BOO_FILM_CODEC
                if row.name.hasPrefix("VideoToolbox") { implemented = false }
                #endif
                return (row.name, row.supported, implemented)
            }
            self.scanning = false
        }
    }

    private func positionCaptions() {
        let full = renderer.showOverlay && !renderer.useM1Slice && !comparing && level == .full
        // SwiftUI uses leading/trailing alignment. AppKit needs the physical edge.
        view?.captionView.dashboardOnRight = full ? (onRight != strings.isRightToLeft) : nil
    }

    private func updateHost() {
        guard let view else { return }
        positionCaptions()
        ticker?.invalidate()
        ticker = nil
        guard comparing || (renderer.showOverlay && !renderer.useM1Slice) else {
            host?.removeFromSuperview()
            host = nil
            view.window?.makeFirstResponder(view)
            return
        }
        if !comparing { requestHardware() }
        refresh()
        if host == nil {
            let overlay = NSHostingView(rootView: DemoSurface(hud: self))
            overlay.sizingOptions = []
            overlay.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(overlay)
            NSLayoutConstraint.activate([
                overlay.topAnchor.constraint(equalTo: view.topAnchor),
                overlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                overlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                overlay.trailingAnchor.constraint(equalTo: view.trailingAnchor)
            ])
            host = overlay
        }
        if !comparing {
            let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            ticker = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        view.window?.makeFirstResponder(view)
    }

    func refresh() {
        let state = renderer.liveSnapshot()
        let recent = state.timing
        let pixels = state.demo?.resolution
        let input = pixels.map { "\($0.width)×\($0.height)" } ?? "—"
        let output = pixels.map { "\($0.outputWidth)×\($0.outputHeight)" } ?? "—"
        sizeLine = pixels == nil ? deviceName : "\(input) → \(output)"
        func ms(_ x: Double?) -> String { x.map { String(format: "%.2f ms", $0) } ?? "—" }
        func fps(_ x: Double?) -> String { x.map { String(format: "%.1f fps", $0) } ?? "— fps" }
        let gpu = recent?.gpuMS ?? state.demo.flatMap { $0.gpuMS > 0 ? $0.gpuMS : nil }
        telemetry = "\(fps(recent?.renderFPS))  ·  GPU \(ms(gpu))"
        rows = DemoEffect.allCases.map { row($0, state) }
        guard level == .full else { return }
        let memory = processMemoryFootprintMB()
        let backing = view.map { $0.convertToBacking($0.bounds).size } ?? .zero
        let screenRate = state.displayMaxHz.flatMap { $0 > 0 ? " · \($0) Hz" : nil } ?? ""
        let stats: [(String, String)] = [
            (text("render"), input), (text("output"), output),
            (text("display"), "\(Int(backing.width))×\(Int(backing.height)) px" + screenRate),
            (text("render") + " FPS", fps(recent?.renderFPS)),
            (text("presented"), fps(recent?.displayFPS)),
            ("CPU · Encode p50", ms(recent?.cpuMS)), ("GPU · p50", ms(recent?.gpuMS)),
            ("GPU · p95", ms(recent?.gpuP95)),
            (text("memory"), String(format: "%.0f MiB", memory.currentMB)),
            ("Metal", "\(renderer.pipeline.device.currentAllocatedSize / 1048576) MiB"),
            (text("canvas"), state.demo == nil ? "—" : "RGB10A2"),
            ("Core Audio", "\(film.sampleRate / 1000) kHz"),
            (text("motion"), "5 × .bphys")
        ]
        statistics = stats
    }

    #if BOO_FILM_TEMPORAL
    private var temporalAvailable: Bool {
        guard let mesh = film.demoMesh else { return false }
        return mesh.supportsTemporal && mesh.supportsMetalFXSpatial
    }
    private var denoiseAvailable: Bool {
        raySupport && film.demoMesh?.supportsDenoise == true && (cachedRay == nil || cachedRay?.splitResolve != nil)
    }
    #endif

    private func row(_ effect: DemoEffect, _ s: TechnologySnapshot) -> DemoRow {
        let frame = s.demo
        var title = text(effect.rawValue)
        var on = false, available = true, used = false
        var detail = ""
        switch effect {
        case .rays, .path, .spatial:
            let mode: DemoRayMode = effect == .rays ? .rays : effect == .path ? .path : .spatial
            on = s.rayMode >= mode
            available = raySupport && (effect != .spatial || cachedRay == nil || cachedRay?.splitResolve != nil)
            used = (effect == .rays ? frame?.rays : effect == .path ? frame?.paths : frame?.spatial) == true
            if on && s.preparingRays { detail = text("loading") }
            else if effect == .rays && rayError { detail = unavailable }
            else if used { detail = effect == .rays ? "Metal RT" : effect == .path ? "4×" : "16×" }
            else if on && frame != nil { detail = effect == .rays ? "Raster" : text("idle") }
        case .glass:
            available = raySupport
            on = s.rayGlass
            let count = frame?.glassBatches ?? 0
            used = on && count > 0
            if used { detail = "\(count) PSRay" }
            else if on && s.preparingRays { detail = text("loading") }
            else if on && (frame?.rasterPanes ?? 0) > 0 { detail = "Raster" }
        #if BOO_FILM_FOG
        case .fog:
            title = strings.text("mac.tech.row.froxel_fog", fallback: "Froxel volumetric fog")
            on = s.fogEnabled
            available = on || (fogSupport && !s.fogFailed)
            used = on && frame?.fog != nil
            if used { detail = frame?.fog?.detail ?? "" }
            else if on && s.preparingRays { detail = text("loading") }
            else if on && frame?.fogFallback == true { detail = text("analyticFog") }
        #endif
        #if BOO_FILM_TEMPORAL
        case .metalFX:
            available = film.demoMesh?.supportsMetalFXSpatial == true
            on = film.useMetalFX && available
            title = text("spatialFX")
            used = on && frame?.scaled == true && frame?.temporal == false
        case .temporal:
            on = s.temporalEnabled
            available = on || temporalAvailable
            used = on && frame?.temporal == true
            if on, let pixels = frame?.resolution, pixels.height < pixels.outputHeight {
                if used { detail = "\(pixels.height)→\(pixels.outputHeight)p" }
                else { detail = frame?.scaled == true ? text("spatialFX") : "Catmull-Rom" }
            }
        case .denoise:
            on = s.denoiseEnabled
            available = on || denoiseAvailable
            used = on && frame?.paths == true && frame?.denoise?.active == true
            if used, let result = frame?.denoise { detail = "Δ \(result.changed) px" }
            else if on && s.preparingRays { detail = text("loading") }
            else if on && (frame?.historySamples ?? 0) > 0 { detail = text("held") }
            else if on && frame?.spatial == true { detail = "16×" }
            else if on && frame?.paths == true { detail = "4×" }
        case .interpolation:
            on = s.interpolationEnabled
            available = on || s.interpolationSupported
            used = s.interpolationLive
            detail = s.interpolationDetail(strings)
            if on && !s.interpolationSupported { detail = unavailable }
        #else
        case .metalFX:
            title = "MetalFX"
            available = film.demoMesh?.supportsMetalFXSpatial == true
            on = film.useMetalFX && available
            used = frame?.scaled == true
            if used { detail = "Spatial" }
        #endif
        case .held:
            on = s.rayMode == .held
            available = raySupport && (cachedRay == nil || cachedRay?.splitResolve?.supportsHistory == true)
            let count = frame?.historySamples ?? 0
            used = on && count > 0 && !s.filmPlaying
            if used { detail = "\(count) SPP" }
            else if on && s.preparingRays { detail = text("loading") }
        case .caustics:
            available = film.tensorCausticsSupported
            on = film.usesFilmTensorCaustics
            used = on && frame?.resolution != nil && frame?.caustics == true
            detail = on ? "Metal 4" : "Scalar"
        case .particles:
            on = film.particlesEnabled
            used = on && frame?.particles == true
        case .bloom:
            title = strings.text("mac.tech.row.hdr_bloom", fallback: "HDR bloom")
            on = film.bloomEnabled
            used = on && frame != nil
        case .focus:
            on = film.depthOfFieldEnabled
            used = frame?.focus == true
        case .grade:
            on = film.filmGradeEnabled
            used = on && frame != nil
        #if BOO_FILM_SHADING
        case .shading, .shadingSplit:
            let split = effect == .shadingSplit
            on = split ? s.shadingRequest.split : s.shadingRequest.requested
            available = film.demoMesh != nil
            used = on && frame?.shading != nil && (!split || frame?.shading?.split == true)
            if used, let result = frame?.shading {
                detail = split ? "A/B · 50/50" : (result.tensor ? "FP16 " : "FP32 ") + result.quality
            } else if on && frame?.shadingFailed == true { detail = unavailable }
        case .cache, .cacheSplit:
            let split = effect == .cacheSplit
            on = split ? s.cacheRequest.split : s.cacheRequest.requested
            available = film.demoMesh?.radiance != nil
            used = on && frame?.cache != nil && (!split || frame?.cache?.split == true)
            if used, let cache = frame?.cache {
                detail = split ? "50/50" : "#\(cache.step) \(cache.quality)"
            } else if on && frame?.cacheFailed == true { detail = unavailable }
        #endif
        case .director:
            title = "Madame N"
            #if BOO_FILM_DIRECTOR
            on = film.director != nil
            used = s.director == .active
            detail = used ? "Core ML" : s.director == .unavailable ? unavailable : "Script"
            #else
            available = false
            #endif
        case .reactive:
            on = film.reactiveAudioEnabled
            used = on && frame?.audio == true
        case .hijack:
            on = renderer.enableSignalHijack
            used = on && frame != nil
            detail = "V"
        #if BOO_FILM_CLEAN
        case .clean:
            title += " · XPC"
            on = s.clean != nil
            detail = "O"
            if let clean = s.clean {
                used = clean.active
                if clean.failure != nil { detail = unavailable }
                else if used { detail = "\(clean.height)p · \(clean.received)" }
                else { detail = clean.connected ? text("idle") : text("loading") }
            }
        #endif
        case .codec:
            title = "VideoToolbox H.264"
            #if BOO_FILM_CODEC
            on = film.codec != nil
            used = s.hardwareCodec == .hardware
            switch s.hardwareCodec {
            case .hardware: detail = "VideoToolbox"
            case .unavailable: detail = unavailable
            case .fallback: detail = "Shader"
            case .idle: detail = text("idle") + " · V"
            case nil: break
            }
            #else
            available = false
            #endif
        }
        if !available || fault == effect { detail = unavailable }
        else if detail.isEmpty && on {
            if used { detail = active }
            else { detail = text("idle") }
        }
        if used {
            switch effect {
            case .rays: detail = "\(frame?.batches ?? 0) PSRay"
            case .particles: detail = s.live?.rotorWash == true ? "Rotor" : "8,192"
            case .caustics: detail = "Metal 4 · 64×"
            case .director:
                #if BOO_FILM_DIRECTOR
                detail = "Core ML · \(film.director?.completed ?? 0)"
                #endif
            case .codec:
                #if BOO_FILM_CODEC
                if let sample = film.codec?.selected { detail = String(format: "720p · %.1f ms", sample.workerMS) }
                #endif
            default: break
            }
        }
        return DemoRow(id: effect, title: title, detail: detail, enabled: on, available: available, active: used)
    }

    func set(_ effect: DemoEffect, _ enabled: Bool) {
        let current = row(effect, renderer.liveSnapshot())
        guard current.available, current.enabled != enabled, !renderer.useM1Slice else { return }
        fault = nil
        #if BOO_FILM_FOG
        // An explicit change to a ray control supersedes the automatic request.
        if [.rays, .glass, .path, .spatial, .held].contains(effect) { beforeFogPreparation = nil }
        #endif
        #if BOO_FILM_TEMPORAL
        if [.rays, .glass, .path, .spatial, .held].contains(effect) { beforeDenoisePreparation = nil }
        #endif
        switch effect {
        case .metalFX:
            #if BOO_FILM_TEMPORAL
            if !enabled { film.demoMesh?.temporalEnabled = false }
            #endif
            film.useMetalFX = enabled
        #if BOO_FILM_TEMPORAL
        case .temporal:
            // Keep the spatial route available for frames without usable temporal history.
            if enabled {
                disableDenoise()
                film.useMetalFX = true
            }
            film.demoMesh?.temporalEnabled = enabled
        case .denoise:
            if enabled {
                #if BOO_FILM_FOG
                beforeFogPreparation = nil
                #endif
                if cachedRay == nil { beforeDenoisePreparation = renderer.demoRayMode }
                film.demoMesh?.temporalEnabled = false
                film.demoMesh?.denoiseEnabled = true
                requestRays(max(.spatial, renderer.demoRayMode))
            } else { disableDenoise() }
        case .interpolation:
            renderer.setInterpolation(enabled)
        #endif
        case .caustics: film.neuralCausticsEnabled = enabled
        case .particles: film.particlesEnabled = enabled
        case .bloom: film.bloomEnabled = enabled
        case .grade: film.filmGradeEnabled = enabled
        #if BOO_FILM_SHADING
        case .shading, .shadingSplit:
            if let mesh = film.demoMesh {
                var request = mesh.shadingRequest
                if effect == .shadingSplit { request.split = enabled }
                else { request.enabled = enabled; request.split = false }
                mesh.configureShading(request, allowTensor: initialTensor)
            }
        case .cache, .cacheSplit:
            if let mesh = film.demoMesh {
                var request = mesh.cacheRequest
                if effect == .cacheSplit { request.split = enabled }
                else { request.enabled = enabled; request.split = false }
                mesh.configureCache(request, allowTensor: initialTensor)
            }
        #endif
        case .focus: film.depthOfFieldEnabled = enabled
        case .reactive: film.reactiveAudioEnabled = enabled
        case .hijack: renderer.enableSignalHijack = enabled
        #if BOO_FILM_CLEAN
        case .clean: film.demoMesh?.cleanFeed = enabled ? FilmCleanFeed() : nil
        #endif
        case .director:
            #if BOO_FILM_DIRECTOR
            film.director = enabled ? FilmDirector(url: renderer.resourcesURL.appendingPathComponent("MadameN.mlmodelc"),
                                                   seed: film.seed) : nil
            #endif
        case .codec:
            #if BOO_FILM_CODEC
            do {
                if enabled { try film.enableHardwareCodec() }
                else { film.disableHardwareCodec() }
            } catch { fault = .codec }
            #endif
        case .rays: requestRays(enabled ? .rays : .raster)
        case .glass:
            renderer.demoRayGlass = enabled
            #if BOO_FILM_FOG
            if !enabled { film.demoMesh?.fogEnabled = false }
            #endif
            requestRays(max(.rays, renderer.demoRayMode))
        #if BOO_FILM_FOG
        case .fog:
            film.demoMesh?.fogEnabled = enabled
            if enabled {
                #if BOO_FILM_TEMPORAL
                beforeDenoisePreparation = nil
                #endif
                if cachedRay == nil { beforeFogPreparation = (renderer.demoRayMode, renderer.demoRayGlass) }
                renderer.demoRayGlass = true
                requestRays(max(.rays, renderer.demoRayMode))
            } else if let before = beforeFogPreparation {
                beforeFogPreparation = nil
                renderer.demoRayGlass = before.glass
                requestRays(before.mode)
            }
        #endif
        case .path: requestRays(enabled ? .path : .rays)
        case .spatial: requestRays(enabled ? .spatial : .path)
        case .held: requestRays(enabled ? .held : .spatial)
        }
        changed()
    }

    func reset() {
        requestRays(.raster)
        film.renderHeightLimit = nil
        #if BOO_FILM_TEMPORAL
        film.demoMesh?.temporalEnabled = false
        renderer.setInterpolation(false)
        #endif
        film.useMetalFX = initialMetalFX
        film.neuralCausticsEnabled = initialTensor
        film.particlesEnabled = true
        film.bloomEnabled = true
        film.depthOfFieldEnabled = true
        film.filmGradeEnabled = true
        #if BOO_FILM_SHADING
        film.demoMesh?.configureShading(.init())
        film.demoMesh?.configureCache(.init())
        film.demoMesh?.radiance?.reset()
        #endif
        film.reactiveAudioEnabled = true
        #if BOO_FILM_CLEAN
        film.demoMesh?.cleanFeed = nil
        #endif
        #if BOO_FILM_CODEC
        film.disableHardwareCodec()
        #endif
        #if BOO_FILM_DIRECTOR
        film.director = nil
        #endif
        renderer.enableSignalHijack = false
        fault = nil
        cachedRay = nil
        #if BOO_FILM_FOG
        renderer.demoFogFailed = false
        #endif
        changed()
    }

    private func changed() {
        renderer.resetDemoEvidence()
        refresh()
        view?.window?.makeFirstResponder(view)
    }

    #if BOO_FILM_TEMPORAL
    private func disableDenoise() {
        film.demoMesh?.denoiseEnabled = false
        if let before = beforeDenoisePreparation {
            beforeDenoisePreparation = nil
            requestRays(before)
        }
    }
    #endif

    // One preparation at a time, even when the user changes modes repeatedly.
    // Read the current request on completion. Off during warmup stays off.
    private func requestRays(_ mode: DemoRayMode) {
        renderer.demoRayMode = mode
        rayError = false
        renderer.demoRayPreparing = false
        #if BOO_FILM_TEMPORAL
        if mode < .spatial || cachedRay != nil { beforeDenoisePreparation = nil }
        if mode < .spatial || (cachedRay != nil && cachedRay?.splitResolve == nil) {
            film.demoMesh?.denoiseEnabled = false
        }
        #endif
        guard let mesh = film.demoMesh, mode != .raster else {
            renderer.demoRayGlass = false
            #if BOO_FILM_FOG
            beforeFogPreparation = nil
            film.demoMesh?.fogEnabled = false
            #endif
            film.demoMesh?.heldEnabled = false
            film.demoMesh?.installDemoRays(nil)
            return
        }
        if let ray = cachedRay {
            if mode >= .spatial && ray.splitResolve == nil {
                renderer.demoRayMode = .path
                fault = .spatial
            } else if mode == .held && ray.splitResolve?.supportsHistory != true {
                renderer.demoRayMode = .spatial
                fault = .held
            }
            ray.highDiffusePath = renderer.demoRayMode >= .path
            ray.traceGlass = renderer.demoRayGlass
            ray.splitGuides = renderer.demoRayMode >= .spatial
            mesh.heldEnabled = renderer.demoRayMode == .held
            mesh.installDemoRays(ray)
            return
        }
        renderer.demoRayPreparing = true
        guard rayTask == nil else { return }
        let root = renderer.resourcesURL
        let device = renderer.pipeline.device
        rayTask = Task { [weak self] in
            let prepared = await Task.detached(priority: .userInitiated) {
                let ray = try mesh.makeDemoRays(
                    libraryURL: root.appendingPathComponent("ray-materials/boo-ray-materials.metallib"),
                    conversionURL: root.appendingPathComponent("ray-materials/conversion.json"))
                do {
                    try ray.enableSplitResolve(device: device, historyDirectory: root.appendingPathComponent("ray-history"),
                                               rasterCompanion: mesh.splitRasterCompanionSource())
                } catch { NSLog("Film spatial resolve unavailable: %@", String(describing: error)) }
                _ = try ray.atlas.diagnosticWait(timeout: 60)
                return ray
            }.result
            guard let self else { return }
            self.rayTask = nil
            let requested = self.renderer.demoRayMode
            guard requested != .raster else { return }
            switch prepared {
            case .success(let ray):
                self.cachedRay = ray
                #if BOO_FILM_FOG
                self.renderer.demoFogFailed = ray.fog == nil
                if ray.fog == nil { mesh.fogEnabled = false }
                if ray.fog == nil, let before = self.beforeFogPreparation {
                    self.renderer.demoRayGlass = before.glass
                    self.requestRays(before.mode)
                } else { self.requestRays(requested) }
                self.beforeFogPreparation = nil
                #else
                self.requestRays(requested)
                #endif
            case .failure(let error):
                self.requestRays(.raster)
                self.rayError = true
                NSLog("Film ray lighting unavailable: %@", String(describing: error))
            }
            self.changed()
        }
    }

    @objc func toggleComparison() {
        if comparing { endComparison(); return }
        resumeFilm = renderer.transportClock?.isPlaying == true
        if resumeFilm { renderer.togglePlayPause() }
        comparing = true
        renderer.comparingTextures = true
        runComparison(.neural)
        updateHost()
    }

    func runComparison(_ device: OrchidDevice) {
        guard comparing, !running else { return }
        orchidDevice = device
        running = true
        failed = false
        result = nil
        let resources = renderer.resourcesURL
        orchidTask = Task { [weak self] in
            do {
                let output = try await OrchidDecoder.run(resources: resources, device: device)
                guard !Task.isCancelled, let self else { return }
                self.result = output
                self.orchidDevice = output.device
                self.renderer.textureEvidence = String(format: "%@ %@ · %.2f ms · %.2f dB",
                                                       self.text("plan"), output.plan, output.milliseconds, output.psnr)
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.failed = true
                self.renderer.textureEvidence = nil
                NSLog("Glass Orchid unavailable: %@", String(describing: error))
            }
            self?.running = false
            self?.orchidTask = nil
        }
    }

    private func endComparison() {
        comparing = false
        renderer.comparingTextures = false
        orchidTask?.cancel()
        orchidTask = nil
        running = false
        result = nil
        if resumeFilm, let clock = renderer.transportClock, !clock.isPlaying, !clock.isAtEnd {
            renderer.togglePlayPause()
        }
        resumeFilm = false
        updateHost()
    }
}

// A sibling of the captions, above the MTKView. No HUD pixel is written to
// the graded canvas, the encode surface or a film reference capture.
struct DemoSurface: View {
    @ObservedObject var hud: TechnologyHUD
    @State private var zoom: CGFloat = 1
    private let jade = Color(red: 0.38, green: 0.95, blue: 0.79)
    private let rose = Color(red: 1, green: 0.54, blue: 0.72)
    private let ink = Color(red: 0.039, green: 0.047, blue: 0.094)

    var body: some View {
        GeometryReader { proxy in
            if hud.comparing {
                comparison(proxy.size)
            } else {
                let layout = DashboardLayout(in: proxy.size)
                Group {
                    switch hud.level {
                    case .full:
                        dashboard(layout)
                    case .compact: compact.frame(width: layout.width)
                    case .tab:
                        Button { hud.resize(.full) } label: {
                            Label("HUD", systemImage: "plus").font(.system(size: 12, weight: .bold))
                                .foregroundStyle(jade).padding(10)
                        }.accessibilityLabel(hud.text("expand"))
                    }
                }
                .background(Color(red: 0.01, green: 0.022, blue: 0.046).opacity(0.91))
                .overlay(Rectangle().strokeBorder(jade.opacity(0.68), lineWidth: 1))
                .padding(layout.margin)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: hud.onRight ? .topTrailing : .topLeading)
                if hud.level == .full {
                    transportBar(width: proxy.size.width)
                        .padding(.trailing, layout.margin).padding(.bottom, DashboardLayout.barInset(proxy.size.height))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .environment(\.layoutDirection, .leftToRight)
                }
            }
        }
        .tint(jade)
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .environment(\.colorScheme, .dark)
        .environment(\.layoutDirection, hud.strings.isRightToLeft ? .rightToLeft : .leftToRight)
    }

    private func icon(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium))
                .frame(width: 22, height: 24).contentShape(Rectangle())
        }
        .help(label).accessibilityLabel(label)
    }

    private var tools: some View {
        HStack(spacing: 2) {
            icon(hud.onRight ? "sidebar.left" : "sidebar.right", hud.text("dock")) { hud.onRight.toggle() }
            icon("arrow.up.left.and.arrow.down.right", hud.text("fullscreen"), hud.fullScreen)
            icon("minus", hud.text("collapse")) { hud.resize(hud.level == .full ? .compact : .tab) }
            icon("xmark", hud.strings.text("mac.menu.close", fallback: "Close"), hud.toggleHUD)
        }
    }

    private var compact: some View {
        VStack(spacing: 4) {
            HStack(spacing: 5) {
                icon("plus", hud.text("expand")) { hud.resize(.full) }
                Text(hud.deviceName).font(.system(size: 13, weight: .semibold))
                Spacer()
                tools
            }
            let mid = (DemoEffect.allCases.count + 1) / 2
            ForEach([0..<mid, mid..<DemoEffect.allCases.count], id: \.lowerBound) { group in
                HStack(spacing: 3) {
                    ForEach(hud.rows[group.clamped(to: hud.rows.indices)]) { row in
                        Button { hud.set(row.id, !row.enabled) } label: {
                            Text(row.id.short)
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .lineLimit(1).minimumScaleFactor(0.75)
                                .foregroundStyle(row.active ? jade : row.enabled ? Color.orange : .white.opacity(0.59))
                                .frame(maxWidth: .infinity).frame(height: 19)
                                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
                        }
                        .disabled(!row.available).help(row.title + " " + row.detail)
                        .accessibilityLabel(row.title + " " + row.detail)
                        .accessibilityAddTraits(row.enabled ? .isSelected : [])
                    }
                }
            }
            Button { hud.showFullHUD() } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(hud.sizeLine)
                    Text(hud.telemetry).foregroundStyle(jade)
                }.font(.system(size: 11, weight: .medium, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(.horizontal, 12).padding(.vertical, 8)
    }

    private let amber = Color(red: 1, green: 0.72, blue: 0.27)

    // One dashboard, in the same reading order as the Windows film. The
    // small-window fallback scrolls the same content without hiding a section.
    private func dashboard(_ layout: DashboardLayout) -> some View {
        let content = VStack(spacing: 0) {
            HStack(spacing: 7) {
                Text(hud.text("hardware").uppercased()).foregroundStyle(jade).tracking(0.8)
                Text(hud.deviceName).foregroundStyle(amber)
                Spacer(minLength: 3)
                tools
            }.frame(height: 27)
            engineRows(DashboardLayout.hardwareRows)
            HStack {
                Text(hud.text("effects").uppercased()).tracking(0.8)
                Spacer()
                Text(hud.telemetry)
            }.foregroundStyle(jade).frame(height: 20)
            engineRows(DashboardLayout.effectRows)
            Button(action: hud.toggleComparison) {
                HStack {
                    Text("⇧N").foregroundStyle(amber)
                    Text(hud.text("textures"))
                    Spacer()
                    Text(orchidDevices).foregroundStyle(jade)
                    Image(systemName: "chevron.forward")
                }
                .padding(.horizontal, 5).frame(height: 22)
                .background(jade.opacity(0.08))
                .overlay(Rectangle().strokeBorder(jade.opacity(0.5)))
            }
            HStack {
                Text(hud.text("stats").uppercased()).tracking(0.8).foregroundStyle(jade)
                Spacer()
                Text(hud.text("timing")).foregroundStyle(.white.opacity(0.65))
            }.frame(height: 19)
            if hud.statistics.count >= 13 {
                HStack(spacing: 3) {
                    Text(hud.text("quality")).foregroundStyle(amber)
                    Spacer(minLength: 1)
                    Text(hud.sizeLine)
                }.frame(height: 16)
                HStack(spacing: 3) {
                    ForEach([0] + TechnologyHUD.heights, id: \.self) { height in
                        let selected = (hud.limit ?? 0) == height
                        Button { hud.setLimit(height == 0 ? nil : height) } label: {
                            Text(height == 0 ? hud.text("auto") : String(height) + "p")
                                .frame(maxWidth: .infinity).frame(height: 19)
                                .foregroundStyle(selected ? amber : .white.opacity(0.8))
                                .background(selected ? amber.opacity(0.15) : .white.opacity(0.04))
                                .overlay(Rectangle().strokeBorder(selected ? amber : .white.opacity(0.22)))
                        }.accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }.frame(height: 23)
                ForEach([3, 5, 7, 8, 10, 12], id: \.self) { i in
                    HStack(spacing: 12) {
                        readout(hud.statistics[i])
                        if i == 12 {
                            readout((hud.text("audio"), hud.soundtrack))
                        } else {
                            readout(hud.statistics[i == 7 ? 2 : i + 1])
                        }
                    }.frame(height: 15)
                }
            }
            Button(action: hud.details) {
                HStack(spacing: 4) {
                    Text("MetalFX").foregroundStyle(jade)
                    Text(hud.text("caps")).foregroundStyle(.white.opacity(0.78))
                    Spacer(minLength: 1)
                    Text(hud.hardware.isEmpty ? hud.text("loading") : supportedOnly)
                        .foregroundStyle(.white.opacity(0.86)).layoutPriority(1)
                    Image(systemName: hud.strings.isRightToLeft ? "chevron.left" : "chevron.right")
                        .foregroundStyle(jade)
                }
                .frame(height: 18)
                .contentShape(Rectangle())
            }
            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
            .help(capabilityList)
            .accessibilityLabel(hud.text("info"))
            .accessibilityHint(capabilityList)
        }
        .padding(.horizontal, 8)
        .font(.system(size: 11.8, weight: .medium, design: .monospaced))
        .lineLimit(1).minimumScaleFactor(0.67)
        .frame(width: 360, height: layout.contentHeight)
        .scaleEffect(layout.scale)
        .frame(width: layout.panelSize.width, height: layout.contentHeight * layout.scale)
        return ViewThatFits(in: .vertical) {
            content.fixedSize()
            ScrollView { content }
        }.frame(width: layout.panelSize.width, height: layout.panelSize.height)
    }

    private var orchidDevices: String {
        let devices = hud.hardware.filter { $0.name.hasPrefix("Core ML") && $0.supported }
        return devices.isEmpty ? "Core ML" : devices.map {
            $0.name.hasSuffix("Neural Engine") ? "ANE" : String($0.name.split(separator: " ").last ?? "")
        }.joined(separator: " / ")
    }

    private var supportedOnly: String {
        let metalFX = hud.hardware.filter { $0.name.hasPrefix("MetalFX") }
        let pending = metalFX.filter { $0.supported && !$0.implemented }
        if pending.isEmpty { return "\(metalFX.filter(\.supported).count)/\(metalFX.count)" }
        return pending.map { $0.name.replacingOccurrences(of: "MetalFX · ", with: "")
            .replacingOccurrences(of: "Temporal denoising", with: "Denoise")
            .replacingOccurrences(of: "Frame interpolation", with: "Frame Gen") }.joined(separator: " · ")
    }

    private var capabilityList: String {
        hud.hardware.map { row in
            let status = !row.supported ? hud.unavailable : row.implemented ? hud.text("ready") : hud.text("unscheduled")
            return row.name + "  " + status
        }.joined(separator: "\n")
    }

    private func readout(_ pair: (String, String)) -> some View {
        HStack(spacing: 3) {
            Text(pair.0).foregroundStyle(.white.opacity(0.7))
            Spacer(minLength: 0)
            Text(pair.1).layoutPriority(1)
        }.frame(maxWidth: .infinity)
        .font(.system(size: 10.8, weight: .medium, design: .monospaced))
        .help(pair.0 + "  " + pair.1)
    }

    private func engineRows(_ effects: [DemoEffect]) -> some View {
        ForEach(effects) { effect in
            if let row = hud.rows.first(where: { $0.id == effect }) {
                let color = row.active ? jade : row.enabled ? amber : Color.white.opacity(0.62)
                let status = !row.available ? "N/A" : row.active ? hud.strings.text("hud.state_live", fallback: "LIVE")
                    : row.enabled ? hud.strings.text("hud.state_idle", fallback: "IDLE")
                    : hud.strings.text("hud.state_off", fallback: "OFF")
                HStack(spacing: 2) {
                    Button { hud.set(effect, !row.enabled) } label: {
                        HStack(spacing: 5) {
                            Text(row.title).frame(width: effect.comparison == nil ? 146 : 119, alignment: .leading)
                            Spacer(minLength: 1)
                            Text(row.detail == hud.active || row.detail == hud.text("idle") ? "" : row.detail)
                                .foregroundStyle(.white.opacity(0.8))
                            Text(status)
                                .foregroundStyle(color).frame(width: 63, height: min(15, DashboardLayout.rowHeight))
                                .background(color.opacity(0.09))
                                .overlay(Rectangle().strokeBorder(color.opacity(0.7), lineWidth: 0.7))
                        }
                        .padding(.horizontal, 4).frame(height: DashboardLayout.rowHeight)
                        .background(row.enabled ? jade.opacity(0.055) : .white.opacity(0.025))
                        .overlay(alignment: .bottom) { Rectangle().fill(jade.opacity(0.18)).frame(height: 0.5) }
                        .contentShape(Rectangle())
                    }
                    .disabled(!row.available)
                    .accessibilityRepresentation {
                        Toggle(row.title + " " + row.detail, isOn: Binding(get: { row.enabled }, set: { hud.set(effect, $0) }))
                    }
                    .help(row.title + "  " + status + "  " + row.detail)
                    if let id = effect.comparison, let split = hud.rows.first(where: { $0.id == id }) {
                        let tint = split.active ? jade : split.enabled ? amber : Color.white.opacity(0.7)
                        Button { hud.set(id, !split.enabled) } label: {
                            Text("A/B").foregroundStyle(tint).frame(width: 38, height: DashboardLayout.rowHeight)
                                .background(tint.opacity(split.enabled ? 0.2 : 0.05))
                                .overlay(Rectangle().strokeBorder(tint.opacity(0.65)))
                                .contentShape(Rectangle())
                        }
                        .disabled(!split.available)
                        .help(split.title)
                        .accessibilityLabel(split.title)
                        .accessibilityAddTraits(split.enabled ? .isSelected : [])
                    }
                }
            }
        }
    }

    // The scene card owns the lower left. Keep the film controls on the
    // right so they remain accessible even in the smallest player window.
    private func transportBar(width: CGFloat) -> some View {
        let tiny = width < 690
        return HStack(spacing: tiny ? 3 : 6) {
            if !tiny {
                Text(hud.soundtrack).font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(amber).lineLimit(1)
            }
            icon("backward.end", hud.strings.text("mac.menu.prev_act", fallback: "Previous act")) {
                hud.transport(#selector(TaipeiRenderer.previousAct(_:)))
            }
            icon(hud.playing ? "pause.fill" : "play.fill", hud.strings.text("mac.menu.play_pause", fallback: "Play / Pause")) {
                hud.transport(#selector(TaipeiRenderer.playOrPause(_:)))
            }.foregroundStyle(amber)
            icon("forward.end", hud.strings.text("mac.menu.next_act", fallback: "Next act")) {
                hud.transport(#selector(TaipeiRenderer.nextAct(_:)))
            }
            Divider().frame(height: 13)
            icon(hud.muted ? "speaker.slash" : "speaker.wave.2", hud.strings.text("mac.menu.toggle_mute", fallback: "Mute")) {
                hud.transport(#selector(TaipeiRenderer.toggleMute(_:)))
            }
            icon("music.note", hud.strings.text("mac.menu.next_track", fallback: "Next track")) {
                hud.transport(#selector(TaipeiRenderer.nextTrack(_:)))
            }
            if !tiny {
                Button(action: hud.reset) {
                    Label(hud.text("reset"), systemImage: "arrow.counterclockwise")
                        .font(.system(size: 11)).lineLimit(1).minimumScaleFactor(0.7)
                }
            } else { icon("arrow.counterclockwise", hud.text("reset"), hud.reset) }
            icon("info.circle", hud.text("info") + "  ⌘T", hud.details)
        }
        .foregroundStyle(jade)
        .padding(.horizontal, 7).frame(height: DashboardLayout.barHeight(width))
        .background(ink.opacity(0.94))
        .overlay(Rectangle().strokeBorder(jade.opacity(0.7)))
        .frame(maxWidth: width * 0.56, alignment: .trailing)
    }
    private func comparison(_ size: CGSize) -> some View {
        let small = size.height < 430
        let padding: CGFloat = small ? 10 : 25
        let side = floor(min((size.width - 4 * padding) / 3, size.height - (small ? 130 : 206)))
        return VStack(spacing: small ? 7 : 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    if !small {
                        Text("BOO SAH SAH   /   CORE ML").font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .tracking(1.2).foregroundStyle(jade)
                    }
                    Text(hud.text("textures")).font(.system(size: small ? 17 : 25, weight: .semibold))
                }
                Spacer()
                Button(action: hud.toggleComparison) {
                    Label(hud.text("back"), systemImage: "chevron.backward")
                        .padding(.horizontal, 10).frame(height: small ? 24 : 30)
                        .background(.white.opacity(0.09), in: Capsule())
                }
            }
            .padding(.bottom, small ? 0 : 3)
            if let output = hud.result {
                HStack(spacing: padding) {
                    tile(output.original, "reference", .white, side)
                    tile(output.decoded, "decoded", jade, side)
                    tile(output.errorMap, "error", rose, side)
                }
                .frame(maxHeight: .infinity)
                HStack(spacing: padding * 0.7) {
                    metric(hud.text("plan"), output.plan)
                    metric(hud.text("inference"), String(format: "%.2f ms", output.milliseconds))
                    metric("PSNR", String(format: "%.2f dB", output.psnr))
                    metric(hud.text("payload"), String(format: "%.2f×", OrchidDecoder.compressionRatio))
                }
                .font(.system(size: small ? 11 : 15, weight: .medium, design: .monospaced))
                .padding(.vertical, small ? 0 : 5)
            } else {
                VStack(spacing: 10) {
                    if hud.running { ProgressView().controlSize(.small) }
                    Text(hud.text(hud.failed ? "failed" : "working"))
                }.frame(maxHeight: .infinity)
            }
            HStack(spacing: 6) {
                ForEach(OrchidDevice.allCases, id: \.self) { device in
                    deviceButton(device, small: small)
                }
                Spacer(minLength: 5)
                Button {
                    zoom = zoom == 1 ? 2 : zoom == 2 ? 4 : 1
                } label: {
                    Label("\(Int(zoom))×", systemImage: "plus.magnifyingglass")
                }.padding(.trailing, 6)
                Button { hud.runComparison(hud.orchidDevice) } label: {
                    Label(hud.text("run"), systemImage: "arrow.clockwise")
                }
            }
            .disabled(hud.running)
        }
        .lineLimit(1).minimumScaleFactor(0.65)
        .font(.system(size: small ? 11 : 13, weight: .medium))
        .padding(padding)
        .frame(width: size.width, height: size.height)
        .background(LinearGradient(colors: [Color(red: 0.08, green: 0.12, blue: 0.18), ink, Color(red: 0.10, green: 0.055, blue: 0.13)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
    }

    private func deviceButton(_ device: OrchidDevice, small: Bool) -> some View {
        let title = device == .gpu ? device.rawValue : hud.text(device == .cpu ? "cpu" : "automatic")
        return Button { hud.runComparison(device) } label: {
            Text(small ? device.rawValue : title)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .foregroundStyle(device == hud.orchidDevice ? ink : .white)
                .background(device == hud.orchidDevice ? jade : .white.opacity(0.09), in: Capsule())
        }.help(title).accessibilityAddTraits(device == hud.orchidDevice ? .isSelected : [])
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.system(size: 11)).foregroundStyle(.white.opacity(0.7))
            Text(value)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func tile(_ image: CGImage, _ key: String, _ color: Color, _ side: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Image(decorative: image, scale: 1)
                .resizable().interpolation(zoom == 1 ? .high : .none)
                .frame(width: side, height: side).scaleEffect(zoom).clipped()
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(color.opacity(0.5)))
            HStack {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(hud.text(key)).foregroundStyle(color)
            }
        }.frame(width: side)
    }
}
