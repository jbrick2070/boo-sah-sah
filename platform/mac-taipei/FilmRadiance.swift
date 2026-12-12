import Foundation
import Metal

/// The Windows radiance cache learns the HDR picture without modifying it.
/// Only the comparison substitutes the half-resolution reconstruction.
final class FilmRadiance {
    static let parameterCount = 43_520 + 1_475
    static let sampleCount = 16_384

    struct Result {
        let step: UInt32
        let loss: Double
        let tensor, split: Bool
        var psnr: Double { min(99, max(0, -10 * log10(max(1e-10, loss)))) }
        var quality: String { String(format: "%.2f dB", psnr) }
        var route: String { tensor ? "Metal 4 FP16" : "Metal FP32" }
    }

    struct Sample {
        let stats: MTLBuffer
        let step, frameSeed: UInt32
        let tensor, split: Bool

        // Each command owns its loss and sample count. Counters describe the
        // pre-update training error in log RGB, not an error against a PC image.
        func afterCompletion() -> Result? {
            let total = Double(stats.contents().load(as: Float.self))
            let count = Int(stats.contents().load(fromByteOffset: 4, as: UInt32.self))
            guard count == FilmRadiance.sampleCount, total.isFinite, total >= 0 else { return nil }
            return Result(step: step, loss: total / (65536 * Double(count)), tensor: tensor, split: split)
        }
    }

    private let initialize, train, update, infer, compare: MTLComputePipelineState
    private let pack: MTLComputePipelineState?
    let allowTensor: Bool
    var tensor: Bool { pack != nil }
    private let parameters, adam, gradients, matrices: MTLBuffer
    private var prediction: MTLTexture?
    private var comparison: MTLTexture?
    private var lastCommand: MTLCommandBuffer?
    private var step: UInt32 = 0

    init(device: MTLDevice, resources: URL, allowTensor: Bool) throws {
        self.allowTensor = allowTensor
        let library = try device.makeLibrary(URL: resources.appendingPathComponent("radiance.metallib"))
        func pipeline(_ name: String, tensor: Bool? = nil, group: Int = 64) throws -> MTLComputePipelineState {
            let f: MTLFunction
            if var tensor {
                let constants = MTLFunctionConstantValues()
                constants.setConstantValue(&tensor, type: .bool, index: 0)
                f = try library.makeFunction(name: name, constantValues: constants)
            } else if let function = library.makeFunction(name: name) {
                f = function
            } else {
                throw PreviewError("Missing Metal function \(name)")
            }
            let pso = try device.makeComputePipelineState(function: f)
            guard pso.maxTotalThreadsPerThreadgroup >= group, tensor != true || pso.threadExecutionWidth == 32 else {
                throw PreviewError("Unsupported Metal threadgroup for \(name)")
            }
            return pso
        }
        func buffer(_ length: Int, _ name: String) throws -> MTLBuffer {
            guard let b = device.makeBuffer(length: length, options: .storageModePrivate) else {
                throw PreviewError("Could not allocate radiance cache \(name)")
            }
            b.label = "Radiance cache · \(name)"
            return b
        }
        initialize = try pipeline("cacheInit")
        train = try pipeline("cacheTrain", group: 128)
        update = try pipeline("cacheUpdate")
        compare = try pipeline("cacheSplit")
        parameters = try buffer(Self.parameterCount * 4, "network and grid")
        adam = try buffer(Self.parameterCount * 8, "Adam")
        gradients = try buffer(Self.parameterCount * 4, "gradients")
        if allowTensor, device.supportsFamily(.apple10),
           let packer = try? pipeline("cachePack"),
           let optimized = try? pipeline("cacheInfer", tensor: true),
           let weights = try? buffer(1792 * 2, "FP16 matrices") {
            pack = packer
            infer = optimized
            matrices = weights
        } else {
            pack = nil
            infer = try pipeline("cacheInfer", tensor: false)
            matrices = parameters
        }
    }

    // Parameter buffers stay on the film queue across toggles, cuts, seeks
    // and resolution changes. Reset explicitly on Restore Defaults.
    func releaseImages() { prediction = nil; comparison = nil }
    func reset() {
        releaseImages()
        step = 0
        lastCommand = nil
    }

    func encode(_ command: MTLCommandBuffer, hdr: MTLTexture, depth: MTLTexture,
                frame: UInt32, split: Bool, canonical: Bool) -> (image: MTLTexture?, sample: Sample?)? {
        let width = hdr.width, height = hdr.height
        guard depth.width == width && depth.height == height else { return nil }
        let w = (width + 1) / 2, h = (height + 1) / 2
        func image(_ existing: MTLTexture?, _ x: Int, _ y: Int, _ name: String) -> MTLTexture? {
            if let existing, existing.width == x, existing.height == y { return existing }
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: x, height: y, mipmapped: false)
            d.storageMode = .private
            d.usage = [.shaderRead, .shaderWrite]
            let texture = hdr.device.makeTexture(descriptor: d)
            texture?.label = "Radiance cache · \(name)"
            return texture
        }
        if let lastCommand, lastCommand.commandQueue !== command.commandQueue ||
            lastCommand.status == .notEnqueued || lastCommand.status == .error {
            // Never consume uncommitted updates as a trained model.
            reset()
        }
        if canonical { prediction = image(prediction, w, h, "prediction") }
        guard let prediction, prediction.width == w, prediction.height == h else { return nil }
        comparison = split ? image(comparison, width, height, "comparison") : nil
        guard !split || comparison != nil else { return nil }
        func encodePass(_ pso: MTLComputePipelineState, _ groups: MTLSize, _ threads: MTLSize,
                        _ bind: (MTLComputeCommandEncoder) -> Void) -> Bool {
            guard let enc = command.makeComputeCommandEncoder() else { return false }
            enc.setComputePipelineState(pso)
            bind(enc)
            enc.dispatchThreadgroups(groups, threadsPerThreadgroup: threads)
            enc.endEncoding()
            return true
        }
        let tile = MTLSize(width: 8, height: 8, depth: 1)
        func tiles(_ x: Int, _ y: Int) -> MTLSize { MTLSize(width: (x+7)/8, height: (y+7)/8, depth: 1) }
        func linear(_ count: Int) -> MTLSize { MTLSize(width: count, height: 1, depth: 1) }
        var sample: Sample?
        if canonical {
            var zero: UInt64 = 0
            guard let stats = hdr.device.makeBuffer(bytes: &zero, length: 8, options: .storageModeShared) else { return nil }
            let next = step &+ 1
            var constants = SIMD2<UInt32>(frame, next)
            let groups = linear((Self.parameterCount + 63) / 64)
            func state(_ enc: MTLComputeCommandEncoder) {
                enc.setBuffer(parameters, offset: 0, index: 0)
                enc.setBuffer(adam, offset: 0, index: 1)
                enc.setBuffer(gradients, offset: 0, index: 2)
            }
            // Separate encoders and tracked resources order all writes on the
            // film queue. Never block the CPU for a training result.
            if step == 0 && !encodePass(initialize, groups, linear(64), state) { return nil }
            guard encodePass(train, linear(Self.sampleCount / 128), linear(128), { enc in
                enc.label = "Radiance cache · train 16,384"
                enc.setBuffer(parameters, offset: 0, index: 0)
                enc.setBuffer(gradients, offset: 0, index: 2)
                enc.setBuffer(stats, offset: 0, index: 3)
                enc.setBytes(&constants, length: 8, index: 4)
                enc.setTexture(hdr, index: 0)
                enc.setTexture(depth, index: 1)
            }), encodePass(update, groups, linear(64), { enc in
                enc.label = "Radiance cache · Adam"
                state(enc)
                enc.setBytes(&constants, length: 8, index: 4)
            }) else { reset(); return nil }
            if let pack, !encodePass(pack, linear(1792 / 64), linear(64), { enc in
                enc.setBuffer(parameters, offset: 0, index: 0)
                enc.setBuffer(matrices, offset: 0, index: 5)
            }) { reset(); return nil }
            guard encodePass(infer, tiles(w, h), tile, { enc in
                enc.label = "Radiance cache · infer"
                enc.setBuffer(parameters, offset: 0, index: 0)
                enc.setBuffer(matrices, offset: 0, index: 5)
                enc.setTexture(depth, index: 1)
                enc.setTexture(prediction, index: 2)
            }) else { reset(); return nil }
            step = next
            lastCommand = command
            sample = Sample(stats: stats, step: step, frameSeed: frame, tensor: tensor, split: split)
        }
        if let comparison, !encodePass(compare, tiles(width, height), tile, { enc in
            enc.label = "Radiance cache · comparison"
            enc.setTexture(hdr, index: 0)
            enc.setTexture(prediction, index: 2)
            enc.setTexture(comparison, index: 3)
        }) { return nil }
        return (comparison, sample)
    }

    /// Synchronous readback for the numerical gate only.
    func readback(on queue: MTLCommandQueue) throws -> (parameters: [Float], image: [UInt16]) {
        guard let prediction, let cmd = queue.makeCommandBuffer(),
              let weights = queue.device.makeBuffer(length: parameters.length, options: .storageModeShared),
              let pixels = queue.device.makeBuffer(length: prediction.width * prediction.height * 8, options: .storageModeShared),
              let blit = cmd.makeBlitCommandEncoder() else { throw PreviewError("No cache readback") }
        blit.copy(from: parameters, sourceOffset: 0, to: weights, destinationOffset: 0, size: parameters.length)
        blit.copy(from: prediction, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                  sourceSize: MTLSize(width: prediction.width, height: prediction.height, depth: 1),
                  to: pixels, destinationOffset: 0, destinationBytesPerRow: prediction.width * 8,
                  destinationBytesPerImage: pixels.length)
        blit.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        guard cmd.status == .completed else { throw PreviewError("Cache readback failed") }
        return (Array(UnsafeBufferPointer(start: weights.contents().assumingMemoryBound(to: Float.self),
                                          count: Self.parameterCount)),
                Array(UnsafeBufferPointer(start: pixels.contents().assumingMemoryBound(to: UInt16.self),
                                          count: prediction.width * prediction.height * 4)))
    }
}
