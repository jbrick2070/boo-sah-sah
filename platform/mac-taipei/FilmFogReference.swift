import Foundation
import simd

/// Double-precision checks of CSIntegrate and CSComposite in froxel_fog.hlsl.
/// Start each check at its actual half-float input so errors in the two passes
/// can be distinguished. The HDR source is from the same draw, before particles.
func verifyFogVolume(_ frame: FilmMeshRenderer.GateCapture, constants: FilmFogConstants,
                     data: (hdr: [UInt16], integrated: [UInt16], filtered: [UInt16])) throws {
    let w = 96, h = 54, d = 48
    let width = frame.width, height = frame.height
    let near = Double(constants.upNear.w), far = Double(constants.forwardFar.w)
    guard width > 0, height > 0, width == Int(constants.flags.z), height == Int(constants.flags.w),
          near > 0, far > near, frame.distance.count == width * height,
          data.hdr.count == width * height * 4, frame.hdr.count == data.hdr.count,
          data.filtered.count == w * h * d * 4, data.integrated.count == data.filtered.count else {
        throw PreviewError("Fog reference dimensions or depth range")
    }
    typealias V = SIMD4<Double>
    func rgba(_ words: [UInt16], _ i: Int) -> V {
        V(Double(Float16(bitPattern: words[i])), Double(Float16(bitPattern: words[i + 1])),
          Double(Float16(bitPattern: words[i + 2])), Double(Float16(bitPattern: words[i + 3])))
    }
    func xyz(_ vector: SIMD4<Float>) -> SIMD3<Double> {
        SIMD3(Double(vector.x), Double(vector.y), Double(vector.z))
    }
    let forward = xyz(constants.forwardFar)
    let right = xyz(constants.rightAspect) * Double(constants.rightAspect.w)
    let up = xyz(constants.upNear)
    func cosine(_ u: Double, _ v: Double) -> Double {
        let offset = right * (2 * u - 1) + up * (1 - 2 * v)
        let ray = forward + offset * Double(constants.eyeFov.w)
        return max(0.1, dot(ray, forward) / sqrt(dot(ray, ray)))
    }
    func scaled(_ actual: Double, _ expected: Double) -> Double {
        guard expected.isFinite, actual.isFinite else { return .infinity }
        return abs(actual - expected) / max(1, abs(expected))
    }

    // Integrate every column without rounding the running result at slice boundaries.
    let depths = (0...d).map { near * pow(far / near, Double($0) / Double(d)) }
    var integration = 0.0, minTransmission = 1.0
    for y in 0..<h {
        for x in 0..<w {
            let cosView = cosine((Double(x) + 0.5) / Double(w), (Double(y) + 0.5) / Double(h))
            var acc = V(0, 0, 0, 1), previous = 1.0
            for z in 0..<d {
                let i = ((z * h + y) * w + x) * 4
                let medium = rgba(data.filtered, i), actual = rgba(data.integrated, i)
                for c in 0..<4 {
                    guard medium[c].isFinite, medium[c] >= 0, actual[c].isFinite, actual[c] >= 0 else {
                        throw PreviewError("Invalid fog volume at (\(x),\(y),\(z)), channel \(c)")
                    }
                }
                guard actual.w <= previous else { throw PreviewError("Fog transmission increased at (\(x),\(y),\(z))") }
                previous = actual.w
                let length = (depths[z + 1] - depths[z]) / cosView
                let tau = medium.w * length
                let weight = acc.w * (medium.w < 1e-6 ? length : -expm1(-tau) / medium.w)
                for c in 0..<3 { acc[c] += medium[c] * weight }
                acc.w *= exp(-tau)
                for c in 0..<4 { integration = max(integration, scaled(actual[c], acc[c])) }
            }
            minTransmission = min(minTransmission, previous)
        }
    }
    guard minTransmission < 0.99 else { throw PreviewError("No measurable fog extinction") }

    // Convert normalized texture coordinates to texel centres. The integrated
    // voxel at index z holds transmission through the end of slice z + 1.
    func axis(_ position: Double, _ count: Int) -> (Int, Int, Double) {
        let t = min(Double(count - 1), max(0, position))
        let base = Int(t)
        return (base, min(count - 1, base + 1), t - Double(base))
    }
    func sample(_ u: Double, _ v: Double, _ slice: Double) -> V {
        let (x0, x1, tx) = axis(u * Double(w) - 0.5, w)
        let (y0, y1, ty) = axis(v * Double(h) - 0.5, h)
        let (z0, z1, tz) = axis(slice - 1, d)
        func blend(_ a: V, _ b: V, _ t: Double) -> V { a + (b - a) * t }
        func row(_ y: Int, _ z: Int) -> V {
            let start = (z * h + y) * w
            return blend(rgba(data.integrated, (start + x0) * 4), rgba(data.integrated, (start + x1) * 4), tx)
        }
        let a = blend(row(y0, z0), row(y1, z0), ty)
        let b = blend(row(y0, z1), row(y1, z1), ty)
        return blend(V(0, 0, 0, 1), blend(a, b, tz), min(1, max(0, slice)))
    }
    for i in stride(from: 3, to: frame.hdr.count, by: 4) where data.hdr[i] != frame.hdr[i] {
        throw PreviewError("Fog changed HDR alpha at pixel \(i / 4)")
    }
    func positions(_ size: Int, _ steps: Int) -> [Int] {
        let n = min(steps, size - 1)
        return (0...n).map { $0 * (size - 1) / max(1, n) }
    }
    let xs = positions(width, 64), ys = positions(height, 36)
    let logRange = log(far / near)
    var composite = 0.0
    for y in ys {
        for x in xs {
            let pixel = y * width + x
            let u = (Double(x) + 0.5) / Double(width), v = (Double(y) + 0.5) / Double(height)
            let z = Double(Float(bitPattern: frame.distance[pixel])) * cosine(u, v)
            guard z.isFinite else { throw PreviewError("Invalid fog depth at (\(x),\(y))") }
            var expected = rgba(data.hdr, pixel * 4)
            if z > near {
                let fog = sample(u, v, Double(d) * log(z / near) / logRange)
                for c in 0..<3 { expected[c] = max(0, expected[c] * fog.w + fog[c]) }
            }
            let actual = rgba(frame.hdr, pixel * 4)
            for c in 0..<3 { composite = max(composite, scaled(actual[c], expected[c])) }
        }
    }
    print(String(format: "Fog CPU | %d columns, %d pixels | min T %.4f | scaled max integration %.7f composite %.7f",
                 w * h, xs.count * ys.count, minTransmission, integration, composite))
    guard integration <= 0.002, composite <= 0.006 else { throw PreviewError("Fog reference tolerance exceeded") }
}
