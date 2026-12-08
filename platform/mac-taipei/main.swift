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

final class PresentationMeasurement {
    private let lock = NSLock()
    private var timestamps: [CFTimeInterval] = []
    private var submittedCount = 0
    private var callbackCount = 0
    private var unpresentedCount = 0

    func submitted() {
        lock.lock()
        submittedCount += 1
        lock.unlock()
    }

    func record(_ drawable: MTLDrawable) {
        let timestamp = drawable.presentedTime
        lock.lock()
        callbackCount += 1
        if timestamp > 0 { timestamps.append(timestamp) } else { unpresentedCount += 1 }
        lock.unlock()
    }

    func report(size: CGSize) {
        lock.lock()
        let times = timestamps.sorted()
        let submitted = submittedCount
        let callbacks = callbackCount
        let unpresented = unpresentedCount
        lock.unlock()
        print("Submitted \(submitted) drawables; \(callbacks) callbacks, \(unpresented) unpresented, \(submitted - callbacks) callbacks pending at report")
        guard times.count > 1, let first = times.first, let last = times.last, last > first else {
            print("Presentation measurement unavailable: fewer than two presentation timestamps")
            return
        }
        let intervals = zip(times.dropFirst(), times).map { ($0 - $1) * 1000 }.sorted()
        let p95 = intervals[(intervals.count * 95 + 99) / 100 - 1]
        print(String(format: "Presented %d frames at %.0fx%.0f in %.2f s | %.2f fps | interval p95 %.2f ms | max %.2f ms",
                     times.count, size.width, size.height, last - first,
                     Double(times.count - 1) / (last - first), p95, intervals.last!))
    }
}

final class TaipeiRenderer: NSObject, MTKViewDelegate {
    let pipeline: TaipeiPipeline
    var score: AVAudioPlayer?
    var measurement: PresentationMeasurement?

    init(libraryURL: URL, useNeuralCaustics: Bool) throws {
        pipeline = try TaipeiPipeline(libraryURL: libraryURL, useNeuralCaustics: useNeuralCaustics)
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
        do {
            try pipeline.encode(command, to: pass, seconds: Float(elapsed))
            if let measurement {
                measurement.submitted()
                drawable.addPresentedHandler { measurement.record($0) }
            }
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
        let gpuMilliseconds = try pipeline.renderAndWait(to: output, seconds: seconds)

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
        print("\(pipeline.device.name) | \(width)x\(height) | t=\(seconds)s | GPU \(gpuMilliseconds) ms | \(url.path)")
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
    let file = try AVAudioFile(forWriting: url, settings: format.settings,
                               commonFormat: .pcmFormatFloat32, interleaved: true)
    try file.write(from: buffer)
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
    var launchFlags = Array(arguments.dropFirst())
    var measureSeconds: Double?
    if let index = launchFlags.firstIndex(of: "--measure-playback") {
        guard index + 1 < launchFlags.count, let seconds = Double(launchFlags[index + 1]),
              seconds.isFinite, (2...120).contains(seconds) else {
            throw PreviewError("--measure-playback requires a duration from 2 to 120 seconds.")
        }
        measureSeconds = seconds
        launchFlags.removeSubrange(index...index + 1)
    }
    let launchesWindow = launchFlags.allSatisfy { $0 == "--muted" || $0 == "--show-technologies" }
    if !launchesWindow {
        guard (3...4).contains(arguments.count), let seconds = Float(arguments[1]),
              seconds.isFinite, (0..<Float(TaipeiDurationSeconds)).contains(seconds) else {
            throw PreviewError("Usage: TaipeiPreview [--scalar] [[--muted] [--show-technologies] [--measure-playback seconds] | --technologies | --profile heights... | seconds output.png [height]]")
        }
        let height = arguments.count == 4 ? try renderHeight(arguments[3]) : 540
        try renderer.capture(seconds: seconds, height: height, to: URL(fileURLWithPath: arguments[2]))
    } else {
        let score = try AVAudioPlayer(contentsOf: resources.appendingPathComponent("TaipeiScore.wav"))
        guard abs(score.duration - Double(TaipeiDurationSeconds)) < 0.001, score.prepareToPlay() else {
            throw PreviewError("Could not prepare the 60-second Taipei score.")
        }
        score.numberOfLoops = -1
        score.volume = launchFlags.contains("--muted") ? 0 : 1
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
        // A 1280x720 point window reaches the 1440p ceiling on a 2x Retina display.
        let windowSize = measureSeconds == nil ? NSSize(width: 960, height: 540) : NSSize(width: 1280, height: 720)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: windowSize),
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
        guard score.play() else { throw PreviewError("Could not start the Taipei score.") }
        if let measureSeconds {
            let measurement = PresentationMeasurement()
            renderer.measurement = measurement
            Timer.scheduledTimer(withTimeInterval: measureSeconds, repeats: false) { _ in
                measurement.report(size: view.drawableSize)
                fflush(stdout)
                app.terminate(nil)
            }
        }
        app.activate()
        if launchFlags.contains("--show-technologies") { technologyPanel.show(nil) }
        withExtendedLifetime((delegate, technologyPanel, window, renderer)) { app.run() }
    }
}

do {
    try runPreview()
} catch {
    fputs("\(error)\n", stderr)
    exit(1)
}
