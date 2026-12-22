import Foundation
import simd

/// Sixteen 16-byte registers, matching GpuFroxelFogCB in src/render/froxel_fog.cpp.
struct FilmFogConstants {
    let eyeFov, rightAspect, upNear, forwardFar: SIMD4<Float>
    let sunDay, radianceTime, ambientDensity, phase, taipeiKit, tintUnits: SIMD4<Float>
    let flags, options: SIMD4<UInt32>
    private let padding0 = SIMD4<Float>.zero
    private let padding1 = SIMD4<Float>.zero
    private let padding2 = SIMD4<Float>.zero
    private let padding3 = SIMD4<Float>.zero

    /// The film bridge supplies the full six-minute show with the Showcase preset.
    /// The renderer separately checks the requested effect, live TLAS and held path.
    static func eligible(_ frame: BooFilmFrameView) -> Bool {
        let c = frame.scene_constants
        let t = frame.film_time
        // Accumulation, diagnostic AOV, Lite and tiled capture bypass volume fog.
        let excluded: UInt32 = (1 << 1) | (15 << 8) | (1 << 20) | (1 << 22)
        guard !frame.is_orbital, c.width > 0, c.height > 0, c.interFlags & excluded == 0 else { return false }
        // In Shanghai c.time is retimed to 46–54 s. Act zero also tests that the
        // river camera was admitted rather than suppressed by an interactive view.
        if t >= 82 && t < 90 { return c.act == 0 }
        guard c.showFlags & 1 != 0 else { return false }
        return (t >= 0 && t < 45) || (t >= 245 && t < 275) || (t >= 301 && t < 338.5)
    }

    init(_ frame: BooFilmFrameView) {
        let c = frame.scene_constants
        eyeFov = SIMD4(c.eye.0, c.eye.1, c.eye.2, tan(c.fov * 0.5))
        rightAspect = SIMD4(c.right.0, c.right.1, c.right.2, c.aspect)
        upNear = SIMD4(c.up.0, c.up.1, c.up.2, 0.1)
        forwardFar = SIMD4(c.forward.0, c.forward.1, c.forward.2, 90)

        // Mirror the sun and haze in TrilogyMeshRenderer::record, including
        // the distinct daylight ramps before and after the opening sunset.
        typealias V = SIMD3<Float>
        func smooth(_ lo: Float, _ hi: Float, _ x: Float) -> Float {
            let t = min(1, max(0, (x - lo) / (hi - lo)))
            return t * t * (3 - 2 * t)
        }
        func mix(_ a: V, _ b: V, _ t: Float) -> V { a + (b - a) * t }
        func unit(_ v: V) -> V {
            let length = sqrt(v.x * v.x + v.y * v.y + v.z * v.z)
            return length > 1e-6 ? v / length : v
        }
        let overrideSun = c.interFlags & 1 != 0
        let dusk = c.showFlags & 65 == 65 && c.act == 2 && c.time < 45 && !overrideSun
        let sun, radiance: V
        let dayKey = V(1.85, 1.32, 0.88)
        if overrideSun {
            sun = unit(V(c.sunDir.0, c.sunDir.1, c.sunDir.2))
            let above = smooth(-0.04, 0.10, sun.y)
            let color = mix(V(4.35, 3.12, 1.98), V(4.20, 3.88, 3.55), smooth(0.08, 0.60, sun.y))
            radiance = (color * above + V(0.10, 0.14, 0.24) * (1 - above)) * c.sunScale
        } else if c.act == 1 {
            sun = unit(V(-0.48, 0.22 + 0.28 * c.day, 0.72))
            radiance = mix(V(0.30, 0.44, 0.66), dayKey, c.day)
        } else if dusk && c.time < 26 {
            let angle = (11 - 16 * smooth(14, 30, c.time)) * 0.0174532925
            sun = unit(V(-0.92 * cos(angle), sin(angle), -0.38 * cos(angle)))
            let color = mix(V(3.30, 1.70, 0.72), V(3.60, 2.45, 1.30), smooth(0.02, 0.19, sun.y))
            radiance = color * smooth(-0.03, 0.06, sun.y)
        } else {
            // m2_mesh.hlsl sceneSunDir(): the moon climbs back on the way home from Taipei 101.
            let terraceMoon = V(-0.44, 0.74, -0.32)
            sun = unit(c.act == 2 ? mix(V(0.36, 0.52, -0.78), terraceMoon, smooth(319, 334, c.time)) : terraceMoon)
            let nightKey = V(0.52, 0.78, 1.08)
            radiance = dusk ? nightKey * smooth(26, 31, c.time) : mix(nightKey, dayKey, c.day)
        }
        sunDay = SIMD4(sun, c.day)
        radianceTime = SIMD4(radiance, c.time)
        let night = overrideSun ? 1 - smooth(-0.10, 0.30, sun.y) : smooth(0.68, 0.08, c.day)
        let lamps = c.showFlags & 2 != 0 ? V(0.050, 0.023, 0.043) : V(0.052, 0.032, 0.016)
        let air = V(0.26, 0.22, 0.21) * (1 - night) + V(0.0291, 0.0420, 0.0873) * night
        ambientDensity = SIMD4(air + lamps * night, 1)

        let harbor = c.act == 0
        phase = harbor ? SIMD4(0.99046, 0.56686, 23.3775, 0.48742) : SIMD4(0.98447, 0.54106, 20.3257, 0.47364)
        let kit = frame.draw_constants.taipei_kit
        taipeiKit = SIMD4(kit.0, kit.1, kit.2, kit.3)
        tintUnits = SIMD4(1, 1, 1, c.act == 2 ? 0.080 : 1)
        flags = SIMD4(c.act, c.showFlags, c.width, c.height)
        var fogFlags: UInt32 = 0
        if c.interFlags & (1 << 23) != 0 { fogFlags |= 1 }
        if harbor { fogFlags |= 2 }
        if c.interFlags & (1 << 14) != 0 { fogFlags |= 4 }
        let cityWeather = c.showFlags == 0 || c.showFlags & 64 != 0
        if cityWeather && c.interFlags & (1 << 20) == 0 { fogFlags |= 8 }
        let audioLow = Float(c.pad.bitPattern & 0xff) / 255
        options = SIMD4(fogFlags, audioLow.bitPattern, 0, 0)
    }
}
