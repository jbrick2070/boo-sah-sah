import CoreVideo
import Metal
import Foundation

private func checkCodec(_ condition: Bool, _ message: String) throws {
    if !condition { throw PreviewError("Film codec gate: \(message)") }
}

private func checkFullFrame(_ frame: FilmCodec.Frame, _ capture: FilmMeshRenderer.GateCapture) throws {
    let pixel = frame.output.pixel
    try checkCodec(CVPixelBufferLockBaseAddress(pixel, .readOnly) == kCVReturnSuccess, "decoded read lock")
    defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
    guard let data = CVPixelBufferGetBaseAddress(pixel)?.assumingMemoryBound(to: UInt8.self) else {
        throw PreviewError("Film codec gate: decoded image unavailable.")
    }
    let stride = CVPixelBufferGetBytesPerRow(pixel)
    var peak = 0, error = 0.0
    for y in 0..<720 {
        for x in 0..<1280 {
            let i = y * 1280 + x
            let word = capture.canvasClean[i]
            for c in 0..<3 {
                let decoded = Int(data[y * stride + 4 * x + c])
                peak = max(peak, abs(decoded - Int(capture.output[4 * i + c])))
                let source = Double((word >> (10 * (2 - c))) & 1023) * (255.0 / 1023)
                let diff = source - Double(decoded)
                error += diff * diff
            }
        }
    }
    let psnr = 10 * log10(255 * 255 * 3 * 1280 * 720 / max(1, error))
    print(String(format: "V: verified HW H.264 encode/decode, %d bytes, RGB PSNR %.2f dB, decoded vs present max %d LSB",
                 frame.output.bytes, psnr, peak))
    try checkCodec(peak <= 1 && psnr > 20, "decoded image, channel order, orientation or full-screen binding")
}

private func checkInset(_ fallback: [UInt8], _ hardware: [UInt8]) throws {
    var inside = 0, outside = 0
    for y in 0..<720 {
        for x in 0..<1280 {
            let i = (y * 1280 + x) * 4
            if fallback[i] == hardware[i] && fallback[i+1] == hardware[i+1] && fallback[i+2] == hardware[i+2] { continue }
            // Pixel centers relative to codecMonitorMin() at 1280x720. Exclude
            // the rim and H.264 label, which change even with a bad texture.
            let dx = Double(x) + 0.5 - 1018.08, dy = Double(y) + 0.5 - 18.72
            if dx < 0 || dx >= 243.2 || dy < 0 || dy >= 136.8 { outside += 1 }
            else if dx >= 1 && dx < 242.2 && dy >= 13 && dy < 135.8 { inside += 1 }
        }
    }
    print("HUD: \(inside) changed interior pixels, \(outside) outside monitor")
    try checkCodec(inside > 1000 && outside == 0, "monitor coverage")
}

func runFilmCodecGate(_ film: FilmRenderer) throws {
    let mesh = try film.receiverCheckRenderer()
    let cue: Double = 250
    func capture(_ seconds: Double, full: Bool = true, hud: Bool = false, width: Int = 1280,
                 edition: FilmEdition? = nil) throws -> FilmMeshRenderer.GateCapture {
        try autoreleasepool {
            try mesh.gateCapture(width: width, height: width * 9 / 16, filmSeconds: seconds,
                                 sceneID: film.sceneState(at: seconds).id, edition: edition ?? film.edition,
                                 showPresentOverlay: hud, codecHijackActive: full)
        }
    }
    func drain(_ codec: FilmCodec) throws {
        let start = ProcessInfo.processInfo.systemUptime
        let until = start + 5
        while codec.isBusy && ProcessInfo.processInfo.systemUptime < until { Thread.sleep(forTimeInterval: 0.001) }
        try checkCodec(!codec.isBusy, "worker timeout after \(ProcessInfo.processInfo.systemUptime - start)s")
    }
    let baseline = try capture(cue)
    let monitor = try capture(cue, full: false, hud: true)
    let off = try capture(cue, full: false)
    let missing = FilmCodec(function: nil)
    mesh.codec = missing
    _ = try capture(cue)
    try drain(missing)
    let unavailable = try capture(cue)
    try checkCodec(missing.status == .unavailable && !missing.sampledHardware && unavailable.output == baseline.output,
                   "missing kernel fallback")
    missing.stop()

    try film.enableHardwareCodec()
    guard let codec = film.codec else { throw PreviewError("Film codec gate could not create route.") }
    codec.timeForGate = 0
    defer { codec.stop() }
    func settle() throws {
        try drain(codec)
        if let failure = codec.failure { throw PreviewError(failure) }
    }
    func requireSample() throws -> FilmCodec.Frame {
        guard let frame = codec.selected, codec.sampledHardware else {
            throw PreviewError("Expected a verified decoded film frame. \(codec.failure ?? "No current sample.")")
        }
        return frame
    }
    let cold = try capture(cue)
    try checkCodec(cold.output == baseline.output && !codec.sampledHardware, "cold fallback")
    try settle()

    // Simulate a later failing overlay which discards a command before commit.
    func recordUncommitted() throws -> MTLCommandBuffer {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 1280, height: 720, mipmapped: false)
        desc.usage = .renderTarget
        guard let command = mesh.queue.makeCommandBuffer(), let dest = mesh.device.makeTexture(descriptor: desc) else {
            throw PreviewError("Could not allocate codec gate command.")
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = dest
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        try film.encodeFilmRaster(command, to: pass, filmSeconds: cue, codecHijackActive: true)
        return command
    }
    try autoreleasepool {
        let first = try recordUncommitted()
        // The second slot may need one warmup job. Keep the first
        // reservation alive while that completes.
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        _ = try recordUncommitted()
        while codec.pendingCount == 2 && ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.001)
        }
        let second = try recordUncommitted()
        let third = try recordUncommitted()
        try checkCodec(codec.pendingCount == 2 && first.status == .notEnqueued &&
                       second.status == .notEnqueued && third.status == .notEnqueued, "reservation bound")
    }
    try settle()
    let stale = try recordUncommitted()
    codec.invalidate()
    stale.commit()
    stale.waitUntilCompleted()
    try checkCodec(stale.status == .completed, "seek during GPU work")
    try settle()
    let first = try capture(cue)
    try checkCodec(first.output == baseline.output && !codec.sampledHardware, "stale generation after seek")
    try settle()
    // VideoToolbox can skip a cold frame. Keep checking the fallback until a picture arrives.
    var full = try capture(cue), draws = 1
    while codec.status != .hardware && draws < 20 {
        try checkCodec(full.output == baseline.output && full.canvasClean == baseline.canvasClean,
                       "draw \(draws) without a fresh picture differs from the shader version")
        try settle()
        full = try capture(cue)
        draws += 1
    }
    if draws > 1 { print("First hardware picture on draw \(draws)") }
    try checkCodec(codec.status == .hardware, "no hardware picture in \(draws) draws")
    try checkCodec(full.canvasClean == baseline.canvasClean, "the codec changed the clean canvas")
    try checkCodec(full.output != baseline.output, "the decoded picture is not on screen")
    try checkFullFrame(requireSample(), full)
    try settle()
    if mesh.supportsMetalFXSpatial {
        // A 720p clean texture stays 720p when only the internal workload
        // changes. No discontinuity or explicit user setting change here.
        let prior = film.renderHeightLimit
        defer { film.renderHeightLimit = prior }
        for height in [540, 720] {
            film.renderHeightLimit = height
            _ = try capture(cue)
            try checkCodec(mesh.lastFrameScaled == (height == 540) && codec.sampledHardware,
                           "lost hardware after internal change to \(height)p with constant 720p clean output")
            try settle()
        }
        print("PASS: native → MetalFX → native kept a verified hardware frame at fixed output size")
    }
    codec.timeForGate = 0.12
    let expired = try capture(cue)
    try checkCodec(expired.output == baseline.output && codec.status == .fallback, "expired decoded result")
    try settle()
    let switched = try capture(cue, full: false, hud: true)
    try checkCodec(switched.output == monitor.output && !codec.sampledHardware, "mode change")
    try settle()
    let inset = try capture(cue, full: false, hud: true)
    _ = try requireSample()
    try checkCodec(inset.canvasClean == monitor.canvasClean && inset.canvasClean == off.canvasClean, "HUD clean isolation")
    try checkInset(monitor.output, inset.output)
    try settle()
    let alternate: FilmEdition = film.edition == .family ? .midnight : .family
    _ = try capture(cue, full: false, hud: true, edition: alternate)
    try checkCodec(!codec.sampledHardware, "edition change")
    try settle()
    _ = try capture(cue, full: false, hud: true, width: 960, edition: alternate)
    try checkCodec(!codec.sampledHardware, "resize")
    try settle()
    for (time, width) in [(Double(275), 1280), (cue, 512), (Double(244.99), 1280)] {
        _ = try capture(time, full: false, hud: true, width: width)
        try checkCodec(!codec.isBusy && !codec.sampledHardware, "ineligible monitor")
    }
    let disabled = try capture(cue, full: false)
    try checkCodec(disabled.output == off.output && !codec.isBusy && codec.status == .idle, "disabled route")
    codec.playing = false
    let held = try capture(cue)
    try checkCodec(held.output == baseline.output && !codec.isBusy && codec.status == .fallback, "paused fallback")
    codec.playing = true
    print("PASS: exact RGB10A2 clean, unavailable, cold, bounded, abandoned, seek, expiry, mode, edition, size, cue, disabled, held")
    try movingCodecGate(film, codec, settle: settle)
    film.disableHardwareCodec()
    for i in 1...12 {
        try autoreleasepool {
            try film.enableHardwareCodec()
            guard let retiring = film.codec else { throw PreviewError("Missing codec on restart") }
            retiring.timeForGate = 0
            for _ in 0..<8 {
                _ = try capture(cue)
                try drain(retiring)
                if retiring.sampledHardware { break }
            }
            let delayed = try recordUncommitted()
            try checkCodec(retiring.selected != nil, "no pending decoded surface \(i)")
            film.disableHardwareCodec()
            try checkCodec(retiring.confirmStoppedForGate() && retiring.selected == nil, "session not retired")
            delayed.commit()
            delayed.waitUntilCompleted()
            try drain(retiring)
            try checkCodec(delayed.status == .completed && !retiring.sampledHardware &&
                           retiring.confirmStoppedForGate(), "late completion after stop \(i)")
        }
    }
    print("PASS: 12 codec stops with pending decoded GPU reads and input conversions")
}

private func movingCodecGate(_ film: FilmRenderer, _ codec: FilmCodec, settle: () throws -> Void) throws {
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 2560, height: 1440, mipmapped: false)
    desc.usage = .renderTarget
    desc.storageMode = .private
    guard let target = film.pipeline.device.makeTexture(descriptor: desc) else { throw PreviewError("No moving target.") }
    // Real time from here on, for the frames and for the age of a picture, and no frame waits for the worker: a codec
    // too slow for playback fails every attempt. Another program holding the Mac up costs one attempt.
    codec.timeForGate = nil
    for attempt in 1...3 {
        try settle()
        codec.invalidate()
        var timings = [Double](), costs = [Double](), age = 0.0
        var sampled = 0, scaled = 0
        var lastSample: Int64 = -1
        for index in 0..<90 {
            try autoreleasepool {
                let seconds = 250 + Double(index) / 60
                let begin = ProcessInfo.processInfo.systemUptime
                let result = try film.renderFilmRasterAndWait(to: target, filmSeconds: seconds, codecHijackActive: true)
                let usedScale = film.demoMesh?.lastFrameScaled == true
                film.recordFilmGpuTime(sceneID: result.scene.id, outputHeight: 1440, gpuMs: result.gpuMilliseconds)
                if let failure = codec.failure { throw PreviewError(failure) }
                if index >= 30 {
                    timings.append(result.gpuMilliseconds)
                    if usedScale { scaled += 1 }
                    if let frame = codec.selected, codec.sampledHardware {
                        sampled += 1
                        let delta = Double(result.scene.sample - frame.sample) / Double(TaipeiSampleRate)
                        try checkCodec(delta > 0 && delta <= 0.101 && frame.sample >= lastSample,
                                       "moving frame order: age \(delta)s, sample \(frame.sample) after \(lastSample)")
                        age = max(age, delta)
                        if frame.sample > lastSample { costs.append(frame.workerMS) }
                        lastSample = frame.sample
                    }
                }
                let remaining = begin + 1.0 / 60 - ProcessInfo.processInfo.systemUptime
                if remaining > 0 { Thread.sleep(forTimeInterval: remaining) }
            }
        }
        guard costs.count >= 30 && sampled == 60 else {
            try checkCodec(attempt < 3, "moving delivery: \(sampled)/60 hardware, \(costs.count)/60 distinct decoded")
            continue
        }
        func p95(_ values: [Double]) -> Double { values.sorted()[(values.count * 95 + 99) / 100 - 1] }
        print("Moving 1440p output: \(scaled)/60 MetalFX, \(sampled)/60 hardware, \(costs.count)/60 distinct decoded")
        print(String(format: "Max film age %.2f ms, VT p95 %.2f ms, GPU p95 %.2f ms", age * 1000, p95(costs), p95(timings)))
        print("PASS: moving hardware delivery on attempt \(attempt)")
        return
    }
}
