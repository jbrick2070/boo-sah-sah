import Foundation
import Metal
import simd

/// Blocking gate only. Compare the captured pre-merge HDR, raw ray guides
/// and final visible geometry against the merged frame, before fog/particles.
func verifyDenoiseGuides(_ frame: FilmMeshRenderer.GateCapture, scene: BooFilmSceneConstants,
                         buffers: [MTLBuffer]) throws {
    let w = frame.width, h = frame.height, count = w * h
    let strides = [8, 8, 8, 8, 16, 4, 1, 2, 1]
    guard w > 2, h > 2, w == Int(scene.width), h == Int(scene.height),
          frame.hdr.count == count * 4, frame.distance.count == count, buffers.count == strides.count,
          zip(buffers, strides).allSatisfy({ $0.storageMode == .shared && $0.length >= count * $1 }) else {
        throw PreviewError("Denoiser guide readback dimensions or storage")
    }
    typealias RGBA = SIMD4<UInt16>
    let original = buffers[0].contents().assumingMemoryBound(to: RGBA.self)
    let normals = buffers[1].contents().assumingMemoryBound(to: RGBA.self)
    let diffuse = buffers[2].contents().assumingMemoryBound(to: RGBA.self)
    let specular = buffers[3].contents().assumingMemoryBound(to: RGBA.self)
    let packed = buffers[4].contents().assumingMemoryBound(to: SIMD4<UInt32>.self)
    let depth = buffers[5].contents().assumingMemoryBound(to: Float.self)
    let materials = buffers[6].contents().assumingMemoryBound(to: UInt8.self)
    let roughness = buffers[7].contents().assumingMemoryBound(to: UInt16.self)
    let ignore = buffers[8].contents().assumingMemoryBound(to: UInt8.self)
    let one = Float16(1).bitPattern
    func half(_ bits: UInt16) -> Float { Float(Float16(bitPattern: bits)) }
    func rgb(_ bits: RGBA) -> SIMD3<Float> { SIMD3(half(bits.x), half(bits.y), half(bits.z)) }
    func reflectance(_ value: RGBA) -> Bool {
        value.w == one && (0...1).contains(half(value.x)) &&
            (0...1).contains(half(value.y)) && (0...1).contains(half(value.z))
    }
    func luminance(_ value: RGBA) throws -> Float {
        let y = dot(rgb(value), SIMD3(0.2126, 0.7152, 0.0722))
        guard y.isFinite, half(value.w).isFinite else { throw PreviewError("Nonfinite denoiser HDR") }
        return max(0, y) / (1 + max(0, y))
    }
    func distance(_ i: Int) -> Float { Float(bitPattern: frame.distance[i]) }
    let tanY = tan(Double(scene.fov) / 2), tanX = tanY * Double(scene.aspect)
    var luma = [SIMD2<Float>](repeating: .zero, count: count)
    var eligible = 0, changed = 0, absent = 0, invalid = 0, stale = 0, excluded = 0
    var panes = 0, cutouts = 0, sky = 0, visibilityErrors = 0
    var maxDepthError = 0.0, maxRelativeZ = 0.0
    for i in 0..<count {
        let j = i * 4, before = original[i]
        let after = RGBA(frame.hdr[j], frame.hdr[j + 1], frame.hdr[j + 2], frame.hdr[j + 3])
        let masked = ignore[i] == 255
        guard masked || ignore[i] == 0, before.w == after.w, !masked || before == after else {
            throw PreviewError("Denoiser mask, alpha or exact bypass failed at pixel \(i)")
        }
        luma[i] = try SIMD2(luminance(before), luminance(after))
        let id = materials[i] & 127, candidate = materials[i] & 128 != 0
        let glass = id == 3 || id == 4 || id == 18 || id == 35 || id == 40
        let cutout = id == 29 || id == 36
        let protected = glass || cutout || id == 127 || id == 34 || id == 12 ||
            id == 21 || id == 17 || (id == 9 && scene.act == 2)
        guard id <= 41 || id == 127, !protected || !candidate,
              (0...1).contains(depth[i]), distance(i).isFinite, distance(i) > 0 else {
            throw PreviewError("Denoiser visible material \(id) or depth invalid at pixel \(i)")
        }
        if glass { panes += 1 }
        if cutout { cutouts += 1 }
        if id == 127 { sky += 1 }

        let m = packed[i], n = normals[i], normal = rgb(n)
        let z = Double(Float(bitPattern: m.w)), missing = z == 600000
        let valid = !missing && m.x == 0 && m.y == 0 && m.z == 0 && z.isFinite && z > 0 &&
            (0.98...1.02).contains(dot(normal, normal)) && (0...1).contains(half(n.w)) &&
            reflectance(diffuse[i]) && reflectance(specular[i])
        guard roughness[i] == (valid ? n.w : one) else {
            throw PreviewError("Denoiser roughness mismatch at pixel \(i)")
        }
        guard valid && candidate && z < 480 else {
            guard masked else { throw PreviewError("Denoiser used an excluded guide at pixel \(i), material \(id)") }
            if missing { absent += 1 } else if !valid { invalid += 1 } else { excluded += 1 }
            continue
        }

        // Reproject ray view Z to the final depth attachment in Double.
        // Allow a few Float ulps at the GPU classification boundary.
        let error = abs(Double(depth[i]) - (1 - 0.1 / z) / (1 - 0.1 / 3200))
        let tolerance = max(2e-6, 0.0005 / z)
        guard masked ? error >= tolerance - 3e-7 : error <= tolerance + 3e-7 else {
            throw PreviewError("Denoiser rejected/accepted wrong depth at pixel \(i), error \(error)")
        }
        if masked { stale += 1; continue }
        eligible += 1
        if before != after { changed += 1 }
        maxDepthError = max(maxDepthError, error)

        // Independent final-visible check. Reconstruct axial Z from the
        // actual scene distance, never the optical focus or denoiser guide.
        let x = (2 * (Double(i % w) + 0.5) / Double(w) - 1 - Double(scene.jitter.0)) * tanX
        let y = (1 - 2 * (Double(i / w) + 0.5) / Double(h) - Double(scene.jitter.1)) * tanY
        let visibleZ = Double(distance(i)) / sqrt(1 + x*x + y*y)
        let relative = abs(visibleZ - z) / visibleZ
        if relative > 0.005 { visibilityErrors += 1 }
        maxRelativeZ = max(maxRelativeZ, relative)
    }

    // Report high-frequency energy separately at depth discontinuities.
    // A smaller response can indicate lost detail as well as reduced noise.
    var interior = SIMD2<Double>.zero, edges = SIMD2<Double>.zero
    var interiorCount = 0, edgeCount = 0, edgeDelta = 0.0
    for y in 1..<(h - 1) {
        for x in 1..<(w - 1) {
            let i = y * w + x
            if ignore[i] != 0 { continue }
            let d = distance(i)
            let discontinuity = max(abs(d - distance(i - 1)), abs(d - distance(i + 1)),
                                    abs(d - distance(i - w)), abs(d - distance(i + w)))
            let mean = (luma[i - 1] + luma[i + 1] + luma[i - w] + luma[i + w]) * 0.25
            let energy = SIMD2<Double>(abs(luma[i] - mean))
            if discontinuity > 0.05 * d {
                edges += energy
                edgeCount += 1
                edgeDelta += Double(abs(luma[i].x - luma[i].y))
            } else {
                interior += energy
                interiorCount += 1
            }
        }
    }
    interior /= Double(max(1, interiorCount))
    edges /= Double(max(1, edgeCount))
    print("Guide CPU | changed \(changed)/\(eligible) | absent \(absent), invalid \(invalid), stale \(stale), excluded \(excluded) | exact bypass \(count - eligible) incl glass \(panes), cutout \(cutouts), sky \(sky)")
    print(String(format: "Guide CPU | Z max %.8f, relative max %.6f, >0.5%% %d | luma high-pass interior %.6f→%.6f, silhouette %d %.6f→%.6f, mean |ΔY| %.6f",
                 maxDepthError, maxRelativeZ, visibilityErrors, interior.x, interior.y,
                 edgeCount, edges.x, edges.y, edgeDelta / Double(max(1, edgeCount))))
    guard changed > 0, invalid <= max(4, (count - absent) / 100), visibilityErrors <= max(4, eligible / 1000) else {
        throw PreviewError("Denoiser guide coverage, final visible depth or changed pixels failed")
    }
}
