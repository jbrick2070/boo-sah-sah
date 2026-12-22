import CryptoKit
import Foundation
import Metal

struct AssetManifestEntry: Decodable {
    let id: String
    let path: String
    let kind: String
    let sha256: String
}

struct AssetManifest: Decodable {
    let schema: Int
    let assets: [AssetManifestEntry]
}

struct LoadedSubmesh {
    let firstIndex: UInt32
    let indexCount: UInt32
    let material: UInt32
    let part: UInt32
    let firstVertex: UInt32
    let vertexCount: UInt32
}

struct LoadedMesh {
    let vertexBuffer: MTLBuffer
    let indexBuffer: MTLBuffer
    let vertexCount: Int
    let indexCount: Int
    let vertexStride: Int
    let submeshes: [LoadedSubmesh]
    let boundsMin: SIMD3<Float>
    let boundsMax: SIMD3<Float>
}

struct LoadedTexture {
    let texture: MTLTexture
    let dxgiFormat: UInt32
    let pixelFormat: MTLPixelFormat
    let width: Int
    let height: Int
    let arraySize: Int
    let mipCount: Int
}

// Exact DXGI format codes supported by src/render/btex.cpp:
//   10 = DXGI_FORMAT_R16G16B16A16_FLOAT
//   26 = DXGI_FORMAT_R11G11B10_FLOAT
//   28 = DXGI_FORMAT_R8G8B8A8_UNORM
//   29 = DXGI_FORMAT_R8G8B8A8_UNORM_SRGB
//   35 = DXGI_FORMAT_R16G16_UNORM
//   80 = DXGI_FORMAT_BC4_UNORM
//   83 = DXGI_FORMAT_BC5_UNORM
//   98 = DXGI_FORMAT_BC7_UNORM
//   99 = DXGI_FORMAT_BC7_UNORM_SRGB
func dxgiToMetalPixelFormat(_ dxgiFormat: UInt32) throws -> MTLPixelFormat {
    switch dxgiFormat {
    case 10: return .rgba16Float
    case 26: return .rg11b10Float
    case 28: return .rgba8Unorm
    case 29: return .rgba8Unorm_srgb
    case 35: return .rg16Unorm
    case 80: return .bc4_rUnorm
    case 83: return .bc5_rgUnorm
    case 98: return .bc7_rgbaUnorm
    case 99: return .bc7_rgbaUnorm_srgb
    default:
        fputs("ERROR: Unsupported BTEX DXGI format code \(dxgiFormat).\n", stderr)
        throw PreviewError("Unsupported BTEX DXGI format code \(dxgiFormat).")
    }
}

func metalPixelFormatName(_ format: MTLPixelFormat) -> String {
    switch format {
    case .rgba16Float: return ".rgba16Float"
    case .rg11b10Float: return ".rg11b10Float"
    case .rgba8Unorm: return ".rgba8Unorm"
    case .rgba8Unorm_srgb: return ".rgba8Unorm_srgb"
    case .rg16Unorm: return ".rg16Unorm"
    case .bc4_rUnorm: return ".bc4_rUnorm"
    case .bc5_rgUnorm: return ".bc5_rgUnorm"
    case .bc7_rgbaUnorm: return ".bc7_rgbaUnorm"
    case .bc7_rgbaUnorm_srgb: return ".bc7_rgbaUnorm_srgb"
    default: return "MTLPixelFormat(\(format.rawValue))"
    }
}

/// A checked .bmesh in memory; `view` points into it, so keep this alive while using the view.
final class ParsedMesh: @unchecked Sendable {
    let view: BooBmeshView
    private let handle: OpaquePointer

    fileprivate init(fileURL: URL, label: String) throws {
        var view = BooBmeshView()
        var errBuf = [CChar](repeating: 0, count: 256)
        guard let handle = StartupTrace.span("mesh parse", { boo_bmesh_load(fileURL.path, &view, &errBuf, errBuf.count) }) else {
            throw PreviewError("Could not load mesh \(label): \(String(cString: errBuf))")
        }
        self.view = view
        self.handle = handle
    }

    deinit { boo_bmesh_free(handle) }
}

/// A checked .btex in memory; `view` points into it.
private final class ParsedTexture {
    let view: BooBtexView
    private let handle: OpaquePointer

    init(fileURL: URL, label: String) throws {
        var view = BooBtexView()
        var errBuf = [CChar](repeating: 0, count: 256)
        guard let handle = StartupTrace.span("texture parse", { boo_btex_load(fileURL.path, &view, &errBuf, errBuf.count) }) else {
            throw PreviewError("Could not load texture \(label): \(String(cString: errBuf))")
        }
        self.view = view
        self.handle = handle
    }

    deinit { boo_btex_free(handle) }
}

/// Immutable after `init`, so several files can load at once.
final class AssetCatalog: @unchecked Sendable {
    let resourcesURL: URL
    let device: MTLDevice
    let queue: MTLCommandQueue
    let manifest: AssetManifest
    private let entriesByPath: [String: AssetManifestEntry]

    init(resourcesURL: URL, device: MTLDevice, queue: MTLCommandQueue) throws {
        self.resourcesURL = resourcesURL
        self.device = device
        self.queue = queue

        let manifestURL = resourcesURL.appendingPathComponent("assets/manifest.json")
        guard FileManager.default.fileExists(atPath: manifestURL.path) else {
            throw PreviewError("Missing asset manifest at \(manifestURL.path).")
        }
        let data = try Data(contentsOf: manifestURL)
        self.manifest = try JSONDecoder().decode(AssetManifest.self, from: data)
        var byPath: [String: AssetManifestEntry] = [:]
        byPath.reserveCapacity(self.manifest.assets.count)
        for entry in self.manifest.assets {
            byPath[entry.path] = entry
        }
        self.entriesByPath = byPath
    }

    @discardableResult
    func verifySHA256(relativePath: String, fileURL: URL? = nil) throws -> (matched: Bool, byteCount: Int) {
        guard let entry = entriesByPath[relativePath] else {
            fputs("ERROR: Asset '\(relativePath)' is not listed in assets/manifest.json.\n", stderr)
            throw PreviewError("Asset '\(relativePath)' is not listed in assets/manifest.json.")
        }
        let targetURL = fileURL ?? resourcesURL.appendingPathComponent(relativePath)
        let data = try Data(contentsOf: targetURL, options: .mappedIfSafe)
        let digest = StartupTrace.span("asset read + SHA-256") { SHA256.hash(data: data) }
        let actualHex = digest.map { String(format: "%02x", $0) }.joined()
        let expectedHex = entry.sha256.lowercased()
        if actualHex != expectedHex {
            fputs("ERROR: SHA-256 mismatch for \(relativePath): expected \(expectedHex), got \(actualHex)\n", stderr)
            return (false, data.count)
        }
        return (true, data.count)
    }

    /// Hashes the file on another thread while `parse` reads it here. The parsed asset is handed out, and so uploaded,
    /// only after the hash has matched the manifest.
    private func verified<Asset>(_ kind: String, _ relativePath: String, parse: (URL) throws -> Asset) throws -> Asset {
        let fileURL = resourcesURL.appendingPathComponent(relativePath)
        let hash = Background { try self.verifySHA256(relativePath: relativePath, fileURL: fileURL).matched }
        let parsed = Result { try parse(fileURL) }
        guard try hash.value() else { throw PreviewError("SHA-256 mismatch for \(kind) \(relativePath).") }
        return try parsed.get()
    }

    /// Hash check and parse only, for callers that do not draw this mesh from its own GPU buffers.
    func parseMesh(relativePath: String) throws -> ParsedMesh {
        try verified("mesh", relativePath) { try ParsedMesh(fileURL: $0, label: relativePath) }
    }

    func loadMesh(relativePath: String) throws -> LoadedMesh {
        try uploadMesh(parseMesh(relativePath: relativePath), label: relativePath)
    }

    func loadTexture(relativePath: String, asCubeArray: Bool = false) throws -> LoadedTexture {
        let parsed = try verified("texture", relativePath) { try ParsedTexture(fileURL: $0, label: relativePath) }
        return try uploadTexture(parsed, label: relativePath, asCubeArray: asCubeArray)
    }

    func loadPhysicsBytes(relativePath: String) throws -> Data {
        let fileURL = resourcesURL.appendingPathComponent(relativePath)
        let (matched, _) = try verifySHA256(relativePath: relativePath, fileURL: fileURL)
        guard matched else {
            throw PreviewError("SHA-256 mismatch for baked physics \(relativePath).")
        }
        return try Data(contentsOf: fileURL)
    }

    fileprivate func uploadMesh(_ mesh: ParsedMesh, label: String) throws -> LoadedMesh {
        let view = mesh.view
        defer { withExtendedLifetime(mesh) {} }

        let vertexCount = Int(view.vertex_count)
        let vertexStride = Int(view.vertex_stride)
        let indexCount = Int(view.index_count)
        let vertexBytes = vertexCount * vertexStride
        let indexBytes = indexCount * MemoryLayout<UInt32>.stride

        guard let verticesPtr = view.vertices, let indicesPtr = view.indices,
              vertexBytes > 0, indexBytes > 0 else {
            throw PreviewError("Empty vertex or index payload in \(label).")
        }

        let uploadStart = DispatchTime.now().uptimeNanoseconds
        defer { StartupTrace.record("mesh upload", since: uploadStart) }
        guard let vertexStaging = device.makeBuffer(bytes: verticesPtr, length: vertexBytes, options: .storageModeShared),
              let indexStaging = device.makeBuffer(bytes: indicesPtr, length: indexBytes, options: .storageModeShared),
              let vertexPrivate = device.makeBuffer(length: vertexBytes, options: .storageModePrivate),
              let indexPrivate = device.makeBuffer(length: indexBytes, options: .storageModePrivate) else {
            throw PreviewError("Could not allocate Metal buffers for \(label).")
        }
        vertexPrivate.label = "\(label) vertices"
        indexPrivate.label = "\(label) indices"

        guard let command = queue.makeCommandBuffer(),
              let blit = command.makeBlitCommandEncoder() else {
            throw PreviewError("Could not create Metal blit encoder for \(label).")
        }
        blit.label = "Upload \(label)"
        blit.copy(from: vertexStaging, sourceOffset: 0, to: vertexPrivate, destinationOffset: 0, size: vertexBytes)
        blit.copy(from: indexStaging, sourceOffset: 0, to: indexPrivate, destinationOffset: 0, size: indexBytes)
        blit.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else {
            throw PreviewError("Mesh upload failed for \(label): \(String(describing: command.error))")
        }

        var submeshes: [LoadedSubmesh] = []
        if let rawSubs = view.submeshes, view.submesh_count > 0 {
            let buffer = UnsafeBufferPointer(start: rawSubs, count: Int(view.submesh_count))
            submeshes.reserveCapacity(buffer.count)
            for s in buffer {
                submeshes.append(LoadedSubmesh(
                    firstIndex: s.first_index,
                    indexCount: s.index_count,
                    material: s.material,
                    part: s.part,
                    firstVertex: s.first_vertex,
                    vertexCount: s.vertex_count
                ))
            }
        }

        let boundsMin = SIMD3<Float>(view.bounds.0, view.bounds.1, view.bounds.2)
        let boundsMax = SIMD3<Float>(view.bounds.3, view.bounds.4, view.bounds.5)
        return LoadedMesh(
            vertexBuffer: vertexPrivate,
            indexBuffer: indexPrivate,
            vertexCount: vertexCount,
            indexCount: indexCount,
            vertexStride: vertexStride,
            submeshes: submeshes,
            boundsMin: boundsMin,
            boundsMax: boundsMax
        )
    }

    fileprivate func uploadTexture(_ parsed: ParsedTexture, label: String, asCubeArray: Bool) throws -> LoadedTexture {
        let view = parsed.view
        defer { withExtendedLifetime(parsed) {} }

        let pixelFormat = try dxgiToMetalPixelFormat(view.dxgi_format)
        let width = Int(view.width)
        let height = Int(view.height)
        let arraySize = Int(view.array_size)
        let mipCount = Int(view.mip_count)
        let payloadBytes = Int(view.payload_size)

        guard let payloadPtr = view.payload, let mipsPtr = view.mips,
              payloadBytes > 0, Int(view.total_subresources) == arraySize * mipCount else {
            throw PreviewError("Invalid BTEX subresource table in \(label).")
        }

        let descriptor = MTLTextureDescriptor()
        if asCubeArray {
            guard width == height, arraySize >= 6, arraySize.isMultiple(of: 6) else {
                throw PreviewError("Invalid cube-array dimensions \(width)x\(height)x\(arraySize) for \(label).")
            }
            descriptor.textureType = .typeCubeArray
            descriptor.arrayLength = arraySize / 6
        } else if arraySize > 1 {
            descriptor.textureType = .type2DArray
            descriptor.arrayLength = arraySize
        } else {
            descriptor.textureType = .type2D
            descriptor.arrayLength = 1
        }
        descriptor.pixelFormat = pixelFormat
        descriptor.width = width
        descriptor.height = height
        descriptor.mipmapLevelCount = mipCount
        descriptor.storageMode = .private
        descriptor.usage = .shaderRead

        let uploadStart = DispatchTime.now().uptimeNanoseconds
        defer { StartupTrace.record("texture upload", since: uploadStart) }
        guard let staging = device.makeBuffer(bytes: payloadPtr, length: payloadBytes, options: .storageModeShared),
              let texture = device.makeTexture(descriptor: descriptor) else {
            throw PreviewError("Could not allocate Metal texture for \(label).")
        }
        texture.label = label

        guard let command = queue.makeCommandBuffer(),
              let blit = command.makeBlitCommandEncoder() else {
            throw PreviewError("Could not create Metal blit encoder for \(label).")
        }
        blit.label = "Upload \(label)"

        let subs = UnsafeBufferPointer(start: mipsPtr, count: arraySize * mipCount)
        for slice in 0..<arraySize {
            for level in 0..<mipCount {
                let sub = subs[slice * mipCount + level]
                blit.copy(
                    from: staging,
                    sourceOffset: Int(sub.byte_offset),
                    sourceBytesPerRow: Int(sub.row_pitch),
                    sourceBytesPerImage: Int(sub.byte_size),
                    sourceSize: MTLSize(width: Int(sub.width), height: Int(sub.height), depth: 1),
                    to: texture,
                    destinationSlice: slice,
                    destinationLevel: level,
                    destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0)
                )
            }
        }
        blit.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else {
            throw PreviewError("Texture upload failed for \(label): \(String(describing: command.error))")
        }

        return LoadedTexture(
            texture: texture,
            dxgiFormat: view.dxgi_format,
            pixelFormat: pixelFormat,
            width: width,
            height: height,
            arraySize: arraySize,
            mipCount: mipCount
        )
    }
}

func runAssetsReport(resourcesURL: URL) throws {
    guard let device = MTLCreateSystemDefaultDevice(),
          let queue = device.makeCommandQueue() else {
        throw PreviewError("A Metal device is required to verify GPU assets.")
    }
    let catalog = try AssetCatalog(resourcesURL: resourcesURL, device: device, queue: queue)
    let fm = FileManager.default
    // When running from platform/mac-taipei/.build/Taipei Preview.app/Contents/Resources,
    // 6 levels up is the repo root (used to hash-check unbundled shader/source manifest entries).
    let repoRootURL = resourcesURL
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    var okCount = 0
    var failedCount = 0

    for entry in catalog.manifest.assets {
        let bundledURL = resourcesURL.appendingPathComponent(entry.path)
        switch entry.kind {
        case "mesh":
            guard fm.fileExists(atPath: bundledURL.path) else {
                fputs("ERROR: Missing bundled mesh \(entry.path)\n", stderr)
                print("\(entry.id) | \(entry.kind) | \(entry.path) | missing | MISSING")
                failedCount += 1
                continue
            }
            let (hashOK, _) = try catalog.verifySHA256(relativePath: entry.path, fileURL: bundledURL)
            do {
                let mesh = try catalog.uploadMesh(ParsedMesh(fileURL: bundledURL, label: entry.path), label: entry.path)
                let status = hashOK ? "OK" : "HASH-MISMATCH"
                print("\(entry.id) | \(entry.kind) | \(entry.path) | \(mesh.vertexCount) vertices + \(mesh.indexCount) indices | \(status)")
                if hashOK { okCount += 1 } else { failedCount += 1 }
            } catch {
                fputs("ERROR: \(error)\n", stderr)
                print("\(entry.id) | \(entry.kind) | \(entry.path) | load-failed | \(hashOK ? "LOAD-FAILED" : "HASH-MISMATCH")")
                failedCount += 1
            }

        case "texture":
            guard fm.fileExists(atPath: bundledURL.path) else {
                fputs("ERROR: Missing bundled texture \(entry.path)\n", stderr)
                print("\(entry.id) | \(entry.kind) | \(entry.path) | missing | MISSING")
                failedCount += 1
                continue
            }
            let (hashOK, _) = try catalog.verifySHA256(relativePath: entry.path, fileURL: bundledURL)
            do {
                let asCubeArray = (entry.id == "tex_local_probes")
                let tex = try catalog.uploadTexture(ParsedTexture(fileURL: bundledURL, label: entry.path), label: entry.path, asCubeArray: asCubeArray)
                let status = hashOK ? "OK" : "HASH-MISMATCH"
                let detail = "\(tex.width)x\(tex.height), \(tex.mipCount) mips, \(metalPixelFormatName(tex.pixelFormat))"
                print("\(entry.id) | \(entry.kind) | \(entry.path) | \(detail) | \(status)")
                if hashOK { okCount += 1 } else { failedCount += 1 }
            } catch {
                fputs("ERROR: \(error)\n", stderr)
                print("\(entry.id) | \(entry.kind) | \(entry.path) | load-failed | \(hashOK ? "LOAD-FAILED" : "HASH-MISMATCH")")
                failedCount += 1
            }

        case "baked_physics":
            guard fm.fileExists(atPath: bundledURL.path) else {
                fputs("ERROR: Missing bundled physics track \(entry.path)\n", stderr)
                print("\(entry.id) | \(entry.kind) | \(entry.path) | missing | MISSING")
                failedCount += 1
                continue
            }
            let (hashOK, byteCount) = try catalog.verifySHA256(relativePath: entry.path, fileURL: bundledURL)
            let status = hashOK ? "OK" : "HASH-MISMATCH"
            print("\(entry.id) | \(entry.kind) | \(entry.path) | \(byteCount) bytes | \(status)")
            if hashOK { okCount += 1 } else { failedCount += 1 }

        case "audio":
            // Audio tracks are intentionally excluded from the Mac bundle (procedural score is used).
            continue

        default:
            let candidateURL: URL?
            if fm.fileExists(atPath: bundledURL.path) {
                candidateURL = bundledURL
            } else {
                let repoFileURL = repoRootURL.appendingPathComponent(entry.path)
                candidateURL = fm.fileExists(atPath: repoFileURL.path) ? repoFileURL : nil
            }
            if let candidateURL {
                let (hashOK, _) = try catalog.verifySHA256(relativePath: entry.path, fileURL: candidateURL)
                if hashOK {
                    okCount += 1
                } else {
                    print("\(entry.id) | \(entry.kind) | \(entry.path) | sha256 | HASH-MISMATCH")
                    failedCount += 1
                }
            }
        }
    }

    print("ASSETS: \(okCount) OK, \(failedCount) FAILED")
    if failedCount > 0 {
        exit(1)
    }
}
