let (width, height) = env["BOO_PART7_RESOLUTION"] == "1440" ? (2560, 1440) : (640, 360)
let strideBytes = (width * 4 + 255) & ~255
let rayStrideBytes = (width * 8 + 255) & ~255
let director = try FilmLiveScene(cuePath: assets.appendingPathComponent("cues/film_360s.json").path, modelPath: model)
let graph = try TaipeiPipeline(libraryURL: lib, useNeuralCaustics: true, assetRoot: assets)
let shaderDirectory = env["BOO_ORIGINAL_OPAQUE_DIR"]!
setenv("BOO_ORIGINAL_OPAQUE_DIR", "/nonexistent-boo-depth-source", 1)
let fallback = try TaipeiPipeline(libraryURL: lib, useNeuralCaustics: true, assetRoot: assets)
setenv("BOO_ORIGINAL_OPAQUE_DIR", shaderDirectory, 1)
let textureDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
textureDesc.usage = [.renderTarget, .shaderRead]
textureDesc.storageMode = .shared
guard let target = graph.device.makeTexture(descriptor: textureDesc),
      let receipt = graph.device.makeBuffer(length: strideBytes * height),
      let rayBase = graph.device.makeBuffer(length: rayStrideBytes * height) else { throw PreviewError("Missing depth test resources") }
let pass = MTLRenderPassDescriptor()
pass.colorAttachments[0].texture = target
pass.colorAttachments[0].loadAction = .dontCare
pass.colorAttachments[0].storeAction = .store
graph.depthReceipt = receipt
fallback.depthReceipt = receipt
graph.rayBaseReceipt = rayBase

func render(_ pipeline: TaipeiPipeline, frame: UInt64, timeline: UInt64,
            live: FilmLiveSceneResult?, candidate: Bool = false, corrupt: Bool = false, fail: Bool = false,
            moodOverride: FilmDirectorMood? = nil, neutralIris: Bool = false, solidCutouts: Bool = false)
    throws -> (color: Data, depth: Data, coverage: Data?, status: String, marker: Int) {
    pipeline.comparePart7 = candidate
    if corrupt { pipeline.certifyPart7ForTesting(corrupt: true) }
    defer { if corrupt { pipeline.certifyPart7ForTesting(corrupt: false) } }
    pipeline.failPart7 = fail
    pipeline.useNeutralIrisForTesting = neutralIris
    pipeline.useSolidCutoutsForTesting = solidCutouts
    let mood = moodOverride ?? live.map { FilmDirectorMood(lightTension: $0.lightTension, bloom: $0.bloom, spectralShift: $0.spectralShift) }
    guard let command = pipeline.queue.makeCommandBuffer() else { throw PreviewError("Missing depth test command") }
    try pipeline.encode(command, to: pass, seconds: Float(Double(frame) / 48000), filmSample: Int64(frame), filmTimeline: live == nil ? nil : timeline,
                        directorMood: mood, liveScene: live)
    let path = pipeline.originalPathEvidence
    command.commit()
    command.waitUntilCompleted()
    guard command.status == .completed else { throw PreviewError("Depth test GPU failure: \(String(describing: command.error))") }
    let marker = path?.fourPathMarker(for: command) ?? -1
    var pixels = Data(count: width * height * 4)
    pixels.withUnsafeMutableBytes {
        target.getBytes($0.baseAddress!, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
    }
    let coverage = pipeline.sourceSpatialEncoded ? Data(bytes: rayBase.contents(), count: rayStrideBytes * height) : nil
    return (pixels, Data(bytes: receipt.contents(), count: strideBytes * height), coverage, pipeline.part7Result, marker)
}

func difference(_ a: Data, _ b: Data) -> Int {
    precondition(a.count == b.count && a.count % 4 == 0)
    return a.withUnsafeBytes { a in
        b.withUnsafeBytes { b in
            Swift.stride(from: 0, to: a.count, by: 4).reduce(into: 0) { total, byte in
                if a.loadUnaligned(fromByteOffset: byte, as: UInt32.self) != b.loadUnaligned(fromByteOffset: byte, as: UInt32.self) { total += 1 }
            }
        }
    }
}

func coverageChanges(_ original: Data?, _ candidate: Data?, oldDepth: Data, newDepth: Data)
    throws -> (gained: Int, lost: Int, gainedWithChangedDepth: Int) {
    guard let original, let candidate, original.count == rayStrideBytes * height, candidate.count == original.count,
          oldDepth.count == strideBytes * height, newDepth.count == oldDepth.count else {
        throw PreviewError("A comparison did not exercise the split ray output")
    }
    return original.withUnsafeBytes { before in
        candidate.withUnsafeBytes { after in
            oldDepth.withUnsafeBytes { old in
                newDepth.withUnsafeBytes { new in
                    var gained = 0, lost = 0, gainedWithChangedDepth = 0
                    for y in 0..<height {
                        for x in 0..<width {
                            let alpha = y * rayStrideBytes + x * 8 + 6
                            let depth = y * strideBytes + x * 4
                            let wasWritten = Float16(bitPattern: before.loadUnaligned(fromByteOffset: alpha, as: UInt16.self)) > 0.5
                            let isWritten = Float16(bitPattern: after.loadUnaligned(fromByteOffset: alpha, as: UInt16.self)) > 0.5
                            if isWritten && !wasWritten {
                                gained += 1
                                if old.loadUnaligned(fromByteOffset: depth, as: UInt32.self) != new.loadUnaligned(fromByteOffset: depth, as: UInt32.self) {
                                    gainedWithChangedDepth += 1
                                }
                            }
                            if wasWritten && !isWritten { lost += 1 }
                        }
                    }
                    return (gained, lost, gainedWithChangedDepth)
                }
            }
        }
    }
}

func nearerDepthPixels(old: Data, new: Data) -> Int {
    precondition(old.count == new.count && old.count % 4 == 0)
    return old.withUnsafeBytes { old in
        new.withUnsafeBytes { new in
            Swift.stride(from: 0, to: old.count, by: 4).reduce(into: 0) { count, offset in
                let before = old.loadUnaligned(fromByteOffset: offset, as: Float.self)
                let after = new.loadUnaligned(fromByteOffset: offset, as: Float.self)
                if after < before { count += 1 }
            }
        }
    }
}

func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
let compareCutouts = env["BOO_PART7_COMPARE_CUTOUT"] == "1"
let samples = compareCutouts ? [105, 154, 175, 197, 250] : [154, 250, 105, 175, 154]
for (index, seconds) in samples.enumerated() {
    try autoreleasepool {
        let timeline = UInt64(index + 1), frame = UInt64(seconds * 48000)
        director.beginSeek(timeline)
        let cameraGate = FilmSharedCamera()
        cameraGate.beginSeek(timeline)
        func inputs(_ index: Int, _ sample: UInt64) throws -> (FilmLiveSceneResult, FilmSharedCameraSnapshot) {
            let values = bands[seconds]![index]
            var band = FilmAudioBandSnapshot()
            band.rms = values[0]; band.low = values[1]; band.mid = values[2]; band.high = values[3]
            band.frameCount = 800; band.sequence = UInt64(index + 1); band.filmFrameStart = sample
            band.hostTime = mach_absolute_time(); band.timelineSequence = timeline
            var scene = director.updateFrame(sample, timelineSequence: timeline, timingValid: true, dtSeconds: 1 / 60,
                                             paused: false, muted: false, reducedFlash: false, midnight: false, hasBands: true,
                                             bands: band, width: UInt32(width), height: UInt32(height), motionScale: 1,
                                             quality: 1, effectsDetail: 1, scalarTensor: false)
            var camera = FilmSharedCameraSnapshot()
            try cameraGate.resolve(&scene, frame: sample, timeline: timeline, width: UInt32(width), height: UInt32(height), out: &camera)
            return (scene, camera)
        }
        for warm in 0..<8 {
            let sample = frame - UInt64((8 - warm) * 800)
            let (scene, _) = try inputs(warm, sample)
            _ = try render(graph, frame: sample, timeline: timeline, live: scene)
        }
        let (live, camera) = try inputs(8, frame)
        guard !live.seeking.boolValue else { throw PreviewError("Missing moving-frame inputs at \(seconds)s") }
        let deadline = Date().addingTimeInterval(15)
        while !graph.prefetchOriginalRay(sample: Int64(frame), timeline: timeline, live: live, camera: camera) {
            guard Date() < deadline else { throw PreviewError("Timed out waiting for exact ray snapshot at \(seconds)s") }
            Thread.sleep(forTimeInterval: 0.002)
        }
        _ = try render(graph, frame: frame, timeline: timeline, live: live)
        let baseline = try render(graph, frame: frame, timeline: timeline, live: live)
        let repeatFrame = try render(graph, frame: frame, timeline: timeline, live: live)
        guard baseline.color == repeatFrame.color && baseline.depth == repeatFrame.depth && baseline.coverage == repeatFrame.coverage && baseline.marker == 1 else {
            throw PreviewError("Original control was not repeatable at \(seconds)s (four-path marker \(baseline.marker))")
        }
        if compareCutouts {
            let imagePair = env["BOO_PART7_CAPTURE_IMAGES"] == "1" && (seconds == 154 || seconds == 197)
            if imagePair { _ = try capture(target, "cutout-\(seconds)-masked", true) }
            let solid = try render(graph, frame: frame, timeline: timeline, live: live, solidCutouts: true)
            if imagePair { _ = try capture(target, "cutout-\(seconds)-solid", true) }
            let recovered = try render(graph, frame: frame, timeline: timeline, live: live)
            guard solid.marker == 1, !graph.originalRayStatus.contains("exact current TLAS"),
                  recovered.color == baseline.color, recovered.depth == baseline.depth, recovered.coverage == baseline.coverage else {
                throw PreviewError("The cutout comparison did not recover its exact masked baseline")
            }
            let coverage = try coverageChanges(solid.coverage, baseline.coverage, oldDepth: solid.depth, newDepth: baseline.depth)
            let depthChanged = difference(solid.depth, baseline.depth)
            let nearer = nearerDepthPixels(old: solid.depth, new: baseline.depth)
            guard nearer == 0 && coverage.lost == 0 else {
                throw PreviewError("Removing transparent fragments added nearer depth or lost ray pixels at \(seconds)s")
            }
            try log(["width": width, "height": height, "seconds": seconds, "frame": frame, "timeline": timeline,
                     "oldSolidDepth": hash(solid.depth), "newMaskedDepth": hash(baseline.depth),
                     "oldSolidColor": hash(solid.color), "newMaskedColor": hash(baseline.color),
                     "depthChangedPixels": depthChanged, "finalChangedPixels": difference(solid.color,baseline.color),
                     "sourceRayPixelsGained": coverage.gained, "sourceRayPixelsLost": coverage.lost,
                     "sourceRayPixelsGainedWithChangedDepth": coverage.gainedWithChangedDepth,
                     "nearerDepthPixels": nearer, "exactRecovery": true])
            print("PASS alpha cutout \(seconds)s, depth changes \(depthChanged), rays +\(coverage.gained)/-\(coverage.lost)")
            fflush(stdout)
            return
        }
        if env["BOO_PART7_COMPARE_IRIS"] == "1" {
            let neutral = try render(graph, frame: frame, timeline: timeline, live: live, neutralIris: true)
            let recovered = try render(graph, frame: frame, timeline: timeline, live: live)
            guard neutral.marker == 1, baseline.marker == 1, !graph.originalRayStatus.contains("exact current TLAS"),
                  recovered.color == baseline.color, recovered.depth == baseline.depth, recovered.coverage == baseline.coverage else {
                throw PreviewError("The fixed-camera iris comparison did not recover its live baseline")
            }
            let coverage = try coverageChanges(neutral.coverage, baseline.coverage,
                                               oldDepth: neutral.depth, newDepth: baseline.depth)
            let depthChanged = difference(neutral.depth, baseline.depth)
            if seconds == 250 {
                guard depthChanged == 0 && neutral.color == baseline.color else {
                    throw PreviewError("The inactive iris changed this frame")
                }
            }
            try log(["width": width, "height": height, "seconds": seconds, "frame": frame, "timeline": timeline,
                     "oldNeutralDepth": hash(neutral.depth), "newLiveDepth": hash(baseline.depth),
                     "oldNeutralColor": hash(neutral.color), "newLiveColor": hash(baseline.color),
                     "depthChangedPixels": depthChanged, "finalChangedPixels": difference(neutral.color,baseline.color),
                     "sourceRayPixelsGained": coverage.gained, "sourceRayPixelsLost": coverage.lost,
                     "sourceRayPixelsGainedWithChangedDepth": coverage.gainedWithChangedDepth,
                     "liveIrisAngle": live.irisAngle, "oldIrisAngle": 0.5, "exactRecovery": true])
            print("PASS iris alignment \(seconds)s, depth changes \(depthChanged), rays +\(coverage.gained)/-\(coverage.lost)")
            fflush(stdout)
            return
        }
        let candidate = try render(graph, frame: frame, timeline: timeline, live: live, candidate: true)
        let corrupted = try render(graph, frame: frame, timeline: timeline, live: live, candidate: true, corrupt: true)
        guard corrupted.status == "retained", corrupted.color == baseline.color, corrupted.depth == baseline.depth, corrupted.coverage == baseline.coverage else {
            throw PreviewError("Corrupt geometry failed to retain the complete original graph")
        }
        var rollback = false
        if seconds == 250 {
            guard candidate.status == "retained", candidate.color == baseline.color, candidate.depth == baseline.depth, candidate.coverage == baseline.coverage else {
                throw PreviewError("Inactive Taipei part was not retained")
            }
        } else {
            guard candidate.status == "source", candidate.marker == 1 else {
                throw PreviewError("Confirmed Taipei part did not render through the source graph at \(seconds)s: \(candidate.status)")
            }
            let restored = try render(graph, frame: frame, timeline: timeline, live: live, candidate: true, fail: true)
            let mood = FilmDirectorMood(lightTension: live.lightTension, bloom: live.bloom, spectralShift: live.spectralShift)
            let control = try render(fallback, frame: frame, timeline: timeline, live: nil, moodOverride: mood)
            rollback = restored.status == "restored" && restored.color == control.color &&
                restored.depth == control.depth && restored.coverage == nil && restored.marker == -1
            guard rollback else { throw PreviewError("Failure after source draw did not restore the complete fallback") }
        }
        let coverage = try coverageChanges(baseline.coverage, candidate.coverage,
                                           oldDepth: baseline.depth, newDepth: candidate.depth)
        guard coverage.lost == 0 && coverage.gained == coverage.gainedWithChangedDepth else {
            throw PreviewError("Unexpected ray coverage change at \(seconds)s: \(coverage)")
        }
        try log(["width": width, "height": height, "seconds": seconds, "frame": frame, "timeline": timeline, "marker": candidate.marker,
                 "mode": candidate.status, "finalChangedPixels": difference(baseline.color, candidate.color),
                 "depthChangedPixels": difference(baseline.depth, candidate.depth),
                 "sourceRayPixelsGained": coverage.gained, "sourceRayPixelsLost": coverage.lost,
                 "sourceRayPixelsGainedWithChangedDepth": coverage.gainedWithChangedDepth,
                 "baselineColor": hash(baseline.color), "candidateColor": hash(candidate.color),
                 "baselineDepth": hash(baseline.depth), "candidateDepth": hash(candidate.depth),
                 "repeatExact": true, "corruptRetained": true, "forcedRollbackExact": seconds == 250 ? NSNull() : rollback as Any])
        print("PASS part 7 \(seconds)s, \(candidate.status), depth changes \(difference(baseline.depth, candidate.depth)), rays +\(coverage.gained)/-\(coverage.lost)")
        fflush(stdout)
    }
}
try stream.close()
