import CryptoKit
import Foundation
import Metal

/// Opt-in source spatial resolve for the authored High split path. Never created unless a caller hands
/// `FilmRayLighting.enableSplitResolve` the compiled history library directory (history.metallib, bindings.json,
/// translation.json). Held High additionally uses the original `PSAccumBlend` on the full mesh HDR after glass,
/// before particles. The renderer owns sample eligibility, continuity and command ordering.
///
/// Per frame the opaque batches of the production color pass are replaced by one private split draw:
///   private pass  : the same opaque ray draws with source interFlags bit 4 write PRIVATE base HDR (alpha 1 where drawn,
///                   cleared to alpha 0) and the four source guides (normal/roughness, diffuse/hit, specular/hit,
///                   packed modulation + view depth, cleared to the far sentinel). Depth is loaded for the exact EQUAL
///                   test and never written; the original physical distance (1) and focus (7) are attached, so this one draw
///                   replaces the unsplit opaque shading.
///   spatial pass  : source 16-tap resolve ADDED to the private base only (never to fully lit HDR).
///   copy pass     : private base copied to the graph HDR by its own alpha, so uncovered pixels keep the graph's raster.
final class FilmRaySplitResolve {
    static let pinnedMeshHash = "72594e824a8b78ef0f641c0f924e95d4dd1f9addfb5d59500060cefadcd02049"
    /// `asuint(600000.0)`: the source far sentinel in the packed view-depth channel.
    static let farViewDepthBits: UInt32 = Float(600000).bitPattern

    struct Targets {
        let base, normalRoughness, diffuse, specular, modulationDepth: MTLTexture
        var width: Int { base.width }
        var height: Int { base.height }
    }
    /// Gate-only readback of the private targets after the copy.
    struct Capture {
        let base: MTLBuffer          // RGBA16F after the spatial add
        let modulation: MTLBuffer    // RGBA32Uint
        let width: Int, height: Int
    }

    /// Authored deterministic-resolve constants at moving playback: scale 1, firefly centre clamp on
    /// (`deterministicResolveFlags(false, false, false) == 1`). A gate sets scale 0 for the zero-radius recombination.
    var spatialScale: Float = 1
    var centerClamp = true
    var captureForGate = false
    var lastCapture: Capture?
    private(set) var lastHistoryInput: MTLBuffer?   // RGBA16F before the luminance clamp
    private(set) var lastHistoryOutput: MTLBuffer?  // RGBA32F after the weighted blend

    let libraryDigest: String
    private let device: MTLDevice
    private let spatial: MTLRenderPipelineState
    private let composite: MTLRenderPipelineState
    private let historyPipelines: (blend: MTLRenderPipelineState, restore: MTLRenderPipelineState)?
    var supportsHistory: Bool { historyPipelines != nil }
    private var history: MTLTexture?
    private var historyInitialized = false
    private var targets: Targets?

    init(device: MTLDevice, directory: URL, rayShaderTree: String) throws {
        func data(_ name: String) throws -> Data { try Data(contentsOf: directory.appendingPathComponent(name)) }
        func digest(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }
        let translationData = try data("translation.json"), binary = try data("history.metallib"), bindingsData = try data("bindings.json")
        guard let manifest = try JSONSerialization.jsonObject(with: translationData) as? [String: Any],
              let inputs = manifest["inputs"] as? [String: String],
              let metallibHash = manifest["metallib"] as? String, let bindingsHash = manifest["bindings"] as? String,
              let tree = manifest["shader_tree"] as? String else {
            throw PreviewError("History translation manifest is malformed.")
        }
        guard inputs["m2_mesh.hlsl"] == Self.pinnedMeshHash, digest(binary) == metallibHash, digest(bindingsData) == bindingsHash,
              tree == rayShaderTree else {
            throw PreviewError("History shader provenance mismatch (library, bindings or shader tree differ from the ray materials).")
        }
        guard let bindings = try JSONSerialization.jsonObject(with: bindingsData) as? [String: [String: [Any]]] else {
            throw PreviewError("History bindings are malformed.")
        }
        func slot(_ stage: String, _ name: String, _ kind: String) throws -> Int {
            guard let e = bindings[stage]?[name], e.count == 2, e[0] as? String == kind, let i = e[1] as? Int else {
                throw PreviewError("History bindings have no \(kind) '\(name)' for \(stage).")
            }
            return i
        }
        // The encoder below binds exactly these slots.
        guard try slot("PSDeterministicResolve", "DenoiseResolveCB", "buffer") == 0,
              try slot("PSDeterministicResolve", "gResNormRough", "texture") == 0,
              try slot("PSDeterministicResolve", "gResDiffRadHit", "texture") == 1,
              try slot("PSDeterministicResolve", "gResSpecRadHit", "texture") == 2,
              try slot("PSDeterministicResolve", "gResModViewZ", "texture") == 3,
              try slot("PSAccumResolve", "accumSrc", "texture") == 0 else {
            throw PreviewError("History slot table differs from the resolve encoder.")
        }
        let library = try device.makeLibrary(data: binary.withUnsafeBytes { DispatchData(bytes: $0) })
        guard let vs = library.makeFunction(name: "VSAccum"), let spatialFn = library.makeFunction(name: "PSDeterministicResolve"),
              let copyFn = library.makeFunction(name: "PSAccumResolve") else {
            throw PreviewError("History library is missing an original stage.")
        }
        func pipeline(_ fs: MTLFunction, label: String, format: MTLPixelFormat = .rgba16Float,
                      blend: (MTLRenderPipelineColorAttachmentDescriptor) -> Void) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.label = label
            d.vertexFunction = vs
            d.fragmentFunction = fs
            d.colorAttachments[0].pixelFormat = format
            blend(d.colorAttachments[0])
            var reflection: MTLRenderPipelineReflection?
            let pso = try StartupTrace.span("pipeline \(label)") {
                try device.makeRenderPipelineState(descriptor: d, options: [.bindingInfo], reflection: &reflection)
            }
            for binding in reflection?.fragmentBindings.filter(\.isUsed) ?? [] {
                let kind: String
                switch binding.type {
                case .buffer: kind = "buffer"
                case .texture: kind = "texture"
                default: throw PreviewError("\(label): unexpected binding '\(binding.name)'.")
                }
                guard let e = bindings[fs.name]?[binding.name], e.count == 2, e[0] as? String == kind, e[1] as? Int == binding.index else {
                    throw PreviewError("\(label): reflected \(kind) '\(binding.name)' at \(binding.index) disagrees with the binding file.")
                }
            }
            return pso
        }
        // Source blend: RGB add onto the private base; alpha (coverage) preserved.
        spatial = try pipeline(spatialFn, label: "Source spatial resolve") { a in
            a.isBlendingEnabled = true
            a.rgbBlendOperation = .add; a.alphaBlendOperation = .add
            a.sourceRGBBlendFactor = .one; a.destinationRGBBlendFactor = .one
            a.sourceAlphaBlendFactor = .zero; a.destinationAlphaBlendFactor = .one
        }
        // Source replacement: copy covered private pixels (alpha 1) over the graph HDR, keep the rest.
        composite = try pipeline(copyFn, label: "Source covered copy") { a in
            a.isBlendingEnabled = true
            a.rgbBlendOperation = .add; a.alphaBlendOperation = .add
            a.sourceRGBBlendFactor = .sourceAlpha; a.destinationRGBBlendFactor = .oneMinusSourceAlpha
            a.sourceAlphaBlendFactor = .one; a.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        }
        // Compile only as part of opt-in split preparation. A missing blend stage or unsupported
        // RGBA32F blend leaves both existing spatial pipelines available.
        do {
            guard try slot("PSAccumBlend", "accumSrc", "texture") == 0,
                  let blendFn = library.makeFunction(name: "PSAccumBlend") else {
                throw PreviewError("Missing source accumulation blend or unexpected texture slot.")
            }
            let blend = try pipeline(blendFn, label: "Held HDR average", format: .rgba32Float) { a in
                a.isBlendingEnabled = true
                a.rgbBlendOperation = .add
                a.alphaBlendOperation = .add
                a.sourceRGBBlendFactor = .blendColor
                a.destinationRGBBlendFactor = .oneMinusBlendColor
                a.sourceAlphaBlendFactor = .blendAlpha
                a.destinationAlphaBlendFactor = .oneMinusBlendAlpha
            }
            let restore = try pipeline(copyFn, label: "Held HDR restore") { $0.isBlendingEnabled = false }
            historyPipelines = (blend, restore)
        } catch {
            historyPipelines = nil
            NSLog("Held HDR history unavailable: %@", String(describing: error))
        }
        self.device = device
        libraryDigest = digest(binary)
    }

    func discardHistory() {
        history = nil
        historyInitialized = false
        lastHistoryInput = nil
        lastHistoryOutput = nil
    }

    /// A single tracked target in the renderer's ordered command queue. Submitted command buffers
    /// retain any retired texture until their last read completes.
    func prepareHistory(width: Int, height: Int) -> Bool {
        if let history, history.width == width, history.height == height { return true }
        discardHistory()
        guard supportsHistory, width > 0, height > 0 else { return false }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: width,
                                                         height: height, mipmapped: false)
        d.storageMode = .private
        d.usage = [.renderTarget, .shaderRead]
        history = device.makeTexture(descriptor: d)
        history?.label = "Held High HDR history"
        return history != nil
    }

    /// Mirrors the portable path in trilogy_renderer.cpp. PSAccumBlend clamps each input to luminance 48
    /// before the running average. PSAccumResolve overwrites all four channels, including silhouette edges.
    func encodeHistory(_ command: MTLCommandBuffer, hdr: MTLTexture, prior: Int) throws {
        lastHistoryInput = nil
        lastHistoryOutput = nil
        guard let history, let historyPipelines, history.width == hdr.width, history.height == hdr.height,
              hdr.pixelFormat == .rgba16Float, prior >= 0, prior == 0 || historyInitialized else {
            throw PreviewError("Held High history was not prepared for this frame.")
        }
        historyInitialized = false
        if captureForGate { lastHistoryInput = try captureTexture(command, hdr, bytes: 8) }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = history
        pass.colorAttachments[0].loadAction = prior == 0 ? .clear : .load
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        pass.colorAttachments[0].storeAction = .store
        guard let blend = command.makeRenderCommandEncoder(descriptor: pass) else {
            throw PreviewError("Could not start the held HDR blend.")
        }
        let weight = 1 / Float(min(prior, 4095) + 1)
        blend.label = "Held High HDR average"
        blend.setRenderPipelineState(historyPipelines.blend)
        blend.setBlendColor(red: weight, green: weight, blue: weight, alpha: weight)
        blend.setFragmentTexture(hdr, index: 0)
        blend.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        blend.endEncoding()
        if captureForGate { lastHistoryOutput = try captureTexture(command, history, bytes: 16) }

        pass.colorAttachments[0].texture = hdr
        pass.colorAttachments[0].loadAction = .dontCare
        guard let restore = command.makeRenderCommandEncoder(descriptor: pass) else {
            throw PreviewError("Could not start the held HDR restore.")
        }
        restore.label = "Held High HDR restore"
        restore.setRenderPipelineState(historyPipelines.restore)
        restore.setFragmentTexture(history, index: 0)
        restore.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        restore.endEncoding()
        historyInitialized = true
    }

    private func captureTexture(_ command: MTLCommandBuffer, _ texture: MTLTexture, bytes: Int) throws -> MTLBuffer {
        let row = texture.width * bytes
        guard let buffer = device.makeBuffer(length: row * texture.height, options: .storageModeShared),
              let blit = command.makeBlitCommandEncoder() else {
            throw PreviewError("Could not capture the held HDR target.")
        }
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1), to: buffer,
                  destinationOffset: 0, destinationBytesPerRow: row, destinationBytesPerImage: row * texture.height)
        blit.endEncoding()
        return buffer
    }

    /// Allocates (or reuses) the private targets. Called during preflight, before any write to the graph HDR.
    func prepare(width: Int, height: Int) -> Targets? {
        if let t = targets, t.width == width, t.height == height { return t }
        func make(_ format: MTLPixelFormat, _ label: String) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            d.storageMode = .private
            d.usage = [.renderTarget, .shaderRead]
            let t = device.makeTexture(descriptor: d)
            t?.label = label
            return t
        }
        guard let b = make(.rgba16Float, "Split base HDR"), let n = make(.rgba16Float, "Split normal/roughness"),
              let d = make(.rgba16Float, "Split diffuse/hit"), let s = make(.rgba16Float, "Split specular/hit"),
              let m = make(.rgba32Uint, "Split modulation/view depth") else { return nil }
        targets = Targets(base: b, normalRoughness: n, diffuse: d, specular: s, modulationDepth: m)
        return targets
    }

    /// Pass descriptor of the private split draw: base + the four guides cleared as the source does; depth loaded and
    /// stored unchanged (no write, and Apple tile memory must not hold garbage for the next pass).
    func splitPass(_ t: Targets, depth: MTLTexture, distance: MTLTexture, dofDistance: MTLTexture) -> MTLRenderPassDescriptor {
        let pass = MTLRenderPassDescriptor()
        func attach(_ i: Int, _ tex: MTLTexture, _ clear: MTLClearColor) {
            pass.colorAttachments[i].texture = tex
            pass.colorAttachments[i].loadAction = .clear
            pass.colorAttachments[i].clearColor = clear
            pass.colorAttachments[i].storeAction = .store
        }
        attach(0, t.base, MTLClearColorMake(0, 0, 0, 0))
        attach(2, t.normalRoughness, MTLClearColorMake(0, 0, 0, 0))
        attach(3, t.diffuse, MTLClearColorMake(0, 0, 0, 0))
        attach(4, t.specular, MTLClearColorMake(0, 0, 0, 0))
        attach(5, t.modulationDepth, MTLClearColorMake(0, 0, 0, Double(Self.farViewDepthBits)))
        // Original graph physical distance (slot 1) and optical focus (slot 7), R32Float, same clear/store as the color pass.
        attach(1, distance, MTLClearColorMake(3200, 0, 0, 0))
        attach(7, dofDistance, MTLClearColorMake(3200, 0, 0, 0))
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .load
        pass.depthAttachment.storeAction = .store
        return pass
    }

    /// Spatial add into the private base, then covered copy into the graph HDR.
    func encodeResolve(_ command: MTLCommandBuffer, into hdr: MTLTexture, clearGraphHDR: Bool = false,
                       heldPrior: Int? = nil) throws {
        guard let t = targets, t.width == hdr.width, t.height == hdr.height else { throw PreviewError("Split targets missing at resolve.") }
        lastHistoryInput = nil
        lastHistoryOutput = nil
        let spatialPass = MTLRenderPassDescriptor()
        spatialPass.colorAttachments[0].texture = t.base
        spatialPass.colorAttachments[0].loadAction = .load
        spatialPass.colorAttachments[0].storeAction = .store
        guard let e = command.makeRenderCommandEncoder(descriptor: spatialPass) else { throw PreviewError("No split spatial encoder.") }
        e.label = "Source spatial resolve (private base)"
        e.setRenderPipelineState(spatial)
        // The moving frame's centre clamp biases a converging average. Use the source's shrinking radius.
        let scale = heldPrior.map { 1 / (1 + 0.35 * Float(min(max(0, $0), 4095))) } ?? spatialScale
        let clampCenter = heldPrior == nil && centerClamp
        var words = SIMD4<UInt32>(UInt32(t.width), UInt32(t.height), scale.bitPattern, clampCenter ? 1 : 0)
        e.setFragmentBytes(&words, length: 16, index: 0)
        for (i, tex) in [t.normalRoughness, t.diffuse, t.specular, t.modulationDepth].enumerated() { e.setFragmentTexture(tex, index: i) }
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        e.endEncoding()

        let copyPass = MTLRenderPassDescriptor()
        copyPass.colorAttachments[0].texture = hdr
        // Single-shading frames never drew the graph HDR: the covered copy's load action is its original (0,0,0,1) clear.
        copyPass.colorAttachments[0].loadAction = clearGraphHDR ? .clear : .load
        copyPass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        copyPass.colorAttachments[0].storeAction = .store
        guard let c = command.makeRenderCommandEncoder(descriptor: copyPass) else { throw PreviewError("No split copy encoder.") }
        c.label = "Copy resolved source rays on covered pixels"
        c.setRenderPipelineState(composite)
        c.setFragmentTexture(t.base, index: 0)
        c.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        c.endEncoding()

        lastCapture = nil
        if captureForGate, let blit = command.makeBlitCommandEncoder() {
            func copy(_ tex: MTLTexture, _ bytes: Int) -> MTLBuffer? {
                guard let b = device.makeBuffer(length: tex.width * tex.height * bytes, options: .storageModeShared) else { return nil }
                blit.copy(from: tex, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                          sourceSize: MTLSize(width: tex.width, height: tex.height, depth: 1), to: b, destinationOffset: 0,
                          destinationBytesPerRow: tex.width * bytes, destinationBytesPerImage: tex.width * tex.height * bytes)
                return b
            }
            if let b = copy(t.base, 8), let m = copy(t.modulationDepth, 16) {
                lastCapture = Capture(base: b, modulation: m, width: t.width, height: t.height)
            }
            blit.endEncoding()
        }
    }
}
