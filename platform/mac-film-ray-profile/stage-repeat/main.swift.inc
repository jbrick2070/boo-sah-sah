private struct AttachmentReadback {
    let label: String
    let textureFormat: MTLPixelFormat
    let width: Int
    let height: Int
    let pixelBytes: Int
    let pitch: Int
    let buffer: MTLBuffer

    var hash: String {
        var checksum = SHA256()
        for y in 0..<height {
            checksum.update(bufferPointer: UnsafeRawBufferPointer(
                start: buffer.contents().advanced(by: y * pitch), count: width * pixelBytes))
        }
        return checksum.finalize().description
    }

    func compare(to other: Self) throws -> [String: Any]? {
        guard label == other.label, textureFormat == other.textureFormat, width == other.width, height == other.height,
              pixelBytes == other.pixelBytes, pitch == other.pitch else { throw PreviewError("Attachment layout changed") }
        let rowBytes = width * pixelBytes
        let first = buffer.contents().assumingMemoryBound(to: UInt8.self)
        let second = other.buffer.contents().assumingMemoryBound(to: UInt8.self)
        var pixels = 0, bytes = 0, maxByteDelta = 0
        var channels = [0, 0, 0, 0]
        var examples = [[String: Any]]()
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height {
            let row = y * pitch
            if memcmp(first + row, second + row, rowBytes) == 0 { continue }
            for x in 0..<width {
                let offset = row + x * pixelBytes
                var changed = false
                for i in offset..<(offset + pixelBytes) where first[i] != second[i] {
                    maxByteDelta = max(maxByteDelta, abs(Int(first[i]) - Int(second[i])))
                    bytes += 1
                    changed = true
                }
                if changed {
                    if label == "ray.diffuse" {
                        let a = (first + offset).withMemoryRebound(to: UInt16.self, capacity: 4) { Array(UnsafeBufferPointer(start: $0, count: 4)) }
                        let b = (second + offset).withMemoryRebound(to: UInt16.self, capacity: 4) { Array(UnsafeBufferPointer(start: $0, count: 4)) }
                        for c in 0..<4 where a[c] != b[c] { channels[c] += 1 }
                        if examples.count < 24 { examples.append(["position": [x,y], "aHalfBits": a, "bHalfBits": b]) }
                    }
                    pixels += 1
                    minX = min(minX, x); maxX = max(maxX, x)
                    minY = min(minY, y); maxY = max(maxY, y)
                }
            }
        }
        if pixels == 0 { return nil }
        var result: [String: Any] = [
            "stage": label, "pixels": pixels, "bytes": bytes, "bounds": [minX, minY, maxX, maxY],
            "format": textureFormat.rawValue
        ]
        if label == "ray.diffuse" {
            result["changedChannels"] = channels
            result["examples"] = examples
        }
        if textureFormat == .bgra8Unorm { result["maxChannelDifference"] = maxByteDelta }
        return result
    }
}

final class StageTrace {
    private var attachments = [AttachmentReadback]()
    private var failure: Error?

    func copy(_ command: MTLCommandBuffer, _ textures: [(String, MTLTexture)]) throws {
        guard let blit = command.makeBlitCommandEncoder() else { throw PreviewError("No attachment copy encoder") }
        defer { blit.endEncoding() }
        for (label, texture) in textures {
            guard !attachments.contains(where: { $0.label == label }) else { throw PreviewError("Duplicate attachment: \(label)") }
            let pixelBytes: Int
            switch texture.pixelFormat {
            case .depth32Float, .r32Float, .bgra8Unorm, .rgba8Unorm: pixelBytes = 4
            case .rgba16Float: pixelBytes = 8
            case .rgba32Uint: pixelBytes = 16
            default: throw PreviewError("Unexpected format for \(label): \(texture.pixelFormat.rawValue)")
            }
            let pitch = (texture.width * pixelBytes + 255) & ~255
            let size = MTLSize(width: texture.width, height: texture.height, depth: 1)
            guard let buffer = texture.device.makeBuffer(length: pitch * texture.height, options: .storageModeShared) else {
                throw PreviewError("Attachment readback allocation failed")
            }
            blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: size,
                      to: buffer, destinationOffset: 0, destinationBytesPerRow: pitch, destinationBytesPerImage: pitch * texture.height)
            attachments.append(AttachmentReadback(label: label, textureFormat: texture.pixelFormat, width: texture.width,
                                                  height: texture.height, pixelBytes: pixelBytes, pitch: pitch, buffer: buffer))
        }
    }

    func record(_ command: MTLCommandBuffer, _ textures: [(String, MTLTexture)]) {
        do { try copy(command, textures) } catch { failure = error }
    }

    func finish() throws {
        if let failure { throw failure }
        guard attachments.contains(where: { $0.label == "ray.modulationDepth" }),
              attachments.contains(where: { $0.label == "glass.hdr" }),
              attachments.last?.label == "final.bgra" else {
            throw PreviewError("Incomplete stage readback")
        }
    }

    var finalHash: String { attachments.last!.hash }
    var hashes: [String: String] {
        Dictionary(uniqueKeysWithValues: attachments.map { ($0.label, $0.hash) })
    }

    func compare(to other: StageTrace) throws -> [[String: Any]] {
        guard attachments.count == other.attachments.count else { throw PreviewError("Attachment set changed") }
        return try zip(attachments, other.attachments).compactMap { try $0.compare(to: $1) }
    }
}

var stageTrace: StageTrace?

func runTrace() throws {
    let width = 2560, height = 1440, sec = 250, timeline = UInt64(250)
    let director = try FilmLiveScene(cuePath: assets.appendingPathComponent("cues/film_360s.json").path, modelPath: model)
    let cameraGate = FilmSharedCamera()
    director.beginSeek(timeline)
    cameraGate.beginSeek(timeline)
    let graphs = try [false, true].map { prefer in
        setenv("BOO_PROFILE_AS_POLICY", prefer ? "1" : "0", 1)
        let graph = try TaipeiPipeline(libraryURL: lib, useNeuralCaustics: true, assetRoot: assets)
        guard graph.usesNeuralCaustics, graph.originalPathLevel == 3 else { throw PreviewError("Original paths and tensor required") }
        return graph
    }
    unsetenv("BOO_PROFILE_AS_POLICY")
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
    descriptor.usage = [.renderTarget, .shaderRead]
    descriptor.storageMode = .shared
    guard let target = graphs[0].device.makeTexture(descriptor: descriptor) else { throw PreviewError("No final output target") }
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .dontCare
    pass.colorAttachments[0].storeAction = .store

    func sample(_ index: Int) throws -> (FilmLiveSceneResult, FilmSharedCameraSnapshot) {
        let frame = UInt64(sec * 48000 + (index - 8) * 800)
        let values = bands[sec]![index]
        var audio = FilmAudioBandSnapshot()
        audio.rms = values[0]; audio.low = values[1]; audio.mid = values[2]; audio.high = values[3]
        audio.filmFrameStart = frame; audio.hostTime = mach_absolute_time(); audio.frameCount = 800
        audio.sequence = UInt64(index + 1); audio.timelineSequence = timeline
        var live = director.updateFrame(frame, timelineSequence: timeline, timingValid: true, dtSeconds: 1 / 60,
            paused: false, muted: false, reducedFlash: false, midnight: false, hasBands: true, bands: audio,
            width: UInt32(width), height: UInt32(height), motionScale: 1, quality: 1, effectsDetail: 1, scalarTensor: false)
        var camera = FilmSharedCameraSnapshot()
        try cameraGate.resolve(&live, frame: frame, timeline: timeline, width: UInt32(width), height: UInt32(height), out: &camera)
        return (live, camera)
    }

    let receipt = dest.appendingPathComponent("ray-inputs.json")
    func draw(_ graph: TaipeiPipeline, _ live: FilmLiveSceneResult,
              trace: StageTrace? = nil, expectCurrent: Bool? = nil) throws -> [String: Any] {
        guard let command = graph.queue.makeCommandBuffer() else { throw PreviewError("No graph command") }
        stageTrace = trace
        if trace != nil {
            if FileManager.default.fileExists(atPath: receipt.path) { try FileManager.default.removeItem(at: receipt) }
            setenv("BOO_STAGE_INPUT_RECEIPT", receipt.path, 1)
        }
        defer {
            stageTrace = nil
            unsetenv("BOO_STAGE_INPUT_RECEIPT")
        }
        let mood = FilmDirectorMood(lightTension: live.lightTension, bloom: live.bloom, spectralShift: live.spectralShift)
        try graph.encode(command, to: pass, seconds: Float(Double(live.frame) / 48000), filmSample: Int64(live.frame),
                         filmTimeline: timeline, directorMood: mood, liveScene: live)
        try trace?.copy(command, [("final.bgra", target)])
        let evidence = graph.originalPathEvidence
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else { throw PreviewError("Metal failed: \(String(describing: command.error))") }
        if let expected = expectCurrent {
            guard graph.originalRayEncoded, graph.sourceSpatialEncoded, graph.originalGlassPackets > 0,
                  String(describing: graph.particleStatus) == "rotorWash",
                  evidence?.fourPathMarker(for: command) == 1,
                  graph.originalRayStatus.contains("exact current TLAS") == expected else {
                throw PreviewError("Expected original rays, glass, rotor wash and selected TLAS lifecycle: \(graph.originalRayStatus)")
            }
        }
        guard let trace else { return [:] }
        try trace.finish()
        let inputs = try JSONSerialization.jsonObject(with: Data(contentsOf: receipt))
        return ["queries": Int(evidence?.queryCount(forCommand: command) ?? 0), "inputs": inputs]
    }

    func prefetch(_ graph: TaipeiPipeline, _ live: FilmLiveSceneResult, _ camera: FilmSharedCameraSnapshot) throws {
        let deadline = ticks() + 25
        while !graph.prefetchOriginalRay(sample: Int64(live.frame), timeline: timeline, live: live, camera: camera) {
            guard ticks() < deadline else { throw PreviewError("Exact snapshot unavailable") }
            Thread.sleep(forTimeInterval: 0.002)
        }
    }

    for index in 0..<15 {
        let (live, camera) = try sample(index)
        if ![11, 12, 14].contains(index) {
            for graph in graphs {
                if index == 7 { try prefetch(graph, live, camera) }
                _ = try draw(graph, live)
            }
            continue
        }
        try autoreleasepool {
            let reference = StageTrace()
            let count = try draw(graphs[0], live, trace: reference, expectCurrent: true)
            try log(["frame": live.frame, "trial": "fresh-default-reference", "result": count, "hashes": reference.hashes])
            for attempt in 0..<4 {
                try autoreleasepool {
                    for policy in attempt.isMultiple(of: 2) ? [1, 0] : [0, 1] {
                        let trial = StageTrace()
                        let queries = try draw(graphs[policy], live, trace: trial, expectCurrent: true)
                        try log(["frame": live.frame, "trial": policy == 0 ? "fresh-default" : "fresh-prefer",
                                 "repeat": attempt, "result": queries,
                                 "finalHash": trial.finalHash, "delta": try reference.compare(to: trial)])
                    }
                }
            }
            try prefetch(graphs[0], live, camera)
            let shared = StageTrace()
            let queries = try draw(graphs[0], live, trace: shared, expectCurrent: false)
            try log(["frame": live.frame, "trial": "published-default-reference", "result": queries,
                     "hashes": shared.hashes, "delta": try reference.compare(to: shared)])
            for attempt in 0..<3 {
                try autoreleasepool {
                    let trial = StageTrace()
                    let queries = try draw(graphs[0], live, trace: trial, expectCurrent: false)
                    try log(["frame": live.frame, "trial": "published-default", "repeat": attempt, "result": queries,
                             "finalHash": trial.finalHash, "delta": try shared.compare(to: trial)])
                }
            }
        }
        print("Traced rebuilt and published stages for audio frame \(live.frame)")
        fflush(stdout)
    }
}

try runTrace()
try stream.close()
