import Metal

private struct TaipeiTargets {
    let hdr: MTLTexture
    let distance: MTLTexture
    let bloom: [MTLTexture]

    init(device: MTLDevice, width: Int, height: Int) throws {
        func makeTarget(_ format: MTLPixelFormat, _ width: Int, _ height: Int, _ label: String) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: width, height: height, mipmapped: false)
            descriptor.storageMode = .private
            descriptor.usage = [.renderTarget, .shaderRead]
            guard let texture = device.makeTexture(descriptor: descriptor) else {
                throw PreviewError("Could not allocate \(label) at \(width)×\(height).")
            }
            texture.label = label
            return texture
        }

        hdr = try makeTarget(.rgba16Float, width, height, "Scene HDR")
        distance = try makeTarget(.r32Float, width, height, "Scene distance")
        bloom = try (1...Int(TaipeiBloomLevels)).map { level in
            try makeTarget(.rgba16Float, max(1, width >> level), max(1, height >> level), "Bloom \(level)")
        }
    }
}

/// The Metal device and queue every renderer shares, and the stand-alone 60 s Taipei slice.
final class TaipeiPipeline {
    /// What the slice draws with.
    private struct Slice {
        let tensorPipeline: MTLComputePipelineState
        let sirenWeights: MTLBuffer?
        let scenePipeline: MTLRenderPipelineState
        let bloomDown: MTLRenderPipelineState
        let bloomUp: MTLRenderPipelineState
        let composite: MTLRenderPipelineState
        let tensorField: MTLTexture
        let linearClamp: MTLSamplerState
    }

    let device: MTLDevice
    let queue: MTLCommandQueue
    /// The tensor network was asked for and this GPU family has it. The film then checks its own pipeline.
    let wantsNeuralCaustics: Bool
    private let library: MTLLibrary
    private let sliceLock = NSLock()
    private var builtSlice: Slice?
    private var targets: TaipeiTargets?

    var usesNeuralCaustics: Bool { (try? slice())?.sirenWeights != nil }

    func makeFunction(named name: String) -> MTLFunction? { library.makeFunction(name: name) }

    init(libraryURL: URL, useNeuralCaustics: Bool) throws {
        guard let device = StartupTrace.span("Metal device", { MTLCreateSystemDefaultDevice() }),
              let queue = device.makeCommandQueue() else {
            throw PreviewError("A Metal device is required.")
        }
        self.device = device
        self.queue = queue
        queue.label = "Taipei render queue"
        wantsNeuralCaustics = useNeuralCaustics && device.supportsFamily(.apple10)
        library = try StartupTrace.span("library Taipei.metallib") { try device.makeLibrary(URL: libraryURL) }
    }

    /// Only `--m1-slice` and the technology probes draw with the slice, so it is built when one of them first asks and
    /// an ordinary launch does not compile its shaders.
    private func slice() throws -> Slice {
        sliceLock.lock()
        defer { sliceLock.unlock() }
        if let builtSlice { return builtSlice }
        let slice = try makeSlice()
        builtSlice = slice
        return slice
    }

    /// Reports a slice that cannot be built before any window opens.
    func prepareSlice() throws { _ = try slice() }

    private func makeSlice() throws -> Slice {
        func function(_ name: String) throws -> MTLFunction {
            guard let function = library.makeFunction(name: name) else {
                throw PreviewError("The Metal library is missing \(name).")
            }
            return function
        }

        func renderPipeline(_ fragment: String, vertex: String = "previewVertex",
                            formats: [MTLPixelFormat], additive: Bool = false) throws -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.label = fragment
            descriptor.vertexFunction = try function(vertex)
            descriptor.fragmentFunction = try function(fragment)
            for (index, format) in formats.enumerated() {
                descriptor.colorAttachments[index].pixelFormat = format
            }
            if additive {
                let color = descriptor.colorAttachments[0]!
                color.isBlendingEnabled = true
                color.sourceRGBBlendFactor = .one
                color.destinationRGBBlendFactor = .one
                color.sourceAlphaBlendFactor = .one
                color.destinationAlphaBlendFactor = .zero
            }
            return try StartupTrace.span("pipeline M1 \(fragment)") { try device.makeRenderPipelineState(descriptor: descriptor) }
        }

        let byteCount = Int(TaipeiSirenHalfWords) * MemoryLayout<UInt16>.stride
        let sirenWeights: MTLBuffer?
        let tensorPipeline: MTLComputePipelineState
        if wantsNeuralCaustics,
           let tensor = try? StartupTrace.span("pipeline M1 taipeiSirenCaustics", {
               try device.makeComputePipelineState(function: function("taipeiSirenCaustics"))
           }),
           tensor.threadExecutionWidth == 32,
           let weights = device.makeBuffer(length: byteCount, options: .storageModeShared) {
            weights.label = "Boo Sah Sah SIREN weights"
            taipeiSirenWeights(weights.contents().assumingMemoryBound(to: UInt16.self))
            sirenWeights = weights
            tensorPipeline = tensor
        } else {
            sirenWeights = nil
            tensorPipeline = try device.makeComputePipelineState(function: function("CSLiveTensorSub"))
        }
        let scenePipeline = try renderPipeline("PSRasterTaipeiScene", formats: [.rgba16Float, .r32Float])
        let bloomDown = try renderPipeline("PSBloomDownsample", formats: [.rgba16Float])
        let bloomUp = try renderPipeline("PSBloomUpsample", formats: [.rgba16Float], additive: true)
        let composite = try renderPipeline("PSCompositeCanvas", vertex: "VSCompositeCanvas", formats: [.bgra8Unorm])

        let tensorDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: 320, height: 180, mipmapped: false)
        tensorDescriptor.storageMode = .private
        tensorDescriptor.usage = [.shaderRead, .shaderWrite]
        guard let tensorField = device.makeTexture(descriptor: tensorDescriptor) else {
            throw PreviewError("Could not allocate the Tensor substitute field.")
        }
        tensorField.label = "Tensor substitute field"

        let sampler = MTLSamplerDescriptor()
        sampler.minFilter = .linear
        sampler.magFilter = .linear
        sampler.sAddressMode = .clampToEdge
        sampler.tAddressMode = .clampToEdge
        guard let linearClamp = device.makeSamplerState(descriptor: sampler) else {
            throw PreviewError("Could not create the bloom and composite sampler.")
        }
        return Slice(tensorPipeline: tensorPipeline, sirenWeights: sirenWeights, scenePipeline: scenePipeline,
                     bloomDown: bloomDown, bloomUp: bloomUp, composite: composite,
                     tensorField: tensorField, linearClamp: linearClamp)
    }

    func encode(_ command: MTLCommandBuffer, to output: MTLRenderPassDescriptor, seconds: Float) throws {
        guard let destination = output.colorAttachments[0].texture else {
            throw PreviewError("The Taipei render needs an output texture.")
        }
        let slice = try self.slice()
        let width = destination.width
        let height = destination.height
        if targets?.hdr.width != width || targets?.hdr.height != height {
            targets = try TaipeiTargets(device: device, width: width, height: height)
        }
        guard let targets else { throw PreviewError("Could not create the Taipei scene targets.") }

        var sceneWords = [Float](repeating: 0, count: Int(TaipeiSceneWordCount))
        let reveal = sceneWords.withUnsafeMutableBufferPointer {
            taipeiCamera(seconds, Float(width) / Float(height), $0.baseAddress!)
        }
        try encodeTensorField(command, seconds: seconds, reveal: reveal)

        let scenePass = renderPass(to: targets.hdr)
        scenePass.colorAttachments[1].texture = targets.distance
        scenePass.colorAttachments[1].loadAction = .dontCare
        scenePass.colorAttachments[1].storeAction = .store
        let scene = try renderEncoder(command, pass: scenePass, pipeline: slice.scenePipeline)
        sceneWords.withUnsafeBytes {
            scene.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0)
        }
        scene.setFragmentTexture(slice.tensorField, index: 0)
        drawFullscreen(scene)

        var postWords = [UInt32](repeating: 0, count: Int(TaipeiPostWordCount))
        var source = targets.hdr
        for (level, target) in targets.bloom.enumerated() {
            taipeiBloomDown(UInt32(source.width), UInt32(source.height), UInt32(level), &postWords)
            try encodeBloom(command, source: source, target: target, words: postWords, upsample: false)
            source = target
        }
        for level in (1..<targets.bloom.count).reversed() {
            source = targets.bloom[level]
            taipeiBloomUp(UInt32(source.width), UInt32(source.height), UInt32(level), &postWords)
            try encodeBloom(command, source: source, target: targets.bloom[level - 1],
                            words: postWords, upsample: true)
        }

        taipeiComposite(UInt32(width), UInt32(height), seconds, reveal, &postWords)
        let canvas = try renderEncoder(command, pass: output, pipeline: slice.composite)
        postWords.withUnsafeBytes {
            canvas.setVertexBytes($0.baseAddress!, length: $0.count, index: 0)
            canvas.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0)
        }
        canvas.setVertexTexture(targets.distance, index: 0)
        canvas.setFragmentTexture(targets.hdr, index: 0)
        canvas.setFragmentTexture(targets.bloom[0], index: 1)
        canvas.setFragmentTexture(targets.distance, index: 2)
        canvas.setFragmentTexture(targets.bloom[2], index: 3)
        canvas.setFragmentTexture(targets.bloom[3], index: 4)
        canvas.setFragmentSamplerState(slice.linearClamp, index: 0)
        drawFullscreen(canvas)
    }

    func renderAndWait(to texture: MTLTexture, seconds: Float) throws -> Double {
        guard let command = queue.makeCommandBuffer() else {
            throw PreviewError("Could not create the Metal command buffer.")
        }
        try encode(command, to: renderPass(to: texture), seconds: seconds)
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else {
            throw PreviewError("Metal failed to render: \(String(describing: command.error))")
        }
        return (command.gpuEndTime - command.gpuStartTime) * 1000
    }

    func probeRayTracing() throws -> Float {
        try verifyRayTracing(device: device, queue: queue, library: library)
    }

    func probeRenderGraph() throws {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: 640, height: 360, mipmapped: false)
        descriptor.storageMode = .private
        descriptor.usage = .renderTarget
        guard let output = device.makeTexture(descriptor: descriptor) else {
            throw PreviewError("Could not allocate the probe frame.")
        }
        _ = try renderAndWait(to: output, seconds: 48)
    }

    func probeNeuralCaustics() throws -> Float {
        let slice = try self.slice()
        let tensorField = slice.tensorField
        let rowBytes = tensorField.width * 4 * MemoryLayout<UInt16>.stride
        let size = MTLSize(width: tensorField.width, height: tensorField.height, depth: 1)
        guard let weights = slice.sirenWeights,
              let readback = device.makeBuffer(length: rowBytes * size.height, options: .storageModeShared),
              let command = queue.makeCommandBuffer() else {
            throw PreviewError("Could not create the SIREN verification command.")
        }
        let seconds: Float = 48
        let reveal: Float = 1
        try encodeTensorField(command, seconds: seconds, reveal: reveal)
        guard let copy = command.makeBlitCommandEncoder() else {
            throw PreviewError("Could not read back the SIREN field.")
        }
        copy.copy(from: tensorField, sourceSlice: 0, sourceLevel: 0, sourceOrigin: .init(), sourceSize: size,
                  to: readback, destinationOffset: 0, destinationBytesPerRow: rowBytes,
                  destinationBytesPerImage: rowBytes * size.height)
        copy.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else {
            throw PreviewError("SIREN submission failed: \(String(describing: command.error))")
        }
        let pixels = readback.contents().assumingMemoryBound(to: UInt16.self)
        let weightsPointer = weights.contents().assumingMemoryBound(to: UInt16.self)
        var maxError: Float = 0
        for (x, y) in [(0, 0), (17, 8), (159, 87), (299, 147), (319, 179)] {
            var expected = [Float](repeating: 0, count: 4)
            taipeiSirenReference(weightsPointer, UInt32(x), UInt32(y), seconds, reveal,
                                 causticPhase(seconds), &expected)
            for channel in 0..<4 {
                let actual = Float(Float16(bitPattern: pixels[(y * size.width + x) * 4 + channel]))
                guard actual.isFinite else { throw PreviewError("SIREN produced a non-finite channel.") }
                maxError = max(maxError, abs(actual - expected[channel]))
            }
        }
        guard maxError < 0.008 else {
            throw PreviewError(String(format: "SIREN differs from the CPU reference by %.5f.", maxError))
        }
        return maxError
    }

    private func causticPhase(_ seconds: Float) -> Float {
        Float(taipeiCueSeed(seconds) & 0xFF) * 0.0125
    }

    private func encodeTensorField(_ command: MTLCommandBuffer, seconds: Float, reveal: Float) throws {
        let slice = try self.slice()
        let tensorField = slice.tensorField
        guard let encoder = command.makeComputeCommandEncoder() else {
            throw PreviewError("Could not start the Tensor substitute pass.")
        }
        encoder.setComputePipelineState(slice.tensorPipeline)
        var constants = SIMD4<Float>(seconds, reveal, causticPhase(seconds), 0)
        encoder.setBytes(&constants, length: MemoryLayout.size(ofValue: constants), index: 0)
        encoder.setTexture(tensorField, index: 0)
        if let sirenWeights = slice.sirenWeights {
            encoder.label = "SIREN neural caustics"
            encoder.setBuffer(sirenWeights, offset: 0, index: 1)
            encoder.dispatchThreadgroups(MTLSize(width: tensorField.width / 32, height: tensorField.height, depth: 1),
                                         threadsPerThreadgroup: MTLSize(width: 32, height: 1, depth: 1))
        } else {
            encoder.label = "Scalar caustic substitute"
            encoder.dispatchThreadgroups(MTLSize(width: 40, height: 23, depth: 1),
                                         threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        }
        encoder.endEncoding()
    }

    private func encodeBloom(_ command: MTLCommandBuffer, source: MTLTexture, target: MTLTexture,
                             words: [UInt32], upsample: Bool) throws {
        let slice = try self.slice()
        let pass = renderPass(to: target, load: upsample ? .load : .dontCare)
        let encoder = try renderEncoder(command, pass: pass, pipeline: upsample ? slice.bloomUp : slice.bloomDown)
        words.withUnsafeBytes {
            encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0)
        }
        encoder.setFragmentTexture(source, index: 0)
        encoder.setFragmentSamplerState(slice.linearClamp, index: 0)
        drawFullscreen(encoder)
    }

    private func renderPass(to texture: MTLTexture, load: MTLLoadAction = .dontCare) -> MTLRenderPassDescriptor {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = load
        pass.colorAttachments[0].storeAction = .store
        return pass
    }

    private func renderEncoder(_ command: MTLCommandBuffer, pass: MTLRenderPassDescriptor,
                               pipeline: MTLRenderPipelineState) throws -> MTLRenderCommandEncoder {
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
            throw PreviewError("Could not start \(pipeline.label ?? "the Metal render pass").")
        }
        encoder.label = pipeline.label
        encoder.setRenderPipelineState(pipeline)
        return encoder
    }

    private func drawFullscreen(_ encoder: MTLRenderCommandEncoder) {
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }
}
