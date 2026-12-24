import Foundation
import Metal
import simd

private typealias CacheFrame = FilmMeshRenderer.GateCapture

private func checkCache(_ test: Bool, _ issue: String) throws {
    if !test { throw PreviewError("Radiance cache: \(issue)") }
}

private func sameFrame(_ a: CacheFrame, _ b: CacheFrame) -> Bool {
    a.hdr == b.hdr && a.distance == b.distance && a.dofDistance == b.dofDistance &&
    a.canvasClean == b.canvasClean && a.output == b.output
}

private func verifyInference(_ oracle: RadianceReference, _ source: CacheFrame, _ values: [Float],
                             _ predicted: [UInt16], _ result: FilmRadiance.Result) throws {
    let w = (source.width + 1) / 2, h = (source.height + 1) / 2
    try checkCache(predicted.count == w * h * 4 && values.count == oracle.initial.count &&
                   values.allSatisfy(\.isFinite), "invalid model or prediction size")
    var peak: Float = 0, sum = 0.0
    for y in 0..<h {
        for x in 0..<w {
            let expected = oracle.prediction(parameters: values, source: source, x: x, y: y)
            let i = (y*w + x) * 4
            try checkCache(predicted[i+3] == Float16(1).bitPattern, "invalid cache alpha")
            for c in 0..<3 {
                let actual = Float(Float16(bitPattern: predicted[i+c]))
                let error = abs(actual - expected[c]) / max(1, expected[c])
                guard actual >= 0, error.isFinite else { throw PreviewError("Invalid cache radiance at \(x),\(y)") }
                peak = max(peak, error)
                sum += Double(error * error)
            }
        }
    }
    print(String(format: "%@ | step %u | %dx%d predictions vs CPU FP32 | scaled max %.7f RMS %.7f",
                 result.route, result.step, w, h, peak, sqrt(sum / Double(w*h*3))))
    try checkCache(peak < (result.tensor ? 0.012 : 0.0006), "prediction mismatch")
}

/// Compare against CPU bilinear interpolation of a separate GPU readback.
/// The divider and both halves are evaluated before bloom or presentation.
private func verifySplit(_ base: CacheFrame, _ split: CacheFrame, _ predicted: [UInt16]) throws {
    let w = base.width, h = base.height, pw = (w + 1) / 2, ph = (h + 1) / 2
    try checkCache(split.hdr.count == base.hdr.count && predicted.count == pw * ph * 4 &&
                   split.distance == base.distance && split.dofDistance == base.dofDistance &&
                   split.canvasClean != base.canvasClean && split.output != base.output, "split isolation")
    let divider = SIMD3<Float16>(2.4, 1.6, 0.6)
    func tap(_ x: Int, _ y: Int, _ c: Int) -> Float {
        let i = min(ph-1, max(y, 0)) * pw + min(pw-1, max(x, 0))
        return Float(Float16(bitPattern: predicted[4*i + c]))
    }
    for y in 0..<h {
        for x in 0..<w {
            let i = (y*w + x) * 4, side = 2*x + 1 - w
            try checkCache(split.hdr[i+3] == base.hdr[i+3], "split alpha changed")
            for c in 0..<3 {
                let output = Float16(bitPattern: split.hdr[i+c])
                if abs(side) < 3 {
                    try checkCache(output == divider[c], "amber divider")
                } else if side < 0 {
                    try checkCache(output == max(0, Float16(bitPattern: base.hdr[i+c])), "ungraded left half")
                } else {
                    let u = (Float(x)+0.5) * Float(pw) / Float(w) - 0.5
                    let v = (Float(y)+0.5) * Float(ph) / Float(h) - 0.5
                    let a = Int(floor(u)), b = Int(floor(v)), tx = u - Float(a), ty = v - Float(b)
                    let top = (1-tx)*tap(a,b,c) + tx*tap(a+1,b,c)
                    let bottom = (1-tx)*tap(a,b+1,c) + tx*tap(a+1,b+1,c)
                    let expected = (1-ty)*top + ty*bottom
                    try checkCache(abs(Float(output) - expected) < 0.0006 * max(1, expected), "bilinear right half")
                }
            }
        }
    }
}

func runFilmRadianceGate(_ film: FilmRenderer) throws {
    let mesh = try film.receiverCheckRenderer()
    defer {
        mesh.configureCache(.init())
        mesh.radiance?.reset()
        mesh.configureShading(.init())
    }
    func capture(_ t: Double = 105, _ w: Int = 171, _ h: Int = 96, canonical: Bool = true) throws -> CacheFrame {
        try autoreleasepool {
            try mesh.gateCapture(width: w, height: h, filmSeconds: t, sceneID: film.sceneState(at: t).id,
                                 edition: film.edition, canonical: canonical)
        }
    }
    func completed(_ step: UInt32) throws -> FilmRadiance.Result {
        guard !mesh.cacheFailed, let result = mesh.lastCache?.afterCompletion(), result.step == step else {
            throw PreviewError("No completed cache step \(step)")
        }
        return result
    }
    let oracle = RadianceReference()
    let base = try capture(), orbit = try capture(298)
    let fast = film.pipeline.usesNeuralCaustics
    for allowTensor in fast ? [true, false] : [false] {
        let start = ProcessInfo.processInfo.systemUptime
        mesh.configureCache(.init(enabled: true), allowTensor: allowTensor)
        guard let model = mesh.radiance else { throw PreviewError("No cache pipeline") }
        print(String(format: "Prepare cache %.2f ms", (ProcessInfo.processInfo.systemUptime - start) * 1000))
        try checkCache(model.tensor == allowTensor, "inference pipeline")
        model.reset()
        try checkCache(sameFrame(try capture(canonical: false), base) && mesh.lastCache == nil, "cold second view")
        let plain = try capture()
        let first = try completed(1)
        try checkCache(sameFrame(base, plain) && !first.split, "training alone changed the film")
        guard let ticket = mesh.lastCache else { throw PreviewError("Missing loss buffer") }
        let expected = oracle.initialLoss(source: base, frameSeed: ticket.frameSeed)
        print(String(format: "Seed %u | first log RGB MSE CPU %.8f GPU %.8f", ticket.frameSeed, expected, first.loss))
        try checkCache(abs(first.loss - expected) < 0.00001 * max(1, expected), "training loss or sample pattern")
        let initial = try model.readback(on: mesh.queue)
        try verifyInference(oracle, base, initial.parameters, initial.image, first)
        var grid = 0, mlp = 0
        for i in oracle.initial.indices {
            let delta = abs(initial.parameters[i] - oracle.initial[i])
            try checkCache(delta <= (i < 43520 ? 0.01001 : 0.00251), "first update exceeded Adam limit")
            if delta > 0.0001 {
                if i < 43520 { grid += 1 } else { mlp += 1 }
            }
        }
        try checkCache(grid > 0 && mlp > 0, "no grid or MLP gradients")
        // A redraw of a static shot exercises the learning rule independently of camera motion.
        var early = [Double](), late = [Double]()
        for step: UInt32 in 2...96 {
            _ = try capture()
            let result = try completed(step)
            if step <= 9 { early.append(result.loss) }
            if step > 88 { late.append(result.loss) }
        }
        let trained = try completed(96)
        let ratio = late.reduce(0, +) / early.reduce(0, +)
        print(String(format: "First update changed %d grid / %d MLP values | mean loss last 8 / early 8 %.5f | step 96 %.3f dB",
                     grid, mlp, ratio, trained.psnr))
        try checkCache(ratio < 0.8 && ticket.afterCompletion()?.loss == first.loss &&
                       mesh.lastCache?.stats !== ticket.stats, "no learning or reused counters")
        let learned = try model.readback(on: mesh.queue)
        try verifyInference(oracle, base, learned.parameters, learned.image, trained)
        mesh.configureCache(.init(enabled: true, split: true), allowTensor: allowTensor)
        let secondView = try capture(canonical: false)
        try verifySplit(base, secondView, learned.image)
        let reused = try model.readback(on: mesh.queue)
        try checkCache(mesh.lastCache == nil && reused.parameters == learned.parameters &&
                       reused.image == learned.image, "second view mutated the network")
        let split = try capture()
        try checkCache(try completed(97).split, "missing split evidence")
        try verifySplit(base, split, model.readback(on: mesh.queue).image)
        try checkCache(sameFrame(try capture(298), orbit) && mesh.lastCache == nil, "stale orbital evidence")
        mesh.configureCache(.init())
        try checkCache(sameFrame(try capture(), base) && mesh.lastCache == nil, "off restore")
        let resized = try capture(250, 176, 99)
        mesh.configureCache(.init(split: true), allowTensor: allowTensor)
        let afterCut = try capture(250, 176, 99)
        let step98 = try completed(98)
        let rebound = try model.readback(on: mesh.queue)
        try verifySplit(resized, afterCut, rebound.image)
        try verifyInference(oracle, resized, rebound.parameters, rebound.image, step98)
        model.reset()
        _ = try capture(250, 176, 99)
        let reset = try completed(1)
        guard let fresh = mesh.lastCache else { throw PreviewError("Missing reset sample") }
        let afterReset = oracle.initialLoss(source: resized, frameSeed: fresh.frameSeed)
        try checkCache(abs(reset.loss - afterReset) < 0.00001 * max(1, afterReset), "reset retained weights")
        mesh.configureCache(.init())
        print("PASS: training isolation, split, reuse, orbital bypass, off/on, resize, seek, fresh Adam reset")
    }
    if ProcessInfo.processInfo.environment["BOO_CACHE_PROFILE"] == "1" {
        try profileCache(film, mesh)
    }
}

private func profileCache(_ film: FilmRenderer, _ mesh: FilmMeshRenderer) throws {
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 2560, height: 1440, mipmapped: false)
    d.storageMode = .private
    d.usage = .renderTarget
    guard let target = mesh.device.makeTexture(descriptor: d) else { throw PreviewError("No cache profiling target") }
    let saved = (mesh.useMetalFX, mesh.renderHeightLimit)
    defer { mesh.useMetalFX = saved.0; mesh.renderHeightLimit = saved.1 }
    mesh.useMetalFX = true
    for t: Double in [105, 250] {
        for (split, tensor, height) in [(false, true, 1440), (true, true, 1440), (true, true, 1080), (true, false, 1440)] {
            mesh.renderHeightLimit = height
            mesh.configureCache(.init(enabled: true, split: split), allowTensor: tensor && film.pipeline.usesNeuralCaustics)
            mesh.radiance?.reset()
            var ms = [Double](), scores = [Double]()
            for i in -5..<60 {
                let time = try autoreleasepool {
                    try film.renderFilmRasterAndWait(to: target, filmSeconds: t + Double(i) / 60).gpuMilliseconds
                }
                guard let result = mesh.lastCache?.afterCompletion(), result.step == UInt32(i+6), result.split == split,
                      mesh.lastFrameResolution?.height == height, time > 0 else { throw PreviewError("Cache profile route") }
                if i >= 0 { ms.append(time); scores.append(result.psnr) }
            }
            ms.sort()
            print(String(format: "%.0f s | %@ %@ | %dp → 1440p FX %@ | 60 moving GPU p50 %.3f p95 %.3f max %.3f ms | %.2f–%.2f dB",
                         t, mesh.radiance?.tensor == true ? "FP16" : "FP32", split ? "A/B" : "train",
                         height, String(mesh.lastFrameScaled), ms[29], ms[56], ms[59], scores.min()!, scores.max()!))
        }
    }
}
