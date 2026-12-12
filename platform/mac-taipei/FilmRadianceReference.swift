import Foundation
import simd

/// CPU check of CSNrcInit, the loss before the first Adam update and CSNrcInfer
/// from assets/shaders/neural_rendering.hlsl. No Metal buffers or packed weights.
struct RadianceReference {
    private static let w1 = 43_520, w2 = w1 + 32 * 9 + 32, w3 = w2 + 32 * 32 + 32
    let initial: [Float]

    private static func hash32(_ seed: UInt32) -> UInt32 {
        var h = (seed ^ (seed >> 16)) &* 0x7feb352d
        h = (h ^ (h >> 15)) &* 0x846ca68b
        return h ^ (h >> 16)
    }

    init() {
        let inputScale = sqrt(Float(6) / 9), hiddenScale = sqrt(Float(6) / 32)
        initial = (0..<(Self.w3 + 3 * 32 + 3)).map { i -> Float in
            let seed = Self.hash32(UInt32(i) &* 0x9e3779b9 &+ 0x6a09e667)
            let r = Float(seed & 0xffffff) / 16_777_215 * 2 - 1
            if i < Self.w1 { return r * 1e-4 }
            if i < Self.w1 + 32 * 9 { return r * inputScale }
            if i >= Self.w2 && i < Self.w2 + 32 * 32 { return r * hiddenScale }
            if i >= Self.w3 && i < Self.w3 + 3 * 32 { return r * hiddenScale * 0.1 }
            return 0 // biases
        }
    }

    private func forward(_ p: [Float], u: Float, v: Float, depth: Float) -> SIMD3<Float> {
        // Each level stores two interleaved features per grid point.
        var input = SIMD32<Float>.zero
        var offset = 0
        for level in 0..<4 {
            let size = 16 << level
            let x = u * Float(size) - 0.5, y = v * Float(size) - 0.5
            let i = Int(floor(x)), j = Int(floor(y))
            let tx = x - Float(i), ty = y - Float(j)
            for row in 0...1 {
                for col in 0...1 {
                    let cx = min(size - 1, max(0, i + col)), cy = min(size - 1, max(0, j + row))
                    let weight = (col == 0 ? 1 - tx : tx) * (row == 0 ? 1 - ty : ty)
                    let base = offset + 2 * (cy * size + cx)
                    input[2 * level] += weight * p[base]
                    input[2 * level + 1] += weight * p[base + 1]
                }
            }
            offset += 2 * size * size
        }
        input[8] = min(1, max(0, depth / (depth + 4)))

        func layer(_ x: SIMD32<Float>, _ start: Int, _ columns: Int, _ rows: Int) -> SIMD32<Float> {
            var out = SIMD32<Float>.zero
            for row in 0..<rows {
                var sum = p[start + rows * columns + row]
                for col in 0..<columns { sum += p[start + row * columns + col] * x[col] }
                out[row] = rows == 3 ? sum : max(sum, 0)
            }
            return out
        }
        let a = layer(input, Self.w1, 9, 32)
        let b = layer(a, Self.w2, 32, 32)
        let y = layer(b, Self.w3, 32, 3)
        return SIMD3(y[0], y[1], y[2])
    }

    /// Training samples are taken from the unmodified full-size HDR image.
    func initialLoss(source: FilmMeshRenderer.GateCapture, frameSeed: UInt32) -> Double {
        let frame = Self.hash32(frameSeed &+ 0x51)
        var sum = 0.0
        var group = [Float](repeating: 0, count: 128)
        for base in stride(from: 0, to: 16_384, by: 128) {
            for lane in 0..<128 {
                let h = Self.hash32((UInt32(base + lane) &* 0x2545f491) ^ frame)
                let x = Int(h) % source.width, y = Int(Self.hash32(h)) % source.height
                let pixel = y * source.width + x
                let prediction = forward(initial, u: (Float(x) + 0.5) / Float(source.width),
                                         v: (Float(y) + 0.5) / Float(source.height),
                                         depth: Float(bitPattern: source.distance[pixel]))
                var error = prediction
                for c in 0..<3 {
                    let hdr = Float(Float16(bitPattern: source.hdr[4 * pixel + c]))
                    error[c] -= log2(1 + min(255, max(0, hdr)))
                }
                group[lane] = dot(error, error) / 3
            }
            // Windows rounds the sum once per threadgroup to 16.16 fixed point.
            var n = 64
            while n > 0 {
                for i in 0..<n { group[i] += group[i + n] }
                n /= 2
            }
            sum += Double(floor(min(group[0], 60_000) * 65_536 + 0.5))
        }
        return sum / (65_536 * 16_384)
    }

    /// Inference uses half-size UVs and the top left depth of each 2×2 block.
    func prediction(parameters: [Float], source: FilmMeshRenderer.GateCapture, x: Int, y: Int) -> SIMD3<Float> {
        let u = (Float(x) + 0.5) / Float((source.width + 1) / 2)
        let v = (Float(y) + 0.5) / Float((source.height + 1) / 2)
        let depth = Float(bitPattern: source.distance[2 * y * source.width + 2 * x])
        let logRGB = forward(parameters, u: u, v: v, depth: depth)
        return SIMD3(max(0, exp2(logRGB.x) - 1), max(0, exp2(logRGB.y) - 1), max(0, exp2(logRGB.z) - 1))
    }
}
