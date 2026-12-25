import Foundation
import Metal

/// Read after a blocking gate capture. Never copy a playback frame to the CPU.
private func readInterpolation(_ texture: MTLTexture, queue: MTLCommandQueue) throws -> [UInt32] {
    let n = texture.width * texture.height
    guard texture.pixelFormat == .rgb10a2Unorm, texture.storageMode == .private,
          let buffer = texture.device.makeBuffer(length: n * 4, options: .storageModeShared),
          let command = queue.makeCommandBuffer(), let blit = command.makeBlitCommandEncoder() else {
        throw PreviewError("No interpolation readback")
    }
    blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
              sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1),
              to: buffer, destinationOffset: 0, destinationBytesPerRow: 4 * texture.width, destinationBytesPerImage: n * 4)
    blit.endEncoding()
    command.commit()
    command.waitUntilCompleted()
    guard command.status == .completed else { throw PreviewError("Interpolation readback failed") }
    return Array(UnsafeBufferPointer(start: buffer.contents().assumingMemoryBound(to: UInt32.self), count: n))
}

func runFilmInterpolationGate(_ film: FilmRenderer) throws {
    let mesh = try film.receiverCheckRenderer()
    let old = (mesh.renderHeightLimit, mesh.useMetalFX)
    defer {
        mesh.showInterpolatedFrame = false
        mesh.interpolate = false
        mesh.temporalEnabled = false
        mesh.renderHeightLimit = old.0
        mesh.useMetalFX = old.1
    }
    func check(_ ok: Bool, _ name: String) throws {
        if !ok { throw PreviewError("Frame interpolation gate failed at \(name)") }
    }
    typealias Frame = FilmMeshRenderer.GateCapture
    func frame(_ t: Double, _ width: Int = 640, held: Bool = false, overlay: Bool = false) throws -> Frame {
        try autoreleasepool {
            try mesh.gateCapture(width: width, height: width * 9 / 16, filmSeconds: t,
                                 sceneID: film.sceneState(at: t).id, edition: film.edition,
                                 showPresentOverlay: overlay, captureScaledClean: true, held: held)
        }
    }
    func words(_ f: Frame) -> [UInt32] { f.scaledClean.isEmpty ? f.canvasClean : f.scaledClean }
    func identical(_ a: Frame, _ b: Frame) -> Bool {
        a.output == b.output && a.canvasClean == b.canvasClean && a.scaledClean == b.scaledClean &&
            a.hdr == b.hdr && a.distance == b.distance && a.dofDistance == b.dofDistance
    }
    try check(mesh.supportsInterpolation && !mesh.interpolate, "default")
    try check(FilmInterpolationTiming.selfTest(), "duplicate and stale presentation counters")
    let dt = 1.0 / 60
    mesh.useMetalFX = true
    mesh.renderHeightLimit = 360
    let profile = ProcessInfo.processInfo.environment["BOO_INTERPOLATION_PROFILE"] == "1"
    var tests = [8, 38, 85, 95, 105, 154, 197, 250, 315].map { ($0, 640, 360) }
    if profile { tests += [(105, 1920, 1080), (154, 2560, 1440), (197, 2560, 1080), (250, 2560, 1440)] }
    var count = 0
    for (time, width, height) in tests {
        try autoreleasepool {
            mesh.renderHeightLimit = height
            let t = Double(time)
            mesh.interpolate = false
            let reference = try frame(t, width)
            let control = try frame(t + dt/2, width)
            mesh.interpolate = true
            _ = try frame(t - 3.5*dt, width)
            try check(mesh.interpolation?.primed == true && mesh.interpolation?.pair == nil, "initial \(time)")
            _ = try frame(t - 2.5*dt, width)
            _ = try frame(t - 1.5*dt, width)
            let a = try frame(t - dt/2, width)
            let b = try frame(t + dt/2, width)
            guard let pair = mesh.interpolation?.pair else { throw PreviewError("Missing pair at \(time)") }
            try check(abs(pair.middleSeconds - t) <= 0.00004 && identical(b, control), "real frame changed")
            let generated = try readInterpolation(pair.midpoint, queue: mesh.queue)
            let first = words(a), second = words(b)
            try check(try readInterpolation(pair.source, queue: mesh.queue) == second, "anchor copy")
            try check(generated != first && generated != second, "endpoint at \(time)")
            let save = width == 640 && [154, 250].contains(time)
            let q = try FilmInterpolationReference.measure(generated, native: words(reference), previous: first,
                next: second, width: width, height: width * 9 / 16, captureName: save ? "interpolation-\(time)" : nil)
            print("\(time) s | \(height)p → \(width * 9 / 16)p | \(q)")
            try check(q.generated.mae < 0.12, "gross midpoint error \(time)")
            count += 1
        }
    }
    mesh.renderHeightLimit = 360
    mesh.interpolate = false
    let control = try frame(105)
    mesh.interpolate = true
    for cut: Double in [82, 90, 150, 195, 245, 338.5] {
        for i in -4..<0 { _ = try frame(cut + Double(i)*dt) }
        try check(mesh.interpolation?.pair != nil, "no pair before shot cut \(cut)")
        _ = try frame(cut)
        try check(mesh.interpolation?.pair == nil, "shot cut \(cut)")
        for i in 1...3 { _ = try frame(cut + Double(i)*dt) }
        try check(mesh.interpolation?.pair != nil, "no recovery after shot cut \(cut)")
    }
    for t: Double in [298, 105 + 2*dt, 105 - dt, 105] {
        for i in -3...0 { _ = try frame(105 + Double(i)*dt) }
        try check(mesh.interpolation?.pair != nil, "no pair before discontinuity \(t)")
        _ = try frame(t)
        try check(mesh.interpolation?.pair == nil, "discontinuity \(t)")
    }
    _ = try frame(105 + dt, held: true)
    try check(mesh.interpolation?.primed == false, "held")
    for i in -3...0 { _ = try frame(105 + Double(i)*dt) }
    try check(mesh.interpolation?.pair != nil, "no pair before resize")
    _ = try frame(105 + dt, 960)
    try check(mesh.interpolation?.pair == nil, "resize")
    for i in 2...4 { _ = try frame(105 + Double(i)*dt, 960) }
    try check(mesh.interpolation?.pair != nil && mesh.lastFrameScaled, "scaled pair")
    mesh.temporalEnabled = true
    _ = try frame(105, 960)
    try check(mesh.interpolation?.pair == nil && mesh.lastTemporal?.reset == true, "temporal prime")
    for i in 1...3 { _ = try frame(105 + Double(i)*dt, 960) }
    try check(mesh.interpolation?.pair != nil && mesh.lastTemporal?.reset == false, "shared temporal guides")
    mesh.temporalEnabled = false
    mesh.interpolation?.forceFallback = true
    try check(identical(control, try frame(105)) && mesh.interpolation?.pair == nil, "fallback")
    mesh.interpolation?.forceFallback = false
    _ = try frame(105)
    for i in 1...3 { _ = try frame(105 + Double(i)*dt) }
    guard let pair = mesh.interpolation?.pair else { throw PreviewError("No interpolation recovery") }
    let none = try readInterpolation(pair.midpoint, queue: mesh.queue)
    _ = try frame(105, overlay: true)
    for i in 1...3 { _ = try frame(105 + Double(i)*dt, overlay: true) }
    guard let hud = mesh.interpolation?.pair else { throw PreviewError("Missing HUD pair") }
    try check(try readInterpolation(hud.midpoint, queue: mesh.queue) == none, "HUD leakage")
    mesh.showInterpolatedFrame = true
    let mid = try frame(105 + 4*dt)
    guard let saved = mesh.displayedPair, let cmd = mesh.queue.makeCommandBuffer() else {
        throw PreviewError("No endpoint for presentation")
    }
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 640, height: 360, mipmapped: false)
    desc.storageMode = .shared
    desc.usage = .renderTarget
    guard let tex = mesh.device.makeTexture(descriptor: desc) else { throw PreviewError("No endpoint target") }
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = tex
    pass.colorAttachments[0].storeAction = .store
    try mesh.presentEndpoint(cmd, pass: pass, pair: saved, edition: film.edition, overlay: false, hijack: false)
    cmd.commit()
    cmd.waitUntilCompleted()
    var bytes = [UInt8](repeating: 0, count: 640*360*4)
    bytes.withUnsafeMutableBytes {
        tex.getBytes($0.baseAddress!, bytesPerRow: 640 * 4, from: MTLRegionMake2D(0,0,640,360), mipmapLevel: 0)
    }
    mesh.showInterpolatedFrame = false
    mesh.interpolate = false
    let real = try frame(105 + 4*dt)
    try check(cmd.status == .completed && bytes == real.output && bytes != mid.output &&
              mid.canvasClean == real.canvasClean, "endpoint presentation, midpoint or source separation")
    try check(identical(control, try frame(105)), "disable")
    print("PASS: \(count) comparisons, 6 cuts, orbit, hold, resize, temporal guides, HUD isolation, fallback and exact restore")
    if profile { try profileInterpolation(film, mesh) }
    print("MetalFX interpolation passed | \(film.edition) | offscreen only")
}

private func profileInterpolation(_ film: FilmRenderer, _ mesh: FilmMeshRenderer) throws {
    for (height, limit) in [(720,720), (1080,1080), (1440,1080), (1440,1440)] {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: height*16/9,
                                                          height: height, mipmapped: false)
        d.storageMode = .private
        d.usage = .renderTarget
        guard let target = mesh.device.makeTexture(descriptor: d) else { throw PreviewError("No interpolation target") }
        for t: Double in [105, 250] {
            mesh.renderHeightLimit = limit
            mesh.interpolate = true
            var values: [Double] = []
            for i in -3..<21 {
                let ms = try autoreleasepool {
                    try film.renderFilmRasterAndWait(to: target, filmSeconds: t + Double(i) / 60).gpuMilliseconds
                }
                if i >= 0 {
                    guard ms > 0, mesh.interpolation?.pair != nil, mesh.lastFrameResolution?.height == limit else {
                        throw PreviewError("Lost interpolation profile route")
                    }
                    values.append(ms)
                }
            }
            values.sort()
            print(String(format: "%.0f s | %dp → %dp | real + midpoint, 21 GPU p50 %.3f p95 %.3f max %.3f ms",
                         t, limit, height, values[10], values[19], values[20]))
        }
    }
}
