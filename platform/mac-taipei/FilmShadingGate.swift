import Foundation
import Metal
import simd

private typealias Color3 = SIMD3<Float>
private typealias GradeFrame = FilmMeshRenderer.GateCapture

private func requireGrade(_ test: Bool, _ label: String) throws {
    if !test { throw PreviewError("Neural shading: \(label)") }
}

/// Independent scalar evaluation from the original row-major FP32 bytes.
/// Measure the network and analytic reference separately in tone-mapped RGB.
private struct GradeOracle {
    let w: [Float]
    private static let luma = Color3(0.2126, 0.7152, 0.0722)

    func evaluate(_ c: Color3, _ depth: Float, _ u: Float, _ v: Float) -> (Color3, Color3) {
        let y = dot(c, Self.luma)
        let d = max(0, min(1, depth / (depth + 4)))
        let r2 = (u - 0.5) * (u - 0.5) + (v - 0.5) * (v - 0.5)
        let t = c / (1 + c)
        let x = [t.x, t.y, t.z, y / (1 + y), log2(y + 0.0001) / 12, d, d*d, u, v, r2,
                 sin(.pi*u), cos(.pi*u), sin(.pi*v), cos(.pi*v), sin(2*Float.pi*u), sin(2*Float.pi*v)]
        func layer(_ input: [Float], _ start: Int, _ outputs: Int) -> [Float] {
            (0..<outputs).map { row in
                var sum = w[start + outputs * input.count + row]
                for j in input.indices { sum += w[start + row * input.count + j] * input[j] }
                return outputs == 3 ? sum : max(sum, 0)
            }
        }
        let values = layer(layer(layer(x, 0, 32), 544, 32), 1600, 3)
        let prediction = simd_clamp(t + Color3(values), .zero, Color3(repeating: 0.999))
        var ref = Color3(dot(c, Color3(0.92, 0.06, 0.02)), dot(c, Color3(0.05, 0.89, 0.06)),
                         dot(c, Color3(0.02, 0.07, 0.91)))
        ref += Color3(0.02, 0.0124, 0.016) * exp(-6 * dot(ref, Self.luma))
        ref /= (1 + 0.04 * ref)
        let haze = dot(ref, Self.luma) * Color3(0.85, 0.95, 1.15)
        ref += (haze - ref) * (0.1 * d * d)
        ref *= 1 - 0.22 * r2
        return (prediction, ref / (1 + ref))
    }

    func check(_ base: GradeFrame, _ full: GradeFrame, _ split: GradeFrame, _ result: FilmShading.Result,
               at time: Double) throws {
        let pixels = base.width * base.height
        try requireGrade(pixels == result.pixels && base.hdr.count == pixels * 4 &&
                         full.hdr.count == base.hdr.count && split.hdr.count == base.hdr.count, "pixel count")
        try requireGrade(full.distance == base.distance && full.dofDistance == base.dofDistance &&
                         split.distance == base.distance && split.dofDistance == base.dofDistance, "depth changed")
        try requireGrade(full.canvasClean != base.canvasClean && full.output != base.output &&
                         split.canvasClean != base.canvasClean && split.output != full.output, "no visible effect")
        var maximum: Float = 0
        var mse = 0.0, analytic = 0.0
        var left = 0, right = 0, line = 0
        let divider = Color3(2, 2.4, 2.2)
        for p in 0..<pixels {
            let k = p * 4, x = p % base.width, y = p / base.width
            let side = 2 * x + 1 - base.width
            guard base.hdr[k+3] == full.hdr[k+3], base.hdr[k+3] == split.hdr[k+3] else {
                throw PreviewError("Neural shading alpha changed at \(x),\(y)")
            }
            var rgb = Color3.zero, graded = Color3.zero
            for j in 0..<3 {
                rgb[j] = max(0, Float(Float16(bitPattern: base.hdr[k+j])))
                graded[j] = Float(Float16(bitPattern: full.hdr[k+j]))
                let expected = abs(side) < 3 ? Float16(divider[j]).bitPattern :
                    side < 0 ? Float16(rgb[j]).bitPattern : full.hdr[k+j]
                guard graded[j].isFinite, graded[j] >= 0, split.hdr[k+j] == expected else {
                    throw PreviewError("Neural shading split/HDR mismatch at \(x),\(y),\(j)")
                }
            }
            if abs(side) < 3 { line += 1 } else if side < 0 { left += 1 } else { right += 1 }
            let (expected, grade) = evaluate(rgb, Float(bitPattern: base.distance[p]),
                                             (Float(x) + 0.5) / Float(base.width), (Float(y) + 0.5) / Float(base.height))
            let actual = graded / (1 + graded)
            let diff = actual - expected
            maximum = max(maximum, simd_reduce_max(abs(diff)))
            mse += Double(dot(diff, diff))
            analytic += Double(dot(actual - grade, actual - grade))
        }
        let rms = sqrt(mse / Double(3 * pixels))
        let quality = -10 * log10(analytic / Double(3 * pixels))
        print(String(format: "%6.2f s | %dx%d | %@ | FP32 RMS %.7f max %.7f | analytic CPU %.3f GPU %.3f dB | A/B %d + %d + %d",
                     time, base.width, base.height, result.route, rms, maximum, quality, result.psnr, left, line, right))
        try requireGrade(line == (base.width % 2 == 0 ? 2 : 3) * base.height && left == right, "split bounds")
        try requireGrade(rms < (result.tensor ? 0.00015 : 0.0001) &&
                         maximum < (result.tensor ? 0.001 : 0.0002), "network mismatch at \(time)")
        try requireGrade(abs(quality - result.psnr) < 0.25, "analytic PSNR mismatch at \(time)")
    }
}

func runFilmShadingGate(_ film: FilmRenderer) throws {
    let mesh = try film.receiverCheckRenderer()
    let saved = (mesh.shadingRequest, mesh.renderHeightLimit, mesh.useMetalFX)
    defer {
        mesh.configureShading(saved.0)
        mesh.renderHeightLimit = saved.1
        mesh.useMetalFX = saved.2
    }
    let file = try Data(contentsOf: film.resourcesURL.appendingPathComponent("neural_networks.bin"))
    let oracle = GradeOracle(w: try FilmShading.weights(file))
    let center = oracle.evaluate(Color3(1, 0.5, 0.25), 4, 0.5, 0.5).0
    let corner = oracle.evaluate(Color3(4, 0.25, 2), 12, 0.125, 0.875).0
    try requireGrade(length(center - Color3(0.47559546, 0.33385443, 0.22121478)) < 1e-6 &&
                     length(corner - Color3(0.74632857, 0.34639805, 0.62384088)) < 1e-6, "CPU fixtures")
    var damaged = file
    damaged[40..<44] = Data([0, 0, 128, 127])
    try requireGrade((try? FilmShading.weights(damaged)) == nil &&
                     (try? FilmShading.weights(Data(file.prefix(6836)))) == nil, "invalid weight acceptance")
    func same(_ a: GradeFrame, _ b: GradeFrame) -> Bool {
        a.output == b.output && a.hdr == b.hdr && a.distance == b.distance &&
        a.dofDistance == b.dofDistance && a.canvasClean == b.canvasClean
    }
    func frame(_ t: Double, _ width: Int, _ height: Int) throws -> GradeFrame {
        try autoreleasepool {
            try mesh.gateCapture(width: width, height: height, filmSeconds: t,
                                 sceneID: film.sceneState(at: t).id, edition: film.edition)
        }
    }
    mesh.configureShading(.init())
    let orbit = try frame(298, 176, 99)
    let cues: [Double] = [8, 65, 95, 105, 154, 197, 213, 228, 250, 333]
    for automatic in [true, false] {
        let tensor = automatic && film.pipeline.usesNeuralCaustics
        for (i, t) in (automatic ? cues : [105, 250]).enumerated() {
            let (w, h) = t == 250 ? (640, 360) : (i % 2 == 0 ? (176, 99) : (171, 96))
            let base = try frame(t, w, h)
            try requireGrade(base.width == w && base.height == h, "unexpected canvas size")
            try requireGrade(mesh.lastShading == nil, "disabled pass")
            mesh.configureShading(.init(enabled: true), allowTensor: tensor)
            let full = try frame(t, w, h)
            guard let sample = mesh.lastShading, let result = sample.afterCompletion() else {
                throw PreviewError("Neural shading missing completed result at \(t)")
            }
            try requireGrade(!result.split && result.tensor == (tensor && mesh.device.supportsFamily(.apple10)),
                             "incorrect shading route")
            mesh.configureShading(.init(split: true), allowTensor: tensor)
            let split = try frame(t, w, h)
            guard let splitSample = mesh.lastShading, let compared = splitSample.afterCompletion() else {
                throw PreviewError("Missing split result")
            }
            try requireGrade(sample.stats !== splitSample.stats, "shared statistics across submissions")
            try requireGrade(compared.split && compared.pixels == result.pixels &&
                             abs(compared.psnr - result.psnr) < 0.001, "split changed PSNR")
            try oracle.check(base, full, split, result, at: t)
            if t == 105 {
                try requireGrade(same(try frame(298, 176, 99), orbit) && mesh.lastShading == nil, "orbital bypass")
                mesh.configureShading(.init(enabled: true), allowTensor: tensor)
                _ = try frame(8, 160, 90)
                try requireGrade(mesh.lastShading?.afterCompletion()?.pixels == 160 * 90 &&
                                 sample.afterCompletion()?.psnr == result.psnr, "resize overwrote an earlier sample")
                try requireGrade(same(try frame(t, w, h), full), "active resize / seek")
            }
            try requireGrade(sample.afterCompletion()?.psnr == result.psnr, "submission reused an earlier sample")
            mesh.configureShading(.init())
            try requireGrade(same(try frame(t, w, h), base) && mesh.lastShading == nil, "off restore")
        }
    }
    print("PASS: original weights, scalar and automatic routes, HDR alpha, depth, split, orbital bypass, resize and exact restore")
    if ProcessInfo.processInfo.environment["BOO_SHADING_PROFILE"] == "1" {
        try profileShading(film, mesh)
    }
}

private func profileShading(_ film: FilmRenderer, _ mesh: FilmMeshRenderer) throws {
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 2560, height: 1440, mipmapped: false)
    desc.storageMode = .private
    desc.usage = .renderTarget
    guard let output = mesh.device.makeTexture(descriptor: desc) else { throw PreviewError("No profiling target") }
    mesh.useMetalFX = true
    for t: Double in [105, 250] {
        for (enabled, tensor, height) in [(false, true, 1440), (true, true, 1440), (true, true, 1080), (true, false, 1440)] {
            mesh.configureShading(.init())
            mesh.configureShading(.init(enabled: enabled), allowTensor: tensor && film.pipeline.usesNeuralCaustics)
            mesh.renderHeightLimit = height
            var ms = [Double](), scores = [Double]()
            var label = "raster"
            for i in -5..<60 {
                let result = try autoreleasepool {
                    try film.renderFilmRasterAndWait(to: output, filmSeconds: t + Double(i) / 60)
                }
                let sample = mesh.lastShading?.afterCompletion()
                try requireGrade((sample != nil) == enabled && mesh.lastFrameResolution?.height == height &&
                                 result.gpuMilliseconds > 0, "profiling route")
                if i >= 0 {
                    ms.append(result.gpuMilliseconds)
                    if let sample {
                        label = sample.route
                        scores.append(sample.psnr)
                    }
                }
            }
            ms.sort()
            let quality = scores.isEmpty ? "" : String(format: " | %.2f–%.2f dB", scores.min()!, scores.max()!)
            print(String(format: "%.0f s | %@ | %dp → 1440p FX %@ | 60 offscreen GPU p50 %.3f p95 %.3f max %.3f ms%@",
                         t, label, height, String(mesh.lastFrameScaled), ms[29], ms[56], ms[59], quality))
        }
    }
}
