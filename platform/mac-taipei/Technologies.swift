import AppKit
import AVFoundation
import MetalFX

enum AppCredits {
    static let text = [
        "BOO SAH SAH. Film, soundtrack, code and procedural assets by Jeffrey A Brick.",
        "Taipei map data © OpenStreetMap contributors, available under the Open Database License (openstreetmap.org/copyright).",
        "Terrain: SRTM data courtesy of the U.S. Geological Survey, via Mapzen Terrain Tiles.",
        "Textures, plants and sky: Poly Haven (polyhaven.com), CC0 public domain: Jenelle van Heerden, Charlotte Baglioni, Amal Kumar, Rob Tuytel, Rico Cilliers, colormass, Sergej Majboroda, James Ray Cock, Greg Zaal, Jarod Guest.",
        "BOO SAH SAH is an independent production and is not affiliated with Taipei 101 or its architects, C.Y. Lee & Partners.",
    ].joined(separator: "\n\n")

    static func attributedText() -> NSAttributedString {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = 2
        return NSAttributedString(
            string: text,
            attributes: [
                .font: NSFont.systemFont(ofSize: 11),
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: paragraphStyle,
            ]
        )
    }
}

private final class FlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}

struct TechnologyLine {
    let technology: String
    let status: String
    let evidence: String
    let failed: Bool

    init(technology: String, status: String, evidence: String, failed: Bool = false) {
        self.technology = technology
        self.status = status
        self.evidence = evidence
        self.failed = failed
    }
}

/// What the running player is doing, captured without touching the GPU. The defaults describe the
/// command-line report, where no film is running.
struct TechnologySnapshot {
    var liveFilm = false
    var framesCompleted = 0
    var commandFailure: String?
    var filmPlaying = false
    var scorePlaying = false
    var muted = false
    var songSlot = 0
    var metalFXEnabled = true
    #if BOO_FILM_TEMPORAL
    var temporalEnabled = false
    var temporalSupported: Bool?
    var denoiseEnabled = false
    var denoiseSupported: Bool?
    var interpolationEnabled = false
    var interpolationSupported = false
    var interpolationHz = 0
    var interpolationActive = false
    var interpolationNative = 0
    var interpolationGenerated = 0

    // Both the dashboard and Command-T use the same presentation evidence.
    // A queued midpoint or a display refresh rate alone cannot light the row.
    var interpolationLive: Bool {
        interpolationEnabled && interpolationSupported && interpolationActive &&
            interpolationNative > 0 && interpolationGenerated > 0 && interpolationBlock == nil
    }

    var interpolationBlock: String? {
        if interpolationHz < 120 { return "≥120 Hz" }
        if rayMode != .raster || preparingRays { return "RT" }
        #if BOO_FILM_CODEC
        if hardwareCodec != nil { return "H.264" }
        #endif
        if !liveFilm || !filmPlaying || m1Slice { return "▶" }
        return nil
    }

    func interpolationDetail(_ strings: UiStringsCatalog) -> String {
        if interpolationLive { return "\(interpolationNative) + \(interpolationGenerated) FG" }
        if let block = interpolationBlock, interpolationEnabled {
            if block == "RT" || block == "H.264" {
                return block + " " + strings.text("hud.state_off", fallback: "OFF")
            }
            return block
        }
        return interpolationHz > 0 ? "\(interpolationHz) Hz" : "≥120 Hz"
    }
    #endif
    var m1Slice = false
    var signalHijack = false
    #if BOO_FILM_CLEAN
    var clean: FilmCleanFeed.Status?
    #endif
    #if BOO_FILM_CODEC
    var hardwareCodec: FilmCodec.Status?
    #endif
    #if BOO_FILM_DIRECTOR
    var director: FilmDirector.Status?
    #endif
    var tensorCaustics = false
    var demo: DemoFrame?
    var rayMode = DemoRayMode.raster
    var rayGlass = false
    #if BOO_FILM_FOG
    var fogEnabled = false
    var fogFailed = false
    #endif
    var preparingRays = false
    var textureEvidence: String?
    var particlesEnabled = true
    var bloomEnabled = true
    var gradeEnabled = true
    #if BOO_FILM_SHADING
    var shadingRequest = FilmNeuralSwitch()
    var cacheRequest = FilmNeuralSwitch()
    #endif
    var focusEnabled = true
    var audioResponse = true
    var reducedFlash = false
    var reducedMotion = false
    var live: LiveFilmState?
}

/// One line per technology. `runProbes` is only for the command-line report: the standalone Metal probes block
/// until the GPU answers, so the live panel never runs them and describes the running film instead.
func technologies(
    for pipeline: TaipeiPipeline,
    resourcesURL: URL,
    strings: UiStringsCatalog,
    snapshot: TechnologySnapshot,
    runProbes: Bool
) -> [TechnologyLine] {
    let activeStatus = strings.text("mac.tech.status_active", fallback: "Active")
    let windowsOnlyStatus = strings.text("mac.tech.status_windows_only", fallback: "Windows only")
    let probeFailedStatus = strings.text("mac.tech.status_probe_failed", fallback: "Probe failed")
    let supportedStatus = strings.text("mac.tech.status_supported", fallback: "Supported")
    let probeOnlyStatus = strings.text("mac.tech.status_probe_only", fallback: "Probe only")
    let unavailableStatus = strings.text("mac.tech.status_unavailable", fallback: "Unavailable")
    let disabledStatus = strings.text("mac.tech.status_disabled", fallback: "Disabled")

    func appleEquiv(_ key: String, fallback: String) -> String {
        let what = strings.text(key, fallback: fallback)
        return strings.format("mac.tech.status_apple_equiv", fallback: "Apple equivalent: {what}", ["what": what])
    }
    func fallbackStatus(_ key: String, fallback: String) -> String {
        let what = strings.text(key, fallback: fallback)
        return strings.format("mac.tech.status_fallback", fallback: "Fallback: {what}", ["what": what])
    }

    // Film rendering rows. In the live player they report the film's own frames; in the command-line report the
    // legacy standalone probe, which is not the film.
    enum RenderOutcome {
        case live(frames: Int)
        case waiting
        case legacySlice
        case probeOk
        case failed(String)
    }
    let render: RenderOutcome
    if snapshot.liveFilm {
        if let failure = snapshot.commandFailure {
            render = .failed(failure)
        } else if snapshot.m1Slice {
            render = .legacySlice
        } else if snapshot.framesCompleted > 0 {
            render = .live(frames: snapshot.framesCompleted)
        } else {
            render = .waiting
        }
    } else if runProbes {
        do {
            try pipeline.probeRenderGraph()
            render = .probeOk
        } catch {
            render = .failed(String(describing: error))
        }
    } else {
        render = .waiting
    }
    func renderLine(rowKey: String, rowFallback: String, evidenceKey: String, evidenceFallback: String,
                    liveStatus: String) -> TechnologyLine {
        let name = strings.text(rowKey, fallback: rowFallback)
        let detail = strings.text(evidenceKey, fallback: evidenceFallback)
        switch render {
        case .live(let frames):
            return TechnologyLine(technology: name, status: liveStatus, evidence: strings.format(
                "mac.tech.ev.render_live", fallback: "Live film: {n} Metal raster frames completed on the GPU",
                ["n": String(frames)]) + " · " + detail)
        case .waiting:
            return TechnologyLine(technology: name, status: supportedStatus, evidence: strings.text(
                "mac.tech.ev.render_waiting", fallback: "Waiting for the first film frame"))
        case .legacySlice:
            return TechnologyLine(technology: name, status: fallbackStatus("mac.tech.equiv_m1_slice", fallback: "Legacy M1 slice"),
                                  evidence: strings.text("mac.tech.ev.render_m1",
                                                         fallback: "Legacy 60 s M1 slice renderer is drawing, not the full film"))
        case .probeOk:
            return TechnologyLine(technology: name, status: probeOnlyStatus, evidence: strings.text(
                "mac.tech.ev.render_probe",
                fallback: "Standalone Metal frame completed on the GPU (legacy probe, not the live film)") + " · " + detail)
        case .failed(let message):
            return TechnologyLine(technology: name, status: probeFailedStatus, evidence: message, failed: true)
        }
    }

    let d3d12Line = renderLine(
        rowKey: "mac.tech.row.d3d12", rowFallback: "Direct3D 12 renderer",
        evidenceKey: "mac.tech.ev.d3d12", evidenceFallback: "Metal raster frame completed on GPU",
        liveStatus: appleEquiv("mac.tech.equiv_metal_raster", fallback: "Metal rasterization"))
    func filmSwitch(_ key: String, _ enabled: Bool, _ active: Bool, _ detail: String) -> TechnologyLine {
        let status = !enabled ? disabledStatus : active ? activeStatus : strings.text("mac.demo.idle", fallback: "Idle")
        return TechnologyLine(technology: strings.text("mac.demo." + key, fallback: key), status: status, evidence: detail)
    }
    var bloomLine = renderLine(
        rowKey: "mac.tech.row.hdr_bloom", rowFallback: "HDR bloom",
        evidenceKey: "mac.tech.ev.hdr_bloom", evidenceFallback: "Six-level downsample and additive upsample on Metal",
        liveStatus: activeStatus)
    if !snapshot.bloomEnabled {
        bloomLine = TechnologyLine(technology: bloomLine.technology, status: disabledStatus, evidence: "HUD · H")
    }
    var compositingLine = renderLine(
        rowKey: "mac.tech.row.compositing", rowFallback: "Film compositing",
        evidenceKey: "mac.tech.ev.compositing", evidenceFallback: "Sanctuary grade, halation, grain, and orbital cutaway",
        liveStatus: activeStatus)
    if !snapshot.gradeEnabled || !snapshot.bloomEnabled || !snapshot.focusEnabled {
        compositingLine = TechnologyLine(technology: compositingLine.technology,
                                        status: snapshot.demo == nil ? supportedStatus : activeStatus,
                                        evidence: "Metal · PSCompositeCanvas")
    }

    let familyScoreURL = resourcesURL.appendingPathComponent(FilmEdition.family.scoreFileName)
    let midnightScoreURL = resourcesURL.appendingPathComponent(FilmEdition.midnight.scoreFileName)
    let familyExists = FileManager.default.fileExists(atPath: familyScoreURL.path)
    let midnightExists = FileManager.default.fileExists(atPath: midnightScoreURL.path)
    let audioReady = familyExists && midnightExists
    let missingScores = [
        familyExists ? nil : FilmEdition.family.scoreFileName,
        midnightExists ? nil : FilmEdition.midnight.scoreFileName,
    ].compactMap { $0 }
    let audioName = strings.text("mac.tech.row.audio_clock", fallback: "48 kHz procedural audio clock")
    let audioLine: TechnologyLine
    if !audioReady {
        audioLine = TechnologyLine(technology: audioName, status: probeFailedStatus,
                                   evidence: "Missing bundled \(missingScores.joined(separator: ", "))", failed: true)
    } else if snapshot.liveFilm && snapshot.filmPlaying && snapshot.scorePlaying {
        audioLine = TechnologyLine(
            technology: audioName, status: activeStatus,
            evidence: snapshot.muted
                ? strings.text("mac.tech.ev.audio_muted", fallback: "Score clock is running; output is muted")
                : strings.text("mac.tech.ev.audio_clock", fallback: "Original stereo score drives the 360 s CoreAudio timeline"))
    } else {
        audioLine = TechnologyLine(
            technology: audioName, status: supportedStatus,
            evidence: strings.text("mac.tech.ev.audio_idle", fallback: "Bundled film scores are present; nothing is playing"))
    }

    let dxrName = strings.text("mac.tech.row.dxr", fallback: "DXR ray tracing")
    let dxrLine: TechnologyLine
    if snapshot.rayMode != .raster {
        let used = snapshot.demo?.rays == true
        let pending = strings.text("mac.demo.loading", fallback: "Preparing…")
        dxrLine = TechnologyLine(technology: dxrName,
            status: used ? activeStatus : snapshot.preparingRays ? pending : fallbackStatus("mac.tech.equiv_metal_raster", fallback: "Metal raster"),
            evidence: used ? "Metal RT · TLAS · \(snapshot.demo?.batches ?? 0) PSRay" : "Metal raster")
    } else if pipeline.device.supportsRaytracing {
        if runProbes && !snapshot.liveFilm {
            do {
                let distance = try pipeline.probeRayTracing()
                dxrLine = TechnologyLine(
                    technology: dxrName,
                    status: probeOnlyStatus,
                    evidence: strings.format(
                        "mac.tech.ev.dxr_with_probe",
                        fallback: "Film uses Metal raster fallback (standalone Metal RT probe hit at {d} u)",
                        ["d": String(format: "%.2f", distance)]
                    )
                )
            } catch {
                dxrLine = TechnologyLine(technology: dxrName, status: probeFailedStatus,
                                         evidence: String(describing: error), failed: true)
            }
        } else {
            dxrLine = TechnologyLine(
                technology: dxrName, status: supportedStatus,
                evidence: strings.text(
                    "mac.tech.ev.dxr_live",
                    fallback: "Film uses Metal raster fallback (hardware RT is available; the standalone probe runs with --technologies)"))
        }
    } else {
        dxrLine = TechnologyLine(
            technology: dxrName,
            status: fallbackStatus("mac.tech.equiv_metal_raster", fallback: "Metal raster"),
            evidence: strings.text("mac.tech.ev.dxr_no_probe", fallback: "Film uses Metal raster fallback (no hardware RT on this GPU)")
        )
    }

    let rayBundle = FileManager.default.fileExists(atPath: resourcesURL.appendingPathComponent("ray-materials/boo-ray-materials.metallib").path)
    let pathTracingLine = rayBundle ? filmSwitch("path", snapshot.rayMode >= .path, snapshot.demo?.paths == true,
        "Metal RT · 4× diffuse · NRD " + windowsOnlyStatus) : TechnologyLine(
        technology: strings.text("mac.tech.row.path_tracing", fallback: "Path tracing & NRD denoising"),
        status: windowsOnlyStatus,
        evidence: strings.text("mac.tech.ev.path_tracing", fallback: "Windows DXR path tracer and NVIDIA NRD denoiser")
    )

    // Report the route recorded by the completed film command, including
    // scaler rejection on hardware that supports MetalFX in general.
    let supportsMetalFXSpatial = MTLFXSpatialScalerDescriptor.supportsDevice(pipeline.device)
    let dlssName = strings.text("mac.tech.row.dlss", fallback: "DLSS Super Resolution")
    func sizes(_ live: LiveFilmState) -> [String: String] {
        ["in": String(live.internalHeight), "out": String(live.outputHeight)]
    }
    let dlssLine: TechnologyLine
    if !supportsMetalFXSpatial {
        var evidence = strings.text("mac.tech.ev.dlss_unsupported", fallback: "NVIDIA NGX DLSS / Ray Reconstruction (MetalFX unavailable on this GPU)")
        if let live = snapshot.live, live.scaledWithoutMetalFX {
            evidence = strings.format("mac.tech.ev.metalfx_unavailable_scaled",
                                      fallback: "MetalFX unavailable; {in}p internal image scaled to {out}p with Catmull-Rom", sizes(live))
        }
        dlssLine = TechnologyLine(technology: dlssName, status: unavailableStatus, evidence: evidence)
    } else if !snapshot.metalFXEnabled {
        let evidence: String
        if let live = snapshot.live {
            evidence = live.scaledWithoutMetalFX
                ? strings.format("mac.tech.ev.metalfx_disabled_scaled",
                                 fallback: "MetalFX is off; {in}p internal image scaled to {out}p with Catmull-Rom", sizes(live))
                : strings.format("mac.tech.ev.metalfx_disabled", fallback: "MetalFX is off; rendering natively at {out}p", sizes(live))
        } else if snapshot.liveFilm {
            evidence = strings.text("mac.tech.ev.render_waiting", fallback: "Waiting for the first film frame")
        } else {
            evidence = strings.text("mac.tech.ev.metalfx_disabled_cli", fallback: "MetalFX spatial scaling turned off (--no-metalfx)")
        }
        dlssLine = TechnologyLine(technology: dlssName, status: disabledStatus, evidence: evidence)
    } else if let live = snapshot.live, snapshot.liveFilm, !snapshot.m1Slice {
        if live.scaledWithMetalFX {
            let spatialRoute = appleEquiv("mac.tech.equiv_metalfx_spatial", fallback: "MetalFX spatial upscaling")
            #if BOO_FILM_TEMPORAL
            let route = snapshot.demo?.temporal == true
                ? appleEquiv("mac.demo.temporal", fallback: "Temporal MetalFX") : spatialRoute
            #else
            let route = spatialRoute
            #endif
            dlssLine = TechnologyLine(
                technology: dlssName,
                status: route,
                evidence: strings.format("mac.tech.ev.metalfx_scaled", fallback: "Rendering {in}p, scaled to {out}p by MetalFX", sizes(live)))
        } else if live.scaledWithoutMetalFX {
            dlssLine = TechnologyLine(
                technology: dlssName,
                status: strings.format("mac.tech.status_fallback", fallback: "Fallback · {what}", ["what": "Catmull-Rom"]),
                evidence: strings.format("mac.tech.ev.metalfx_unavailable_scaled",
                                         fallback: "Catmull-Rom scaled the {in}p image to {out}p", sizes(live)))
        } else {
            dlssLine = TechnologyLine(
                technology: dlssName, status: supportedStatus,
                evidence: strings.format("mac.tech.ev.metalfx_native", fallback: "Rendering natively at {out}p; no scaling needed at this size", sizes(live)))
        }
    } else if snapshot.liveFilm && !snapshot.m1Slice {
        dlssLine = TechnologyLine(technology: dlssName, status: supportedStatus,
                                  evidence: strings.text("mac.tech.ev.render_waiting", fallback: "Waiting for the first film frame"))
    } else {
        dlssLine = TechnologyLine(
            technology: dlssName, status: supportedStatus,
            evidence: strings.text("mac.tech.ev.dlss_metalfx", fallback: "1080p/900p to 1440p spatial scaling for 60 Hz budget (DLSS RR is Windows only)"))
    }

    #if BOO_FILM_TEMPORAL
    let temporalLine: TechnologyLine = {
        let title = strings.text("mac.demo.temporal", fallback: "Temporal MetalFX")
        let supported = snapshot.temporalSupported ?? MTLFXTemporalScalerDescriptor.supportsDevice(pipeline.device)
        guard supportsMetalFXSpatial && supported else {
            return TechnologyLine(technology: title, status: unavailableStatus, evidence: "MTLFXTemporalScaler")
        }
        guard snapshot.liveFilm && !snapshot.m1Slice else {
            return TechnologyLine(technology: title, status: supportedStatus, evidence: "MTLFXTemporalScaler")
        }
        guard snapshot.temporalEnabled && snapshot.metalFXEnabled else {
            return TechnologyLine(technology: title, status: disabledStatus, evidence: "MTLFXTemporalScaler")
        }
        let idle = strings.text("mac.demo.idle", fallback: "Idle")
        guard let live = snapshot.live, let frame = snapshot.demo else {
            return TechnologyLine(technology: title, status: idle,
                                  evidence: strings.text("mac.tech.ev.render_waiting", fallback: "Waiting for the first film frame"))
        }
        if frame.temporal {
            return TechnologyLine(technology: title, status: activeStatus,
                                  evidence: "MTLFXTemporalScaler · \(live.internalHeight)p → \(live.outputHeight)p")
        }
        if live.scaledWithMetalFX {
            return TechnologyLine(technology: title, status: fallbackStatus("mac.demo.spatialFX", fallback: "Spatial MetalFX"),
                                  evidence: dlssLine.evidence)
        }
        if live.scaledWithoutMetalFX {
            return TechnologyLine(technology: title,
                                  status: strings.format("mac.tech.status_fallback", fallback: "Fallback · {what}", ["what": "Catmull-Rom"]),
                                  evidence: dlssLine.evidence)
        }
        return TechnologyLine(technology: title, status: idle, evidence: dlssLine.evidence)
    }()
    let denoiseLine: TechnologyLine = {
        let title = strings.text("mac.demo.denoise", fallback: "MetalFX ray denoising")
        let route = "MTLFXTemporalDenoisedScaler · HDR 1:1"
        guard snapshot.denoiseSupported ?? FilmDenoise.supported(pipeline.device, resourcesURL) else {
            return TechnologyLine(technology: title, status: unavailableStatus, evidence: route)
        }
        guard snapshot.liveFilm && !snapshot.m1Slice else {
            return TechnologyLine(technology: title, status: supportedStatus, evidence: route)
        }
        guard snapshot.denoiseEnabled else {
            return TechnologyLine(technology: title, status: disabledStatus, evidence: route)
        }
        let idle = strings.text("mac.demo.idle", fallback: "Idle")
        if snapshot.preparingRays {
            return TechnologyLine(technology: title, status: idle,
                                  evidence: strings.text("mac.demo.loading", fallback: "Loading"))
        }
        guard let frame = snapshot.demo else {
            return TechnologyLine(technology: title, status: idle,
                                  evidence: strings.text("mac.tech.ev.render_waiting", fallback: "Waiting for the first film frame"))
        }
        if frame.paths, let result = frame.denoise, result.active {
            return TechnologyLine(technology: title, status: activeStatus,
                                  evidence: "MetalFX · HDR 1:1 · Δ \(result.changed)/\(result.eligible) px" + (result.reset ? " · ↺" : ""))
        }
        if frame.historySamples > 0 {
            let held = strings.text("mac.demo.held", fallback: "Refine on pause")
            return TechnologyLine(technology: title, status: idle, evidence: "\(held) · \(frame.historySamples) SPP")
        }
        if frame.spatial {
            return TechnologyLine(technology: title, status: fallbackStatus("mac.demo.spatial", fallback: "Spatial resolve"),
                                  evidence: "Metal · 16×")
        }
        if frame.paths {
            return TechnologyLine(technology: title, status: fallbackStatus("mac.demo.path", fallback: "Path tracing"),
                                  evidence: "Metal RT · 4×")
        }
        return TechnologyLine(technology: title, status: idle, evidence: dxrLine.evidence)
    }()
    let interpolationLine: TechnologyLine = {
        let title = strings.text("mac.demo.interpolation", fallback: "MetalFX frame interpolation")
        let route = "MTLFXFrameInterpolator"
        let supported = snapshot.liveFilm ? snapshot.interpolationSupported :
            FilmInterpolation.supported(pipeline.device, resourcesURL)
        guard supported else {
            return TechnologyLine(technology: title, status: unavailableStatus, evidence: route)
        }
        guard snapshot.liveFilm && !snapshot.m1Slice else {
            return TechnologyLine(technology: title, status: supportedStatus, evidence: route + " · ≥120 Hz")
        }
        let hz = snapshot.interpolationHz
        let display = hz > 0 ? " · \(hz) Hz" : ""
        if snapshot.interpolationLive {
            let counts = strings.format("mac.demo.interpolationShown",
                fallback: "Presented {n} native + {g} generated",
                ["n": String(snapshot.interpolationNative), "g": String(snapshot.interpolationGenerated)])
            return TechnologyLine(technology: title, status: activeStatus, evidence: counts + display)
        }
        let status = snapshot.interpolationEnabled ? strings.text("mac.demo.idle", fallback: "Idle") : disabledStatus
        let detail = snapshot.interpolationEnabled && snapshot.interpolationBlock != nil
            ? " · " + snapshot.interpolationDetail(strings) : ""
        return TechnologyLine(technology: title, status: status, evidence: route + display + detail)
    }()
    #endif

    let frameGenLine = TechnologyLine(
        technology: strings.text("mac.tech.row.frame_gen", fallback: "Streamline frame generation"),
        status: windowsOnlyStatus,
        evidence: strings.text("mac.tech.ev.frame_gen", fallback: "NVIDIA Streamline DLSS-G")
    )

    let reflexLine = TechnologyLine(
        technology: strings.text("mac.tech.row.reflex", fallback: "NVIDIA Reflex"),
        status: windowsOnlyStatus,
        evidence: strings.text("mac.tech.ev.reflex", fallback: "NVIDIA Reflex Low Latency SDK")
    )

    let causticsName = strings.text("mac.tech.row.tensor_caustics", fallback: "Tensor Core neural caustics")
    let causticsLine: TechnologyLine
    if snapshot.liveFilm {
        if snapshot.tensorCaustics {
            causticsLine = TechnologyLine(
                technology: causticsName,
                status: snapshot.framesCompleted > 0
                    ? appleEquiv("mac.tech.equiv_metal4_tensors", fallback: "Metal 4 tensors") : supportedStatus,
                evidence: strings.format("mac.tech.ev.siren_live", fallback: "{n}-layer SIREN field evaluated in the live film pass",
                                         ["n": String(TaipeiSirenLayers)]))
        } else {
            causticsLine = TechnologyLine(
                technology: causticsName,
                status: fallbackStatus("mac.tech.equiv_scalar_compute", fallback: "Scalar Metal compute"),
                evidence: strings.text("mac.tech.ev.siren_scalar", fallback: "Scalar Metal compute caustic fallback"))
        }
    } else if pipeline.usesNeuralCaustics {
        if runProbes {
            do {
                let maxError = try pipeline.probeNeuralCaustics()
                causticsLine = TechnologyLine(
                    technology: causticsName,
                    status: probeOnlyStatus,
                    evidence: strings.format(
                        "mac.tech.ev.siren_tensor",
                        fallback: "{n}-layer SIREN field, CPU reference error <= {err}",
                        ["n": String(TaipeiSirenLayers), "err": String(format: "%.4f", maxError)]
                    )
                )
            } catch {
                causticsLine = TechnologyLine(technology: causticsName, status: probeFailedStatus,
                                              evidence: String(describing: error), failed: true)
            }
        } else {
            causticsLine = TechnologyLine(
                technology: causticsName, status: supportedStatus,
                evidence: strings.text("mac.tech.ev.render_waiting", fallback: "Waiting for the first film frame"))
        }
    } else {
        causticsLine = TechnologyLine(
            technology: causticsName,
            status: fallbackStatus("mac.tech.equiv_scalar_compute", fallback: "Scalar Metal compute"),
            evidence: strings.text("mac.tech.ev.siren_scalar", fallback: "Scalar Metal compute caustic fallback")
        )
    }

    let filmMetallibReady = FileManager.default.fileExists(
        atPath: resourcesURL.appendingPathComponent("film.metallib").path
    )
    let particlesName = strings.text("mac.tech.row.cuda_particles", fallback: "CUDA particles")
    let particlesLine: TechnologyLine
    if !snapshot.particlesEnabled {
        particlesLine = TechnologyLine(technology: particlesName, status: disabledStatus, evidence: "HUD · H")
    } else if !filmMetallibReady {
        particlesLine = TechnologyLine(technology: particlesName, status: probeFailedStatus,
                                       evidence: "Missing bundled film.metallib", failed: true)
    } else if snapshot.liveFilm, let live = snapshot.live, snapshot.framesCompleted > 0, !snapshot.m1Slice {
        if live.rotorWash {
            particlesLine = TechnologyLine(
                technology: particlesName,
                status: appleEquiv("mac.tech.equiv_hlsl_particles", fallback: "HLSL particle substitute"),
                evidence: strings.text("mac.tech.ev.particles_rotor",
                                       fallback: "Rotor-wash particles drawn this frame"))
        } else if live.particlesDrawn {
            particlesLine = TechnologyLine(
                technology: particlesName,
                status: appleEquiv("mac.tech.equiv_hlsl_particles", fallback: "HLSL particle substitute"),
                evidence: strings.text("mac.tech.ev.cuda_particles", fallback: "8,192 Metal compute particles cross-compiled from HLSL"))
        } else {
            particlesLine = TechnologyLine(
                technology: particlesName, status: supportedStatus,
                evidence: strings.text("mac.tech.ev.particles_idle", fallback: "No normal particles are drawn in this shot"))
        }
    } else {
        particlesLine = TechnologyLine(
            technology: particlesName, status: supportedStatus,
            evidence: strings.text("mac.tech.ev.cuda_particles", fallback: "8,192 Metal compute particles cross-compiled from HLSL"))
    }

    let physicsDir = resourcesURL.appendingPathComponent("assets/physics", isDirectory: true)
    let bakedTracks = ["parcel_winch", "iris_mechanism", "taipei_damper", "canopy_cloth", "wind_banner"]
    let allBakedPresent = bakedTracks.allSatisfy {
        FileManager.default.fileExists(atPath: physicsDir.appendingPathComponent("\($0).bphys").path)
    }
    let physxLine = TechnologyLine(
        technology: strings.text("mac.tech.row.physx_flow", fallback: "CUDA PhysX & NvFlow"),
        status: allBakedPresent
            ? appleEquiv("mac.tech.equiv_baked_physics", fallback: "Baked physics (.bphys)")
            : probeFailedStatus,
        evidence: allBakedPresent
            ? strings.text("mac.tech.ev.physx_flow", fallback: "5 pre-baked .bphys tracks; live PhysX GPU and NvFlow are Windows only")
            : "Missing bundled .bphys tracks",
        failed: !allBakedPresent
    )

    let npuLine: TechnologyLine = {
        #if BOO_FILM_DIRECTOR
        if let director = snapshot.director {
            if director == .active {
                return TechnologyLine(technology: "Madame N · Core ML", status: activeStatus,
                                      evidence: "16 → 64 → 32 → 10 · Core ML → Metal")
            }
            return TechnologyLine(technology: "Madame N · Core ML",
                status: fallbackStatus("mac.tech.equiv_scripted_director", fallback: "ScriptedDirector"),
                evidence: director == .unavailable ? "Core ML · " + unavailableStatus : "ScriptedDirector → Metal")
        }
        #endif
        #if BOO_FILM_DIRECTOR
        return TechnologyLine(technology: "Madame N · Core ML", status: disabledStatus, evidence: "ScriptedDirector → Metal · HUD")
        #else
        return TechnologyLine(
            technology: strings.text("mac.tech.row.openvino_npu", fallback: "OpenVINO NPU director"),
            status: appleEquiv("mac.tech.equiv_scripted_director", fallback: "ScriptedDirector"),
            evidence: strings.text("mac.tech.ev.openvino_npu", fallback: "Deterministic CPU stage director (OpenVINO NPU is Windows only)")
        )
        #endif
    }()

    let codecLine: TechnologyLine = {
        #if BOO_FILM_CODEC
        if let state = snapshot.hardwareCodec, filmMetallibReady {
            let name = "Signal Hijack · H.264"
            switch state {
            case .hardware:
                return TechnologyLine(technology: name, status: activeStatus,
                                      evidence: "VideoToolbox · HW encode → HW decode → Metal · 1280×720")
            case .idle:
                return TechnologyLine(technology: name, status: disabledStatus,
                                      evidence: "V / HUD · 245–275 s")
            case .fallback, .unavailable:
                return TechnologyLine(technology: name,
                    status: fallbackStatus("mac.tech.equiv_shader_codec", fallback: "Shader codec substitute"),
                    evidence: "VideoToolbox · " + (state == .unavailable ? unavailableStatus : disabledStatus))
            }
        }
        #endif
        #if BOO_FILM_CODEC
        return TechnologyLine(technology: "Signal Hijack · H.264", status: disabledStatus,
                              evidence: "VideoToolbox · HUD / V · Shader")
        #else
        return TechnologyLine(
            technology: strings.text("mac.tech.row.nvenc_codec", fallback: "NVENC / H.264 codec & webcam"),
            status: filmMetallibReady
                ? appleEquiv("mac.tech.equiv_shader_codec", fallback: "Shader codec substitute")
                : probeFailedStatus,
            evidence: filmMetallibReady
                ? strings.text("mac.tech.ev.nvenc_codec", fallback: "Signal Hijack shader pass (HW H.264 round-trip and webcam are Windows only)")
                : "Missing bundled film.metallib",
            failed: !filmMetallibReady
        )
        #endif
    }()

    #if BOO_FILM_FOG
    let froxelLine: TechnologyLine = {
        let name = strings.text("mac.tech.row.froxel_fog", fallback: "Froxel volumetric fog")
        let analytic = strings.text("mac.demo.analyticFog", fallback: "Analytic fog")
        guard !snapshot.fogFailed && FilmFog.supported(pipeline.device, resourcesURL) else {
            return TechnologyLine(technology: name, status: unavailableStatus, evidence: analytic)
        }
        guard snapshot.fogEnabled else {
            return TechnologyLine(technology: name, status: disabledStatus, evidence: analytic)
        }
        if let fog = snapshot.demo?.fog {
            return TechnologyLine(technology: name, status: activeStatus,
                                  evidence: "Metal · \(FilmFog.grid) · RT \(fog.queries) · HG + Draine")
        }
        if snapshot.demo?.fogFallback == true && !snapshot.preparingRays {
            return TechnologyLine(technology: name, status: fallbackStatus("mac.demo.analyticFog", fallback: analytic),
                                  evidence: "Metal · \(analytic)")
        }
        return TechnologyLine(technology: name, status: strings.text("mac.demo.idle", fallback: "Idle"),
                              evidence: snapshot.preparingRays ? strings.text("mac.demo.loading", fallback: "Loading") : analytic)
    }()
    #else
    let froxelLine = TechnologyLine(
        technology: strings.text("mac.tech.row.froxel_fog", fallback: "Froxel volumetric fog"),
        status: windowsOnlyStatus,
        evidence: strings.text("mac.tech.ev.froxel_fog", fallback: "D3D12 3D compute fog grid (Mac uses analytic shader fog)")
    )
    #endif

    let spoutLine = TechnologyLine(
        technology: strings.text("mac.tech.row.spout2", fallback: "Spout2 clean texture sharing"),
        status: windowsOnlyStatus,
        evidence: strings.text("mac.tech.ev.spout2", fallback: "Windows D3D12/D3D11 VJ texture sharing (no Syphon on Mac)")
    )

    let msixLine = TechnologyLine(
        technology: strings.text("mac.tech.row.msix_tools", fallback: "MSIX / Store & Windows tools"),
        status: windowsOnlyStatus,
        evidence: strings.text("mac.tech.ev.msix_tools", fallback: "Native macOS .app player (no Explore, benchmark UI, or MSIX)")
    )

    var result = [
        d3d12Line,
        bloomLine,
        compositingLine,
        audioLine,
        dxrLine,
        pathTracingLine,
        dlssLine,
    ]
    #if BOO_FILM_TEMPORAL
    result.append(temporalLine)
    result.append(denoiseLine)
    result.append(interpolationLine)
    #endif
    result += [
        frameGenLine,
        reflexLine,
        causticsLine,
        particlesLine,
        physxLine,
        npuLine,
        codecLine,
        froxelLine,
        spoutLine,
        msixLine,
    ]
    #if BOO_FILM_CLEAN
    let receiver = strings.text("mac.demo.receiver", fallback: "Bundled receiver")
    let clean = snapshot.clean
    let status = clean?.failure != nil ? unavailableStatus : clean == nil ? disabledStatus
        : clean?.active == true ? activeStatus : strings.text("mac.demo.idle", fallback: "Idle")
    var evidence = "\(receiver) · IOSurface · RGB10A2"
    if let clean {
        if let reason = clean.failure { evidence += " · \(reason)" }
        else if clean.width > 0 { evidence += " · \(clean.width)×\(clean.height) · \(clean.received) ACK" }
    }
    result.append(TechnologyLine(technology: strings.text("mac.demo.clean", fallback: "Clean output") + " · XPC",
                                 status: status, evidence: evidence, failed: clean?.failure != nil))
    #endif
    let textureReady = ["OrchidDecoder.mlmodelc", "neural_networks.bin"].allSatisfy {
        FileManager.default.fileExists(atPath: resourcesURL.appendingPathComponent($0).path)
    }
    result.append(TechnologyLine(technology: strings.text("mac.demo.textures", fallback: "Neural textures"),
        status: !textureReady ? unavailableStatus : snapshot.textureEvidence != nil ? probeOnlyStatus : supportedStatus,
        evidence: "⇧N · Core ML · 512²" + (snapshot.textureEvidence.map { " · " + $0 } ?? "")))
    #if BOO_FILM_SHADING
    let shading = snapshot.demo?.shading
    let requested = snapshot.shadingRequest.requested
    let failed = snapshot.demo?.shadingFailed == true
    let gradeStatus = !requested ? disabledStatus : failed ? unavailableStatus :
        shading != nil ? activeStatus : strings.text("mac.demo.idle", fallback: "Idle")
    var gradeEvidence = "16→32→32→3 · HDR"
    if let shading, requested {
        gradeEvidence += " · \(shading.route) · PSNR \(shading.quality)"
        if shading.split { gradeEvidence += " · A/B" }
    }
    result.append(TechnologyLine(technology: strings.text("mac.demo.shading", fallback: "Neural shading"),
                                 status: gradeStatus, evidence: gradeEvidence, failed: failed))
    let cache = snapshot.demo?.cache
    let cacheFailed = snapshot.demo?.cacheFailed == true
    let cacheStatus = !snapshot.cacheRequest.requested ? disabledStatus : cacheFailed ? unavailableStatus :
        cache != nil ? activeStatus : strings.text("mac.demo.idle", fallback: "Idle")
    var cacheEvidence = "9→32→32→3 · Adam FP32 · 16,384"
    if let cache, snapshot.cacheRequest.requested {
        cacheEvidence = "Adam #\(cache.step) · \(cache.route) · log RGB \(cache.quality)"
        if cache.split { cacheEvidence += " · A/B" }
    }
    result.append(TechnologyLine(technology: strings.text("mac.demo.cache", fallback: "Radiance cache"),
                                 status: cacheStatus, evidence: cacheEvidence, failed: cacheFailed))
    #endif
    if rayBundle {
        let panes = snapshot.demo?.glassBatches ?? 0
        let fallback = snapshot.rayGlass && (snapshot.demo?.rasterPanes ?? 0) > 0
        result.append(filmSwitch("glass", snapshot.rayGlass, panes > 0,
                                 fallback ? "Raster" : "Metal · \(panes) PSRay"))
        result.append(filmSwitch("spatial", snapshot.rayMode >= .spatial, snapshot.demo?.spatial == true, "Metal · 16×"))
        let samples = snapshot.demo?.historySamples ?? 0
        result.append(filmSwitch("held", snapshot.rayMode == .held, samples > 0 && !snapshot.filmPlaying,
                                 "Metal · RGBA32F · \(samples) SPP"))
    }
    if snapshot.liveFilm && !snapshot.m1Slice {
        result.append(filmSwitch("grade", snapshot.gradeEnabled, snapshot.demo != nil, "Metal · CDL / OkLab"))
        result.append(filmSwitch("focus", snapshot.focusEnabled, snapshot.demo?.focus == true, "Metal · Bokeh"))
        result.append(filmSwitch("reactive", snapshot.audioResponse, snapshot.demo?.audio == true, "Core Audio → Metal"))
        result.append(filmSwitch("hijack", snapshot.signalHijack, snapshot.demo != nil, "V · HUD"))
    }
    return result
}

final class TechnologyPanel: NSObject {
    private let pipeline: TaipeiPipeline
    private let resourcesURL: URL
    private let strings: UiStringsCatalog
    private let snapshot: () -> TechnologySnapshot
    private var panel: NSPanel?

    init(pipeline: TaipeiPipeline, resourcesURL: URL, strings: UiStringsCatalog, snapshot: @escaping () -> TechnologySnapshot) {
        self.pipeline = pipeline
        self.resourcesURL = resourcesURL
        self.strings = strings
        self.snapshot = snapshot
    }

    /// Rebuilt on every show so the statuses describe the film as it is now. No GPU probes run here:
    /// the rows come from the player's counters and completed frames.
    @objc func show(_ sender: Any?) {
        let (scrollView, size) = makeContent()
        if let panel {
            panel.contentView = scrollView
            panel.makeKeyAndOrderFront(sender)
            return
        }
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
        panel.title = strings.text("mac.tech.title", fallback: "BOO SAH SAH Technologies")
        panel.minSize = NSSize(width: min(size.width, 560), height: 320)
        panel.contentView = scrollView
        panel.isReleasedWhenClosed = false
        panel.center()
        panel.makeKeyAndOrderFront(sender)
        self.panel = panel
    }

    private func makeContent() -> (NSScrollView, NSSize) {
        let headings = [
            strings.text("mac.tech.col_technology", fallback: "Technology"),
            strings.text("mac.tech.col_status", fallback: "Status"),
            strings.text("mac.tech.col_evidence", fallback: "Evidence"),
        ]
        let lines = technologies(for: pipeline, resourcesURL: resourcesURL, strings: strings,
                                 snapshot: snapshot(), runProbes: false)
        let rows = [headings.map { label($0, heading: true) }] + lines.map { line in
            let cells = [label(line.technology), label(line.status), label(line.evidence)]
            // One spoken line per technology: the first cell carries it, the other two stay silent.
            cells[0].setAccessibilityLabel("\(line.technology): \(line.status). \(line.evidence)")
            cells[1].setAccessibilityElement(false)
            cells[2].setAccessibilityElement(false)
            return cells
        }
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 8
        grid.columnSpacing = 22
        for index in 0..<grid.numberOfColumns { grid.column(at: index).xPlacement = .leading }
        if strings.isRightToLeft {
            grid.userInterfaceLayoutDirection = .rightToLeft
        }
        let gridSize = grid.fittingSize
        let contentWidth = ceil(max(gridSize.width, 520))

        let separator = NSBox()
        separator.boxType = .separator

        let creditsHeading = label("Credits", heading: true)
        creditsHeading.userInterfaceLayoutDirection = .leftToRight
        creditsHeading.alignment = .left

        let creditsBody = NSTextField(wrappingLabelWithString: AppCredits.text)
        creditsBody.font = .systemFont(ofSize: 12)
        creditsBody.textColor = .labelColor
        creditsBody.isEditable = false
        creditsBody.isSelectable = true
        creditsBody.lineBreakMode = .byWordWrapping
        creditsBody.usesSingleLineMode = false
        creditsBody.maximumNumberOfLines = 0
        creditsBody.preferredMaxLayoutWidth = contentWidth
        creditsBody.userInterfaceLayoutDirection = .leftToRight
        creditsBody.alignment = .left

        let documentView = FlippedDocumentView(frame: NSRect(x: 0, y: 0, width: contentWidth + 40, height: 800))
        if strings.isRightToLeft {
            documentView.userInterfaceLayoutDirection = .rightToLeft
        }
        for subview in [grid, separator, creditsHeading, creditsBody] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            documentView.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: documentView.leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(equalTo: documentView.trailingAnchor, constant: -20),
            grid.topAnchor.constraint(equalTo: documentView.topAnchor, constant: 18),

            separator.leadingAnchor.constraint(equalTo: documentView.leadingAnchor, constant: 20),
            separator.trailingAnchor.constraint(equalTo: documentView.trailingAnchor, constant: -20),
            separator.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 16),

            creditsHeading.leadingAnchor.constraint(equalTo: documentView.leadingAnchor, constant: 20),
            creditsHeading.trailingAnchor.constraint(equalTo: documentView.trailingAnchor, constant: -20),
            creditsHeading.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 14),

            creditsBody.leadingAnchor.constraint(equalTo: documentView.leadingAnchor, constant: 20),
            creditsBody.trailingAnchor.constraint(equalTo: documentView.trailingAnchor, constant: -20),
            creditsBody.topAnchor.constraint(equalTo: creditsHeading.bottomAnchor, constant: 8),
            creditsBody.bottomAnchor.constraint(equalTo: documentView.bottomAnchor, constant: -18),
        ])
        documentView.layoutSubtreeIfNeeded()
        let fittedHeight = ceil(documentView.fittingSize.height)
        let docWidth = ceil(max(contentWidth + 40, documentView.fittingSize.width))
        documentView.frame = NSRect(x: 0, y: 0, width: docWidth, height: fittedHeight)

        let maxPanelHeight = floor((NSScreen.main?.visibleFrame.height ?? 800) * 0.85)
        let panelHeight = min(fittedHeight, max(320, maxPanelHeight))

        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: docWidth, height: panelHeight))
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.documentView = documentView
        documentView.scroll(.zero)

        return (scrollView, NSSize(width: docWidth, height: panelHeight))
    }

    private func label(_ text: String, heading: Bool = false) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = heading ? .boldSystemFont(ofSize: 13) : .systemFont(ofSize: 13)
        return label
    }
}
