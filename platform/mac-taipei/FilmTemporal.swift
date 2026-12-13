import Foundation
import Metal
import MetalFX

/// Native motion pass and temporal upscaler. All work uses the film's ordered
/// command queue. The scene depth and motion history stay private on the GPU.
final class FilmTemporal {
    struct Report {
        let reset: Bool
        let matched, deformed: Int
        let jitter: SIMD2<Float>
        let current, previous: BooFilmSceneConstants
    }

    private let sky, opaque, cutout, glass: MTLRenderPipelineState
    private let motion = FilmMotionState()
    private var surfaces: Surfaces?
    private var rejectedSize: SIMD4<Int>?
    private var lastRoute: Route?
    var forceFallback = false // gate only

    struct Route: Equatable {
        let scene: String
        let midnight, rays, glass, fog: Bool
    }

    init(device: MTLDevice, resources: URL) throws {
        let library = try device.makeLibrary(URL: resources.appendingPathComponent("motion.metallib"))
        func pipeline(_ name: String) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.label = "Film motion · \(name)"
            d.vertexFunction = library.makeFunction(name: name == "Sky" ? "motionSkyVS" : "motionSceneVS")
            d.fragmentFunction = library.makeFunction(name: "motion\(name)PS")
            guard d.vertexFunction != nil && d.fragmentFunction != nil else { throw PreviewError("Motion shaders unavailable") }
            d.depthAttachmentPixelFormat = .depth32Float
            d.colorAttachments[0].pixelFormat = .rg16Float
            d.colorAttachments[1].pixelFormat = .r32Float
            d.colorAttachments[2].pixelFormat = .r8Unorm
            return try device.makeRenderPipelineState(descriptor: d)
        }
        sky = try pipeline("Sky")
        opaque = try pipeline("Opaque")
        cutout = try pipeline("Cutout")
        glass = try pipeline("Glass")
    }

    /// The scaler, private depth pair and motion attachments are created only
    /// when there is an actual upscale. The spatial path owns the common output.
    private final class Surfaces {
        let size: SIMD4<Int>
        let fx: MTLFXTemporalScaler
        let velocity, mask: MTLTexture
        let depth: [MTLTexture]
        var index = 0

        init(device: MTLDevice, size: SIMD4<Int>) throws {
            self.size = size
            let desc = MTLFXTemporalScalerDescriptor()
            desc.inputWidth = size.x
            desc.inputHeight = size.y
            desc.outputWidth = size.z
            desc.outputHeight = size.w
            desc.colorTextureFormat = .rgb10a2Unorm
            desc.outputTextureFormat = .rgb10a2Unorm
            desc.motionTextureFormat = .rg16Float
            desc.depthTextureFormat = .r32Float
            desc.isReactiveMaskTextureEnabled = true
            desc.reactiveMaskTextureFormat = .r8Unorm
            desc.isAutoExposureEnabled = false // graded, display-referred clean RGB10
            let limit = device.recommendedMaxWorkingSetSize
            guard limit == 0 || UInt64(device.currentAllocatedSize + size.x * size.y * 13) < limit,
                  let scaler = desc.makeTemporalScaler(device: device) else {
                throw PreviewError("Temporal scaler unavailable for \(size)")
            }
            fx = scaler
            func surface(_ label: String, _ format: MTLPixelFormat, _ usage: MTLTextureUsage) throws -> MTLTexture {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: size.x,
                                                                height: size.y, mipmapped: false)
                d.storageMode = .private
                d.usage = usage.union([.renderTarget, .shaderRead])
                guard let t = device.makeTexture(descriptor: d) else { throw PreviewError("Missing motion target \(label)") }
                t.label = "Film temporal · " + label
                return t
            }
            var usage: MTLTextureUsage = .shaderRead
            if #available(macOS 27, *) { usage = scaler.reactiveMaskTextureUsage }
            mask = try surface("reactive mask", .r8Unorm, usage)
            velocity = try surface("current to previous", .rg16Float, scaler.motionTextureUsage)
            depth = try (0...1).map { try surface("normalized Z \($0)", .r32Float, scaler.depthTextureUsage) }
        }
    }

    func reset() {
        motion.reset()
        lastRoute = nil
    }

    func releaseTextures() {
        reset()
        surfaces = nil
        rejectedSize = nil
    }

    struct Draw {
        let state: FilmMotionState.Frame
        let jitter: SIMD2<Float>
    }

    // Like the Windows bridge, use bases two and three. Index by the
    // authored sample so a seek never depends on the number of UI redraws.
    private static func halton(_ index: UInt32, _ base: UInt32) -> Float {
        var n = index, weight: Float = 1, value: Float = 0
        while n != 0 {
            weight /= Float(base)
            value += Float(n % base) * weight
            n /= base
        }
        return value - 0.5
    }

    /// Validate everything before changing the projection. A rejected draw
    /// uses the unjittered scene and the already-prepared spatial scaler.
    func prepare(_ cmd: MTLCommandBuffer, view: BooFilmFrameView, scene: inout BooFilmSceneConstants,
                 input: MTLTexture, output: MTLTexture, slot: Int, route: Route) -> Draw? {
        let size = SIMD4(input.width, input.height, output.width, output.height)
        guard !forceFallback, size.x * 2 >= size.z, size.y * 2 >= size.w, size != rejectedSize else {
            reset()
            return nil
        }
        do {
            if surfaces?.size != size {
                releaseTextures()
                surfaces = try Surfaces(device: input.device, size: size)
            }
            guard let s = surfaces, input.usage.contains(s.fx.colorTextureUsage),
                  output.usage.contains(s.fx.outputTextureUsage) else {
                throw PreviewError("Incompatible temporal texture usage")
            }
            if lastRoute != route { reset() }
            let sample = UInt32(max(0, view.film_time * 60))
            let pixel = SIMD2(Self.halton(sample + 1, 2), Self.halton(sample + 1, 3))
            var current = view
            current.scene_constants = scene
            current.scene_constants.jitter = (2 * pixel.x / Float(size.x), -2 * pixel.y / Float(size.y))
            current.scene_constants.interFlags |= 1 << 17
            current.scene_constants.accumFrame = sample
            let data = try motion.advance(current, command: cmd, ringSlot: slot)
            scene = current.scene_constants
            lastRoute = route
            return Draw(state: data, jitter: pixel)
        } catch {
            releaseTextures()
            rejectedSize = size
            NSLog("Using spatial MetalFX: %@", String(describing: error))
            return nil
        }
    }

    func encode(_ cmd: MTLCommandBuffer, draw: Draw, scene: BooFilmSceneConstants, root: BooFilmDrawRootConstants,
                depth: MTLTexture, vertices: MTLBuffer, indices: MTLBuffer, instances: MTLBuffer, first: MTLBuffer,
                albedo: MTLTexture, aniso: MTLSamplerState, linear: MTLSamplerState,
                equal: MTLDepthStencilState, lessEqual: MTLDepthStencilState,
                batches: UnsafeBufferPointer<BooFilmDrawBatch>, panes: UnsafeBufferPointer<BooFilmDrawBatch>,
                input: MTLTexture, output: MTLTexture) throws -> Report {
        guard let s = surfaces else { throw PreviewError("Temporal resources disappeared") }
        let pass = MTLRenderPassDescriptor()
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .load
        pass.depthAttachment.storeAction = .dontCare
        s.index ^= 1
        for (i, texture) in [s.velocity, s.depth[s.index], s.mask].enumerated() {
            pass.colorAttachments[i].texture = texture
            pass.colorAttachments[i].loadAction = .clear
            pass.colorAttachments[i].storeAction = .store
            pass.colorAttachments[i].clearColor = MTLClearColor(red: i == 0 ? 0 : 1, green: 0, blue: 0, alpha: 0)
        }
        guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else {
            throw PreviewError("Could not render temporal motion")
        }
        enc.label = "Temporal motion · sky, rigid bodies, deforming meshes and glass"
        enc.setFrontFacing(.clockwise)
        enc.setCullMode(.none)
        var current = scene, previous = draw.state.previous
        let bytes = MemoryLayout<BooFilmSceneConstants>.stride
        enc.setFragmentBytes(&current, length: bytes, index: 0)
        enc.setFragmentBytes(&previous, length: bytes, index: 2)
        enc.setFragmentTexture(s.depth[s.index ^ 1], index: 1)
        enc.setDepthStencilState(lessEqual)
        enc.setRenderPipelineState(sky)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.setVertexBytes(&current, length: bytes, index: 0)
        enc.setVertexBytes(&previous, length: bytes, index: 2)
        enc.setVertexBuffer(draw.state.previousTransforms, offset: 0, index: 3)
        enc.setVertexBuffer(vertices, offset: 0, index: 4)
        enc.setVertexBuffer(indices, offset: 0, index: 5)
        enc.setVertexBuffer(draw.state.previousDeforms, offset: 0, index: 6)
        enc.setVertexBuffer(instances, offset: 0, index: 12)
        enc.setVertexBuffer(first, offset: 0, index: 13)
        enc.setFragmentTexture(albedo, index: 0)
        enc.setFragmentSamplerState(aniso, index: 0)
        enc.setFragmentSamplerState(linear, index: 1)
        var constants = FilmMetalDrawUniforms(root)
        func submit(_ b: BooFilmDrawBatch) {
            constants.instanceBase = b.first
            enc.setVertexBytes(&constants, length: MemoryLayout<FilmMetalDrawUniforms>.stride, index: 1)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: Int(b.index_count), instanceCount: Int(b.count))
        }
        enc.setDepthStencilState(equal)
        enc.setRenderPipelineState(opaque)
        for b in batches where !b.cutout { submit(b) }
        enc.setRenderPipelineState(cutout)
        for b in batches where b.cutout { submit(b) }
        enc.setDepthStencilState(lessEqual)
        enc.setRenderPipelineState(glass)
        for b in panes { submit(b) }
        enc.endEncoding()

        let fx = s.fx
        fx.colorTexture = input
        fx.outputTexture = output
        fx.motionTexture = s.velocity
        fx.depthTexture = s.depth[s.index]
        fx.reactiveMaskTexture = s.mask
        fx.inputContentWidth = s.size.x
        fx.inputContentHeight = s.size.y
        fx.preExposure = 1
        fx.isDepthReversed = false
        fx.motionVectorScaleX = 1
        fx.motionVectorScaleY = 1
        // MetalFX samples the displaced image at the projected pixel offset.
        // Velocity excludes that offset, including on the first frame after a cut.
        fx.jitterOffsetX = draw.jitter.x
        fx.jitterOffsetY = draw.jitter.y
        fx.reset = draw.state.reset
        fx.encode(commandBuffer: cmd)
        return Report(reset: draw.state.reset, matched: draw.state.matched, deformed: draw.state.deformed,
                      jitter: draw.jitter, current: scene, previous: previous)
    }

    /// Only the blocking offscreen gate reads back motion and depth.
    func verify(_ capture: FilmMeshRenderer.GateCapture, report: Report, queue: MTLCommandQueue) throws -> FilmMotionEvidence {
        guard let s = surfaces, let cmd = queue.makeCommandBuffer(), let blit = cmd.makeBlitCommandEncoder() else {
            throw PreviewError("Motion readback unavailable")
        }
        let count = s.size.x * s.size.y
        func copy(_ source: MTLTexture, pixel: Int) throws -> MTLBuffer {
            guard let buffer = queue.device.makeBuffer(length: count * pixel, options: .storageModeShared) else {
                throw PreviewError("Motion readback allocation failed")
            }
            blit.copy(from: source, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                      sourceSize: MTLSize(width: s.size.x, height: s.size.y, depth: 1),
                      to: buffer, destinationOffset: 0, destinationBytesPerRow: s.size.x * pixel,
                      destinationBytesPerImage: count * pixel)
            return buffer
        }
        let velocity = try copy(s.velocity, pixel: 4)
        let depth = try copy(s.depth[s.index], pixel: 4)
        let prior = report.reset ? nil : try copy(s.depth[s.index ^ 1], pixel: 4)
        let mask = try copy(s.mask, pixel: 1)
        blit.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        guard cmd.status == .completed else { throw PreviewError("Motion readback failed") }
        func read<T>(_ buffer: MTLBuffer, _ type: T.Type) -> [T] {
            let n = buffer.length / MemoryLayout<T>.stride
            return Array(UnsafeBufferPointer(start: buffer.contents().assumingMemoryBound(to: type), count: n))
        }
        return try verifyFilmMotion(capture, current: report.current, previous: report.previous,
                                    motion: read(velocity, UInt16.self), depth: read(depth, Float.self),
                                    mask: read(mask, UInt8.self), previousDepth: prior.map { read($0, Float.self) })
    }
}
