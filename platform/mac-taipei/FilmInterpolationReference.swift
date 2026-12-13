import CoreGraphics
import Foundation
import ImageIO
import simd

/// Gate-only comparison in the original RGB10A2 domain. No resampling,
/// display transfer or alpha weighting enters the measurements.
enum FilmInterpolationReference {
    struct Metrics: CustomStringConvertible {
        let psnr, mae, largeFraction, edgeDetail: Double
        var description: String {
            let quality = mae == 0 ? "exact" : String(format: "%.3f dB", psnr)
            return quality + String(format: ", MAE %.6f, >10%% %.3f%%, detail %.6f",
                                    mae, 100 * largeFraction, edgeDetail)
        }
    }

    struct Comparison: CustomStringConvertible {
        let generated, held, average: Metrics
        let nativeEdgeDetail: Double
        var description: String {
            String(format: "Native detail %.6f", nativeEdgeDetail) +
                " | generated \(generated) | hold \(held) | average \(average)"
        }
    }

    private enum Failure: String, Error, CustomStringConvertible {
        case dimensions = "Interpolation reference dimensions or image lengths differ"
        case invalid = "Nonfinite interpolation metric"
        case capture = "Could not save the interpolation comparison PNG"
        var description: String { rawValue }
    }

    private struct ErrorSum {
        var squared = 0.0, absolute = 0.0, large = 0

        mutating func add(_ difference: SIMD3<Double>) {
            let error = abs(difference)
            squared += dot(error, error)
            absolute += error.sum()
            if error.max() > 0.1 * 1023 { large += 1 }
        }

        func result(_ count: Int, detail: Double) throws -> Metrics {
            let channels = 3 * Double(count)
            // An exact match has unbounded PSNR. Label it explicitly and
            // expose a finite lower bound using one half-code error (the
            // smallest nonzero difference possible for the endpoint mean).
            let psnr = 10 * log10(channels * 1023 * 1023 / max(0.25, squared))
            let mae = absolute / (channels * 1023), fraction = Double(large) / Double(count)
            guard psnr.isFinite, mae.isFinite, fraction.isFinite, detail.isFinite else { throw Failure.invalid }
            return Metrics(psnr: psnr, mae: mae, largeFraction: fraction, edgeDetail: detail)
        }
    }

    private static func rgb(_ bits: UInt32) -> SIMD3<Double> {
        SIMD3(Double(bits & 1023), Double((bits >> 10) & 1023), Double((bits >> 20) & 1023))
    }

    /// MAE is normalized per RGB channel. A large error is a pixel whose
    /// worst channel differs by >10% of full scale. Detail is the mean
    /// absolute luma step over horizontal and vertical pixel pairs.
    static func measure(_ generated: [UInt32], native: [UInt32], previous: [UInt32], next: [UInt32],
                        width: Int, height: Int, captureName: String? = nil, linear: Bool = false) throws -> Comparison {
        let (count, overflow) = width.multipliedReportingOverflow(by: height)
        guard width > 0, height > 0, !overflow, count <= Int.max / 16, native.count == count,
              generated.count == count, previous.count == count, next.count == count else { throw Failure.dimensions }
        var interpolated = ErrorSum(), hold = ErrorSum(), blend = ErrorSum()
        let weights = SIMD3<Double>(0.2126, 0.7152, 0.0722)
        var above = [SIMD4<Double>](repeating: .zero, count: width)
        var detail = SIMD4<Double>.zero
        for y in 0..<height {
            var left = SIMD4<Double>.zero
            for x in 0..<width {
                let i = y * width + x
                let target = rgb(native[i]), actual = rgb(generated[i]), first = rgb(previous[i])
                let mean = (first + rgb(next[i])) * 0.5
                interpolated.add(actual - target)
                hold.add(first - target)
                blend.add(mean - target)
                let luma = SIMD4(dot(target, weights), dot(actual, weights), dot(first, weights), dot(mean, weights))
                if x > 0 { detail += abs(luma - left) }
                if y > 0 { detail += abs(luma - above[x]) }
                above[x] = luma
                left = luma
            }
        }
        detail /= 1023 * Double(max(1, 2 * count - width - height))
        guard detail.x.isFinite else { throw Failure.invalid }
        let result = try Comparison(generated: interpolated.result(count, detail: detail.y),
                                    held: hold.result(count, detail: detail.z),
                                    average: blend.result(count, detail: detail.w), nativeEdgeDetail: detail.x)
        if let name = captureName, let dir = ProcessInfo.processInfo.environment["BOO_HUD_CAPTURE_DIR"], !dir.isEmpty {
            guard !name.isEmpty, !name.contains("/") else { throw Failure.capture }
            let folder = URL(fileURLWithPath: dir, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try save(folder.appendingPathComponent(name + ".png"), width, height,
                     native, generated, previous, next, linear: linear)
        }
        return result
    }

    /// Full-size panels. Top row native / generated, bottom row hold / mean.
    /// The graded canvas is already display encoded. Linear input is converted
    /// to sRGB only for the diagnostic PNG, using a half-code lookup table.
    private static func save(_ url: URL, _ w: Int, _ h: Int, _ native: [UInt32], _ generated: [UInt32],
                             _ first: [UInt32], _ last: [UInt32], linear: Bool) throws {
        let bytes = (0...2046).map { code -> UInt8 in
            let value = Double(code) / 2046
            let display = !linear ? value : value <= 0.0031308 ? 12.92 * value : 1.055 * pow(value, 1 / 2.4) - 0.055
            return UInt8((255 * display).rounded())
        }
        var pixels = Data(count: 16 * w * h)
        pixels.withUnsafeMutableBytes { (data: UnsafeMutableRawBufferPointer) in
            let row = 2 * w
            for i in native.indices {
                let p = (i / w) * row + i % w
                for channel in 0..<3 {
                    let shift = 10 * channel
                    let a = Int((first[i] >> shift) & 1023), b = Int((last[i] >> shift) & 1023)
                    data[4 * p + channel] = bytes[2 * Int((native[i] >> shift) & 1023)]
                    data[4 * (p + w) + channel] = bytes[2 * Int((generated[i] >> shift) & 1023)]
                    data[4 * (p + row * h) + channel] = bytes[2 * a]
                    data[4 * (p + row * h + w) + channel] = bytes[a + b]
                }
            }
        }
        guard let provider = CGDataProvider(data: pixels as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: 2 * w, height: 2 * h, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: 8 * w, space: space, bitmapInfo: [.byteOrder32Big,
                                  CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)],
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
        else { throw Failure.capture }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw Failure.capture }
    }
}
