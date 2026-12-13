import Foundation
import simd

/// Some shots have no moving actors or uncovered edges. Accumulate these
/// counts across a sequence rather than requiring every cue to have both.
struct FilmMotionEvidence {
    let independent, reactive, offscreen, disocclusions, cameraMatches, cameraChecked, moving: Int
}

private struct ReferenceCamera {
    typealias V = SIMD3<Double>
    let eye, right, up, forward: V
    let jitter, tangent: SIMD2<Double>

    init(_ c: BooFilmSceneConstants) {
        func vector(_ v: (Float, Float, Float)) -> V { V(Double(v.0), Double(v.1), Double(v.2)) }
        eye = vector(c.eye)
        right = vector(c.right)
        up = vector(c.up)
        forward = vector(c.forward)
        jitter = SIMD2(Double(c.jitter.0), Double(c.jitter.1))
        let ty = tan(Double(c.fov) * 0.5)
        tangent = SIMD2(ty * Double(c.aspect), ty)
    }
}

/// Reconstruct world points independently from the film's radial R32F scene
/// distance. Optical focus distance includes reflections and cannot supply Z.
/// The reference keeps all objects stationary. Departures indicate possible
/// object motion, so the gate reports them separately from projection errors.
@discardableResult
func verifyFilmMotion(_ f: FilmMeshRenderer.GateCapture, current: BooFilmSceneConstants,
                      previous: BooFilmSceneConstants, motion: [UInt16], depth: [Float],
                      mask: [UInt8], previousDepth: [Float]? = nil) throws -> FilmMotionEvidence {
    let width = f.width, height = f.height, n = width * height
    let reset = previous.width == 0
    guard n > 0, f.distance.count == n, depth.count == n, motion.count == 2 * n, mask.count == n,
          Int(current.width) == width, Int(current.height) == height,
          reset || (previous.width == current.width && previous.height == current.height &&
                    (previousDepth?.count ?? n) == n) else {
        throw PreviewError("Motion reference size mismatch")
    }
    typealias XY = SIMD2<Double>
    let now = ReferenceCamera(current), old = ReferenceCamera(previous)
    let pixelScale = XY(Double(width) * 0.5, -Double(height) * 0.5)
    let origin = XY(Double(width), Double(height)) * 0.5
    let jitterShift = (old.jitter - now.jitter) * pixelScale
    let near = 0.1, far = 3200.0, zScale = far / (far - near)
    func projectZ(_ z: Double) -> Double { zScale * (1 - near / z) }
    var surfaces = 0, covered = 0, matchedZ = 0, wrongZ = 0, skyCount = 0
    var reactive = 0, moving = 0, offscreen = 0, escaped = 0
    var cameraChecked = 0, cameraMatches = 0, independent = 0
    var cameraMoving = 0, cameraMovingMatches = 0, disocclusions = 0, rejected = 0
    var maxSpeed = 0.0, maxZError = 0.0
    for p in 0..<n {
        let z = Double(depth[p]), distance = Double(Float(bitPattern: f.distance[p]))
        let v = XY(Double(Float16(bitPattern: motion[2 * p])), Double(Float16(bitPattern: motion[2 * p + 1])))
        let masked = mask[p] == 255
        guard z.isFinite, (0...1).contains(z), distance.isFinite, distance > 0,
              v.x.isFinite, v.y.isFinite, abs(v.x) <= 32768, abs(v.y) <= 32768 else {
            throw PreviewError("Invalid temporal data at pixel \(p): Z=\(z), distance=\(distance), motion=\(v)")
        }
        if masked { reactive += 1 }
        if reset && (v != .zero || !masked) {
            throw PreviewError("Motion history survived reset at pixel \(p)")
        }
        let center = XY(Double(p % width) + 0.5, Double(p / width) + 0.5)
        let ndc = (center - origin) / pixelScale - now.jitter
        let offset = ndc * now.tangent
        let dir = now.forward + now.right * offset.x + now.up * offset.y
        let sky = distance == far
        let relative = normalize(dir) * distance
        if sky {
            skyCount += 1
        } else {
            surfaces += 1
            if z < 1 { covered += 1 }
            let error = abs(z - projectZ(dot(relative, now.forward)))
            maxZError = max(maxZError, error)
            if error <= 0.0002 { matchedZ += 1 }
            else if !masked { wrongZ += 1 }
        }
        if reset { continue }
        let speed = length(v)
        maxSpeed = max(maxSpeed, speed)
        if speed > 0.05 { moving += 1 }

        // A prior coordinate outside the drawable by more than half-float
        // rounding error must never consume stale history.
        let prior = center + v + jitterShift
        let margin = max(0.002, speed * 0.001)
        if prior.x < -margin || prior.y < -margin ||
            prior.x >= Double(width) + margin || prior.y >= Double(height) + margin {
            offscreen += 1
            if !masked { escaped += 1 }
            continue
        }
        // Ignore translation for the sky. Use the old camera's own FOV and
        // aspect. Neither raster jitter belongs in the motion vector itself.
        let oldRay = sky ? dir : relative + (now.eye - old.eye)
        let oldZ = dot(oldRay, old.forward)
        guard oldZ > 0.001 else { continue }
        let clip = XY(dot(oldRay, old.right), dot(oldRay, old.up))
        let camera = (clip / (old.tangent * oldZ) - ndc) * pixelScale
        let residual = length(v - camera)
        let matches = residual <= 0.05 + margin
        if !masked {
            cameraChecked += 1
            if matches { cameraMatches += 1 }
            if length(camera) > 0.15 {
                cameraMoving += 1
                if matches { cameraMovingMatches += 1 }
            }
            if !sky && speed > 0.05 && residual > 0.25 + margin { independent += 1 }
        }
        // Motion with a nonzero residual can represent a different prior
        // world position. Only test unambiguous camera reprojections far
        // from texel boundaries and well behind a previous occluder.
        if let previousDepth, matches, oldZ > near,
           prior.x >= 0, prior.y >= 0, prior.x < Double(width), prior.y < Double(height),
           abs(prior.x - prior.x.rounded()) > margin, abs(prior.y - prior.y.rounded()) > margin {
            let sampled = Double(previousDepth[Int(prior.y) * width + Int(prior.x)])
            let expected = sky ? 1.0 : projectZ(oldZ)
            if expected - sampled > max(0.00001, sky ? 0 : 0.01 / oldZ) {
                disocclusions += 1
                if masked { rejected += 1 }
            }
        }
    }
    print(String(format: "Motion CPU | %@ | %d×%d | surface Z covered %d/%d matched %d max error %.7f | sky %d",
                 reset ? "reset" : "history", width, height, covered, surfaces, matchedZ, maxZError, skyCount))
    print(String(format: "Motion CPU | %d moving, max %.3f px | camera %d/%d, moving camera %d/%d | %d independent | %d reactive | %d outside, %d escaped | occlusions rejected %d/%d",
                 moving, maxSpeed, cameraMatches, cameraChecked, cameraMovingMatches, cameraMoving,
                 independent, reactive, offscreen, escaped, rejected, disocclusions))
    // Glass is always reactive and can cover another surface. Check that Z
    // exists there, but reserve the strict error limit for trusted pixels.
    guard covered * 100 >= surfaces * 98, wrongZ <= max(4, surfaces / 100),
          escaped == 0, rejected == disocclusions else {
        throw PreviewError("Motion depth coverage, physical Z or offscreen rejection failed")
    }
    if cameraMoving > max(128, n / 20) && cameraMovingMatches * 10 < cameraMoving {
        throw PreviewError("Motion does not follow current-to-previous unjittered camera projection")
    }
    return FilmMotionEvidence(independent: independent, reactive: reactive, offscreen: offscreen,
                              disocclusions: disocclusions, cameraMatches: cameraMatches,
                              cameraChecked: cameraChecked, moving: moving)
}
