import CryptoKit
import Foundation
import Metal

private func checkClean(_ condition: Bool, _ message: String) throws {
    if !condition { throw PreviewError("Clean output: \(message)") }
}

// Waiting, readbacks and hashes are exclusive to the offscreen diagnostic.
// The shipping render path neither waits for XPC nor reads the texture on CPU.
private func readyPeer(_ feed: FilmCleanFeed) throws -> BSSCleanPublisher {
    guard let peer = feed.publisher else { throw PreviewError("No clean publisher") }
    let start = ProcessInfo.processInfo.systemUptime
    while !peer.ready && peer.failureReason == nil && ProcessInfo.processInfo.systemUptime - start < 5 {
        Thread.sleep(forTimeInterval: 0.001)
    }
    try checkClean(peer.ready, peer.failureReason ?? "receiver timeout")
    return peer
}

private func cleanTarget(_ mesh: FilmMeshRenderer, _ width: Int) throws -> MTLTexture {
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width,
                                                     height: width * 9 / 16, mipmapped: false)
    d.storageMode = .private
    d.usage = .renderTarget
    guard let result = mesh.device.makeTexture(descriptor: d) else { throw PreviewError("No test target") }
    return result
}

func runFilmCleanGate(_ film: FilmRenderer) throws {
    typealias Capture = FilmMeshRenderer.GateCapture
    let mesh = try film.receiverCheckRenderer()
    let feed = FilmCleanFeed(verify: true)
    let cue: Double = 250
    defer { mesh.cleanFeed = nil; film.disableHardwareCodec() }

    var sequenceBeforeCapture: UInt64 = 0
    func capture(_ seconds: Double, width: Int = 1280, monitor: Bool = false, full: Bool = false) throws -> Capture {
        sequenceBeforeCapture = feed.publisher?.lastSequence ?? 0
        return try autoreleasepool {
            try mesh.gateCapture(width: width, height: width * 9 / 16, filmSeconds: seconds,
                                 sceneID: film.sceneState(at: seconds).id, edition: film.edition,
                                 showPresentOverlay: monitor, codecHijackActive: full, captureScaledClean: true)
        }
    }
    func digest(_ frame: Capture) -> Data {
        let words = frame.scaledClean.isEmpty ? frame.canvasClean : frame.scaledClean
        return words.withUnsafeBytes { Data(SHA256.hash(data: $0)) }
    }
    func compare(_ frame: Capture, _ seconds: Double) throws {
        let peer = try readyPeer(feed)
        let status = feed.status
        let words = frame.scaledClean.isEmpty ? frame.canvasClean : frame.scaledClean
        try checkClean(status.active && peer.lastSequence > sequenceBeforeCapture && peer.lastGeneration == peer.generation
                       && peer.lastSample == UInt64(film.sceneState(at: seconds).sample),
                       "stale ACK at \(seconds) (sequence \(peer.lastSequence), previous \(sequenceBeforeCapture))")
        let hash = digest(frame)
        try checkClean(words.count == status.width * status.height && hash == peer.lastDigest,
                       "receiver hash mismatch at \(seconds)")
        print("\(seconds)s | \(status.width)×\(status.height) | \(frame.scaledClean.isEmpty ? "canvas" : "MetalFX")"
              + " | exact \(words.count * 4) B | " + hash.map { String(format: "%02x", $0) }.joined())
    }

    let plain = try capture(cue)
    mesh.cleanFeed = feed
    let startup = try capture(cue)
    try checkClean(plain.output == startup.output, "receiver startup altered presentation")
    let peer = try readyPeer(feed)
    let baseline = try capture(cue)
    try compare(baseline, cue)
    try checkClean(plain.output == baseline.output && plain.canvasClean == baseline.canvasClean, "enabled vs disabled")
    let expected = digest(plain)
    #if BOO_FILM_SHADING
    mesh.configureShading(.init(enabled: true), allowTensor: film.pipeline.usesNeuralCaustics)
    let neural = try capture(cue)
    try compare(neural, cue)
    try checkClean(mesh.lastShading?.afterCompletion() != nil && peer.lastDigest != expected,
                   "neural grade missing from clean output")
    let gradedMonitor = try capture(cue, monitor: true)
    try compare(gradedMonitor, cue)
    try checkClean(peer.lastDigest == digest(neural) && gradedMonitor.output != neural.output,
                   "monitor contaminated neural grade")
    mesh.configureShading(.init())
    try compare(capture(cue), cue)
    try checkClean(peer.lastDigest == expected, "clean output did not recover after neural shading")
    print("PASS: neural grade reaches receiver before monitor with exact restore")
    mesh.configureCache(.init(enabled: true), allowTensor: film.pipeline.usesNeuralCaustics)
    try compare(capture(cue), cue)
    try checkClean(mesh.lastCache?.afterCompletion()?.step == 1 && peer.lastDigest == expected,
                   "background training changed the clean feed")
    mesh.configureCache(.init(split: true), allowTensor: film.pipeline.usesNeuralCaustics)
    let cache = try capture(cue, monitor: true)
    try compare(cache, cue)
    try checkClean(mesh.lastCache?.afterCompletion()?.split == true && peer.lastDigest != expected,
                   "cache comparison missing from clean feed")
    mesh.configureCache(.init())
    try compare(capture(cue), cue)
    try checkClean(peer.lastDigest == expected, "cache comparison survived disable")
    print("PASS: cache training is invisible, comparison reaches receiver, exact off restore")
    #endif
    let target = try cleanTarget(mesh, 1280)
    func encode(_ seconds: Double, hud: Bool = false) throws -> MTLCommandBuffer {
        guard let cmd = mesh.queue.makeCommandBuffer() else { throw PreviewError("No clean command") }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        try film.encodeFilmRaster(cmd, to: pass, filmSeconds: seconds, showOverlay: hud)
        return cmd
    }

    // Hold the first command before commit, as for a seek with work on the GPU.
    let oldCount = peer.receivedCount
    let old = try encode(cue)
    try checkClean(peer.busy, "no reservation")
    feed.invalidate()
    let skipped = try encode(154)
    try checkClean(!feed.status.active && !feed.needsHeldFrame && peer.busy, "busy slot reused")
    old.commit()
    skipped.commit()
    skipped.waitUntilCompleted()
    _ = try readyPeer(feed)
    try checkClean(old.status == .completed && skipped.status == .completed && peer.receivedCount == oldCount &&
                   peer.lastDigest == nil && feed.needsHeldFrame, "late copy survived seek or held retry lost")
    try compare(capture(154), 154)
    try checkClean(!feed.needsHeldFrame, "repeated draw after held frame")
    let original = film.edition
    let prior = peer.generation
    film.edition = original == .family ? .midnight : .family
    try compare(capture(154), 154)
    try checkClean(peer.generation > prior, "edition did not reset")
    film.edition = original

    for seconds: Double in [16, 82, 105, 197, 250, 298, 350] {
        try compare(capture(seconds), seconds)
    }
    let monitor = try capture(cue, monitor: true)
    try compare(monitor, cue)
    try checkClean(peer.lastDigest == expected && monitor.output != plain.output, "monitor isolation")
    try film.enableHardwareCodec()
    guard let codec = film.codec else { throw PreviewError("No hardware codec") }
    for full in [false, true] {
        var sampled = false
        for _ in 0..<6 {
            let before = peer.lastSequence
            let cmd: MTLCommandBuffer
            if full {
                film.enableSignalHijack = true
                cmd = try encode(cue)
            } else {
                cmd = try encode(cue, hud: true)
            }
            cmd.commit()
            cmd.waitUntilCompleted()
            _ = try readyPeer(feed)
            try checkClean(cmd.status == .completed && peer.lastSequence > before && peer.lastDigest == expected,
                           "HUD or codec contaminated clean output")
            if codec.sampledHardware { sampled = true; break }
            let start = ProcessInfo.processInfo.systemUptime
            while codec.isBusy && ProcessInfo.processInfo.systemUptime - start < 4 { Thread.sleep(forTimeInterval: 0.001) }
        }
        try checkClean(sampled, codec.failure ?? "hardware delivery missing")
        print("PASS: \(full ? "V" : "HUD + monitor") with hardware H.264, unchanged receiver hash")
    }
    film.disableHardwareCodec()
    film.enableSignalHijack = false

    let pending = try encode(cue)
    try checkClean(peer.busy, "stop test missing pending frame")
    feed.stop()
    pending.commit()
    pending.waitUntilCompleted()
    try checkClean(pending.status == .completed && !peer.connected && !feed.status.active, "stop during GPU copy")
    print("PASS: busy drop, seek, held retry, edition, stop with pending GPU work")

    // 656 pixels requires padded IOSurface rows on the test Mac.
    for (width, limit, fx) in [(656, 720, false), (2560, 1440, false), (2560, 1080, true), (2560, 720, false)] {
        film.useMetalFX = fx
        film.renderHeightLimit = limit
        let retired = feed.publisher
        _ = try capture(cue, width: width)
        let resized = try readyPeer(feed)
        if retired !== resized { try checkClean(retired?.connected != true, "old size still active") }
        let sample = try capture(cue, width: width)
        try checkClean(mesh.lastFrameScaled == fx && sample.scaledClean.isEmpty != fx, "scaling route")
        try compare(sample, cue)
        try checkClean(feed.status.width == (fx ? width : min(width, limit * 16 / 9)), "wrong source size")
        #if BOO_FILM_TEMPORAL
        if fx && mesh.supportsTemporal {
            mesh.temporalEnabled = true
            let reset = try capture(cue, width: width)
            try compare(reset, cue)
            try checkClean(mesh.lastTemporal?.reset == true && digest(reset) != digest(sample), "temporal receiver reset")
            let t = cue + 1 / 60.0
            let live = try capture(t, width: width, monitor: true)
            try compare(live, t)
            try checkClean(mesh.lastTemporal?.reset == false && digest(live) != digest(reset), "temporal receiver motion")
            let replay = try capture(cue, width: width, monitor: true)
            try compare(replay, cue)
            try checkClean(digest(replay) == digest(reset), "monitor changed temporal feed")
            mesh.temporalEnabled = false
            let spatial = try capture(cue, width: width)
            try compare(spatial, cue)
            try checkClean(digest(spatial) == digest(sample), "temporal feed survived disable")
            print("PASS: temporal MetalFX receiver, motion, seek, local monitor and exact spatial restore")
            if mesh.supportsInterpolation {
                mesh.interpolate = true
                mesh.showInterpolatedFrame = true
                for i in 0...3 {
                    let when = cue - Double(3 - i) / 60
                    let anchor = try capture(when, width: width)
                    try compare(anchor, when)
                    if i == 3 {
                        try checkClean(mesh.displayedPair != nil && digest(anchor) == digest(sample) &&
                            anchor.output != sample.output, "generated frame replaced clean endpoint")
                    }
                }
                mesh.showInterpolatedFrame = false
                mesh.interpolate = false
                print("PASS: interpolation leaves the receiver on true source frames")
            }
        }
        #endif
        #if BOO_FILM_FOG
        if fx && FilmFog.supported(mesh.device, film.resourcesURL) {
            let root = film.resourcesURL.appendingPathComponent("ray-materials")
            let ray = try mesh.makeDemoRays(libraryURL: root.appendingPathComponent("boo-ray-materials.metallib"),
                                           conversionURL: root.appendingPathComponent("conversion.json"))
            _ = try ray.atlas.diagnosticWait(timeout: 60)
            ray.traceGlass = true
            mesh.installDemoRays(ray)
            let analytic = try capture(cue, width: width)
            try compare(analytic, cue)
            mesh.fogEnabled = true
            let volume = try capture(cue, width: width, monitor: true)
            try compare(volume, cue)
            try checkClean(mesh.lastFrameScaled && (mesh.lastFog?.afterCompletion().queries ?? 0) > 0 &&
                           !volume.scaledClean.isEmpty && digest(analytic) != digest(volume), "scaled fog absent")
            #if BOO_FILM_TEMPORAL
            if mesh.supportsTemporal {
                mesh.temporalEnabled = true
                try compare(capture(cue, width: width), cue)
                let moving = cue + 1 / 60.0
                let combined = try capture(moving, width: width)
                try compare(combined, moving)
                try checkClean(mesh.lastTemporal?.reset == false && (combined.report?.glassRayBatches ?? 0) > 0 &&
                               (mesh.lastFog?.afterCompletion().queries ?? 0) > 0, "temporal glass or fog absent")
                mesh.temporalEnabled = false
                print("PASS: temporal motion with ray-traced glass and volumetric fog")
                if mesh.supportsDenoise {
                    try ray.enableSplitResolve(device: mesh.device,
                        historyDirectory: film.resourcesURL.appendingPathComponent("ray-history"),
                        rasterCompanion: mesh.splitRasterCompanionSource())
                    ray.highDiffusePath = true
                    ray.splitGuides = true
                    let high = try capture(cue, width: width)
                    try compare(high, cue)
                    mesh.denoiseEnabled = true
                    let first = try capture(cue, width: width)
                    try compare(first, cue)
                    let next = try capture(moving, width: width, monitor: true)
                    try compare(next, moving)
                    let active = mesh.lastDenoise?.afterCompletion()
                    try checkClean(active?.active == true && active?.reset == false &&
                                   (next.report?.glassRayBatches ?? 0) > 0 && mesh.lastFrameScaled &&
                                   (mesh.lastFog?.afterCompletion().queries ?? 0) > 0 &&
                                   digest(first) != digest(high), "missing HDR denoiser with fog and glass")
                    let replay = try capture(cue, width: width, monitor: true)
                    try compare(replay, cue)
                    try checkClean(digest(replay) == digest(first), "monitor contaminated ray denoising")
                    mesh.denoiseEnabled = false
                    let off = try capture(cue, width: width)
                    try compare(off, cue)
                    try checkClean(digest(off) == digest(high), "ray denoising survived disable")
                    ray.highDiffusePath = false
                    ray.splitGuides = false
                    print("PASS: ray denoiser with glass, fog, MetalFX scaling and exact receiver restores")
                }
            }
            #endif
            mesh.fogEnabled = false
            let restored = try capture(cue, width: width)
            try compare(restored, cue)
            try checkClean(digest(restored) == digest(analytic), "scaled fog survived disable")
            mesh.installDemoRays(nil)
            print("PASS: froxel fog through MetalFX to RGB10 receiver, monitor isolation and exact restore")
        }
        #endif
    }
    film.renderHeightLimit = nil
    // An incompatible input cannot stay in Ready and trigger a draw loop.
    guard let bad = mesh.queue.makeCommandBuffer() else { throw PreviewError("No negative test command") }
    feed.record(bad, clean: target, sample: Int64(cue * 48_000), scene: film.sceneState(at: cue).id,
                edition: film.edition, scaled: false, live: nil)
    try checkClean(feed.status.failure != nil && !feed.needsHeldFrame, "invalid format did not retire")
    let failed = try capture(cue)
    try checkClean(failed.output == plain.output && !feed.status.active, "output failure changed presentation")
    feed.stop()
    _ = try capture(cue)
    let stalled = try readyPeer(feed)
    let withheld = try encode(cue)
    let until = ProcessInfo.processInfo.systemUptime + 5
    while stalled.busy && ProcessInfo.processInfo.systemUptime < until { Thread.sleep(forTimeInterval: 0.01) }
    try checkClean(stalled.failureReason != nil && !stalled.connected && !feed.needsHeldFrame, "watchdog")
    withheld.commit()
    withheld.waitUntilCompleted()
    try checkClean(withheld.status == .completed && !stalled.connected, "late command revived retired surface")
    print("PASS: incompatible format, unaffected presentation, timeout, late commit")
    try movingCleanGate(film, mesh)
}

private func movingCleanGate(_ film: FilmRenderer, _ mesh: FilmMeshRenderer) throws {
    let target = try cleanTarget(mesh, 2560)
    let feed = FilmCleanFeed()
    mesh.cleanFeed = feed
    film.useMetalFX = true
    film.renderHeightLimit = 1080
    _ = try film.renderFilmRasterAndWait(to: target, filmSeconds: 250)
    let peer = try readyPeer(feed)
    let startCount = peer.receivedCount
    var timings = [Double]()
    for index in 0..<60 {
        try autoreleasepool {
            let start = ProcessInfo.processInfo.systemUptime
            let result = try film.renderFilmRasterAndWait(to: target, filmSeconds: 250 + Double(index) / 60)
            timings.append(result.gpuMilliseconds)
            try checkClean(mesh.lastFrameScaled && peer.connected, peer.failureReason ?? "moving output stalled")
            let remaining = start + 1.0 / 60 - ProcessInfo.processInfo.systemUptime
            if remaining > 0 { Thread.sleep(forTimeInterval: remaining) }
        }
    }
    _ = try readyPeer(feed)
    let received = peer.receivedCount - startCount
    let p95 = timings.sorted()[56]
    print(String(format: "Moving MetalFX 1440p | %llu/60 GPU reads | producer p95 %.2f ms", received, p95))
    try checkClean(received >= 30 && received <= 60 && peer.lastDigest == nil && feed.status.active, "moving output")
    print("PASS: private XPC receiver, packed RGB10A2 clean output")
}
