import Foundation
import Metal

private func checkHistory(_ passed: Bool, _ context: String) throws {
    if !passed { throw PreviewError("Held history failed at \(context)") }
}

// Exercise firefly clamping and the saturated blend weight without thousands of film draws.
// A neutral input of 96 must become 48. The following black sample must use 1/4096.
private func checkHistoryLimit(_ device: MTLDevice, _ resolve: FilmRaySplitResolve) throws {
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 16, height: 4, mipmapped: false)
    desc.storageMode = .shared
    desc.usage = [.shaderRead, .renderTarget]
    guard let queue = device.makeCommandQueue(), let hdr = device.makeTexture(descriptor: desc),
          resolve.prepareHistory(width: 16, height: 4) else { throw PreviewError("No history test target") }
    defer { resolve.discardHistory() }
    for prior in [0, 65535] {
        let rgb: Float16 = prior == 0 ? 96 : 0
        let pixels = Array(repeating: SIMD4<Float16>(rgb, rgb, rgb, prior == 0 ? 0 : 1), count: 64)
        pixels.withUnsafeBytes {
            hdr.replace(region: MTLRegionMake2D(0, 0, 16, 4), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 128)
        }
        guard let cmd = queue.makeCommandBuffer() else { throw PreviewError("No history test command buffer") }
        try resolve.encodeHistory(cmd, hdr: hdr, prior: prior)
        cmd.commit()
        cmd.waitUntilCompleted()
        guard cmd.status == .completed, let buffer = resolve.lastHistoryOutput, buffer.length >= 64 * 16 else {
            throw PreviewError("No history limit readback")
        }
        let values = buffer.contents().assumingMemoryBound(to: SIMD4<Float>.self)
        let weight: Float = prior == 0 ? 0 : 1 / 4096
        for i in 0..<64 {
            for c in 0..<3 { try checkHistory(abs(values[i][c] - 48 * (1 - weight)) < 0.00002, "luminance clamp") }
            try checkHistory(values[i].w == weight, "alpha weight cap")
        }
    }
}

// Independent double-precision sum over the original half-float inputs. The renderer
// instead blends each new sample into the previous single-precision mean.
private struct HistoryReference {
    var sum: [SIMD4<Double>] = []
    var worst = 0.0
    var restoredDifferences = 0

    mutating func compare(_ frame: FilmMeshRenderer.GateCapture, _ resolve: FilmRaySplitResolve,
                          count: Int, checkRestore: Bool = false) throws {
        let n = frame.width * frame.height
        if count == 1 { sum = Array(repeating: .zero, count: n) }
        guard n > 0, sum.count == n, frame.hdr.count == n * 4,
              let before = resolve.lastHistoryInput, before.length == n * 8,
              let after = resolve.lastHistoryOutput, after.length == n * 16 else {
            throw PreviewError("Incomplete history input or output")
        }
        let input = before.contents().assumingMemoryBound(to: SIMD4<Float16>.self)
        let output = after.contents().assumingMemoryBound(to: SIMD4<Float>.self)
        for p in 0..<n {
            let x = SIMD4<Double>(input[p])
            let luminance = 0.2126 * x.x + 0.7152 * x.y + 0.0722 * x.z
            let scale = luminance > 48 ? 48 / luminance : 1
            sum[p] += x * SIMD4<Double>(scale, scale, scale, 1)
            for c in 0..<4 {
                let expected = sum[p][c] / Double(count)
                let actual = output[p][c]
                let error = abs(Double(actual) - expected) / max(1, abs(expected))
                guard error <= 0.00002 else {
                    throw PreviewError("History sample \(count), pixel \(p), channel \(c) expected \(expected), got \(actual)")
                }
                worst = max(worst, error)
                if checkRestore {
                    let restored = Float16(bitPattern: frame.hdr[p * 4 + c])
                    let rounded = Float16(actual)
                    // Metal's half conversion may round on the other side of a tie.
                    guard restored.isFinite, abs(Float(restored) - Float(rounded)) <= Float(rounded.ulp) else {
                        throw PreviewError("History restore differs at pixel \(p) channel \(c)")
                    }
                    if input[p][c] != restored { restoredDifferences += 1 }
                }
            }
        }
    }
}

// RMS change per 10-bit color channel between consecutive graded canvases.
// Individual transitions can vary with the jitter pattern, so compare pairs.
private func historyDelta(_ a: [UInt32], _ b: [UInt32]) -> Double {
    var energy = 0.0
    for i in a.indices {
        for shift in [0, 10, 20] {
            let d = Double((a[i] >> shift) & 1023) - Double((b[i] >> shift) & 1023)
            energy += d * d
        }
    }
    return (energy / Double(3 * a.count)).squareRoot()
}

func runFilmHistoryGate(_ film: FilmRenderer) throws {
    typealias Frame = FilmMeshRenderer.GateCapture
    let mesh = try film.receiverCheckRenderer()
    let root = film.resourcesURL
    let previous = (mesh.rayLighting, mesh.heldEnabled, mesh.particlesEnabled)
    defer {
        mesh.resetHistory()
        mesh.installDemoRays(previous.0)
        mesh.heldEnabled = previous.1
        mesh.particlesEnabled = previous.2
    }
    func capture(_ t: Double, _ expected: Int, held: Bool = true, width: Int = 640,
                 edition: FilmEdition? = nil) throws -> Frame {
        let frame = try autoreleasepool {
            try mesh.gateCapture(width: width, height: width * 9 / 16, filmSeconds: t,
                                 sceneID: film.sceneState(at: t).id, edition: edition ?? film.edition, held: held)
        }
        try checkHistory(mesh.historySamples == expected && frame.canvasClean.count == width * width * 9 / 16,
                         "\(t)s expected \(expected) samples, got \(mesh.historySamples)")
        if expected > 0 {
            try checkHistory(frame.report?.splitApplied == true && frame.report?.highPathLevel == 3, "High split")
        }
        return frame
    }
    func same(_ a: Frame, _ b: Frame, _ name: String) throws {
        try checkHistory(a.hdr == b.hdr && a.distance == b.distance && a.dofDistance == b.dofDistance
                         && a.canvasClean == b.canvasClean && a.output == b.output, name)
    }

    mesh.installDemoRays(nil)
    mesh.heldEnabled = true
    let raster = try capture(105, 0)
    let orbit = try capture(298, 0)
    let ray = try mesh.makeDemoRays(libraryURL: root.appendingPathComponent("ray-materials/boo-ray-materials.metallib"),
                                    conversionURL: root.appendingPathComponent("ray-materials/conversion.json"))
    try ray.enableSplitResolve(device: mesh.device, historyDirectory: root.appendingPathComponent("ray-history"),
                               rasterCompanion: mesh.splitRasterCompanionSource())
    guard let resolve = ray.splitResolve else { throw PreviewError("Missing split resolve for history") }
    resolve.captureForGate = true
    try checkHistoryLimit(mesh.device, resolve)
    _ = try ray.atlas.diagnosticWait(timeout: 60)
    ray.highDiffusePath = true
    ray.splitGuides = true
    mesh.installDemoRays(ray)

    // Temporarily omit the downstream particle draw to inspect the restore itself.
    mesh.particlesEnabled = false
    do {
        var restore = HistoryReference()
        try restore.compare(capture(105, 1), resolve, count: 1)
        try restore.compare(capture(105, 2), resolve, count: 2, checkRestore: true)
        try checkHistory(restore.restoredDifferences > 0, "second sample never changed HDR")
    }
    mesh.particlesEnabled = previous.2
    mesh.resetHistory()

    func sequence(_ t: Double) throws -> Frame {
        var reference = HistoryReference()
        let first = try capture(t, 1)
        if t == 250 { try checkHistory((first.report?.splitRasterBatches ?? 0) > 0, "mixed coverage") }
        try reference.compare(first, resolve, count: 1)
        var last = first.canvasClean
        var deltas = [Double]()
        for n in 2...8 {
            let frame = try capture(t, n)
            try checkHistory(frame.distance != first.distance, "missing projection jitter at \(t)s sample \(n)")
            try reference.compare(frame, resolve, count: n)
            deltas.append(historyDelta(last, frame.canvasClean))
            last = frame.canvasClean
        }
        let early = (deltas[0] + deltas[1]) / 2
        let late = (deltas[5] + deltas[6]) / 2
        print(String(format: "%.0fs | 8 held samples | max scaled RGBA error %.3g | clean RGB change %.4f → %.4f",
                     t, reference.worst, early, late))
        try checkHistory(late > 0 && late < early, "held convergence at \(t)s")
        return first
    }

    let first = try sequence(105)
    _ = try sequence(250)
    func restart(_ name: String) throws { try same(capture(105, 1), first, name) }
    try restart("A → B → A")
    _ = try capture(105, 2)
    mesh.resetHistory()
    try restart("same-sample seek")
    _ = try capture(105, 1, width: 512)
    try restart("resize")
    _ = try capture(105, 1, edition: film.edition == .family ? .midnight : .family)
    try restart("edition")
    let moving = try capture(105, 0, held: false)
    try restart("motion")
    mesh.heldEnabled = false
    try same(capture(105, 0), moving, "disabled vs moving")
    mesh.heldEnabled = true
    try restart("re-enable")
    ray.forceFallback = true
    let fallback = try capture(105, 0)
    try checkHistory(fallback.report?.usedRay == false, "forced fallback used rays")
    try same(fallback, raster, "rejected publication")
    ray.forceFallback = false
    try restart("recovery")
    ray.forceSplitPreflightFailure = true
    let rejected = try capture(105, 0)
    try checkHistory(rejected.report?.splitSkipped?.hasPrefix("forced split preflight") == true, "split rejection")
    ray.forceSplitPreflightFailure = false
    try restart("split recovery")
    ray.splitGuides = false
    let unsplit = try capture(105, 0)
    try checkHistory(unsplit.report?.highPathLevel == 3 && unsplit.report?.splitApplied == false, "unsplit High")
    try same(rejected, unsplit, "split rejection vs unsplit High")
    ray.splitGuides = true
    try restart("split restored")
    try same(capture(298, 0), orbit, "orbital cut")
    try restart("orbital return")
    for seconds: Double in [16, 82, 154, 197, 250, 350] {
        let a = try capture(seconds, 1)
        let b = try capture(seconds, 2)
        try checkHistory(b.canvasClean != a.canvasClean && b.hdr.allSatisfy { Float16(bitPattern: $0).isFinite },
                         "non-finite or static held frame at \(seconds)s")
        mesh.resetHistory()
        try same(capture(seconds, 1), a, "first sample after reset at \(seconds)s")
    }
    print("PASS: held frames in all seven acts, including 154s and 197s")
    print("Held history passed | clamp, capped weight, HDR restore, exact restarts and fallback frames")
}
