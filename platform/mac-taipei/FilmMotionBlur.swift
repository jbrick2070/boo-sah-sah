import Foundation
import Metal

/// The film camera's motion blur: assets/shaders/motion_blur.hlsl, driven as src/render/motion_blur.cpp drives
/// it on Windows. It works on the scene's HDR picture, before bloom, focus, grading and any text.
final class FilmMotionBlur {
    /// One frame's motion vectors, previous - current in render pixels, and the film time they span.
    struct Motion {
        let velocity: MTLTexture
        let seconds: Float // 0 after a cut, a seek or on a still picture
    }

    // kFilmShutterSeconds and kFilmMaxBlurAt1440 in src/render/motion_blur.hpp.
    private static let shutterSeconds: Float = 1 / 60
    private static let longestAt1440: Float = 36

    private struct Constants { // MotionBlurCB
        var canvas, motionSize: SIMD2<UInt32>
        var shutter, maxPixels: Float
        var pad = SIMD2<Float>()
    }

    private let pipeline: MTLComputePipelineState
    private let slots: [String: Int]
    private let linearClamp: MTLSamplerState
    private let motionPass: FilmMotionPass
    private let state = FilmMotionState()
    private var velocity, output: MTLTexture?

    init(device: MTLDevice, resources: URL) throws {
        let library = try device.makeLibrary(URL: resources.appendingPathComponent("Taipei.metallib"))
        let sampler = MTLSamplerDescriptor()
        sampler.minFilter = .linear
        sampler.magFilter = .linear
        guard let kernel = library.makeFunction(name: "CSMotionBlur"),
              let linearClamp = device.makeSamplerState(descriptor: sampler) else {
            throw PreviewError("Motion blur shader unavailable")
        }
        var reflection: MTLComputePipelineReflection?
        pipeline = try device.makeComputePipelineState(function: kernel, options: .bindingInfo, reflection: &reflection)
        let slots = Dictionary((reflection?.bindings ?? []).map { ($0.name, $0.index) }, uniquingKeysWith: { a, _ in a })
        guard ["MotionBlurCB", "gScene", "gMotion", "gDistance", "gOut", "gLinearClamp"].allSatisfy({ slots[$0] != nil }) else {
            throw PreviewError("Motion blur bindings changed: \(slots)")
        }
        self.slots = slots
        self.linearClamp = linearClamp
        motionPass = try FilmMotionPass(device: device, resources: resources, outputs: .velocity)
    }

    func reset() { state.reset() }

    private static func texture(_ old: MTLTexture?, like source: MTLTexture, _ format: MTLPixelFormat,
                                _ usage: MTLTextureUsage, _ label: String) throws -> MTLTexture {
        if let old, old.width == source.width, old.height == source.height { return old }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: source.width,
                                                         height: source.height, mipmapped: false)
        d.storageMode = .private
        d.usage = usage.union(.shaderRead)
        guard let texture = source.device.makeTexture(descriptor: d) else { throw PreviewError("Missing \(label)") }
        texture.label = label
        return texture
    }

    /// Draws the vectors when neither the upscaler nor the denoiser has done so already.
    func drawMotion(_ cmd: MTLCommandBuffer, view: BooFilmFrameView, slot: Int, scene: BooFilmSceneConstants,
                    geometry: FilmMotionPass.Geometry, keepDepth: Bool) throws -> Motion {
        let target = try Self.texture(velocity, like: geometry.depth, .rg16Float, .renderTarget, "Film motion blur velocity")
        velocity = target
        var current = view
        current.scene_constants = scene
        let frame = try state.advance(current, command: cmd, ringSlot: slot)
        if !frame.reset {
            try motionPass.encode(cmd, state: frame, scene: scene, geometry: geometry, velocity: target, keepDepth: keepDepth)
        }
        return Motion(velocity: target, seconds: frame.seconds)
    }

    /// The blurred picture, or `source` itself when there is no motion to use.
    func encode(_ cmd: MTLCommandBuffer, source: MTLTexture, distance: MTLTexture, motion: Motion) throws -> MTLTexture {
        guard motion.seconds > 0 else { return source }
        let target = try Self.texture(output, like: source, .rgba16Float, .shaderWrite, "Film motion blur HDR")
        output = target
        guard let enc = cmd.makeComputeCommandEncoder() else { throw PreviewError("Could not start motion blur") }
        enc.label = "Film motion blur"
        var constants = Constants(canvas: SIMD2(UInt32(source.width), UInt32(source.height)),
                                  motionSize: SIMD2(UInt32(motion.velocity.width), UInt32(motion.velocity.height)),
                                  shutter: Self.shutterSeconds / motion.seconds,
                                  maxPixels: Self.longestAt1440 * Float(source.height) / 1440)
        enc.setComputePipelineState(pipeline)
        enc.setBytes(&constants, length: MemoryLayout<Constants>.stride, index: slots["MotionBlurCB"]!)
        for (name, texture) in [("gScene", source), ("gMotion", motion.velocity), ("gDistance", distance), ("gOut", target)] {
            enc.setTexture(texture, index: slots[name]!)
        }
        enc.setSamplerState(linearClamp, index: slots["gLinearClamp"]!)
        enc.dispatchThreadgroups(MTLSize(width: (source.width + 7) / 8, height: (source.height + 7) / 8, depth: 1),
                                 threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        enc.endEncoding()
        return target
    }
}
