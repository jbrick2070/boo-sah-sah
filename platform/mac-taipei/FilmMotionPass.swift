import Metal

/// The clean temporal upscaler, the HDR ray denoiser and motion blur share the
/// exact same geometry and current-to-previous motion. The first two add a
/// visibility test, and the denoiser a material classification attachment.
final class FilmMotionPass {
    private let sky, opaque, cutout, glass: MTLRenderPipelineState

    struct Geometry {
        let root: BooFilmDrawRootConstants
        let depth: MTLTexture
        let vertices, indices, instances, first: MTLBuffer
        let albedo: MTLTexture
        let aniso, linear: MTLSamplerState
        let equal, lessEqual: MTLDepthStencilState
        let batches, panes: UnsafeBufferPointer<BooFilmDrawBatch>
    }

    final class Targets {
        let velocity, mask: MTLTexture
        let material: MTLTexture?
        fileprivate let depth: [MTLTexture]
        fileprivate var index = 0
        var currentDepth: MTLTexture { depth[index] }
        var priorDepth: MTLTexture { depth[index ^ 1] }

        init(device: MTLDevice, width: Int, height: Int, motion: MTLTextureUsage, z: MTLTextureUsage,
             reactive: MTLTextureUsage, materialIDs: Bool) throws {
            func surface(_ label: String, _ format: MTLPixelFormat, _ usage: MTLTextureUsage) throws -> MTLTexture {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width,
                                                                height: height, mipmapped: false)
                d.storageMode = .private
                d.usage = usage.union([.renderTarget, .shaderRead])
                guard let t = device.makeTexture(descriptor: d) else { throw PreviewError("Missing motion target \(label)") }
                t.label = "Film temporal · " + label
                return t
            }
            mask = try surface("reactive mask", .r8Unorm, reactive)
            velocity = try surface("current to previous", .rg16Float, motion)
            depth = try (0...1).map { try surface("normalized Z \($0)", .r32Float, z) }
            material = materialIDs ? try surface("visible material", .r8Uint, .shaderRead) : nil
        }
    }

    enum Outputs { case velocity, history, historyAndMaterial }

    init(device: MTLDevice, resources: URL, outputs: Outputs) throws {
        let material = outputs == .historyAndMaterial
        let library = try device.makeLibrary(URL: resources.appendingPathComponent(material ? "denoise-motion.metallib" : "motion.metallib"))
        func pipeline(_ name: String) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.label = "Film motion · \(name)"
            d.vertexFunction = library.makeFunction(name: name == "Sky" ? "motionSkyVS" : "motionSceneVS")
            // Opaque meshes and panes differ only in the history test.
            let moving = name == "Opaque" || name == "Glass" ? "Mesh" : name
            d.fragmentFunction = library.makeFunction(name: outputs == .velocity ? "velocity\(moving)PS" : "motion\(name)PS")
            guard d.vertexFunction != nil && d.fragmentFunction != nil else { throw PreviewError("Motion shaders unavailable") }
            d.depthAttachmentPixelFormat = .depth32Float
            d.colorAttachments[0].pixelFormat = .rg16Float
            if outputs != .velocity {
                d.colorAttachments[1].pixelFormat = .r32Float
                d.colorAttachments[2].pixelFormat = .r8Unorm
            }
            if material { d.colorAttachments[3].pixelFormat = .r8Uint }
            return try device.makeRenderPipelineState(descriptor: d)
        }
        sky = try pipeline("Sky")
        opaque = try pipeline("Opaque")
        cutout = try pipeline("Cutout")
        glass = try pipeline("Glass")
    }

    func encode(_ cmd: MTLCommandBuffer, state: FilmMotionState.Frame, scene: BooFilmSceneConstants,
                geometry: Geometry, targets s: Targets) throws {
        let pass = MTLRenderPassDescriptor()
        pass.depthAttachment.storeAction = .dontCare
        s.index ^= 1
        for (i, texture) in [s.velocity, s.depth[s.index], s.mask].enumerated() {
            pass.colorAttachments[i].texture = texture
            pass.colorAttachments[i].loadAction = .clear
            pass.colorAttachments[i].storeAction = .store
            pass.colorAttachments[i].clearColor = MTLClearColor(red: i == 0 ? 0 : 1, green: 0, blue: 0, alpha: 0)
        }
        if let material = s.material {
            pass.colorAttachments[3].texture = material
            pass.colorAttachments[3].loadAction = .clear
            pass.colorAttachments[3].clearColor = MTLClearColor(red: 127, green: 0, blue: 0, alpha: 0)
            pass.colorAttachments[3].storeAction = .store
        }
        try draw(cmd, pass, state: state, scene: scene, geometry: geometry, priorDepth: s.depth[s.index ^ 1])
    }

    func encode(_ cmd: MTLCommandBuffer, state: FilmMotionState.Frame, scene: BooFilmSceneConstants,
                geometry: Geometry, velocity: MTLTexture, keepDepth: Bool) throws {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = velocity
        pass.colorAttachments[0].loadAction = .clear // to zero: a pixel nothing redraws stays sharp
        pass.colorAttachments[0].storeAction = .store
        // Frame interpolation reads the same depth later in the frame.
        pass.depthAttachment.storeAction = keepDepth ? .store : .dontCare
        try draw(cmd, pass, state: state, scene: scene, geometry: geometry, priorDepth: nil)
    }

    private func draw(_ cmd: MTLCommandBuffer, _ pass: MTLRenderPassDescriptor, state: FilmMotionState.Frame,
                      scene: BooFilmSceneConstants, geometry: Geometry, priorDepth: MTLTexture?) throws {
        pass.depthAttachment.texture = geometry.depth
        pass.depthAttachment.loadAction = .load
        guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else {
            throw PreviewError("Could not render temporal motion")
        }
        enc.label = "Temporal motion · sky, rigid bodies, deforming meshes and glass"
        enc.setFrontFacing(.clockwise)
        enc.setCullMode(.none)
        var current = scene, previous = state.previous
        let bytes = MemoryLayout<BooFilmSceneConstants>.stride
        enc.setFragmentBytes(&current, length: bytes, index: 0)
        enc.setFragmentBytes(&previous, length: bytes, index: 2)
        if let priorDepth { enc.setFragmentTexture(priorDepth, index: 1) }
        enc.setDepthStencilState(geometry.lessEqual)
        enc.setRenderPipelineState(sky)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.setVertexBytes(&current, length: bytes, index: 0)
        enc.setVertexBytes(&previous, length: bytes, index: 2)
        enc.setVertexBuffer(state.previousTransforms, offset: 0, index: 3)
        enc.setVertexBuffer(geometry.vertices, offset: 0, index: 4)
        enc.setVertexBuffer(geometry.indices, offset: 0, index: 5)
        enc.setVertexBuffer(state.previousDeforms, offset: 0, index: 6)
        enc.setVertexBuffer(geometry.instances, offset: 0, index: 12)
        enc.setVertexBuffer(geometry.first, offset: 0, index: 13)
        enc.setFragmentTexture(geometry.albedo, index: 0)
        enc.setFragmentSamplerState(geometry.aniso, index: 0)
        enc.setFragmentSamplerState(geometry.linear, index: 1)
        var constants = FilmMetalDrawUniforms(geometry.root)
        func submit(_ b: BooFilmDrawBatch) {
            constants.instanceBase = b.first
            enc.setVertexBytes(&constants, length: MemoryLayout<FilmMetalDrawUniforms>.stride, index: 1)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: Int(b.index_count), instanceCount: Int(b.count))
        }
        enc.setDepthStencilState(geometry.equal)
        enc.setRenderPipelineState(opaque)
        for b in geometry.batches where !b.cutout { submit(b) }
        enc.setRenderPipelineState(cutout)
        for b in geometry.batches where b.cutout { submit(b) }
        enc.setDepthStencilState(geometry.lessEqual)
        enc.setRenderPipelineState(glass)
        for b in geometry.panes {
            enc.setCullMode(b.two_sided ? .none : .back)
            submit(b)
        }
        enc.endEncoding()
    }
}

#if BOO_FILM_TEMPORAL
extension FilmMotionPass.Targets {
    /// Blocking readback for the two offscreen motion checks only.
    func verify(_ capture: FilmMeshRenderer.GateCapture, current: BooFilmSceneConstants, previous: BooFilmSceneConstants,
                queue: MTLCommandQueue) throws -> FilmMotionEvidence {
        guard let cmd = queue.makeCommandBuffer(), let blit = cmd.makeBlitCommandEncoder() else {
            throw PreviewError("Motion readback unavailable")
        }
        let w = self.velocity.width, h = self.velocity.height
        let count = w * h
        func copy(_ source: MTLTexture, pixel: Int) throws -> MTLBuffer {
            guard let buffer = queue.device.makeBuffer(length: count * pixel, options: .storageModeShared) else {
                throw PreviewError("Motion readback allocation failed")
            }
            blit.copy(from: source, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                      sourceSize: MTLSize(width: w, height: h, depth: 1),
                      to: buffer, destinationOffset: 0, destinationBytesPerRow: w * pixel,
                      destinationBytesPerImage: count * pixel)
            return buffer
        }
        let velocity = try copy(self.velocity, pixel: 4)
        let depth = try copy(self.currentDepth, pixel: 4)
        let prior = previous.width == 0 ? nil : try copy(self.priorDepth, pixel: 4)
        let mask = try copy(self.mask, pixel: 1)
        blit.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        guard cmd.status == .completed else { throw PreviewError("Motion readback failed") }
        func read<T>(_ buffer: MTLBuffer, _ type: T.Type) -> [T] {
            let n = buffer.length / MemoryLayout<T>.stride
            return Array(UnsafeBufferPointer(start: buffer.contents().assumingMemoryBound(to: type), count: n))
        }
        return try verifyFilmMotion(capture, current: current, previous: previous,
                                    motion: read(velocity, UInt16.self), depth: read(depth, Float.self),
                                    mask: read(mask, UInt8.self), previousDepth: prior.map { read($0, Float.self) })
    }
}
#endif
