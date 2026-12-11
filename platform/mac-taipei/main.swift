import AppKit
import AVFoundation
import Metal
import MetalKit

struct PreviewError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

final class PreviewAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

final class TaipeiView: MTKView {
    override func layout() {
        super.layout()
        resizeDrawable()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        resizeDrawable()
    }

    private func resizeDrawable() {
        let backing = convertToBacking(bounds).size
        // 1440p leaves GPU headroom for 60 Hz on the M6 with caustics enabled.
        let height = Int(min(1440, backing.height, backing.width * 9 / 16)) / 9 * 9
        guard height > 0 else { return }
        let size = CGSize(width: height * 16 / 9, height: height)
        if drawableSize != size { drawableSize = size }
    }
}

final class TaipeiRenderer: NSObject, MTKViewDelegate {
    let filmRenderer: FilmRenderer
    var pipeline: TaipeiPipeline { filmRenderer.pipeline }
    var score: AVAudioPlayer?

    init(libraryURL: URL, useNeuralCaustics: Bool) throws {
        let pipeline = try TaipeiPipeline(libraryURL: libraryURL, useNeuralCaustics: useNeuralCaustics)
        filmRenderer = try FilmRenderer(pipeline: pipeline)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    @objc func toggleMute(_ sender: Any?) {
        guard let score else { return }
        score.volume = score.volume == 0 ? 1 : 0
    }

    func draw(in view: MTKView) {
        guard let elapsed = score?.currentTime else { return }
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let command = pipeline.queue.makeCommandBuffer() else { return }
        let sampleRate = Double(filmRenderer.sampleRate)
        let durationSamples = filmRenderer.durationSamples
        let rawSample = Int64((elapsed * sampleRate).rounded(.down))
        let sample = durationSamples > 0
            ? ((rawSample % durationSamples) + durationSamples) % durationSamples
            : max(0, rawSample)
        let filmSeconds = Float(Double(sample) / sampleRate)
        do {
            try filmRenderer.encode(command, to: pass, filmSeconds: filmSeconds)
            command.present(drawable)
            command.commit()
        } catch {
            view.isPaused = true
            fputs("\(error)\n", stderr)
        }
    }

    func capture(seconds: Float, height: Int, to url: URL) throws {
        let width = height * 16 / 9
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .renderTarget
        guard let output = pipeline.device.makeTexture(descriptor: descriptor) else {
            throw PreviewError("Could not create the capture target.")
        }
        let (gpuMilliseconds, scene) = try filmRenderer.renderAndWait(to: output, filmSeconds: seconds)

        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        rgba.withUnsafeMutableBytes {
            output.getBytes($0.baseAddress!, bytesPerRow: width * 4,
                            from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        for pixel in stride(from: 0, to: rgba.count, by: 4) { rgba.swapAt(pixel, pixel + 2) }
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
        print("\(pipeline.device.name) | \(width)x\(height) | t=\(seconds)s | scene=\(scene.id) | GPU \(gpuMilliseconds) ms | \(url.path)")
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
}

func renderHeight(_ argument: String) throws -> Int {
    guard let height = Int(argument), (180...2160).contains(height), height.isMultiple(of: 9) else {
        throw PreviewError("Render height must be a multiple of 9 from 180 to 2160.")
    }
    return height
}

func writeScore(to url: URL) throws {
    let sampleRate = Double(TaipeiSampleRate)
    let frames = AVAudioFrameCount(TaipeiDurationSeconds * TaipeiSampleRate)
    let filmLoopCount = 6 // 6 x 60 s = 360 s full film clock
    guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
                                     channels: 2, interleaved: true),
          let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else {
        throw PreviewError("Could not allocate the Taipei score buffer.")
    }
    buffer.frameLength = frames
    guard let samples = buffer.mutableAudioBufferList.pointee.mBuffers.mData else {
        throw PreviewError("Could not access the Taipei score samples.")
    }
    taipeiRenderScore(samples.assumingMemoryBound(to: Float.self))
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
    for _ in 0..<filmLoopCount {
        try file.write(from: buffer)
    }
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

func runPreview() throws {
    var arguments = CommandLine.arguments
    let useNeuralCaustics = !(arguments.count > 1 && arguments[1] == "--scalar")
    if !useNeuralCaustics { arguments.remove(at: 1) }
    if arguments.count == 3, arguments[1] == "--render-score" {
        try writeScore(to: URL(fileURLWithPath: arguments[2]))
        return
    }
    let executable = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
    let contents = executable.deletingLastPathComponent().deletingLastPathComponent()
    let resources = contents.appendingPathComponent("Resources")
    let timelineURL = resources.appendingPathComponent("film_360s.json")
    guard boo_timeline_load(timelineURL.path) else {
        throw PreviewError("Could not load cue timeline at \(timelineURL.path).")
    }
    if arguments.count == 2, arguments[1] == "--timeline" {
        let info = boo_timeline_info()
        let sampleRate = Double(info.sample_rate)
        let count = boo_timeline_scene_count()
        let edition = info.edition.map { String(cString: $0) } ?? ""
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
                     count, totalSeconds, filmSeconds, info.sample_rate, edition, info.seed))
        return
    }
    if arguments.count == 2, arguments[1] == "--assets" {
        try runAssetsReport(resourcesURL: resources)
        return
    }
    let renderer = try TaipeiRenderer(libraryURL: resources.appendingPathComponent("Taipei.metallib"),
                                      useNeuralCaustics: useNeuralCaustics)
    if arguments.count >= 3, arguments[1] == "--profile" {
        try renderer.profile(heights: arguments.dropFirst(2).map(renderHeight))
        return
    }
    if arguments.count == 2, arguments[1] == "--technologies" {
        let report = technologies(for: renderer.pipeline, audioPlaying: false)
        for line in report { print("\(line.technology) | \(line.status) | \(line.evidence)") }
        if report.contains(where: { $0.status == "Probe failed" }) {
            throw PreviewError("A Metal technology probe failed.")
        }
        return
    }

    var muted = false
    var showTechnologies = false
    var startSceneID: String?
    var positional: [String] = []
    var index = 1
    while index < arguments.count {
        let arg = arguments[index]
        switch arg {
        case "--muted":
            muted = true
            index += 1
        case "--show-technologies":
            showTechnologies = true
            index += 1
        case "--scene":
            guard index + 1 < arguments.count else {
                throw PreviewError("Missing scene id after --scene.")
            }
            startSceneID = arguments[index + 1]
            index += 2
        default:
            positional.append(arg)
            index += 1
        }
    }

    let filmDuration = Float(renderer.filmRenderer.durationSeconds)
    if !positional.isEmpty {
        if let startSceneID {
            guard (1...2).contains(positional.count), !muted, !showTechnologies else {
                throw PreviewError("Usage: TaipeiPreview [--scalar] [[--muted] [--show-technologies] [--scene id] | --technologies | --timeline | --assets | --profile heights... | seconds output.png [height]]")
            }
            let startSeconds = Float(try sceneStartSeconds(for: startSceneID))
            let height = positional.count == 2 ? try renderHeight(positional[1]) : 540
            try renderer.capture(seconds: startSeconds, height: height, to: URL(fileURLWithPath: positional[0]))
        } else {
            guard (2...3).contains(positional.count), !muted, !showTechnologies,
                  let seconds = Float(positional[0]), seconds.isFinite,
                  (0..<filmDuration).contains(seconds) else {
                throw PreviewError("Usage: TaipeiPreview [--scalar] [[--muted] [--show-technologies] [--scene id] | --technologies | --timeline | --assets | --profile heights... | seconds output.png [height]]")
            }
            let height = positional.count == 3 ? try renderHeight(positional[2]) : 540
            try renderer.capture(seconds: seconds, height: height, to: URL(fileURLWithPath: positional[1]))
        }
    } else {
        let startSeconds = try startSceneID.map(sceneStartSeconds(for:)) ?? 0.0
        let score = try AVAudioPlayer(contentsOf: resources.appendingPathComponent("TaipeiScore.wav"))
        let expectedDuration = renderer.filmRenderer.durationSeconds
        guard abs(score.duration - expectedDuration) < 0.01, score.prepareToPlay() else {
            throw PreviewError("Could not prepare the \(Int(expectedDuration))-second film score.")
        }
        score.numberOfLoops = -1
        score.volume = muted ? 0 : 1
        if startSeconds > 0 {
            score.currentTime = startSeconds
            score.prepareToPlay()
        }
        renderer.score = score
        let app = NSApplication.shared
        let delegate = PreviewAppDelegate()
        let technologyPanel = TechnologyPanel(pipeline: renderer.pipeline, score: score)
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        let menuBar = NSMenu()
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        let muteItem = appMenu.addItem(withTitle: "Toggle Mute",
                                       action: #selector(TaipeiRenderer.toggleMute(_:)), keyEquivalent: "m")
        muteItem.target = renderer
        muteItem.keyEquivalentModifierMask = [.command, .shift]
        let technologyItem = appMenu.addItem(withTitle: "Technologies…", action: #selector(TechnologyPanel.show(_:)),
                                             keyEquivalent: "t")
        technologyItem.target = technologyPanel
        appMenu.addItem(withTitle: "Quit Taipei Preview", action: #selector(NSApplication.terminate(_:)),
                        keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        menuBar.addItem(appMenuItem)
        app.mainMenu = menuBar
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 540),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Boo Sah Sah — Taipei Metal Preview"
        window.contentAspectRatio = NSSize(width: 16, height: 9)
        let view = TaipeiView(frame: window.contentLayoutRect, device: renderer.pipeline.device)
        view.autoResizeDrawable = false
        view.needsLayout = true
        view.colorPixelFormat = .bgra8Unorm
        view.preferredFramesPerSecond = 60
        view.delegate = renderer
        window.contentView = view
        window.center()
        window.makeKeyAndOrderFront(nil)
        guard score.play() else { throw PreviewError("Could not start the film score.") }
        app.activate()
        if showTechnologies { technologyPanel.show(nil) }
        withExtendedLifetime((delegate, technologyPanel, window, renderer)) { app.run() }
    }
}

do {
    try runPreview()
} catch {
    fputs("\(error)\n", stderr)
    exit(1)
}
