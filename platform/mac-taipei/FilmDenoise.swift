import Foundation
import Metal
import MetalFX

/// The High ray pass can write complete noisy linear radiance with original
/// material guides (m2_mesh.hlsl bit 18) instead of demodulated split light.
/// Filter at scene size, before fog, particles, lens effects and the clean feed.
final class FilmDenoise {
    struct Report {
        let eligible, depthRejected, absent, invalid, excluded: UInt32
        let nonfinite, changed, valid: UInt32
        let reset: Bool
        var active: Bool { eligible > 0 && changed > 0 && nonfinite == 0 }
    }
    struct Sample {
        let counts: MTLBuffer
        let reset: Bool
        func afterCompletion() -> Report {
            let p = counts.contents().assumingMemoryBound(to: UInt32.self)
            return Report(eligible: p[0], depthRejected: p[1], absent: p[2], invalid: p[3], excluded: p[4],
                          nonfinite: p[5], changed: p[6], valid: p[7], reset: reset)
        }
    }
    struct Draw {
        let state: FilmMotionState.Frame
        let sample: Sample
    }
    private final class Targets {
        let scaler: MTLFXTemporalDenoisedScaler
        let motion: FilmMotionPass.Targets
        let roughness, ignore, filtered, merged: MTLTexture

        init(_ input: MTLTexture, guides g: FilmRaySplitResolve.Targets) throws {
            let w = input.width, h = input.height, device = input.device
            let d = MTLFXTemporalDenoisedScalerDescriptor()
            d.inputWidth = w
            d.inputHeight = h
            d.outputWidth = w
            d.outputHeight = h
            d.requiresSynchronousInitialization = true
            d.colorTextureFormat = .rgba16Float
            d.outputTextureFormat = .rgba16Float
            d.diffuseAlbedoTextureFormat = .rgba16Float
            d.specularAlbedoTextureFormat = .rgba16Float
            d.normalTextureFormat = .rgba16Float
            d.roughnessTextureFormat = .r16Float
            d.depthTextureFormat = .r32Float
            d.motionTextureFormat = .rg16Float
            d.isReactiveMaskTextureEnabled = true
            d.reactiveMaskTextureFormat = .r8Unorm
            d.isDenoiseStrengthMaskTextureEnabled = true
            d.denoiseStrengthMaskTextureFormat = .r8Unorm
            d.isAutoExposureEnabled = false
            let budget = device.recommendedMaxWorkingSetSize
            guard budget == 0 || UInt64(device.currentAllocatedSize + 33 * w * h) <= budget,
                  let fx = d.makeTemporalDenoisedScaler(device: device),
                  input.usage.contains(fx.colorTextureUsage),
                  g.normalRoughness.usage.contains(fx.normalTextureUsage),
                  g.diffuse.usage.contains(fx.diffuseAlbedoTextureUsage),
                  g.specular.usage.contains(fx.specularAlbedoTextureUsage) else {
                throw PreviewError("Denoising unavailable at \(w)×\(h)")
            }
            scaler = fx
            var reactive: MTLTextureUsage = .shaderRead
            if #available(macOS 27, *) { reactive = fx.reactiveMaskTextureUsage }
            motion = try FilmMotionPass.Targets(device: device, width: w, height: h, motion: fx.motionTextureUsage,
                                                z: fx.depthTextureUsage, reactive: reactive, materialIDs: true)
            func make(_ format: MTLPixelFormat, _ usage: MTLTextureUsage, _ label: String) throws -> MTLTexture {
                let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
                desc.storageMode = .private
                desc.usage = usage.union([.shaderRead, .shaderWrite])
                guard let tex = device.makeTexture(descriptor: desc) else { throw PreviewError("Missing denoiser \(label)") }
                tex.label = "Film denoiser · " + label
                return tex
            }
            roughness = try make(.r16Float, fx.roughnessTextureUsage, "linear roughness")
            ignore = try make(.r8Unorm, fx.denoiseStrengthMaskTextureUsage, "exclusions")
            filtered = try make(.rgba16Float, fx.outputTextureUsage, "MetalFX output")
            merged = try make(.rgba16Float, .renderTarget, "masked HDR")
        }
    }

    private let motionPass: FilmMotionPass
    private let motion = FilmMotionState()
    private let guides, merge: MTLComputePipelineState
    private var targets: Targets?
    private var lastRoute: FilmTemporal.Route?
    private var lastOutput: SIMD2<Int>?
    private var rejectedSize: SIMD2<Int>?
    var forceFallback = false
    var captureForGate = false
    private(set) var gateBuffers: [MTLBuffer] = []
    private(set) var gateScene = BooFilmSceneConstants()
    private var gatePrevious = BooFilmSceneConstants()

    func verifyMotion(_ capture: FilmMeshRenderer.GateCapture, queue: MTLCommandQueue) throws -> FilmMotionEvidence {
        guard captureForGate, let targets, !gateBuffers.isEmpty else { throw PreviewError("No denoise motion capture") }
        return try targets.motion.verify(capture, current: gateScene, previous: gatePrevious, queue: queue)
    }

    static func supported(_ device: MTLDevice, _ resources: URL) -> Bool {
        device.supportsRaytracingFromRender && MTLFXTemporalDenoisedScalerDescriptor.supportsDevice(device) &&
        ["denoise-motion.metallib", "denoise.metallib", "ray-materials/boo-ray-materials.metallib",
         "ray-history/history.metallib"].allSatisfy { FileManager.default.fileExists(atPath: resources.appendingPathComponent($0).path) }
    }

    init(device: MTLDevice, resources: URL) throws {
        let lib = try device.makeLibrary(URL: resources.appendingPathComponent("denoise.metallib"))
        func kernel(_ name: String) throws -> MTLComputePipelineState {
            guard let f = lib.makeFunction(name: name) else { throw PreviewError("Missing \(name)") }
            return try device.makeComputePipelineState(function: f)
        }
        guides = try kernel("filmDenoiseGuides")
        merge = try kernel("filmDenoiseMerge")
        motionPass = try FilmMotionPass(device: device, resources: resources, outputs: .historyAndMaterial)
    }

    /// The vectors `encode` drew for this frame, for motion blur.
    func motion(of draw: Draw) -> FilmMotionBlur.Motion? {
        targets.map { .init(velocity: $0.motion.velocity, seconds: draw.state.seconds) }
    }

    func reset() {
        motion.reset()
        lastRoute = nil
        lastOutput = nil
        gateBuffers = []
    }

    func releaseTextures() {
        reset()
        targets = nil
        rejectedSize = nil
    }

    func prepare(_ cmd: MTLCommandBuffer, view: BooFilmFrameView, slot: Int, route: FilmTemporal.Route,
                 hdr: MTLTexture, split: FilmRaySplitResolve.Targets, output: SIMD2<Int>) -> Draw? {
        let size = SIMD2(hdr.width, hdr.height)
        guard !forceFallback, rejectedSize != size else { reset(); return nil }
        do {
            if targets?.merged.width != hdr.width || targets?.merged.height != hdr.height {
                releaseTextures()
                targets = try Targets(hdr, guides: split)
            }
            if lastRoute != route || lastOutput != output { reset() }
            var zeros = SIMD8<UInt32>.zero
            guard let counts = hdr.device.makeBuffer(bytes: &zeros, length: 32, options: .storageModeShared) else {
                throw PreviewError("Denoise counters unavailable")
            }
            let state = try motion.advance(view, command: cmd, ringSlot: slot)
            lastRoute = route
            lastOutput = output
            return Draw(state: state, sample: Sample(counts: counts, reset: state.reset))
        } catch {
            releaseTextures()
            rejectedSize = size
            NSLog("Using spatial High: %@", String(describing: error))
            return nil
        }
    }

    func encode(_ cmd: MTLCommandBuffer, draw: Draw, scene: BooFilmSceneConstants,
                geometry: FilmMotionPass.Geometry, hdr: MTLTexture, split g: FilmRaySplitResolve.Targets) throws -> MTLTexture {
        guard let t = targets, let material = t.motion.material else { throw PreviewError("Missing prepared denoiser") }
        try motionPass.encode(cmd, state: draw.state, scene: scene, geometry: geometry, targets: t.motion)
        func dispatch(_ pipeline: MTLComputePipelineState, _ textures: [MTLTexture]) throws {
            guard let enc = cmd.makeComputeCommandEncoder() else { throw PreviewError("No denoise encoder") }
            enc.label = pipeline === guides ? "High ray material guides" : "Restore excluded HDR pixels"
            enc.setComputePipelineState(pipeline)
            enc.setBuffer(draw.sample.counts, offset: 0, index: 0)
            for (i, tex) in textures.enumerated() { enc.setTexture(tex, index: i) }
            enc.dispatchThreadgroups(MTLSize(width: (hdr.width+7)/8, height: (hdr.height+7)/8, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
            enc.endEncoding()
        }
        try dispatch(guides, [g.normalRoughness, g.diffuse, g.specular, g.modulationDepth,
                              t.motion.currentDepth, t.roughness, t.ignore, material])
        let fx = t.scaler
        fx.colorTexture = hdr
        fx.depthTexture = t.motion.currentDepth
        fx.motionTexture = t.motion.velocity
        fx.reactiveMaskTexture = t.motion.mask
        fx.diffuseAlbedoTexture = g.diffuse
        fx.specularAlbedoTexture = g.specular
        fx.normalTexture = g.normalRoughness
        fx.roughnessTexture = t.roughness
        fx.denoiseStrengthMaskTexture = t.ignore
        fx.outputTexture = t.filtered
        fx.preExposure = 1
        fx.isDepthReversed = false
        fx.motionVectorScaleX = 1
        fx.motionVectorScaleY = 1
        // No change of sampling grid at 1:1. PSRay bit 18 varies the actual
        // path samples using accumFrame. Silhouettes keep the native projection.
        fx.jitterOffsetX = 0
        fx.jitterOffsetY = 0
        let camera = FilmDenoiseCamera(scene)
        fx.worldToViewMatrix = camera.worldToViewMatrix
        fx.viewToClipMatrix = camera.viewToClipMatrix
        fx.shouldResetHistory = draw.state.reset
        fx.encode(commandBuffer: cmd)
        try dispatch(merge, [hdr, t.filtered, t.ignore, t.merged, material])
        if captureForGate {
            gateScene = scene
            gatePrevious = draw.state.previous
            let sources = [hdr, g.normalRoughness, g.diffuse, g.specular, g.modulationDepth,
                           t.motion.currentDepth, material, t.roughness, t.ignore]
            guard let blit = cmd.makeBlitCommandEncoder() else { throw PreviewError("No denoise readback") }
            defer { blit.endEncoding() }
            gateBuffers = try zip(sources, [8,8,8,8,16,4,1,2,1]).map { (tex, stride) in
                let row = tex.width * stride, length = row * tex.height
                guard let b = tex.device.makeBuffer(length: length, options: .storageModeShared) else {
                    throw PreviewError("Missing denoiser diagnostics")
                }
                blit.copy(from: tex, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                          sourceSize: MTLSize(width: tex.width, height: tex.height, depth: 1),
                          to: b, destinationOffset: 0, destinationBytesPerRow: row, destinationBytesPerImage: length)
                return b
            }
        }
        return t.merged
    }
}
