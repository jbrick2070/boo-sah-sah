import Foundation
import Metal
import MetalFX

/// A real frame is the only source of camera, motion, colour and clean output.
/// All encoding, including consumption of a midpoint, is ordered on the film queue.
final class FilmInterpolation {
    struct Pair {
        let source, midpoint: MTLTexture
        let seconds, middleSeconds: Double
    }

    private final class Resources {
        let size: SIMD4<Int>
        let fx: MTLFXFrameInterpolator
        let color, output: MTLTexture
        let motion: FilmMotionPass.Targets?

        init(device: MTLDevice, size: SIMD4<Int>, sharedMotion: Bool) throws {
            let d = MTLFXFrameInterpolatorDescriptor()
            d.inputWidth = size.x
            d.inputHeight = size.y
            d.outputWidth = size.z
            d.outputHeight = size.w
            d.depthTextureFormat = .r32Float
            d.motionTextureFormat = .rg16Float
            d.colorTextureFormat = .rgb10a2Unorm
            d.outputTextureFormat = .rgb10a2Unorm
            let limit = device.recommendedMaxWorkingSetSize
            let bytes = size.x * size.y * (sharedMotion ? 0 : 13) + size.z * size.w * 8
            guard limit == 0 || UInt64(device.currentAllocatedSize + bytes) < limit,
                  let fx = d.makeFrameInterpolator(device: device) else {
                throw PreviewError("Frame interpolation unavailable at \(size)")
            }
            self.size = size
            self.fx = fx
            func surface(_ usage: MTLTextureUsage, _ label: String) throws -> MTLTexture {
                let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgb10a2Unorm,
                    width: size.z, height: size.w, mipmapped: false)
                desc.usage = usage.union(.shaderRead)
                desc.storageMode = .private
                guard let t = device.makeTexture(descriptor: desc) else { throw PreviewError("Missing \(label)") }
                t.label = "Film interpolation · " + label
                return t
            }
            color = try surface(fx.colorTextureUsage, "previous real frame")
            output = try surface(fx.outputTextureUsage, "midpoint")
            motion = sharedMotion ? nil : try FilmMotionPass.Targets(device: device, width: size.x,
                height: size.y, motion: fx.motionTextureUsage, z: fx.depthTextureUsage,
                reactive: .shaderRead, materialIDs: false)
        }
    }

    static func supported(_ device: MTLDevice, _ path: URL) -> Bool {
        MTLFXFrameInterpolatorDescriptor.supportsDevice(device) &&
        FileManager.default.fileExists(atPath: path.appendingPathComponent("motion.metallib").path)
    }

    private var resources: Resources?
    private var lastScene: String?
    private var lastEdition: FilmEdition?
    private var lastSample: Int64?
    private var lastCommand: MTLCommandBuffer?
    private var rejected: SIMD4<Int>?
    private let motion = FilmMotionState()
    private let motionPass: FilmMotionPass
    private(set) var primed = false
    var failed: Bool { rejected != nil }
    private var consecutive = 0
    private(set) var pair: Pair?
    var forceFallback = false

    init(device: MTLDevice, path: URL) throws {
        motionPass = try FilmMotionPass(device: device, resources: path, outputs: .history)
    }

    func reset() {
        pair = nil
        primed = false
        consecutive = 0
        lastSample = nil
        lastCommand = nil
        motion.reset()
    }

    func releaseTextures() {
        reset()
        rejected = nil
        resources = nil
    }

    /// Only consecutive real renders may form a pair. Never blend a dropped tick,
    /// two evaluations of a held image, or two shots on opposite sides of a cut.
    func encode(_ cmd: MTLCommandBuffer, view: BooFilmFrameView, slot: Int, scene: BooFilmSceneConstants,
                sceneID: String, edition: FilmEdition, geometry: FilmMotionPass.Geometry, clean: MTLTexture,
                temporal: FilmTemporal.Report?, shared: FilmMotionPass.Targets?) {
        let size = SIMD4(Int(scene.width), Int(scene.height), clean.width, clean.height)
        guard !forceFallback, rejected != size, !view.is_orbital else { reset(); return }
        do {
            if resources?.size != size || (resources?.motion == nil) != (shared != nil) {
                releaseTextures()
                resources = try Resources(device: clean.device, size: size, sharedMotion: shared != nil)
            }
            guard let r = resources, let guides = shared ?? r.motion, (shared != nil) == (temporal != nil),
                  clean.pixelFormat == .rgb10a2Unorm, clean.usage.contains(r.fx.colorTextureUsage),
                  guides.velocity.usage.contains(r.fx.motionTextureUsage),
                  guides.currentDepth.usage.contains(r.fx.depthTextureUsage) else {
                throw PreviewError("Interpolation guide mismatch")
            }
            let now = view.exactSeconds
            let gap = view.film_sample - (lastSample ?? view.film_sample)
            let dt = Double(gap) / Double(TaipeiSampleRate)
            let adjacent = (534...1200).contains(gap)
            if !adjacent || lastScene != sceneID || lastEdition != edition ||
                lastCommand?.commandQueue !== cmd.commandQueue || lastCommand?.status == .error ||
                lastCommand?.status == .notEnqueued { reset() }
            let transition: Bool
            if let temporal {
                transition = temporal.reset
            } else {
                var current = view
                current.scene_constants = scene
                let state = try motion.advance(current, command: cmd, ringSlot: slot)
                transition = state.reset
                try motionPass.encode(cmd, state: state, scene: scene, geometry: geometry, targets: guides)
            }
            let first = !primed || transition
            let fx = r.fx
            fx.colorTexture = clean
            fx.prevColorTexture = first ? clean : r.color
            fx.outputTexture = r.output
            fx.depthTexture = guides.currentDepth
            fx.motionTexture = guides.velocity
            fx.isDepthReversed = false
            fx.nearPlane = 0.1
            fx.farPlane = 3200
            fx.aspectRatio = scene.aspect
            fx.fieldOfView = scene.fov * 180 / .pi
            fx.deltaTime = first ? 1.0 / 60 : Float(dt)
            fx.motionVectorScaleX = Float(clean.width) / Float(size.x)
            fx.motionVectorScaleY = Float(clean.height) / Float(size.y)
            fx.jitterOffsetX = temporal?.jitter.x ?? 0
            fx.jitterOffsetY = temporal?.jitter.y ?? 0
            if #available(macOS 27, *) {
                let camera = FilmDenoiseCamera(scene)
                fx.worldToViewMatrix = camera.worldToViewMatrix
                fx.viewToClipMatrix = camera.viewToClipMatrix
            }
            fx.shouldResetHistory = first
            fx.encode(commandBuffer: cmd)
            // The renderer reuses its clean target on the next draw. Save the
            // anchor only after the GPU has finished reading its predecessor.
            guard let copy = cmd.makeBlitCommandEncoder() else { throw PreviewError("Missing anchor copy") }
            copy.copy(from: clean, to: r.color)
            copy.endEncoding()
            // On cold start MetalFX may pass through an endpoint. Give the
            // interpolator two complete intervals before showing its output.
            consecutive = first ? 0 : min(3, consecutive + 1)
            pair = consecutive < 3 ? nil : Pair(source: r.color, midpoint: r.output, seconds: now, middleSeconds: now - dt / 2)
            primed = true
            lastSample = view.film_sample
            lastScene = sceneID
            lastEdition = edition
            lastCommand = cmd
        } catch {
            releaseTextures()
            rejected = size
            NSLog("Continuing with real frames only: %@", String(describing: error))
        }
    }
}
