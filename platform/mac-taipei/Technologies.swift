import AppKit
import AVFoundation
import MetalFX
import VideoToolbox

struct TechnologyLine {
    let technology: String
    let status: String
    let evidence: String
}

func technologies(for pipeline: TaipeiPipeline, audioPlaying: Bool) -> [TechnologyLine] {
    let frameError: String?
    do {
        try pipeline.probeRenderGraph()
        frameError = nil
    } catch {
        frameError = String(describing: error)
    }
    let renderStatus = frameError == nil ? (audioPlaying ? "Active" : "Probe passed") : "Probe failed"
    let rayTracing: TechnologyLine
    if pipeline.device.supportsRaytracing {
        do {
            let distance = try pipeline.probeRayTracing()
            rayTracing = TechnologyLine(technology: "Metal ray tracing", status: "Probe passed",
                                       evidence: String(format: "Triangle hit at %.2f units and separate miss", distance))
        } catch {
            rayTracing = TechnologyLine(technology: "Metal ray tracing", status: "Probe failed",
                                       evidence: String(describing: error))
        }
    } else {
        rayTracing = TechnologyLine(technology: "Metal ray tracing", status: "Unavailable",
                                   evidence: "Device capability query")
    }

    let caustics: TechnologyLine
    if pipeline.usesNeuralCaustics {
        do {
            let maxError = try pipeline.probeNeuralCaustics()
            caustics = TechnologyLine(technology: "GPU neural caustics", status: renderStatus,
                                      evidence: String(format: "%d SIREN layers, CPU reference error ≤ %.4f",
                                                       TaipeiSirenLayers, maxError))
        } catch {
            caustics = TechnologyLine(technology: "GPU neural caustics", status: "Probe failed",
                                      evidence: String(describing: error))
        }
    } else {
        caustics = TechnologyLine(technology: "GPU neural caustics", status: "Scalar fallback",
                                  evidence: "Original procedural caustic field")
    }

    let metalFX = MTLFXTemporalScalerDescriptor.supportsDevice(pipeline.device)
    let hardwareEncoder = probeH264Encoder()
    return [
        TechnologyLine(technology: "Metal rasterization", status: renderStatus,
                       evidence: frameError ?? "Taipei frame completed on the GPU"),
        rayTracing,
        TechnologyLine(technology: "Scene ray tracing", status: "Awaiting port", evidence: "Taipei scene lighting is rasterized"),
        TechnologyLine(technology: "Path tracing", status: "Awaiting port", evidence: "PC path-tracing renderer"),
        caustics,
        TechnologyLine(technology: "Particle simulation", status: "Awaiting port", evidence: "PC CUDA particle pipeline"),
        TechnologyLine(technology: "Neural Engine inference", status: "Awaiting port", evidence: "PC NPU inference pipeline"),
        hardwareEncoder,
        TechnologyLine(technology: "H.264 decode and round trip", status: "Awaiting port", evidence: "PC codec pipeline"),
        TechnologyLine(technology: "Clean texture sharing", status: "Awaiting port", evidence: "PC Spout2 clean feed"),
        TechnologyLine(technology: "MetalFX temporal upscaling", status: metalFX ? "Available" : "Unavailable",
                       evidence: "MetalFX capability query"),
        TechnologyLine(technology: "HDR bloom", status: renderStatus, evidence: "Six-level downsample and additive upsample"),
        TechnologyLine(technology: "Film compositing", status: renderStatus, evidence: "Sanctuary grade, halation and grain"),
        TechnologyLine(technology: "48 kHz audio clock", status: audioPlaying ? "Active" : "Configured",
                       evidence: "Original stereo score drives playback"),
    ]
}

private func probeH264Encoder() -> TechnologyLine {
    let specification = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary
    var session: VTCompressionSession?
    let result = VTCompressionSessionCreate(allocator: nil, width: 320, height: 180,
        codecType: kCMVideoCodecType_H264, encoderSpecification: specification,
        imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil,
        refcon: nil, compressionSessionOut: &session)
    let name = "H.264 hardware encoding"
    guard result == noErr, let session else {
        return TechnologyLine(technology: name, status: "Unavailable",
                              evidence: "Hardware-only VideoToolbox session returned \(result)")
    }
    defer { VTCompressionSessionInvalidate(session) }
    let ready = VTCompressionSessionPrepareToEncodeFrames(session)
    if ready == noErr {
        return TechnologyLine(technology: name, status: "Available",
                              evidence: "Hardware-only VideoToolbox encoder prepared")
    }
    return TechnologyLine(technology: name, status: "Probe failed",
                          evidence: "Hardware-only VideoToolbox encoder returned \(ready)")
}

final class TechnologyPanel: NSObject {
    private let pipeline: TaipeiPipeline
    private let score: AVAudioPlayer
    private var panel: NSPanel?

    init(pipeline: TaipeiPipeline, score: AVAudioPlayer) {
        self.pipeline = pipeline
        self.score = score
    }

    @objc func show(_ sender: Any?) {
        if let panel {
            panel.makeKeyAndOrderFront(sender)
            return
        }
        let headings = ["Technology", "Status", "Evidence"]
        let lines = technologies(for: pipeline, audioPlaying: score.isPlaying)
        let rows = [headings.map { label($0, heading: true) }] + lines.map { line in
            [label(line.technology), label(line.status), label(line.evidence)]
        }
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 10
        grid.columnSpacing = 24
        for index in 0..<grid.numberOfColumns { grid.column(at: index).xPlacement = .leading }
        let container = NSView()
        container.addSubview(grid)
        grid.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -20),
            grid.topAnchor.constraint(equalTo: container.topAnchor, constant: 18),
            grid.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -18),
        ])
        let gridSize = grid.fittingSize
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: gridSize.width + 40, height: gridSize.height + 36),
                            styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: false)
        panel.title = "Boo Sah Sah Technologies"
        panel.contentView = container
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
