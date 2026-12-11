import CryptoKit
import Foundation
import simd

enum BakedTrackAsset: String, CaseIterable {
    case parcelWinch = "parcel_winch"
    case irisMechanism = "iris_mechanism"
    case taipeiDamper = "taipei_damper"
    case canopyCloth = "canopy_cloth"
    case windBanner = "wind_banner"

    var relativePath: String {
        "assets/physics/\(rawValue).bphys"
    }

    var isGrid: Bool {
        switch self {
        case .canopyCloth, .windBanner:
            return true
        case .parcelWinch, .irisMechanism, .taipeiDamper:
            return false
        }
    }
}

struct BakedRigidTrackMetadata {
    let name: String
    let firstTime: Float
    let lastTime: Float
    let keyRate: Float
    let keyCount: Int
}

struct BakedGridTrackMetadata {
    let name: String
    let firstTime: Float
    let lastTime: Float
    let keyRate: Float
    let offsetScale: Float
    let nodeCount: Int
    let keyCount: Int
}

enum BakedEvaluatedSample {
    case transforms([float4x4])
    case grid([SIMD3<Float>])
}

/// Evaluated baked-physics transforms and cloth grid vertex positions at a film time,
/// ready for the Metal scene renderer.
struct BakedPhysicsFrame {
    let filmSeconds: Float
    let wrappedFilmSeconds: Float
    let parcelCaseTransform: float4x4
    let parcelLineTransform: float4x4
    let irisVaneLocalTransforms: [float4x4]
    let irisVaneWorldTransforms: [float4x4]
    let taipeiDamperLocalTransform: float4x4
    let taipeiDamperWorldTransform: float4x4
    let canopyClothVertices: [SIMD3<Float>]
    let canopyClothActive: Bool
    let windBannerVertices: [SIMD3<Float>]
    let windBannerActive: Bool
}

extension float4x4 {
    /// Builds a Metal/SIMD column-major float4x4 from a D3D12/boo row-major 3x4 affine matrix.
    static func fromAffineRows(_ rows: UnsafePointer<Float>) -> float4x4 {
        let clean: (Float) -> Float = { $0 == 0.0 ? 0.0 : $0 }
        return float4x4(
            SIMD4<Float>(clean(rows[0]), clean(rows[4]), clean(rows[8]),  0.0),
            SIMD4<Float>(clean(rows[1]), clean(rows[5]), clean(rows[9]),  0.0),
            SIMD4<Float>(clean(rows[2]), clean(rows[6]), clean(rows[10]), 0.0),
            SIMD4<Float>(clean(rows[3]), clean(rows[7]), clean(rows[11]), 1.0)
        )
    }

    /// Extracts the 12 row-major affine floats matching InstanceData.world[12] / DrawConstants.rows[12].
    var affineRows12: [Float] {
        [
            self[0][0], self[1][0], self[2][0], self[3][0],
            self[0][1], self[1][1], self[2][1], self[3][1],
            self[0][2], self[1][2], self[2][2], self[3][2]
        ]
    }
}

final class LoadedBakedTrackFile {
    let asset: BakedTrackAsset
    let rigidTracks: [BakedRigidTrackMetadata]
    let gridTracks: [BakedGridTrackMetadata]
    fileprivate let handle: OpaquePointer

    init(asset: BakedTrackAsset, fileURL: URL) throws {
        var errBuf = [CChar](repeating: 0, count: 256)
        guard let rawHandle = boo_bphys_load(fileURL.path, &errBuf, errBuf.count) else {
            let reason = String(cString: errBuf)
            throw PreviewError("Could not load baked physics \(asset.relativePath): \(reason)")
        }
        self.asset = asset
        self.handle = rawHandle

        let rigidCount = boo_bphys_track_count(rawHandle)
        var rigids: [BakedRigidTrackMetadata] = []
        rigids.reserveCapacity(Int(rigidCount))
        for i in 0..<rigidCount {
            var info = BooBakedTrackInfo()
            if boo_bphys_track_info(rawHandle, i, &info) {
                rigids.append(BakedRigidTrackMetadata(
                    name: info.name.map { String(cString: $0) } ?? "",
                    firstTime: info.first_time,
                    lastTime: info.last_time,
                    keyRate: info.key_rate,
                    keyCount: Int(info.key_count)
                ))
            }
        }
        self.rigidTracks = rigids

        let gridCount = boo_bphys_grid_count(rawHandle)
        var grids: [BakedGridTrackMetadata] = []
        grids.reserveCapacity(Int(gridCount))
        for i in 0..<gridCount {
            var info = BooBakedGridInfo()
            if boo_bphys_grid_info(rawHandle, i, &info) {
                grids.append(BakedGridTrackMetadata(
                    name: info.name.map { String(cString: $0) } ?? "",
                    firstTime: info.first_time,
                    lastTime: info.last_time,
                    keyRate: info.key_rate,
                    offsetScale: info.offset_scale,
                    nodeCount: Int(info.node_count),
                    keyCount: Int(info.key_count)
                ))
            }
        }
        self.gridTracks = grids
    }

    deinit {
        boo_bphys_free(handle)
    }
}

final class BakedPhysicsEvaluator {
    let resourcesURL: URL
    private let sha256ByPath: [String: String]
    private var loaded: [BakedTrackAsset: LoadedBakedTrackFile] = [:]

    init(resourcesURL: URL) throws {
        self.resourcesURL = resourcesURL
        let manifestURL = resourcesURL.appendingPathComponent("assets/manifest.json")
        guard FileManager.default.fileExists(atPath: manifestURL.path) else {
            throw PreviewError("Missing asset manifest at \(manifestURL.path).")
        }
        let data = try Data(contentsOf: manifestURL)
        let manifest = try JSONDecoder().decode(AssetManifest.self, from: data)
        var hashes: [String: String] = [:]
        for entry in manifest.assets where entry.kind == "baked_physics" {
            hashes[entry.path] = entry.sha256.lowercased()
        }
        self.sha256ByPath = hashes
    }

    convenience init(catalog: AssetCatalog) throws {
        try self.init(resourcesURL: catalog.resourcesURL)
    }

    func preloadAll() throws {
        for asset in BakedTrackAsset.allCases {
            _ = try trackFile(for: asset)
        }
    }

    @discardableResult
    func trackFile(for asset: BakedTrackAsset) throws -> LoadedBakedTrackFile {
        if let existing = loaded[asset] {
            return existing
        }
        let relativePath = asset.relativePath
        guard let expectedHex = sha256ByPath[relativePath] else {
            throw PreviewError("Baked physics track '\(relativePath)' is missing from assets/manifest.json.")
        }
        let fileURL = resourcesURL.appendingPathComponent(relativePath)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw PreviewError("Missing bundled baked physics file at \(fileURL.path).")
        }
        let bytes = try Data(contentsOf: fileURL, options: .mappedIfSafe)
        let actualHex = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        guard actualHex == expectedHex else {
            throw PreviewError("SHA-256 mismatch for \(relativePath): expected \(expectedHex), got \(actualHex)")
        }
        let file = try LoadedBakedTrackFile(asset: asset, fileURL: fileURL)
        loaded[asset] = file
        return file
    }

    func evaluateParcelWinch(filmSeconds: Float, motionScale: Float = 1.0) throws -> (caseTransform: float4x4, lineTransform: float4x4) {
        let file = try trackFile(for: .parcelWinch)
        var caseRows = [Float](repeating: 0, count: 12)
        var lineRows = [Float](repeating: 0, count: 12)
        let ok = caseRows.withUnsafeMutableBufferPointer { caseBuf in
            lineRows.withUnsafeMutableBufferPointer { lineBuf in
                boo_bphys_eval_parcel_winch(file.handle, filmSeconds, motionScale, caseBuf.baseAddress, lineBuf.baseAddress)
            }
        }
        guard ok else {
            throw PreviewError("Failed to evaluate parcel_winch at \(filmSeconds)s.")
        }
        let caseMat = caseRows.withUnsafeBufferPointer { float4x4.fromAffineRows($0.baseAddress!) }
        let lineMat = lineRows.withUnsafeBufferPointer { float4x4.fromAffineRows($0.baseAddress!) }
        return (caseMat, lineMat)
    }

    func evaluateIrisVaneLocalTransforms(opening: Float) throws -> [float4x4] {
        let file = try trackFile(for: .irisMechanism)
        var rows = [Float](repeating: 0, count: 48)
        let ok = rows.withUnsafeMutableBufferPointer { buf in
            boo_bphys_eval_iris_mechanism(file.handle, opening, buf.baseAddress)
        }
        guard ok else {
            throw PreviewError("Failed to evaluate iris_mechanism at opening \(opening).")
        }
        return rows.withUnsafeBufferPointer { buf in
            let base = buf.baseAddress!
            return (0..<4).map { k in float4x4.fromAffineRows(base.advanced(by: k * 12)) }
        }
    }

    func evaluateIrisVaneWorldTransforms(filmSeconds: Float, moodIrisAngle: Float) throws -> [float4x4] {
        let file = try trackFile(for: .irisMechanism)
        var rows = [Float](repeating: 0, count: 48)
        let ok = rows.withUnsafeMutableBufferPointer { buf in
            boo_bphys_eval_iris_world(file.handle, filmSeconds, moodIrisAngle, buf.baseAddress)
        }
        guard ok else {
            throw PreviewError("Failed to evaluate iris_mechanism world transforms at \(filmSeconds)s.")
        }
        return rows.withUnsafeBufferPointer { buf in
            let base = buf.baseAddress!
            return (0..<4).map { k in float4x4.fromAffineRows(base.advanced(by: k * 12)) }
        }
    }

    func evaluateTaipeiDamper(filmSeconds: Float, motionScale: Float = 1.0) throws -> (localTransform: float4x4, worldTransform: float4x4) {
        let file = try trackFile(for: .taipeiDamper)
        var localRows = [Float](repeating: 0, count: 12)
        var worldRows = [Float](repeating: 0, count: 12)
        let ok = localRows.withUnsafeMutableBufferPointer { localBuf in
            worldRows.withUnsafeMutableBufferPointer { worldBuf in
                boo_bphys_eval_taipei_damper(file.handle, filmSeconds, motionScale, localBuf.baseAddress, worldBuf.baseAddress)
            }
        }
        guard ok else {
            throw PreviewError("Failed to evaluate taipei_damper at \(filmSeconds)s.")
        }
        let localMat = localRows.withUnsafeBufferPointer { float4x4.fromAffineRows($0.baseAddress!) }
        let worldMat = worldRows.withUnsafeBufferPointer { float4x4.fromAffineRows($0.baseAddress!) }
        return (localMat, worldMat)
    }

    func evaluateCanopyCloth(filmSeconds: Float,
                             motionScale: Float = 1.0,
                             tensorSolo: Bool = false) throws -> (vertices: [SIMD3<Float>], active: Bool) {
        let file = try trackFile(for: .canopyCloth)
        let nodeCount = Int(boo_bphys_canopy_node_count())
        var rawXYZ = [Float](repeating: 0, count: nodeCount * 3)
        var isActive = false
        let ok = rawXYZ.withUnsafeMutableBufferPointer { buf in
            boo_bphys_eval_canopy_cloth(file.handle,
                                        filmSeconds,
                                        motionScale,
                                        tensorSolo,
                                        buf.baseAddress,
                                        UInt32(buf.count),
                                        &isActive)
        }
        guard ok else {
            throw PreviewError("Failed to evaluate canopy_cloth at \(filmSeconds)s.")
        }
        var vertices: [SIMD3<Float>] = []
        vertices.reserveCapacity(nodeCount)
        for i in 0..<nodeCount {
            let base = i * 3
            vertices.append(SIMD3<Float>(rawXYZ[base], rawXYZ[base + 1], rawXYZ[base + 2]))
        }
        return (vertices, isActive)
    }

    func evaluateWindBanner(filmSeconds: Float,
                            motionScale: Float = 1.0) throws -> (vertices: [SIMD3<Float>], active: Bool) {
        let file = try trackFile(for: .windBanner)
        let nodeCount = Int(boo_bphys_banner_node_count())
        var rawXYZ = [Float](repeating: 0, count: nodeCount * 3)
        var isActive = false
        let ok = rawXYZ.withUnsafeMutableBufferPointer { buf in
            boo_bphys_eval_wind_banner(file.handle,
                                       filmSeconds,
                                       motionScale,
                                       buf.baseAddress,
                                       UInt32(buf.count),
                                       &isActive)
        }
        guard ok else {
            throw PreviewError("Failed to evaluate wind_banner at \(filmSeconds)s.")
        }
        var vertices: [SIMD3<Float>] = []
        vertices.reserveCapacity(nodeCount)
        for i in 0..<nodeCount {
            let base = i * 3
            vertices.append(SIMD3<Float>(rawXYZ[base], rawXYZ[base + 1], rawXYZ[base + 2]))
        }
        return (vertices, isActive)
    }

    func evaluateFrame(filmSeconds: Float,
                       moodIrisAngle: Float = 0.5,
                       motionScale: Float = 1.0,
                       tensorSolo: Bool = false) throws -> BakedPhysicsFrame {
        let wrapped = boo_bphys_wrap_film_time(filmSeconds)
        let winch = try evaluateParcelWinch(filmSeconds: filmSeconds, motionScale: motionScale)
        let irisLocal = try evaluateIrisVaneLocalTransforms(opening: moodIrisAngle)
        let irisWorld = try evaluateIrisVaneWorldTransforms(filmSeconds: filmSeconds, moodIrisAngle: moodIrisAngle)
        let damper = try evaluateTaipeiDamper(filmSeconds: filmSeconds, motionScale: motionScale)
        let canopy = try evaluateCanopyCloth(filmSeconds: filmSeconds, motionScale: motionScale, tensorSolo: tensorSolo)
        let banner = try evaluateWindBanner(filmSeconds: filmSeconds, motionScale: motionScale)
        return BakedPhysicsFrame(
            filmSeconds: filmSeconds,
            wrappedFilmSeconds: wrapped,
            parcelCaseTransform: winch.caseTransform,
            parcelLineTransform: winch.lineTransform,
            irisVaneLocalTransforms: irisLocal,
            irisVaneWorldTransforms: irisWorld,
            taipeiDamperLocalTransform: damper.localTransform,
            taipeiDamperWorldTransform: damper.worldTransform,
            canopyClothVertices: canopy.vertices,
            canopyClothActive: canopy.active,
            windBannerVertices: banner.vertices,
            windBannerActive: banner.active
        )
    }

    func evaluate(trackName rawName: String, seconds: Float) throws -> BakedEvaluatedSample {
        let key = normalizeBakedTrackName(rawName)
        switch key {
        case "parcel_winch", "parcel_case":
            let winch = try evaluateParcelWinch(filmSeconds: seconds, motionScale: 1.0)
            return .transforms([winch.caseTransform])

        case "iris_mechanism":
            let vanes = try evaluateIrisVaneLocalTransforms(opening: seconds)
            return .transforms(vanes)

        case "iris_vane_0", "iris_vane_1", "iris_vane_2", "iris_vane_3":
            let vaneIndex = Int(String(key.last!))!
            let vanes = try evaluateIrisVaneLocalTransforms(opening: seconds)
            return .transforms([vanes[vaneIndex]])

        case "taipei_damper":
            let damper = try evaluateTaipeiDamper(filmSeconds: seconds, motionScale: 1.0)
            return .transforms([damper.localTransform])

        case "canopy_cloth", "canopy_velvet", "canopy_sanctuary":
            let canopy = try evaluateCanopyCloth(filmSeconds: seconds, motionScale: 1.0, tensorSolo: false)
            return .grid(canopy.vertices)

        case "wind_banner", "banner_wind":
            let banner = try evaluateWindBanner(filmSeconds: seconds, motionScale: 1.0)
            return .grid(banner.vertices)

        case "banner_calm":
            let banner = try evaluateWindBanner(filmSeconds: seconds, motionScale: 0.45)
            return .grid(banner.vertices)

        default:
            let valid = BakedTrackAsset.allCases.map(\.rawValue).joined(separator: ", ")
            throw PreviewError("Unknown baked physics track '\(rawName)'. Expected one of: \(valid)")
        }
    }
}

private func normalizeBakedTrackName(_ raw: String) -> String {
    var name = (raw as NSString).lastPathComponent
    if name.hasSuffix(".bphys") {
        name.removeLast(".bphys".count)
    }
    return name
}

private func formatFloat9g(_ value: Float) -> String {
    let clean: Float = (value == 0.0) ? 0.0 : value
    return String(format: "%.9g", Double(clean))
}

private func fnv1a64FloatBits(_ vertices: [SIMD3<Float>]) -> UInt64 {
    var hash: UInt64 = 0xcbf29ce484222325
    let prime: UInt64 = 0x00000100000001b3
    @inline(__always)
    func feed(_ component: Float) {
        let clean: Float = (component == 0.0) ? 0.0 : component
        let bits = clean.bitPattern
        for shift in stride(from: 0, to: 32, by: 8) {
            let byte = UInt8((bits >> shift) & 0xff)
            hash ^= UInt64(byte)
            hash = hash &* prime
        }
    }
    for v in vertices {
        feed(v.x)
        feed(v.y)
        feed(v.z)
    }
    return hash
}

func runBakedPhysicsDump(resourcesURL: URL, track: String, seconds: Float) throws {
    let evaluator = try BakedPhysicsEvaluator(resourcesURL: resourcesURL)
    let sample = try evaluator.evaluate(trackName: track, seconds: seconds)
    switch sample {
    case .transforms(let matrices):
        for m in matrices {
            for row in 0..<4 {
                for col in 0..<4 {
                    print(formatFloat9g(m[col][row]))
                }
            }
        }

    case .grid(let vertices):
        print(vertices.count)
        let headCount = min(8, vertices.count)
        for i in 0..<headCount {
            let v = vertices[i]
            print("\(formatFloat9g(v.x)) \(formatFloat9g(v.y)) \(formatFloat9g(v.z))")
        }
        let tailStart = vertices.count > 8 ? (vertices.count - 8) : 0
        for i in tailStart..<vertices.count {
            let v = vertices[i]
            print("\(formatFloat9g(v.x)) \(formatFloat9g(v.y)) \(formatFloat9g(v.z))")
        }
        let digest = fnv1a64FloatBits(vertices)
        print(String(format: "0x%016llx", digest))
    }
}
