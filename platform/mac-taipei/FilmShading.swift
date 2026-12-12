import Foundation
import Metal

/// A comparison can run on its own. Closing it restores the underlying switch.
struct FilmNeuralSwitch: Equatable {
    var enabled = false
    var split = false
    var requested: Bool { enabled || split }
}

/// Optional, post-particle HDR inference. Keep the source intact for a failed
/// allocation or encoder. The large HDR target exists only while enabled.
final class FilmShading {
    struct Result {
        let tensor, split: Bool
        let pixels: Int
        let psnr: Double
        var route: String { tensor ? "Metal 4 FP16" : "Metal FP32" }
        var quality: String { String(format: "%.2f dB", psnr) }
    }

    /// One small, unique buffer per submission. A paused frame and another
    /// frame in flight must never read one another's statistics.
    struct Sample {
        let stats: MTLBuffer
        let pixels: Int
        let tensor, split: Bool

        func afterCompletion() -> Result? {
            let total = Double(stats.contents().load(as: Float.self))
            let count = Int(stats.contents().load(fromByteOffset: 4, as: UInt32.self))
            guard count == pixels, count > 0, total.isFinite, total >= 0 else { return nil }
            let mse = total / (65536 * Double(count))
            return Result(tensor: tensor, split: split, pixels: count,
                          psnr: min(99, max(0, -10 * log10(max(1e-10, mse)))))
        }
    }

    private let pipeline: MTLComputePipelineState
    private let network: MTLBuffer
    private let matrices: MTLBuffer
    let allowTensor: Bool
    let tensor: Bool
    private var target: MTLTexture?

    func releaseTarget() { target = nil }

    static func weights(_ file: Data) throws -> [Float] {
        // The build pins the entire BNRL by SHA-256. Don't treat a texture
        // decoder, another layout or a partial file as the grade network.
        let header: [UInt32] = [0x4c524e42, 1, 16, 32, 3, 512, 64, 8]
        guard file.count == 1_095_040, file.starts(with: header.withUnsafeBytes { Data($0) }) else {
            throw PreviewError("Invalid BNRL neural shading header")
        }
        var values = [Float](repeating: 0, count: 1699)
        _ = values.withUnsafeMutableBytes { file.copyBytes(to: $0, from: 40..<(40 + $0.count)) }
        guard values.allSatisfy({ $0.isFinite && abs($0) <= Float(Float16.greatestFiniteMagnitude) }) else {
            throw PreviewError("Invalid BNRL neural shading weights")
        }
        return values
    }

    init(device: MTLDevice, resources: URL, allowTensor: Bool = true) throws {
        self.allowTensor = allowTensor
        let file = try Data(contentsOf: resources.appendingPathComponent("neural_networks.bin"), options: .mappedIfSafe)
        let values = try Self.weights(file)
        guard let network = device.makeBuffer(bytes: values, length: values.count * 4, options: .storageModeShared) else {
            throw PreviewError("Cannot allocate neural shading weights")
        }
        self.network = network
        let lib = try device.makeLibrary(URL: resources.appendingPathComponent("shading.metallib"))
        func makePipeline(_ useTensor: Bool) throws -> MTLComputePipelineState {
            let constants = MTLFunctionConstantValues()
            var enabled = useTensor
            constants.setConstantValue(&enabled, type: .bool, index: 0)
            let fn = try lib.makeFunction(name: "filmNeuralGrade", constantValues: constants)
            let pso = try device.makeComputePipelineState(function: fn)
            guard pso.threadExecutionWidth == 32, pso.maxTotalThreadsPerThreadgroup >= 64 else {
                throw PreviewError("Neural shading requires two 32-lane SIMD groups")
            }
            return pso
        }
        if allowTensor, device.supportsFamily(.apple10), let pso = try? makePipeline(true) {
            var packed = [Float16](repeating: 0, count: 1536 + 32 * 8)
            for (base, start, rows, columns, pitch) in [(0, 0, 32, 16, 32), (544, 512, 32, 32, 32), (1600, 1536, 3, 32, 8)] {
                for i in 0..<columns {
                    for j in 0..<rows { packed[start + i * pitch + j] = Float16(values[base + j * columns + i]) }
                }
            }
            if let buffer = device.makeBuffer(bytes: packed, length: packed.count * 2, options: .storageModeShared) {
                matrices = buffer
                pipeline = pso
                tensor = true
                return
            }
        }
        // No tensor hardware or the optimized pipeline failed to initialize.
        matrices = network
        pipeline = try makePipeline(false)
        tensor = false
    }

    func encode(_ command: MTLCommandBuffer, source: MTLTexture, depth: MTLTexture,
                split: Bool) -> (MTLTexture, Sample)? {
        let width = source.width, height = source.height
        guard width == depth.width, height == depth.height else { return nil }
        if target?.width != width || target?.height != height {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width,
                                                               height: height, mipmapped: false)
            desc.storageMode = .private
            desc.usage = [.shaderRead, .shaderWrite]
            target = source.device.makeTexture(descriptor: desc)
            target?.label = "Film neural shading HDR"
        }
        var zero: UInt64 = 0
        guard let target,
              let stats = source.device.makeBuffer(bytes: &zero, length: 8, options: .storageModeShared),
              let encoder = command.makeComputeCommandEncoder() else { return nil }
        var compare: UInt32 = split ? 1 : 0
        encoder.label = tensor ? "Neural shading · Metal 4 tensor" : "Neural shading · scalar"
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(depth, index: 1)
        encoder.setTexture(target, index: 2)
        encoder.setBuffer(network, offset: 0, index: 0)
        encoder.setBuffer(matrices, offset: 0, index: 1)
        encoder.setBuffer(stats, offset: 0, index: 2)
        encoder.setBytes(&compare, length: 4, index: 3)
        encoder.dispatchThreadgroups(MTLSize(width: (width + 7) / 8, height: (height + 7) / 8, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        encoder.endEncoding()
        return (target, Sample(stats: stats, pixels: width * height, tensor: tensor, split: split))
    }
}
