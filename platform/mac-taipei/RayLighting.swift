import CryptoKit
import Foundation
import Metal

/// Opt-in ray lighting for the production film color pass. Nothing here is created unless a caller explicitly
/// hands `FilmMeshRenderer.enableRayLighting` a converted material library and its conversion manifest, so the
/// default app path never loads, compiles or binds any of it.
///
/// Scope: the three converted fragment functions (PSRay, PSRayCutout, PSRaySky) replace the raster fragment
/// functions per batch in the existing color pass. Depth prepass, glass, particles, bloom, composite, grade and
/// present stay the production code. Whether a frame used ray lighting is decided per frame; raster is the fallback.
final class FilmRayLighting {
    enum Variant: Int, CaseIterable {
        case opaque, cutout, sky
        var fragmentName: String { ["PSRay", "PSRayCutout", "PSRaySky"][rawValue] }
        var vertexName: String { self == .sky ? "VSSky" : "VSMain" }
    }

    /// Slot table for one variant, read from the generated conversion manifest and then checked against the
    /// pipeline's own binding reflection.
    struct Slots {
        var buffers: [String: Int] = [:]
        var textures: [String: Int] = [:]
        var samplers: [String: Int] = [:]
        func buffer(_ name: String) throws -> Int {
            guard let i = buffers[name] else { throw PreviewError("Ray manifest has no buffer '\(name)'.") }
            return i
        }
        func texture(_ name: String) throws -> Int {
            guard let i = textures[name] else { throw PreviewError("Ray manifest has no texture '\(name)'.") }
            return i
        }
        func sampler(_ name: String) throws -> Int {
            guard let i = samplers[name] else { throw PreviewError("Ray manifest has no sampler '\(name)'.") }
            return i
        }
    }

    /// One uncovered opaque batch: its position in the source order, geometry and every row of it that is not in the TLAS.
    struct BatchAttribution {
        struct Row {
            let row: Int, meshId: Int
            let origin: String
            let instanceMaterial: UInt32
            let geometryMaterial: UInt32?, geometryFlags: UInt32?
            let reasons: [String]
        }
        let batchIndex: Int       // index in the frame's source batch array
        let opaqueOrdinal: Int    // position among the opaque (non-cutout, non-facade) batches
        let first: Int, count: Int, indexCount: Int, meshId: Int
        let uncoveredRows: [Row]
    }

    /// What the last encoded frame did. Written on the encoding thread; read by headless gates after completion.
    struct FrameReport {
        var serial: UInt64 = 0
        var usedRay = false
        var fallbackReason: String?
        var opaqueRayBatches = 0, cutoutRayBatches = 0, skyRay = false
        var glassRayBatches = 0, glassRasterBatches = 0
        var opaqueRasterBatches = 0, cutoutRasterBatches = 0
        var tableRows = 0, includedRows = 0
        /// Offscreen city rows (opt-in): whether this frame's table was expanded, the rows written without a draw batch
        /// and their placements, selection accounting, and how many of those rows fall inside any draw range (must be 0).
        var expandedOffscreen = false
        var rayOnlyRows: [UInt32] = []
        var rayOnlyPlacements: [UInt32] = []
        var cityPlacements = 0, cityVisiblePlacements = 0, cityRayOnlyPlacements = 0
        /// Cheap count of ray-only rows (always set on ray frames). The arrays above and `rayOnlyRowsInDrawRanges` are
        /// filled only when `captureCityRows` is set by a headless gate.
        var rayOnlyRowCount = 0
        var rayOnlyRowsInDrawRanges = 0
        var declined = FilmRayReceiverAtlas.Declined()
        /// Source diffuse path level written into the opaque ray fragment's Scene constants this frame (0 = ordinary, 3 = High).
        var highPathLevel = 0
        var highPathSkipped: String?
        /// Opt-in source split guides + spatial resolve: whether this frame split its color pass, or why it did not.
        var splitRequested = false
        var splitApplied = false
        var denoiseApplied = false
        var splitSkipped: String?
        var splitBatches = 0
        /// Original raster opaque batches drawn inside the split encoder by the companion raster pipeline (mixed coverage).
        var splitRasterBatches = 0
        /// Gate only (`captureSplitRoutes`): per opaque batch in source order, true = ray fragment, false = raster companion.
        var splitRoute: [Bool] = []
        /// Gate only (`captureCoverageAttribution`): the opaque batches with uncovered TLAS rows and why, taken from the live table.
        var coverageAttribution: [BatchAttribution] = []
        var opaqueBatchCount = 0
        var diagnosticMarkerRequested = false
        var cutoutInstances = 0
        var tlasBytes = 0, referencedBLAS = 0
        /// Deformed rows included through a current-pose BLAS this frame, and the meshIds that were rebuilt.
        var dynamicRows = 0
        var dynamicGeometries: [Int] = []
        /// Deform patches actually blitted this frame (ray-enabled frames only).
        var appliedPatches: [FilmRayReceiverAtlas.AppliedPatch] = []
        /// Source bytes of those patches; filled only when `captureDeformPatches` is set by a headless gate.
        var patchData: [FilmMeshRenderer.GatePatchData] = []
    }

    let atlas: FilmRayReceiverAtlas
    let pipelines: [Variant: MTLRenderPipelineState]
    let slots: [Variant: Slots]
    /// One 64-byte shared counter block per variant (HLSL `verified[0]` = pixels that ran ray queries, `[1]` =
    /// wave query total, `[2]` = flags). Cleared by a blit at the start of each ray frame.
    let verified: [Variant: MTLBuffer]
    let libraryDigest: String

    /// The authored High four-sample diffuse path in the opaque ray fragment.
    /// Enabled only by the demo HUD or a gate, on frames that already use the ray scene.
    var highDiffusePath = false
    #if BOO_FILM_FOG
    var fog: FilmFog?
    #endif
    /// Route primary glass through PSRay only on a fully covered frame.
    var traceGlass = false
    /// The glass gate isolates the authored query counters from other opaque draws.
    var gateGlassVerified: MTLBuffer?
    /// Gate only. Omit one actual receiver from the TLAS, preserving every draw and instance index.
    var gateRasterRow: Int?
    /// Gate-only: sets the original benchmark bit 19 in the opaque ray Scene constants so `verified[2]` bit 0 reports the
    /// source four-path execution. Changes no shading.
    var diagnosticFourPathMarker = false

    /// Explicit opt-in: split guides and the authored spatial resolve on the High opaque draw (source interFlags bit 4). Only
    /// takes effect with `highDiffusePath`, a ready exact-frame TLAS and a successfully enabled `splitResolve`; any failed
    /// preflight leaves the ordinary single color pass untouched. Off by default.
    var splitGuides = false
    /// Test hook: fails the split preflight as if a resource were unavailable.
    var forceSplitPreflightFailure = false
    private(set) var splitResolve: FilmRaySplitResolve?
    private(set) var splitOpaque: MTLRenderPipelineState?
    /// Command-local counters of the exact split draw (same layout as `verified`), cleared every ray frame.
    private(set) var splitVerified: MTLBuffer?
    /// Companion of the authored raster `PSMain` (build-time variant `PSMainSplitRaster`) with the split encoder's attachment
    /// layout. It draws the original raster opaque batches of a mixed-coverage frame inside the private split pass: same
    /// HDR, distance and focus, zero guides and the far view-depth sentinel. Nil when it could not be built and verified.
    private(set) var splitRasterCompanion: MTLRenderPipelineState?
    /// Why the companion is unavailable (empty when it is present).
    private(set) var splitRasterCompanionIssue = "split raster companion was never requested"
    /// Test hook: makes the companion look unavailable so a mixed frame takes the real fail-closed preflight branch.
    var forceMissingSplitRasterCompanion = false
    /// Gate-only hooks, default off. `captureCoverageAttribution` records every uncovered opaque row with all its decline reasons;
    /// `captureSplitRoutes` records the per-batch route. `splitRouteFilter` changes which routes the private split draw uses, to measure each route's own coverage and build
    /// overlap (never set by the app).
    var captureCoverageAttribution = false
    var captureSplitRoutes = false
    /// `rasterBeforeRay` / `rasterAfterRay` additionally draw the companion twin of every ray batch immediately before / after it,
    /// and `allViaRaster` sends every opaque batch to the companion: gate-only constructions of exact equal-depth overlap in both
    /// draw orders and of the pure raster reference.
    enum SplitRouteFilter { case all, rayOnly, rasterOnly, allViaRaster, rasterBeforeRay, rasterAfterRay }
    var splitRouteFilter = SplitRouteFilter.all
    private let materialLibrary: MTLLibrary
    private let vertexMain: MTLFunction
    private let shaderTree: String

    // Test hooks. Both default to off; neither changes production behavior unless a gate sets them.
    /// Forces the not-ready path, as if no catalogue had been published.
    var forceFallback = false
    /// Offscreen city rows are prepared for the ready ray path (default). A gate clears this to measure the unexpanded table.
    var offscreenCityRows = true
    /// Copies the offscreen row and placement arrays into the frame report and scans the draw ranges for them. Default off;
    /// only the city gate sets it. Ordinary ray frames keep the counts only.
    var captureCityRows = false
    /// Offers this (previously built) snapshot instead of building a fresh TLAS; it must be refused as stale.
    var snapshotOverride: FilmRayReceiverAtlas.Snapshot?
    /// Copies each blitted deform patch's source vertices into the frame report so a gate can build a CPU reference.
    var captureDeformPatches = false

    private(set) var serial: UInt64 = 0
    var lastReport = FrameReport()
    var lastSnapshot: FilmRayReceiverAtlas.Snapshot?
    func nextSerial() -> UInt64 { serial &+= 1; return serial }

    private init(atlas: FilmRayReceiverAtlas, pipelines: [Variant: MTLRenderPipelineState], slots: [Variant: Slots],
                 verified: [Variant: MTLBuffer], digest: String, library: MTLLibrary, vertexMain: MTLFunction, shaderTree: String) {
        self.materialLibrary = library
        self.vertexMain = vertexMain
        self.shaderTree = shaderTree
        self.atlas = atlas
        self.pipelines = pipelines
        self.slots = slots
        self.verified = verified
        self.libraryDigest = digest
    }

    static func make(device: MTLDevice, vertexFunctions: [String: MTLFunction], atlas: FilmRayReceiverAtlas,
                     libraryURL: URL, conversionURL: URL) throws -> FilmRayLighting {
        guard device.supportsRaytracingFromRender else {
            throw PreviewError("This GPU cannot trace rays from render pipelines.")
        }
        guard MemoryLayout<BooFilmSceneConstants>.size == 160 else {
            throw PreviewError("Scene constants are \(MemoryLayout<BooFilmSceneConstants>.size) bytes; the ray fragments expect 160.")
        }
        // Manifest and library must agree before anything is compiled.
        let manifestData = try Data(contentsOf: conversionURL)
        guard let root = try JSONSerialization.jsonObject(with: manifestData) as? [String: Any],
              let stages = root["stages"] as? [String: Any],
              let expectedDigest = root["metallib_sha256"] as? String else {
            throw PreviewError("Ray conversion manifest is malformed.")
        }
        let libraryData = try Data(contentsOf: libraryURL)
        let digest = SHA256.hash(data: libraryData).map { String(format: "%02x", $0) }.joined()
        guard digest == expectedDigest else {
            throw PreviewError("Ray material library digest \(digest) does not match the manifest (\(expectedDigest)).")
        }
        let library = try device.makeLibrary(URL: libraryURL)
        guard Set(library.functionNames) == Set(Variant.allCases.map(\.fragmentName)) else {
            throw PreviewError("Ray material library has unexpected functions: \(library.functionNames).")
        }

        var pipelines: [Variant: MTLRenderPipelineState] = [:]
        var slots: [Variant: Slots] = [:]
        var verified: [Variant: MTLBuffer] = [:]
        // The first compile of PSRay and of PSRayCutout takes 17-20 s each, so the variants compile at the same time.
        typealias Compiled = (state: MTLRenderPipelineState, reflection: MTLRenderPipelineReflection?)
        var compiling: [(variant: Variant, slots: Slots, compiled: Background<Compiled>)] = []
        for variant in Variant.allCases {
            guard let vs = vertexFunctions[variant.vertexName], let ps = library.makeFunction(name: variant.fragmentName),
                  let stage = stages[variant.fragmentName] as? [String: Any],
                  let table = stage["metal_indices_for_render_adapter"] as? [String: [Any]] else {
                throw PreviewError("Missing function or manifest entry for \(variant.fragmentName).")
            }
            var s = Slots()
            for (name, entry) in table {
                guard entry.count == 2, let kind = entry[0] as? String, let index = entry[1] as? Int else {
                    throw PreviewError("Ray manifest slot '\(name)' for \(variant.fragmentName) is malformed.")
                }
                switch kind {
                case "buffer": s.buffers[name] = index
                case "texture": s.textures[name] = index
                case "sampler": s.samplers[name] = index
                default: throw PreviewError("Ray manifest slot '\(name)' has unknown kind '\(kind)'.")
                }
            }
            // Every name the render path binds must exist now, so encoding can never fail half way through an encoder.
            let need: [String: [String]] = [
                "buffers": ["Scene", "sceneInstances", "meshFirstIndices", "vertices", "indices", "verified", "scene"]
                    + (variant == .sky ? [] : ["Draw", "gCityLights", "gCityLightCells"]),
                "textures": ["tensorField", "gAlbedoAlphaTex", "gEnvHdrTex"]
                    + (variant == .sky ? [] : ["gNormalTex", "gOrmtTex", "roomFaces", "gMsGgxLut", "gLocalProbes"])
                    + (variant == .opaque ? ["gHeightTex"] : []),
                "samplers": ["linearClamp", "anisoWrap", "equirectSampler"] + (variant == .sky ? [] : ["linearWrap"]),
            ]
            for name in need["buffers"]! { _ = try s.buffer(name) }
            for name in need["textures"]! { _ = try s.texture(name) }
            for name in need["samplers"]! { _ = try s.sampler(name) }
            // Same attachment contract as the production mesh and sky pipelines (HDR, linear distance, DoF distance, D32F).
            let desc = MTLRenderPipelineDescriptor()
            desc.label = "Film ray \(variant.fragmentName)"
            desc.vertexFunction = vs
            desc.fragmentFunction = ps
            desc.vertexDescriptor = nil
            desc.rasterSampleCount = 1
            desc.isRasterizationEnabled = true
            for idx in 0..<8 {
                desc.colorAttachments[idx].pixelFormat = .invalid
                desc.colorAttachments[idx].isBlendingEnabled = false
                desc.colorAttachments[idx].writeMask = []
            }
            desc.colorAttachments[0].pixelFormat = .rgba16Float
            desc.colorAttachments[1].pixelFormat = .r32Float
            desc.colorAttachments[7].pixelFormat = .r32Float
            for idx in [0, 1, 7] { desc.colorAttachments[idx].writeMask = .all }
            desc.depthAttachmentPixelFormat = .depth32Float
            desc.stencilAttachmentPixelFormat = .invalid
            compiling.append((variant, s, Background {
                var reflection: MTLRenderPipelineReflection?
                let state = try StartupTrace.span("pipeline \(desc.label ?? "")") {
                    try device.makeRenderPipelineState(descriptor: desc, options: [.bindingInfo, .bufferTypeInfo], reflection: &reflection)
                }
                return (state, reflection)
            }))
        }
        for (variant, s, compiled) in compiling {
            let (pso, reflection) = try compiled.value()
            guard let reflection else { throw PreviewError("No pipeline reflection for \(variant.fragmentName).") }
            let active = reflection.fragmentBindings.filter(\.isUsed)
            for binding in active {
                let kind: String, wanted: Int?
                switch binding.type {
                case .buffer, .instanceAccelerationStructure: kind = "buffer"; wanted = s.buffers[binding.name]
                case .texture: kind = "texture"; wanted = s.textures[binding.name]
                case .sampler: kind = "sampler"; wanted = s.samplers[binding.name]
                default: throw PreviewError("\(variant.fragmentName): unexpected binding type for '\(binding.name)'.")
                }
                guard wanted == binding.index else {
                    throw PreviewError("\(variant.fragmentName): reflected \(kind) '\(binding.name)' is at \(binding.index), manifest says \(String(describing: wanted)).")
                }
            }
            guard let accel = active.first(where: { $0.name == "scene" }), accel.type == .instanceAccelerationStructure else {
                throw PreviewError("\(variant.fragmentName) has no active instance acceleration structure.")
            }
            let constants = active.compactMap { $0 as? MTLBufferBinding }
            guard constants.first(where: { $0.name == "Scene" })?.bufferDataSize == 160 else {
                throw PreviewError("\(variant.fragmentName): Scene constant size is not 160 bytes.")
            }
            if variant != .sky {
                guard constants.first(where: { $0.name == "Draw" })?.bufferDataSize == 32 else {
                    throw PreviewError("\(variant.fragmentName): Draw constant size is not 32 bytes.")
                }
            }
            guard let counter = device.makeBuffer(length: 64, options: .storageModeShared) else {
                throw PreviewError("Could not allocate ray counters.")
            }
            counter.label = "Film ray verified \(variant.fragmentName)"
            pipelines[variant] = pso
            slots[variant] = s
            verified[variant] = counter
        }
        guard let vsMain = vertexFunctions["VSMain"], let tree = root["shader_tree"] as? String else {
            throw PreviewError("Ray conversion manifest has no shader tree.")
        }
        return FilmRayLighting(atlas: atlas, pipelines: pipelines, slots: slots, verified: verified, digest: digest,
                               library: library, vertexMain: vsMain, shaderTree: tree)
    }

    /// Builds everything the split path needs: the verified history stages and the opaque ray pipeline whose targets are
    /// the private base and the four guides. Optional; a failure leaves ordinary and High ray lighting untouched.
    func enableSplitResolve(device: MTLDevice, historyDirectory: URL, rasterCompanion: SplitRasterCompanionSource? = nil) throws {
        let resolve = try FilmRaySplitResolve(device: device, directory: historyDirectory, rayShaderTree: shaderTree)
        guard let ps = materialLibrary.makeFunction(name: Variant.opaque.fragmentName) else { throw PreviewError("No PSRay for split.") }
        let desc = MTLRenderPipelineDescriptor()
        desc.label = "Film ray PSRay split guides"
        desc.vertexFunction = vertexMain
        desc.fragmentFunction = ps
        desc.vertexDescriptor = nil
        desc.rasterSampleCount = 1
        desc.isRasterizationEnabled = true
        for idx in 0..<8 {
            desc.colorAttachments[idx].pixelFormat = .invalid
            desc.colorAttachments[idx].isBlendingEnabled = false
            desc.colorAttachments[idx].writeMask = []
        }
        // Source split layout: 0 base, 2 normal/roughness, 3 diffuse/hit, 4 specular/hit, 5 packed modulation/view depth.
        // Plus the original graph physical distance (1) and optical focus (7), R32Float, so this single draw owns them.
        for idx in [0, 2, 3, 4] { desc.colorAttachments[idx].pixelFormat = .rgba16Float }
        desc.colorAttachments[5].pixelFormat = .rgba32Uint
        for idx in [1, 7] { desc.colorAttachments[idx].pixelFormat = .r32Float }
        for idx in [0, 1, 2, 3, 4, 5, 7] { desc.colorAttachments[idx].writeMask = .all }
        desc.depthAttachmentPixelFormat = .depth32Float
        var reflection: MTLRenderPipelineReflection?
        let pso = try StartupTrace.span("pipeline \(desc.label ?? "")") {
                try device.makeRenderPipelineState(descriptor: desc, options: [.bindingInfo, .bufferTypeInfo], reflection: &reflection)
            }
        guard let table = slots[.opaque], let reflection else { throw PreviewError("No split reflection.") }
        for binding in reflection.fragmentBindings.filter(\.isUsed) {
            let wanted: Int?
            switch binding.type {
            case .buffer, .instanceAccelerationStructure: wanted = table.buffers[binding.name]
            case .texture: wanted = table.textures[binding.name]
            case .sampler: wanted = table.samplers[binding.name]
            default: wanted = nil
            }
            guard wanted == binding.index else { throw PreviewError("Split PSRay binding '\(binding.name)' disagrees with the ray manifest.") }
        }
        guard let counter = device.makeBuffer(length: 64, options: .storageModeShared) else { throw PreviewError("No split counters.") }
        counter.label = "Film ray verified split PSRay"
        splitResolve = resolve
        splitOpaque = pso
        splitVerified = counter
        splitRasterCompanion = nil
        splitRasterCompanionIssue = "no split raster companion was supplied"
        if let source = rasterCompanion {
            do {
                splitRasterCompanion = try makeSplitRasterCompanion(device: device, source: source)
                splitRasterCompanionIssue = ""
            } catch {
                splitRasterCompanionIssue = String(describing: error)
            }
        }
    }

    /// The film library function and binding tables a companion is built and verified from.
    struct SplitRasterCompanionSource {
        let function: MTLFunction
        /// Resolved `film-bindings.json` stage tables of the companion and of the authored raster `m2-mesh-ps`.
        let companion: Slots
        let original: Slots
        /// The authored raster `Draw`/`Scene` constant sizes the companion must keep.
        let sceneBytes: Int
        let drawBytes: Int
    }

    private func makeSplitRasterCompanion(device: MTLDevice, source: SplitRasterCompanionSource) throws -> MTLRenderPipelineState {
        guard source.companion.buffers == source.original.buffers, source.companion.textures == source.original.textures,
              source.companion.samplers == source.original.samplers else {
            throw PreviewError("Split raster companion bindings differ from the authored raster PSMain.")
        }
        let desc = MTLRenderPipelineDescriptor()
        desc.label = "Film raster PSMain split companion"
        desc.vertexFunction = vertexMain
        desc.fragmentFunction = source.function
        desc.vertexDescriptor = nil
        desc.rasterSampleCount = 1
        desc.isRasterizationEnabled = true
        for idx in 0..<8 {
            desc.colorAttachments[idx].pixelFormat = .invalid
            desc.colorAttachments[idx].isBlendingEnabled = false
            desc.colorAttachments[idx].writeMask = []
        }
        for idx in [0, 2, 3, 4] { desc.colorAttachments[idx].pixelFormat = .rgba16Float }
        desc.colorAttachments[5].pixelFormat = .rgba32Uint
        for idx in [1, 7] { desc.colorAttachments[idx].pixelFormat = .r32Float }
        for idx in [0, 1, 2, 3, 4, 5, 7] { desc.colorAttachments[idx].writeMask = .all }
        desc.depthAttachmentPixelFormat = .depth32Float
        var reflection: MTLRenderPipelineReflection?
        let pso = try StartupTrace.span("pipeline \(desc.label ?? "")") {
                try device.makeRenderPipelineState(descriptor: desc, options: [.bindingInfo, .bufferTypeInfo], reflection: &reflection)
            }
        guard let reflection else { throw PreviewError("No reflection for the split raster companion.") }
        let active = reflection.fragmentBindings.filter(\.isUsed)
        for binding in active {
            let wanted: Int?
            switch binding.type {
            case .buffer: wanted = source.original.buffers[binding.name]
            case .texture: wanted = source.original.textures[binding.name]
            case .sampler: wanted = source.original.samplers[binding.name]
            default: wanted = nil
            }
            guard wanted == binding.index else {
                throw PreviewError("Split raster companion binding '\(binding.name)' is at \(binding.index); the authored raster PSMain has \(String(describing: wanted)).")
            }
        }
        let constants = active.compactMap { $0 as? MTLBufferBinding }
        guard constants.first(where: { $0.name == "Scene" })?.bufferDataSize == source.sceneBytes,
              constants.first(where: { $0.name == "Draw" })?.bufferDataSize == source.drawBytes else {
            throw PreviewError("Split raster companion Scene/Draw constants are not \(source.sceneBytes)/\(source.drawBytes) bytes.")
        }
        return pso
    }
}
