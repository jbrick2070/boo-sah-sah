func compareSchedules(width: Int, height: Int) throws {
    let graph = try TaipeiPipeline(libraryURL: lib, useNeuralCaustics: true, assetRoot: assets)
    guard graph.usesNeuralCaustics, graph.originalPathLevel == 3 else { throw PreviewError("Requested High path graph unavailable") }
    let director = try FilmLiveScene(cuePath: assets.appendingPathComponent("cues/film_360s.json").path, modelPath: model)
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
    descriptor.usage = [.renderTarget, .shaderRead]
    descriptor.storageMode = .shared
    guard let target = graph.device.makeTexture(descriptor: descriptor) else { throw PreviewError("No ray scheduling target") }
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .dontCare
    pass.colorAttachments[0].storeAction = .store

    func draw(_ live: FilmLiveSceneResult, measureAt stem: String? = nil, replay: Bool = false) throws -> Int {
        guard let command = graph.queue.makeCommandBuffer() else { throw PreviewError("No ray scheduling command") }
        if let stem {
            if replay { setenv("BOO_PATH_REPLAY_OUTPUT", dest.appendingPathComponent(stem + "-replay.json").path, 1) }
            BooProfBegin(command, dest.appendingPathComponent(stem + "-timings.json").path)
        }
        defer { unsetenv("BOO_PATH_REPLAY_OUTPUT") }
        let mood = FilmDirectorMood(lightTension: live.lightTension, bloom: live.bloom, spectralShift: live.spectralShift)
        try graph.encode(command, to: pass, seconds: Float(Double(live.frame) / 48000), filmSample: Int64(live.frame),
                         filmTimeline: live.timeline, directorMood: mood, liveScene: live)
        let evidence = graph.originalPathEvidence
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else { throw PreviewError("GPU failed: \(String(describing: command.error))") }
        if stem != nil { BooProfEnd(command) }
        return evidence?.fourPathMarker(for: command) ?? -1
    }

    func pixels() -> Data {
        var data = Data(count: width * height * 4)
        data.withUnsafeMutableBytes {
            target.getBytes($0.baseAddress!, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        return data
    }

    for seconds in [154, 250] {
        try autoreleasepool {
            let seq = UInt64(seconds)
            let cameraGate = FilmSharedCamera()
            cameraGate.beginSeek(seq)
            director.beginSeek(seq)
            func sample(_ index: Int) throws -> (FilmLiveSceneResult, FilmSharedCameraSnapshot) {
                let frame = UInt64(seconds * 48000 + (index - 8) * 800)
                let values = bands[seconds]![index]
                var audio = FilmAudioBandSnapshot()
                audio.rms = values[0]; audio.low = values[1]; audio.mid = values[2]; audio.high = values[3]
                audio.filmFrameStart = frame; audio.hostTime = mach_absolute_time(); audio.frameCount = 800
                audio.sequence = UInt64(index + 1); audio.timelineSequence = seq
                var live = director.updateFrame(frame, timelineSequence: seq, timingValid: true, dtSeconds: 1 / 60,
                    paused: false, muted: false, reducedFlash: false, midnight: false, hasBands: true, bands: audio,
                    width: UInt32(width), height: UInt32(height), motionScale: 1, quality: 1, effectsDetail: 1, scalarTensor: false)
                var camera = FilmSharedCameraSnapshot()
                try cameraGate.resolve(&live, frame: frame, timeline: seq, width: UInt32(width), height: UInt32(height), out: &camera)
                return (live, camera)
            }
            for warm in 0..<8 {
                let (live, _) = try sample(warm)
                _ = try draw(live)
            }
            let (live, camera) = try sample(8)
            let deadline = Date().addingTimeInterval(18)
            while !graph.prefetchOriginalRay(sample: Int64(live.frame), timeline: seq, live: live, camera: camera) {
                guard Date() < deadline else { throw PreviewError("Missing exact TLAS at \(seconds)s") }
                Thread.sleep(forTimeInterval: 0.002)
            }
            guard try draw(live) == 1, graph.sourceSpatialEncoded, !graph.originalRayStatus.contains("exact current TLAS") else {
                throw PreviewError("Missing source High path control: \(graph.originalRayStatus)")
            }
            let reference = pixels()
            let stem = "\(height)-\(seconds)"
            if getenv("BOO_PATH_REUSE") != nil {
                _ = try draw(live, measureAt: stem + "-warm", replay: true)
                for index in 0..<4 {
                    var reports = [String: Any]()
                    for reuse in index.isMultiple(of: 2) ? [false, true] : [true, false] {
                        let name = reuse ? "reuse" : "original"
                        let trial = "\(stem)-\(index)-\(name)"
                        guard try draw(live, measureAt: trial, replay: reuse) == 1,
                              graph.sourceSpatialEncoded, !graph.originalRayStatus.contains("exact current TLAS") else {
                            throw PreviewError("Path reuse test lost the High path marker or shared TLAS")
                        }
                        let image = pixels()
                        var receipt = [String: Any]()
                        if reuse {
                            let stats = try Data(contentsOf: dest.appendingPathComponent(trial + "-replay.json"))
                            guard let counters = try JSONSerialization.jsonObject(with: stats) as? [String: Any],
                                  (counters["reused"] as? Int ?? 0) > 0 else {
                                throw PreviewError("No guarded path reuse")
                            }
                            receipt = counters
                        }
                        let timings = try Data(contentsOf: dest.appendingPathComponent(trial + "-timings.json"))
                        reports[name] = [
                            "imageHash": SHA256.hash(data: image).description,
                            "changedFinalBytes": zip(reference, image).filter { $0 != $1 }.count,
                            "counts": receipt,
                            "timings": try JSONSerialization.jsonObject(with: timings)
                        ]
                    }
                    try log(["width": width, "height": height, "seconds": seconds, "filmSample": live.frame,
                             "pair": index, "referenceHash": SHA256.hash(data: reference).description, "reports": reports])
                }
                print("Path reuse \(width)x\(height) at \(seconds)s: four matched pairs")
                fflush(stdout)
                return
            }
            guard try draw(live, measureAt: stem, replay: true) == 1, graph.sourceSpatialEncoded, !graph.originalRayStatus.contains("exact current TLAS") else {
                throw PreviewError("Path scheduling test lost the High path marker or shared TLAS")
            }
            let captured = pixels()
            let stats = try Data(contentsOf: dest.appendingPathComponent(stem + "-replay.json"))
            guard let receipt = try JSONSerialization.jsonObject(with: stats) as? [String: Any],
                  let perPixel = receipt["perPixel"] as? [String: Any], (perPixel["activePixels"] as? Int ?? 0) > 0 else {
                throw PreviewError("No valid GPU path capture")
            }
            let changed = zip(reference, captured).filter { $0 != $1 }.count
            try log(["width": width, "height": height, "seconds": seconds, "filmSample": live.frame, "fourPathMarker": true,
                     "sameOriginalFrame": changed == 0, "changedFinalBytes": changed,
                     "referenceHash": SHA256.hash(data: reference).description,
                     "captureHash": SHA256.hash(data: captured).description, "scheduling": receipt])
            print("Path scheduling \(width)x\(height) at \(seconds)s: \(changed) capture image bytes changed")
            fflush(stdout)
        }
    }
}

try compareSchedules(width: 640, height: 360)
try compareSchedules(width: 2560, height: 1440)
try stream.close()
