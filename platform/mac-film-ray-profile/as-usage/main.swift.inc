func compareUsage(width: Int, height: Int) throws {
    let director = try FilmLiveScene(cuePath: assets.appendingPathComponent("cues/film_360s.json").path, modelPath: model)
    let cameraGate = FilmSharedCamera()
    let graphs = try [false, true].map { preferIntersection in
        setenv("BOO_PROFILE_AS_POLICY", preferIntersection ? "1" : "0", 1)
        let graph = try TaipeiPipeline(libraryURL: lib, useNeuralCaustics: true, assetRoot: assets)
        guard graph.usesNeuralCaustics, graph.originalPathLevel == 3 else {
            throw PreviewError("Original High path and neural field are required")
        }
        return graph
    }
    unsetenv("BOO_PROFILE_AS_POLICY")
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
    descriptor.usage = [.renderTarget, .shaderRead]
    descriptor.storageMode = .shared
    guard let target = graphs[0].device.makeTexture(descriptor: descriptor) else { throw PreviewError("No comparison target") }
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .dontCare
    pass.colorAttachments[0].storeAction = .store

    func readPixels() -> Data {
        var result = Data(count: width * height * 4)
        result.withUnsafeMutableBytes {
            target.getBytes($0.baseAddress!, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        return result
    }

    func delta(_ first: Data, _ second: Data) -> [String: Int] {
        var changed = 0, peak = 0, sum = 0
        if first != second {
            for (a, b) in zip(first, second) {
                let difference = abs(Int(a) - Int(b))
                changed += difference != 0 ? 1 : 0
                peak = max(peak, difference)
                sum += difference
            }
        }
        return ["changedBytes": changed, "maxDifference": peak, "sumDifference": sum]
    }

    func draw(_ graph: TaipeiPipeline, _ live: FilmLiveSceneResult, report: String? = nil) throws -> [String: Any] {
        guard let command = graph.queue.makeCommandBuffer() else { throw PreviewError("No command buffer") }
        let stages = report.map { dest.appendingPathComponent($0 + "-stages.json").path }
        let receipt = report.map { dest.appendingPathComponent($0 + "-atlas.json").path }
        if let stages, let receipt {
            BooProfBegin(command, stages)
            setenv("BOO_PROFILE_AS_RECEIPT", receipt, 1)
        }
        defer { unsetenv("BOO_PROFILE_AS_RECEIPT") }
        let mood = FilmDirectorMood(lightTension: live.lightTension, bloom: live.bloom, spectralShift: live.spectralShift)
        try graph.encode(command, to: pass, seconds: Float(Double(live.frame) / 48000), filmSample: Int64(live.frame),
                         filmTimeline: live.timeline, directorMood: mood, liveScene: live)
        let evidence = graph.originalPathEvidence
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed, command.gpuEndTime > command.gpuStartTime else {
            throw PreviewError("GPU command did not finish with timing")
        }
        guard let stages, let receipt else { return [:] }
        guard graph.originalRayEncoded, graph.sourceSpatialEncoded, let evidence, evidence.fourPathMarker(for: command) == 1 else {
            throw PreviewError("Missing source High path or spatial resolve: \(graph.originalRayStatus)")
        }
        BooProfEnd(command)
        let timing = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: stages)))
        let atlas = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: receipt)))
        return ["timing": timing, "atlas": atlas, "queries": evidence.queryCount(forCommand: command),
                "glass": graph.originalGlassStatus, "particles": String(describing: graph.particleStatus)]
    }

    for seconds in [154, 250] {
        let sequence = UInt64(seconds)
        director.beginSeek(sequence)
        cameraGate.beginSeek(sequence)
        func sample(_ index: Int) throws -> (FilmLiveSceneResult, FilmSharedCameraSnapshot) {
            let frame = UInt64(seconds * 48000 + (index - 8) * 800)
            let values = bands[seconds]![index]
            var audio = FilmAudioBandSnapshot()
            audio.rms = values[0]; audio.low = values[1]; audio.mid = values[2]; audio.high = values[3]
            audio.filmFrameStart = frame; audio.hostTime = mach_absolute_time(); audio.frameCount = 800
            audio.sequence = UInt64(index + 1); audio.timelineSequence = sequence
            var live = director.updateFrame(frame, timelineSequence: sequence, timingValid: true, dtSeconds: 1 / 60,
                paused: false, muted: false, reducedFlash: false, midnight: false, hasBands: true, bands: audio,
                width: UInt32(width), height: UInt32(height), motionScale: 1, quality: 1, effectsDetail: 1, scalarTensor: false)
            var camera = FilmSharedCameraSnapshot()
            try cameraGate.resolve(&live, frame: frame, timeline: sequence, width: UInt32(width), height: UInt32(height), out: &camera)
            return (live, camera)
        }

        for index in 0..<7 {
            let (live, _) = try sample(index)
            for graph in graphs { _ = try draw(graph, live) }
        }
        let (first, camera) = try sample(7)
        guard first.valid.boolValue, !first.seeking.boolValue else { throw PreviewError("Unsettled live source inputs") }
        for graph in graphs {
            let deadline = ticks() + 25
            while !graph.prefetchOriginalRay(sample: Int64(first.frame), timeline: sequence, live: first, camera: camera) {
                guard ticks() < deadline else { throw PreviewError("Exact initial ray scene unavailable: \(graph.originalRayStatus)") }
                Thread.sleep(forTimeInterval: 0.002)
            }
            _ = try draw(graph, first)
        }
        for index in 8..<16 {
            try autoreleasepool {
                let (live, camera) = try sample(index)
                let label = "\(height)-\(seconds)-\(index)"
                var images = [Data(), Data()]
                var results = [[String: Any](), [String: Any]()]
                for policy in index.isMultiple(of: 2) ? [0, 1] : [1, 0] {
                    results[policy] = try draw(graphs[policy], live, report: "\(label)-\(policy)")
                    let atlas = results[policy]["atlas"] as? [String: Any]
                    guard atlas?["preferIntersection"] as? Bool == (policy == 1),
                          (atlas?["currentBuildBytes"] as? Int ?? 0) > 0 else {
                        throw PreviewError("Expected the selected BLAS policy and a fresh same-command TLAS")
                    }
                    images[policy] = readPixels()
                }
                let control = try draw(graphs[0], live, report: label + "-repeat")
                let repeated = readPixels()
                let rebuiltDelta = delta(images[0], repeated)
                let policyDelta = delta(images[0], images[1])
                var published = [String: Any]()
                if rebuiltDelta["changedBytes"] != 0 || policyDelta["changedBytes"] != 0 {
                    let deadline = ticks() + 12
                    let graph = graphs[0]
                    while !graph.prefetchOriginalRay(sample: Int64(live.frame), timeline: sequence, live: live, camera: camera) {
                        guard ticks() < deadline else { throw PreviewError("Could not prepare the shared-TLAS repeat") }
                        Thread.sleep(forTimeInterval: 0.002)
                    }
                    let a = try draw(graph, live, report: label + "-published-a")
                    let firstPublished = readPixels()
                    let b = try draw(graph, live, report: label + "-published-b")
                    let secondPublished = readPixels()
                    let aAtlas = a["atlas"] as? [String: Any]
                    let bAtlas = b["atlas"] as? [String: Any]
                    guard aAtlas?["currentBuildBytes"] as? Int == 0, bAtlas?["currentBuildBytes"] as? Int == 0 else {
                        throw PreviewError("Shared snapshot repeat rebuilt the TLAS")
                    }
                    published = ["delta": delta(firstPublished, secondPublished),
                                 "fromCurrent": delta(images[0], firstPublished),
                                 "hashes": [firstPublished, secondPublished].map { SHA256.hash(data: $0).description },
                                 "queries": [a["queries"], b["queries"]]]
                }
                try log(["width": width, "height": height, "seconds": seconds, "frame": live.frame,
                         "pair": index - 8, "defaultRepeatExact": images[0] == repeated, "rebuiltDelta": rebuiltDelta,
                         "policyDelta": policyDelta, "published": published,
                         "hashes": [images[0], images[1], repeated].map { SHA256.hash(data: $0).description },
                         "results": results, "control": control])
            }
        }
        print("Paired BLAS descriptor policies at \(width)x\(height), \(seconds)s")
        fflush(stdout)
    }
}

try autoreleasepool { try compareUsage(width: 640, height: 360) }
try autoreleasepool { try compareUsage(width: 2560, height: 1440) }
try stream.close()
