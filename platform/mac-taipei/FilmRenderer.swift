import CoreGraphics
import CoreText
import Foundation
import Metal
import simd

struct FilmSceneState {
    let index: Int32
    let id: String
    let startSeconds: Double
    let endSeconds: Double
    let progress: Float
    let filmSeconds: Double
    let sample: Int64
}

private struct FilmOverlayUniforms {
    var cardRect: SIMD4<Float>
    var textRect: SIMD4<Float>
    var barRect: SIMD4<Float>
    var params: SIMD4<Float> // x = progress, y = cornerRadiusY, z = aspect, w = borderThicknessY
}

private let filmOverlayShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct FilmOverlayUniforms {
    float4 cardRect;
    float4 textRect;
    float4 barRect;
    float4 params;
};

struct FilmOverlayOut {
    float4 position [[position]];
    float2 screenUV;
};

vertex FilmOverlayOut filmOverlayVertex(uint vid [[vertex_id]],
                                        constant FilmOverlayUniforms& u [[buffer(0)]]) {
    const float2 corners[4] = {
        float2(0.0, 0.0),
        float2(1.0, 0.0),
        float2(0.0, 1.0),
        float2(1.0, 1.0)
    };
    float2 uv = mix(u.cardRect.xy, u.cardRect.zw, corners[vid]);
    FilmOverlayOut out;
    out.position = float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 0.0, 1.0);
    out.screenUV = uv;
    return out;
}

static float roundedBoxSDF(float2 p, float2 halfSize, float radius) {
    float2 q = abs(p) - halfSize + float2(radius);
    return length(max(q, float2(0.0))) + min(max(q.x, q.y), 0.0) - radius;
}

fragment float4 filmOverlayFragment(FilmOverlayOut in [[stage_in]],
                                    constant FilmOverlayUniforms& u [[buffer(0)]],
                                    texture2d<float> labelTex [[texture(0)]],
                                    sampler linearClamp [[sampler(0)]]) {
    float aspect = u.params.z;
    float2 center = 0.5 * (u.cardRect.xy + u.cardRect.zw);
    float2 halfSize = 0.5 * (u.cardRect.zw - u.cardRect.xy);
    float2 p = float2((in.screenUV.x - center.x) * aspect, in.screenUV.y - center.y);
    float2 hs = float2(halfSize.x * aspect, halfSize.y);
    float dist = roundedBoxSDF(p, hs, u.params.y);
    float aa = max(fwidth(dist), 0.0015);
    float cardMask = 1.0 - smoothstep(-aa, aa, dist);
    if (cardMask <= 0.001) {
        discard_fragment();
    }

    // Premultiplied dark slate card backdrop
    float4 col = float4(float3(0.04, 0.05, 0.08) * 0.80, 0.80);

    // Subtle crisp border inside the card edge
    float borderThickness = u.params.w;
    float borderMask = (1.0 - smoothstep(-aa, aa, dist)) * smoothstep(-borderThickness - aa, -borderThickness + aa, dist);
    float4 border = float4(float3(0.85, 0.92, 1.0) * (0.28 * borderMask), 0.28 * borderMask);
    col = border + col * (1.0 - border.a);

    // CoreText scene-id label texture (premultiplied BGRA8)
    float2 uv = in.screenUV;
    if (uv.x >= u.textRect.x && uv.x <= u.textRect.z && uv.y >= u.textRect.y && uv.y <= u.textRect.w) {
        float2 textUV = (uv - u.textRect.xy) / (u.textRect.zw - u.textRect.xy);
        float4 t = labelTex.sample(linearClamp, textUV);
        col = t + col * (1.0 - t.a);
    }

    // Scene progress bar
    if (uv.x >= u.barRect.x && uv.x <= u.barRect.z && uv.y >= u.barRect.y && uv.y <= u.barRect.w) {
        float2 barCenter = 0.5 * (u.barRect.xy + u.barRect.zw);
        float2 barHalf = 0.5 * (u.barRect.zw - u.barRect.xy);
        float2 bp = float2((uv.x - barCenter.x) * aspect, uv.y - barCenter.y);
        float2 bhs = float2(barHalf.x * aspect, barHalf.y);
        float barDist = roundedBoxSDF(bp, bhs, barHalf.y);
        float barMask = 1.0 - smoothstep(-aa, aa, barDist);
        if (barMask > 0.001) {
            float barX = clamp((uv.x - u.barRect.x) / max(1e-5, u.barRect.z - u.barRect.x), 0.0, 1.0);
            float filled = 1.0 - smoothstep(u.params.x - 0.002, u.params.x + 0.002, barX);
            float4 track = float4(float3(1.0) * 0.22, 0.22);
            float4 fill = float4(float3(0.32, 0.86, 0.96) * 0.96, 0.96);
            float4 bar = mix(track, fill, filled) * barMask;
            col = bar + col * (1.0 - bar.a);
        }
    }

    return col * cardMask;
}
"""

/// What the film is actually doing right now, read without touching the GPU.
struct LiveFilmState {
    var internalHeight: Int
    var outputHeight: Int
    var scaledWithMetalFX: Bool
    var scaledWithoutMetalFX: Bool
    var metalFXSupported: Bool
    var particlesDrawn: Bool
    var rotorWash: Bool
}

final class FilmRenderer {
    let pipeline: TaipeiPipeline
    let resourcesURL: URL
    let sampleRate: Int32
    let durationSamples: Int64
    let seed: UInt64

    var edition: FilmEdition
    var enableSignalHijack = false
    #if BOO_FILM_DIRECTOR
    var director: FilmDirector?
    #endif
    var useMetalFX = true {
        didSet {
            filmMeshRenderer?.useMetalFX = useMetalFX
        }
    }
    // The HUD can change these before the first frame or between any two draws.
    // Keep the preloaded mesh in sync without rebuilding its assets or pipelines.
    var renderHeightLimit: Int? {
        didSet { filmMeshRenderer?.renderHeightLimit = renderHeightLimit }
    }
    var neuralCausticsEnabled: Bool {
        didSet { filmMeshRenderer?.useTensorCaustics = neuralCausticsEnabled }
    }
    var particlesEnabled = true {
        didSet { filmMeshRenderer?.particlesEnabled = particlesEnabled }
    }
    var bloomEnabled = true {
        didSet { filmMeshRenderer?.bloomEnabled = bloomEnabled }
    }
    var filmGradeEnabled = true {
        didSet { filmMeshRenderer?.filmGradeEnabled = filmGradeEnabled }
    }
    var depthOfFieldEnabled = true {
        didSet { filmMeshRenderer?.depthOfFieldEnabled = depthOfFieldEnabled }
    }
    var reactiveAudioEnabled = true {
        didSet {
            #if BOO_FILM_DIRECTOR
            if oldValue != reactiveAudioEnabled { director?.reset() }
            #endif
        }
    }

    var durationSeconds: Double {
        Double(durationSamples) / Double(sampleRate)
    }

    private struct OverlayCacheKey: Equatable {
        let sceneIndex: Int32
        let wholeSeconds: Int
        let edition: FilmEdition
    }

    private static let labelTexWidth = 860
    private static let labelTexHeight = 80

    /// Compiled from source beside the film's own pipelines; `preloadFilmRaster` reports a failure.
    private let overlayPipeline: Background<MTLRenderPipelineState>
    private let overlaySampler: MTLSamplerState
    // Immutable once published: every text change allocates a new texture, so a command buffer still
    // in flight keeps reading the one it was encoded with.
    private var labelTexture: MTLTexture
    private let labelTextureDescriptor: MTLTextureDescriptor
    private var cachedOverlayKey: OverlayCacheKey?
    private var filmMeshRenderer: FilmMeshRenderer?
    var demoMesh: FilmMeshRenderer? { filmMeshRenderer }

    init(pipeline: TaipeiPipeline, resourcesURL: URL, edition: FilmEdition = .family) throws {
        self.pipeline = pipeline
        neuralCausticsEnabled = pipeline.wantsNeuralCaustics
        self.resourcesURL = resourcesURL
        self.edition = edition
        let info = boo_timeline_info()
        self.sampleRate = info.sample_rate > 0 ? info.sample_rate : Int32(TaipeiSampleRate)
        self.durationSamples = info.duration_samples > 0
            ? info.duration_samples
            : Int64(360) * Int64(self.sampleRate)
        self.seed = info.seed > 0 ? info.seed : 266203

        let device = pipeline.device
        overlayPipeline = Background {
            let overlayLibrary = try StartupTrace.span("overlay shader from source") {
                try device.makeLibrary(source: filmOverlayShaderSource, options: nil)
            }
            guard let vertexFn = overlayLibrary.makeFunction(name: "filmOverlayVertex"),
                  let fragmentFn = overlayLibrary.makeFunction(name: "filmOverlayFragment") else {
                throw PreviewError("Could not build the film overlay Metal shader.")
            }

            let desc = MTLRenderPipelineDescriptor()
            desc.label = "Film scene overlay"
            desc.vertexFunction = vertexFn
            desc.fragmentFunction = fragmentFn
            let attachment = desc.colorAttachments[0]!
            attachment.pixelFormat = .bgra8Unorm
            attachment.isBlendingEnabled = true
            attachment.sourceRGBBlendFactor = .one
            attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
            attachment.sourceAlphaBlendFactor = .one
            attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try StartupTrace.span("pipeline Film scene overlay") { try device.makeRenderPipelineState(descriptor: desc) }
        }

        let samplerDesc = MTLSamplerDescriptor()
        samplerDesc.minFilter = .linear
        samplerDesc.magFilter = .linear
        samplerDesc.sAddressMode = .clampToEdge
        samplerDesc.tAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: samplerDesc) else {
            throw PreviewError("Could not create the film overlay sampler.")
        }
        overlaySampler = sampler

        let texDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: Self.labelTexWidth,
            height: Self.labelTexHeight,
            mipmapped: false
        )
        texDesc.storageMode = .shared
        texDesc.usage = .shaderRead
        guard let tex = device.makeTexture(descriptor: texDesc) else {
            throw PreviewError("Could not allocate the film overlay label texture.")
        }
        tex.label = "Film scene label"
        labelTexture = tex
        labelTextureDescriptor = texDesc
    }

    func sceneState(at filmSeconds: Float) -> FilmSceneState {
        let totalSeconds = durationSeconds
        let clampedAtEnd = totalSeconds > 0
            && Double(filmSeconds) >= totalSeconds
            && Double(filmSeconds) <= totalSeconds + 1e-4
        let wrappedSeconds: Double
        if clampedAtEnd {
            wrappedSeconds = totalSeconds
        } else if totalSeconds > 0 {
            var t = Double(filmSeconds).truncatingRemainder(dividingBy: totalSeconds)
            if t < 0 { t += totalSeconds }
            wrappedSeconds = t
        } else {
            wrappedSeconds = max(0, Double(filmSeconds))
        }

        let rate = Double(sampleRate)
        let rawSample = Int64((wrappedSeconds * rate).rounded(.down))
        let sample: Int64
        if clampedAtEnd && durationSamples > 0 {
            sample = durationSamples
        } else if durationSamples > 0 {
            sample = ((rawSample % durationSamples) + durationSamples) % durationSamples
        } else {
            sample = max(0, rawSample)
        }

        let index = boo_timeline_scene_at(sample)
        let scene = boo_timeline_scene(index)
        let id = scene.id.map { String(cString: $0) } ?? "unknown"
        let startSeconds = Double(scene.start_sample) / rate
        let endSeconds = Double(scene.end_sample) / rate
        let span = max(1, scene.end_sample - scene.start_sample)
        let progress = Float(min(1.0, max(0.0, Double(sample - scene.start_sample) / Double(span))))
        return FilmSceneState(
            index: index,
            id: id,
            startSeconds: startSeconds,
            endSeconds: endSeconds,
            progress: progress,
            filmSeconds: wrappedSeconds,
            sample: sample
        )
    }

    @discardableResult
    func encode(_ cmd: MTLCommandBuffer, to target: MTLRenderPassDescriptor,
                filmSeconds: Float, showOverlay: Bool = false) throws -> FilmSceneState {
        let state = sceneState(at: filmSeconds)
        let m1Period = Float(TaipeiDurationSeconds)
        let isDirectM1 = filmSeconds >= 0 && filmSeconds < m1Period

        let m1Seconds: Float
        if isDirectM1 {
            m1Seconds = filmSeconds
        } else {
            var wrapped = state.filmSeconds.truncatingRemainder(dividingBy: Double(TaipeiDurationSeconds))
            if wrapped < 0 { wrapped += Double(TaipeiDurationSeconds) }
            m1Seconds = Float(wrapped)
        }

        try pipeline.encode(cmd, to: target, seconds: m1Seconds)

        if showOverlay {
            guard let destination = target.colorAttachments[0].texture else {
                throw PreviewError("The film overlay needs an output texture.")
            }
            try encodeOverlay(cmd, to: destination, state: state)
        }
        return state
    }

    func renderAndWait(to texture: MTLTexture, filmSeconds: Float, showOverlay: Bool = false) throws -> (gpuMilliseconds: Double, scene: FilmSceneState) {
        guard let command = pipeline.queue.makeCommandBuffer() else {
            throw PreviewError("Could not create the Metal command buffer.")
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        let scene = try encode(command, to: pass, filmSeconds: filmSeconds, showOverlay: showOverlay)
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else {
            throw PreviewError("Metal failed to render: \(String(describing: command.error))")
        }
        return ((command.gpuEndTime - command.gpuStartTime) * 1000, scene)
    }

    #if BOO_FILM_CODEC
    var codec: FilmCodec? { filmMeshRenderer?.codec }

    func enableHardwareCodec() throws {
        let mesh = try ensureFilmMeshRenderer()
        mesh.codec?.stop()
        mesh.codec = FilmCodec(function: pipeline.makeFunction(named: "filmCodec709"))
    }

    func disableHardwareCodec() {
        codec?.stop()
        filmMeshRenderer?.codec = nil
    }
    #endif

    /// Headless graph checks only. Playback never calls this.
    func receiverCheckRenderer() throws -> FilmMeshRenderer { try ensureFilmMeshRenderer() }

    func preloadFilmRaster() throws {
        _ = try ensureFilmMeshRenderer()
        _ = try overlayPipeline.value()
    }

    var tensorCausticsSupported: Bool {
        filmMeshRenderer?.supportsMetal4TensorCaustics ?? pipeline.device.supportsFamily(.apple10)
    }

    var usesFilmTensorCaustics: Bool {
        neuralCausticsEnabled && tensorCausticsSupported
    }

    /// Use the same completed command as the HUD. The playhead, drawable
    /// size and automatic budget may already belong to the next frame.
    func completedFilmState(_ frame: DemoFrame?) -> LiveFilmState? {
        guard let frame, let size = frame.resolution, let mesh = filmMeshRenderer else { return nil }
        let resized = size.width != size.outputWidth || size.height != size.outputHeight
        return LiveFilmState(internalHeight: size.height, outputHeight: size.outputHeight,
                             scaledWithMetalFX: frame.scaled, scaledWithoutMetalFX: resized && !frame.scaled,
                             metalFXSupported: mesh.supportsMetalFXSpatial,
                             particlesDrawn: frame.particles, rotorWash: frame.rotorWash)
    }

    /// Offscreen diagnostics can also inspect the plan for a requested canvas.
    func liveFilmState(outputWidth: Int, outputHeight: Int, filmSeconds: Float) -> LiveFilmState? {
        guard let mesh = filmMeshRenderer, outputWidth > 0, outputHeight > 0 else { return nil }
        let plan = mesh.resolutionPlan(outputWidth: outputWidth, outputHeight: outputHeight,
                                       sceneID: sceneState(at: filmSeconds).id)
        var state = LiveFilmState(internalHeight: outputHeight, outputHeight: outputHeight, scaledWithMetalFX: false,
                                  scaledWithoutMetalFX: false, metalFXSupported: mesh.supportsMetalFXSpatial,
                                  particlesDrawn: mesh.lastFrameDrewParticles, rotorWash: mesh.lastFrameRotorWash)
        switch plan {
        case .native(_, let h):
            state.internalHeight = h
        case .scaledMetalFX(_, let h, _, _):
            state.internalHeight = h
            state.scaledWithMetalFX = true
        case .scaledPresent(_, let h, _, _):
            state.internalHeight = h
            state.scaledWithoutMetalFX = true
        }
        return state
    }

    func filmResolutionModeTag(outputWidth: Int, outputHeight: Int, sceneID: String) throws -> String {
        let meshRenderer = try ensureFilmMeshRenderer()
        return meshRenderer.resolutionModeTag(outputWidth: outputWidth, outputHeight: outputHeight, sceneID: sceneID)
    }

    @discardableResult
    func recordFilmGpuTime(sceneID: String, outputHeight: Int, gpuMs: Double) -> Bool {
        filmMeshRenderer?.recordMeasuredGpuTime(sceneID: sceneID, outputHeight: outputHeight, gpuMs: gpuMs) ?? false
    }

    private func ensureFilmMeshRenderer() throws -> FilmMeshRenderer {
        if let existing = filmMeshRenderer { return existing }
        let created = try StartupTrace.span("film renderer, all") { try FilmMeshRenderer(
            device: pipeline.device,
            queue: pipeline.queue,
            resourcesURL: resourcesURL,
            seed: seed,
            useTensorCaustics: neuralCausticsEnabled,
            useMetalFX: useMetalFX) }
        created.renderHeightLimit = renderHeightLimit
        created.particlesEnabled = particlesEnabled
        created.bloomEnabled = bloomEnabled
        created.filmGradeEnabled = filmGradeEnabled
        created.depthOfFieldEnabled = depthOfFieldEnabled
        filmMeshRenderer = created
        return created
    }

    @discardableResult
    func encodeFilmRaster(
        _ cmd: MTLCommandBuffer,
        to target: MTLRenderPassDescriptor,
        filmSeconds: Float,
        flipVertical: Bool = false,
        showOverlay: Bool = false,
        codecHijackActive: Bool? = nil,
        live: FilmLiveControls? = nil
    ) throws -> FilmSceneState {
        let state = sceneState(at: filmSeconds)
        let meshRenderer = try ensureFilmMeshRenderer()
        var controls = live
        if !reactiveAudioEnabled {
            controls?.audioLow = 0
            controls?.audioMid = 0
            controls?.audioHigh = 0
            controls?.audioBeat = 0
            controls?.audioLevel = 0
            #if BOO_FILM_DIRECTOR
            controls?.directorEnvelope = nil
            #endif
        }
        #if BOO_FILM_DIRECTOR
        if let director, let live = controls {
            let mood = director.evaluate(seconds: Float(state.filmSeconds), edition: edition,
                                         envelope: live.directorEnvelope, playing: live.directorPlaying)
            controls?.mood = mood
            director.observe(cmd, applied: mood?.inferred == true)
        }
        #endif
        _ = try meshRenderer.encode(
            cmd,
            to: target,
            filmSeconds: Float(state.filmSeconds),
            sceneID: state.id,
            edition: edition,
            flipVertical: flipVertical,
            showPresentOverlay: showOverlay,
            codecHijackActive: codecHijackActive ?? enableSignalHijack,
            live: controls)
        if showOverlay {
            guard let destination = target.colorAttachments[0].texture else {
                throw PreviewError("The film overlay needs an output texture.")
            }
            #if BOO_FILM_TEMPORAL
            let displayed = meshRenderer.displayedPair.map { sceneState(at: $0.middleSeconds) } ?? state
            #else
            let displayed = state
            #endif
            try encodeOverlay(cmd, to: destination, state: displayed)
        }
        return state
    }

    #if BOO_FILM_TEMPORAL
    func presentEndpoint(_ cmd: MTLCommandBuffer, pass: MTLRenderPassDescriptor,
                         pair: FilmInterpolation.Pair, overlay: Bool) throws {
        guard let mesh = demoMesh, let texture = pass.colorAttachments[0].texture else {
            throw PreviewError("Missing endpoint surface")
        }
        try mesh.presentEndpoint(cmd, pass: pass, pair: pair, edition: edition, overlay: overlay, hijack: enableSignalHijack)
        if overlay { try encodeOverlay(cmd, to: texture, state: sceneState(at: pair.seconds)) }
    }
    #endif

    func renderFilmRasterAndWait(
        to texture: MTLTexture,
        filmSeconds: Float,
        codecHijackActive: Bool? = nil,
        live: FilmLiveControls? = nil
    ) throws -> (gpuMilliseconds: Double, scene: FilmSceneState, cpuMilliseconds: Double) {
        let cpuStart = DispatchTime.now().uptimeNanoseconds
        guard let command = pipeline.queue.makeCommandBuffer() else {
            throw PreviewError("Could not create the film raster Metal command buffer.")
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        let scene = try encodeFilmRaster(
            command,
            to: pass,
            filmSeconds: filmSeconds,
            flipVertical: false,
            showOverlay: false,
            codecHijackActive: codecHijackActive,
            live: live)
        command.commit()
        let cpuMilliseconds = Double(DispatchTime.now().uptimeNanoseconds - cpuStart) / 1e6
        command.waitUntilCompleted()
        guard command.status == .completed else {
            throw PreviewError("Metal failed to render film raster frame: \(String(describing: command.error))")
        }
        return ((command.gpuEndTime - command.gpuStartTime) * 1000.0, scene, cpuMilliseconds)
    }

    /// Export the clean RGB10A2 frame before dither, broadcast effects or UI.
    /// This is a blocking, one-shot file export. The live receiver stays GPU-only.
    func exportCleanFrame(seconds: Float, height: Int, to url: URL) throws {
        let mesh = try ensureFilmMeshRenderer()
        let state = sceneState(at: seconds)
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: height * 16 / 9, height: height, mipmapped: false)
        desc.storageMode = .private
        desc.usage = .renderTarget
        guard let output = mesh.device.makeTexture(descriptor: desc),
              let command = mesh.queue.makeCommandBuffer() else {
            throw PreviewError("Could not allocate clean export targets.")
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = output
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .dontCare
        var copy: (buffer: MTLBuffer, width: Int, height: Int, pitch: Int)?
        try mesh.encode(command, to: pass, filmSeconds: Float(state.filmSeconds),
                        sceneID: state.id, edition: edition, captureClean: { canvas in
            let pitch = (canvas.width * 4 + 255) & ~255
            guard canvas.pixelFormat == .rgb10a2Unorm,
                  let buffer = mesh.device.makeBuffer(length: pitch * canvas.height, options: .storageModeShared),
                  let blit = command.makeBlitCommandEncoder() else {
                throw PreviewError("Could not read the clean RGB10A2 canvas.")
            }
            blit.copy(from: canvas, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                      sourceSize: MTLSize(width: canvas.width, height: canvas.height, depth: 1),
                      to: buffer, destinationOffset: 0, destinationBytesPerRow: pitch,
                      destinationBytesPerImage: pitch * canvas.height)
            blit.endEncoding()
            copy = (buffer, canvas.width, canvas.height, pitch)
        })
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed, let copy else {
            throw PreviewError("Clean export failed: \(String(describing: command.error))")
        }
        let rowBytes = copy.width * 4
        var packed = Data(count: rowBytes * copy.height)
        packed.withUnsafeMutableBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            for y in 0..<copy.height {
                base.advanced(by: y * rowBytes).copyMemory(
                    from: copy.buffer.contents().advanced(by: y * copy.pitch), byteCount: rowBytes)
            }
        }
        try packed.write(to: url, options: .atomic)
        print("Clean RGB10A2 LE | \(copy.width)×\(copy.height) | sample \(state.sample) | \(packed.count) bytes | \(url.path)")
    }

    func renderFilmRasterCaptureAndWait(
        to texture: MTLTexture,
        filmSeconds: Float,
        flipVertical: Bool = false,
        showOverlay: Bool = false,
        codecHijackActive: Bool? = nil
    ) throws -> (gpuMilliseconds: Double, scene: FilmSceneState, hdrNonFiniteComponents: Int) {
        let state = sceneState(at: filmSeconds)
        let meshRenderer = try ensureFilmMeshRenderer()
        let overlayHook: ((MTLCommandBuffer) throws -> Void)? = showOverlay
            ? { cmd in try self.encodeOverlay(cmd, to: texture, state: state) }
            : nil
        let (gpuMs, nonFinite) = try meshRenderer.renderCaptureAndVerify(
            to: texture,
            filmSeconds: Float(state.filmSeconds),
            sceneID: state.id,
            edition: edition,
            flipVertical: flipVertical,
            showPresentOverlay: showOverlay,
            codecHijackActive: codecHijackActive ?? enableSignalHijack,
            afterPresent: overlayHook)
        return (gpuMs, state, nonFinite)
    }

    private func encodeOverlay(_ cmd: MTLCommandBuffer, to destination: MTLTexture, state: FilmSceneState) throws {
        let wholeSeconds = max(0, Int(floor(state.filmSeconds)))
        let key = OverlayCacheKey(sceneIndex: state.index, wholeSeconds: wholeSeconds, edition: edition)
        if cachedOverlayKey != key {
            try rasterizeSceneLabel(state: state, wholeSeconds: wholeSeconds, edition: edition)
            cachedOverlayKey = key
        }

        let width = Float(destination.width)
        let height = Float(destination.height)
        let aspect = max(0.1, width / max(1.0, height))

        let marginY: Float = 0.036
        let marginX: Float = marginY / aspect
        let padY: Float = 0.014
        let padX: Float = padY / aspect
        let textH: Float = 0.058
        let labelAspect = Float(Self.labelTexWidth) / Float(Self.labelTexHeight)
        let textW: Float = textH * labelAspect / aspect
        let gapY: Float = 0.008
        let barH: Float = 0.012

        let cardW = textW + 2.0 * padX
        let cardH = padY + textH + gapY + barH + padY
        let cardX0 = marginX
        let cardY1 = 1.0 - marginY
        let cardY0 = cardY1 - cardH
        let cardX1 = cardX0 + cardW

        let textX0 = cardX0 + padX
        let textY0 = cardY0 + padY
        let textRect = SIMD4<Float>(textX0, textY0, textX0 + textW, textY0 + textH)

        let barX0 = cardX0 + padX
        let barY0 = textY0 + textH + gapY
        let barRect = SIMD4<Float>(barX0, barY0, cardX1 - padX, barY0 + barH)

        var uniforms = FilmOverlayUniforms(
            cardRect: SIMD4<Float>(cardX0, cardY0, cardX1, cardY1),
            textRect: textRect,
            barRect: barRect,
            params: SIMD4<Float>(state.progress, 0.016, aspect, max(0.002, 1.25 / max(1.0, height)))
        )

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = destination
        pass.colorAttachments[0].loadAction = .load
        pass.colorAttachments[0].storeAction = .store
        let pipelineState = try overlayPipeline.value()
        guard let encoder = cmd.makeRenderCommandEncoder(descriptor: pass) else {
            throw PreviewError("Could not start the film overlay render pass.")
        }
        encoder.label = "Film scene overlay"
        encoder.setRenderPipelineState(pipelineState)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<FilmOverlayUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<FilmOverlayUniforms>.stride, index: 0)
        encoder.setFragmentTexture(labelTexture, index: 0)
        encoder.setFragmentSamplerState(overlaySampler, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
    }

    private func rasterizeSceneLabel(state: FilmSceneState, wholeSeconds: Int, edition: FilmEdition) throws {
        let width = Self.labelTexWidth
        let height = Self.labelTexHeight
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        let sceneCount = max(1, Int(boo_timeline_scene_count()))
        let prefixText = String(format: "%02d/%02d  ", Int(state.index) + 1, sceneCount)
        let timeText = String(format: "  %02d:%02d", wholeSeconds / 60, wholeSeconds % 60)
        let editionText = "  ·  \(edition.rawValue)"

        let prefixFont = CTFontCreateWithName("Menlo-Bold" as CFString, 24, nil)
        let titleFont = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, 27, nil)
        let metaFont = CTFontCreateWithName("Menlo-Bold" as CFString, 23, nil)
        let prefixColor = CGColor(colorSpace: colorSpace, components: [0.38, 0.88, 0.98, 1.0])!
        let titleColor = CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 1.0])!
        let timeColor = CGColor(colorSpace: colorSpace, components: [0.92, 0.95, 1.0, 1.0])!
        let editionColor = edition == .midnight
            ? CGColor(colorSpace: colorSpace, components: [0.96, 0.44, 0.84, 1.0])!
            : CGColor(colorSpace: colorSpace, components: [0.62, 0.92, 0.78, 1.0])!

        let attributed = NSMutableAttributedString()
        attributed.append(NSAttributedString(
            string: prefixText,
            attributes: [
                kCTFontAttributeName as NSAttributedString.Key: prefixFont,
                kCTForegroundColorAttributeName as NSAttributedString.Key: prefixColor
            ]
        ))
        attributed.append(NSAttributedString(
            string: state.id,
            attributes: [
                kCTFontAttributeName as NSAttributedString.Key: titleFont,
                kCTForegroundColorAttributeName as NSAttributedString.Key: titleColor
            ]
        ))
        attributed.append(NSAttributedString(
            string: timeText,
            attributes: [
                kCTFontAttributeName as NSAttributedString.Key: metaFont,
                kCTForegroundColorAttributeName as NSAttributedString.Key: timeColor
            ]
        ))
        attributed.append(NSAttributedString(
            string: editionText,
            attributes: [
                kCTFontAttributeName as NSAttributedString.Key: metaFont,
                kCTForegroundColorAttributeName as NSAttributedString.Key: editionColor
            ]
        ))

        let line = CTLineCreateWithAttributedString(attributed)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let lineWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let baselineY = (CGFloat(height) - (ascent + descent)) * 0.5 + descent
        let maxDrawWidth = CGFloat(width - 16)
        let scaleX = lineWidth > maxDrawWidth && lineWidth > 0 ? maxDrawWidth / lineWidth : 1.0

        let ok: Bool = pixels.withUnsafeMutableBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress,
                  let ctx = CGContext(data: base,
                                      width: width,
                                      height: height,
                                      bitsPerComponent: 8,
                                      bytesPerRow: bytesPerRow,
                                      space: colorSpace,
                                      bitmapInfo: bitmapInfo) else {
                return false
            }
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            ctx.setAllowsFontSmoothing(true)
            ctx.setShouldSmoothFonts(true)
            ctx.textMatrix = CGAffineTransform(scaleX: scaleX, y: 1.0)
            ctx.textPosition = CGPoint(x: 8, y: baselineY)
            CTLineDraw(line, ctx)

            guard let fresh = pipeline.device.makeTexture(descriptor: labelTextureDescriptor) else { return false }
            fresh.label = "Film scene label"
            fresh.replace(
                region: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0,
                withBytes: base,
                bytesPerRow: bytesPerRow
            )
            labelTexture = fresh
            return true
        }
        if !ok {
            throw PreviewError("Could not rasterize the scene overlay text.")
        }
    }
}
