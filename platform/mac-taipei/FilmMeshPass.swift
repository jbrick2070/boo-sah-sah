import Foundation
import Metal
import MetalFX
import simd

private struct FilmBindingsManifest: Decodable {
    struct StageBindings: Decodable {
        let buffers: [String: Int]
        let textures: [String: Int]
        let samplers: [String: Int]
    }
    let shifts: [String: Int]
    let stages: [String: StageBindings]

    func buffer(_ stage: String, _ name: String) throws -> Int {
        guard let s = stages[stage], let idx = s.buffers[name] else {
            throw PreviewError("Missing buffer binding '\(name)' in stage '\(stage)' (film-bindings.json).")
        }
        return idx
    }

    func texture(_ stage: String, _ name: String) throws -> Int {
        guard let s = stages[stage], let idx = s.textures[name] else {
            throw PreviewError("Missing texture binding '\(name)' in stage '\(stage)' (film-bindings.json).")
        }
        return idx
    }

    func sampler(_ stage: String, _ name: String) throws -> Int {
        guard let s = stages[stage], let idx = s.samplers[name] else {
            throw PreviewError("Missing sampler binding '\(name)' in stage '\(stage)' (film-bindings.json).")
        }
        return idx
    }
}

// Metal aligns the translated Draw constant buffer to the float4's 16-byte alignment.
struct FilmMetalDrawUniforms {
    var taipeiKit: SIMD4<Float>
    var instanceBase: UInt32
    private var padding: (UInt32, UInt32, UInt32) = (0, 0, 0)

    init(_ root: BooFilmDrawRootConstants) {
        let kit = root.taipei_kit
        taipeiKit = SIMD4(kit.0, kit.1, kit.2, kit.3)
        instanceBase = root.instance_base
    }
}

private struct FilmTensorSubUniforms {
    var filmTime: Float
    var revealOpen01: Float
    var isMidnight: UInt32
    var deterministicSeed: UInt32
}

private struct FilmRasterTargets {
    static let maxBloomMips = 6 // kNumBloomMips (from src/render/m1_post.hpp:9)

    let width: Int                // 16:9 internal canvas width (from src/render/m1_taipei_slice.cpp:2114, 4732)
    let height: Int               // 16:9 internal canvas height
    let hdr: MTLTexture           // .rgba16Float  (SV_Target0, trilogy_renderer.cpp:2205; m1_taipei_slice.cpp:2123-2125)
    let distance: MTLTexture      // .r32Float     (SV_Target1, trilogy_renderer.cpp:2205; m1_taipei_slice.cpp:2126-2128)
    let dofDistance: MTLTexture   // .r32Float     (SV_Target7, trilogy_renderer.cpp:2207; m1_taipei_slice.cpp:2130, 2260)
    let depth: MTLTexture         // .depth32Float (DSVFormat, trilogy_renderer.cpp:2136, 2207)
    let glassColor: MTLTexture    // .rgba16Float  (gSceneColorCopy t13, trilogy_renderer.cpp:2902-2910)
    let glassDistance: MTLTexture // .r32Float     (gSceneDepthCopy t14, trilogy_renderer.cpp:2904-2911)
    let bloom: [MTLTexture]       // 6x .rgba16Float mip chain (m1_taipei_slice.cpp:2131-2139)
    let canvasClean: MTLTexture   // .rgb10a2Unorm (DXGI_FORMAT_R10G10B10A2_UNORM, m1_taipei_slice.cpp:2141-2142)

    init(device: MTLDevice, width: Int, height: Int, extraCanvasCleanUsage: MTLTextureUsage = []) throws {
        self.width = width
        self.height = height

        func makeTex(
            _ format: MTLPixelFormat,
            texWidth: Int = width,
            texHeight: Int = height,
            usage: MTLTextureUsage,
            storage: MTLStorageMode = .private,
            label: String
        ) throws -> MTLTexture {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: texWidth, height: texHeight, mipmapped: false)
            desc.storageMode = storage
            desc.usage = usage
            guard let tex = device.makeTexture(descriptor: desc) else {
                throw PreviewError("Could not allocate \(label) (\(texWidth)x\(texHeight)).")
            }
            tex.label = label
            return tex
        }

        hdr = try makeTex(.rgba16Float, usage: [.renderTarget, .shaderRead], label: "Film SceneHDR")
        distance = try makeTex(.r32Float, usage: [.renderTarget, .shaderRead], label: "Film SceneDistance")
        dofDistance = try makeTex(.r32Float, usage: [.renderTarget, .shaderRead], label: "Film SceneDofDistance")
        depth = try makeTex(.depth32Float, usage: [.renderTarget], label: "Film SceneDepth")
        glassColor = try makeTex(.rgba16Float, usage: [.shaderRead], label: "Film GlassColorCopy")
        glassDistance = try makeTex(.r32Float, usage: [.shaderRead], label: "Film GlassDistanceCopy")
        bloom = try (0..<Self.maxBloomMips).map { m in
            let mw = max(1, width >> (m + 1))
            let mh = max(1, height >> (m + 1))
            return try makeTex(.rgba16Float, texWidth: mw, texHeight: mh,
                               usage: [.renderTarget, .shaderRead], label: "Film Bloom[\(m)]")
        }
        canvasClean = try makeTex(.rgb10a2Unorm,
                                  usage: MTLTextureUsage([.renderTarget, .shaderRead]).union(extraCanvasCleanUsage),
                                  label: "Film CanvasClean")
    }
}

struct FilmCaptureStats {
    let hdrNonFiniteComponents: Int
    let lumaMin: Double
    let lumaMax: Double
    let lumaMean: Double
}

/// Live-playback-only presentation controls: reduced flash / motion and the measured audio drive.
/// nil everywhere in captures, profiling and the ray gates, which keep the reference defaults.
struct FilmLiveControls: Equatable {
    var held = false
    /// The film clock stands still. Frame steps and seeks then show stills, and a still has no motion blur.
    var paused = false
    static let reducedMotionScale: Float = 0.35 // as settings.cpp on Windows
    var reducedFlash = false
    var reducedMotion = false
    var audioLow: Float = 0
    var audioMid: Float = 0
    var audioHigh: Float = 0
    var audioBeat: Float = 0
    var audioLevel: Float = 0
    #if BOO_FILM_DIRECTOR
    var directorEnvelope: Float?
    var directorPlaying = true
    var mood: FilmDirector.Mood?
    #endif

    var motionScale: Float { reducedMotion ? Self.reducedMotionScale : 1 }
    /// boo::cityFlightMotion(reducedFlash, motionScale)
    var bakedMotion: Float { min(motionScale, reducedFlash ? 0.45 : 1) }
    var cStruct: BooFilmLiveControls {
        var value = BooFilmLiveControls()
        value.reduced_flash = reducedFlash
        value.motion_scale = motionScale
        value.audio_low = audioLow
        value.audio_mid = audioMid
        value.audio_high = audioHigh
        value.audio_beat = audioBeat
        value.audio_level = audioLevel
        #if BOO_FILM_DIRECTOR
        if let mood {
            value.use_director = true
            value.director = (mood.bloom, mood.iris, mood.tension, mood.spectral, mood.cut)
        }
        #endif
        return value
    }
}

private func withOptionalPointer<T, R>(to value: inout T?, _ body: (UnsafePointer<T>?) -> R) -> R {
    guard var unwrapped = value else { return body(nil) }
    return withUnsafePointer(to: &unwrapped) { body($0) }
}

final class FilmMeshRenderer {
    #if BOO_FILM_CLEAN
    var cleanFeed: FilmCleanFeed? {
        didSet { oldValue?.stop() }
    }
    var suspendCleanFeed = false {
        didSet { if suspendCleanFeed && !oldValue { cleanFeed?.stop() } }
    }
    #endif
    #if BOO_FILM_CODEC
    var codec: FilmCodec?
    #endif
    /// 60 Hz GPU frame-time budget in milliseconds, and the measured-cost MetalFX promotion threshold
    /// (leaves 2.6 ms headroom under 16.6 ms for macOS desktop/thermal variance).
    /// - Apple GPU family 10+ (Metal 4 tensors): starts at native 1440p; steps per-scene to 1080p + MetalFX if p95 > 14.0 ms.
    /// - Below family 10 / --no-tensor (scalar caustics): starts at 1080p ceiling + MetalFX; steps per-scene to 900p + MetalFX if 1080p p95 > 14.0 ms.
    static let frameBudgetMs: Double = 16.6
    static let metalFXPromotionMs: Double = 14.0
    private static let measuredCostWarmupFrames = 5
    private static let measuredCostWindowFrames = 30
    // Nearest-rank p95 excludes the single worst frame starting at 20 samples.
    private static let measuredCostMinSamples = 20

    enum InternalResolutionPlan {
        case native(width: Int, height: Int)
        case scaledMetalFX(width: Int, height: Int, outWidth: Int, outHeight: Int)
        case scaledPresent(width: Int, height: Int, outWidth: Int, outHeight: Int)
    }

    private struct MetalFXSpatialState {
        let inputWidth: Int
        let inputHeight: Int
        let outputWidth: Int
        let outputHeight: Int
        let scaler: MTLFXSpatialScaler
        let outputTexture: MTLTexture
    }

    let device: MTLDevice
    let queue: MTLCommandQueue
    let resourcesURL: URL
    let filmSeed: UInt64
    var useTensorCaustics: Bool
    var useMetalFX: Bool {
        didSet { if oldValue != useMetalFX { failedSpatialSize = nil } }
    }
    /// A manual ceiling never enlarges a smaller window or modifies the automatic budget.
    var renderHeightLimit: Int? {
        didSet { if oldValue != renderHeightLimit { failedSpatialSize = nil } }
    }
    var particlesEnabled = true
    var bloomEnabled = true
    var filmGradeEnabled = true
    #if BOO_FILM_FOG
    var fogEnabled = false {
        didSet {
            if !fogEnabled { rayLighting?.fog?.releaseTextures() }
            lastFog = nil
            fogFallback = false
        }
    }
    private(set) var lastFog: FilmFog.Sample?
    private(set) var fogFallback = false
    #endif
    #if BOO_FILM_SHADING
    private(set) var shadingRequest = FilmNeuralSwitch()
    private var cachedShading: FilmShading?
    private var shadingPass: FilmShading? { shadingRequest.requested ? cachedShading : nil }
    private(set) var lastShading: FilmShading.Sample?
    private(set) var shadingFailed = false
    func prepareShading(allowTensor: Bool) {
        guard cachedShading?.allowTensor != allowTensor else { return }
        do {
            cachedShading = try FilmShading(device: device, resources: resourcesURL, allowTensor: allowTensor)
        } catch {
            cachedShading = nil
            NSLog("Neural shading unavailable: %@", String(describing: error))
        }
    }
    func configureShading(_ request: FilmNeuralSwitch, allowTensor: Bool = true) {
        if request.split && cacheRequest.split {
            configureCache(.init(enabled: cacheRequest.enabled), allowTensor: allowTensor)
        }
        shadingRequest = request
        lastShading = nil
        if request.requested { prepareShading(allowTensor: allowTensor) }
        else { cachedShading?.releaseTarget() }
        shadingFailed = request.requested && shadingPass == nil
    }

    private(set) var cacheRequest = FilmNeuralSwitch()
    private(set) var radiance: FilmRadiance?
    private(set) var lastCache: FilmRadiance.Sample?
    private(set) var cacheFailed = false
    private var presentationFrame: UInt32 = 0

    func prepareCache(allowTensor: Bool) {
        guard radiance?.allowTensor != allowTensor else { return }
        do {
            radiance = try FilmRadiance(device: device, resources: resourcesURL, allowTensor: allowTensor)
        } catch {
            radiance = nil
            NSLog("Radiance cache unavailable: %@", String(describing: error))
        }
    }

    func configureCache(_ request: FilmNeuralSwitch, allowTensor: Bool = true) {
        if request.split && shadingRequest.split {
            configureShading(.init(enabled: shadingRequest.enabled), allowTensor: allowTensor)
        }
        cacheRequest = request
        lastCache = nil
        if request.requested { prepareCache(allowTensor: allowTensor) }
        else { radiance?.releaseImages() }
        cacheFailed = request.requested && radiance == nil
    }
    #endif
    var depthOfFieldEnabled = true
    /// The film camera's shutter. Reduced motion or flashing, a held picture and the Lite preset keep it sharp.
    var motionBlurEnabled = true
    private let motionBlur: Background<FilmMotionBlur>
    private var motionBlurHasHistory = false
    let supportsMetalFXSpatial: Bool
    #if BOO_FILM_TEMPORAL
    private(set) var supportsTemporal: Bool
    private(set) var temporal: FilmTemporal?
    private(set) var lastTemporal: FilmTemporal.Report?
    private(set) var supportsDenoise: Bool
    private(set) var interpolation: FilmInterpolation?
    private(set) var supportsInterpolation: Bool
    var interpolate = false {
        didSet { if oldValue && !interpolate { interpolation?.releaseTextures() } }
    }
    private(set) var denoiser: FilmDenoise?
    private(set) var lastDenoise: FilmDenoise.Sample?
    var denoiseEnabled = false {
        didSet {
            if oldValue != denoiseEnabled {
                resetTemporal()
                if !denoiseEnabled { denoiser?.releaseTextures() }
            }
        }
    }
    var temporalEnabled = false {
        didSet {
            guard temporalEnabled != oldValue else { return }
            resetTemporal()
            if !temporalEnabled { temporal?.releaseTextures() }
        }
    }
    func resetTemporal() {
        interpolation?.reset()
        lastTemporal = nil
        temporal?.reset()
        lastDenoise = nil
        denoiser?.reset()
    }
    #endif
    /// What the last encoded frame did with the live particles (main thread; for the Technologies panel).
    private(set) var lastFrameDrewParticles = false
    private(set) var lastFrameSampledCaustics = true
    private(set) var lastFrameRotorWash = false
    private(set) var lastFrameFocus = false
    private(set) var lastFrameScaled = false
    private(set) var lastFrameResolution: (width: Int, height: Int, outputWidth: Int, outputHeight: Int)?
    // Resizing or toggling caustics or neural shading changes scene cost. Keep
    // both the measurement window and the learned cap local to that workload.
    fileprivate struct BudgetKey: Hashable {
        let sceneID: String
        let tensor: Bool
        let outputHeight: Int
        var shading = false
        var cache = false
        var temporal = false
    }
    struct BudgetFrame {
        fileprivate let key: BudgetKey
        fileprivate let generation: UInt64
    }
    private func budgetKey(_ sceneID: String, _ height: Int) -> BudgetKey {
        #if BOO_FILM_SHADING
        let shading = shadingPass != nil
        let cache = cacheRequest.requested && radiance != nil
        #else
        let shading = false
        let cache = false
        #endif
        #if BOO_FILM_TEMPORAL
        let temporal = temporalEnabled
        #else
        let temporal = false
        #endif
        return BudgetKey(sceneID: sceneID, tensor: usesMetal4TensorCaustics, outputHeight: height, shading: shading,
                         cache: cache, temporal: temporal)
    }
    private struct AutomaticResolutionBudget {
        private struct Window {
            var warmupRemaining = FilmMeshRenderer.measuredCostWarmupFrames
            var samples: [Double] = []
            var scaled = false
            var retriesLeft = 2
            var generation: UInt64 = 0

            private var p95: Double? {
                guard samples.count >= FilmMeshRenderer.measuredCostMinSamples else { return nil }
                return samples.sorted()[(samples.count * 95 + 99) / 100 - 1]
            }

            mutating func record(_ gpuMs: Double) -> Bool {
                if warmupRemaining > 0 {
                    warmupRemaining -= 1
                    return false
                }
                samples.append(gpuMs)
                if samples.count > FilmMeshRenderer.measuredCostWindowFrames { samples.removeFirst() }
                guard !scaled, let p95, p95 > FilmMeshRenderer.metalFXPromotionMs else { return false }
                scaled = true
                restart()
                return true
            }

            /// The scene is back after a cut. If something else had been loading the GPU when it was scaled down,
            /// its scaled frames were cheap since: give full size another try, twice at most.
            mutating func revisit(fullSizeCost: Double) {
                guard scaled, retriesLeft > 0, let p95,
                      p95 * fullSizeCost * 1.1 < FilmMeshRenderer.metalFXPromotionMs else { return }
                retriesLeft -= 1
                scaled = false
                restart()
            }

            private mutating func restart() {
                generation &+= 1
                samples = []
                warmupRemaining = FilmMeshRenderer.measuredCostWarmupFrames
            }
        }
        private var windows: [BudgetKey: Window] = [:]
        private(set) var sceneID: String?

        mutating func beginFrame(for key: BudgetKey, automatic: Bool = true) -> BudgetFrame? {
            // A cut still counts when the new act starts without measurements.
            let cut = sceneID != nil && key.sceneID != sceneID
            sceneID = key.sceneID
            guard automatic, key.outputHeight > 1080 else { return nil }
            if cut {
                let ratio = key.tensor ? Double(key.outputHeight) / 1080 : 1080.0 / 900
                windows[key]?.revisit(fullSizeCost: ratio * ratio)
            }
            return frame(for: key)
        }

        func frame(for key: BudgetKey) -> BudgetFrame {
            BudgetFrame(key: key, generation: windows[key]?.generation ?? 0)
        }

        mutating func record(_ gpuMs: Double, for frame: BudgetFrame) -> Bool {
            let key = frame.key
            guard key.outputHeight > 1080, gpuMs.isFinite, gpuMs > 0,
                  frame.generation == (windows[key]?.generation ?? 0) else { return false }
            return windows[key, default: Window()].record(gpuMs)
        }

        func heightCap(for key: BudgetKey) -> Int {
            if windows[key]?.scaled == true { return key.tensor ? 1080 : 900 }
            return key.tensor ? key.outputHeight : min(key.outputHeight, 1080)
        }
    }
    private let budgetLock = NSLock()
    private var automaticBudget = AutomaticResolutionBudget()
    private var offscreenBudget = AutomaticResolutionBudget()

    var supportsMetal4TensorCaustics: Bool { sirenTensorPipeline != nil }
    var usesMetal4TensorCaustics: Bool {
        useTensorCaustics && supportsMetal4TensorCaustics
    }

    private let bindings: FilmBindingsManifest
    private let bakedEvaluator: BakedPhysicsEvaluator
    /// Frees the scene with the renderer, and also when the renderer's initializer throws.
    private final class SceneOwner {
        let handle: OpaquePointer
        init(_ handle: OpaquePointer) { self.handle = handle }
        deinit { boo_film_scene_destroy(handle) }
    }
    private let sceneOwner: SceneOwner
    private var sceneHandle: OpaquePointer { sceneOwner.handle }
    /// CPU views of the scene's immutable geometry; valid for the lifetime of `sceneHandle`.
    private let sceneStatic: BooFilmStaticBuffers

    // Resolved binding indices looked up BY NAME from film-bindings.json (never hand-typed)
    private let vsBufScene: Int
    private let vsBufDraw: Int
    private let vsBufVertices: Int
    private let vsBufIndices: Int
    private let vsBufInstances: Int
    private let vsBufFirstIndices: Int

    private let depthCutPsBufScene: Int
    private let depthCutPsTexAlbedo: Int
    private let depthCutPsSampAnisoWrap: Int
    private let depthCutPsSampLinearWrap: Int

    private let psBufScene: Int
    private let psBufDraw: Int
    private let psBufCityLights: Int
    private let psBufCityLightCells: Int
    private let psBufVerified: Int
    private let psTexTensor: Int
    private let psTexAlbedo: Int
    private let psTexNormal: Int
    private let psTexOrmt: Int
    private let psTexEnvHdr: Int
    private let psTexRoomFaces: Int
    private let psTexMsGgxLut: Int
    private let psTexLocalProbes: Int
    private let psTexHeight: Int
    private let psSampLinearClamp: Int
    private let psSampAnisoWrap: Int
    private let psSampEquirect: Int
    private let psSampLinearWrap: Int

    private let cutoutPsBufScene: Int
    private let cutoutPsBufDraw: Int

    private let facadePsBufScene: Int

    private let skyPsBufScene: Int
    private let skyPsTexTensor: Int
    private let skyPsTexEnvHdr: Int
    private let skyPsSampLinearClamp: Int
    private let skyPsSampEquirect: Int

    private let glassPsBufScene: Int
    private let glassPsBufDraw: Int
    private let glassPsBufCityLights: Int
    private let glassPsBufCityLightCells: Int
    private let glassPsBufVerified: Int
    private let glassPsTexTensor: Int
    private let glassPsTexAlbedo: Int
    private let glassPsTexNormal: Int
    private let glassPsTexOrmt: Int
    private let glassPsTexEnvHdr: Int
    private let glassPsTexRoomFaces: Int
    private let glassPsTexSceneColorCopy: Int
    private let glassPsTexSceneDepthCopy: Int
    private let glassPsTexMsGgxLut: Int
    private let glassPsTexLocalProbes: Int
    private let glassPsSampLinearClamp: Int
    private let glassPsSampAnisoWrap: Int
    private let glassPsSampEquirect: Int
    private let glassPsSampLinearWrap: Int

    // SIREN64 caustics, live particles, post & present bindings looked up BY NAME from film-bindings.json (never hand-typed)
    private let sirenTensorBufParams: Int
    private let sirenTensorBufWeights: Int
    private let sirenTensorTexField: Int

    private let sirenScalarBufParams: Int
    private let sirenScalarBufWeights: Int
    private let sirenScalarTexField: Int

    private let tensorCsBufConstants: Int
    private let tensorCsTexOut: Int

    private let partCsBufScene: Int
    private let partCsBufOutParticles: Int

    private let partVsBufScene: Int
    private let partVsBufRotorWash: Int
    private let partVsBufInParticles: Int

    private let partPsBufScene: Int
    private let partPsTexSceneDepth: Int

    private let bloomDownPsBufPost: Int
    private let bloomDownPsTexSrc: Int
    private let bloomDownPsSampClamp: Int

    private let bloomUpPsBufPost: Int
    private let bloomUpPsTexSrc: Int
    private let bloomUpPsSampClamp: Int

    private let compVsBufPost: Int
    private let compVsTexDist: Int

    private let compPsBufPost: Int
    private let compPsTexHdr: Int
    private let compPsTexBloom0: Int
    private let compPsTexDofDist: Int
    private let compPsTexHaloA: Int
    private let compPsTexHaloB: Int
    private let compPsSampClamp: Int

    private let presPsBufPresent: Int
    private let presPsTexClean: Int
    private let presPsTexAbCompare: Int
    private let presPsTexCodec: Int
    private let presPsTexUiText: Int
    private let presPsSampClamp: Int

    // GPU buffers (3-slot ring for per-frame dynamic uploads so 60 Hz live playback never races in-flight GPU reads)
    private static let frameRingSlots = 3
    private var frameRingIndex = 0
    private static let maxSubParticles = 8192
    private let vertexBuffer: MTLBuffer
    private let indexBuffer: MTLBuffer
    private let firstIndicesBuffer: MTLBuffer
    private let cityLightsBuffer: MTLBuffer
    private let cityLightCellsBuffer: MTLBuffer
    private let verifiedBuffer: MTLBuffer
    private let sirenWeightsBuffer: MTLBuffer
    private let particleBuffers: [MTLBuffer]
    private var instanceBuffers: [MTLBuffer]
    private var instanceBufferCapacities: [Int]
    private var deformStagingBuffers: [MTLBuffer]
    private var deformStagingCapacities: [Int]

    // GPU textures (loaded & SHA-256-verified via Assets.swift)
    private let albedoAlphaTex: MTLTexture
    private let normalTex: MTLTexture
    private let ormtTex: MTLTexture
    private let envHdrTex: MTLTexture
    private let roomFacesTex: MTLTexture
    private let msGgxLutTex: MTLTexture
    private let localProbesTex: MTLTexture
    private let heightTex: MTLTexture
    private let tensorFieldTex: MTLTexture
    private let blackTexture: MTLTexture
    private let dummyUiTextTex: MTLTexture

    // 4 static samplers mirrored explicitly from src/render/trilogy_renderer.cpp:2096-2127
    private let linearClampSampler: MTLSamplerState
    private let anisoWrapSampler: MTLSamplerState
    private let equirectSampler: MTLSamplerState
    private let linearWrapSampler: MTLSamplerState

    // Pipelines & depth-stencil states mirrored explicitly from src/render/trilogy_renderer.cpp:2133-2303
    // and src/render/m1_taipei_slice.cpp:1666-1768, 3147-3215
    private let sirenTensorPipeline: MTLComputePipelineState?
    private let sirenScalarPipeline: MTLComputePipelineState
    private let tensorSubPipeline: MTLComputePipelineState
    private let particlesSubPipeline: MTLComputePipelineState
    private let particlesRenderPipeline: MTLRenderPipelineState
    private let depthOpaquePipeline: MTLRenderPipelineState
    private let depthCutoutPipeline: MTLRenderPipelineState
    private let meshOpaquePipeline: MTLRenderPipelineState
    private let meshCutoutPipeline: MTLRenderPipelineState
    private let facadePipeline: MTLRenderPipelineState
    private let meshGlassPipeline: MTLRenderPipelineState
    private let skyPipeline: MTLRenderPipelineState
    private let orbitalSkyPipeline: MTLRenderPipelineState
    private let bloomDownPipeline: MTLRenderPipelineState
    private let bloomUpPipeline: MTLRenderPipelineState
    private let compositePipeline: MTLRenderPipelineState
    private let presentPipeline: MTLRenderPipelineState

    private let depthPrepassState: MTLDepthStencilState
    private let meshEqualDepthState: MTLDepthStencilState
    private let glassLessEqualWriteDepthState: MTLDepthStencilState
    private let skyLessEqualDepthState: MTLDepthStencilState
    private let orbitalDepthState: MTLDepthStencilState

    private var targets: FilmRasterTargets?
    /// Non-nil only after an explicit `enableRayLighting`.
    private(set) var rayLighting: FilmRayLighting?
    private var history = FilmHeldHistory()
    var heldEnabled = false {
        didSet { if !heldEnabled && oldValue { resetHistory() } }
    }
    var historySamples: Int { history.samples }
    var canRefine: Bool { heldEnabled && history.canAdvance }
    var refining: Bool { history.pending }

    /// A seek starts from a sharp picture, however short the jump.
    func resetMotionBlur() {
        // Only after use: value() waits for the pipelines, which a film without blur never needs.
        guard motionBlurHasHistory else { return }
        try? motionBlur.value().reset()
        motionBlurHasHistory = false
    }

    func resetHistory() {
        history = FilmHeldHistory()
        rayLighting?.splitResolve?.discardHistory()
    }
    /// Gate-only diagnostic (default off, set by `gateCapture(capturePreGlass:)` for one call): record the graph HDR after sky and
    /// before glass/particles into `targets.glassColor` even when the frame has no glass draws. `gatePreGlassRecorded` reports
    /// whether this frame's graph actually wrote that snapshot (the orbital path never does).
    private var gatePreGlassRequested = false
    private var gatePreGlassRecorded = false
    private var spatialState: MetalFXSpatialState?
    // Avoid repeatedly rebuilding a rejected scaler every frame. Changing
    // the resolution preset or cycling MetalFX allows a fresh attempt.
    private var failedSpatialSize: (Int, Int, Int, Int)?
    private var flipScratchTex: MTLTexture?

    init(
        device: MTLDevice,
        queue: MTLCommandQueue,
        resourcesURL: URL,
        seed: UInt64,
        useTensorCaustics: Bool = true,
        useMetalFX: Bool = true
    ) throws {
        self.device = device
        self.queue = queue
        self.resourcesURL = resourcesURL
        self.filmSeed = seed > 0 ? seed : 266203
        self.useTensorCaustics = useTensorCaustics
        self.useMetalFX = useMetalFX
        self.supportsMetalFXSpatial = MTLFXSpatialScalerDescriptor.supportsDevice(device)
        motionBlur = Background { try StartupTrace.span("pipeline Film motion blur") { try FilmMotionBlur(device: device, resources: resourcesURL) } }
        #if BOO_FILM_TEMPORAL
        self.supportsTemporal = MTLFXTemporalScalerDescriptor.supportsDevice(device) &&
            FileManager.default.fileExists(atPath: resourcesURL.appendingPathComponent("motion.metallib").path)
        self.supportsDenoise = FilmDenoise.supported(device, resourcesURL)
        self.supportsInterpolation = FilmInterpolation.supported(device, resourcesURL)
        #endif

        // 1. Load name->index binding map generated by build-film-metallib.sh and verify variant agreement.
        let bindingsURL = resourcesURL.appendingPathComponent("film-bindings.json")
        guard FileManager.default.fileExists(atPath: bindingsURL.path) else {
            throw PreviewError("Missing film-bindings.json at \(bindingsURL.path). Run build-film-metallib.sh.")
        }
        let bindingsData = try Data(contentsOf: bindingsURL)
        let manifest = try JSONDecoder().decode(FilmBindingsManifest.self, from: bindingsData)
        if let basePS = manifest.stages["m2-mesh-ps"] {
            for variant in ["m2-mesh-glass-ps", "m2-mesh-cutout-ps", "m2-depth-cutout-ps", "m2-sky-ps", "m2-facade-ps"] {
                guard let varPS = manifest.stages[variant] else {
                    throw PreviewError("Missing stage '\(variant)' in film-bindings.json.")
                }
                for (k, v) in varPS.buffers where basePS.buffers[k] != nil && basePS.buffers[k] != v {
                    throw PreviewError("Buffer binding mismatch between \(variant) and m2-mesh-ps for '\(k)'.")
                }
                for (k, v) in varPS.textures where basePS.textures[k] != nil && basePS.textures[k] != v {
                    throw PreviewError("Texture binding mismatch between \(variant) and m2-mesh-ps for '\(k)'.")
                }
                for (k, v) in varPS.samplers where basePS.samplers[k] != nil && basePS.samplers[k] != v {
                    throw PreviewError("Sampler binding mismatch between \(variant) and m2-mesh-ps for '\(k)'.")
                }
            }
        }
        self.bindings = manifest

        vsBufScene        = try manifest.buffer("m2-mesh-vs", "Scene")
        vsBufDraw         = try manifest.buffer("m2-mesh-vs", "Draw")
        vsBufVertices     = try manifest.buffer("m2-mesh-vs", "vertices")
        vsBufIndices      = try manifest.buffer("m2-mesh-vs", "indices")
        vsBufInstances    = try manifest.buffer("m2-mesh-vs", "sceneInstances")
        vsBufFirstIndices = try manifest.buffer("m2-mesh-vs", "meshFirstIndices")

        depthCutPsBufScene       = try manifest.buffer("m2-depth-cutout-ps", "Scene")
        depthCutPsTexAlbedo      = try manifest.texture("m2-depth-cutout-ps", "gAlbedoAlphaTex")
        depthCutPsSampAnisoWrap  = try manifest.sampler("m2-depth-cutout-ps", "anisoWrap")
        depthCutPsSampLinearWrap = try manifest.sampler("m2-depth-cutout-ps", "linearWrap")

        psBufScene          = try manifest.buffer("m2-mesh-ps", "Scene")
        psBufDraw           = try manifest.buffer("m2-mesh-ps", "Draw")
        psBufCityLights     = try manifest.buffer("m2-mesh-ps", "gCityLights")
        psBufCityLightCells = try manifest.buffer("m2-mesh-ps", "gCityLightCells")
        psBufVerified       = try manifest.buffer("m2-mesh-ps", "verified")
        psTexTensor         = try manifest.texture("m2-mesh-ps", "tensorField")
        psTexAlbedo         = try manifest.texture("m2-mesh-ps", "gAlbedoAlphaTex")
        psTexNormal         = try manifest.texture("m2-mesh-ps", "gNormalTex")
        psTexOrmt           = try manifest.texture("m2-mesh-ps", "gOrmtTex")
        psTexEnvHdr         = try manifest.texture("m2-mesh-ps", "gEnvHdrTex")
        psTexRoomFaces      = try manifest.texture("m2-mesh-ps", "roomFaces")
        psTexMsGgxLut       = try manifest.texture("m2-mesh-ps", "gMsGgxLut")
        psTexLocalProbes    = try manifest.texture("m2-mesh-ps", "gLocalProbes")
        psTexHeight         = try manifest.texture("m2-mesh-ps", "gHeightTex")
        psSampLinearClamp   = try manifest.sampler("m2-mesh-ps", "linearClamp")
        psSampAnisoWrap     = try manifest.sampler("m2-mesh-ps", "anisoWrap")
        psSampEquirect      = try manifest.sampler("m2-mesh-ps", "equirectSampler")
        psSampLinearWrap    = try manifest.sampler("m2-mesh-ps", "linearWrap")

        cutoutPsBufScene    = try manifest.buffer("m2-mesh-cutout-ps", "Scene")
        cutoutPsBufDraw     = try manifest.buffer("m2-mesh-cutout-ps", "Draw")

        // m2_facade_ps.hlsl:7, 149 is a zero-texture procedural LED louver shader reading cbuffer Scene (b0);
        // shared PBR .btex textures loaded via Assets.swift remain bound on the color pass encoder.
        facadePsBufScene    = try manifest.buffer("m2-facade-ps", "Scene")

        skyPsBufScene        = try manifest.buffer("m2-sky-ps", "Scene")
        skyPsTexTensor       = try manifest.texture("m2-sky-ps", "tensorField")
        skyPsTexEnvHdr       = try manifest.texture("m2-sky-ps", "gEnvHdrTex")
        skyPsSampLinearClamp = try manifest.sampler("m2-sky-ps", "linearClamp")
        skyPsSampEquirect    = try manifest.sampler("m2-sky-ps", "equirectSampler")

        glassPsBufScene          = try manifest.buffer("m2-mesh-glass-ps", "Scene")
        glassPsBufDraw           = try manifest.buffer("m2-mesh-glass-ps", "Draw")
        glassPsBufCityLights     = try manifest.buffer("m2-mesh-glass-ps", "gCityLights")
        glassPsBufCityLightCells = try manifest.buffer("m2-mesh-glass-ps", "gCityLightCells")
        glassPsBufVerified       = try manifest.buffer("m2-mesh-glass-ps", "verified")
        glassPsTexTensor         = try manifest.texture("m2-mesh-glass-ps", "tensorField")
        glassPsTexAlbedo         = try manifest.texture("m2-mesh-glass-ps", "gAlbedoAlphaTex")
        glassPsTexNormal         = try manifest.texture("m2-mesh-glass-ps", "gNormalTex")
        glassPsTexOrmt           = try manifest.texture("m2-mesh-glass-ps", "gOrmtTex")
        glassPsTexEnvHdr         = try manifest.texture("m2-mesh-glass-ps", "gEnvHdrTex")
        glassPsTexRoomFaces      = try manifest.texture("m2-mesh-glass-ps", "roomFaces")
        glassPsTexSceneColorCopy = try manifest.texture("m2-mesh-glass-ps", "gSceneColorCopy")
        glassPsTexSceneDepthCopy = try manifest.texture("m2-mesh-glass-ps", "gSceneDepthCopy")
        glassPsTexMsGgxLut       = try manifest.texture("m2-mesh-glass-ps", "gMsGgxLut")
        glassPsTexLocalProbes    = try manifest.texture("m2-mesh-glass-ps", "gLocalProbes")
        glassPsSampLinearClamp   = try manifest.sampler("m2-mesh-glass-ps", "linearClamp")
        glassPsSampAnisoWrap     = try manifest.sampler("m2-mesh-glass-ps", "anisoWrap")
        glassPsSampEquirect      = try manifest.sampler("m2-mesh-glass-ps", "equirectSampler")
        glassPsSampLinearWrap    = try manifest.sampler("m2-mesh-glass-ps", "linearWrap")

        sirenTensorBufParams  = try manifest.buffer("siren-tensor", "parameters")
        sirenTensorBufWeights = try manifest.buffer("siren-tensor", "weights")
        sirenTensorTexField   = try manifest.texture("siren-tensor", "field")

        sirenScalarBufParams  = try manifest.buffer("siren-scalar", "parameters")
        sirenScalarBufWeights = try manifest.buffer("siren-scalar", "weights")
        sirenScalarTexField   = try manifest.texture("siren-scalar", "field")

        tensorCsBufConstants = try manifest.buffer("tensor", "M1TensorSubCB")
        tensorCsTexOut       = try manifest.texture("tensor", "gOutTensorTex")

        partCsBufScene        = try manifest.buffer("particles-compute", "M1SceneCB")
        partCsBufOutParticles = try manifest.buffer("particles-compute", "gOutParticles")

        partVsBufScene        = try manifest.buffer("particles-vertex", "M1SceneCB")
        partVsBufRotorWash    = try manifest.buffer("particles-vertex", "RotorWashCB")
        partVsBufInParticles  = try manifest.buffer("particles-vertex", "gInParticles")

        partPsBufScene        = try manifest.buffer("particles-fragment", "M1SceneCB")
        partPsTexSceneDepth   = try manifest.texture("particles-fragment", "gSceneDepthTex")

        bloomDownPsBufPost   = try manifest.buffer("bloom-down", "M1PostCB")
        bloomDownPsTexSrc    = try manifest.texture("bloom-down", "gSrcTex")
        bloomDownPsSampClamp = try manifest.sampler("bloom-down", "gLinearClamp")

        bloomUpPsBufPost     = try manifest.buffer("bloom-up", "M1PostCB")
        bloomUpPsTexSrc      = try manifest.texture("bloom-up", "gSrcTex")
        bloomUpPsSampClamp   = try manifest.sampler("bloom-up", "gLinearClamp")

        compVsBufPost        = try manifest.buffer("composite-vertex", "M1PostCB")
        compVsTexDist        = try manifest.texture("composite-vertex", "gSceneDistTex")

        compPsBufPost        = try manifest.buffer("composite-fragment", "M1PostCB")
        compPsTexHdr         = try manifest.texture("composite-fragment", "gSceneHdrTex")
        compPsTexBloom0      = try manifest.texture("composite-fragment", "gBloomMip0")
        compPsTexDofDist     = try manifest.texture("composite-fragment", "gDofDistTex")
        compPsTexHaloA       = try manifest.texture("composite-fragment", "gBloomHaloA")
        compPsTexHaloB       = try manifest.texture("composite-fragment", "gBloomHaloB")
        compPsSampClamp      = try manifest.sampler("composite-fragment", "gLinearClamp")

        presPsBufPresent     = try manifest.buffer("present-fragment", "M1PresentCB")
        presPsTexClean       = try manifest.texture("present-fragment", "gCanvasCleanTex")
        presPsTexAbCompare   = try manifest.texture("present-fragment", "gCanvasAbCompareTex")
        presPsTexCodec       = try manifest.texture("present-fragment", "gCodecDecodedTex")
        presPsTexUiText      = try manifest.texture("present-fragment", "gUiTextTex")
        presPsSampClamp      = try manifest.sampler("present-fragment", "gLinearClamp")

        // 2. Load film.metallib & build explicit PSOs and DepthStencilStates (trilogy_renderer.cpp:2133-2303; m1_taipei_slice.cpp:1666-1768, 3147-3215)
        let filmLibURL = resourcesURL.appendingPathComponent("film.metallib")
        let filmLibrary = try StartupTrace.span("library film.metallib") { try device.makeLibrary(URL: filmLibURL) }
        func filmFn(_ name: String) throws -> MTLFunction {
            guard let fn = filmLibrary.makeFunction(name: name) else {
                throw PreviewError("film.metallib is missing function '\(name)'.")
            }
            return fn
        }
        // On a Mac's first start Metal compiles every pipeline (0.5 s each for the three big mesh shaders; later starts
        // read them from its cache). They do not depend on each other, so all of them compile at the same time while
        // the assets load, and are collected at the end. Descriptors are reused between pipelines, so each compile works
        // on its own copy.
        func computePipeline(_ name: String) throws -> Background<MTLComputePipelineState> {
            let function = try filmFn(name)
            return Background {
                try StartupTrace.span("pipeline Film \(name)") { try device.makeComputePipelineState(function: function) }
            }
        }
        func renderPipeline(_ shared: MTLRenderPipelineDescriptor) -> Background<MTLRenderPipelineState> {
            let desc = shared.copy() as! MTLRenderPipelineDescriptor
            return Background {
                try StartupTrace.span("pipeline \(desc.label ?? "")") { try device.makeRenderPipelineState(descriptor: desc) }
            }
        }
        let sirenTensor = device.supportsFamily(.apple10) ? try? computePipeline("taipeiSirenCaustics") : nil
        let sirenScalar = try computePipeline("taipeiSirenCausticsScalar")
        let tensorSub = try computePipeline("CSLiveTensorSub")
        let particlesSub = try computePipeline("CSLiveParticlesSub")

        let vsParticles = try filmFn("VSLiveParticles")
        let psParticles = try filmFn("PSLiveParticles")

        let vsMain = try filmFn("VSMain")
        let psDepthCutout = try filmFn("PSDepthCutout")
        let psMain = try filmFn("PSMain")
        let psMainCutout = try filmFn("PSMainCutout")
        let psMainGlass = try filmFn("PSMainGlass")
        let psMediaFacade = try filmFn("PSMediaFacade")
        let vsSky = try filmFn("VSSky")
        let psSky = try filmFn("PSSky")
        let vsFullscreen = try filmFn("previewVertex")
        let psBloomDown = try filmFn("PSBloomDownsample")
        let psBloomUp = try filmFn("PSBloomUpsample")
        let vsComposite = try filmFn("VSCompositeCanvas")
        let psComposite = try filmFn("PSCompositeCanvas")
        let psPresent = try filmFn("PSPresentLetterboxHud")

        // Depth prepass PSOs (src/render/trilogy_renderer.cpp:2133-2170):
        //   NumRenderTargets = 0, DSVFormat = DXGI_FORMAT_D32_FLOAT, SampleCount = 1,
        //   InputLayout = empty (VSMain pulls 64B Vertex structs from StructuredBuffer<Vertex> t0, m2_mesh.hlsl:3015-3017)
        let depthDesc = MTLRenderPipelineDescriptor()
        depthDesc.label = "Film depthOpaque"
        depthDesc.vertexFunction = vsMain
        depthDesc.fragmentFunction = nil
        depthDesc.vertexDescriptor = nil
        depthDesc.rasterSampleCount = 1
        depthDesc.isAlphaToCoverageEnabled = false
        depthDesc.isAlphaToOneEnabled = false
        depthDesc.isRasterizationEnabled = true
        depthDesc.depthAttachmentPixelFormat = .depth32Float
        depthDesc.stencilAttachmentPixelFormat = .invalid
        let depthOpaque = renderPipeline(depthDesc)

        depthDesc.label = "Film depthCutout"
        depthDesc.fragmentFunction = psDepthCutout
        let depthCutout = renderPipeline(depthDesc)

        // Mesh opaque, cutout, and sky PSOs (src/render/trilogy_renderer.cpp:2200-2208, 2238, 2297-2302):
        //   BlendEnable = FALSE, RenderTargetWriteMask = ALL,
        //   RTV[0] = RGBA16F (color), RTV[1] = R32F (distance), RTV[7] = R32F (dofDistance), DSV = D32F
        func configureColorAttachments(_ desc: MTLRenderPipelineDescriptor) {
            for idx in 0..<8 {
                desc.colorAttachments[idx].pixelFormat = .invalid
                desc.colorAttachments[idx].isBlendingEnabled = false
                desc.colorAttachments[idx].writeMask = []
            }
            desc.colorAttachments[0].pixelFormat = .rgba16Float
            desc.colorAttachments[0].isBlendingEnabled = false
            desc.colorAttachments[0].writeMask = .all

            desc.colorAttachments[1].pixelFormat = .r32Float
            desc.colorAttachments[1].isBlendingEnabled = false
            desc.colorAttachments[1].writeMask = .all

            desc.colorAttachments[7].pixelFormat = .r32Float
            desc.colorAttachments[7].isBlendingEnabled = false
            desc.colorAttachments[7].writeMask = .all
        }

        let meshDesc = MTLRenderPipelineDescriptor()
        meshDesc.label = "Film rasterOpaque"
        meshDesc.vertexFunction = vsMain
        meshDesc.fragmentFunction = psMain
        meshDesc.vertexDescriptor = nil
        meshDesc.rasterSampleCount = 1
        meshDesc.isAlphaToCoverageEnabled = false
        meshDesc.isAlphaToOneEnabled = false
        meshDesc.isRasterizationEnabled = true
        configureColorAttachments(meshDesc)
        meshDesc.depthAttachmentPixelFormat = .depth32Float
        meshDesc.stencilAttachmentPixelFormat = .invalid
        let meshOpaque = renderPipeline(meshDesc)

        meshDesc.label = "Film rasterCutout"
        meshDesc.fragmentFunction = psMainCutout
        let meshCutout = renderPipeline(meshDesc)

        // Media facade PSO (src/render/trilogy_renderer.cpp:2216-2222):
        //   facadeDesc = pd; facadeDesc.PS = m2_facade_ps;
        //   BlendEnable = FALSE, RenderTargetWriteMask = ALL, CullMode = NONE, DepthFunc = EQUAL, DepthWriteMask = ZERO
        meshDesc.label = "Film mediaFacade"
        meshDesc.fragmentFunction = psMediaFacade
        let facade = renderPipeline(meshDesc)

        // Refractive glass PSO (src/render/trilogy_renderer.cpp:2224-2236):
        //   pane = pd; pane.PS = m2_mesh_glass_ps;
        //   BlendEnable = FALSE, RenderTargetWriteMask = ALL (PSMainGlass refracts gSceneColorCopy/gSceneDepthCopy in-shader),
        //   DepthWriteMask = ALL, DepthFunc = LESS_EQUAL; CullMode = BACK (s.rasterGlass) or NONE for twoSided (s.rasterGlassTwoSided)
        meshDesc.label = "Film rasterGlass"
        meshDesc.fragmentFunction = psMainGlass
        let meshGlass = renderPipeline(meshDesc)

        let skyDesc = MTLRenderPipelineDescriptor()
        skyDesc.label = "Film sky"
        skyDesc.vertexFunction = vsSky
        skyDesc.fragmentFunction = psSky
        skyDesc.vertexDescriptor = nil
        skyDesc.rasterSampleCount = 1
        skyDesc.isAlphaToCoverageEnabled = false
        skyDesc.isAlphaToOneEnabled = false
        skyDesc.isRasterizationEnabled = true
        configureColorAttachments(skyDesc)
        skyDesc.depthAttachmentPixelFormat = .depth32Float
        skyDesc.stencilAttachmentPixelFormat = .invalid
        let sky = renderPipeline(skyDesc)

        // Orbital cutaway sky PSO (src/render/trilogy_renderer.cpp:2298-2302: DepthEnable = FALSE, DSVFormat = UNKNOWN)
        skyDesc.label = "Film orbitalSky"
        skyDesc.depthAttachmentPixelFormat = .invalid
        let orbitalSky = renderPipeline(skyDesc)

        // Depth-stencil states mirrored explicitly from src/render/trilogy_renderer.cpp:2135, 2204, 2297, 2300
        func makeDepthState(label: String, compare: MTLCompareFunction, write: Bool) throws -> MTLDepthStencilState {
            let dd = MTLDepthStencilDescriptor()
            dd.label = label
            dd.depthCompareFunction = compare
            dd.isDepthWriteEnabled = write
            guard let ds = device.makeDepthStencilState(descriptor: dd) else {
                throw PreviewError("Could not create depth-stencil state \(label).")
            }
            return ds
        }
        // Depth prepass: DepthEnable=TRUE, DepthWriteMask=ALL, DepthFunc=LESS_EQUAL (:2135)
        depthPrepassState = try makeDepthState(label: "Depth prepass LESS_EQUAL+WRITE", compare: .lessEqual, write: true)
        // Mesh opaque, cutout & facade: DepthEnable=TRUE, DepthWriteMask=ZERO, DepthFunc=EQUAL (:2204, :2219)
        meshEqualDepthState = try makeDepthState(label: "Mesh color EQUAL+NOWRITE", compare: .equal, write: false)
        // Glass refraction pass: DepthEnable=TRUE, DepthWriteMask=ALL, DepthFunc=LESS_EQUAL (:2227-2228)
        glassLessEqualWriteDepthState = try makeDepthState(label: "Glass LESS_EQUAL+WRITE", compare: .lessEqual, write: true)
        // Sky: DepthEnable=TRUE, DepthWriteMask=ZERO, DepthFunc=LESS_EQUAL (:2297)
        skyLessEqualDepthState = try makeDepthState(label: "Sky LESS_EQUAL+NOWRITE", compare: .lessEqual, write: false)
        // Orbital sky & post/present passes: DepthEnable=FALSE (:2300, m1_taipei_slice.cpp:1666, 3147)
        orbitalDepthState = try makeDepthState(label: "Orbital/Post ALWAYS+NOWRITE", compare: .always, write: false)

        // Post & present PSOs mirrored explicitly from src/render/m1_taipei_slice.cpp:1666-1768, 3147-3215
        func makePostPipeline(
            label: String,
            vertex: MTLFunction,
            fragment: MTLFunction,
            format: MTLPixelFormat,
            additive: Bool
        ) -> Background<MTLRenderPipelineState> {
            let pd = MTLRenderPipelineDescriptor()
            pd.label = label
            pd.vertexFunction = vertex
            pd.fragmentFunction = fragment
            pd.vertexDescriptor = nil
            pd.rasterSampleCount = 1
            pd.isAlphaToCoverageEnabled = false
            pd.isAlphaToOneEnabled = false
            pd.isRasterizationEnabled = true
            pd.depthAttachmentPixelFormat = .invalid
            pd.stencilAttachmentPixelFormat = .invalid
            for idx in 1..<8 {
                pd.colorAttachments[idx].pixelFormat = .invalid
                pd.colorAttachments[idx].isBlendingEnabled = false
                pd.colorAttachments[idx].writeMask = []
            }
            let c0 = pd.colorAttachments[0]!
            c0.pixelFormat = format
            c0.writeMask = .all
            if additive {
                // src/render/m1_taipei_slice.cpp:3154-3160 (psoBloomUpAdditive)
                c0.isBlendingEnabled = true
                c0.sourceRGBBlendFactor = .one
                c0.destinationRGBBlendFactor = .one
                c0.rgbBlendOperation = .add
                c0.sourceAlphaBlendFactor = .one
                c0.destinationAlphaBlendFactor = .zero
                c0.alphaBlendOperation = .add
            } else {
                c0.isBlendingEnabled = false
            }
            return renderPipeline(pd)
        }

        // psoParticles3D: RGBA16F SceneHDR, additive blend ONE+ONE (alpha ONE+ZERO), DepthEnable=FALSE (src/render/m1_taipei_slice.cpp:3154-3161, 3215-3217, 4470)
        let particlesRender = makePostPipeline(
            label: "Film PSLiveParticles",
            vertex: vsParticles,
            fragment: psParticles,
            format: .rgba16Float,
            additive: true)

        // psoBloomDown: RGBA16F, BlendEnable=FALSE (src/render/m1_taipei_slice.cpp:3207-3208)
        let bloomDown = makePostPipeline(
            label: "Film PSBloomDownsample",
            vertex: vsFullscreen,
            fragment: psBloomDown,
            format: .rgba16Float,
            additive: false)

        // psoBloomUpAdditive: RGBA16F, additive blend ONE+ONE (src/render/m1_taipei_slice.cpp:3210-3211)
        let bloomUp = makePostPipeline(
            label: "Film PSBloomUpsample",
            vertex: vsFullscreen,
            fragment: psBloomUp,
            format: .rgba16Float,
            additive: true)

        // psoCompositeCanvas: R10G10B10A2_UNORM (.rgb10a2Unorm), BlendEnable=FALSE (src/render/m1_taipei_slice.cpp:2141-2142, 3213-3214)
        let composite = makePostPipeline(
            label: "Film PSCompositeCanvas",
            vertex: vsComposite,
            fragment: psComposite,
            format: .rgb10a2Unorm,
            additive: false)

        // psoPresentClean / psoCaptureClean: 8-bit swapchain/capture (.bgra8Unorm), BlendEnable=FALSE (src/render/m1_taipei_slice.cpp:1749-1764)
        let present = makePostPipeline(
            label: "Film PSPresentLetterboxHud (clean)",
            vertex: vsFullscreen,
            fragment: psPresent,
            format: .bgra8Unorm,
            additive: false)

        // 3. Load & SHA-256-check shared .btex textures and .bmesh meshes via AssetCatalog.
        let catalog = try AssetCatalog(resourcesURL: resourcesURL, device: device, queue: queue)
        // The files do not depend on each other, so they are read, checked and uploaded side by side.
        func texture(_ name: String, asCubeArray: Bool = false) -> Background<LoadedTexture> {
            Background { try catalog.loadTexture(relativePath: "assets/textures/\(name).btex", asCubeArray: asCubeArray) }
        }
        // Except the three 58 MB surface maps: one after the other they reuse the same buffers, and side by side they
        // would leave the app about 200 MB larger.
        let surfaceMaps = Background {
            try ["pbr_albedo_alpha", "pbr_normal", "pbr_ormt"].map { name in
                try autoreleasepool { try catalog.loadTexture(relativePath: "assets/textures/\(name).btex").texture }
            }
        }
        let envHdr = texture("pbr_ibl_env")
        let roomFaces = texture("city_rooms")
        let msGgxLut = texture("ms_ggx_lut")
        let localProbes = texture("local_probes", asCubeArray: true)
        let height = texture("pbr_height")
        let meshStems = [
            "shanghai_trestle",
            "shenzhen_evtol",
            "taipei_101_hero",
            "taipei_basin_relief",
            "glass_orchid_hero",
            "enamel_cathedral",
            "microbial_sanctuary",
            "dawn_alcove"
        ]
        let meshFiles = meshStems.map { stem in
            Background { try catalog.parseMesh(relativePath: "assets/meshes/\(stem).bmesh") }
        }
        let evaluator = try BakedPhysicsEvaluator(catalog: catalog)
        try StartupTrace.span("baked physics") { try evaluator.preloadAll() }
        self.bakedEvaluator = evaluator

        // 320x180 RGBA16F Tensor substitute field (from src/render/m1_taipei_slice.cpp:4142-4165)
        let tensorDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: 320, height: 180, mipmapped: false)
        tensorDesc.storageMode = .private
        tensorDesc.usage = [.shaderRead, .shaderWrite]
        guard let tensorTex = device.makeTexture(descriptor: tensorDesc) else {
            throw PreviewError("Could not allocate film tensorField texture.")
        }
        tensorTex.label = "Film tensorField"
        tensorFieldTex = tensorTex

        // Placeholder textures for PSPresentLetterboxHud unbound slots (src/render/m1_taipei_slice.cpp:1947-1951, 3285-3295):
        //   t2 gCodecDecodedTex (RGBA8_UNORM; unused when codecHwTexValid==0 -> sampleShaderCodecSubstitute)
        //   t3 gUiTextTex (R8_UNORM null SRV in English / clean mode when gHudFlags bits 16..17 are 0)
        let codecDummyDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        codecDummyDesc.storageMode = .private
        codecDummyDesc.usage = [.shaderRead]
        let uiTextDummyDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r8Unorm, width: 1, height: 1, mipmapped: false)
        uiTextDummyDesc.storageMode = .private
        uiTextDummyDesc.usage = [.shaderRead]
        guard let codecDummy = device.makeTexture(descriptor: codecDummyDesc),
              let uiTextDummy = device.makeTexture(descriptor: uiTextDummyDesc) else {
            throw PreviewError("Could not allocate present-pass placeholder textures.")
        }
        codecDummy.label = "Film black pixel (codec and bloom)"
        uiTextDummy.label = "Film gUiTextTex placeholder"
        blackTexture = codecDummy
        dummyUiTextTex = uiTextDummy

        // All 8 committed .bmesh files, checked through AssetCatalog (SHA-256 + 64 B vertex stride check)
        // matching Vertex {p@0, n@16, uv@32, tangent@48} in docs/shader-reflection/m2-mesh-vs.json and film_core.h:210-214.
        let meshes = try meshFiles.map { try $0.value() }
        defer { withExtendedLifetime(meshes) {} }
        for (stem, mesh) in zip(meshStems, meshes) where mesh.view.vertex_stride != 64 {
            throw PreviewError("Mesh \(stem) vertex stride is \(mesh.view.vertex_stride), expected 64 B.")
        }
        let bmeshViews = meshes.map(\.view)

        // Assemble unified vertex/index/meshFirstIndices/cityLights/mediaFacades buffers (trilogy_renderer.cpp:1454-1870)
        var staticBufs = BooFilmStaticBuffers()
        var sceneErr = [CChar](repeating: 0, count: 256)
        let rawScene: OpaquePointer? = StartupTrace.span("scene geometry assembly") { bmeshViews.withUnsafeBufferPointer { viewsPtr in
            boo_film_scene_create(viewsPtr.baseAddress, UInt32(viewsPtr.count), true, &staticBufs, &sceneErr, sceneErr.count)
        } }
        guard let rawScene else {
            throw PreviewError("boo_film_scene_create failed: \(String(cString: sceneErr))")
        }
        self.sceneOwner = SceneOwner(rawScene)
        self.sceneStatic = staticBufs

        guard staticBufs.vertex_stride == 64,
              staticBufs.city_light_stride == 48,
              staticBufs.geometry != nil,
              staticBufs.first_index_count > 0,
              let vPtr = staticBufs.vertices,
              let iPtr = staticBufs.indices,
              let fPtr = staticBufs.first_indices,
              let lPtr = staticBufs.city_lights,
              let cPtr = staticBufs.city_light_cells else {
            throw PreviewError("Invalid static buffers returned by boo_film_scene_create.")
        }

        let staticStart = DispatchTime.now().uptimeNanoseconds
        let vbBytes = Int(staticBufs.vertex_count) * Int(staticBufs.vertex_stride)
        let ibBytes = Int(staticBufs.index_count) * MemoryLayout<UInt32>.stride
        let fbBytes = Int(staticBufs.first_index_count) * MemoryLayout<UInt32>.stride
        let lbBytes = max(48, Int(staticBufs.city_light_count) * Int(staticBufs.city_light_stride))
        let cbBytes = Int(staticBufs.city_light_cell_count) * MemoryLayout<UInt32>.stride

        let sirenBytes = Int(TaipeiSirenHalfWords) * MemoryLayout<UInt16>.stride
        let particleBufBytes = Self.maxSubParticles * 32 // GpuLiveParticle = 32 B

        // All static buffers live in .storageModePrivate; per-frame deforming cloth patches (wind_banner /
        // canopy_cloth, trilogy_renderer.cpp:889-917) stage into a 3-slot ring buffer and copy via GPU blit.
        guard let vbStage = device.makeBuffer(bytes: vPtr, length: vbBytes, options: .storageModeShared),
              let ibStage = device.makeBuffer(bytes: iPtr, length: ibBytes, options: .storageModeShared),
              let fbStage = device.makeBuffer(bytes: fPtr, length: fbBytes, options: .storageModeShared),
              let lbStage = device.makeBuffer(bytes: lPtr, length: lbBytes, options: .storageModeShared),
              let cbStage = device.makeBuffer(bytes: cPtr, length: cbBytes, options: .storageModeShared),
              let sirenStage = device.makeBuffer(length: sirenBytes, options: .storageModeShared),
              let vb = device.makeBuffer(length: vbBytes, options: .storageModePrivate),
              let ib = device.makeBuffer(length: ibBytes, options: .storageModePrivate),
              let fb = device.makeBuffer(length: fbBytes, options: .storageModePrivate),
              let lb = device.makeBuffer(length: lbBytes, options: .storageModePrivate),
              let cb = device.makeBuffer(length: cbBytes, options: .storageModePrivate),
              let sirenBuf = device.makeBuffer(length: sirenBytes, options: .storageModePrivate),
              let verBuf = device.makeBuffer(length: 64, options: .storageModePrivate) else {
            throw PreviewError("Could not allocate film static Metal buffers.")
        }
        taipeiSirenWeights(sirenStage.contents().assumingMemoryBound(to: UInt16.self))
        var pRing: [MTLBuffer] = []
        for slot in 0..<Self.frameRingSlots {
            guard let pBuf = device.makeBuffer(length: particleBufBytes, options: .storageModePrivate) else {
                throw PreviewError("Could not allocate film live particle buffer [\(slot)].")
            }
            pBuf.label = "Film GpuLiveParticle [\(slot)]"
            pRing.append(pBuf)
        }
        vb.label = "Film vertices (64B)"
        ib.label = "Film indices"
        fb.label = "Film meshFirstIndices"
        lb.label = "Film gCityLights"
        cb.label = "Film gCityLightCells"
        sirenBuf.label = "Film SIREN64 weights"
        verBuf.label = "Film verified counters"

        guard let uploadCmd = queue.makeCommandBuffer(),
              let blit = uploadCmd.makeBlitCommandEncoder() else {
            throw PreviewError("Could not create film static buffer blit encoder.")
        }
        blit.label = "Upload film static buffers"
        blit.copy(from: vbStage, sourceOffset: 0, to: vb, destinationOffset: 0, size: vbBytes)
        blit.copy(from: ibStage, sourceOffset: 0, to: ib, destinationOffset: 0, size: ibBytes)
        blit.copy(from: fbStage, sourceOffset: 0, to: fb, destinationOffset: 0, size: fbBytes)
        blit.copy(from: lbStage, sourceOffset: 0, to: lb, destinationOffset: 0, size: lbBytes)
        blit.copy(from: cbStage, sourceOffset: 0, to: cb, destinationOffset: 0, size: cbBytes)
        blit.copy(from: sirenStage, sourceOffset: 0, to: sirenBuf, destinationOffset: 0, size: sirenBytes)
        for pBuf in pRing {
            blit.fill(buffer: pBuf, range: 0..<particleBufBytes, value: 0)
        }
        blit.fill(buffer: verBuf, range: 0..<64, value: 0)
        let onePixelSize = MTLSize(width: 1, height: 1, depth: 1)
        let zeroTexOrigin = MTLOrigin(x: 0, y: 0, z: 0)
        blit.copy(from: verBuf, sourceOffset: 0, sourceBytesPerRow: 4, sourceBytesPerImage: 4,
                  sourceSize: onePixelSize, to: codecDummy, destinationSlice: 0, destinationLevel: 0,
                  destinationOrigin: zeroTexOrigin)
        blit.copy(from: verBuf, sourceOffset: 0, sourceBytesPerRow: 1, sourceBytesPerImage: 1,
                  sourceSize: onePixelSize, to: uiTextDummy, destinationSlice: 0, destinationLevel: 0,
                  destinationOrigin: zeroTexOrigin)
        blit.endEncoding()
        uploadCmd.commit()
        uploadCmd.waitUntilCompleted()
        guard uploadCmd.status == .completed else {
            throw PreviewError("Film static buffer upload failed: \(String(describing: uploadCmd.error))")
        }
        StartupTrace.record("scene buffer upload", since: staticStart)

        self.vertexBuffer = vb
        self.indexBuffer = ib
        self.firstIndicesBuffer = fb
        self.cityLightsBuffer = lb
        self.cityLightCellsBuffer = cb
        self.verifiedBuffer = verBuf
        self.sirenWeightsBuffer = sirenBuf
        self.particleBuffers = pRing

        let initialInstCap = 4096
        let initialDeformBytes = 131072
        var instRing: [MTLBuffer] = []
        var deformRing: [MTLBuffer] = []
        for slot in 0..<Self.frameRingSlots {
            guard let instBuf = device.makeBuffer(length: initialInstCap * 112, options: .storageModeShared),
                  let defBuf = device.makeBuffer(length: initialDeformBytes, options: .storageModeShared) else {
                throw PreviewError("Could not allocate film per-frame ring buffers.")
            }
            instBuf.label = "Film sceneInstances [\(slot)]"
            defBuf.label = "Film deformStaging [\(slot)]"
            instRing.append(instBuf)
            deformRing.append(defBuf)
        }
        self.instanceBuffers = instRing
        self.instanceBufferCapacities = Array(repeating: initialInstCap, count: Self.frameRingSlots)
        self.deformStagingBuffers = deformRing
        self.deformStagingCapacities = Array(repeating: initialDeformBytes, count: Self.frameRingSlots)

        // 4. Static samplers mirrored explicitly from src/render/trilogy_renderer.cpp:2096-2127
        func makeSampler(
            label: String,
            sAddr: MTLSamplerAddressMode,
            tAddr: MTLSamplerAddressMode,
            rAddr: MTLSamplerAddressMode,
            maxAniso: Int,
            lodBias: Float
        ) throws -> MTLSamplerState {
            let sd = MTLSamplerDescriptor()
            sd.label = label
            sd.minFilter = .linear
            sd.magFilter = .linear
            sd.mipFilter = .linear
            sd.sAddressMode = sAddr
            sd.tAddressMode = tAddr
            sd.rAddressMode = rAddr
            sd.maxAnisotropy = maxAniso
            sd.lodBias = lodBias
            sd.lodMinClamp = 0.0
            sd.lodMaxClamp = .greatestFiniteMagnitude
            sd.compareFunction = .never
            sd.borderColor = .transparentBlack
            sd.normalizedCoordinates = true
            guard let st = device.makeSamplerState(descriptor: sd) else {
                throw PreviewError("Could not create static sampler \(label).")
            }
            return st
        }

        // s0: linearClamp (src/render/trilogy_renderer.cpp:2097-2101)
        linearClampSampler = try makeSampler(
            label: "s0 linearClamp",
            sAddr: .clampToEdge, tAddr: .clampToEdge, rAddr: .clampToEdge,
            maxAniso: 1, lodBias: 0.0)
        // s1: anisoWrap (src/render/trilogy_renderer.cpp:2103-2109: ANISOTROPIC, WRAP, MipLODBias=-0.25, MaxAnisotropy=16)
        anisoWrapSampler = try makeSampler(
            label: "s1 anisoWrap",
            sAddr: .repeat, tAddr: .repeat, rAddr: .repeat,
            maxAniso: 16, lodBias: -0.25)
        // s2: equirectSampler (src/render/trilogy_renderer.cpp:2111-2117: LINEAR, U=WRAP, V=CLAMP, W=CLAMP)
        equirectSampler = try makeSampler(
            label: "s2 equirectSampler",
            sAddr: .repeat, tAddr: .clampToEdge, rAddr: .clampToEdge,
            maxAniso: 1, lodBias: 0.0)
        // s3: linearWrap (src/render/trilogy_renderer.cpp:2121-2126: LINEAR, WRAP, MipLODBias=+0.25)
        linearWrapSampler = try makeSampler(
            label: "s3 linearWrap",
            sAddr: .repeat, tAddr: .repeat, rAddr: .repeat,
            maxAniso: 1, lodBias: 0.25)

        // 5. Wait for the textures and the pipelines started above.
        // Shared PBR .btex assets (see src/render/trilogy_renderer.cpp)
        let maps = try surfaceMaps.value()
        albedoAlphaTex = maps[0]
        normalTex = maps[1]
        ormtTex = maps[2]
        envHdrTex = try envHdr.value().texture
        roomFacesTex = try roomFaces.value().texture
        msGgxLutTex = try msGgxLut.value().texture
        localProbesTex = try localProbes.value().texture
        let heightMap = try height.value()
        guard heightMap.pixelFormat == .bc4_rUnorm, heightMap.width == 256, heightMap.height == 256,
              heightMap.arraySize == 5, heightMap.mipCount == 9 else {
            throw PreviewError("Invalid surface relief texture layout.")
        }
        heightTex = heightMap.texture
        if let pipeline = try? sirenTensor?.value(), pipeline.threadExecutionWidth == 32 {
            sirenTensorPipeline = pipeline
        } else {
            sirenTensorPipeline = nil
        }
        sirenScalarPipeline = try sirenScalar.value()
        tensorSubPipeline = try tensorSub.value()
        particlesSubPipeline = try particlesSub.value()
        depthOpaquePipeline = try depthOpaque.value()
        depthCutoutPipeline = try depthCutout.value()
        meshOpaquePipeline = try meshOpaque.value()
        meshCutoutPipeline = try meshCutout.value()
        facadePipeline = try facade.value()
        meshGlassPipeline = try meshGlass.value()
        skyPipeline = try sky.value()
        orbitalSkyPipeline = try orbitalSky.value()
        particlesRenderPipeline = try particlesRender.value()
        bloomDownPipeline = try bloomDown.value()
        bloomUpPipeline = try bloomUp.value()
        compositePipeline = try composite.value()
        presentPipeline = try present.value()
    }

    /// `measured` is false in the modes whose frames are never timed, ray tracing and interpolation: nothing there
    /// could step a scene back down, so a cut must not give it full size again.
    func beginLiveFrame(sceneID: String, outputHeight: Int, measured: Bool = true) -> BudgetFrame? {
        let key = budgetKey(sceneID, outputHeight)
        let automatic = measured && renderHeightLimit == nil && useMetalFX && supportsMetalFXSpatial
        budgetLock.lock()
        defer { budgetLock.unlock() }
        return automaticBudget.beginFrame(for: key, automatic: automatic)
    }

    func recordMeasuredGpuTime(_ frame: BudgetFrame, gpuMs: Double) {
        budgetLock.lock()
        defer { budgetLock.unlock() }
        _ = automaticBudget.record(gpuMs, for: frame)
    }

    func resetLiveBudgetForGate() {
        budgetLock.lock()
        defer { budgetLock.unlock() }
        automaticBudget = AutomaticResolutionBudget()
    }

    /// Records a synchronous gate or profile time for `sceneID` and automatically steps that scene's internal
    /// render height down with MetalFX spatial scaling whenever its rolling p95 exceeds `metalFXPromotionMs`:
    /// - With Metal 4 tensors: 1440p -> 1080p + MetalFX
    /// - Without Metal 4 tensors (scalar path): 1080p ceiling -> 900p + MetalFX
    /// Returns true if this call newly stepped down `sceneID`.
    @discardableResult
    func recordMeasuredGpuTime(sceneID: String, outputHeight: Int, gpuMs: Double) -> Bool {
        guard renderHeightLimit == nil, useMetalFX, supportsMetalFXSpatial else { return false }
        let key = budgetKey(sceneID, outputHeight)
        budgetLock.lock()
        defer { budgetLock.unlock() }
        return offscreenBudget.record(gpuMs, for: offscreenBudget.frame(for: key))
    }

    private func internalHeightCap(for sceneID: String, outputHeight: Int) -> Int {
        let key = budgetKey(sceneID, outputHeight)
        budgetLock.lock()
        defer { budgetLock.unlock() }
        if automaticBudget.sceneID == nil { return offscreenBudget.heightCap(for: key) }
        return automaticBudget.heightCap(for: key)
    }

    /// Exercise the live policy without changing the preview's measured caps.
    static func verifyAutomaticResolutionBudget() throws {
        var budget = AutomaticResolutionBudget()
        let tensor = BudgetKey(sceneID: "test", tensor: true, outputHeight: 1440)
        let smaller = BudgetKey(sceneID: "test", tensor: true, outputHeight: 1200)
        let scalar = BudgetKey(sceneID: "test", tensor: false, outputHeight: 1440)
        let shaded = BudgetKey(sceneID: "test", tensor: true, outputHeight: 1440, shading: true)
        let learning = BudgetKey(sceneID: "test", tensor: true, outputHeight: 1440, cache: true)
        let temporal = BudgetKey(sceneID: "test", tensor: true, outputHeight: 1440, temporal: true)
        let other = BudgetKey(sceneID: "other", tensor: true, outputHeight: 1440)

        func record(_ ms: Double, for key: BudgetKey) -> Bool {
            guard let frame = budget.beginFrame(for: key) else { return false }
            return budget.record(ms, for: frame)
        }

        // Five cold frames, then at most one spike in any 30-frame window.
        for i in 0..<65 {
            let ms = i <= 5 || i == 35 ? 80.0 : 14.0
            guard !record(ms, for: tensor) else { throw PreviewError("Auto scaled on a single spike") }
        }
        // A fresh height and caustics path must each warm up and measure independently.
        for i in 1...30 {
            for key in [smaller, scalar, shaded, learning, temporal] {
                guard record(19, for: key) == (i == 25) else {
                    throw PreviewError("Auto scaled at the wrong sample for \(key)")
                }
            }
        }
        guard budget.heightCap(for: smaller) == 1080, budget.heightCap(for: scalar) == 900,
              budget.heightCap(for: shaded) == 1080, budget.heightCap(for: learning) == 1080,
              budget.heightCap(for: temporal) == 1080, budget.heightCap(for: tensor) == 1440 else {
            throw PreviewError("Auto leaked a cap across output heights, shading or caustics paths")
        }
        // The spike at 35 just aged out. Two new slow frames should now move p95 above 14 ms.
        guard !record(19, for: tensor), record(19, for: tensor),
              budget.heightCap(for: tensor) == 1080, budget.heightCap(for: other) == 1440 else {
            throw PreviewError("Auto rolling p95 or scene isolation failed")
        }
        // Scaled frames that would still be too slow at full size keep the cap when the scene comes back.
        func visit(_ ms: Double) {
            _ = budget.beginFrame(for: other)
            for _ in 0..<40 { _ = record(ms, for: tensor) }
        }
        visit(9)
        visit(9)
        guard budget.heightCap(for: tensor) == 1080 else { throw PreviewError("Auto went back to a size it cannot hold") }
        // Cheap ones earn full size again at the next cut, never in the middle of a shot, and only twice.
        visit(6)
        _ = record(6, for: shaded)
        _ = record(6, for: tensor)
        guard budget.heightCap(for: tensor) == 1080 else { throw PreviewError("Auto changed size inside a shot") }
        // Nor when the cut came while the window was too small to measure and the window then grew.
        _ = record(10, for: other)
        _ = budget.beginFrame(for: BudgetKey(sceneID: "test", tensor: true, outputHeight: 1080))
        _ = record(6, for: tensor)
        guard budget.heightCap(for: tensor) == 1080 else { throw PreviewError("Auto took a growing window for a cut") }
        _ = record(10, for: other)
        _ = budget.beginFrame(for: tensor, automatic: false)
        _ = record(6, for: tensor)
        guard budget.heightCap(for: tensor) == 1080 else { throw PreviewError("Auto took re-enabling scaling for a cut") }
        for retry in 1...3 {
            let scaled = budget.frame(for: tensor)
            _ = budget.beginFrame(for: other)
            guard let first = budget.beginFrame(for: tensor),
                  budget.heightCap(for: tensor) == (retry <= 2 ? 1440 : 1080) else {
                throw PreviewError("Auto retry \(retry) of full size went wrong")
            }
            // Five full-size frames to warm up, then twenty to judge by.
            for i in 1...25 {
                // Late scaled frames must count toward neither warm-up nor p95.
                if retry <= 2 && (i == 2 || i == 7) { _ = budget.record(6, for: scaled) }
                let changed = i == 1 ? budget.record(19, for: first) : record(19, for: tensor)
                guard changed == (retry <= 2 && i == 25) else {
                    throw PreviewError("Auto judged retry \(retry) at frame \(i)")
                }
            }
            for _ in 0..<40 { _ = record(19, for: tensor) }
            guard budget.heightCap(for: tensor) == 1080 else { throw PreviewError("Auto kept a size it cannot hold") }
            for _ in 0..<40 { _ = record(6, for: tensor) }
        }
        print("PASS: Auto resolution warmup, single spike, sustained load, return to full size, scene, cache, shading, temporal, tensor and output height isolation")
    }

    func resolutionPlan(outputWidth: Int, outputHeight: Int, sceneID: String) -> InternalResolutionPlan {
        let targetHeight: Int
        if let limit = renderHeightLimit, limit > 0 {
            targetHeight = min(outputHeight, limit)
        } else if outputHeight <= 1080 {
            return .native(width: outputWidth, height: outputHeight)
        } else if !usesMetal4TensorCaustics {
            // Below GPU family 10 (or --no-tensor): enforce <= 1080p internal ceiling
            // (and allow measured-cost step to 900p when MetalFX is enabled).
            let cap = useMetalFX ? internalHeightCap(for: sceneID, outputHeight: outputHeight) : 1080
            targetHeight = min(1080, cap)
        } else if useMetalFX && supportsMetalFXSpatial {
            targetHeight = internalHeightCap(for: sceneID, outputHeight: outputHeight)
        } else {
            targetHeight = outputHeight
        }

        if targetHeight >= outputHeight {
            return .native(width: outputWidth, height: outputHeight)
        }
        let rawWidth = max(2, (outputWidth * targetHeight + outputHeight / 2) / outputHeight)
        let scaledWidth = min(outputWidth, (rawWidth + 1) & ~1)
        // The HUD offers at most a 2× upscale on each axis. Spatial scaler
        // creation still determines whether the device accepts this exact pair.
        let withinRange = renderHeightLimit == nil || (2 * scaledWidth >= outputWidth && 2 * targetHeight >= outputHeight)
        let rejected = failedSpatialSize.map { $0 == (scaledWidth, targetHeight, outputWidth, outputHeight) } ?? false
        if useMetalFX && supportsMetalFXSpatial && withinRange && !rejected {
            return .scaledMetalFX(width: scaledWidth, height: targetHeight,
                                  outWidth: outputWidth, outHeight: outputHeight)
        }
        return .scaledPresent(width: scaledWidth, height: targetHeight,
                              outWidth: outputWidth, outHeight: outputHeight)
    }

    func resolutionModeTag(outputWidth: Int, outputHeight: Int, sceneID: String) -> String {
        switch resolutionPlan(outputWidth: outputWidth, outputHeight: outputHeight, sceneID: sceneID) {
        case .native(_, let h):
            return "\(h)p"
        case .scaledMetalFX(_, let inH, _, let outH):
            return "\(inH)p->\(outH)p MetalFX"
        case .scaledPresent(_, let inH, _, let outH):
            return "\(inH)p->\(outH)p CatmullRom"
        }
    }

    private func ensureSpatialScaler(
        inputWidth: Int,
        inputHeight: Int,
        outputWidth: Int,
        outputHeight: Int
    ) throws -> MetalFXSpatialState {
        if let existing = spatialState,
           existing.inputWidth == inputWidth,
           existing.inputHeight == inputHeight,
           existing.outputWidth == outputWidth,
           existing.outputHeight == outputHeight {
            return existing
        }
        let desc = MTLFXSpatialScalerDescriptor()
        desc.inputWidth = inputWidth
        desc.inputHeight = inputHeight
        desc.outputWidth = outputWidth
        desc.outputHeight = outputHeight
        desc.colorTextureFormat = .rgb10a2Unorm
        desc.outputTextureFormat = .rgb10a2Unorm
        desc.colorProcessingMode = .perceptual
        guard let scaler = desc.makeSpatialScaler(device: device) else {
            throw PreviewError("Could not create MTLFXSpatialScaler (\(inputWidth)x\(inputHeight) -> \(outputWidth)x\(outputHeight)).")
        }
        let outDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgb10a2Unorm, width: outputWidth, height: outputHeight, mipmapped: false)
        outDesc.storageMode = .private
        outDesc.usage = MTLTextureUsage([.shaderRead]).union(scaler.outputTextureUsage)
        #if BOO_FILM_TEMPORAL
        // Share the RGB10 destination with temporal MetalFX, including the
        // clean receiver and gate readback. Only one scaler writes per draw.
        if supportsTemporal { outDesc.usage.formUnion([.shaderWrite, .renderTarget]) }
        #endif
        guard let outTex = device.makeTexture(descriptor: outDesc) else {
            throw PreviewError("Could not allocate MetalFX spatial output texture (\(outputWidth)x\(outputHeight)).")
        }
        outTex.label = "Film CanvasClean MetalFX"
        let created = MetalFXSpatialState(
            inputWidth: inputWidth,
            inputHeight: inputHeight,
            outputWidth: outputWidth,
            outputHeight: outputHeight,
            scaler: scaler,
            outputTexture: outTex)
        spatialState = created
        return created
    }

    // MARK: Receiver geometry (opt-in ray atlas)

    /// Immutable-geometry atlas over the production vertex/index/meshFirstIndices buffers.
    func makeReceiverAtlas() throws -> FilmRayReceiverAtlas {
        try FilmRayReceiverAtlas(
            device: device, vertexBuffer: vertexBuffer, indexBuffer: indexBuffer,
            firstIndicesBuffer: firstIndicesBuffer,
            vertexCount: Int(sceneStatic.vertex_count), indexCount: Int(sceneStatic.index_count),
            firstIndices: Array(UnsafeBufferPointer(start: sceneStatic.first_indices, count: Int(sceneStatic.first_index_count))),
            geometry: Array(UnsafeBufferPointer(start: sceneStatic.geometry, count: Int(sceneStatic.first_index_count))),
            cpuVertices: sceneStatic.vertices!, cpuIndices: sceneStatic.indices!)
    }

    /// Explicit opt-in to ray lighting in the production color pass. Never called by the default app path.
    /// Loads and verifies the converted material library, builds the three fragment pipelines against the
    /// production vertex functions, and starts the background BLAS catalogue build. Frames use raster until the
    /// catalogue is published, and whenever a frame's ray scene is unavailable or inconsistent.
    @discardableResult
    func enableRayLighting(libraryURL: URL, conversionURL: URL) throws -> FilmRayLighting {
        let ray = try makeDemoRays(libraryURL: libraryURL, conversionURL: conversionURL)
        installDemoRays(ray)
        return ray
    }

    /// Safe to prepare off the draw thread. This reads only immutable scene data
    /// and the new atlas builds from its own vertex copy on a dedicated queue.
    func makeDemoRays(libraryURL: URL, conversionURL: URL) throws -> FilmRayLighting {
        let filmLibrary = try device.makeLibrary(URL: resourcesURL.appendingPathComponent("film.metallib"))
        var vertexFunctions: [String: MTLFunction] = [:]
        for name in ["VSMain", "VSSky"] {
            guard let fn = filmLibrary.makeFunction(name: name) else { throw PreviewError("film.metallib is missing '\(name)'.") }
            vertexFunctions[name] = fn
        }
        let atlas = try StartupTrace.span("ray atlas tables") { try makeReceiverAtlas() }
        let ray = try FilmRayLighting.make(device: device, vertexFunctions: vertexFunctions, atlas: atlas,
                                           libraryURL: libraryURL, conversionURL: conversionURL)
        atlas.startPreparation()
        #if BOO_FILM_FOG
        // The scene ray worker can compile these while the BLAS build runs.
        // Failure of optional fog must leave ordinary ray lighting usable.
        do { ray.fog = try FilmFog(device: device, resources: resourcesURL) }
        catch { NSLog("Using analytic fog: %@", String(describing: error)) }
        #endif
        return ray
    }

    /// Publish the configured pipelines only on the draw thread, between frames.
    func installDemoRays(_ ray: FilmRayLighting?) {
        resetHistory()
        rayLighting = ray
    }

    func disableRayLighting() { installDemoRays(nil) }

    /// The film-library companion of the authored raster `PSMain` and the binding tables it is verified against, or nil when
    /// the library or the manifest does not carry it (a mixed-coverage frame then fails closed to the unsplit path).
    func splitRasterCompanionSource() -> FilmRayLighting.SplitRasterCompanionSource? {
        guard let library = try? device.makeLibrary(URL: resourcesURL.appendingPathComponent("film.metallib")),
              let function = library.makeFunction(name: "PSMainSplitRaster"),
              let companion = bindings.stages["m2-mesh-ps-split-raster"], let original = bindings.stages["m2-mesh-ps"] else { return nil }
        func slots(_ s: FilmBindingsManifest.StageBindings) -> FilmRayLighting.Slots {
            var r = FilmRayLighting.Slots()
            r.buffers = s.buffers; r.textures = s.textures; r.samplers = s.samplers
            return r
        }
        return .init(function: function, companion: slots(companion), original: slots(original),
                     sceneBytes: MemoryLayout<BooFilmSceneConstants>.size, drawBytes: MemoryLayout<FilmMetalDrawUniforms>.size)
    }

    var receiverGeometryCount: UInt32 { sceneStatic.first_index_count }

    /// CPU copies of the static geometry, for oracles only.
    var receiverCPU: (vertices: UnsafeRawPointer, indices: UnsafePointer<UInt32>, firstIndices: UnsafePointer<UInt32>,
                      geometry: UnsafePointer<BooFilmGeometryInfo>) {
        (sceneStatic.vertices!, sceneStatic.indices!, sceneStatic.first_indices!, sceneStatic.geometry!)
    }

    struct EmptyReceiverFrame: Error { let seconds: Double }

    /// The exact instance table the raster path would upload for this film time, in a fresh shared buffer.
    func receiverFrame(filmSeconds: Double, edition: FilmEdition, width: Int = 1920, height: Int = 1080, rayOnly: Bool = false)
        throws -> (view: BooFilmFrameView, instances: MTLBuffer) {
        let view = try prepareFrameView(filmSeconds: filmSeconds, width: width, height: height, edition: edition, rayOnly: rayOnly)
        guard view.instance_stride == 112 else {
            throw PreviewError("Receiver instance stride \(view.instance_stride) at \(filmSeconds)s, expected 112.")
        }
        guard view.instance_count > 0 else { throw EmptyReceiverFrame(seconds: filmSeconds) }
        guard let table = view.instances,
              let buffer = device.makeBuffer(bytes: table, length: Int(view.instance_count) * 112,
                                             options: .storageModeShared) else {
            throw PreviewError("Receiver frame has no usable instance table at \(filmSeconds)s.")
        }
        buffer.label = "Film receiver sceneInstances"
        return (view, buffer)
    }

    /// Evaluates the baked physics and the production film scene for one film time. The returned view's
    /// pointers (instances, batches, deform patches) stay valid only until the next prepare call.
    private func prepareFrameView(filmSeconds: Double, width: Int, height: Int, edition: FilmEdition, rayOnly: Bool = false,
                                  live: FilmLiveControls? = nil) throws -> BooFilmFrameView {
        let editionCode: UInt32 = (edition == .midnight) ? 1 : 0
        var liveC = live?.cStruct
        let moodIris = withOptionalPointer(to: &liveC) { boo_film_evaluate_mood_iris_live(filmSeconds, editionCode, filmSeed, $0) }
        // Baked physics follows the same clamp as the Windows renderer (cityFlightMotion(reducedFlash, motionScale)).
        let bakedFrame = try bakedEvaluator.evaluateFrame(
            filmSeconds: Float(filmSeconds),
            moodIrisAngle: moodIris,
            motionScale: live?.bakedMotion ?? 1.0,
            tensorSolo: false)

        let caseRows = bakedFrame.parcelCaseTransform.affineRows12
        let lineRows = bakedFrame.parcelLineTransform.affineRows12
        let damperRows = bakedFrame.taipeiDamperWorldTransform.affineRows12
        var irisRows: [Float] = []
        irisRows.reserveCapacity(48)
        for m in bakedFrame.irisVaneWorldTransforms {
            irisRows.append(contentsOf: m.affineRows12)
        }
        var bannerXYZ: [Float] = []
        bannerXYZ.reserveCapacity(bakedFrame.windBannerVertices.count * 3)
        for v in bakedFrame.windBannerVertices {
            bannerXYZ.append(v.x); bannerXYZ.append(v.y); bannerXYZ.append(v.z)
        }
        var canopyXYZ: [Float] = []
        canopyXYZ.reserveCapacity(bakedFrame.canopyClothVertices.count * 3)
        for v in bakedFrame.canopyClothVertices {
            canopyXYZ.append(v.x); canopyXYZ.append(v.y); canopyXYZ.append(v.z)
        }

        var frameView = BooFilmFrameView()
        let ok: Bool = bannerXYZ.withUnsafeBufferPointer { bannerPtr in
            canopyXYZ.withUnsafeBufferPointer { canopyPtr in
                var inputs = BooFilmBakedFrameInputs()
                withUnsafeMutableBytes(of: &inputs.parcel_case_rows) { dst in
                    caseRows.withUnsafeBytes { src in dst.copyMemory(from: src) }
                }
                withUnsafeMutableBytes(of: &inputs.parcel_line_rows) { dst in
                    lineRows.withUnsafeBytes { src in dst.copyMemory(from: src) }
                }
                withUnsafeMutableBytes(of: &inputs.taipei_damper_world_rows) { dst in
                    damperRows.withUnsafeBytes { src in dst.copyMemory(from: src) }
                }
                withUnsafeMutableBytes(of: &inputs.iris_vane_world_rows) { dst in
                    irisRows.withUnsafeBytes { src in dst.copyMemory(from: src) }
                }
                inputs.wind_banner_xyz = bannerPtr.baseAddress
                inputs.wind_banner_float_count = UInt32(bannerPtr.count)
                inputs.wind_banner_active = bakedFrame.windBannerActive
                inputs.canopy_cloth_xyz = canopyPtr.baseAddress
                inputs.canopy_cloth_float_count = UInt32(canopyPtr.count)
                inputs.canopy_cloth_active = bakedFrame.canopyClothActive

                // Card R-c: full raster passes including glass (include_glass=true) and media facades (include_facade=true)
                return withOptionalPointer(to: &liveC) { livePtr in
                    boo_film_scene_prepare_frame_live(
                        sceneHandle,
                        filmSeconds,
                        UInt32(width),
                        UInt32(height),
                        editionCode,
                        filmSeed,
                        true,
                        true,
                        rayOnly,
                        &inputs,
                        livePtr,
                        rayLighting?.traceGlass == true,
                        &frameView)
                }
            }
        }
        guard ok else {
            throw PreviewError("boo_film_scene_prepare_frame failed at \(filmSeconds)s.")
        }
        return frameView
    }

    @discardableResult
    func encode(
        _ command: MTLCommandBuffer,
        to outputPass: MTLRenderPassDescriptor,
        filmSeconds: Double,
        sceneID: String,
        edition: FilmEdition,
        flipVertical: Bool = false,
        showPresentOverlay: Bool = false,
        codecHijackActive: Bool = false,
        live: FilmLiveControls? = nil,
        canonical: Bool = true,
        captureClean: ((MTLTexture) throws -> Void)? = nil
    ) throws -> MTLTexture {
        guard let destination = outputPass.colorAttachments[0].texture else {
            throw PreviewError("FilmMeshRenderer requires a destination texture.")
        }
        let destWidth = destination.width
        let destHeight = destination.height
        // 16:9 letterbox rectangle inside destination target (src/render/m1_scene.cpp:359-387; m1_taipei_slice.cpp:4732)
        let lb = boo_film_letterbox_16x9(UInt32(destWidth), UInt32(destHeight))
        let outputCanvasWidth = max(1, Int(lb.width.rounded()))
        let outputCanvasHeight = max(1, Int(lb.height.rounded()))

        let plan = resolutionPlan(outputWidth: outputCanvasWidth, outputHeight: outputCanvasHeight, sceneID: sceneID)
        let width: Int
        let height: Int
        var activeSpatialFX: MetalFXSpatialState?
        var extraCleanUsage: MTLTextureUsage = []
        switch plan {
        case .native(let w, let h):
            width = w
            height = h
        case .scaledMetalFX(let inW, let inH, let outW, let outH):
            width = inW
            height = inH
            do {
                let fx = try ensureSpatialScaler(inputWidth: inW, inputHeight: inH, outputWidth: outW, outputHeight: outH)
                activeSpatialFX = fx
                extraCleanUsage = fx.scaler.colorTextureUsage
            } catch {
                // No pass has started. Use the same canvas with the normal
                // Catmull-Rom presentation path and report its actual size.
                failedSpatialSize = (inW, inH, outW, outH)
                NSLog("MetalFX unavailable, using Catmull-Rom: %@", String(describing: error))
            }
        case .scaledPresent(let inW, let inH, _, _):
            width = inW
            height = inH
        }

        if targets?.width != width || targets?.height != height ||
            (extraCleanUsage != [] && targets?.canvasClean.usage.contains(extraCleanUsage) != true) {
            targets = try FilmRasterTargets(
                device: device,
                width: width,
                height: height,
                extraCanvasCleanUsage: extraCleanUsage)
        }
        guard let targets else {
            throw PreviewError("Could not allocate film render targets.")
        }

        let editionCode: UInt32 = (edition == .midnight) ? 1 : 0
        // Opt-in ray path only: acquire the published immutable catalogue once for this frame. The same value is used at
        // TLAS encoding, so the table is expanded with offscreen city rows only when the ray path can actually use them.
        // Nothing here runs unless `enableRayLighting` was called.
        let wantsHistory = heldEnabled && live?.held == true
        #if BOO_FILM_TEMPORAL
        lastTemporal = nil
        lastDenoise = nil
        let wantDenoise = canonical && denoiseEnabled && supportsDenoise && !wantsHistory && rayLighting?.splitGuides == true
        // Never accumulate the same image twice. Denoising works on the
        // scene HDR. Spatial MetalFX can subsequently enlarge the clean result.
        let wantTemporal = canonical && temporalEnabled && !denoiseEnabled && supportsTemporal &&
                           activeSpatialFX != nil && !wantsHistory
        if wantTemporal && temporal == nil {
            do { temporal = try FilmTemporal(device: device, resources: resourcesURL) }
            catch {
                supportsTemporal = false
                NSLog("Temporal unavailable, using spatial MetalFX: %@", String(describing: error))
            }
        }
        let wantInterpolation = canonical && interpolate && supportsInterpolation && !flipVertical &&
            rayLighting == nil && !wantsHistory && live?.held != true
        if wantInterpolation && interpolation == nil {
            do { interpolation = try FilmInterpolation(device: device, path: resourcesURL) }
            catch {
                supportsInterpolation = false
                interpolate = false
                NSLog("Frame interpolation unavailable: %@", String(describing: error))
            }
        }
        let otherMotion = wantDenoise || wantInterpolation || (wantTemporal && temporal != nil)
        #else
        let otherMotion = false
        #endif
        // As on Windows: the film camera only, never a comparison view, a paused picture or reduced motion.
        var wantBlur = motionBlurEnabled && canonical && !wantsHistory && live?.held != true && live?.paused != true &&
            live?.reducedFlash != true && (live?.motionScale ?? 1) > 0.99
        boo_film_scene_set_motion(sceneHandle, wantBlur || otherMotion)
        let frameCatalogue = rayLighting?.atlas.acquire()
        let expandOffscreen = frameCatalogue != nil && rayLighting?.offscreenCityRows == true
        var frameView = try prepareFrameView(filmSeconds: filmSeconds, width: width, height: height, edition: edition,
                                             rayOnly: expandOffscreen, live: live)

        let ringSlot = frameRingIndex % Self.frameRingSlots
        frameRingIndex &+= 1

        // Stage per-frame instance buffer into this frame's ring slot (InstanceData, 112 B stride)
        let instCount = Int(frameView.instance_count)
        if instCount > instanceBufferCapacities[ringSlot] {
            let newCap = max(instCount, instanceBufferCapacities[ringSlot] * 2)
            guard let grown = device.makeBuffer(length: newCap * 112, options: .storageModeShared) else {
                throw PreviewError("Could not grow film instance buffer to \(newCap) instances.")
            }
            grown.label = "Film sceneInstances [\(ringSlot)]"
            instanceBuffers[ringSlot] = grown
            instanceBufferCapacities[ringSlot] = newCap
        }
        let activeInstanceBuffer = instanceBuffers[ringSlot]
        if instCount > 0, let instSrc = frameView.instances {
            memcpy(activeInstanceBuffer.contents(), instSrc, instCount * 112)
        }

        // Apply any deforming cloth vertex patches (wind_banner / canopy_cloth, src/render/trilogy_renderer.cpp:913-917)
        // and zero the verified counter buffer via GPU blit (src/render/trilogy_renderer.cpp:3797).
        // `appliedPatches` lists only patches actually copied below; the ray scene may trust nothing else.
        var appliedPatches: [FilmRayReceiverAtlas.AppliedPatch] = []
        var appliedPatchData: [GatePatchData] = []
        do {
            var patchesToCopy: [(stageOffset: Int, vbOffset: Int, byteSize: Int)] = []
            if frameView.deform_patch_count > 0 {
                var totalPatchBytes = 0
                withUnsafePointer(to: &frameView.deform_patches) { tuplePtr in
                    let patches = UnsafeRawPointer(tuplePtr).assumingMemoryBound(to: BooFilmDeformPatch.self)
                    for i in 0..<Int(frameView.deform_patch_count) {
                        let patch = patches[i]
                        if patch.vertices != nil, patch.vertex_count > 0 {
                            totalPatchBytes += Int(patch.vertex_count) * 64
                        }
                    }
                }
                if totalPatchBytes > deformStagingCapacities[ringSlot] {
                    let newBytes = max(totalPatchBytes, deformStagingCapacities[ringSlot] * 2)
                    guard let grown = device.makeBuffer(length: newBytes, options: .storageModeShared) else {
                        throw PreviewError("Could not grow film deform staging buffer to \(newBytes) B.")
                    }
                    grown.label = "Film deformStaging [\(ringSlot)]"
                    deformStagingBuffers[ringSlot] = grown
                    deformStagingCapacities[ringSlot] = newBytes
                }
                let stageBase = deformStagingBuffers[ringSlot].contents()
                var runningOffset = 0
                withUnsafePointer(to: &frameView.deform_patches) { tuplePtr in
                    let patches = UnsafeRawPointer(tuplePtr).assumingMemoryBound(to: BooFilmDeformPatch.self)
                    for i in 0..<Int(frameView.deform_patch_count) {
                        let patch = patches[i]
                        if let src = patch.vertices, patch.vertex_count > 0 {
                            let vbOffset = Int(patch.first_vertex) * 64
                            let byteSize = Int(patch.vertex_count) * 64
                            if vbOffset + byteSize <= vertexBuffer.length {
                                memcpy(stageBase.advanced(by: runningOffset), src, byteSize)
                                patchesToCopy.append((runningOffset, vbOffset, byteSize))
                                if let ray = rayLighting {   // ray bookkeeping only; the default raster path does none of this
                                    var finite = true
                                    let floats = src.assumingMemoryBound(to: Float.self)
                                    scan: for v in 0..<Int(patch.vertex_count) {
                                        for c in 0..<3 where !floats[v * 16 + c].isFinite { finite = false; break scan }
                                    }
                                    appliedPatches.append(.init(firstVertex: Int(patch.first_vertex), vertexCount: Int(patch.vertex_count), finite: finite))
                                    if ray.captureDeformPatches {
                                        appliedPatchData.append(GatePatchData(firstVertex: Int(patch.first_vertex), vertexCount: Int(patch.vertex_count),
                                                                              bytes: Data(bytes: src, count: byteSize)))
                                    }
                                }
                                runningOffset += byteSize
                            }
                        }
                    }
                }
            }
            guard let preBlit = command.makeBlitCommandEncoder() else {
                throw PreviewError("Could not create film pre-frame blit encoder.")
            }
            preBlit.label = "Film deform patches & counter clear"
            let stageBuf = deformStagingBuffers[ringSlot]
            for copyOp in patchesToCopy {
                preBlit.copy(
                    from: stageBuf,
                    sourceOffset: copyOp.stageOffset,
                    to: vertexBuffer,
                    destinationOffset: copyOp.vbOffset,
                    size: copyOp.byteSize)
            }
            preBlit.fill(buffer: verifiedBuffer, range: 0..<16, value: 0)
            preBlit.endEncoding()
        }

        // 0.5. Opt-in ray scene for this frame. Acquire the immutable catalogue without waiting, then rebuild
        //      proven cloth BLAS from this frame's patches without evaluating the scene again.
        //      Any problem leaves `raySnapshot` nil and the frame renders with the unchanged raster fragments.
        var raySnapshot: FilmRayReceiverAtlas.Snapshot?
        var rayReport = FilmRayLighting.FrameReport()
        if let ray = rayLighting {
            rayReport.serial = ray.nextSerial()
            rayReport.tableRows = instCount
            rayReport.expandedOffscreen = expandOffscreen
            rayReport.cityPlacements = Int(frameView.city_placement_count)
            rayReport.cityVisiblePlacements = Int(frameView.city_visible_placement_count)
            rayReport.cityRayOnlyPlacements = Int(frameView.city_ray_only_placement_count)
            rayReport.rayOnlyRowCount = Int(frameView.ray_only_row_count)
            if ray.captureCityRows, let rows = frameView.ray_only_rows, let places = frameView.ray_only_placements, frameView.ray_only_row_count > 0 {
                rayReport.rayOnlyRows = Array(UnsafeBufferPointer(start: rows, count: Int(frameView.ray_only_row_count)))
                rayReport.rayOnlyPlacements = Array(UnsafeBufferPointer(start: places, count: Int(frameView.ray_only_row_count)))
            }
            if frameView.is_orbital {
                rayReport.fallbackReason = "orbital sky frame has no receiver table"
            } else if instCount <= 0 {
                rayReport.fallbackReason = "empty instance table"
            } else if ray.forceFallback {
                rayReport.fallbackReason = "forced fallback (test)"
            } else if let catalogue = frameCatalogue {
                do {
                    let candidate: FilmRayReceiverAtlas.Snapshot
                    if let offered = ray.snapshotOverride {
                        candidate = offered
                    } else {
                        candidate = try ray.atlas.encodeScene(
                            catalogue: catalogue, instanceTable: activeInstanceBuffer, count: instCount,
                            ringSlot: ringSlot, serial: rayReport.serial, patches: appliedPatches,
                            gateRasterRow: ray.gateRasterRow, command: command)
                    }
                    // A TLAS is valid only for the exact frame, ring slot and table it was built for.
                    if candidate.matches(serial: rayReport.serial, ringSlot: ringSlot, table: activeInstanceBuffer, rows: instCount) {
                        raySnapshot = candidate
                        // Keep the TLAS, BLAS, scratch, descriptors and source table alive until the GPU is done.
                        command.addCompletedHandler { _ in withExtendedLifetime(candidate) {} }
                    } else {
                        rayReport.fallbackReason = "stale TLAS refused (serial \(candidate.serial) slot \(candidate.ringSlot) rows \(candidate.tableCount); frame serial \(rayReport.serial) slot \(ringSlot) rows \(instCount))"
                    }
                } catch {
                    raySnapshot = nil
                    rayReport.fallbackReason = String(describing: error)
                }
            } else {
                rayReport.fallbackReason = "BLAS catalogue not ready"
            }
            rayReport.appliedPatches = appliedPatches
            rayReport.patchData = appliedPatchData
            // Counters are cleared every frame while opted in, so a fallback frame can prove it ran no ray queries.
            if let clear = command.makeBlitCommandEncoder() {
                clear.label = "Film ray counters clear"
                for buffer in ray.verified.values { clear.fill(buffer: buffer, range: 0..<64, value: 0) }
                if let split = ray.splitVerified { clear.fill(buffer: split, range: 0..<64, value: 0) }
                if let glass = ray.gateGlassVerified { clear.fill(buffer: glass, range: 0..<64, value: 0) }
                clear.endEncoding()
            }
            if let snap = raySnapshot {
                rayReport.usedRay = true
                rayReport.includedRows = snap.included.count
                rayReport.declined = snap.declined
                rayReport.cutoutInstances = snap.cutouts
                rayReport.tlasBytes = snap.tlasBytes
                rayReport.referencedBLAS = snap.referenced.count
                rayReport.dynamicRows = snap.dynamicRows
                rayReport.dynamicGeometries = snap.dynamicBLAS.keys.sorted()
                ray.lastSnapshot = snap
            }
        }

        // 1. Update 320x180 RGBA16F tensorField via 64-layer SIREN network:
        //    Metal 4 cooperative tensors on Apple GPU family 10+, scalar SIREN64 fallback below or with --no-tensor
        //    (from src/render/m1_taipei_slice.cpp:4098-4141 & src/render/live_accelerators.cpp:2301-2308)
        //    Only the city's surfaces, glass and sky sample it, and the view from orbit draws none of them.
        if canonical { lastFrameSampledCaustics = !frameView.is_orbital }
        if !frameView.is_orbital {
            guard let compute = command.makeComputeCommandEncoder() else {
                throw PreviewError("Could not create tensorField compute encoder.")
            }
            var sirenParams = SIMD4<Float>(
                frameView.siren_params.0,
                frameView.siren_params.1,
                frameView.siren_params.2,
                frameView.siren_params.3)
            if useTensorCaustics, let tensorPSO = sirenTensorPipeline {
                compute.label = "Film SIREN64 Metal 4 tensor"
                compute.setComputePipelineState(tensorPSO)
                compute.setBytes(&sirenParams, length: MemoryLayout<SIMD4<Float>>.stride, index: sirenTensorBufParams)
                compute.setBuffer(sirenWeightsBuffer, offset: 0, index: sirenTensorBufWeights)
                compute.setTexture(tensorFieldTex, index: sirenTensorTexField)
                compute.dispatchThreadgroups(
                    MTLSize(width: tensorFieldTex.width / 32, height: tensorFieldTex.height, depth: 1),
                    threadsPerThreadgroup: MTLSize(width: 32, height: 1, depth: 1))
            } else {
                compute.label = "Film SIREN64 scalar fallback"
                compute.setComputePipelineState(sirenScalarPipeline)
                compute.setBytes(&sirenParams, length: MemoryLayout<SIMD4<Float>>.stride, index: sirenScalarBufParams)
                compute.setBuffer(sirenWeightsBuffer, offset: 0, index: sirenScalarBufWeights)
                compute.setTexture(tensorFieldTex, index: sirenScalarTexField)
                compute.dispatchThreadgroups(
                    MTLSize(width: tensorFieldTex.width / 32, height: tensorFieldTex.height / 4, depth: 1),
                    threadsPerThreadgroup: MTLSize(width: 32, height: 4, depth: 1))
            }
            compute.endEncoding()
        }

        // Helper configuring explicit rasterizer state on every render encoder (src/render/trilogy_renderer.cpp:2134, 2203, 3827)
        func configureRasterizer(_ encoder: MTLRenderCommandEncoder, targetWidth: Int = width, targetHeight: Int = height) {
            // D3D12 FrontCounterClockwise = FALSE (clockwise is front); clip-space +Y is up and viewport (0,0) is top-left
            // identically in D3D12 and Metal (no -fvk-invert-y), so .clockwise preserves SV_IsFrontFace / [[front_facing]].
            encoder.setFrontFacing(.clockwise)
            encoder.setCullMode(.none)
            encoder.setTriangleFillMode(.fill)
            encoder.setDepthClipMode(.clip)
            encoder.setViewport(MTLViewport(
                originX: 0.0, originY: 0.0,
                width: Double(targetWidth), height: Double(targetHeight),
                znear: 0.0, zfar: 1.0))
            encoder.setScissorRect(MTLScissorRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        }

        func covered(_ batch: BooFilmDrawBatch) -> Bool {
            guard let snap = raySnapshot else { return false }
            let first = Int(batch.first), end = first + Int(batch.count)
            guard end <= snap.rowCovered.count else { return false }
            return !(first..<end).contains { !snap.rowCovered[$0] }
        }
        // Windows performs its glass snapshot only on the raster path. Switch
        // both depth and color together, before history and split preflight.
        // Never feed a declined pane to the opaque raster companion.
        if raySnapshot != nil, let primary = frameView.primary_batches {
            let draws = UnsafeBufferPointer(start: primary, count: Int(frameView.primary_batch_count))
            if draws.allSatisfy({ !$0.primary_glass || covered($0) }) {
                frameView.batches = primary
                frameView.batch_count = frameView.primary_batch_count
                frameView.glass_batches = nil
                frameView.glass_batch_count = 0
            }
        }
        let batches: UnsafeBufferPointer<BooFilmDrawBatch>
        if let batchPtr = frameView.batches, frameView.batch_count > 0 {
            batches = UnsafeBufferPointer(start: batchPtr, count: Int(frameView.batch_count))
        } else {
            batches = UnsafeBufferPointer(start: nil, count: 0)
        }
        let glassBatches: UnsafeBufferPointer<BooFilmDrawBatch>
        if let glassPtr = frameView.glass_batches, frameView.glass_batch_count > 0 {
            glassBatches = UnsafeBufferPointer(start: glassPtr, count: Int(frameView.glass_batch_count))
        } else {
            glassBatches = UnsafeBufferPointer(start: nil, count: 0)
        }
        let hasFacadeBatches = batches.contains(where: { !$0.cutout && $0.media_facade })
        if rayLighting?.captureCityRows == true, !rayReport.rayOnlyRows.isEmpty {
            // Every draw list (depth prepass, color, facade, glass) comes from these two arrays. Count ray-only rows inside them.
            let rayOnly = Set(rayReport.rayOnlyRows)
            for batch in Array(batches) + Array(glassBatches) {
                for row in batch.first..<(batch.first + batch.count) where rayOnly.contains(row) { rayReport.rayOnlyRowsInDrawRanges += 1 }
            }
        }

        var sceneCB = frameView.scene_constants
        #if BOO_FILM_FOG
        // Use the same per-frame TLAS as PSRay. Snapshot glass would read an
        // unfogged scene behind a pane. Retain analytic fog for that whole draw.
        var fogPass: FilmFog.Prepared?
        lastFog = nil
        fogFallback = false
        if fogEnabled, !wantsHistory, FilmFogConstants.eligible(frameView),
           rayLighting?.diagnosticFourPathMarker != true {
            if glassBatches.isEmpty, let snap = raySnapshot, let fog = rayLighting?.fog {
                fogPass = fog.prepare(command, frame: frameView, scene: snap, hdr: targets.hdr,
                                      lights: cityLightsBuffer, cells: cityLightCellsBuffer)
            }
            // The bit suppresses near analytic haze and light shafts. All
            // draw variants, including mixed raster coverage, need to agree.
            if fogPass != nil { sceneCB.interFlags |= FilmFog.bit }
            else { fogFallback = true }
        }
        #endif
        #if BOO_FILM_TEMPORAL
        var temporalDraw: FilmTemporal.Draw?
        if wantTemporal, !frameView.is_orbital, let fx = activeSpatialFX, let temporal {
            // Panes entering the frustum don't change the lighting route.
            let primary = raySnapshot != nil && rayLighting?.traceGlass == true && glassBatches.isEmpty
            let route = FilmTemporal.Route(scene: sceneID, midnight: edition == .midnight, rays: raySnapshot != nil,
                                           glass: primary, fog: fogPass != nil)
            temporalDraw = temporal.prepare(command, view: frameView, scene: &sceneCB, input: targets.canvasClean,
                                            output: fx.outputTexture, slot: ringSlot, route: route)
        } else if canonical {
            if activeSpatialFX == nil { temporal?.releaseTextures() }
            else { temporal?.reset() }
        }
        let scaleTemporally = temporalDraw != nil
        #else
        let scaleTemporally = false
        #endif
        func motionGeometry() -> FilmMotionPass.Geometry {
            .init(root: frameView.draw_constants, depth: targets.depth, vertices: vertexBuffer, indices: indexBuffer,
                  instances: activeInstanceBuffer, first: firstIndicesBuffer, albedo: albedoAlphaTex,
                  aniso: anisoWrapSampler, linear: linearWrapSampler, equal: meshEqualDepthState,
                  lessEqual: skyLessEqualDepthState, batches: batches, panes: glassBatches)
        }
        // The orbital insert is drawn in screen space. Bits 8-10 are the debug view, bit 20 the Lite preset.
        wantBlur = wantBlur && !frameView.is_orbital && sceneCB.interFlags & (7 << 8 | 1 << 20) == 0
        // Ray-only Scene constants for the authored opaque ray fragment. The raster, depth, cutout, sky and glass stages keep
        // `sceneCB` untouched. High diffuse (source level 3 in interFlags bits 15-16) needs the same exact frame/TLAS readiness
        // as every other ray batch, a non-orbital beauty frame, and a non-Lite quality preset. Temporal uses bit 17.
        // A held sample gets bit 1 after split preflight below. Bit 19 is a headless benchmark marker.
        var rayOpaqueCB = sceneCB
        if let ray = rayLighting, raySnapshot != nil {
            let flags = sceneCB.interFlags
            if ray.diagnosticFourPathMarker {
                rayOpaqueCB.interFlags |= 1 << 19
                rayReport.diagnosticMarkerRequested = true
            }
            if ray.highDiffusePath {
                if frameView.is_orbital { rayReport.highPathSkipped = "orbital" }
                else if (flags >> 8) & 7 != 0 { rayReport.highPathSkipped = "non-beauty AOV" }
                else if flags & (1 << 20) != 0 { rayReport.highPathSkipped = "Lite quality" }
                // Reject pre-existing overrides, not the film's own MetalFX jitter.
                else if flags & (3 << 15) != 0 || frameView.scene_constants.interFlags & (1 << 17) != 0 {
                    rayReport.highPathSkipped = "path bits already set"
                }
                else {
                    rayOpaqueCB.interFlags |= 3 << 15
                    rayReport.highPathLevel = 3
                }
            }
        }
        // Opt-in source split guides + spatial resolve. Every optional resource is checked here, before the first write to
        // the graph HDR; any failure keeps the ordinary single color pass (unsplit High or plain ray lighting) unchanged.
        // Source interFlags bit 4 is set only on the copy of the opaque Scene constants used by the private split draw.
        var splitCB = rayOpaqueCB
        var splitTargets: FilmRaySplitResolve.Targets?
        if let ray = rayLighting, ray.splitGuides {
            rayReport.splitRequested = true
            ray.splitResolve?.lastCapture = nil
            let opaqueBatches = batches.filter { !$0.cutout && !$0.media_facade }
            let uncoveredOpaque = opaqueBatches.filter { !covered($0) }
            rayReport.opaqueBatchCount = opaqueBatches.count
            if ray.captureCoverageAttribution, let snap = raySnapshot, !uncoveredOpaque.isEmpty {
                // Live table and batches of this frame: every uncovered row of every uncovered opaque batch with all decline reasons.
                var list: [FilmRayLighting.BatchAttribution] = []
                var ordinal = 0
                for (batchIndex, batch) in batches.enumerated() where !batch.cutout && !batch.media_facade {
                    defer { ordinal += 1 }
                    guard !covered(batch) else { continue }
                    var rows: [FilmRayLighting.BatchAttribution.Row] = []
                    for row in Int(batch.first)..<(Int(batch.first) + Int(batch.count)) where row >= snap.rowCovered.count || !snap.rowCovered[row] {
                        // Malformed batch range: never hand an out-of-table row to the pointer-based attribution read.
                        guard row >= 0, row < snap.tableCount, (row + 1) * 112 <= activeInstanceBuffer.length else {
                            rows.append(.init(row: row, meshId: -1, origin: "", instanceMaterial: 0, geometryMaterial: nil, geometryFlags: nil,
                                              reasons: ["outOfTable (tableCount \(snap.tableCount), buffer rows \(activeInstanceBuffer.length / 112))"]))
                            continue
                        }
                        let a = ray.atlas.attribution(row: row, instanceTable: activeInstanceBuffer, patches: rayReport.appliedPatches)
                        var label = [CChar](repeating: 0, count: 256)
                        _ = boo_film_scene_geometry_origin(sceneHandle, UInt32(truncatingIfNeeded: a.meshId), &label, label.count)
                        rows.append(.init(row: row, meshId: a.meshId, origin: String(cString: label), instanceMaterial: a.instanceMaterial,
                                          geometryMaterial: a.geometryMaterial, geometryFlags: a.geometryFlags, reasons: a.reasons))
                    }
                    list.append(.init(batchIndex: batchIndex, opaqueOrdinal: ordinal, first: Int(batch.first), count: Int(batch.count),
                                      indexCount: Int(batch.index_count), meshId: Int(batch.mesh_id), uncoveredRows: rows))
                }
                rayReport.coverageAttribution = list
            }
            if raySnapshot == nil { rayReport.splitSkipped = "no ready ray frame" }
            else if rayReport.highPathLevel != 3 { rayReport.splitSkipped = "High path not applied" }
            else if ray.splitResolve == nil || ray.splitOpaque == nil || ray.splitVerified == nil { rayReport.splitSkipped = "split resolve not enabled" }
            else if sceneCB.interFlags & (1 << 4) != 0 { rayReport.splitSkipped = "split bit already set" }
            else if ray.forceSplitPreflightFailure { rayReport.splitSkipped = "forced split preflight failure (test)" }
            else if !batches.contains(where: { !$0.cutout && !$0.media_facade }) { rayReport.splitSkipped = "no opaque batch" }
            else if uncoveredOpaque.count >= opaqueBatches.count { rayReport.splitSkipped = "no opaque batch is fully ray-covered" }
            else if !uncoveredOpaque.isEmpty && (ray.forceMissingSplitRasterCompanion || ray.splitRasterCompanion == nil) {
                // Without the companion the private overlay would paint over an uncovered raster batch at equal depth whenever that
                // batch is the later winner, so the frame keeps the ordinary unsplit path.
                rayReport.splitSkipped = "mixed opaque coverage: \(uncoveredOpaque.count) of \(opaqueBatches.count) opaque batches have uncovered TLAS rows and the split raster companion is unavailable (\(ray.forceMissingSplitRasterCompanion ? "forced missing (test)" : ray.splitRasterCompanionIssue))"
            }
            else if let t = ray.splitResolve?.prepare(width: width, height: height) {
                splitTargets = t
                splitCB.interFlags |= 1 << 4
            } else { rayReport.splitSkipped = "private split targets unavailable" }
        }
        #if BOO_FILM_TEMPORAL
        var denoiseDraw: FilmDenoise.Draw?
        if wantDenoise, let split = splitTargets, let ray = rayLighting, ray.splitRouteFilter == .all,
           !ray.diagnosticFourPathMarker {
            if denoiser == nil {
                do { denoiser = try FilmDenoise(device: device, resources: resourcesURL) }
                catch {
                    supportsDenoise = false
                    denoiseEnabled = false
                    NSLog("Denoising unavailable, using spatial High: %@", String(describing: error))
                }
            }
            let route = FilmTemporal.Route(scene: sceneID, midnight: edition == .midnight, rays: true,
                                           glass: ray.traceGlass && glassBatches.isEmpty, fog: fogPass != nil)
            denoiseDraw = denoiser?.prepare(command, view: frameView, slot: ringSlot, route: route, hdr: targets.hdr,
                                            split: split, output: SIMD2(destWidth, destHeight))
            if denoiseDraw != nil {
                // The Windows ray reconstruction branch emits full noisy HDR
                // plus linear reflectance. Never add the split lighting to it.
                splitCB = rayOpaqueCB
                splitCB.interFlags |= 1 << 18
                splitCB.accumFrame = frameView.frameNumber
                rayReport.denoiseApplied = true
            }
        } else if canonical { denoiser?.reset() }
        #endif
        #if BOO_FILM_TEMPORAL
        let blurKeepsDepth = wantInterpolation
        let keepMotionDepth = scaleTemporally || rayReport.denoiseApplied || wantInterpolation || wantBlur
        #else
        let blurKeepsDepth = false
        let keepMotionDepth = wantBlur
        #endif
        // The depth, raster companion, ray and glass stages must agree on
        // the projection. No jitter at all on a rejected publication.
        var heldKey: FilmHeldHistory.Key?
        var heldPrior: Int?
        if wantsHistory, splitTargets != nil, let ray = rayLighting, let snapshot = raySnapshot,
           ray.splitRouteFilter == .all, !ray.diagnosticFourPathMarker,
           let resolve = ray.splitResolve, resolve.prepareHistory(width: width, height: height) {
            let key = FilmHeldHistory.Key(frame: frameView, scene: sceneID, seconds: filmSeconds, edition: edition,
                                          outputWidth: destWidth, outputHeight: destHeight, tensor: usesMetal4TensorCaustics,
                                          scaled: activeSpatialFX != nil, snapshot: snapshot, patches: appliedPatches,
                                          staged: deformStagingBuffers[ringSlot], rest: sceneStatic.vertices!)
            let prior = history.prior(for: key, command: command)
            heldKey = key
            heldPrior = prior
            boo_film_set_held_sample(&sceneCB, UInt32(prior))
            boo_film_set_held_sample(&rayOpaqueCB, UInt32(prior))
            boo_film_set_held_sample(&splitCB, UInt32(prior))
        } else if history.samples > 0 {
            resetHistory()
        }
        var drawCB = FilmMetalDrawUniforms(frameView.draw_constants)

        if frameView.is_orbital {
            // Orbital cutaway path at 295-301 s (src/render/m1_taipei_slice.cpp:4204-4206, 4373-4379; trilogy_renderer.cpp:2298-2302, 4426-4477)
            // PSSky writes o.distance = kSceneFar and o.dofDistance = kSceneFar (assets/shaders/m2_mesh.hlsl:4821-4822),
            // matching D3D12's post-orbital CopyResource(sceneDofDepth, sceneDepth) at m1_taipei_slice.cpp:4373-4379.
            let orbPass = MTLRenderPassDescriptor()
            orbPass.colorAttachments[0].texture = targets.hdr
            orbPass.colorAttachments[0].loadAction = .dontCare
            orbPass.colorAttachments[0].storeAction = .store
            orbPass.colorAttachments[1].texture = targets.distance
            orbPass.colorAttachments[1].loadAction = .dontCare
            orbPass.colorAttachments[1].storeAction = .store
            orbPass.colorAttachments[7].texture = targets.dofDistance
            orbPass.colorAttachments[7].loadAction = .dontCare
            orbPass.colorAttachments[7].storeAction = .store

            guard let enc = command.makeRenderCommandEncoder(descriptor: orbPass) else {
                throw PreviewError("Could not start film orbital sky pass.")
            }
            enc.label = "Film orbital sky"
            configureRasterizer(enc)
            enc.setRenderPipelineState(orbitalSkyPipeline)
            enc.setDepthStencilState(orbitalDepthState)
            enc.setFragmentBytes(&sceneCB, length: MemoryLayout<BooFilmSceneConstants>.size, index: skyPsBufScene)
            enc.setFragmentTexture(tensorFieldTex, index: skyPsTexTensor)
            enc.setFragmentTexture(envHdrTex, index: skyPsTexEnvHdr)
            enc.setFragmentSamplerState(linearClampSampler, index: skyPsSampLinearClamp)
            enc.setFragmentSamplerState(equirectSampler, index: skyPsSampEquirect)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        } else {
            // 2. Depth prepass: clear D32F to 1.0, draw opaque (FacadeFilter::All) then cutout (src/render/trilogy_renderer.cpp:3826, 4131-4134)
            let depthPass = MTLRenderPassDescriptor()
            depthPass.depthAttachment.texture = targets.depth
            depthPass.depthAttachment.loadAction = .clear
            depthPass.depthAttachment.clearDepth = 1.0
            depthPass.depthAttachment.storeAction = .store

            guard let depthEnc = command.makeRenderCommandEncoder(descriptor: depthPass) else {
                throw PreviewError("Could not start film depth prepass.")
            }
            depthEnc.label = "Film Z-prepass"
            configureRasterizer(depthEnc)
            depthEnc.setDepthStencilState(depthPrepassState)

            depthEnc.setVertexBytes(&sceneCB, length: MemoryLayout<BooFilmSceneConstants>.size, index: vsBufScene)
            depthEnc.setVertexBuffer(vertexBuffer, offset: 0, index: vsBufVertices)
            depthEnc.setVertexBuffer(indexBuffer, offset: 0, index: vsBufIndices)
            depthEnc.setVertexBuffer(activeInstanceBuffer, offset: 0, index: vsBufInstances)
            depthEnc.setVertexBuffer(firstIndicesBuffer, offset: 0, index: vsBufFirstIndices)

            depthEnc.setFragmentBytes(&sceneCB, length: MemoryLayout<BooFilmSceneConstants>.size, index: depthCutPsBufScene)
            depthEnc.setFragmentTexture(albedoAlphaTex, index: depthCutPsTexAlbedo)
            depthEnc.setFragmentSamplerState(anisoWrapSampler, index: depthCutPsSampAnisoWrap)
            depthEnc.setFragmentSamplerState(linearWrapSampler, index: depthCutPsSampLinearWrap)

            // 2a. Depth opaque batches (FacadeFilter::All — includes mediaFacade bands so DepthFunc=EQUAL passes in color pass, trilogy_renderer.cpp:4132)
            depthEnc.setRenderPipelineState(depthOpaquePipeline)
            for batch in batches where !batch.cutout {
                drawCB.instanceBase = batch.first
                depthEnc.setVertexBytes(&drawCB, length: MemoryLayout<FilmMetalDrawUniforms>.size, index: vsBufDraw)
                depthEnc.drawPrimitives(
                    type: .triangle,
                    vertexStart: 0,
                    vertexCount: Int(batch.index_count),
                    instanceCount: Int(batch.count))
            }

            // 2b. Depth cutout batches (FacadeFilter::All, trilogy_renderer.cpp:4133)
            depthEnc.setRenderPipelineState(depthCutoutPipeline)
            for batch in batches where batch.cutout {
                drawCB.instanceBase = batch.first
                depthEnc.setVertexBytes(&drawCB, length: MemoryLayout<FilmMetalDrawUniforms>.size, index: vsBufDraw)
                depthEnc.drawPrimitives(
                    type: .triangle,
                    vertexStart: 0,
                    vertexCount: Int(batch.index_count),
                    instanceCount: Int(batch.count))
            }
            depthEnc.endEncoding()

            // 3. Color pass: opaque NonFacade (DEPTH EQUAL), cutout All (DEPTH EQUAL), facade FacadeOnly (DEPTH EQUAL),
            //    sky last at z=1.0 (DEPTH LESS_EQUAL) (src/render/trilogy_renderer.cpp:4135-4148)
            let needGlassPass = !glassBatches.isEmpty
            let colorPass = MTLRenderPassDescriptor()
            colorPass.colorAttachments[0].texture = targets.hdr
            colorPass.colorAttachments[0].loadAction = .clear
            colorPass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
            colorPass.colorAttachments[0].storeAction = .store

            colorPass.colorAttachments[1].texture = targets.distance
            colorPass.colorAttachments[1].loadAction = .clear
            colorPass.colorAttachments[1].clearColor = MTLClearColor(red: 3200.0, green: 0, blue: 0, alpha: 0)
            colorPass.colorAttachments[1].storeAction = .store

            colorPass.colorAttachments[7].texture = targets.dofDistance
            colorPass.colorAttachments[7].loadAction = .clear
            colorPass.colorAttachments[7].clearColor = MTLClearColor(red: 3200.0, green: 0, blue: 0, alpha: 0)
            // Always .store optical DoF distance so PSCompositeCanvas (gDofDistTex, t3) can read it (m1_taipei_slice.cpp:2260, 4027).
            colorPass.colorAttachments[7].storeAction = .store

            colorPass.depthAttachment.texture = targets.depth
            colorPass.depthAttachment.loadAction = .load
            // Must .store depth on Apple Silicon TBDR whenever the refractive glass pass follows the snapshot blit!
            // The split path resumes this pass after its private draw, so depth must survive it.
            colorPass.depthAttachment.storeAction = (needGlassPass || splitTargets != nil || keepMotionDepth) ? .store : .dontCare

            // Single-shading split frame: the first encoder IS the private split draw. It carries the original physical
            // distance (1) and focus (7) attachments with the original clear/store, and the graph HDR is initialised later
            // by the covered copy's clear action. Otherwise the ordinary color pass starts here.
            var firstPass = colorPass
            if let split = splitTargets, let resolve = rayLighting?.splitResolve {
                firstPass = resolve.splitPass(split, depth: targets.depth, distance: targets.distance, dofDistance: targets.dofDistance)
                if rayReport.denoiseApplied {
                    firstPass.colorAttachments[0].texture = targets.hdr
                    firstPass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
                }
            }
            guard var colorEnc = command.makeRenderCommandEncoder(descriptor: firstPass) else {
                throw PreviewError("Could not start film mesh & sky color pass.")
            }
            colorEnc.label = splitTargets != nil ? "Film ray opaque split shading (private + distance/focus)" : "Film mesh, facade & sky pass"
            configureRasterizer(colorEnc)

            // Vertex resources (re-applied on every encoder of this stage, including the split path's private draw)
            func bindVertexResources() {
                colorEnc.setVertexBytes(&sceneCB, length: MemoryLayout<BooFilmSceneConstants>.size, index: vsBufScene)
                colorEnc.setVertexBuffer(vertexBuffer, offset: 0, index: vsBufVertices)
                colorEnc.setVertexBuffer(indexBuffer, offset: 0, index: vsBufIndices)
                colorEnc.setVertexBuffer(activeInstanceBuffer, offset: 0, index: vsBufInstances)
                colorEnc.setVertexBuffer(firstIndicesBuffer, offset: 0, index: vsBufFirstIndices)
            }
            bindVertexResources()

            // Fragment buffers, textures & 4 static samplers (raster fragments). Re-applied whenever the opt-in ray
            // fragments, whose slots differ, have been bound in between.
            func bindRasterFragment() {
                colorEnc.setFragmentBytes(&sceneCB, length: MemoryLayout<BooFilmSceneConstants>.size, index: psBufScene)
                colorEnc.setFragmentBytes(&drawCB, length: MemoryLayout<FilmMetalDrawUniforms>.size, index: psBufDraw)
                colorEnc.setFragmentBuffer(cityLightsBuffer, offset: 0, index: psBufCityLights)
                colorEnc.setFragmentBuffer(cityLightCellsBuffer, offset: 0, index: psBufCityLightCells)
                colorEnc.setFragmentBuffer(verifiedBuffer, offset: 0, index: psBufVerified)

                colorEnc.setFragmentTexture(tensorFieldTex, index: psTexTensor)
                colorEnc.setFragmentTexture(albedoAlphaTex, index: psTexAlbedo)
                colorEnc.setFragmentTexture(normalTex, index: psTexNormal)
                colorEnc.setFragmentTexture(ormtTex, index: psTexOrmt)
                colorEnc.setFragmentTexture(envHdrTex, index: psTexEnvHdr)
                colorEnc.setFragmentTexture(roomFacesTex, index: psTexRoomFaces)
                colorEnc.setFragmentTexture(msGgxLutTex, index: psTexMsGgxLut)
                colorEnc.setFragmentTexture(localProbesTex, index: psTexLocalProbes)
                // Metal requires every active texture even when the scene disables surface relief.
                colorEnc.setFragmentTexture(heightTex, index: psTexHeight)

                colorEnc.setFragmentSamplerState(linearClampSampler, index: psSampLinearClamp)
                colorEnc.setFragmentSamplerState(anisoWrapSampler, index: psSampAnisoWrap)
                colorEnc.setFragmentSamplerState(equirectSampler, index: psSampEquirect)
                colorEnc.setFragmentSamplerState(linearWrapSampler, index: psSampLinearWrap)
            }
            bindRasterFragment()

            // Opt-in ray fragments: bound from the manifest slots (checked against pipeline reflection at enable time).
            // `bound` tracks which fragment table is live so raster/ray batches can interleave in source order.
            enum FragmentTable: Equatable { case raster, ray(FilmRayLighting.Variant), glassCounter }
            var bound = FragmentTable.raster
            // True only while the private split draw is encoding: the opaque ray fragment then uses the bit-4 constants,
            // its own counters and the split-target pipeline.
            var splitEncoding = false
            if let snap = raySnapshot {
                snap.declareResidency(colorEnc)
            }
            func bindRay(_ variant: FilmRayLighting.Variant, _ snap: FilmRayReceiverAtlas.Snapshot,
                         _ ray: FilmRayLighting, primaryGlass: Bool = false) throws {
                if primaryGlass { rayReport.glassRayBatches += 1 }
                let glassCounter = primaryGlass ? ray.gateGlassVerified : nil
                let next: FragmentTable = glassCounter == nil ? .ray(variant) : .glassCounter
                guard bound != next else { return }
                let t = ray.slots[variant]!
                if variant == .opaque && splitEncoding {
                    colorEnc.setFragmentBytes(&splitCB, length: MemoryLayout<BooFilmSceneConstants>.size, index: try t.buffer("Scene"))
                } else if variant == .opaque {
                    colorEnc.setFragmentBytes(&rayOpaqueCB, length: MemoryLayout<BooFilmSceneConstants>.size, index: try t.buffer("Scene"))
                } else {
                    colorEnc.setFragmentBytes(&sceneCB, length: MemoryLayout<BooFilmSceneConstants>.size, index: try t.buffer("Scene"))
                }
                colorEnc.setFragmentBuffer(activeInstanceBuffer, offset: 0, index: try t.buffer("sceneInstances"))
                colorEnc.setFragmentBuffer(firstIndicesBuffer, offset: 0, index: try t.buffer("meshFirstIndices"))
                colorEnc.setFragmentBuffer(vertexBuffer, offset: 0, index: try t.buffer("vertices"))
                colorEnc.setFragmentBuffer(indexBuffer, offset: 0, index: try t.buffer("indices"))
                let counters = (variant == .opaque && splitEncoding) ? ray.splitVerified : ray.verified[variant]
                colorEnc.setFragmentBuffer(glassCounter ?? counters, offset: 0, index: try t.buffer("verified"))
                colorEnc.setFragmentAccelerationStructure(snap.scene, bufferIndex: try t.buffer("scene"))
                colorEnc.setFragmentTexture(tensorFieldTex, index: try t.texture("tensorField"))
                colorEnc.setFragmentTexture(albedoAlphaTex, index: try t.texture("gAlbedoAlphaTex"))
                colorEnc.setFragmentTexture(envHdrTex, index: try t.texture("gEnvHdrTex"))
                colorEnc.setFragmentSamplerState(linearClampSampler, index: try t.sampler("linearClamp"))
                colorEnc.setFragmentSamplerState(anisoWrapSampler, index: try t.sampler("anisoWrap"))
                colorEnc.setFragmentSamplerState(equirectSampler, index: try t.sampler("equirectSampler"))
                if variant != .sky {
                    colorEnc.setFragmentBuffer(cityLightsBuffer, offset: 0, index: try t.buffer("gCityLights"))
                    colorEnc.setFragmentBuffer(cityLightCellsBuffer, offset: 0, index: try t.buffer("gCityLightCells"))
                    colorEnc.setFragmentTexture(normalTex, index: try t.texture("gNormalTex"))
                    colorEnc.setFragmentTexture(ormtTex, index: try t.texture("gOrmtTex"))
                    colorEnc.setFragmentTexture(roomFacesTex, index: try t.texture("roomFaces"))
                    colorEnc.setFragmentTexture(msGgxLutTex, index: try t.texture("gMsGgxLut"))
                    colorEnc.setFragmentTexture(localProbesTex, index: try t.texture("gLocalProbes"))
                    if variant == .opaque {
                        colorEnc.setFragmentTexture(heightTex, index: try t.texture("gHeightTex"))
                    }
                    colorEnc.setFragmentSamplerState(linearWrapSampler, index: try t.sampler("linearWrap"))
                }
                colorEnc.setRenderPipelineState((variant == .opaque && splitEncoding) ? ray.splitOpaque! : ray.pipelines[variant]!)
                bound = next
            }

            // 3a. Opaque non-facade mesh pass (FacadeFilter::NonFacade, DepthFunc = EQUAL, DepthWriteMask = ZERO, trilogy_renderer.cpp:4137)
            // (The split encoder's attachments differ from the mesh pipeline's, so it never binds that pipeline.)
            if splitTargets == nil { colorEnc.setRenderPipelineState(meshOpaquePipeline) }
            colorEnc.setDepthStencilState(meshEqualDepthState)
            // A split frame shades every opaque batch once, in the private split draw below, in this same order.
            for batch in batches where !batch.cutout && !batch.media_facade && splitTargets == nil {
                drawCB.instanceBase = batch.first
                colorEnc.setVertexBytes(&drawCB, length: MemoryLayout<FilmMetalDrawUniforms>.size, index: vsBufDraw)
                if let snap = raySnapshot, let ray = rayLighting, covered(batch) {
                    try bindRay(.opaque, snap, ray, primaryGlass: batch.primary_glass)
                    colorEnc.setFragmentBytes(&drawCB, length: MemoryLayout<FilmMetalDrawUniforms>.size, index: try ray.slots[.opaque]!.buffer("Draw"))
                    rayReport.opaqueRayBatches += 1
                } else {
                    if bound != .raster { bindRasterFragment(); colorEnc.setRenderPipelineState(meshOpaquePipeline); bound = .raster }
                    colorEnc.setFragmentBytes(&drawCB, length: MemoryLayout<FilmMetalDrawUniforms>.size, index: psBufDraw)
                    rayReport.opaqueRasterBatches += 1
                }
                colorEnc.drawPrimitives(
                    type: .triangle,
                    vertexStart: 0,
                    vertexCount: Int(batch.index_count),
                    instanceCount: Int(batch.count))
            }

            // 3a'. Opt-in source split draw (single opaque shading). The encoder above already holds the private base, the four
            //      guides, the original distance/focus attachments and the loaded original depth. Draw exactly the opaque ray
            //      batches once (source bit 4, EQUAL depth, no depth write, original order), resolve spatially into the private
            //      base, copy covered pixels into the graph HDR (whose clear is the copy's load action), then resume cutout,
            //      facade and sky on loaded attachments.
            if let split = splitTargets, let snap = raySnapshot, let ray = rayLighting, let resolve = ray.splitResolve {
                _ = split
                colorEnc.setDepthStencilState(meshEqualDepthState)
                splitEncoding = true
                // Every opaque batch is shaded exactly once, in source order: covered batches by the authored ray fragment, uncovered
                // (intentionally raster-only or otherwise declined) batches by the raster companion that writes the same HDR,
                // distance and focus plus zero guides and the far sentinel, so a later equal-depth raster winner replaces stale guides.
                var companionBound = false
                for batch in batches where !batch.cutout && !batch.media_facade {
                    let covers = covered(batch)
                    let filter = ray.splitRouteFilter
                    if (filter == .rayOnly && !covers) || (filter == .rasterOnly && covers) { continue }
                    // true = ray fragment, false = raster companion. Normally exactly one route per batch.
                    let routes: [Bool]
                    switch filter {
                    case .allViaRaster: routes = [false]
                    case .rasterBeforeRay where covers: routes = [false, true]
                    case .rasterAfterRay where covers: routes = [true, false]
                    default: routes = [covers]
                    }
                    for viaRay in routes {
                        drawCB.instanceBase = batch.first
                        colorEnc.setVertexBytes(&drawCB, length: MemoryLayout<FilmMetalDrawUniforms>.size, index: vsBufDraw)
                        if viaRay {
                            try bindRay(.opaque, snap, ray, primaryGlass: batch.primary_glass)
                            colorEnc.setFragmentBytes(&drawCB, length: MemoryLayout<FilmMetalDrawUniforms>.size, index: try ray.slots[.opaque]!.buffer("Draw"))
                            companionBound = false
                            rayReport.opaqueRayBatches += 1
                            rayReport.splitBatches += 1
                        } else {
                            guard let companion = ray.splitRasterCompanion, !ray.forceMissingSplitRasterCompanion else {
                                throw PreviewError("Split raster companion vanished after preflight.")
                            }
                            if bound != .raster { bindRasterFragment(); bound = .raster; companionBound = false }
                            if !companionBound { colorEnc.setRenderPipelineState(companion); companionBound = true }
                            colorEnc.setFragmentBytes(&drawCB, length: MemoryLayout<FilmMetalDrawUniforms>.size, index: psBufDraw)
                            rayReport.opaqueRasterBatches += 1
                            rayReport.splitRasterBatches += 1
                        }
                        if ray.captureSplitRoutes { rayReport.splitRoute.append(viaRay) }
                        colorEnc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: Int(batch.index_count), instanceCount: Int(batch.count))
                    }
                }
                splitEncoding = false
                colorEnc.endEncoding()
                if !rayReport.denoiseApplied {
                    try resolve.encodeResolve(command, into: targets.hdr, clearGraphHDR: true, heldPrior: heldPrior)
                    rayReport.splitApplied = true
                }

                let resumePass = MTLRenderPassDescriptor()
                for index in [0, 1, 7] {
                    let tex = index == 0 ? targets.hdr : (index == 1 ? targets.distance : targets.dofDistance)
                    resumePass.colorAttachments[index].texture = tex
                    resumePass.colorAttachments[index].loadAction = .load
                    resumePass.colorAttachments[index].storeAction = .store
                }
                resumePass.depthAttachment.texture = targets.depth
                resumePass.depthAttachment.loadAction = .load
                resumePass.depthAttachment.storeAction = needGlassPass || keepMotionDepth ? .store : .dontCare
                guard let resumed = command.makeRenderCommandEncoder(descriptor: resumePass) else {
                    throw PreviewError("Could not resume film mesh & sky color pass.")
                }
                resumed.label = "Film mesh, facade & sky pass (after split)"
                colorEnc = resumed
                configureRasterizer(colorEnc)
                bindVertexResources()
                bindRasterFragment()
                bound = .raster
                snap.declareResidency(colorEnc)
                colorEnc.setDepthStencilState(meshEqualDepthState)
            }

            // 3b. Alpha cutout mesh pass (FacadeFilter::All, DepthFunc = EQUAL, DepthWriteMask = ZERO, trilogy_renderer.cpp:4138)
            colorEnc.setRenderPipelineState(meshCutoutPipeline)
            if bound != .raster { bindRasterFragment(); bound = .raster }
            colorEnc.setFragmentBytes(&sceneCB, length: MemoryLayout<BooFilmSceneConstants>.size, index: cutoutPsBufScene)
            for batch in batches where batch.cutout {
                drawCB.instanceBase = batch.first
                colorEnc.setVertexBytes(&drawCB, length: MemoryLayout<FilmMetalDrawUniforms>.size, index: vsBufDraw)
                if let snap = raySnapshot, let ray = rayLighting, covered(batch) {
                    try bindRay(.cutout, snap, ray)
                    colorEnc.setFragmentBytes(&drawCB, length: MemoryLayout<FilmMetalDrawUniforms>.size, index: try ray.slots[.cutout]!.buffer("Draw"))
                    rayReport.cutoutRayBatches += 1
                } else {
                    if bound != .raster {
                        bindRasterFragment()
                        colorEnc.setRenderPipelineState(meshCutoutPipeline)
                        colorEnc.setFragmentBytes(&sceneCB, length: MemoryLayout<BooFilmSceneConstants>.size, index: cutoutPsBufScene)
                        bound = .raster
                    }
                    colorEnc.setFragmentBytes(&drawCB, length: MemoryLayout<FilmMetalDrawUniforms>.size, index: cutoutPsBufDraw)
                    rayReport.cutoutRasterBatches += 1
                }
                colorEnc.drawPrimitives(
                    type: .triangle,
                    vertexStart: 0,
                    vertexCount: Int(batch.index_count),
                    instanceCount: Int(batch.count))
            }

            // 3c. Media facade pass (FacadeFilter::FacadeOnly, DepthFunc = EQUAL, DepthWriteMask = ZERO, trilogy_renderer.cpp:4139-4145)
            if hasFacadeBatches {
                if bound != .raster { bindRasterFragment(); bound = .raster }
                colorEnc.setRenderPipelineState(facadePipeline)
                colorEnc.setFragmentBytes(&sceneCB, length: MemoryLayout<BooFilmSceneConstants>.size, index: facadePsBufScene)
                for batch in batches where !batch.cutout && batch.media_facade {
                    drawCB.instanceBase = batch.first
                    colorEnc.setVertexBytes(&drawCB, length: MemoryLayout<FilmMetalDrawUniforms>.size, index: vsBufDraw)
                    colorEnc.drawPrimitives(
                        type: .triangle,
                        vertexStart: 0,
                        vertexCount: Int(batch.index_count),
                        instanceCount: Int(batch.count))
                }
            }

            // 3d. Sky pass last at z = 1.0 (DepthFunc = LESS_EQUAL, DepthWriteMask = ZERO, trilogy_renderer.cpp:4148)
            colorEnc.setDepthStencilState(skyLessEqualDepthState)
            if let snap = raySnapshot, let ray = rayLighting {
                try bindRay(.sky, snap, ray)
                rayReport.skyRay = true
            } else {
                colorEnc.setRenderPipelineState(skyPipeline)
                colorEnc.setFragmentBytes(&sceneCB, length: MemoryLayout<BooFilmSceneConstants>.size, index: skyPsBufScene)
                colorEnc.setFragmentTexture(tensorFieldTex, index: skyPsTexTensor)
                colorEnc.setFragmentTexture(envHdrTex, index: skyPsTexEnvHdr)
                colorEnc.setFragmentSamplerState(linearClampSampler, index: skyPsSampLinearClamp)
                colorEnc.setFragmentSamplerState(equirectSampler, index: skyPsSampEquirect)
            }
            colorEnc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            colorEnc.endEncoding()

            // 4. Refractive glass snapshot & glass pass (src/render/trilogy_renderer.cpp:2224-2236, 4151-4191)
            // The snapshot blit also runs for a gate's explicit pre-glass diagnostic request, even with no glass draws.
            if needGlassPass || gatePreGlassRequested {
                guard let snapBlit = command.makeBlitCommandEncoder() else {
                    throw PreviewError("Could not start film glass snapshot blit pass.")
                }
                snapBlit.label = "Film glass color/distance snapshot"
                let fullSize = MTLSize(width: width, height: height, depth: 1)
                let zeroOrigin = MTLOrigin(x: 0, y: 0, z: 0)
                snapBlit.copy(
                    from: targets.hdr, sourceSlice: 0, sourceLevel: 0, sourceOrigin: zeroOrigin, sourceSize: fullSize,
                    to: targets.glassColor, destinationSlice: 0, destinationLevel: 0, destinationOrigin: zeroOrigin)
                snapBlit.copy(
                    from: targets.distance, sourceSlice: 0, sourceLevel: 0, sourceOrigin: zeroOrigin, sourceSize: fullSize,
                    to: targets.glassDistance, destinationSlice: 0, destinationLevel: 0, destinationOrigin: zeroOrigin)
                snapBlit.endEncoding()
                gatePreGlassRecorded = true
            }
            if needGlassPass {
                let glassPass = MTLRenderPassDescriptor()
                glassPass.colorAttachments[0].texture = targets.hdr
                glassPass.colorAttachments[0].loadAction = .load
                glassPass.colorAttachments[0].storeAction = .store

                glassPass.colorAttachments[1].texture = targets.distance
                glassPass.colorAttachments[1].loadAction = .load
                glassPass.colorAttachments[1].storeAction = .store

                glassPass.colorAttachments[7].texture = targets.dofDistance
                glassPass.colorAttachments[7].loadAction = .load
                glassPass.colorAttachments[7].storeAction = .store

                glassPass.depthAttachment.texture = targets.depth
                glassPass.depthAttachment.loadAction = .load
                glassPass.depthAttachment.storeAction = keepMotionDepth ? .store : .dontCare

                guard let glassEnc = command.makeRenderCommandEncoder(descriptor: glassPass) else {
                    throw PreviewError("Could not start film refractive glass pass.")
                }
                glassEnc.label = "Film refractive glass pass"
                configureRasterizer(glassEnc)
                glassEnc.setRenderPipelineState(meshGlassPipeline)
                glassEnc.setDepthStencilState(glassLessEqualWriteDepthState)

                glassEnc.setVertexBytes(&sceneCB, length: MemoryLayout<BooFilmSceneConstants>.size, index: vsBufScene)
                glassEnc.setVertexBuffer(vertexBuffer, offset: 0, index: vsBufVertices)
                glassEnc.setVertexBuffer(indexBuffer, offset: 0, index: vsBufIndices)
                glassEnc.setVertexBuffer(activeInstanceBuffer, offset: 0, index: vsBufInstances)
                glassEnc.setVertexBuffer(firstIndicesBuffer, offset: 0, index: vsBufFirstIndices)

                glassEnc.setFragmentBytes(&sceneCB, length: MemoryLayout<BooFilmSceneConstants>.size, index: glassPsBufScene)
                glassEnc.setFragmentBuffer(cityLightsBuffer, offset: 0, index: glassPsBufCityLights)
                glassEnc.setFragmentBuffer(cityLightCellsBuffer, offset: 0, index: glassPsBufCityLightCells)
                glassEnc.setFragmentBuffer(verifiedBuffer, offset: 0, index: glassPsBufVerified)

                glassEnc.setFragmentTexture(tensorFieldTex, index: glassPsTexTensor)
                glassEnc.setFragmentTexture(albedoAlphaTex, index: glassPsTexAlbedo)
                glassEnc.setFragmentTexture(normalTex, index: glassPsTexNormal)
                glassEnc.setFragmentTexture(ormtTex, index: glassPsTexOrmt)
                glassEnc.setFragmentTexture(envHdrTex, index: glassPsTexEnvHdr)
                glassEnc.setFragmentTexture(roomFacesTex, index: glassPsTexRoomFaces)
                glassEnc.setFragmentTexture(targets.glassColor, index: glassPsTexSceneColorCopy)
                glassEnc.setFragmentTexture(targets.glassDistance, index: glassPsTexSceneDepthCopy)
                glassEnc.setFragmentTexture(msGgxLutTex, index: glassPsTexMsGgxLut)
                glassEnc.setFragmentTexture(localProbesTex, index: glassPsTexLocalProbes)

                glassEnc.setFragmentSamplerState(linearClampSampler, index: glassPsSampLinearClamp)
                glassEnc.setFragmentSamplerState(anisoWrapSampler, index: glassPsSampAnisoWrap)
                glassEnc.setFragmentSamplerState(equirectSampler, index: glassPsSampEquirect)
                glassEnc.setFragmentSamplerState(linearWrapSampler, index: glassPsSampLinearWrap)

                for batch in glassBatches {
                    rayReport.glassRasterBatches += 1
                    // batch.two_sided -> s.rasterGlassTwoSided (CullMode = NONE, trilogy_renderer.cpp:2230, 4188);
                    // otherwise -> s.rasterGlass (CullMode = BACK, trilogy_renderer.cpp:2226, 4188)
                    glassEnc.setCullMode(batch.two_sided ? .none : .back)
                    drawCB.instanceBase = batch.first
                    glassEnc.setVertexBytes(&drawCB, length: MemoryLayout<FilmMetalDrawUniforms>.size, index: vsBufDraw)
                    glassEnc.setFragmentBytes(&drawCB, length: MemoryLayout<FilmMetalDrawUniforms>.size, index: glassPsBufDraw)
                    glassEnc.drawPrimitives(
                        type: .triangle,
                        vertexStart: 0,
                        vertexCount: Int(batch.index_count),
                        instanceCount: Int(batch.count))
                }
                glassEnc.endEncoding()
            }
        }

        // Include refractive glass and cutouts in the average. The particle,
        // lens, codec and interface passes are downstream of this history.
        if let heldKey, let heldPrior, let resolve = rayLighting?.splitResolve {
            try resolve.encodeHistory(command, hdr: targets.hdr, prior: heldPrior)
            history.record(heldKey, prior: heldPrior, command: command)
        }

        var motionVectors: FilmMotionBlur.Motion?
        #if BOO_FILM_TEMPORAL
        let litHDR: MTLTexture
        if let denoiseDraw, let denoiser, let split = splitTargets {
            litHDR = try denoiser.encode(command, draw: denoiseDraw, scene: sceneCB, geometry: motionGeometry(),
                                         hdr: targets.hdr, split: split)
            lastDenoise = denoiseDraw.sample
            motionVectors = denoiser.motion(of: denoiseDraw)
        } else { litHDR = targets.hdr }
        if let temporalDraw, let temporal {
            motionVectors = try temporal.drawMotion(command, draw: temporalDraw, scene: sceneCB, geometry: motionGeometry())
        }
        #else
        let litHDR = targets.hdr
        #endif
        #if BOO_FILM_FOG
        let sceneHDR: MTLTexture
        if let fogPass {
            sceneHDR = try fogPass.finish(command, hdr: litHDR, depth: targets.distance)
            lastFog = fogPass.sample
        } else { sceneHDR = litHDR }
        #else
        let sceneHDR = litHDR
        #endif

        // 4.5. Pass 1.5: Live 3D Particle Simulation (CSLiveParticlesSub, 8192 GpuLiveParticle x 32 B)
        //      + Instanced Soft-Depth Additive HDR Shading (VSLiveParticles + PSLiveParticles)
        //      (from src/render/m1_taipei_slice.cpp:4388-4489; assets/shaders/m1_taipei_slice.hlsl:5318-5770)
        // Also publish the orbital fallback. A cut must not retain the previous shot's ray badges.
        rayLighting?.lastReport = rayReport
        lastFrameDrewParticles = particlesEnabled && frameView.particle_draw_active && frameView.particle_draw_instances > 0
        lastFrameRotorWash = lastFrameDrewParticles && frameView.rotor_wash_constants.axis_and_motion.3 > 0
        if particlesEnabled {
            let activeParticleBuffer = particleBuffers[ringSlot]
            var partSceneCB = frameView.particle_scene_constants
            let dispatchCount = min(Self.maxSubParticles, Int(frameView.particle_dispatch_count))
            if dispatchCount > 0 {
                guard let partCs = command.makeComputeCommandEncoder() else {
                    throw PreviewError("Could not create live particles compute encoder.")
                }
                partCs.label = "Film CSLiveParticlesSub"
                partCs.setComputePipelineState(particlesSubPipeline)
                partCs.setBytes(&partSceneCB, length: MemoryLayout<BooFilmM1SceneConstants>.size, index: partCsBufScene)
                partCs.setBuffer(activeParticleBuffer, offset: 0, index: partCsBufOutParticles)
                partCs.dispatchThreadgroups(
                    MTLSize(width: (dispatchCount + 63) / 64, height: 1, depth: 1),
                    threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
                partCs.endEncoding()
            }

            if lastFrameDrewParticles {
                let partPass = MTLRenderPassDescriptor()
                partPass.colorAttachments[0].texture = sceneHDR
                partPass.colorAttachments[0].loadAction = .load
                partPass.colorAttachments[0].storeAction = .store

                guard let partEnc = command.makeRenderCommandEncoder(descriptor: partPass) else {
                    throw PreviewError("Could not start live particles HDR render pass.")
                }
                partEnc.label = "Film LiveParticles3D"
                configureRasterizer(partEnc, targetWidth: width, targetHeight: height)
                partEnc.setRenderPipelineState(particlesRenderPipeline)
                partEnc.setDepthStencilState(orbitalDepthState)

                var washCB = frameView.rotor_wash_constants
                partEnc.setVertexBytes(&partSceneCB, length: MemoryLayout<BooFilmM1SceneConstants>.size, index: partVsBufScene)
                partEnc.setVertexBytes(&washCB, length: MemoryLayout<BooFilmRotorWashConstants>.size, index: partVsBufRotorWash)
                partEnc.setVertexBuffer(activeParticleBuffer, offset: 0, index: partVsBufInParticles)

                partEnc.setFragmentBytes(&partSceneCB, length: MemoryLayout<BooFilmM1SceneConstants>.size, index: partPsBufScene)
                partEnc.setFragmentTexture(targets.distance, index: partPsTexSceneDepth)

                partEnc.drawPrimitives(
                    type: .triangle,
                    vertexStart: 0,
                    vertexCount: 6,
                    instanceCount: Int(frameView.particle_draw_instances))
                partEnc.endEncoding()
            }
        }

        // Windows CSNeuralComposite consumes the HDR scene after particles.
        // History, glass snapshots and linear depth are never re-graded in place.
        var postHDR = sceneHDR
        #if BOO_FILM_SHADING
        lastShading = nil
        lastCache = nil
        shadingFailed = shadingRequest.requested && shadingPass == nil
        cacheFailed = cacheRequest.requested && radiance == nil
        let beauty = !frameView.is_orbital && (sceneCB.interFlags >> 8) & 7 == 0
        // The learned model sees the original scene, before either comparison.
        // A second view of the same frame must never train it twice.
        var cacheImage: MTLTexture?
        if beauty, cacheRequest.requested, let radiance {
            if let output = radiance.encode(command, hdr: sceneHDR, depth: targets.distance,
                                            frame: presentationFrame, split: cacheRequest.split, canonical: canonical) {
                lastCache = output.sample
                cacheImage = output.image
            } else if canonical { cacheFailed = true }
        }
        if let cacheImage {
            postHDR = cacheImage
        } else if let shadingPass, beauty {
            if let (image, sample) = shadingPass.encode(command, source: sceneHDR, depth: targets.distance,
                                                        split: shadingRequest.split) {
                postHDR = image
                lastShading = sample
            } else {
                shadingFailed = true
            }
        }
        if canonical { presentationFrame &+= 1 }
        #endif

        // Before bloom, focus and grading, so highlights streak like light on film. HUD, captions and text are
        // drawn later. A cut or seek has no usable motion, and keeps the sharp picture.
        if wantBlur {
            do {
                let blur = try motionBlur.value()
                motionBlurHasHistory = true
                if motionVectors == nil {
                    motionVectors = try blur.drawMotion(command, view: frameView, slot: ringSlot, scene: sceneCB,
                                                        geometry: motionGeometry(), keepDepth: blurKeepsDepth)
                } else { blur.reset() }
                if let motionVectors {
                    postHDR = try blur.encode(command, source: postHDR, distance: targets.distance, motion: motionVectors)
                }
            } catch {
                motionBlurEnabled = false
                NSLog("Motion blur unavailable: %@", String(describing: error))
            }
        } else if canonical { resetMotionBlur() }

        // 5. Pass 2A & 2B: Six-Level Karis 13-Tap Downsample + Weighted 9-Tap Tent Additive HDR Bloom
        //    (from src/render/m1_taipei_slice.cpp:3931-3974; src/render/m1_post.hpp:9-64; assets/shaders/m1_taipei_slice.hlsl:1637-1728)
        let bloomCount = bloomEnabled ? max(1, min(FilmRasterTargets.maxBloomMips, Int(frameView.bloom_count))) : 0
        try withUnsafePointer(to: &frameView.bloom_down_constants) { tuplePtr in
            let downCBs = UnsafeRawPointer(tuplePtr).assumingMemoryBound(to: BooFilmPostConstants.self)
            for m in 0..<bloomCount {
                let srcTex = (m == 0) ? postHDR : targets.bloom[m - 1]
                let dstTex = targets.bloom[m]
                let pass = MTLRenderPassDescriptor()
                pass.colorAttachments[0].texture = dstTex
                pass.colorAttachments[0].loadAction = .dontCare
                pass.colorAttachments[0].storeAction = .store
                guard let enc = command.makeRenderCommandEncoder(descriptor: pass) else {
                    throw PreviewError("Could not start film bloom downsample pass \(m).")
                }
                enc.label = "Film PSBloomDownsample [\(m)]"
                configureRasterizer(enc, targetWidth: dstTex.width, targetHeight: dstTex.height)
                enc.setRenderPipelineState(bloomDownPipeline)
                enc.setDepthStencilState(orbitalDepthState)
                var cb = downCBs[m]
                enc.setFragmentBytes(&cb, length: MemoryLayout<BooFilmPostConstants>.size, index: bloomDownPsBufPost)
                enc.setFragmentTexture(srcTex, index: bloomDownPsTexSrc)
                enc.setFragmentSamplerState(linearClampSampler, index: bloomDownPsSampClamp)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                enc.endEncoding()
            }
        }

        if bloomCount >= 2 {
            try withUnsafePointer(to: &frameView.bloom_up_constants) { tuplePtr in
                let upCBs = UnsafeRawPointer(tuplePtr).assumingMemoryBound(to: BooFilmPostConstants.self)
                for m in (0..<(bloomCount - 1)).reversed() {
                    let dstIdx = m
                    let srcIdx = m + 1
                    let srcTex = targets.bloom[srcIdx]
                    let dstTex = targets.bloom[dstIdx]
                    let pass = MTLRenderPassDescriptor()
                    pass.colorAttachments[0].texture = dstTex
                    pass.colorAttachments[0].loadAction = .load // additive blend onto dstTex (m1_taipei_slice.cpp:3955, 3966)
                    pass.colorAttachments[0].storeAction = .store
                    guard let enc = command.makeRenderCommandEncoder(descriptor: pass) else {
                        throw PreviewError("Could not start film bloom upsample pass \(srcIdx)->\(dstIdx).")
                    }
                    enc.label = "Film PSBloomUpsample [\(srcIdx)->\(dstIdx)]"
                    configureRasterizer(enc, targetWidth: dstTex.width, targetHeight: dstTex.height)
                    enc.setRenderPipelineState(bloomUpPipeline)
                    enc.setDepthStencilState(orbitalDepthState)
                    var cb = upCBs[srcIdx]
                    enc.setFragmentBytes(&cb, length: MemoryLayout<BooFilmPostConstants>.size, index: bloomUpPsBufPost)
                    enc.setFragmentTexture(srcTex, index: bloomUpPsTexSrc)
                    enc.setFragmentSamplerState(linearClampSampler, index: bloomUpPsSampClamp)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                    enc.endEncoding()
                }
            }
        }

        // 6. Pass 3: Clean 16:9 Canvas Composite into R10G10B10A2_UNORM (.rgb10a2Unorm) CanvasClean
        //    Bokeh DoF, lateral CA, anamorphic streaks, lens ghosts/halo, halation, CDL+OkLab act print grade,
        //    sample-deterministic film grain & 10-bit IGN dither
        //    (from src/render/m1_taipei_slice.cpp:3980-4031; assets/shaders/m1_taipei_slice.hlsl:1818-2070)
        do {
            let compPass = MTLRenderPassDescriptor()
            compPass.colorAttachments[0].texture = targets.canvasClean
            compPass.colorAttachments[0].loadAction = .dontCare
            compPass.colorAttachments[0].storeAction = .store
            guard let compEnc = command.makeRenderCommandEncoder(descriptor: compPass) else {
                throw PreviewError("Could not start film composite canvas pass.")
            }
            compEnc.label = "Film PSCompositeCanvas"
            configureRasterizer(compEnc, targetWidth: width, targetHeight: height)
            compEnc.setRenderPipelineState(compositePipeline)
            compEnc.setDepthStencilState(orbitalDepthState)

            var compCB = frameView.composite_constants
            // See buildFilmPostChainConstants in film_core.cpp. Preserve the filmic tone map
            // and the source's comfort flags when bypassing individual lens effects.
            if !depthOfFieldEnabled { compCB.is_first_downsample &= ~0x20100 }
            // Zero focus weight selects autofocus, which still draws bokeh.
            lastFrameFocus = compCB.is_first_downsample & 0x1ff == 0x100
            if !bloomEnabled { compCB.is_first_downsample &= ~0x200 }
            if !filmGradeEnabled {
                // kGradeNeutral: identity slope, saturation, power and tints, zero offset.
                compCB.grade = (1, 1, 1, 1, 0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 1)
            }
            compEnc.setVertexBytes(&compCB, length: MemoryLayout<BooFilmPostConstants>.size, index: compVsBufPost)
            compEnc.setVertexTexture(targets.distance, index: compVsTexDist)

            compEnc.setFragmentBytes(&compCB, length: MemoryLayout<BooFilmPostConstants>.size, index: compPsBufPost)
            // Streaks and halation sample the mip chain independently of bloom_intensity.
            // Bind the immutable zero pixel to every input when both bloom passes are skipped.
            func bloomTexture(_ mip: Int) -> MTLTexture {
                guard bloomCount > 0 else { return blackTexture }
                return targets.bloom[max(0, min(bloomCount - 1, mip))]
            }
            compEnc.setFragmentTexture(postHDR, index: compPsTexHdr)
            compEnc.setFragmentTexture(bloomTexture(0), index: compPsTexBloom0)
            compEnc.setFragmentTexture(targets.dofDistance, index: compPsTexDofDist)
            compEnc.setFragmentTexture(bloomTexture(Int(frameView.halo_a_mip)), index: compPsTexHaloA)
            compEnc.setFragmentTexture(bloomTexture(Int(frameView.halo_b_mip)), index: compPsTexHaloB)
            compEnc.setFragmentSamplerState(linearClampSampler, index: compPsSampClamp)
            compEnc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            compEnc.endEncoding()
        }

        // 6.5. The two MetalFX routes share one output canvas before clean delivery.
        let presentSrcTex: MTLTexture
        let presentSrcWidth: Int
        let presentSrcHeight: Int
        if let fx = activeSpatialFX {
            #if BOO_FILM_TEMPORAL
            if let temporalDraw, let temporal {
                lastTemporal = try temporal.encode(command, draw: temporalDraw, scene: sceneCB,
                                                   input: targets.canvasClean, output: fx.outputTexture)
            }
            #endif
            if !scaleTemporally {
                fx.scaler.colorTexture = targets.canvasClean
                fx.scaler.outputTexture = fx.outputTexture
                fx.scaler.inputContentWidth = width
                fx.scaler.inputContentHeight = height
                fx.scaler.encode(commandBuffer: command)
            }
            presentSrcTex = fx.outputTexture
            presentSrcWidth = fx.outputWidth
            presentSrcHeight = fx.outputHeight
        } else {
            presentSrcTex = targets.canvasClean
            presentSrcWidth = width
            presentSrcHeight = height
        }

        // At this point the canvas includes the grade and any MetalFX pass.
        // The codec, dither, letterbox, HUD and captions are downstream.
        #if BOO_FILM_TEMPORAL
        if wantInterpolation {
            interpolation?.encode(command, view: frameView, slot: ringSlot, scene: sceneCB, sceneID: sceneID,
                                  edition: edition, geometry: motionGeometry(), clean: presentSrcTex,
                                  temporal: lastTemporal, shared: scaleTemporally ? temporal?.motionTargets : nil)
        } else { interpolation?.reset() }
        #endif
        #if BOO_FILM_CLEAN
        if !suspendCleanFeed {
            cleanFeed?.record(command, clean: presentSrcTex, sample: frameView.film_sample, scene: sceneID,
                              edition: edition, scaled: activeSpatialFX != nil, live: live)
        }
        #endif

        try captureClean?(presentSrcTex)

        // 7. Pass 4: Swapchain / Capture 16:9 Letterbox Catmull-Rom Blit + Codec Substitute + 8-bit IGN Dither
        //    (from src/render/m1_taipei_slice.cpp:4712-5021, 5346-5353; assets/shaders/m1_taipei_slice.hlsl:2224-2254, 3080-3180, 5238-5275)
        let presentPassDesc: MTLRenderPassDescriptor
        var scratchForFlip: MTLTexture?
        if flipVertical {
            if flipScratchTex?.width != destWidth || flipScratchTex?.height != destHeight {
                let sDesc = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .bgra8Unorm, width: destWidth, height: destHeight, mipmapped: false)
                sDesc.storageMode = .private
                sDesc.usage = [.renderTarget]
                guard let sTex = device.makeTexture(descriptor: sDesc) else {
                    throw PreviewError("Could not allocate vertical-flip diagnostic scratch texture.")
                }
                sTex.label = "Film flipScratch"
                flipScratchTex = sTex
            }
            guard let sTex = flipScratchTex else {
                throw PreviewError("Missing vertical-flip scratch texture.")
            }
            scratchForFlip = sTex
            let sPass = MTLRenderPassDescriptor()
            sPass.colorAttachments[0].texture = sTex
            sPass.colorAttachments[0].loadAction = .dontCare
            sPass.colorAttachments[0].storeAction = .store
            presentPassDesc = sPass
        } else {
            presentPassDesc = outputPass
        }

        do {
            #if BOO_FILM_TEMPORAL
            let displayTexture = displayedPair?.midpoint ?? presentSrcTex
            let displayTime = displayedPair?.middleSeconds ?? filmSeconds
            #else
            let displayTexture = presentSrcTex
            let displayTime = filmSeconds
            #endif
            var presentCB = BooFilmPresentConstants()
            let targetBits: UInt32 = (destination.pixelFormat == .bgr10a2Unorm || destination.pixelFormat == .rgb10a2Unorm) ? 10 : 8
            boo_film_build_present_constants(
                displayTime,
                UInt32(destWidth),
                UInt32(destHeight),
                UInt32(presentSrcWidth),
                UInt32(presentSrcHeight),
                targetBits,
                editionCode,
                filmSeed,
                showPresentOverlay,
                codecHijackActive,
                &presentCB)

            #if BOO_FILM_CODEC
            let decoded = codec?.record(command, clean: presentSrcTex, constants: presentCB,
                                        sample: frameView.film_sample, scene: sceneID, live: live)
            let codecTexture = decoded ?? blackTexture
            if decoded != nil { presentCB.hud_flags |= 1 << 13 }
            #else
            let codecTexture = blackTexture
            #endif
            try drawCanvas(command, pass: presentPassDesc, source: displayTexture, codec: codecTexture, constants: presentCB)
        }

        if let sTex = scratchForFlip {
            guard let flipBlit = command.makeBlitCommandEncoder() else {
                throw PreviewError("Could not create vertical-flip diagnostic blit encoder.")
            }
            flipBlit.label = "Film vertical-flip diagnostic copy"
            let rowSize = MTLSize(width: destWidth, height: 1, depth: 1)
            for y in 0..<destHeight {
                flipBlit.copy(
                    from: sTex,
                    sourceSlice: 0,
                    sourceLevel: 0,
                    sourceOrigin: MTLOrigin(x: 0, y: y, z: 0),
                    sourceSize: rowSize,
                    to: destination,
                    destinationSlice: 0,
                    destinationLevel: 0,
                    destinationOrigin: MTLOrigin(x: 0, y: destHeight - 1 - y, z: 0))
            }
            flipBlit.endEncoding()
        }

        lastFrameScaled = activeSpatialFX != nil
        lastFrameResolution = (width, height, outputCanvasWidth, outputCanvasHeight)
        return postHDR
    }

    // PSPresent is a full-screen triangle. The attachment defines the viewport
    // and scissor. Both kinds of frame receive fresh letterboxing and dither.
    private func drawCanvas(_ command: MTLCommandBuffer, pass presentPassDesc: MTLRenderPassDescriptor,
                            source presentSrcTex: MTLTexture, codec codecTexture: MTLTexture,
                            constants: BooFilmPresentConstants) throws {
        var presentCB = constants
        guard let presEnc = command.makeRenderCommandEncoder(descriptor: presentPassDesc) else {
            throw PreviewError("Could not start film present pass.")
        }
        presEnc.label = "Film PSPresentLetterboxHud"
        presEnc.setFrontFacing(.clockwise)
        presEnc.setCullMode(.none)
        presEnc.setRenderPipelineState(presentPipeline)
        presEnc.setDepthStencilState(orbitalDepthState)
        presEnc.setFragmentBytes(&presentCB, length: MemoryLayout<BooFilmPresentConstants>.size, index: presPsBufPresent)
        presEnc.setFragmentTexture(presentSrcTex, index: presPsTexClean)
        presEnc.setFragmentTexture(presentSrcTex, index: presPsTexAbCompare)
        presEnc.setFragmentTexture(codecTexture, index: presPsTexCodec)
        presEnc.setFragmentTexture(dummyUiTextTex, index: presPsTexUiText)
        presEnc.setFragmentSamplerState(linearClampSampler, index: presPsSampClamp)
        presEnc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        presEnc.endEncoding()
    }

    #if BOO_FILM_TEMPORAL
    var showInterpolatedFrame = false
    var displayedPair: FilmInterpolation.Pair? {
        showInterpolatedFrame && interpolate ? interpolation?.pair : nil
    }

    // Present the already-rendered endpoint on the next refresh. No second
    // simulation, learning, codec or clean-feed submission occurs here.
    func presentEndpoint(_ cmd: MTLCommandBuffer, pass: MTLRenderPassDescriptor,
                         pair: FilmInterpolation.Pair, edition: FilmEdition, overlay: Bool, hijack: Bool) throws {
        guard let dest = pass.colorAttachments[0].texture else { throw PreviewError("Missing endpoint drawable") }
        var constants = BooFilmPresentConstants()
        boo_film_build_present_constants(pair.seconds, UInt32(dest.width), UInt32(dest.height),
            UInt32(pair.source.width), UInt32(pair.source.height), 8, edition == .midnight ? 1 : 0,
            filmSeed, overlay, hijack, &constants)
        try drawCanvas(cmd, pass: pass, source: pair.source, codec: blackTexture, constants: constants)
    }
    #endif

    /// Gate-only copy of a deform patch's source vertices (the frame view's pointers die at the next prepare).
    struct GatePatchData {
        let firstVertex: Int
        let vertexCount: Int
        let bytes: Data
    }

    /// Headless gate capture: one production frame plus byte copies of the HDR, linear distance and DoF distance
    /// attachments, and the opt-in ray counters. Not used by playback.
    struct GateCapture {
        var width = 0, height = 0
        var output: [UInt8] = []        // BGRA8 presented output before the Swift HUD
        var canvasClean: [UInt32] = []  // RGB10A2 words of targets.canvasClean: the graded graph target before presentation
        var scaledClean: [UInt32] = []  // optional independent read of the MetalFX result
        var hdr: [UInt16] = []          // RGBA16F bits
        var distance: [UInt32] = []     // R32F bits (linear depth)
        var dofDistance: [UInt32] = []  // R32F bits (focus distance)
        var gpuMilliseconds = 0.0
        var report: FilmRayLighting.FrameReport?
        var counters: [FilmRayLighting.Variant: [UInt32]] = [:]
        /// Counters of the exact split draw (same layout as `counters`) and, when the gate asked, a readback of the private
        /// base after the spatial add and the packed modulation guide. Empty/nil unless the frame split.
        var splitCounters: [UInt32] = []
        var splitBase: [UInt16] = []
        var splitModulation: [UInt32] = []
        /// RGBA16F after opaque (including primary ray glass), cutout, facade and sky, before snapshot glass and particles.
        var preGlassHDR: [UInt16] = []
    }

    /// `motionBlur` is off by default: most gates compare exact pictures of one moment, however they reached it.
    func gateCapture(width outW: Int, height outH: Int, filmSeconds: Double, sceneID: String, edition: FilmEdition,
                     capturePreGlass: Bool = false, showPresentOverlay: Bool = false,
                     codecHijackActive: Bool = false, captureScaledClean: Bool = false, held: Bool = false,
                     canonical: Bool = true, motionBlur: Bool = false,
                     live: FilmLiveControls? = nil) throws -> GateCapture {
        gatePreGlassRequested = capturePreGlass
        gatePreGlassRecorded = false
        let blurWasOn = motionBlurEnabled
        if !motionBlur { motionBlurEnabled = false }
        defer {
            gatePreGlassRequested = false; gatePreGlassRecorded = false
            if !motionBlur { motionBlurEnabled = blurWasOn }
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: outW, height: outH, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = .renderTarget
        guard let output = device.makeTexture(descriptor: desc), let command = queue.makeCommandBuffer() else {
            throw PreviewError("Gate capture could not allocate its target.")
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = output
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        let hdr = try encode(command, to: pass, filmSeconds: filmSeconds, sceneID: sceneID, edition: edition,
                             showPresentOverlay: showPresentOverlay, codecHijackActive: codecHijackActive,
                             live: held ? FilmLiveControls(held: true) : live, canonical: canonical)
        if capturePreGlass && !gatePreGlassRecorded {
            throw PreviewError("Gate pre-glass capture requested but this frame recorded no pre-glass snapshot (orbital or non-graph path).")
        }
        guard let targets, let blit = command.makeBlitCommandEncoder() else { throw PreviewError("Gate capture has no targets.") }
        func readback(_ tex: MTLTexture, bytesPerPixel: Int) throws -> MTLBuffer {
            let rowBytes = tex.width * bytesPerPixel
            guard let buffer = device.makeBuffer(length: rowBytes * tex.height, options: .storageModeShared) else {
                throw PreviewError("Gate capture readback allocation failed.")
            }
            blit.copy(from: tex, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: tex.width, height: tex.height, depth: 1),
                      to: buffer, destinationOffset: 0, destinationBytesPerRow: rowBytes,
                      destinationBytesPerImage: rowBytes * tex.height)
            return buffer
        }
        let hdrBuf = try readback(hdr, bytesPerPixel: 8)
        let distBuf = try readback(targets.distance, bytesPerPixel: 4)
        let dofBuf = try readback(targets.dofDistance, bytesPerPixel: 4)
        let cleanBuf = try readback(targets.canvasClean, bytesPerPixel: 4)
        let scaledBuf = try (captureScaledClean && lastFrameScaled ? spatialState?.outputTexture : nil)
            .map { try readback($0, bytesPerPixel: 4) }
        let glassBuf = capturePreGlass ? try readback(targets.glassColor, bytesPerPixel: 8) : nil
        let glassCount = targets.glassColor.width * targets.glassColor.height * 4
        blit.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else { throw PreviewError("Gate capture failed: \(String(describing: command.error))") }

        var result = GateCapture()
        result.width = hdr.width; result.height = hdr.height
        result.gpuMilliseconds = (command.gpuEndTime - command.gpuStartTime) * 1000
        result.output = [UInt8](repeating: 0, count: outW * outH * 4)
        result.output.withUnsafeMutableBytes {
            output.getBytes($0.baseAddress!, bytesPerRow: outW * 4, from: MTLRegionMake2D(0, 0, outW, outH), mipmapLevel: 0)
        }
        let n = hdr.width * hdr.height
        result.hdr = Array(UnsafeBufferPointer(start: hdrBuf.contents().assumingMemoryBound(to: UInt16.self), count: n * 4))
        result.distance = Array(UnsafeBufferPointer(start: distBuf.contents().assumingMemoryBound(to: UInt32.self), count: n))
        result.dofDistance = Array(UnsafeBufferPointer(start: dofBuf.contents().assumingMemoryBound(to: UInt32.self), count: n))
        if let glassBuf {
            result.preGlassHDR = Array(UnsafeBufferPointer(start: glassBuf.contents().assumingMemoryBound(to: UInt16.self), count: glassCount))
        }
        result.canvasClean = Array(UnsafeBufferPointer(start: cleanBuf.contents().assumingMemoryBound(to: UInt32.self),
                                                       count: targets.canvasClean.width * targets.canvasClean.height))
        if let scaledBuf {
            result.scaledClean = Array(UnsafeBufferPointer(start: scaledBuf.contents().assumingMemoryBound(to: UInt32.self),
                                                          count: scaledBuf.length / 4))
        }
        if let ray = rayLighting {
            result.report = ray.lastReport
            for (variant, buffer) in ray.verified {
                result.counters[variant] = Array(UnsafeBufferPointer(start: buffer.contents().assumingMemoryBound(to: UInt32.self), count: 16))
            }
            if ray.lastReport.splitApplied || ray.lastReport.denoiseApplied, let split = ray.splitVerified {
                result.splitCounters = Array(UnsafeBufferPointer(start: split.contents().assumingMemoryBound(to: UInt32.self), count: 16))
                if let cap = ray.splitResolve?.lastCapture {
                    result.splitBase = Array(UnsafeBufferPointer(start: cap.base.contents().assumingMemoryBound(to: UInt16.self), count: cap.width * cap.height * 4))
                    result.splitModulation = Array(UnsafeBufferPointer(start: cap.modulation.contents().assumingMemoryBound(to: UInt32.self), count: cap.width * cap.height * 4))
                }
            }
        }
        return result
    }

    func renderCaptureAndVerify(
        to texture: MTLTexture,
        filmSeconds: Double,
        sceneID: String,
        edition: FilmEdition,
        flipVertical: Bool,
        showPresentOverlay: Bool = false,
        codecHijackActive: Bool = false,
        afterPresent: ((MTLCommandBuffer) throws -> Void)? = nil
    ) throws -> (gpuMilliseconds: Double, hdrNonFiniteComponents: Int) {
        guard let command = queue.makeCommandBuffer() else {
            throw PreviewError("Could not create film capture command buffer.")
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store

        let hdrTex = try encode(
            command,
            to: pass,
            filmSeconds: filmSeconds,
            sceneID: sceneID,
            edition: edition,
            flipVertical: flipVertical,
            showPresentOverlay: showPresentOverlay,
            codecHijackActive: codecHijackActive)
        if let afterPresent {
            try afterPresent(command)
        }
        let rowBytes = hdrTex.width * 4 * MemoryLayout<UInt16>.stride
        let totalBytes = rowBytes * hdrTex.height
        guard let readback = device.makeBuffer(length: totalBytes, options: .storageModeShared),
              let copy = command.makeBlitCommandEncoder() else {
            throw PreviewError("Could not allocate film HDR readback buffer.")
        }
        copy.label = "Readback SceneHDR finite check"
        copy.copy(
            from: hdrTex,
            sourceSlice: 0,
            sourceLevel: 0,
            sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
            sourceSize: MTLSize(width: hdrTex.width, height: hdrTex.height, depth: 1),
            to: readback,
            destinationOffset: 0,
            destinationBytesPerRow: rowBytes,
            destinationBytesPerImage: totalBytes)
        copy.endEncoding()

        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else {
            throw PreviewError("Metal failed to render film raster pass: \(String(describing: command.error))")
        }

        let words = readback.contents().assumingMemoryBound(to: UInt16.self)
        let componentCount = hdrTex.width * hdrTex.height * 4
        var nonFinite = 0
        for i in 0..<componentCount {
            if !Float16(bitPattern: words[i]).isFinite {
                nonFinite += 1
            }
        }
        if nonFinite > 0 {
            throw PreviewError("Film SceneHDR produced \(nonFinite) NaN/Inf components at t=\(filmSeconds)s.")
        }
        return ((command.gpuEndTime - command.gpuStartTime) * 1000.0, nonFinite)
    }
}
