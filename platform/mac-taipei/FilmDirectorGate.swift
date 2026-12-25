import CoreML
import Metal

private func requireDirector(_ condition: Bool, _ message: String) throws {
    if !condition { throw PreviewError("Madame N gate: \(message)") }
}

// Independent FP32 evaluator for the four MatMul + Add pairs, in the
// original OpenVINO BIN's input-major order. Offsets are in floats.
private func directorReference(_ input: [Float], _ weights: [Float]) -> [Float] {
    func affine(_ values: [Float], _ count: Int, _ offset: Int) -> [Float] {
        var out = [Float](repeating: 0, count: count)
        for i in values.indices {
            for j in 0..<count { out[j] += values[i] * weights[offset + i * count + j] }
        }
        for j in 0..<count { out[j] += weights[offset + values.count * count + j] }
        return out
    }
    let first = affine(input, 64, 0).map { max(0, $0) }
    let second = affine(first, 32, 1088).map { max(0, $0) }
    let logits = affine(second, 5, 3168)
    let peak = logits.max()!
    let exponents = logits.map { exp($0 - peak) }
    let sum = exponents.reduce(0, +)
    return exponents.map { $0 / sum } + affine(second, 5, 3333).map { 1 / (1 + exp(-$0)) }
}

private func checkDirectorModel(_ url: URL, _ source: URL) throws {
    let bytes = try Data(contentsOf: source)
    try requireDirector(bytes.count == 13992, "source weight count")
    let weights = bytes.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    let model = try MadameN(url: url)
    let planComplete = DispatchSemaphore(value: 0)
    Task.detached {
        defer { planComplete.signal() }
        do {
            let plan = try await MLComputePlan.load(contentsOf: url, configuration: MadameN.configuration())
            if case .neuralNetwork(let network) = plan.modelStructure {
                var devices: [String: Int] = [:]
                for layer in network.layers {
                    let device: String
                    switch plan.deviceUsage(for: layer)?.preferred {
                    case .cpu: device = "CPU"
                    case .neuralEngine: device = "Neural Engine"
                    case .gpu: device = "GPU"
                    default: device = "unknown"
                    }
                    devices[device, default: 0] += 1
                }
                print("Preferred devices by layer (plan only): \(devices)")
            }
        } catch { print("Device plan unavailable: \(error)") }
    }
    try requireDirector(planComplete.wait(timeout: .now() + 15) == .success, "compute plan timeout")
    var seed: UInt64 = 266203
    func random() -> Float {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Float(seed >> 40) / 16777216
    }
    func category(_ a: [Float]) -> Int { (1..<5).reduce(0) { a[$1] > a[$0] ? $1 : $0 } }
    var peak: Float = 0
    var mismatch = 0, timings = [Double]()
    for i in 0..<1024 {
        try autoreleasepool {
            var features = (0..<16).map { _ in random() }
            features[6] = Float(i % 7) / 6
            for j in 7...9 { features[j] = features[j] < 0.5 ? 0 : 1 }
            if i < 2 { features = [Float](repeating: Float(i), count: 16) }
            let expected = directorReference(features, weights)
            let start = ProcessInfo.processInfo.systemUptime
            let actual = try model.predict(features)
            timings.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
            if category(expected) != category(actual) { mismatch += 1 }
            for j in expected.indices { peak = max(peak, abs(actual[j] - expected[j])) }
        }
    }
    print(String(format: "Core ML vs FP32 BIN: 1024 vectors, max %.9g, %d category mismatches, prediction p95 %.3f ms",
                 peak, mismatch, timings.sorted()[972]))
    try requireDirector(peak <= 0.002 && mismatch == 0, "model fidelity")
    var bad = [Float](repeating: 0.2, count: 10)
    bad[9] = .nan
    try requireDirector(!MadameN.valid(bad) && !MadameN.valid(Array(repeating: 0, count: 10)), "invalid sample")
}

private func waitForDirector(_ director: FilmDirector) throws {
    let start = ProcessInfo.processInfo.systemUptime
    let deadline = start + 10
    while director.isBusy, ProcessInfo.processInfo.systemUptime < deadline { Thread.sleep(forTimeInterval: 0.001) }
    try requireDirector(!director.isBusy, "worker timeout after \(ProcessInfo.processInfo.systemUptime - start)s")
}

private func checkDirectorLifetime(url: URL, seed: UInt64) throws {
    let queue = DispatchQueue(label: "boo.director.gate")
    let director = FilmDirector(url: url, seed: seed, worker: queue)
    func step(_ t: Double, _ now: Double, _ edition: FilmEdition = .family) -> FilmDirector.Mood? {
        director.evaluate(seconds: t, edition: edition, envelope: 0.4, playing: true, now: now)
    }
    queue.suspend()
    let cold = step(154, 0)
    let busy = director.isBusy
    director.reset()
    let stale = step(175, 0.25)
    queue.resume()
    try waitForDirector(director)
    try requireDirector(cold == nil && busy && stale == nil && director.completed == 0, "seek during prediction")
    let loading = step(175, 1)
    try waitForDirector(director)
    try requireDirector(loading == nil && director.completed == 1, "warmup")
    let active = step(175.016, 1.016)
    try requireDirector(active != nil && !director.isBusy, "5 Hz limit")
    let held = director.evaluate(seconds: 175.016, edition: .family, envelope: nil, playing: false, now: 1.02)
    try requireDirector(held == active && director.completed == 1, "pause")
    let expired = step(175.032, 2.1)
    try requireDirector(expired?.inferred == false && abs((expired?.iris ?? 2) - (active?.iris ?? 0)) < 0.1,
                        "expired prediction must ease back without credit")
    try waitForDirector(director)
    try requireDirector(step(175.048, 2.12, .midnight) == nil, "edition reset")
    try waitForDirector(director)
    _ = step(244.99, 3)
    try waitForDirector(director)
    try requireDirector(step(244.995, 3.01)?.inferred == true, "approach to locked cue")
    let cut = director.evaluate(seconds: 245, edition: .family, envelope: nil, playing: false, now: 3.02)
    try requireDirector(cut == nil && !director.isBusy, "pause at locked cut")
    print("PASS: seek with work in flight, 5 Hz limit, pause, expiry, edition and cue reset")
}

func runDirectorGate(_ film: FilmRenderer) throws {
    let url = film.resourcesURL.appendingPathComponent("MadameN.mlmodelc")
    try checkDirectorModel(url, film.resourcesURL.appendingPathComponent("madame_n_director.bin"))
    try checkDirectorLifetime(url: url, seed: film.seed)
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 640, height: 360, mipmapped: false)
    desc.storageMode = .shared
    desc.usage = .renderTarget
    guard let target = film.pipeline.device.makeTexture(descriptor: desc) else { throw PreviewError("Director gate target.") }
    func render(_ seconds: Double, _ director: FilmDirector?, live: FilmLiveControls? = FilmLiveControls()) throws -> [UInt8] {
        director?.timeForGate = seconds
        film.director = director
        defer { film.director = nil }
        guard let cmd = film.pipeline.queue.makeCommandBuffer() else { throw PreviewError("Director gate command.") }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        try film.encodeFilmRaster(cmd, to: pass, filmSeconds: seconds, live: live)
        cmd.commit()
        cmd.waitUntilCompleted()
        try requireDirector(cmd.status == .completed, "GPU failure at \(seconds)")
        var pixels = [UInt8](repeating: 0, count: 640 * 360 * 4)
        pixels.withUnsafeMutableBytes {
            target.getBytes($0.baseAddress!, bytesPerRow: 640 * 4, from: MTLRegionMake2D(0, 0, 640, 360), mipmapLevel: 0)
        }
        return pixels
    }
    let missing = FilmDirector(url: url.deletingLastPathComponent().appendingPathComponent("missing.mlmodelc"), seed: film.seed)
    let baseline = try render(154, nil)
    _ = try render(154, missing)
    try waitForDirector(missing)
    let fallback = try render(154, missing)
    try requireDirector(fallback == baseline && missing.status == .unavailable, "missing model fallback")

    let director = FilmDirector(url: url, seed: film.seed)
    var positive = 0
    for t: Double in [20, 38, 46, 75, 82, 105, 154, 175, 197, 225, 245, 250, 274.9, 275, 295, 350] {
        try autoreleasepool {
            let expected = try render(t, nil)
            let first = try render(t, director)
            try requireDirector(first == expected, "discontinuity at \(t)")
            try waitForDirector(director)
            let actual = try render(t, director)
            let enabled = ![20.0, 82, 245, 250, 274.9, 295, 350].contains(t)
            try requireDirector(director.status == (enabled ? .active : .scripted), "status at \(t): \(director.status)")
            var changed = 0
            for i in stride(from: 0, to: actual.count, by: 4) where actual[i..<i+3] != expected[i..<i+3] { changed += 1 }
            print("t=\(t) \(director.status) | changed pixels \(changed)/230400")
            // The long flights are authored to the frame: the director runs, but may not move their camera.
            if [75.0, 105, 197].contains(t) { try requireDirector(changed == 0, "authored flight at \(t)") }
            else if enabled { positive += changed > 0 ? 1 : 0 }
            else { try requireDirector(changed == 0, "protected frame at \(t)") }
            if t == 154 {
                let offline = try render(t, director, live: nil)
                try requireDirector(offline == expected, "reference path affected")
                var held = FilmLiveControls()
                held.directorPlaying = false
                let frozen = try render(t, director, live: held)
                try requireDirector(frozen == actual, "held output changed")
            }
        }
    }
    try requireDirector(positive == 6, "only \(positive)/6 director-responsive shots changed")
    print("PASS: live Metal graph, protected cue, exact reference and scripted fallback")
    try checkMovingDirector(film, director: director)
}

// Real time, for the frames and for the age of a prediction, and after the warm-up no frame waits for the model: one too
// slow for playback fails every attempt. Another program holding the Mac up costs one attempt.
private func checkMovingDirector(_ film: FilmRenderer, director: FilmDirector) throws {
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 2560, height: 1440, mipmapped: false)
    desc.storageMode = .private
    desc.usage = .renderTarget
    guard let target = film.pipeline.device.makeTexture(descriptor: desc) else { throw PreviewError("Moving director target.") }
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .dontCare
    pass.colorAttachments[0].storeAction = .store
    film.director = director
    defer { film.director = nil }
    director.timeForGate = nil
    for attempt in 1...3 {
        try waitForDirector(director)
        director.reset()
        _ = director.evaluate(seconds: 154, edition: film.edition, envelope: 0.5, playing: true)
        try waitForDirector(director)
        var timings = [Double]()
        var active = 0, scaled = 0
        let before = director.completed
        for i in 0..<90 {
            try autoreleasepool {
                guard let cmd = film.pipeline.queue.makeCommandBuffer() else { throw PreviewError("Moving director command.") }
                let start = ProcessInfo.processInfo.systemUptime
                let seconds = 154 + Double(i) / 60
                var live = FilmLiveControls()
                live.directorEnvelope = 0.5 + 0.4 * sin(Float(i) / 15)
                let state = try film.encodeFilmRaster(cmd, to: pass, filmSeconds: seconds, live: live)
                cmd.commit()
                cmd.waitUntilCompleted()
                try requireDirector(cmd.status == .completed, "moving frame \(i)")
                let ms = (cmd.gpuEndTime - cmd.gpuStartTime) * 1000
                if i >= 30 {
                    timings.append(ms)
                    if director.status == .active { active += 1 }
                    if film.demoMesh?.lastFrameScaled == true {
                        scaled += 1
                    }
                }
                film.recordFilmGpuTime(sceneID: state.id, outputHeight: 1440, gpuMs: ms)
                let remaining = start + 1.0 / 60 - ProcessInfo.processInfo.systemUptime
                if remaining > 0 { Thread.sleep(forTimeInterval: remaining) }
            }
        }
        let completed = director.completed - before
        print(String(format: "Moving 1440p: %d predictions over 90 frames, %d/60 active, %d/60 MetalFX, GPU p95 %.2f ms",
                     completed, active, scaled, timings.sorted()[56]))
        if active == 60 && completed >= 5 {
            print("PASS: moving prediction coverage on attempt \(attempt)")
            return
        }
        try requireDirector(attempt < 3, "moving prediction coverage: \(active)/60 active, \(completed) predictions")
    }
}
