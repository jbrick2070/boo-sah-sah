import Foundation
import Metal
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

private struct FilmTensorSubUniforms {
    var filmTime: Float
    var revealOpen01: Float
    var isMidnight: UInt32
    var deterministicSeed: UInt32
}

private struct FilmBlitUniforms {
    var preExposure: Float
    var flipVertical: UInt32
    var pad0: UInt32 = 0
    var pad1: UInt32 = 0
}

// Plain tonemap/blit for Card R-b (Batch P adds bloom, DoF, CDL grade, grain, codec, and dither):
//   - Pre-exposure 0.94 (from src/render/m1_post.hpp:75)
//   - Asymptotic filmic curve filmicAsymp3 (from assets/shaders/m1_taipei_slice.hlsl:124-128, 1941)
//   - Exact IEC 61966-2-1 linear-to-sRGB transfer into .bgra8Unorm
private let filmPlainTonemapShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct FilmBlitUniforms {
    float preExposure;
    uint flipVertical;
    uint pad0;
    uint pad1;
};

struct FilmBlitOut {
    float4 position [[position]];
    float2 uv;
};

vertex FilmBlitOut filmPlainTonemapVS(uint vid [[vertex_id]]) {
    FilmBlitOut o;
    float2 uv = float2(float((vid << 1u) & 2u), float(vid & 2u));
    o.uv = uv;
    o.position = float4(uv * float2(2.0, -2.0) + float2(-1.0, 1.0), 0.0, 1.0);
    return o;
}

static float3 filmicAsymp3(float3 x) {
    x = max(x, float3(0.0));
    return (x * (x + 0.019175)) / (x * (x + 0.202468) + 0.065482);
}

static float3 linearToSrgbExact(float3 c) {
    c = clamp(c, float3(0.0), float3(1.0));
    float3 lo = c * 12.92;
    float3 hi = 1.055 * pow(max(c, float3(1e-8)), float3(1.0 / 2.4)) - 0.055;
    return select(hi, lo, c <= float3(0.0031308));
}

fragment float4 filmPlainTonemapPS(FilmBlitOut in [[stage_in]],
                                   constant FilmBlitUniforms& u [[buffer(0)]],
                                   texture2d<float> hdrTex [[texture(0)]],
                                   sampler linearClamp [[sampler(0)]]) {
    float2 uv = in.uv;
    if (u.flipVertical != 0u) {
        uv.y = 1.0 - uv.y;
    }
    float3 hdr = hdrTex.sample(linearClamp, uv, level(0.0)).rgb;
    float3 mapped = filmicAsymp3(max(hdr, float3(0.0)) * u.preExposure);
    float3 srgb = linearToSrgbExact(mapped);
    return float4(srgb, 1.0);
}
"""

private struct FilmRasterTargets {
    let width: Int
    let height: Int
    let hdr: MTLTexture         // .rgba16Float (SV_Target0, trilogy_renderer.cpp:2205)
    let distance: MTLTexture    // .r32Float    (SV_Target1, trilogy_renderer.cpp:2205)
    let dofDistance: MTLTexture // .r32Float    (SV_Target7, trilogy_renderer.cpp:2207)
    let depth: MTLTexture       // .depth32Float (DSVFormat, trilogy_renderer.cpp:2136, 2207)

    init(device: MTLDevice, width: Int, height: Int) throws {
        self.width = width
        self.height = height

        func makeTex(_ format: MTLPixelFormat, usage: MTLTextureUsage, storage: MTLStorageMode = .private, label: String) throws -> MTLTexture {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: width, height: height, mipmapped: false)
            desc.storageMode = storage
            desc.usage = usage
            guard let tex = device.makeTexture(descriptor: desc) else {
                throw PreviewError("Could not allocate \(label) (\(width)x\(height)).")
            }
            tex.label = label
            return tex
        }

        hdr = try makeTex(.rgba16Float, usage: [.renderTarget, .shaderRead], label: "Film SceneHDR")
        distance = try makeTex(.r32Float, usage: [.renderTarget, .shaderRead], label: "Film SceneDistance")
        dofDistance = try makeTex(.r32Float, usage: [.renderTarget], label: "Film SceneDofDistance")
        depth = try makeTex(.depth32Float, usage: [.renderTarget], label: "Film SceneDepth")
    }
}

struct FilmCaptureStats {
    let hdrNonFiniteComponents: Int
    let lumaMin: Double
    let lumaMax: Double
    let lumaMean: Double
}

final class FilmMeshRenderer {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let resourcesURL: URL
    let filmSeed: UInt64

    private let bindings: FilmBindingsManifest
    private let bakedEvaluator: BakedPhysicsEvaluator
    private let sceneHandle: OpaquePointer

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
    private let psSampLinearClamp: Int
    private let psSampAnisoWrap: Int
    private let psSampEquirect: Int
    private let psSampLinearWrap: Int

    // GPU buffers
    private let vertexBuffer: MTLBuffer
    private let indexBuffer: MTLBuffer
    private let firstIndicesBuffer: MTLBuffer
    private let cityLightsBuffer: MTLBuffer
    private let cityLightCellsBuffer: MTLBuffer
    private let verifiedBuffer: MTLBuffer
    private var instanceBuffer: MTLBuffer
    private var instanceBufferCapacity: Int

    // GPU textures (loaded & SHA-256-verified via Assets.swift)
    private let albedoAlphaTex: MTLTexture
    private let normalTex: MTLTexture
    private let ormtTex: MTLTexture
    private let envHdrTex: MTLTexture
    private let roomFacesTex: MTLTexture
    private let msGgxLutTex: MTLTexture
    private let localProbesTex: MTLTexture
    private let tensorFieldTex: MTLTexture

    // 4 static samplers mirrored explicitly from src/render/trilogy_renderer.cpp:2096-2127
    private let linearClampSampler: MTLSamplerState
    private let anisoWrapSampler: MTLSamplerState
    private let equirectSampler: MTLSamplerState
    private let linearWrapSampler: MTLSamplerState

    // Pipelines & depth-stencil states mirrored explicitly from src/render/trilogy_renderer.cpp:2133-2303
    private let tensorSubPipeline: MTLComputePipelineState
    private let depthOpaquePipeline: MTLRenderPipelineState
    private let depthCutoutPipeline: MTLRenderPipelineState
    private let meshOpaquePipeline: MTLRenderPipelineState
    private let meshCutoutPipeline: MTLRenderPipelineState
    private let skyPipeline: MTLRenderPipelineState
    private let orbitalSkyPipeline: MTLRenderPipelineState
    private let plainTonemapPipeline: MTLRenderPipelineState

    private let depthPrepassState: MTLDepthStencilState
    private let meshEqualDepthState: MTLDepthStencilState
    private let skyLessEqualDepthState: MTLDepthStencilState
    private let orbitalDepthState: MTLDepthStencilState

    private var targets: FilmRasterTargets?

    init(device: MTLDevice, queue: MTLCommandQueue, resourcesURL: URL, seed: UInt64) throws {
        self.device = device
        self.queue = queue
        self.resourcesURL = resourcesURL
        self.filmSeed = seed > 0 ? seed : 266203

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
        psSampLinearClamp   = try manifest.sampler("m2-mesh-ps", "linearClamp")
        psSampAnisoWrap     = try manifest.sampler("m2-mesh-ps", "anisoWrap")
        psSampEquirect      = try manifest.sampler("m2-mesh-ps", "equirectSampler")
        psSampLinearWrap    = try manifest.sampler("m2-mesh-ps", "linearWrap")

        // 2. Load & SHA-256-check all 7 shared .btex textures and 8 .bmesh meshes via AssetCatalog (Assets.swift).
        let catalog = try AssetCatalog(resourcesURL: resourcesURL, device: device, queue: queue)
        let evaluator = try BakedPhysicsEvaluator(catalog: catalog)
        try evaluator.preloadAll()
        self.bakedEvaluator = evaluator

        // Shared PBR .btex assets (from src/render/trilogy_renderer.cpp:1900-1958)
        albedoAlphaTex = try catalog.loadTexture(relativePath: "assets/textures/pbr_albedo_alpha.btex").texture
        normalTex      = try catalog.loadTexture(relativePath: "assets/textures/pbr_normal.btex").texture
        ormtTex        = try catalog.loadTexture(relativePath: "assets/textures/pbr_ormt.btex").texture
        envHdrTex      = try catalog.loadTexture(relativePath: "assets/textures/pbr_ibl_env.btex").texture
        roomFacesTex   = try catalog.loadTexture(relativePath: "assets/textures/city_rooms.btex").texture
        msGgxLutTex    = try catalog.loadTexture(relativePath: "assets/textures/ms_ggx_lut.btex").texture
        localProbesTex = try catalog.loadTexture(relativePath: "assets/textures/local_probes.btex", asCubeArray: true).texture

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

        // Verify all 8 committed .bmesh files through AssetCatalog (SHA-256 + 64 B vertex stride check)
        // matching Vertex {p@0, n@16, uv@32, tangent@48} in docs/shader-reflection/m2-mesh-vs.json and film_core.h:210-214.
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
        var bmeshHandles: [OpaquePointer] = []
        var bmeshViews: [BooBmeshView] = []
        defer {
            for h in bmeshHandles { boo_bmesh_free(h) }
        }
        for stem in meshStems {
            let rel = "assets/meshes/\(stem).bmesh"
            let loadedMesh = try catalog.loadMesh(relativePath: rel)
            guard loadedMesh.vertexStride == 64 else {
                throw PreviewError("Mesh \(rel) vertex stride is \(loadedMesh.vertexStride), expected 64 B.")
            }
            let fileURL = resourcesURL.appendingPathComponent(rel)
            var view = BooBmeshView()
            var errBuf = [CChar](repeating: 0, count: 256)
            guard let rawHandle = boo_bmesh_load(fileURL.path, &view, &errBuf, errBuf.count) else {
                throw PreviewError("boo_bmesh_load failed for \(rel): \(String(cString: errBuf))")
            }
            guard view.vertex_stride == 64 else {
                boo_bmesh_free(rawHandle)
                throw PreviewError("BooBmeshView stride mismatch for \(rel).")
            }
            bmeshHandles.append(rawHandle)
            bmeshViews.append(view)
        }

        // Assemble unified vertex/index/meshFirstIndices/cityLights buffers (trilogy_renderer.cpp:1454-1870)
        var staticBufs = BooFilmStaticBuffers()
        var sceneErr = [CChar](repeating: 0, count: 256)
        let rawScene: OpaquePointer? = bmeshViews.withUnsafeBufferPointer { viewsPtr in
            boo_film_scene_create(viewsPtr.baseAddress, UInt32(viewsPtr.count), false, &staticBufs, &sceneErr, sceneErr.count)
        }
        guard let validScene = rawScene else {
            throw PreviewError("boo_film_scene_create failed: \(String(cString: sceneErr))")
        }
        self.sceneHandle = validScene

        guard staticBufs.vertex_stride == 64,
              staticBufs.city_light_stride == 48,
              let vPtr = staticBufs.vertices,
              let iPtr = staticBufs.indices,
              let fPtr = staticBufs.first_indices,
              let lPtr = staticBufs.city_lights,
              let cPtr = staticBufs.city_light_cells else {
            boo_film_scene_destroy(validScene)
            throw PreviewError("Invalid static buffers returned by boo_film_scene_create.")
        }

        let vbBytes = Int(staticBufs.vertex_count) * Int(staticBufs.vertex_stride)
        let ibBytes = Int(staticBufs.index_count) * MemoryLayout<UInt32>.stride
        let fbBytes = Int(staticBufs.first_index_count) * MemoryLayout<UInt32>.stride
        let lbBytes = max(48, Int(staticBufs.city_light_count) * Int(staticBufs.city_light_stride))
        let cbBytes = Int(staticBufs.city_light_cell_count) * MemoryLayout<UInt32>.stride

        // vertexBuffer uses .storageModeShared so per-frame deforming cloth patches (wind_banner / canopy_cloth,
        // trilogy_renderer.cpp:889-917) can update only the moving fabric submesh vertices cleanly before encoding.
        guard let vb = device.makeBuffer(bytes: vPtr, length: vbBytes, options: .storageModeShared),
              let ibStage = device.makeBuffer(bytes: iPtr, length: ibBytes, options: .storageModeShared),
              let fbStage = device.makeBuffer(bytes: fPtr, length: fbBytes, options: .storageModeShared),
              let lbStage = device.makeBuffer(bytes: lPtr, length: lbBytes, options: .storageModeShared),
              let cbStage = device.makeBuffer(bytes: cPtr, length: cbBytes, options: .storageModeShared),
              let ib = device.makeBuffer(length: ibBytes, options: .storageModePrivate),
              let fb = device.makeBuffer(length: fbBytes, options: .storageModePrivate),
              let lb = device.makeBuffer(length: lbBytes, options: .storageModePrivate),
              let cb = device.makeBuffer(length: cbBytes, options: .storageModePrivate),
              let verBuf = device.makeBuffer(length: 64, options: .storageModeShared) else {
            boo_film_scene_destroy(validScene)
            throw PreviewError("Could not allocate film static Metal buffers.")
        }
        vb.label = "Film vertices (64B)"
        ib.label = "Film indices"
        fb.label = "Film meshFirstIndices"
        lb.label = "Film gCityLights"
        cb.label = "Film gCityLightCells"
        verBuf.label = "Film verified counters"
        memset(verBuf.contents(), 0, 64)

        guard let uploadCmd = queue.makeCommandBuffer(),
              let blit = uploadCmd.makeBlitCommandEncoder() else {
            boo_film_scene_destroy(validScene)
            throw PreviewError("Could not create film static buffer blit encoder.")
        }
        blit.label = "Upload film static buffers"
        blit.copy(from: ibStage, sourceOffset: 0, to: ib, destinationOffset: 0, size: ibBytes)
        blit.copy(from: fbStage, sourceOffset: 0, to: fb, destinationOffset: 0, size: fbBytes)
        blit.copy(from: lbStage, sourceOffset: 0, to: lb, destinationOffset: 0, size: lbBytes)
        blit.copy(from: cbStage, sourceOffset: 0, to: cb, destinationOffset: 0, size: cbBytes)
        blit.endEncoding()
        uploadCmd.commit()
        uploadCmd.waitUntilCompleted()
        guard uploadCmd.status == .completed else {
            boo_film_scene_destroy(validScene)
            throw PreviewError("Film static buffer upload failed: \(String(describing: uploadCmd.error))")
        }

        self.vertexBuffer = vb
        self.indexBuffer = ib
        self.firstIndicesBuffer = fb
        self.cityLightsBuffer = lb
        self.cityLightCellsBuffer = cb
        self.verifiedBuffer = verBuf

        let initialInstCap = 4096
        guard let instBuf = device.makeBuffer(length: initialInstCap * 112, options: .storageModeShared) else {
            boo_film_scene_destroy(validScene)
            throw PreviewError("Could not allocate film instance buffer.")
        }
        instBuf.label = "Film sceneInstances"
        self.instanceBuffer = instBuf
        self.instanceBufferCapacity = initialInstCap

        // 3. Static samplers mirrored explicitly from src/render/trilogy_renderer.cpp:2096-2127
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

        // 4. Load film.metallib & build explicit PSOs and DepthStencilStates (trilogy_renderer.cpp:2133-2303)
        let filmLibURL = resourcesURL.appendingPathComponent("film.metallib")
        let filmLibrary = try device.makeLibrary(URL: filmLibURL)
        func filmFn(_ name: String) throws -> MTLFunction {
            guard let fn = filmLibrary.makeFunction(name: name) else {
                throw PreviewError("film.metallib is missing function '\(name)'.")
            }
            return fn
        }
        let taipeiLibURL = resourcesURL.appendingPathComponent("Taipei.metallib")
        let taipeiLibrary = try device.makeLibrary(URL: taipeiLibURL)
        guard let tensorFn = taipeiLibrary.makeFunction(name: "CSLiveTensorSub") else {
            throw PreviewError("Taipei.metallib is missing CSLiveTensorSub.")
        }
        tensorSubPipeline = try device.makeComputePipelineState(function: tensorFn)

        let vsMain = try filmFn("VSMain")
        let psDepthCutout = try filmFn("PSDepthCutout")
        let psMain = try filmFn("PSMain")
        let psMainCutout = try filmFn("PSMainCutout")
        let vsSky = try filmFn("VSSky")
        let psSky = try filmFn("PSSky")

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
        depthOpaquePipeline = try device.makeRenderPipelineState(descriptor: depthDesc)

        depthDesc.label = "Film depthCutout"
        depthDesc.fragmentFunction = psDepthCutout
        depthCutoutPipeline = try device.makeRenderPipelineState(descriptor: depthDesc)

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
        meshOpaquePipeline = try device.makeRenderPipelineState(descriptor: meshDesc)

        meshDesc.label = "Film rasterCutout"
        meshDesc.fragmentFunction = psMainCutout
        meshCutoutPipeline = try device.makeRenderPipelineState(descriptor: meshDesc)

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
        skyPipeline = try device.makeRenderPipelineState(descriptor: skyDesc)

        // Orbital cutaway sky PSO (src/render/trilogy_renderer.cpp:2298-2302: DepthEnable = FALSE, DSVFormat = UNKNOWN)
        skyDesc.label = "Film orbitalSky"
        skyDesc.depthAttachmentPixelFormat = .invalid
        orbitalSkyPipeline = try device.makeRenderPipelineState(descriptor: skyDesc)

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
        // Mesh opaque & cutout: DepthEnable=TRUE, DepthWriteMask=ZERO, DepthFunc=EQUAL (:2204)
        meshEqualDepthState = try makeDepthState(label: "Mesh color EQUAL+NOWRITE", compare: .equal, write: false)
        // Sky: DepthEnable=TRUE, DepthWriteMask=ZERO, DepthFunc=LESS_EQUAL (:2297)
        skyLessEqualDepthState = try makeDepthState(label: "Sky LESS_EQUAL+NOWRITE", compare: .lessEqual, write: false)
        // Orbital sky: DepthEnable=FALSE (:2300)
        orbitalDepthState = try makeDepthState(label: "Orbital ALWAYS+NOWRITE", compare: .always, write: false)

        // Plain tonemap/blit PSO (.rgba16Float -> .bgra8Unorm)
        let blitLib = try device.makeLibrary(source: filmPlainTonemapShaderSource, options: nil)
        guard let blitVS = blitLib.makeFunction(name: "filmPlainTonemapVS"),
              let blitPS = blitLib.makeFunction(name: "filmPlainTonemapPS") else {
            throw PreviewError("Could not compile filmPlainTonemap shader.")
        }
        let blitDesc = MTLRenderPipelineDescriptor()
        blitDesc.label = "Film plain tonemap blit"
        blitDesc.vertexFunction = blitVS
        blitDesc.fragmentFunction = blitPS
        blitDesc.vertexDescriptor = nil
        blitDesc.rasterSampleCount = 1
        blitDesc.colorAttachments[0].pixelFormat = .bgra8Unorm
        blitDesc.colorAttachments[0].isBlendingEnabled = false
        blitDesc.colorAttachments[0].writeMask = .all
        plainTonemapPipeline = try device.makeRenderPipelineState(descriptor: blitDesc)
    }

    deinit {
        boo_film_scene_destroy(sceneHandle)
    }

    @discardableResult
    func encode(
        _ command: MTLCommandBuffer,
        to outputPass: MTLRenderPassDescriptor,
        filmSeconds: Float,
        edition: FilmEdition,
        flipVertical: Bool = false
    ) throws -> MTLTexture {
        guard let destination = outputPass.colorAttachments[0].texture else {
            throw PreviewError("FilmMeshRenderer requires a destination texture.")
        }
        let width = destination.width
        let height = destination.height
        if targets?.width != width || targets?.height != height {
            targets = try FilmRasterTargets(device: device, width: width, height: height)
        }
        guard let targets else {
            throw PreviewError("Could not allocate film render targets.")
        }

        let editionCode: UInt32 = (edition == .midnight) ? 1 : 0
        let moodIris = boo_film_evaluate_mood_iris(filmSeconds, editionCode, filmSeed)
        let bakedFrame = try bakedEvaluator.evaluateFrame(
            filmSeconds: filmSeconds,
            moodIrisAngle: moodIris,
            motionScale: 1.0,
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

                // Card R-b scope: NO glass (include_glass=false), NO facade (include_facade=false)
                return boo_film_scene_prepare_frame(
                    sceneHandle,
                    filmSeconds,
                    UInt32(width),
                    UInt32(height),
                    editionCode,
                    filmSeed,
                    false,
                    false,
                    &inputs,
                    &frameView)
            }
        }
        guard ok else {
            throw PreviewError("boo_film_scene_prepare_frame failed at \(filmSeconds)s.")
        }

        // Apply any deforming cloth vertex patches (wind_banner / canopy_cloth, trilogy_renderer.cpp:913-917)
        if frameView.deform_patch_count > 0 {
            let vbBase = vertexBuffer.contents()
            withUnsafePointer(to: &frameView.deform_patches) { tuplePtr in
                let patches = UnsafeRawPointer(tuplePtr).assumingMemoryBound(to: BooFilmDeformPatch.self)
                for i in 0..<Int(frameView.deform_patch_count) {
                    let patch = patches[i]
                    if let src = patch.vertices, patch.vertex_count > 0 {
                        let byteOffset = Int(patch.first_vertex) * 64
                        let byteSize = Int(patch.vertex_count) * 64
                        if byteOffset + byteSize <= vertexBuffer.length {
                            memcpy(vbBase.advanced(by: byteOffset), src, byteSize)
                        }
                    }
                }
            }
        }

        // Upload frame instances (InstanceData, 112 B stride)
        let instCount = Int(frameView.instance_count)
        if instCount > instanceBufferCapacity {
            let newCap = max(instCount, instanceBufferCapacity * 2)
            guard let grown = device.makeBuffer(length: newCap * 112, options: .storageModeShared) else {
                throw PreviewError("Could not grow film instance buffer to \(newCap) instances.")
            }
            grown.label = "Film sceneInstances"
            instanceBuffer = grown
            instanceBufferCapacity = newCap
        }
        if instCount > 0, let instSrc = frameView.instances {
            memcpy(instanceBuffer.contents(), instSrc, instCount * 112)
        }
        memset(verifiedBuffer.contents(), 0, 16)

        // 1. Update 320x180 RGBA16F tensorField via CSLiveTensorSub (src/render/m1_taipei_slice.cpp:4144-4154)
        do {
            guard let compute = command.makeComputeCommandEncoder() else {
                throw PreviewError("Could not create tensorField compute encoder.")
            }
            compute.label = "Film CSLiveTensorSub"
            compute.setComputePipelineState(tensorSubPipeline)
            var tsc = FilmTensorSubUniforms(
                filmTime: frameView.scene_constants.time,
                revealOpen01: frameView.scene_constants.reveal,
                isMidnight: editionCode,
                deterministicSeed: frameView.deterministic_seed)
            compute.setBytes(&tsc, length: MemoryLayout<FilmTensorSubUniforms>.stride, index: 0)
            compute.setTexture(tensorFieldTex, index: 0)
            compute.dispatchThreadgroups(
                MTLSize(width: 40, height: 23, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
            compute.endEncoding()
        }

        // Helper configuring explicit rasterizer state on every render encoder (src/render/trilogy_renderer.cpp:2134, 2203, 3827)
        func configureRasterizer(_ encoder: MTLRenderCommandEncoder) {
            // D3D12 FrontCounterClockwise = FALSE (clockwise is front); clip-space +Y is up and viewport (0,0) is top-left
            // identically in D3D12 and Metal (no -fvk-invert-y), so .clockwise preserves SV_IsFrontFace / [[front_facing]].
            encoder.setFrontFacing(.clockwise)
            encoder.setCullMode(.none)
            encoder.setTriangleFillMode(.fill)
            encoder.setDepthClipMode(.clip)
            encoder.setViewport(MTLViewport(
                originX: 0.0, originY: 0.0,
                width: Double(width), height: Double(height),
                znear: 0.0, zfar: 1.0))
            encoder.setScissorRect(MTLScissorRect(x: 0, y: 0, width: width, height: height))
        }

        let batches: UnsafeBufferPointer<BooFilmDrawBatch>
        if let batchPtr = frameView.batches, frameView.batch_count > 0 {
            batches = UnsafeBufferPointer(start: batchPtr, count: Int(frameView.batch_count))
        } else {
            batches = UnsafeBufferPointer(start: nil, count: 0)
        }

        var sceneCB = frameView.scene_constants
        var drawCB = frameView.draw_constants

        if frameView.is_orbital {
            // Orbital cutaway path (src/render/m1_taipei_slice.cpp:4204-4206, trilogy_renderer.cpp:2298-2302)
            let orbPass = MTLRenderPassDescriptor()
            orbPass.colorAttachments[0].texture = targets.hdr
            orbPass.colorAttachments[0].loadAction = .dontCare
            orbPass.colorAttachments[0].storeAction = .store
            orbPass.colorAttachments[1].texture = targets.distance
            orbPass.colorAttachments[1].loadAction = .dontCare
            orbPass.colorAttachments[1].storeAction = .store
            orbPass.colorAttachments[7].texture = targets.dofDistance
            orbPass.colorAttachments[7].loadAction = .dontCare
            orbPass.colorAttachments[7].storeAction = .dontCare

            guard let enc = command.makeRenderCommandEncoder(descriptor: orbPass) else {
                throw PreviewError("Could not start film orbital sky pass.")
            }
            enc.label = "Film orbital sky"
            configureRasterizer(enc)
            enc.setRenderPipelineState(orbitalSkyPipeline)
            enc.setDepthStencilState(orbitalDepthState)
            enc.setFragmentBytes(&sceneCB, length: MemoryLayout<BooFilmSceneConstants>.size, index: psBufScene)
            enc.setFragmentTexture(tensorFieldTex, index: psTexTensor)
            enc.setFragmentTexture(envHdrTex, index: psTexEnvHdr)
            enc.setFragmentSamplerState(linearClampSampler, index: psSampLinearClamp)
            enc.setFragmentSamplerState(equirectSampler, index: psSampEquirect)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        } else {
            // 2. Depth prepass: clear D32F to 1.0, draw opaque then cutout (src/render/trilogy_renderer.cpp:3826, 4131-4134)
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
            depthEnc.setVertexBuffer(instanceBuffer, offset: 0, index: vsBufInstances)
            depthEnc.setVertexBuffer(firstIndicesBuffer, offset: 0, index: vsBufFirstIndices)

            depthEnc.setFragmentBytes(&sceneCB, length: MemoryLayout<BooFilmSceneConstants>.size, index: depthCutPsBufScene)
            depthEnc.setFragmentTexture(albedoAlphaTex, index: depthCutPsTexAlbedo)
            depthEnc.setFragmentSamplerState(anisoWrapSampler, index: depthCutPsSampAnisoWrap)
            depthEnc.setFragmentSamplerState(linearWrapSampler, index: depthCutPsSampLinearWrap)

            // 2a. Depth opaque batches
            depthEnc.setRenderPipelineState(depthOpaquePipeline)
            for batch in batches where !batch.cutout && !batch.media_facade {
                drawCB.instance_base = batch.first
                depthEnc.setVertexBytes(&drawCB, length: MemoryLayout<BooFilmDrawRootConstants>.size, index: vsBufDraw)
                depthEnc.drawPrimitives(
                    type: .triangle,
                    vertexStart: 0,
                    vertexCount: Int(batch.index_count),
                    instanceCount: Int(batch.count))
            }

            // 2b. Depth cutout batches
            depthEnc.setRenderPipelineState(depthCutoutPipeline)
            for batch in batches where batch.cutout {
                drawCB.instance_base = batch.first
                depthEnc.setVertexBytes(&drawCB, length: MemoryLayout<BooFilmDrawRootConstants>.size, index: vsBufDraw)
                depthEnc.drawPrimitives(
                    type: .triangle,
                    vertexStart: 0,
                    vertexCount: Int(batch.index_count),
                    instanceCount: Int(batch.count))
            }
            depthEnc.endEncoding()

            // 3. Color pass: opaque (DEPTH EQUAL), cutout (DEPTH EQUAL), sky last at z=1.0 (DEPTH LESS_EQUAL)
            //    (src/render/trilogy_renderer.cpp:4135-4148)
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
            colorPass.colorAttachments[7].loadAction = .dontCare
            colorPass.colorAttachments[7].storeAction = .dontCare

            colorPass.depthAttachment.texture = targets.depth
            colorPass.depthAttachment.loadAction = .load
            colorPass.depthAttachment.storeAction = .dontCare

            guard let colorEnc = command.makeRenderCommandEncoder(descriptor: colorPass) else {
                throw PreviewError("Could not start film mesh & sky color pass.")
            }
            colorEnc.label = "Film mesh & sky pass"
            configureRasterizer(colorEnc)

            // Vertex resources
            colorEnc.setVertexBytes(&sceneCB, length: MemoryLayout<BooFilmSceneConstants>.size, index: vsBufScene)
            colorEnc.setVertexBuffer(vertexBuffer, offset: 0, index: vsBufVertices)
            colorEnc.setVertexBuffer(indexBuffer, offset: 0, index: vsBufIndices)
            colorEnc.setVertexBuffer(instanceBuffer, offset: 0, index: vsBufInstances)
            colorEnc.setVertexBuffer(firstIndicesBuffer, offset: 0, index: vsBufFirstIndices)

            // Fragment buffers, textures & 4 static samplers
            colorEnc.setFragmentBytes(&sceneCB, length: MemoryLayout<BooFilmSceneConstants>.size, index: psBufScene)
            colorEnc.setFragmentBytes(&drawCB, length: MemoryLayout<BooFilmDrawRootConstants>.size, index: psBufDraw)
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

            colorEnc.setFragmentSamplerState(linearClampSampler, index: psSampLinearClamp)
            colorEnc.setFragmentSamplerState(anisoWrapSampler, index: psSampAnisoWrap)
            colorEnc.setFragmentSamplerState(equirectSampler, index: psSampEquirect)
            colorEnc.setFragmentSamplerState(linearWrapSampler, index: psSampLinearWrap)

            // 3a. Opaque mesh pass (DepthFunc = EQUAL, DepthWriteMask = ZERO)
            colorEnc.setRenderPipelineState(meshOpaquePipeline)
            colorEnc.setDepthStencilState(meshEqualDepthState)
            for batch in batches where !batch.cutout && !batch.media_facade {
                drawCB.instance_base = batch.first
                colorEnc.setVertexBytes(&drawCB, length: MemoryLayout<BooFilmDrawRootConstants>.size, index: vsBufDraw)
                colorEnc.setFragmentBytes(&drawCB, length: MemoryLayout<BooFilmDrawRootConstants>.size, index: psBufDraw)
                colorEnc.drawPrimitives(
                    type: .triangle,
                    vertexStart: 0,
                    vertexCount: Int(batch.index_count),
                    instanceCount: Int(batch.count))
            }

            // 3b. Alpha cutout mesh pass (DepthFunc = EQUAL, DepthWriteMask = ZERO)
            colorEnc.setRenderPipelineState(meshCutoutPipeline)
            for batch in batches where batch.cutout {
                drawCB.instance_base = batch.first
                colorEnc.setVertexBytes(&drawCB, length: MemoryLayout<BooFilmDrawRootConstants>.size, index: vsBufDraw)
                colorEnc.setFragmentBytes(&drawCB, length: MemoryLayout<BooFilmDrawRootConstants>.size, index: psBufDraw)
                colorEnc.drawPrimitives(
                    type: .triangle,
                    vertexStart: 0,
                    vertexCount: Int(batch.index_count),
                    instanceCount: Int(batch.count))
            }

            // 3c. Sky pass last at z = 1.0 (DepthFunc = LESS_EQUAL, DepthWriteMask = ZERO)
            colorEnc.setRenderPipelineState(skyPipeline)
            colorEnc.setDepthStencilState(skyLessEqualDepthState)
            colorEnc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            colorEnc.endEncoding()
        }

        // 4. Plain tonemap/blit from rgba16Float HDR target into .bgra8Unorm destination
        guard let blitEnc = command.makeRenderCommandEncoder(descriptor: outputPass) else {
            throw PreviewError("Could not start film plain tonemap blit pass.")
        }
        blitEnc.label = "Film plain tonemap blit"
        configureRasterizer(blitEnc)
        blitEnc.setRenderPipelineState(plainTonemapPipeline)
        var blitUniforms = FilmBlitUniforms(preExposure: 0.94, flipVertical: flipVertical ? 1 : 0)
        blitEnc.setFragmentBytes(&blitUniforms, length: MemoryLayout<FilmBlitUniforms>.stride, index: 0)
        blitEnc.setFragmentTexture(targets.hdr, index: 0)
        blitEnc.setFragmentSamplerState(linearClampSampler, index: 0)
        blitEnc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        blitEnc.endEncoding()

        return targets.hdr
    }

    func renderCaptureAndVerify(
        to texture: MTLTexture,
        filmSeconds: Float,
        edition: FilmEdition,
        flipVertical: Bool
    ) throws -> (gpuMilliseconds: Double, hdrNonFiniteComponents: Int) {
        guard let command = queue.makeCommandBuffer() else {
            throw PreviewError("Could not create film capture command buffer.")
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store

        let hdrTex = try encode(command, to: pass, filmSeconds: filmSeconds, edition: edition, flipVertical: flipVertical)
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
