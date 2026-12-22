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

    private let motionPass: FilmMotionPass
    private let motion = FilmMotionState()
    private var surfaces: Surfaces?
    var motionTargets: FilmMotionPass.Targets? { surfaces?.targets }
    private var rejectedSize: SIMD4<Int>?
    private var lastRoute: Route?
    var forceFallback = false // gate only

    struct Route: Equatable {
        let scene: String
        let midnight, rays, glass, fog: Bool
    }

    init(device: MTLDevice, resources: URL) throws {
        motionPass = try FilmMotionPass(device: device, resources: resources, outputs: .history)
    }

    /// The scaler, private depth pair and motion attachments are created only
    /// when there is an actual upscale. The spatial path owns the common output.
    private final class Surfaces {
        let size: SIMD4<Int>
        let fx: MTLFXTemporalScaler
        let targets: FilmMotionPass.Targets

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
            var reactive: MTLTextureUsage = .shaderRead
            if #available(macOS 27, *) { reactive = scaler.reactiveMaskTextureUsage }
            targets = try FilmMotionPass.Targets(device: device, width: size.x, height: size.y,
                motion: scaler.motionTextureUsage, z: scaler.depthTextureUsage, reactive: reactive, materialIDs: false)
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

    /// Before the lens passes: motion blur reads the same vectors as the scaler.
    func drawMotion(_ cmd: MTLCommandBuffer, draw: Draw, scene: BooFilmSceneConstants,
                    geometry: FilmMotionPass.Geometry) throws -> FilmMotionBlur.Motion {
        guard let s = surfaces else { throw PreviewError("Temporal resources disappeared") }
        try motionPass.encode(cmd, state: draw.state, scene: scene, geometry: geometry, targets: s.targets)
        return .init(velocity: s.targets.velocity, seconds: draw.state.seconds)
    }

    func encode(_ cmd: MTLCommandBuffer, draw: Draw, scene: BooFilmSceneConstants,
                input: MTLTexture, output: MTLTexture) throws -> Report {
        guard let s = surfaces else { throw PreviewError("Temporal resources disappeared") }
        let fx = s.fx
        fx.colorTexture = input
        fx.outputTexture = output
        fx.motionTexture = s.targets.velocity
        fx.depthTexture = s.targets.currentDepth
        fx.reactiveMaskTexture = s.targets.mask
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
                      jitter: draw.jitter, current: scene, previous: draw.state.previous)
    }

    /// Only the blocking offscreen gate reads back motion and depth.
    func verify(_ capture: FilmMeshRenderer.GateCapture, report: Report, queue: MTLCommandQueue) throws -> FilmMotionEvidence {
        guard let s = surfaces else { throw PreviewError("Temporal readback unavailable") }
        return try s.targets.verify(capture, current: report.current, previous: report.previous, queue: queue)
    }
}
