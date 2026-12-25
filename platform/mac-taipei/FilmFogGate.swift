import Foundation
import Metal

/// Exercise the production volume. Readbacks stay outside the timed path.
func runFilmFogGate(_ film: FilmRenderer) throws {
    typealias Frame = FilmMeshRenderer.GateCapture
    let mesh = try film.receiverCheckRenderer()
    let root = film.resourcesURL
    let old = (mesh.rayLighting, mesh.heldEnabled, mesh.particlesEnabled, mesh.fogEnabled)
    defer {
        mesh.resetHistory()
        mesh.installDemoRays(old.0)
        mesh.heldEnabled = old.1
        mesh.particlesEnabled = old.2
        mesh.fogEnabled = old.3
    }
    func check(_ ok: Bool, _ why: String) throws {
        if !ok { throw PreviewError("Froxel fog failed: \(why)") }
    }
    func frame(_ t: Double, held: Bool = false, small: Bool = false) throws -> Frame {
        try autoreleasepool {
            try mesh.gateCapture(width: small ? 320 : 640, height: small ? 180 : 360,
                                 filmSeconds: t, sceneID: film.sceneState(at: t).id, edition: film.edition, held: held)
        }
    }
    func identical(_ a: Frame, _ b: Frame) -> Bool {
        a.output == b.output && a.canvasClean == b.canvasClean && a.hdr == b.hdr &&
        a.distance == b.distance && a.dofDistance == b.dofDistance
    }
    func impact(_ a: Frame, _ b: Frame) -> (changed: Int, rms: Double) {
        var sum = 0.0, changed = 0
        for i in a.canvasClean.indices {
            let x = a.canvasClean[i], y = b.canvasClean[i]
            if x == y { continue }
            changed += 1
            for shift in [0, 10, 20] {
                let delta = Double((x >> shift) & 1023) - Double((y >> shift) & 1023)
                sum += delta * delta
            }
        }
        return (changed, sqrt(sum / Double(3 * a.canvasClean.count)))
    }

    try check(!mesh.fogEnabled, "fog must be opt-in")
    mesh.installDemoRays(nil)
    mesh.particlesEnabled = false // inspect the exact HDR leaving the composite
    let raster = try frame(250)
    let ray = try mesh.makeDemoRays(libraryURL: root.appendingPathComponent("ray-materials/boo-ray-materials.metallib"),
                                    conversionURL: root.appendingPathComponent("ray-materials/conversion.json"))
    try ray.enableSplitResolve(device: mesh.device, historyDirectory: root.appendingPathComponent("ray-history"),
                               rasterCompanion: mesh.splitRasterCompanionSource())
    _ = try ray.atlas.diagnosticWait(timeout: 60)
    mesh.installDemoRays(ray)
    ray.traceGlass = true
    guard let fog = ray.fog else { throw PreviewError("Missing fog pipeline") }
    try check(!fog.volumesAllocated, "eager allocation")
    fog.captureForGate = true
    var shadows = 0, lamps = 0, clouds = 0
    for t: Double in [8, 25, 38, 85, 250, 315] {
        let analytic = try frame(t)
        mesh.fogEnabled = true
        let mist = try frame(t)
        guard let info = mesh.lastFog?.afterCompletion(), let cb = fog.gateConstants else {
            throw PreviewError("Missing fog at \(t) s, fallback \(mesh.fogFallback), \(mist.report?.fallbackReason ?? "no reason")")
        }
        let delta = impact(analytic, mist)
        print(String(format: "%.0f s | RT %u blocked %u lamps %u clouds %u | RGB10 %d changed RMS %.4f",
                     t, info.queries, info.shadows, info.practicals, info.clouds, delta.changed, delta.rms))
        try check(info.harbor == (t == 85) && (info.queries == 0) == info.harbor && info.shadows <= info.queries,
                  "lighting \(t)")
        shadows += Int(info.shadows)
        lamps += Int(info.practicals)
        clouds += Int(info.clouds)
        try check(delta.rms > 0 && analytic.distance == mist.distance && analytic.dofDistance == mist.dofDistance,
                  "image or depth \(t)")
        try verifyFogVolume(mist, constants: cb, data: fog.gateReadback(on: mesh.queue))
        try analytic.saveGatePNG("analytic-\(Int(t))")
        try mist.saveGatePNG("volume-\(Int(t))")
        _ = try frame(298, small: true)
        try check(mesh.lastFog == nil && !mesh.fogFallback, "orbital idle")
        try check(identical(try frame(t), mist), "seek and resize \(t)")
        mesh.fogEnabled = false
        try check(!fog.volumesAllocated && identical(try frame(t), analytic), "switch restore \(t)")
    }
    try check(shadows > 0 && lamps > 0 && clouds > 0, "missing lighting evidence")
    fog.captureForGate = false
    let analytic = try frame(250)
    func motion(from start: Frame) throws -> [Double] {
        var last = start
        var samples = [Double]()
        for i in 1...12 {
            let next = try frame(250 + Double(i) / 60)
            let rms = impact(last, next).rms
            try check((mesh.lastFog != nil) == mesh.fogEnabled && !mesh.fogFallback &&
                      rms > 0 && rms.isFinite, "motion sample \(i)")
            samples.append(rms)
            last = next
        }
        return samples
    }
    let baseline = try motion(from: analytic)
    mesh.fogEnabled = true
    for (start, end): (Double, Double) in [(0, 45), (82, 90), (245, 275), (301, 338.5)] {
        for t in [start, end - 1/60, end] {
            _ = try frame(t, small: true)
            try check((mesh.lastFog != nil) == (t < end) && !mesh.fogFallback, "cue boundary \(t)")
        }
    }
    print("PASS: four cue windows, exact seek, resize, orbital and switch-off restores")
    let first = try frame(250)
    let volume = try motion(from: first)
    let ratios = zip(volume, baseline).map { $0 / $1 }
    print(String(format: "250 s | 12 adjacent RGB10 RMS %.4f–%.4f | volume / analytic %.4f–%.4f",
                 volume.min()!, volume.max()!, ratios.min()!, ratios.max()!))
    try check(identical(try frame(250), first), "motion return")
    fog.forceAllocationFailure = true
    try check(identical(try frame(250), analytic) && mesh.lastFog == nil && mesh.fogFallback, "allocation fallback")
    fog.forceAllocationFailure = false
    try check(identical(try frame(250), first) && mesh.lastFog != nil, "allocation retry")
    ray.traceGlass = false
    let hybrid = try frame(250)
    try check(mesh.fogFallback && mesh.lastFog == nil && (hybrid.report?.glassRasterBatches ?? 0) > 0, "partial glass")
    mesh.fogEnabled = false
    try check(identical(try frame(250), hybrid), "hybrid restore")
    ray.traceGlass = true
    mesh.fogEnabled = true
    _ = try frame(105)
    guard let snapshot = ray.lastSnapshot else { throw PreviewError("Missing TLAS for stale test") }
    ray.snapshotOverride = snapshot
    let stale = try frame(250)
    try check(stale.report?.fallbackReason?.hasPrefix("stale TLAS refused") == true && mesh.fogFallback &&
              mesh.lastFog == nil && identical(stale, raster), "stale TLAS")
    ray.snapshotOverride = nil
    ray.forceFallback = true
    try check(identical(try frame(250), raster) && mesh.lastFog == nil && mesh.fogFallback, "forced raster")
    ray.forceFallback = false
    mesh.heldEnabled = true
    ray.highDiffusePath = true
    ray.splitGuides = true
    let moving = try frame(250)
    try check(mesh.lastFog != nil, "moving High")
    _ = try frame(250, held: true)
    _ = try frame(250, held: true)
    try check(mesh.historySamples == 2 && mesh.lastFog == nil && !mesh.fogFallback, "held bypass")
    try check(identical(try frame(250), moving) && mesh.lastFog != nil && mesh.historySamples == 0, "resume High")
    print("PASS: allocation retry, snapshot glass, stale and forced raster, held bypass, moving High")
    ray.highDiffusePath = false
    ray.splitGuides = false
    mesh.heldEnabled = false
    mesh.particlesEnabled = true
    if ProcessInfo.processInfo.environment["BOO_FOG_PROFILE"] == "1" { try profileFog(film, mesh) }
    print("Froxel fog passed | \(FilmFog.grid) | \(film.edition)")
}

private func profileFog(_ film: FilmRenderer, _ mesh: FilmMeshRenderer) throws {
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 2560, height: 1440, mipmapped: false)
    d.storageMode = .private
    d.usage = .renderTarget
    guard let target = mesh.device.makeTexture(descriptor: d) else { throw PreviewError("No fog profile target") }
    let saved = mesh.renderHeightLimit
    defer { mesh.renderHeightLimit = saved }
    mesh.renderHeightLimit = 1440
    // Match film_capture_gate.hpp's clean RGB10 → RGBA8 conversion. The old
    // Windows manifest includes mean luma, but no per-frame fog telemetry.
    for t: Double in [20, 82, 250, 330] {
        for enabled in [false, true] {
            mesh.fogEnabled = enabled
            try autoreleasepool {
                let f = try mesh.gateCapture(width: 2560, height: 1440, filmSeconds: t,
                                             sceneID: film.sceneState(at: t).id, edition: film.edition)
                guard f.canvasClean.count == 2560 * 1440, (mesh.lastFog != nil) == enabled,
                      !mesh.fogFallback else { throw PreviewError("Fog luma route at \(t)") }
                func byte(_ x: UInt32) -> Float { Float(((x & 1023) * 255 + 511) / 1023) / 255 }
                var sum = 0.0
                for p in f.canvasClean {
                    sum += Double(0.2126 * byte(p) + 0.7152 * byte(p >> 10) + 0.0722 * byte(p >> 20))
                }
                print(String(format: "%.0f s | native 1440p %@ mean luma %.6f", t, enabled ? "volume" : "analytic",
                             sum / Double(f.canvasClean.count)))
            }
        }
    }
    for t: Double in [16, 85, 250, 315] {
        for enabled in [false, true] {
            mesh.fogEnabled = enabled
            var ms = [Double]()
            for i in -3..<21 {
                let time = try autoreleasepool {
                    try film.renderFilmRasterAndWait(to: target, filmSeconds: t + Double(i) / 60).gpuMilliseconds
                }
                guard time > 0, mesh.lastFrameResolution?.height == 1440, !mesh.lastFrameScaled,
                      (mesh.lastFog != nil) == enabled, !mesh.fogFallback else { throw PreviewError("Fog profile route") }
                if i >= 0 { ms.append(time) }
            }
            ms.sort()
            print(String(format: "%.0f s | rays + glass %@ | native 1440p | 21 moving GPU p50 %.3f p95 %.3f max %.3f ms",
                         t, enabled ? "volume" : "analytic", ms[10], ms[19], ms[20]))
        }
    }
}
