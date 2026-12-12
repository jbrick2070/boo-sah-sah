import CoreGraphics
import CoreML
import CryptoKit
import Foundation
import os

enum OrchidDevice: String, CaseIterable {
    case neural = "CPU + ANE", gpu = "CPU + GPU", cpu = "CPU"

    var units: MLComputeUnits {
        switch self {
        case .neural: return .cpuAndNeuralEngine
        case .gpu: return .cpuAndGPU
        case .cpu: return .cpuOnly
        }
    }
    var signpost: StaticString {
        switch self {
        case .neural: return "Orchid Auto"
        case .gpu: return "Orchid GPU"
        case .cpu: return "Orchid CPU"
        }
    }
}

struct OrchidResult {
    let original, decoded, errorMap: CGImage
    let psnr, milliseconds: Double
    /// Core ML's preferred device counts. The plan does not measure device occupancy.
    let plan: String
    let device: OrchidDevice
}

/// The Glass Orchid solo from neural_rendering.hlsl. No model or image data is
/// loaded during film playback. The caller runs this work off the main thread.
enum OrchidDecoder {
    private static let side = 512
    private static let pixels = side * side
    private static let latentSide = 64
    private static let decoderBytes = 1699 * 4
    static let payloadBytes = decoderBytes + 16 * 4 + latentSide * latentSide * 8
    static let compressionRatio = Double(pixels * 4) / Double(payloadBytes)

    private enum Failure: Error { case invalidAsset, invalidTensor, invalidImage, invalidPrediction }

    static func run(resources: URL, device: OrchidDevice) async throws -> OrchidResult {
        try Task.checkCancellation()
        let url = resources.appendingPathComponent("OrchidDecoder.mlmodelc")
        let data = try Data(contentsOf: resources.appendingPathComponent("neural_networks.bin"))
        let referenceOffset = 40 + decoderBytes + payloadBytes
        guard data.count == referenceOffset + pixels * 4,
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined()
                == "c616aa333f6f14a82a04d8650d57ec0ecdd49675b9bc2efba27668c3195df998"
        else { throw Failure.invalidAsset }

        // Keep the input independent of the reference, which is used for scoring only.
        let input = try features(data.subdata(in: (40 + 2 * decoderBytes)..<referenceOffset))
        let provider = try MLDictionaryFeatureProvider(dictionary: ["features": MLFeatureValue(multiArray: input)])
        let reference = data.subdata(in: referenceOffset..<data.count)
        if device != .cpu {
            do {
                return try await decode(url, input: provider, reference: reference, device: device)
            } catch {
                try Task.checkCancellation()
                NSLog("Orchid decoder retrying on CPU: %@", String(describing: error))
            }
        }
        return try await decode(url, input: provider, reference: reference, device: .cpu)
    }

    private static func decode(_ url: URL, input: MLFeatureProvider, reference: Data,
                               device: OrchidDevice) async throws -> OrchidResult {
        let config = MLModelConfiguration()
        config.computeUnits = device.units
        config.modelDisplayName = device == .neural ? "Glass Orchid" : device == .cpu ? "Glass Orchid CPU" : "Glass Orchid GPU"
        let model = try MLModel(contentsOf: url, configuration: config)
        let plan = await placement(url, config)
        try Task.checkCancellation()
        try autoreleasepool { _ = try model.prediction(from: input) } // warmup
        let trace = CommandLine.arguments.contains("--trace-orchid")
        let signpost = OSSignposter(logHandle: OSLog(subsystem: "org.boosahsah.grafx", category: .pointsOfInterest))
        let event = device.signpost
        if trace { try await Task.sleep(for: .milliseconds(350)) }
        var times = [Double]()
        var output: MLMultiArray?
        for _ in 0..<(trace ? 101 : 7) {
            try Task.checkCancellation()
            try autoreleasepool {
                let interval = signpost.beginInterval(event)
                defer { signpost.endInterval(event, interval) }
                let start = ProcessInfo.processInfo.systemUptime
                let result = try model.prediction(from: input)
                times.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
                output = result.featureValue(for: "rgb")?.multiArrayValue
            }
        }
        guard let output, output.dataType == .float32, output.shape == [3, 512, 512] else {
            throw Failure.invalidTensor
        }
        let images = try compare(output, reference)
        return OrchidResult(original: try image(reference), decoded: try image(images.rgb),
                            errorMap: try image(images.error), psnr: images.psnr,
                            milliseconds: times.sorted()[times.count / 2], plan: plan, device: device)
    }

    private static func placement(_ url: URL, _ config: MLModelConfiguration) async -> String {
        guard let plan = try? await MLComputePlan.load(contentsOf: url, configuration: config),
              case .neuralNetwork(let network) = plan.modelStructure else { return "—" }
        var counts = [String: Int]()
        for layer in network.layers {
            switch plan.deviceUsage(for: layer)?.preferred {
            case .neuralEngine: counts["ANE", default: 0] += 1
            case .cpu: counts["CPU", default: 0] += 1
            case .gpu: counts["GPU", default: 0] += 1
            default: break
            }
        }
        if counts.isEmpty { return "—" }
        return counts.sorted(by: { $0.key < $1.key })
            .map { "\($0.key) \($0.value)/\(network.layers.count)" }.joined(separator: " · ")
    }

    private static func features(_ bytes: Data) throws -> MLMultiArray {
        let array = try MLMultiArray(shape: [16, 512, 512], dataType: .float32)
        // Eight FP32 scales and offsets followed by the quantized 64×64×8 grid.
        let lut = bytes.prefix(64).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let grid = bytes.dropFirst(64).enumerated().map { i, q in
            Float(q) * lut[i % 8] + lut[8 + i % 8]
        }
        let axis = (0..<side).map { i -> (Int, Int, Float) in
            let f = (Float(i) + 0.5) * Float(latentSide) / Float(side) - 0.5
            let base = Int(floor(f))
            return (max(base, 0), min(base + 1, latentSide - 1), f - floor(f))
        }
        try array.withUnsafeMutableBufferPointer(ofType: Float.self) { p, strides in
            guard strides == [pixels, side, 1], p.count == 16 * pixels else { throw Failure.invalidTensor }
            for y in 0..<side {
                let (y0, y1, ty) = axis[y]
                for x in 0..<side {
                    let (x0, x1, tx) = axis[x]
                    for c in 0..<8 {
                        let a = grid[(y0 * latentSide + x0) * 8 + c]
                        let b = grid[(y0 * latentSide + x1) * 8 + c]
                        let d = grid[(y1 * latentSide + x0) * 8 + c]
                        let e = grid[(y1 * latentSide + x1) * 8 + c]
                        let top = a + tx * (b - a)
                        p[c * pixels + y * side + x] = top + ty * (d + tx * (e - d) - top)
                    }
                }
            }
            for frequency in 1...2 {
                let scale = Float(2 * Double.pi) * Float(frequency * latentSide) / Float(side)
                let angles = (0..<side).map { scale * (Float($0) + 0.5) }
                let sine = angles.map { sin($0) }, cosine = angles.map { cos($0) }
                let base = (8 + 4 * (frequency - 1)) * pixels
                for y in 0..<side {
                    for x in 0..<side {
                        let i = base + y * side + x
                        p[i] = sine[x]
                        p[i + pixels] = cosine[x]
                        p[i + 2 * pixels] = sine[y]
                        p[i + 3 * pixels] = cosine[y]
                    }
                }
            }
        }
        return array
    }

    private static func heat(_ value: Float) -> SIMD3<Float> {
        let navy = SIMD3<Float>(0.010, 0.016, 0.045), violet = SIMD3<Float>(0.20, 0.07, 0.42)
        let orchid = SIMD3<Float>(0.95, 0.24, 0.52), pearl = SIMD3<Float>(1, 0.93, 0.82)
        if value < 0.33 { return navy + (violet - navy) * (value / 0.33) }
        if value < 0.66 { return violet + (orchid - violet) * ((value - 0.33) / 0.33) }
        return orchid + (pearl - orchid) * ((min(value, 1) - 0.66) / 0.34)
    }

    private static func compare(_ output: MLMultiArray, _ reference: Data) throws
        -> (rgb: Data, error: Data, psnr: Double) {
        var rgb = [UInt8](repeating: 255, count: pixels * 4)
        var error = rgb
        var sse = 0
        try output.withUnsafeBufferPointer(ofType: Float.self) { p in
            let s = output.strides.map(\.intValue)
            guard s.count == 3, s.allSatisfy({ $0 > 0 }),
                  2 * s[0] + (side - 1) * (s[1] + s[2]) < p.count else { throw Failure.invalidTensor }
            for i in 0..<pixels {
                let src = (i / side) * s[1] + (i % side) * s[2]
                var local = 0
                for c in 0..<3 {
                    let value = p[src + c * s[0]]
                    guard value.isFinite else { throw Failure.invalidPrediction }
                    let byte = UInt8((255 * min(1, max(0, value))).rounded(.toNearestOrEven))
                    rgb[i * 4 + c] = byte
                    let delta = Int(byte) - Int(reference[i * 4 + c])
                    local += delta * delta
                }
                sse += local
                let color = heat(sqrt(Float(local)) * (4 / 255))
                for c in 0..<3 { error[i * 4 + c] = UInt8((255 * color[c]).rounded()) }
            }
        }
        guard sse > 0 else { throw Failure.invalidPrediction }
        let psnr = 10 * log10(Double(255 * 255 * pixels * 3) / Double(sse))
        return (Data(rgb), Data(error), psnr)
    }

    private static func image(_ data: Data) throws -> CGImage {
        guard let provider = CGDataProvider(data: data as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: side * 4, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw Failure.invalidImage }
        return image
    }
}
