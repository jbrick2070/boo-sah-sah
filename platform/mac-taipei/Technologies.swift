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

func technologies(
    for pipeline: TaipeiPipeline,
    resourcesURL: URL,
    strings: UiStringsCatalog,
    audioPlaying: Bool
) -> [TechnologyLine] {
    let activeStatus = strings.text("mac.tech.status_active", fallback: "Active")
    let windowsOnlyStatus = strings.text("mac.tech.status_windows_only", fallback: "Windows only")
    let probeFailedStatus = strings.text("mac.tech.status_probe_failed", fallback: "Probe failed")

    func appleEquiv(_ key: String, fallback: String) -> String {
        let what = strings.text(key, fallback: fallback)
        return strings.format("mac.tech.status_apple_equiv", fallback: "Apple equivalent: {what}", ["what": what])
    }

    let frameError: String?
    do {
        try pipeline.probeRenderGraph()
        frameError = nil
    } catch {
        frameError = String(describing: error)
    }
    let renderOk = (frameError == nil)

    let d3d12Line = TechnologyLine(
        technology: strings.text("mac.tech.row.d3d12", fallback: "Direct3D 12 renderer"),
        status: renderOk ? appleEquiv("mac.tech.equiv_metal_raster", fallback: "Metal rasterization") : probeFailedStatus,
        evidence: frameError ?? strings.text("mac.tech.ev.d3d12", fallback: "Metal raster frame completed on GPU"),
        failed: !renderOk
    )

    let bloomLine = TechnologyLine(
        technology: strings.text("mac.tech.row.hdr_bloom", fallback: "HDR bloom"),
        status: renderOk ? activeStatus : probeFailedStatus,
        evidence: frameError ?? strings.text("mac.tech.ev.hdr_bloom", fallback: "Six-level downsample and additive upsample on Metal"),
        failed: !renderOk
    )

    let compositingLine = TechnologyLine(
        technology: strings.text("mac.tech.row.compositing", fallback: "Film compositing"),
        status: renderOk ? activeStatus : probeFailedStatus,
        evidence: frameError ?? strings.text("mac.tech.ev.compositing", fallback: "Sanctuary grade, halation, grain, and orbital cutaway"),
        failed: !renderOk
    )

    let familyScoreURL = resourcesURL.appendingPathComponent(FilmEdition.family.scoreFileName)
    let midnightScoreURL = resourcesURL.appendingPathComponent(FilmEdition.midnight.scoreFileName)
    let familyExists = FileManager.default.fileExists(atPath: familyScoreURL.path)
    let midnightExists = FileManager.default.fileExists(atPath: midnightScoreURL.path)
    let audioReady = familyExists && midnightExists
    let missingScores = [
        familyExists ? nil : FilmEdition.family.scoreFileName,
        midnightExists ? nil : FilmEdition.midnight.scoreFileName,
    ].compactMap { $0 }
    let audioLine = TechnologyLine(
        technology: strings.text("mac.tech.row.audio_clock", fallback: "48 kHz procedural audio clock"),
        status: audioReady ? activeStatus : probeFailedStatus,
        evidence: audioReady
            ? strings.text("mac.tech.ev.audio_clock", fallback: "Original stereo score drives the 360 s CoreAudio timeline")
            : "Missing bundled \(missingScores.joined(separator: ", "))",
        failed: !audioReady
    )

    let dxrLine: TechnologyLine
    if pipeline.device.supportsRaytracing {
        do {
            let distance = try pipeline.probeRayTracing()
            dxrLine = TechnologyLine(
                technology: strings.text("mac.tech.row.dxr", fallback: "DXR ray tracing"),
                status: windowsOnlyStatus,
                evidence: strings.format(
                    "mac.tech.ev.dxr_with_probe",
                    fallback: "Film uses Metal raster fallback (standalone Metal RT probe hit at {d} u)",
                    ["d": String(format: "%.2f", distance)]
                )
            )
        } catch {
            dxrLine = TechnologyLine(
                technology: strings.text("mac.tech.row.dxr", fallback: "DXR ray tracing"),
                status: probeFailedStatus,
                evidence: String(describing: error),
                failed: true
            )
        }
    } else {
        dxrLine = TechnologyLine(
            technology: strings.text("mac.tech.row.dxr", fallback: "DXR ray tracing"),
            status: windowsOnlyStatus,
            evidence: strings.text("mac.tech.ev.dxr_no_probe", fallback: "Film uses Metal raster fallback (no hardware RT on this GPU)")
        )
    }

    let pathTracingLine = TechnologyLine(
        technology: strings.text("mac.tech.row.path_tracing", fallback: "Path tracing & NRD denoising"),
        status: windowsOnlyStatus,
        evidence: strings.text("mac.tech.ev.path_tracing", fallback: "Windows DXR path tracer and NVIDIA NRD denoiser")
    )

    let supportsMetalFXSpatial = MTLFXSpatialScalerDescriptor.supportsDevice(pipeline.device)
    let dlssLine = TechnologyLine(
        technology: strings.text("mac.tech.row.dlss", fallback: "DLSS Super Resolution"),
        status: supportsMetalFXSpatial
            ? appleEquiv("mac.tech.equiv_metalfx_spatial", fallback: "MetalFX spatial upscaling")
            : windowsOnlyStatus,
        evidence: supportsMetalFXSpatial
            ? strings.text("mac.tech.ev.dlss_metalfx", fallback: "1080p/900p to 1440p spatial scaling for 60 Hz budget (DLSS RR is Windows only)")
            : strings.text("mac.tech.ev.dlss_unsupported", fallback: "NVIDIA NGX DLSS / Ray Reconstruction (MetalFX unavailable on this GPU)")
    )

    let frameGenLine = TechnologyLine(
        technology: strings.text("mac.tech.row.frame_gen", fallback: "Streamline frame generation"),
        status: windowsOnlyStatus,
        evidence: strings.text("mac.tech.ev.frame_gen", fallback: "NVIDIA Streamline DLSS-G (Mac uses native 60 Hz Metal pacing)")
    )

    let reflexLine = TechnologyLine(
        technology: strings.text("mac.tech.row.reflex", fallback: "NVIDIA Reflex"),
        status: windowsOnlyStatus,
        evidence: strings.text("mac.tech.ev.reflex", fallback: "NVIDIA Reflex Low Latency SDK")
    )

    let causticsLine: TechnologyLine
    if pipeline.usesNeuralCaustics {
        do {
            let maxError = try pipeline.probeNeuralCaustics()
            causticsLine = TechnologyLine(
                technology: strings.text("mac.tech.row.tensor_caustics", fallback: "Tensor Core neural caustics"),
                status: renderOk ? appleEquiv("mac.tech.equiv_metal4_tensors", fallback: "Metal 4 tensors") : probeFailedStatus,
                evidence: strings.format(
                    "mac.tech.ev.siren_tensor",
                    fallback: "{n}-layer SIREN field, CPU reference error <= {err}",
                    ["n": String(TaipeiSirenLayers), "err": String(format: "%.4f", maxError)]
                ),
                failed: !renderOk
            )
        } catch {
            causticsLine = TechnologyLine(
                technology: strings.text("mac.tech.row.tensor_caustics", fallback: "Tensor Core neural caustics"),
                status: probeFailedStatus,
                evidence: String(describing: error),
                failed: true
            )
        }
    } else {
        causticsLine = TechnologyLine(
            technology: strings.text("mac.tech.row.tensor_caustics", fallback: "Tensor Core neural caustics"),
            status: appleEquiv("mac.tech.equiv_scalar_compute", fallback: "Scalar Metal compute"),
            evidence: strings.text("mac.tech.ev.siren_scalar", fallback: "Scalar Metal compute caustic fallback")
        )
    }

    let filmMetallibReady = FileManager.default.fileExists(
        atPath: resourcesURL.appendingPathComponent("film.metallib").path
    )
    let particlesLine = TechnologyLine(
        technology: strings.text("mac.tech.row.cuda_particles", fallback: "CUDA particles"),
        status: filmMetallibReady
            ? appleEquiv("mac.tech.equiv_hlsl_particles", fallback: "HLSL particle substitute")
            : probeFailedStatus,
        evidence: filmMetallibReady
            ? strings.text("mac.tech.ev.cuda_particles", fallback: "8,192 Metal compute particles cross-compiled from HLSL")
            : "Missing bundled film.metallib",
        failed: !filmMetallibReady
    )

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

    let npuLine = TechnologyLine(
        technology: strings.text("mac.tech.row.openvino_npu", fallback: "OpenVINO NPU director"),
        status: appleEquiv("mac.tech.equiv_scripted_director", fallback: "ScriptedDirector"),
        evidence: strings.text("mac.tech.ev.openvino_npu", fallback: "Deterministic CPU stage director (OpenVINO NPU is Windows only)")
    )

    let codecLine = TechnologyLine(
        technology: strings.text("mac.tech.row.nvenc_codec", fallback: "NVENC / H.264 codec & webcam"),
        status: filmMetallibReady
            ? appleEquiv("mac.tech.equiv_shader_codec", fallback: "Shader codec substitute")
            : probeFailedStatus,
        evidence: filmMetallibReady
            ? strings.text("mac.tech.ev.nvenc_codec", fallback: "Signal Hijack shader pass (HW H.264 round-trip and webcam are Windows only)")
            : "Missing bundled film.metallib",
        failed: !filmMetallibReady
    )

    let froxelLine = TechnologyLine(
        technology: strings.text("mac.tech.row.froxel_fog", fallback: "Froxel volumetric fog"),
        status: windowsOnlyStatus,
        evidence: strings.text("mac.tech.ev.froxel_fog", fallback: "D3D12 3D compute fog grid (Mac uses analytic shader fog)")
    )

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

    return [
        d3d12Line,
        bloomLine,
        compositingLine,
        audioLine,
        dxrLine,
        pathTracingLine,
        dlssLine,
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
}

final class TechnologyPanel: NSObject {
    private let pipeline: TaipeiPipeline
    private let resourcesURL: URL
    private let strings: UiStringsCatalog
    private let isAudioPlaying: () -> Bool
    private var panel: NSPanel?

    init(pipeline: TaipeiPipeline, resourcesURL: URL, strings: UiStringsCatalog, isAudioPlaying: @escaping () -> Bool) {
        self.pipeline = pipeline
        self.resourcesURL = resourcesURL
        self.strings = strings
        self.isAudioPlaying = isAudioPlaying
    }

    @objc func show(_ sender: Any?) {
        if let panel {
            panel.makeKeyAndOrderFront(sender)
            return
        }
        let headings = [
            strings.text("mac.tech.col_technology", fallback: "Technology"),
            strings.text("mac.tech.col_status", fallback: "Status"),
            strings.text("mac.tech.col_evidence", fallback: "Evidence"),
        ]
        let lines = technologies(for: pipeline, resourcesURL: resourcesURL, strings: strings, audioPlaying: isAudioPlaying())
        let rows = [headings.map { label($0, heading: true) }] + lines.map { line in
            [label(line.technology), label(line.status), label(line.evidence)]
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

        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: docWidth, height: panelHeight),
                            styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
        panel.title = strings.text("mac.tech.title", fallback: "BOO SAH SAH Technologies")
        panel.minSize = NSSize(width: min(docWidth, 560), height: 320)
        panel.contentView = scrollView
        panel.isReleasedWhenClosed = false
        panel.center()
        panel.makeKeyAndOrderFront(sender)
        self.panel = panel
    }

    private func label(_ text: String, heading: Bool = false) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = heading ? .boldSystemFont(ofSize: 13) : .systemFont(ofSize: 13)
        return label
    }
}
