import Metal

enum FilmBackgroundRoute: Equatable {
    case taipeiPrototype
    case neutralPlaceholder
    case dawnClearSky
    case sanctuarySky
    case shanghaiSky
    case shenzhenSky
    case orbital
}
enum FilmParticleStatus: Equatable {
    case pending
    case drawn(Int)
    case rotorWash
    case skipped(String)
    case unavailable(String)
    case disabled
}
private func particleSkipReason(_ sample: Int64) -> String {
    if sample < 0 || sample >= 360 * 48000 { return "outside the film" }
    if sample >= 82 * 48000 && sample < 90 * 48000 { return "Shanghai insert" }
    if sample >= 295 * 48000 && sample < 301 * 48000 { return "orbital cutaway" }
    return "source cue excludes particles"
}
private struct OrbitalConstants { var time:Float; var aspect:Float; var height:UInt32; var flags:UInt32 }
struct FilmDirectorMood { let lightTension:Float; let bloom:Float; let spectralShift:Float }

// Where an authored scene/background is not yet ported, do not let unrelated
// Taipei prototype geometry obscure the meshes that are present.
func filmBackgroundRoute(at seconds: Float) -> FilmBackgroundRoute {
    if seconds >= 295 && seconds < 301 { return .orbital }
    if seconds >= 82 && seconds < 90 { return .shanghaiSky }
    if seconds >= 90 && seconds < 245 { return .sanctuarySky }
    if seconds >= 245 && seconds < 275 { return .shenzhenSky }
    if seconds >= 338.5 && seconds < 360 { return .dawnClearSky }
    return (seconds >= 335.5 && seconds < 360) ? .neutralPlaceholder : .taipeiPrototype
}

private struct TaipeiTargets {
    let hdr: MTLTexture
    let distance: MTLTexture
    let meshDistance: MTLTexture
    let depth: MTLTexture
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
        meshDistance = try makeTarget(.r32Float, width, height, "Combined scene distance")
        depth = try makeTarget(.depth32Float, width, height, "Mesh depth")
        bloom = try (1...Int(TaipeiBloomLevels)).map { level in
            try makeTarget(.rgba16Float, max(1, width >> level), max(1, height >> level), "Bloom \(level)")
        }
    }
}

final class TaipeiPipeline {
    let device: MTLDevice
    let queue: MTLCommandQueue
    private let library: MTLLibrary
    private let tensorPipeline: MTLComputePipelineState
    private let sirenWeights: MTLBuffer?
    private let scenePipeline: MTLRenderPipelineState
    private let orbitalPipeline: MTLRenderPipelineState
    private let dawnPipeline: MTLRenderPipelineState
    private let sanctuaryPipeline: MTLRenderPipelineState?
    let sanctuaryUnavailableReason: String?
    private let shenzhenPipeline: MTLRenderPipelineState?
    let shenzhenUnavailableReason: String?
    private let shanghaiPipeline: MTLRenderPipelineState?
    let shanghaiUnavailableReason: String?
    private let bloomDown: MTLRenderPipelineState
    private let bloomUp: MTLRenderPipelineState
    private let composite: MTLRenderPipelineState
    private let mesh: FilmMeshRenderer
    private let sharedCameraGate = FilmSharedCamera()
    private var expectedSourceEditionToken: UInt64?
    // Internal preflight for a future coherent edition control. The player
    // remains Family; calling this alone does not complete edition support.
    func expectSourceEditionToken(_ token: UInt64) {
        if expectedSourceEditionToken != token {
            expectedSourceEditionToken=token
            sharedCameraGate.expectEditionToken(token)
#if BOO_ORIGINAL_RAY_OVERLAY
            originalRayPass?.invalidate()
            sourceResolve?.invalidate()
#endif
        }
    }
    private let partialRayShadow: FilmRayShadowRenderer?
    private var particleRenderer: FilmParticleRenderer?
    private var particleFailure: String?
    private var rotorRenderer: RotorWashRenderer?
    private var rotorFailure: String?
    private(set) var particleStatus: FilmParticleStatus = .pending
    let rayShadowUnavailableReason: String?
    private let tensorField: MTLTexture
    private let filmTensorCues: FilmTensorCueSheet?
    private(set) var originalTensorStatus = "Inactive: source overlay not selected"
    private(set) var originalTensorPhase: Float?
    private let linearClamp: MTLSamplerState
    private let environmentSampler: MTLSamplerState
    private var targets: TaipeiTargets?
    private let originalOpaque: OriginalOpaqueRenderer?
#if BOO_ORIGINAL_RAY_OVERLAY
    private var originalRayPass: FilmRayPass?
    private var sourceResolve: SourceRayGraphResolve?
    // A caller that elects to abandon a successfully encoded but uncommitted frame
    // must relinquish its private resolve textures.
    func discardOriginalRayCommand(_ command:MTLCommandBuffer) {sourceResolve?.pass.discardUncommitted(command)}
    private var resolveLoadFailure: String?
    private(set) var sourceResolveStatus = "Off"
    private(set) var sourceSpatialEncoded = false
    // A held offline capture owner must freeze all sample-independent render inputs and advance
    // revision if they change. Ordinary playback never declares a held sample.
    func setHeldRayFrame(_ request:SourceRayHold?) { sourceResolve?.hold=request }

    private let originalRayCityRequested = ProcessInfo.processInfo.environment["BOO_ORIGINAL_CITY_RAYS"] == "1"
    private(set) var originalRayCityStatus = "Off"
    var failRayCityCountForTesting = false
    private(set) var originalRayStatus = "Off"
    private(set) var originalRayEncoded = false
    private(set) var originalPathLevel = 0
    private(set) var originalPathEvidence: FilmPathEvidence?
    private(set) var originalPathConfigurationError: String?
    @discardableResult func setOriginalPathLevel(_ level: Int) -> Bool {
        guard (0...3).contains(level) else { return false }
        if let pass=originalRayPass, !pass.configurePathLevel(UInt(level),varySeed:false,seed:0) { return false }
        sourceResolve?.invalidate()
        originalPathLevel=level; originalPathConfigurationError=nil
        originalPathEvidence=nil; originalRayEncoded=false
        if originalRayPass != nil { originalRayStatus="Waiting for an exact source ray scene" }
        return true
    }
    // An offline renderer or a caller that already owns the actual future
    // source inputs may prepare them without touching the active camera gate.
    // Unknown future live inputs must take the ordinary fallback.
    func prefetchOriginalRay(sample: Int64, timeline: UInt64, live: FilmLiveSceneResult,
                             camera: FilmSharedCameraSnapshot) -> Bool {
        guard let ray = originalRayPass, sample >= 0, !live.seeking.boolValue else { return false }
        if originalOpaque?.sourcePracticalEnabled == true && originalOpaque?.sourcePracticalReady == true {
            ray.invalidate(); originalRayStatus = "Ray fallback: source practical lights unavailable to ray shading"; return false
        }
        guard sourceResolve?.hold == nil else { return false }
        var value = live, snapshot = camera
        return ray.prefetchSample(UInt64(sample), timeline:timeline, live:&value, camera:&snapshot, allowPartial:true)
    }

#endif
    private(set) var originalCityMotionStatus = "Off"
    private(set) var originalCityMotionSolidPackets = 0
    private let originalCityMotionRequested = ProcessInfo.processInfo.environment["BOO_ORIGINAL_CITY_MOTION"] == "1"
    var failCityMotionForTesting = false
    private(set) var originalFacadeStatus = "Off"
    private let originalFacadeRequested = ProcessInfo.processInfo.environment["BOO_ORIGINAL_FACADES"] == "1"
    private(set) var originalOpaqueStatus = "Off: using the current experimental mesh renderer"
    private(set) var originalTaipeiDepthReplaced = false
    private(set) var originalLiveStatus = "Inactive: no valid live input"
    private let originalCityRequested = ProcessInfo.processInfo.environment["BOO_ORIGINAL_CITY"] == "1"
    private let originalCityCacheRequested = ProcessInfo.processInfo.environment["BOO_ORIGINAL_CITY_CACHE"] == "1"
    private(set) var originalCityCacheStatus = "Off"
    private(set) var originalCityStatus = "Off"
    private(set) var originalCityPackets = 0
    private(set) var originalCityBatches = 0
    private let originalGlassRequested = ProcessInfo.processInfo.environment["BOO_ORIGINAL_GLASS"] == "1"
    func prewarmSourceGlass() {
        if originalGlassRequested { originalOpaque?.prewarmOriginalGlass() }
    }
    private let extendedGlassRequested = ProcessInfo.processInfo.environment["BOO_ORIGINAL_GLASS_EXTENDED"] == "1"
    private(set) var extendedGlassStatus = "Off"
    private(set) var extendedGlassCopiedPixels = 0
    // Set only by the offscreen verifier. Exercises recovery after legacy geometry was omitted.
    var failExtendedGlassForTesting = false
    var failSourcePoolForTesting = false
    var failSharedCameraForTesting = false
    var failSharedGlassForTesting = false
    var failSharedExtendedCameraForTesting = false
    var failSharedExtendedIrisForTesting = false
    var forceFullGlassCopyForTesting = false
    private(set) var originalGlassStatus = "Off"
    private(set) var originalGlassPackets = 0
    private var originalDistance: MTLTexture?
    private var glassSnapshot: (color: MTLTexture, distance: MTLTexture)?
    private(set) var dawnWindowActive = false
    private(set) var orchidGlassActive = false
    private(set) var bakedClothStatus = "Inactive"

    var usesNeuralCaustics: Bool { sirenWeights != nil }
    var environmentUsesFallback: Bool { mesh.environmentUsesFallback }

    init(libraryURL: URL, useNeuralCaustics: Bool, assetRoot: URL, useRayShadow: Bool = false) throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw PreviewError("A Metal device is required.")
        }
        self.device = device
        self.queue = queue
        queue.label = "Taipei render queue"
        let library = try device.makeLibrary(URL: libraryURL)
        self.library = library
        filmTensorCues = try? FilmTensorCueSheet(url: assetRoot.appendingPathComponent("cues/film_360s.json"))
#if BOO_ORIGINAL_RAY_OVERLAY
        if let raw=ProcessInfo.processInfo.environment["BOO_ORIGINAL_PATH_LEVEL"], !raw.isEmpty {
            if let value=["0":0,"1":1,"2":2,"3":3][raw] { originalPathLevel=value }
            else { originalPathConfigurationError="Invalid path level. Use 0, 1, 2 or 3. Ordinary shading selected." }
        }
#endif
        if let dir = ProcessInfo.processInfo.environment["BOO_ORIGINAL_OPAQUE_DIR"], !dir.isEmpty {
            do {
                let renderer = try OriginalOpaqueRenderer(device:device, assetRoot:assetRoot,
                    shaderDirectory:URL(fileURLWithPath:dir,isDirectory:true))
                renderer.sourceWetnessEnabled = ProcessInfo.processInfo.environment["BOO_ORIGINAL_WETNESS"] != "0"
                renderer.sourcePracticalEnabled = ProcessInfo.processInfo.environment["BOO_ORIGINAL_PRACTICAL_LIGHTS"] == "1"
                renderer.sourceFacadeEnabled = originalFacadeRequested
                renderer.sourceCityMotionEnabled = originalCityMotionRequested
#if BOO_ORIGINAL_RAY_OVERLAY
                if let rayDir = ProcessInfo.processInfo.environment["BOO_ORIGINAL_RAY_DIR"], !rayDir.isEmpty,
                   ProcessInfo.processInfo.environment["BOO_ALLOW_PARTIAL_RAY_SCENE"] == "1" {
                    do {
                        let pass = try renderer.makeRayPass(raster:URL(fileURLWithPath:dir,isDirectory:true),
                                                            rays:URL(fileURLWithPath:rayDir,isDirectory:true))
                        pass.sourceWetnessEnabled = renderer.sourceWetnessEnabled
                        guard pass.configurePathLevel(UInt(originalPathLevel),varySeed:false,seed:0) else { throw PreviewError("Original path level unavailable") }
                        originalRayPass = pass
                        if let directory=ProcessInfo.processInfo.environment["BOO_ORIGINAL_RAY_RESOLVE_DIR"], !directory.isEmpty {
                            do {
                                let r=try SourceRayGraphResolve(queue:queue,directory:URL(fileURLWithPath:directory,isDirectory:true))
                                guard pass.enableSourceSplit() else {throw PreviewError(pass.status)}
                                sourceResolve=r;sourceResolveStatus="Waiting for original split ray inputs"
                            } catch { resolveLoadFailure=String(describing:error);sourceResolveStatus="Source resolve unavailable. "+String(describing:error) }
                        }
                        originalRayStatus = "Waiting for an exact source ray scene"
                    } catch { originalRayStatus = "Ray fallback: \(error.localizedDescription)" }
                }
#endif
                originalOpaque = renderer
                originalOpaqueStatus = "Configured: source opaque overlay in selected scenes; glass, cutouts and other geometry use fallback"
            } catch {
                originalOpaque = nil
                originalOpaqueStatus = "Fallback: original opaque diagnostic unavailable (\(error)); using current renderer"
            }
        } else { originalOpaque = nil }
        mesh = try FilmMeshRenderer(device: device, library: library, assetRoot: assetRoot,
                                    colorFormat: .rgba16Float, sceneOcclusion: true)
        do {
            particleRenderer = try FilmParticleRenderer(device:device,library:library,
                cueSheet:assetRoot.appendingPathComponent("cues/film_360s.json"))
            particleFailure = nil
        } catch {
            particleRenderer = nil
            particleFailure = String(describing:error)
        }
        do {
            rotorRenderer = try RotorWashRenderer(device:device,library:library,
                cueSheet:assetRoot.appendingPathComponent("cues/film_360s.json"))
            rotorFailure = nil
        } catch {
            rotorRenderer = nil
            rotorFailure = String(describing:error)
        }
        if useRayShadow {
            do {
                partialRayShadow = try FilmRayShadowRenderer(device: device, queue: queue, library: library, assetRoot: assetRoot)
                rayShadowUnavailableReason = nil
            } catch {
                partialRayShadow = nil
                rayShadowUnavailableReason = String(describing: error)
            }
        } else {
            partialRayShadow = nil
            rayShadowUnavailableReason = nil
        }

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
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }

        if useNeuralCaustics, #available(macOS 26.0, *), device.supportsFamily(.apple10) {
            let byteCount = Int(TaipeiSirenHalfWords) * MemoryLayout<UInt16>.stride
            guard let weights = device.makeBuffer(length: byteCount, options: .storageModeShared) else {
                throw PreviewError("Could not allocate the SIREN weights.")
            }
            weights.label = "Boo Sah Sah SIREN weights"
            taipeiSirenWeights(weights.contents().assumingMemoryBound(to: UInt16.self))
            sirenWeights = weights
            tensorPipeline = try device.makeComputePipelineState(function: function("taipeiSirenCaustics"))
            guard tensorPipeline.threadExecutionWidth == 32 else {
                throw PreviewError("The SIREN kernel requires 32 threads per SIMD group.")
            }
        } else {
            sirenWeights = nil
            tensorPipeline = try device.makeComputePipelineState(function: function("CSLiveTensorSub"))
        }
        scenePipeline = try renderPipeline("PSRasterTaipeiScene", formats: [.rgba16Float, .r32Float])
        orbitalPipeline = try renderPipeline("PSOrbital", formats: [.rgba16Float, .r32Float])
        dawnPipeline = try renderPipeline("PSDawnSky", formats: [.rgba16Float, .r32Float])
        do { sanctuaryPipeline = try renderPipeline("PSSanctuarySky",formats:[.rgba16Float,.r32Float]); sanctuaryUnavailableReason=nil }
        catch { sanctuaryPipeline=nil; sanctuaryUnavailableReason=String(describing:error) }
        do { shenzhenPipeline = try renderPipeline("PSShenzhenSky",formats:[.rgba16Float,.r32Float]); shenzhenUnavailableReason=nil }
        catch { shenzhenPipeline=nil; shenzhenUnavailableReason=String(describing:error) }
        do { shanghaiPipeline = try renderPipeline("PSShanghaiSky",formats:[.rgba16Float,.r32Float]); shanghaiUnavailableReason=nil }
        catch { shanghaiPipeline=nil; shanghaiUnavailableReason=String(describing:error) }
        bloomDown = try renderPipeline("PSBloomDownsample", formats: [.rgba16Float])
        bloomUp = try renderPipeline("PSBloomUpsample", formats: [.rgba16Float], additive: true)
        composite = try renderPipeline("PSCompositeCanvas", vertex: "VSCompositeCanvas", formats: [.bgra8Unorm])

        let tensorDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: 320, height: 180, mipmapped: false)
        tensorDescriptor.storageMode = .private
        tensorDescriptor.usage = [.shaderRead, .shaderWrite]
        guard let tensorField = device.makeTexture(descriptor: tensorDescriptor) else {
            throw PreviewError("Could not allocate the Tensor substitute field.")
        }
        tensorField.label = "Tensor substitute field"
        self.tensorField = tensorField

        let sampler = MTLSamplerDescriptor()
        sampler.minFilter = .linear
        sampler.magFilter = .linear
        sampler.sAddressMode = .clampToEdge
        sampler.tAddressMode = .clampToEdge
        guard let linearClamp = device.makeSamplerState(descriptor: sampler) else {
            throw PreviewError("Could not create the bloom and composite sampler.")
        }
        self.linearClamp = linearClamp
        sampler.sAddressMode = .repeat
        sampler.tAddressMode = .clampToEdge
        guard let environmentSampler = device.makeSamplerState(descriptor:sampler) else { throw PreviewError("Could not create environment sampler.") }
        self.environmentSampler = environmentSampler
#if BOO_ORIGINAL_RAY_OVERLAY
        if originalRayPass != nil, let renderer = originalOpaque, let vertices = mesh.taipeiDepthVertices() {
            renderer.certifyTaipeiDepth(fallbackVertices: vertices)
        }
#endif
    }

    func encode(_ command: MTLCommandBuffer, to output: MTLRenderPassDescriptor, seconds: Float, showMesh: Bool = true, showDawnGlass: Bool = true, showDawnClouds: Bool = true, showParticles: Bool = true, filmSample: Int64? = nil, filmTimeline: UInt64? = nil, showSanctuarySky: Bool = true, showOrchidGlass: Bool = true, showShenzhenSky: Bool = true, showShanghaiSky: Bool = true, directorMood: FilmDirectorMood? = nil, liveScene: FilmLiveSceneResult? = nil) throws {
        do {
            try encodeFrame(command,to:output,seconds:seconds,showMesh:showMesh,showDawnGlass:showDawnGlass,showDawnClouds:showDawnClouds,
                showParticles:showParticles,filmSample:filmSample,filmTimeline:filmTimeline,showSanctuarySky:showSanctuarySky,showOrchidGlass:showOrchidGlass,
                showShenzhenSky:showShenzhenSky,showShanghaiSky:showShanghaiSky,directorMood:directorMood,liveScene:liveScene,allowExtended:true,allowSourceGlass:true,allowSourceOpaque:true)
        } catch {
#if BOO_ORIGINAL_RAY_OVERLAY
            discardOriginalRayCommand(command)
#endif
            throw error
        }
    }
    private func encodeFrame(_ command: MTLCommandBuffer, to output: MTLRenderPassDescriptor, seconds: Float, showMesh: Bool = true, showDawnGlass: Bool = true, showDawnClouds: Bool = true, showParticles: Bool = true, filmSample: Int64? = nil, filmTimeline: UInt64? = nil, showSanctuarySky: Bool = true, showOrchidGlass: Bool = true, showShenzhenSky: Bool = true, showShanghaiSky: Bool = true, directorMood: FilmDirectorMood? = nil, liveScene: FilmLiveSceneResult? = nil, allowExtended: Bool, allowSourceGlass: Bool, allowSourceOpaque: Bool) throws {
#if BOO_ORIGINAL_RAY_OVERLAY
        // A fallback can redraw this same command after a glass or opaque failure.
        // Discard any private history written for the superseded version of the frame.
        discardOriginalRayCommand(command)
#endif
        guard let destination = output.colorAttachments[0].texture else {
            throw PreviewError("The Taipei render needs an output texture.")
        }
        let width = destination.width
        let height = destination.height
        if targets?.hdr.width != width || targets?.hdr.height != height {
            targets = try TaipeiTargets(device: device, width: width, height: height)
            glassSnapshot = nil
            originalDistance = nil
        }
        guard let targets else { throw PreviewError("Could not create the Taipei scene targets.") }

        let route = filmBackgroundRoute(at: seconds)
        var shared: FilmSharedCameraSnapshot?
        if originalOpaque != nil && originalDistance == nil && OriginalOpaqueRenderer.supportsSeconds(seconds) {
            let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.r32Float,width:width,height:height,mipmapped:false)
            d.storageMode = .private; d.usage = [.renderTarget,.shaderRead]
            originalDistance=device.makeTexture(descriptor:d)
        }
        if var live=liveScene, let sample=filmSample, sample>=0, let timeline=filmTimeline {
            var resolved=FilmSharedCameraSnapshot()
            do {
                try withUnsafePointer(to:&live) {
                    try sharedCameraGate.resolve($0,frame:UInt64(sample),timeline:timeline,width:UInt32(width),height:UInt32(height),out:&resolved)
                }
                if showMesh, allowSourceOpaque, originalOpaque != nil, originalDistance != nil, OriginalOpaqueRenderer.supportsSeconds(seconds), route != .orbital,
                   !(partialRayShadow?.supportsSeconds(seconds) ?? false),
                   mesh.setSharedCamera(&resolved,seconds:seconds,width:UInt(width),height:UInt(height)) {
                    shared=resolved
                }
            } catch { }
        } else { sharedCameraGate.invalidateTiming() }
        if shared == nil { _ = mesh.setSharedCamera(nil,seconds:seconds,width:UInt(width),height:UInt(height)) }
        defer { _ = mesh.setSharedCamera(nil,seconds:seconds,width:UInt(width),height:UInt(height)) }
        var sceneWords = [Float](repeating: 0, count: Int(TaipeiSceneWordCount))
        var reveal = sceneWords.withUnsafeMutableBufferPointer {
            taipeiCamera(seconds, Float(width) / Float(height), $0.baseAddress!)
        }
        if var snapshot=shared {
            withUnsafeBytes(of:&snapshot.sceneWords) { bytes in
                sceneWords.withUnsafeMutableBytes { dest in dest.copyBytes(from:bytes) }
            }
            reveal=snapshot.camera.reveal
        }
        let scenePass = renderPass(to: targets.hdr)
        scenePass.colorAttachments[1].texture = targets.distance
        scenePass.colorAttachments[1].storeAction = .store
        if route == .orbital {
            scenePass.colorAttachments[1].loadAction = .dontCare
            let orbital = try renderEncoder(command, pass: scenePass, pipeline: orbitalPipeline)
            var constants = OrbitalConstants(time:seconds, aspect:Float(width)/Float(height), height:UInt32(height), flags:0)
            orbital.setFragmentBytes(&constants,length:MemoryLayout<OrbitalConstants>.stride,index:0)
            drawFullscreen(orbital)
        } else if route == .dawnClearSky {
            scenePass.colorAttachments[1].loadAction = .dontCare
            let sky = try renderEncoder(command, pass: scenePass, pipeline: dawnPipeline)
            sceneWords[16] = showDawnClouds ? 1 : 0
            sceneWords.withUnsafeBytes { sky.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0) }
            sky.setFragmentTexture(mesh.environmentTexture, index: 0)
            sky.setFragmentSamplerState(environmentSampler, index: 0)
            drawFullscreen(sky)
        } else if route == .sanctuarySky && showSanctuarySky, let sanctuaryPipeline {
            scenePass.colorAttachments[1].loadAction = .dontCare
            let sky = try renderEncoder(command,pass:scenePass,pipeline:sanctuaryPipeline)
            // Original spotlight inputs; nil preserves the prior neutral fallback.
            sceneWords[16]=directorMood?.lightTension ?? 0.5
            sceneWords[17]=directorMood?.bloom ?? 0.35
            sceneWords[18]=directorMood?.spectralShift ?? 0.5
            sceneWords.withUnsafeBytes { sky.setFragmentBytes($0.baseAddress!,length:$0.count,index:0) }
            drawFullscreen(sky)
        } else if route == .shanghaiSky && showShanghaiSky, let shanghaiPipeline {
            scenePass.colorAttachments[1].loadAction = .dontCare
            let sky = try renderEncoder(command,pass:scenePass,pipeline:shanghaiPipeline)
            sceneWords.withUnsafeBytes { sky.setFragmentBytes($0.baseAddress!,length:$0.count,index:0) }
            drawFullscreen(sky)
        } else if route == .shenzhenSky && showShenzhenSky, let shenzhenPipeline {
            scenePass.colorAttachments[1].loadAction = .dontCare
            let sky = try renderEncoder(command,pass:scenePass,pipeline:shenzhenPipeline)
            sceneWords.withUnsafeBytes { sky.setFragmentBytes($0.baseAddress!,length:$0.count,index:0) }
            drawFullscreen(sky)
        } else if route == .neutralPlaceholder || route == .sanctuarySky || route == .shenzhenSky || route == .shanghaiSky {
            // Diagnostic neutral background, not a port of the original sky.
            // A far distance allows authored scene geometry to depth-test against
            // other meshes without the Taipei prototype discarding it.
            scenePass.colorAttachments[0].loadAction = .clear
            scenePass.colorAttachments[0].clearColor = MTLClearColorMake(0.018, 0.025, 0.038, 1)
            scenePass.colorAttachments[1].loadAction = .clear
            scenePass.colorAttachments[1].clearColor = MTLClearColorMake(1000, 0, 0, 0)
            guard let clear = command.makeRenderCommandEncoder(descriptor: scenePass) else {
                throw PreviewError("Could not clear the city placeholder background.")
            }
            clear.endEncoding()
        } else {
            try encodeTensorField(command, seconds: seconds, reveal: reveal)
            scenePass.colorAttachments[1].loadAction = .dontCare
            let scene = try renderEncoder(command, pass: scenePass, pipeline: scenePipeline)
            sceneWords.withUnsafeBytes {
                scene.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0)
            }
            scene.setFragmentTexture(tensorField, index: 0)
            drawFullscreen(scene)
        }

        dawnWindowActive = false
        orchidGlassActive = false
        // The same authored orchid is visible throughout the night-sky interval.
        // Keep the opaque path when the glass shader or snapshot is unavailable.
        let useOriginalDiagnostic = allowSourceOpaque && originalOpaque != nil && OriginalOpaqueRenderer.supportsSeconds(seconds)
        var originalTensor: MTLTexture?
        originalTensorStatus = "Inactive: source overlay not selected"
        originalTensorPhase = nil
        if showMesh && useOriginalDiagnostic {
            if let cues=filmTensorCues, seconds.isFinite, seconds >= 0, seconds < 360 {
                let sample = filmSample ?? Int64(Double(seconds) * 48000.0)
                if sample >= 0 && sample < 360 * 48000 && abs(Double(sample) / 48000 - Double(seconds)) < 0.05 {
                    let phase: Float?
                    if let live=liveScene, let camera=shared, let timeline=filmTimeline,
                       let liveSample=Int64(exactly:live.frame),let cameraSample=Int64(exactly:camera.frame) {
                        let liveStamp=FilmTensorStamp(sample:liveSample,timeline:live.timeline,editionToken:live.editionToken,midnight:live.midnight.boolValue)
                        let cameraStamp=FilmTensorStamp(sample:cameraSample,timeline:camera.timeline,editionToken:camera.editionToken,midnight:camera.midnight.boolValue)
                        phase=cues.guardedPhase(sample:sample,timeline:timeline,editionToken:expectedSourceEditionToken ?? live.editionToken,live:liveStamp,camera:cameraStamp)
                    } else if expectedSourceEditionToken != nil || (liveScene?.midnight.boolValue ?? false) || (liveScene?.editionToken ?? 0) != 0 {
                        phase=nil
                    } else {
                        phase=cues.phase(sample:sample,midnight:false)
                    }
                    if let phase {
                        try encodeTensorField(command, seconds:seconds, reveal:reveal, phase:phase)
                        originalTensor = tensorField
                        originalTensorPhase = phase
                        originalTensorStatus = sirenWeights != nil ? "Encoded: source overlay SIREN field" : "Fallback: source overlay scalar field"
                    } else {
                        originalTensorStatus = "Fallback: source overlay zero field (stale edition, camera or timeline)"
                    }
                } else {
                    originalTensorStatus = "Fallback: source overlay zero field (inconsistent film sample)"
                }
            } else {
                originalTensorStatus = "Fallback: source overlay zero field (film cue sheet or time unavailable)"
            }
        }
        let wantOrchidGlass = seconds >= 90 && seconds < 245 && showMesh && showOrchidGlass && mesh.orchidGlassAvailable
        let wantExtended = allowExtended && extendedGlassRequested && originalGlassRequested && showMesh &&
            OriginalOpaqueRenderer.supportsExtendedGlassSeconds(seconds) && (route != .dawnClearSky || showDawnGlass)
        if showMesh && ((route == .dawnClearSky && showDawnGlass) || wantOrchidGlass || wantExtended) && glassSnapshot == nil {
            func snapshot(_ format: MTLPixelFormat) -> MTLTexture? {
                let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:format,width:width,height:height,mipmapped:false)
                d.storageMode = .private; d.usage = .shaderRead
                return device.makeTexture(descriptor:d)
            }
            if let color=snapshot(.rgba16Float), let distance=snapshot(.r32Float) {
                glassSnapshot=(color,distance)
            }
        }
        let useDawnWindow = route == .dawnClearSky && showMesh && showDawnGlass && glassSnapshot != nil
        dawnWindowActive = useDawnWindow
        let useOrchidGlass = wantOrchidGlass && glassSnapshot != nil
        orchidGlassActive = useOrchidGlass
        var useExtended = false
        extendedGlassCopiedPixels = 0
        extendedGlassStatus = extendedGlassRequested ? "Inactive" : "Off"
        if wantExtended {
            if let renderer=originalOpaque, glassSnapshot != nil {
                do {
                    renderer.forceFullGlassCopyForTesting=forceFullGlassCopyForTesting
                    if var live=liveScene, var camera=shared {
                        try withUnsafePointer(to:&live) { livePtr in
                            try withUnsafePointer(to:&camera) { cameraPtr in
                                try renderer.prepareExtendedGlass(seconds,width:UInt(width),height:UInt(height),liveScene:livePtr,sharedCamera:cameraPtr)
                            }
                        }
                    } else { try renderer.prepareExtendedGlass(seconds,width:UInt(width),height:UInt(height)) }
                    useExtended=true
                } catch { extendedGlassStatus="Fallback before omission: \(error.localizedDescription)" }
            } else { extendedGlassStatus="Fallback before omission: shader library or snapshots unavailable" }
        }
        let legacyGlass = useDawnWindow || useOrchidGlass
        let useGlass = legacyGlass || useExtended
        originalLiveStatus = liveScene == nil ? "Inactive: no valid live input" : "Fallback: live input or shared-camera alignment unavailable"
        var eligibleLive: FilmLiveSceneResult?
        if let live=liveScene, live.valid.boolValue, showMesh, useOriginalDiagnostic,
           let sample=filmSample, sample>=0, live.frame==UInt64(sample), let timeline=filmTimeline, live.timeline==timeline,
           shared != nil {
            eligibleLive=live
        }
        originalTaipeiDepthReplaced = false
#if BOO_ORIGINAL_RAY_OVERLAY
        var replaceTaipeiDepth = false
        originalRayEncoded = false; originalPathEvidence=nil; sourceSpatialEncoded=false
        originalRayCityStatus = originalRayCityRequested ? "Inactive: source city ray inputs unavailable" : "Off"
        var resolveMode:SourceRayFilter?
        if sourceResolve != nil {sourceResolveStatus="Waiting for exact split ray inputs"}
        if let ray = originalRayPass {
            if originalOpaque?.sourcePracticalEnabled == true && originalOpaque?.sourcePracticalReady == true {
                sourceResolve?.invalidate();ray.invalidate()
                originalRayStatus = "Ray fallback: source practical lights unavailable to ray shading"
            } else if var live = eligibleLive, var camera = shared, let frame = filmSample, frame >= 0, let sequence = filmTimeline {
                if let r=sourceResolve {
                    do {
                        let flags=[showMesh,showDawnGlass,showDawnClouds,showParticles,showSanctuarySky,showOrchidGlass,showShenzhenSky,showShanghaiSky].enumerated().reduce(UInt32(0)){ $0 | ($1.element ? 1 << UInt32($1.offset) : 0) }
                        let mode=try r.plan(live:live,camera:camera,seconds:seconds,level:originalPathLevel,routeFlags:flags)
                        if case let .held(_,seed)=mode { _=ray.configurePathLevel(UInt(originalPathLevel),varySeed:true,seed:seed) }
                        else { _=ray.configurePathLevel(UInt(originalPathLevel),varySeed:false,seed:0) }
                        resolveMode=mode
                    } catch { sourceResolveStatus="Fully lit ray fallback. "+String(describing:error) }
                }
                let ready = ray.primeCurrentSample(UInt64(frame), timeline:sequence, live:&live, camera:&camera, allowPartial:true)
                replaceTaipeiDepth = ready && route != .shanghaiSky && (originalOpaque?.canReplaceTaipeiDepth(atSeconds: seconds) ?? false)
                originalRayStatus = ray.status
            } else {
                sourceResolve?.invalidate();ray.invalidate()
                originalRayStatus = "Ray fallback: no validated source scene and camera"
            }
        }
#else
        let replaceTaipeiDepth = false
#endif
        let replaceTaipeiPool = showMesh && mesh.taipeiPoolReplaceable && useOriginalDiagnostic && originalDistance != nil && route != .orbital && route != .shanghaiSky && (originalOpaque?.canReplaceTaipeiPool(atSeconds:seconds) ?? false)
        var focusDistance: MTLTexture?
        originalGlassPackets = 0
        originalGlassStatus = !originalGlassRequested ? "Off" : originalOpaque == nil
            ? "Fallback: original shader library unavailable" : "Inactive outside enabled orchid and dawn window passes"
        // The orbital and mesh-disabled routes skip the entire opaque block.
        // Clear previous-frame success, while preserving initialization errors if no renderer exists.
        if originalOpaque != nil {
            if !showMesh { originalOpaqueStatus = "Inactive: mesh rendering disabled" }
            else if route == .orbital { originalOpaqueStatus = "Inactive: orbital cutaway uses its own background" }
            else { originalOpaqueStatus = "Inactive: source opaque pass has not encoded this frame" }
        }
        var sourceOpaqueEncoded = false
        bakedClothStatus = "Inactive"
        originalOpaque?.setCanopyVertices(nil, indices:nil, firstIndices:nil)
        originalCityMotionSolidPackets = 0
        originalCityMotionStatus = !originalCityMotionRequested ? "Off" : originalOpaque == nil ? "Fallback: source shader unavailable" : "Inactive: source opaque pass unavailable"
        originalFacadeStatus = !originalFacadeRequested ? "Off" : originalOpaque == nil ? "Fallback: source shader unavailable" : "Inactive: source opaque pass unavailable"
        originalCityPackets = 0; originalCityBatches = 0
        originalCityStatus = !originalCityRequested ? "Off" : originalOpaque == nil
            ? "Fallback: original shader library unavailable" : "Inactive outside supported city cues"
        originalCityCacheStatus = !originalCityCacheRequested ? "Off" : "Fallback: validated live city unavailable; recent proof disabled"
        if originalCityCacheRequested && (!originalCityRequested || !showMesh || !useOriginalDiagnostic || !OriginalOpaqueRenderer.supportsCitySeconds(seconds) || eligibleLive == nil || shared == nil) {
            originalOpaque?.invalidateCityCache()
        }
        var finalDistance = targets.distance
        if showMesh && route != .orbital {
            guard let copy = command.makeBlitCommandEncoder() else { throw PreviewError("Could not copy scene distance.") }
            copy.copy(from: targets.distance, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                      sourceSize: MTLSize(width: width, height: height, depth: 1), to: targets.meshDistance,
                      destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
            copy.endEncoding()
            let meshPass = renderPass(to: targets.hdr, load: .load)
            meshPass.colorAttachments[1].texture = targets.meshDistance
            meshPass.colorAttachments[1].loadAction = .load
            meshPass.colorAttachments[1].storeAction = .store
            meshPass.depthAttachment.texture = targets.depth
            meshPass.depthAttachment.loadAction = .clear
            meshPass.depthAttachment.clearDepth = 1
            meshPass.depthAttachment.storeAction = (useGlass || useOriginalDiagnostic) ? .store : .dontCare
            guard let base = command.makeRenderCommandEncoder(descriptor:meshPass) else { throw PreviewError("Could not start the film mesh pass.") }
#if BOO_ORIGINAL_RAY_OVERLAY
            mesh.keepsStaticCanopy = originalRayPass != nil
#endif
            mesh.encode(base, seconds: seconds, aspect: Float(width)/Float(height), materialOptions:7,
                        sceneOptions:431 | (useDawnWindow ? 1024 : 0) | (useOrchidGlass ? 4096 : 0) | (useExtended ? 32768 : 0) | (replaceTaipeiPool ? 131072 : 0) | (replaceTaipeiDepth ? 524288 : 0), sceneDistance:targets.distance)
            base.endEncoding()
            bakedClothStatus = mesh.bakedClothStatus
            originalOpaque?.setCanopyVertices(mesh.canopyVertices, indices:mesh.canopyIndices, firstIndices:mesh.canopyFirstIndices)
            if useOriginalDiagnostic, let originalOpaque {
                if originalDistance == nil {
                    let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.r32Float,width:width,height:height,mipmapped:false)
                    d.storageMode = .private; d.usage = [.renderTarget,.shaderRead]
                    originalDistance=device.makeTexture(descriptor:d)
                }
                if let originalDistance {
                    meshPass.colorAttachments[7].texture=originalDistance
                    meshPass.colorAttachments[7].loadAction = .dontCare
                    meshPass.colorAttachments[7].storeAction = .dontCare
                    meshPass.depthAttachment.loadAction = .load
#if BOO_ORIGINAL_RAY_OVERLAY
                    meshPass.depthAttachment.storeAction = (useGlass || originalRayPass != nil) ? .store : .dontCare
#else
                    meshPass.depthAttachment.storeAction = useGlass ? .store : .dontCare
#endif
                    guard let encoder = command.makeRenderCommandEncoder(descriptor:meshPass) else { throw PreviewError("Could not start original opaque overlay.") }
                    do {
                        if var live=eligibleLive {
                            do {
                                try withUnsafePointer(to:&live) { livePtr in
                                    if var snapshot=shared {
                                        try withUnsafePointer(to:&snapshot) { cameraPtr in
                                            try originalOpaque.encode(encoder,seconds:seconds,width:UInt(width),height:UInt(height),tensorField:originalTensor,liveScene:livePtr,sharedCamera:cameraPtr)
                                        }
                                    } else {
                                        try originalOpaque.encode(encoder,seconds:seconds,width:UInt(width),height:UInt(height),tensorField:originalTensor,liveScene:livePtr)
                                    }
                                }
                                if shared != nil && failSharedCameraForTesting { throw PreviewError("Injected failure after shifted source draw") }
                                originalLiveStatus=shared == nil ? "Encoded: live source Scene shares the neutral graph camera; GPU completion not separately tracked" : "Encoded: source Scene, sky and fallback meshes use the validated camera; city, glass and particles use it when active; GPU completion not separately tracked"
                            } catch {
                                let reason=error.localizedDescription
                                if shared != nil {
                                    // A partial shifted-camera draw cannot be mixed with the neutral fallback.
                                    encoder.endEncoding()
                                    try encodeFrame(command,to:output,seconds:seconds,showMesh:showMesh,showDawnGlass:showDawnGlass,
                                        showDawnClouds:showDawnClouds,showParticles:showParticles,filmSample:filmSample,filmTimeline:filmTimeline,
                                        showSanctuarySky:showSanctuarySky,showOrchidGlass:showOrchidGlass,showShenzhenSky:showShenzhenSky,
                                        showShanghaiSky:showShanghaiSky,directorMood:directorMood,liveScene:nil,allowExtended:false,allowSourceGlass:false,allowSourceOpaque:allowSourceOpaque)
                                    originalLiveStatus="Fallback to neutral camera: \(reason)"
                                    return
                                }
                                originalLiveStatus="Fallback: \(reason)"
                                try originalOpaque.encode(encoder,seconds:seconds,width:UInt(width),height:UInt(height),tensorField:originalTensor)
                            }
                        } else {
                            try originalOpaque.encode(encoder,seconds:seconds,width:UInt(width),height:UInt(height),tensorField:originalTensor)
                        }
                        if replaceTaipeiPool && (originalOpaque.opaqueTaipeiPoolPacketCount != 1 || failSourcePoolForTesting) { throw PreviewError("Source pool draw failed validation") }
                        if replaceTaipeiDepth && originalOpaque.opaqueTaipeiDepthDrawCount != 1 {
                            throw PreviewError("Exact Taipei depth replacement draw failed validation")
                        }
                        originalTaipeiDepthReplaced = replaceTaipeiDepth
                        sourceOpaqueEncoded = true
                        let replacements = (replaceTaipeiPool ? "; reflecting pool replaced" : "") +
                            (originalTaipeiDepthReplaced ? "; certified Taipei duplicate replaced" : "")
                        originalOpaqueStatus="Encoded: \(originalOpaque.opaquePacketCount) source opaque packets\(replacements); wetness-v2 \(originalOpaque.sourceWetnessActive ? "active" : "off"); practical lights \(originalOpaque.sourcePracticalActive ? "active" : originalOpaque.sourcePracticalStatus); \(originalOpaque.skippedGlassCount) glass and \(originalOpaque.skippedCutoutCount) cutout packets excluded from opaque; \(originalOpaque.unresolvedCount) unresolved"
                        if originalOpaque.opaqueCanopyPoseDrawCount>0 {
                            bakedClothStatus="Encoded: baked canopy poses in fallback and source raster (\(originalOpaque.opaqueCanopyPoseDrawCount) source draws)"
                        }
                    } catch {
                        if replaceTaipeiPool || replaceTaipeiDepth {
                            encoder.endEncoding()
                            try encodeFrame(command,to:output,seconds:seconds,showMesh:showMesh,showDawnGlass:showDawnGlass,
                                showDawnClouds:showDawnClouds,showParticles:showParticles,filmSample:filmSample,filmTimeline:filmTimeline,
                                showSanctuarySky:showSanctuarySky,showOrchidGlass:showOrchidGlass,showShenzhenSky:showShenzhenSky,
                                showShanghaiSky:showShanghaiSky,directorMood:directorMood,liveScene:nil,allowExtended:false,allowSourceGlass:false,allowSourceOpaque:false)
                            let failedDraw = replaceTaipeiDepth ? "source depth draw" : "source pool draw"
                            originalOpaqueStatus="Fallback: \(failedDraw) failed; complete fallback frame restored (\(error))"
                            return
                        }
                        originalOpaqueStatus="Fallback: original opaque overlay failed (\(error)); using current renderer"
                    }
                    if originalCityRequested && OriginalOpaqueRenderer.supportsCitySeconds(seconds) {
                        do {
                            if var live=eligibleLive, var snapshot=shared {
                                try withUnsafePointer(to:&live) { livePtr in
                                    try withUnsafePointer(to:&snapshot) { cameraPtr in
                                        if originalCityCacheRequested {
                                            try originalOpaque.encodeCityCached(encoder,command:command,seconds:seconds,width:UInt(width),height:UInt(height),tensorField:originalTensor,liveScene:livePtr,sharedCamera:cameraPtr)
                                            originalCityCacheStatus=originalOpaque.cityCacheStatus
                                        } else {
                                            try originalOpaque.encodeCity(encoder,seconds:seconds,width:UInt(width),height:UInt(height),tensorField:originalTensor,liveScene:livePtr,sharedCamera:cameraPtr)
                                        }
                                    }
                                }
                            } else {
                                try originalOpaque.encodeCity(encoder,seconds:seconds,width:UInt(width),height:UInt(height),tensorField:originalTensor)
                            }
                            originalCityPackets=Int(originalOpaque.cityPacketCount)
                            originalCityBatches=Int(originalOpaque.cityBatchCount)
                            originalCityStatus=originalCityPackets == 0 ? "Inactive: no selected opaque city packets" :
                                "Encoded: \(originalCityPackets) source city instances in \(originalCityBatches) batches over fallback; \(originalOpaque.citySkippedGlassCount) glass and \(originalOpaque.citySkippedCutoutCount) cutout instances excluded"
                        } catch { originalCityStatus="Fallback: source city unavailable (\(error)); existing city retained" }
                    }
                    if originalFacadeRequested && sourceOpaqueEncoded {
                        do { try originalOpaque.encodeSourceFacades(encoder,seconds:seconds,width:UInt(width),height:UInt(height));originalFacadeStatus=originalOpaque.sourceFacadeStatus }
                        catch { originalFacadeStatus=originalOpaque.sourceFacadeStatus }
                    }
                    if originalCityMotionRequested && sourceOpaqueEncoded {
                        originalOpaque.failCityMotionForTesting=failCityMotionForTesting
                        do { try originalOpaque.encodeSourceCityMotion(encoder,seconds:seconds,width:UInt(width),height:UInt(height),tensorField:originalTensor);originalCityMotionStatus=originalOpaque.sourceCityMotionStatus;originalCityMotionSolidPackets=Int(originalOpaque.sourceCityMotionSolidPackets) }
                        catch { originalCityMotionStatus=originalOpaque.sourceCityMotionStatus }
                    }
                    encoder.endEncoding()
                    meshPass.colorAttachments[7].texture=nil
                } else {
                    originalOpaqueStatus="Fallback: original overlay target allocation failed; using current renderer"
                    if originalCityRequested { originalCityStatus="Fallback: source overlay target unavailable; existing city retained" }
                }
            } else if originalOpaque != nil {
                originalOpaqueStatus="Inactive for this background; using current renderer"
            }
#if BOO_ORIGINAL_RAY_OVERLAY
            if sourceOpaqueEncoded, let ray = originalRayPass, originalCityMotionSolidPackets > 0 && !ray.includesCityMotion {
                ray.invalidate()
                originalRayEncoded = false
                originalRayStatus = "Ray fallback: source vessels and buoys are absent from the ray scene"
            } else if sourceOpaqueEncoded, let ray = originalRayPass, originalCityMotionRequested && ray.includesCityMotion && originalCityMotionStatus.hasPrefix("Fallback") {
                ray.invalidate()
                originalRayEncoded = false
                sourceResolve?.invalidate()
                originalRayStatus = "Ray fallback: source city-motion raster preparation failed"
            } else if sourceOpaqueEncoded && originalOpaque?.sourcePracticalActive == true && originalRayPass != nil {
                originalRayEncoded = false
                originalRayStatus = "Ray fallback: source practical lights unavailable to ray shading"
            } else if sourceOpaqueEncoded, let ray = originalRayPass, var live = eligibleLive,
               var camera = shared, let frame = filmSample, frame >= 0, let sequence = filmTimeline {
                let cityEligible = originalRayCityRequested && originalCityRequested && originalCityStatus.hasPrefix("Encoded") && originalCityPackets > 0
                ray.sourceCityRasterCount = cityEligible ? UInt(originalCityPackets + (failRayCityCountForTesting ? 1 : 0)) : 0
                if originalRayCityRequested { originalRayCityStatus = cityEligible ? "Waiting: exact matching source city ray scene" : "Fallback: matching source city raster unavailable" }
                var usedSplit=false
                if let r=sourceResolve,let mode=resolveMode {
                    do {
                        usedSplit=try r.pass.encode(command,into:targets.hdr,mode:mode) { t in
                            ray.encode(afterSourceOpaque:command,sample:UInt64(frame),timeline:sequence,live:&live,camera:&camera,
                                allowPartial:true,hdr:t.base,storedDepth:targets.depth,tensor:originalTensor,
                                splitGuides:[t.guides.normalRoughness,t.guides.diffuse,t.guides.specular,t.guides.modulationDepth])
                        }
                        if usedSplit {
                            if case let .held(_,seed)=mode {sourceResolveStatus="Encoded original held-image resolve, sample "+String(UInt64(seed)+1)}
                            else if case .spatial = mode {sourceSpatialEncoded=true;sourceResolveStatus="Encoded original spatial resolve"}
                        } else {sourceResolveStatus="Split ray inputs unavailable. "+ray.status}
                    } catch {sourceResolveStatus="Fully lit ray fallback. "+String(describing:error)}
                }
                originalRayEncoded = usedSplit || ray.encode(afterSourceOpaque:command,sample:UInt64(frame),timeline:sequence,
                    live:&live,camera:&camera,allowPartial:true,hdr:targets.hdr,storedDepth:targets.depth,tensor:originalTensor)
                originalPathEvidence = originalRayEncoded ? ray.lastPathEvidence : nil
                originalRayStatus = ray.status
                if cityEligible {
                    if !originalRayEncoded { originalRayCityStatus = "Fallback: \(ray.status); source city raster retained" }
                    else if ray.cityInstanceCount == 0 { originalRayCityStatus = "Inactive: no eligible opaque city ray instances" }
                    else { originalRayCityStatus = "Encoded: \(ray.cityInstanceCount) source city instances in \(ray.cityDrawCount) batches; GPU completion not separately tracked" }
                }
                if let failure=resolveLoadFailure {
                    sourceResolveStatus=(originalRayEncoded ? "Fully lit ray fallback. " : "Source resolve and ray inputs unavailable. ")+failure
                }
                if sourceResolve != nil || resolveLoadFailure != nil {originalRayStatus += ". "+sourceResolveStatus}
            }
#endif
            finalDistance = targets.meshDistance
            // Keep the existing fallback paths when disabled, unsupported, or validation fails.
            if useExtended {
                do {
                    guard sourceOpaqueEncoded, let renderer=originalOpaque, let snapshot=glassSnapshot else { throw PreviewError("Source opaque pass unavailable") }
                    if var live=eligibleLive, var camera=shared {
                        if failSharedExtendedCameraForTesting { camera.timeline &+= 1 }
                        if failSharedExtendedIrisForTesting { live.irisAngle += 0.1; camera.irisAngle=live.irisAngle }
                        focusDistance=try withUnsafePointer(to:&live) { livePtr in
                            try withUnsafePointer(to:&camera) { cameraPtr in
                                try renderer.encodeExtendedGlass(command,seconds:seconds,sceneHDR:targets.hdr,sceneDistance:targets.meshDistance,
                                    hardwareDepth:targets.depth,snapshotColor:snapshot.color,snapshotDistance:snapshot.distance,tensorField:originalTensor,liveScene:livePtr,sharedCamera:cameraPtr)
                            }
                        }
                    } else {
                        focusDistance=try renderer.encodeExtendedGlass(command,seconds:seconds,sceneHDR:targets.hdr,sceneDistance:targets.meshDistance,
                            hardwareDepth:targets.depth,snapshotColor:snapshot.color,snapshotDistance:snapshot.distance,tensorField:originalTensor)
                    }
                    if failExtendedGlassForTesting { throw PreviewError("Injected failure after source draw") }
                    originalGlassPackets=Int(renderer.originalGlassPacketCount)
                    extendedGlassCopiedPixels=Int(renderer.originalGlassCopiedPixels)
                    originalGlassStatus="Encoded \(originalGlassPackets) source glass packets"
                    extendedGlassStatus="Encoded \(extendedGlassCopiedPixels) of \(width*height) snapshot pixels"
                } catch {
                    // The pre-glass buffer no longer contains the legacy opaque version. Restart
                    // from the scene clear before shadows, particles, codec or output presentation.
                    // Disabling the extended branch guarantees at most one retry and restores even
                    // coincident surfaces and original-versus-legacy depth ties in original order.
                    try encodeFrame(command,to:output,seconds:seconds,showMesh:showMesh,showDawnGlass:showDawnGlass,showDawnClouds:showDawnClouds,
                        showParticles:showParticles,filmSample:filmSample,filmTimeline:filmTimeline,showSanctuarySky:showSanctuarySky,showOrchidGlass:showOrchidGlass,
                        showShenzhenSky:showShenzhenSky,showShanghaiSky:showShanghaiSky,directorMood:directorMood,liveScene:liveScene,allowExtended:false,allowSourceGlass:allowSourceGlass,allowSourceOpaque:allowSourceOpaque)
                    extendedGlassStatus="Fallback after omission: restored prior frame (\(error.localizedDescription))"
                    return
                }
            } else if originalGlassRequested && allowSourceGlass && legacyGlass, sourceOpaqueEncoded, let renderer=originalOpaque, let snapshot=glassSnapshot {
                do {
                    if var live=eligibleLive, var camera=shared {
                        focusDistance = try withUnsafePointer(to:&live) { livePtr in
                            try withUnsafePointer(to:&camera) { cameraPtr in
                                try renderer.encodeOriginalGlass(command,seconds:seconds,sceneHDR:targets.hdr,
                                    sceneDistance:targets.meshDistance,hardwareDepth:targets.depth,snapshotColor:snapshot.color,
                                    snapshotDistance:snapshot.distance,dawnWindow:useDawnWindow,tensorField:originalTensor,liveScene:livePtr,sharedCamera:cameraPtr)
                            }
                        }
                    } else {
                        focusDistance = try renderer.encodeOriginalGlass(command,seconds:seconds,sceneHDR:targets.hdr,
                            sceneDistance:targets.meshDistance,hardwareDepth:targets.depth,snapshotColor:snapshot.color,
                            snapshotDistance:snapshot.distance,dawnWindow:useDawnWindow,tensorField:originalTensor)
                    }
                    if shared != nil && failSharedGlassForTesting { throw PreviewError("Injected failure after shared source glass draw") }
                    originalGlassPackets = Int(renderer.originalGlassPacketCount)
                    originalGlassStatus = "Encoded \(originalGlassPackets) source glass packets (\(useDawnWindow ? "dawn window" : "orchid"))"
                } catch {
                    let reason=error.localizedDescription
                    if shared != nil {
                        try encodeFrame(command,to:output,seconds:seconds,showMesh:showMesh,showDawnGlass:showDawnGlass,showDawnClouds:showDawnClouds,
                            showParticles:showParticles,filmSample:filmSample,filmTimeline:filmTimeline,showSanctuarySky:showSanctuarySky,showOrchidGlass:showOrchidGlass,
                            showShenzhenSky:showShenzhenSky,showShanghaiSky:showShanghaiSky,directorMood:directorMood,liveScene:nil,allowExtended:false,allowSourceGlass:false,allowSourceOpaque:allowSourceOpaque)
                        originalGlassStatus="Fallback to neutral glass after source failure: \(reason)"
                        originalLiveStatus="Fallback to neutral camera after source glass failure"
                        return
                    }
                    originalGlassStatus = "Fallback: source glass unavailable (\(reason))"
                }
            } else if originalGlassRequested && allowSourceGlass && legacyGlass && !sourceOpaqueEncoded {
                originalGlassStatus = "Fallback: original opaque pass unavailable"
            }
            if legacyGlass && focusDistance == nil, let snapshot=glassSnapshot {
                guard let copy=command.makeBlitCommandEncoder() else { throw PreviewError("Could not snapshot dawn glass background.") }
                let size=MTLSize(width:width,height:height,depth:1)
                copy.copy(from:targets.hdr,sourceSlice:0,sourceLevel:0,sourceOrigin:MTLOrigin(),sourceSize:size,
                          to:snapshot.color,destinationSlice:0,destinationLevel:0,destinationOrigin:MTLOrigin())
                copy.copy(from:targets.meshDistance,sourceSlice:0,sourceLevel:0,sourceOrigin:MTLOrigin(),sourceSize:size,
                          to:snapshot.distance,destinationSlice:0,destinationLevel:0,destinationOrigin:MTLOrigin())
                copy.endEncoding()
                let glassPass=renderPass(to:targets.hdr,load:.load)
                glassPass.colorAttachments[1].texture=targets.meshDistance
                glassPass.colorAttachments[1].loadAction = .load; glassPass.colorAttachments[1].storeAction = .store
                glassPass.depthAttachment.texture=targets.depth; glassPass.depthAttachment.loadAction = .load
                glassPass.depthAttachment.storeAction = .dontCare
                guard let glass=command.makeRenderCommandEncoder(descriptor:glassPass) else { throw PreviewError("Could not render dawn glass.") }
                if useDawnWindow {
                    mesh.encodeDawnWindow(glass,seconds:seconds,aspect:Float(width)/Float(height),sceneColor:snapshot.color,sceneDistance:snapshot.distance)
                } else {
                    mesh.encodeOrchidGlass(glass,seconds:seconds,aspect:Float(width)/Float(height),sceneColor:snapshot.color,sceneDistance:snapshot.distance)
                }
                glass.endEncoding()
            }
        }

        var sceneHDR = targets.hdr
        if showMesh, route != .orbital, let partialRayShadow, partialRayShadow.supportsSeconds(seconds) {
            sceneHDR = try partialRayShadow.encode(command, sceneHDR: targets.hdr,
                                                    sceneDistance: finalDistance, seconds: seconds)
        }
        if !showMesh || !showParticles {
            particleStatus = .disabled
        } else {
            let sample = filmSample ?? Int64((Double(seconds) * 48000).rounded(.down))
            let useRotorWash = sample >= 245 * 48000 && sample < 275 * 48000
            // The partial-shadow result can be shader-only. Copy it back into
            // the renderable HDR target before either additive particle pass.
            func prepareParticleHDR() -> Bool {
                if sceneHDR.usage.contains(.renderTarget) { return true }
                guard let copy=command.makeBlitCommandEncoder() else { return false }
                copy.copy(from:sceneHDR,sourceSlice:0,sourceLevel:0,sourceOrigin:MTLOrigin(),
                          sourceSize:MTLSize(width:width,height:height,depth:1),to:targets.hdr,
                          destinationSlice:0,destinationLevel:0,destinationOrigin:MTLOrigin())
                copy.endEncoding(); sceneHDR=targets.hdr
                return true
            }
            if useRotorWash {
                if let rotorRenderer {
                    let result: RotorWashEncodeResult
                    if prepareParticleHDR() {
                        if var snapshot=shared { result=withUnsafePointer(to:&snapshot) { rotorRenderer.encode(command,hdr:sceneHDR,distance:finalDistance,sample:sample,sharedCamera:$0) } }
                        else { result=rotorRenderer.encode(command,hdr:sceneHDR,distance:finalDistance,sample:sample) }
                    } else { result = .failed }
                    switch result {
                    case .drawn: particleStatus = .rotorWash
                    case .skipped: particleStatus = .skipped(particleSkipReason(sample))
                    default:
                        let reason="Metal rotor-wash pass could not be encoded"
                        particleStatus = .unavailable(reason); rotorFailure=reason; self.rotorRenderer=nil
                    }
                } else {
                    particleStatus = .unavailable(rotorFailure ?? "Rotor wash is unavailable")
                }
            } else if let particleRenderer {
                let result: FilmParticleEncodeResult
                if prepareParticleHDR() {
                    if var snapshot=shared { result=withUnsafePointer(to:&snapshot) { particleRenderer.encode(command,hdr:sceneHDR,distance:finalDistance,sample:sample,sharedCamera:$0) } }
                    else { result=particleRenderer.encode(command,hdr:sceneHDR,distance:finalDistance,sample:sample) }
                } else { result = .failed }
                switch result {
                case .drawn: particleStatus = .drawn(Int(particleRenderer.lastParticleCount))
                case .skipped: particleStatus = .skipped(particleSkipReason(sample))
                default:
                    let reason="Metal particle pass could not be encoded"
                    particleStatus = .unavailable(reason); particleFailure=reason; self.particleRenderer=nil
                }
            } else {
                particleStatus = .unavailable(particleFailure ?? "Particle renderer is unavailable")
            }
        }
        var postWords = [UInt32](repeating: 0, count: Int(TaipeiPostWordCount))
        var source = sceneHDR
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
        let canvas = try renderEncoder(command, pass: output, pipeline: composite)
        postWords.withUnsafeBytes {
            canvas.setVertexBytes($0.baseAddress!, length: $0.count, index: 0)
            canvas.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0)
        }
        canvas.setVertexTexture(focusDistance ?? finalDistance, index: 0)
        canvas.setFragmentTexture(sceneHDR, index: 0)
        canvas.setFragmentTexture(targets.bloom[0], index: 1)
        canvas.setFragmentTexture(focusDistance ?? finalDistance, index: 2)
        canvas.setFragmentTexture(targets.bloom[2], index: 3)
        canvas.setFragmentTexture(targets.bloom[3], index: 4)
        canvas.setFragmentSamplerState(linearClamp, index: 0)
        drawFullscreen(canvas)
    }

    func rayShadowSelected(at seconds: Float) -> Bool {
        partialRayShadow?.supportsSeconds(seconds) ?? false
    }

    func renderAndWait(to texture: MTLTexture, seconds: Float, showMesh: Bool = true, showDawnGlass: Bool = true, showDawnClouds: Bool = true, showParticles: Bool = true, filmSample: Int64? = nil, filmTimeline: UInt64? = nil, showSanctuarySky: Bool = true, showOrchidGlass: Bool = true, showShenzhenSky: Bool = true, showShanghaiSky: Bool = true, directorMood: FilmDirectorMood? = nil, liveScene: FilmLiveSceneResult? = nil) throws -> Double {
        guard let command = queue.makeCommandBuffer() else {
            throw PreviewError("Could not create the Metal command buffer.")
        }
        try encode(command, to: renderPass(to: texture), seconds: seconds, showMesh: showMesh, showDawnGlass:showDawnGlass, showDawnClouds:showDawnClouds, showParticles:showParticles, filmSample:filmSample, filmTimeline:filmTimeline, showSanctuarySky:showSanctuarySky, showOrchidGlass:showOrchidGlass, showShenzhenSky:showShenzhenSky, showShanghaiSky:showShanghaiSky, directorMood:directorMood, liveScene:liveScene)
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else {
            throw PreviewError("Metal failed to render: \(String(describing: command.error))")
        }
        return (command.gpuEndTime - command.gpuStartTime) * 1000
    }

    // Verifier-only inspection of the scene's pre-mesh linear distance target.
    func backgroundDepthForVerification(seconds: Float, width: Int, height: Int) throws -> [Float] {
        guard width > 0, height > 0, width % 64 == 0 else { throw PreviewError("Invalid background-depth verification dimensions.") }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.storageMode = .private
        descriptor.usage = .renderTarget
        guard let texture = device.makeTexture(descriptor: descriptor),
              let command = queue.makeCommandBuffer(),
              let buffer = device.makeBuffer(length: width * height * MemoryLayout<Float>.stride, options: .storageModeShared) else {
            throw PreviewError("Could not allocate background-depth verification resources.")
        }
        try encode(command, to: renderPass(to: texture), seconds: seconds, showMesh: false)
        guard let distance = targets?.distance, let copy = command.makeBlitCommandEncoder() else {
            throw PreviewError("Could not read background distance.")
        }
        copy.copy(from: distance, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                  sourceSize: MTLSize(width: width, height: height, depth: 1), to: buffer,
                  destinationOffset: 0, destinationBytesPerRow: width * MemoryLayout<Float>.stride,
                  destinationBytesPerImage: width * height * MemoryLayout<Float>.stride)
        copy.endEncoding()
        command.commit(); command.waitUntilCompleted()
        guard command.status == .completed else { throw PreviewError("Background depth GPU readback failed: \(String(describing: command.error))") }
        return Array(UnsafeBufferPointer(start: buffer.contents().assumingMemoryBound(to: Float.self), count: width * height))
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
        let rowBytes = tensorField.width * 4 * MemoryLayout<UInt16>.stride
        let size = MTLSize(width: tensorField.width, height: tensorField.height, depth: 1)
        guard let weights = sirenWeights,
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

    private func encodeTensorField(_ command: MTLCommandBuffer, seconds: Float, reveal: Float, phase: Float? = nil) throws {
        guard let encoder = command.makeComputeCommandEncoder() else {
            throw PreviewError("Could not start the Tensor substitute pass.")
        }
        encoder.setComputePipelineState(tensorPipeline)
        var constants = SIMD4<Float>(seconds, reveal, phase ?? causticPhase(seconds), 0)
        encoder.setBytes(&constants, length: MemoryLayout.size(ofValue: constants), index: 0)
        encoder.setTexture(tensorField, index: 0)
        if let sirenWeights {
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
        let pass = renderPass(to: target, load: upsample ? .load : .dontCare)
        let encoder = try renderEncoder(command, pass: pass, pipeline: upsample ? bloomUp : bloomDown)
        words.withUnsafeBytes {
            encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0)
        }
        encoder.setFragmentTexture(source, index: 0)
        encoder.setFragmentSamplerState(linearClamp, index: 0)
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
