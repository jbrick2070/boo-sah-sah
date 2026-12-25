import Foundation
import Metal

/// `--selftest-motion-blur`: when the film blurs, when it must stay sharp, and that the same frames always give
/// the same picture. tests/mac-ref/motion compares the blur itself with the Windows player.
func runFilmMotionBlurGate(_ film: FilmRenderer) throws {
    typealias Frame = FilmMeshRenderer.GateCapture
    let mesh = try film.receiverCheckRenderer()
    let old = (mesh.useMetalFX, mesh.renderHeightLimit)
    defer { (mesh.useMetalFX, mesh.renderHeightLimit) = old }
    func check(_ ok: Bool, _ why: String) throws {
        if !ok { throw PreviewError("Motion blur gate failed: \(why)") }
    }
    func frame(_ t: Double, blur: Bool = true, width: Int = 960, held: Bool = false, canonical: Bool = true,
               live: FilmLiveControls? = nil) throws -> Frame {
        try autoreleasepool {
            try mesh.gateCapture(width: width, height: width * 9 / 16, filmSeconds: t, sceneID: film.sceneState(at: t).id,
                                 edition: film.edition, held: held, canonical: canonical, motionBlur: blur, live: live)
        }
    }
    func same(_ a: Frame, _ b: Frame) -> Bool {
        a.output == b.output && a.canvasClean == b.canvasClean && a.hdr == b.hdr && a.distance == b.distance
    }
    /// Mean difference of the presented picture, in 8-bit steps.
    func difference(_ a: Frame, _ b: Frame) -> Double {
        Double(zip(a.output, b.output).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(max(1, a.output.count))
    }
    let step = 1.0 / 60
    try check(mesh.motionBlurEnabled, "default")
    for t: Double in [86, 236, 306] {
        let sharp = try frame(t, blur: false)
        try check(same(try frame(t), sharp), "a seek to \(t) s must be sharp")
        _ = try frame(t - step)
        let moving = try frame(t)
        let amount = difference(moving, sharp)
        try check(amount > 0.05 && moving.distance == sharp.distance, "no blur at \(t) s")
        try check(same(try frame(t), sharp), "a frame drawn again at \(t) s must be sharp")
        _ = try frame(t - step)
        try check(same(try frame(t), moving), "replay at \(t) s")
        // The shutter is open for 1/60 s of film whatever the frame rate.
        for other in [1.0 / 30, 1.0 / 120] {
            _ = try frame(t - other)
            let change = difference(try frame(t), moving)
            try check(change < amount * 0.35, "shutter at \(1 / other) fps, \(t) s: \(change) of \(amount)")
        }
        _ = try frame(t - step)
        try check(same(try frame(t, held: true), sharp), "a held picture at \(t) s must be sharp")
        _ = try frame(t - step)
        _ = try frame(t - 100, canonical: false)
        try check(same(try frame(t), moving), "a second view changed the motion at \(t) s")
        for (name, live) in [("motion", FilmLiveControls(reducedMotion: true)), ("flashing", FilmLiveControls(reducedFlash: true))] {
            _ = try frame(t - step, live: live)
            let reduced = try frame(t, live: live)
            try check(same(reduced, try frame(t, blur: false, live: live)), "reduced \(name) must be sharp at \(t) s")
        }
        // Paused: a frame step or a short jump shows the still picture. Playing on blurs again from the second frame.
        for from in [t - step, t + step, t - 0.25] {
            _ = try frame(from, live: FilmLiveControls())
            try check(same(try frame(t, live: FilmLiveControls(paused: true)), sharp), "paused at \(t) s from \(from) s must be sharp")
        }
        let resumed = try frame(t + step, live: FilmLiveControls())
        let nextSharp = try frame(t + step, blur: false)
        try check(same(resumed, nextSharp), "the first frame after a pause at \(t) s must be sharp")
        _ = try frame(t - step, live: FilmLiveControls())
        try check(same(try frame(t, live: FilmLiveControls()), moving), "playing on at \(t) s")
        _ = try frame(t - 2 * step, live: FilmLiveControls())
        _ = try frame(t - step, live: FilmLiveControls(paused: true))
        try check(same(try frame(t, live: FilmLiveControls()), sharp), "resuming at \(t) s must be sharp")
        let recovery = difference(try frame(t + step, live: FilmLiveControls()), nextSharp)
        try check(recovery > 0.05, "no blur on the second frame at \(t + step) s: \(recovery)")
        _ = try frame(t - 0.25)
        mesh.resetMotionBlur()
        try check(same(try frame(t), sharp), "a short seek to \(t) s must be sharp")
        print(String(format: "%.0f s | mean change %.2f/255 | seek, replay, repeat, 30 and 120 fps, held, second view, reduced settings", t, amount))
    }
    for cut: Double in [82, 90, 150, 195, 245, 338.5] {
        _ = try frame(cut - step)
        try check(same(try frame(cut), try frame(cut, blur: false)), "the cut at \(cut) s must be sharp")
    }
    _ = try frame(298 - step)
    try check(same(try frame(298), try frame(298, blur: false)), "the orbital insert must be sharp")
    _ = try frame(236 - step)
    try check(same(try frame(236, width: 640), try frame(236, blur: false, width: 640)), "a new size must start sharp")
    #if BOO_FILM_TEMPORAL
    // The upscaler lends its vectors, and interpolation draws its own from the same depth.
    mesh.useMetalFX = true
    mesh.renderHeightLimit = 360
    for (name, on, off) in [("temporal upscaling", { mesh.temporalEnabled = true }, { mesh.temporalEnabled = false }),
                            ("interpolation", { mesh.interpolate = true }, { mesh.interpolate = false })] {
        let available = name == "interpolation" ? mesh.supportsInterpolation : mesh.supportsTemporal
        guard available else { print("SKIP: \(name) unavailable here"); continue }
        // Interpolation draws its first in-between frame after four frames in a row.
        func settled(blur: Bool) throws -> Frame {
            for back in [3.0, 2, 1] { _ = try frame(236 - back * step, blur: blur) }
            return try frame(236, blur: blur)
        }
        var active: Bool {
            name == "interpolation" ? mesh.interpolation?.pair != nil && mesh.interpolation?.failed == false
                                    : mesh.lastTemporal != nil
        }
        let control = try settled(blur: true)
        on()
        defer { off() }
        mesh.resetTemporal()
        let sharp = try settled(blur: false)
        try check(active, "\(name) did not run without blur")
        mesh.resetTemporal()
        let blurred = try settled(blur: true)
        try check(active, "\(name) did not run with blur")
        let amount = difference(blurred, sharp)
        try check(amount > 0.05, "no blur with \(name): \(amount)")
        if name == "interpolation" { try check(blurred.canvasClean == control.canvasClean, "interpolation changed the blur") }
        print("PASS: motion blur with \(name)")
    }
    #endif
    try check(mesh.motionBlurEnabled, "the blur switched itself off")
    print("Motion blur passed | \(film.edition)")
}
