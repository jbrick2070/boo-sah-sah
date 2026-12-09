import Foundation

// Owned by the main thread. Old command completions cannot replace a newer
// submission or survive a seek. An encoded command can still fail on the GPU.
struct RayPlayerStatus {
    struct Submission {
        fileprivate let serial: UInt64, epoch: UInt64, sample: UInt64, timeline: UInt64
        fileprivate let pathLevel: Int
    }
    private var serial: UInt64 = 0, epoch: UInt64 = 0
    private var lastTimeline: UInt64?, pending: UInt64?, lastCompleted: Submission?
    private(set) var pathMessage = "Waiting for a submitted frame."
    private var lastMarked: Submission?
    var pathDescription: String {
        guard let lastMarked, !pathMessage.contains("four-path marker confirmed") else { return pathMessage }
        return pathMessage + " Earlier four-path marker confirmed at sample \(lastMarked.sample) on this timeline."
    }
    private(set) var message = "Waiting for a film frame."
    var description: String {
        guard let lastCompleted, !message.hasPrefix("GPU completed") else { return message }
        return message + " Earlier ray command completed at sample \(lastCompleted.sample) on this timeline."
    }
    mutating func reset() {
        epoch &+= 1; pending = nil; lastTimeline = nil; lastCompleted = nil
        lastMarked=nil; pathMessage="Waiting for a submitted frame after a seek or mode change."
        message = "Waiting for a film frame after seek."
    }
    mutating func submit(sample: UInt64, timeline: UInt64?, encoded: Bool, detail: String, pathLevel: Int = 0) -> Submission? {
        if timeline != lastTimeline { reset(); lastTimeline = timeline }
        serial &+= 1; pending = nil
        pathMessage = pathLevel == 0 ? "Off." : detail
        guard encoded, let timeline else { message = detail; return nil }
        if pathLevel > 0 { pathMessage="Encoded with path level \(pathLevel) at sample \(sample). Awaiting GPU completion." }
        pending = serial
        message = "Encoded at sample \(sample), timeline \(timeline). Awaiting GPU completion. Scene geometry is partial."
        return Submission(serial:serial,epoch:epoch,sample:sample,timeline:timeline,pathLevel:pathLevel)
    }
    mutating func finish(_ token: Submission?, error: String?, pathMarker: Int? = nil) {
        guard let token, token.epoch == epoch, token.timeline == lastTimeline else { return }
        if error == nil, lastCompleted.map({ $0.serial < token.serial }) ?? true { lastCompleted = token }
        if error == nil, token.pathLevel == 3, pathMarker == 1, lastMarked.map({ $0.serial < token.serial }) ?? true { lastMarked=token }
        guard token.serial == pending else { return }
        pending = nil
        if token.pathLevel > 0 {
            if let error { pathMessage="Path command failed. \(error)" }
            else if token.pathLevel == 3 && pathMarker == 1 { pathMessage="GPU completed original High diffuse path shading at sample \(token.sample), timeline \(token.timeline); four-path marker confirmed. Scene geometry is partial. No denoising or presentation evidence." }
            else if token.pathLevel == 3 { pathMessage="GPU completed the High draw at sample \(token.sample). The sparse four-path marker was not confirmed; path execution is unverified." }
            else { pathMessage="GPU completed the original draw with path level \(token.pathLevel) at sample \(token.sample). Per-pixel path execution is unverified at this level." }
        }
        if let error { message = "GPU command failed at sample \(token.sample), timeline \(token.timeline). \(error)"; return }
        message = "GPU completed the command containing the original ray draw at sample \(token.sample), timeline \(token.timeline). Authored opaque surfaces only. Scene geometry is partial. Presentation is unverified."
    }
}

// Bundled rays accompany the explicit raster selection. Keep external
// overrides intact and leave the raster path available if resources are absent.
func configureBundledRayShaders(_ resources: URL, env: [String:String]) {
    guard env["BOO_USE_BUNDLED_ORIGINAL"] == "1", env["BOO_ALLOW_PARTIAL_RAY_SCENE"] == "1",
          (env["BOO_ORIGINAL_RAY_DIR"] ?? "").isEmpty else { return }
    let dir = resources.appendingPathComponent("original-ray-shaders",isDirectory:true)
    guard ["PSRay.metallib","slots.json"].allSatisfy({FileManager.default.fileExists(atPath:dir.appendingPathComponent($0).path)}) else { return }
    setenv("BOO_ORIGINAL_RAY_DIR",dir.path,1)
}

func sourceRayConfiguration(_ env: [String:String], directorEnabled: Bool, graphStatus: String) -> String? {
    guard env["BOO_ALLOW_PARTIAL_RAY_SCENE"] == "1" else { return "Off. Partial scene coverage has not been enabled." }
    guard !(env["BOO_ORIGINAL_OPAQUE_DIR"] ?? "").isEmpty else { return "Raster fallback. No original opaque shader build selected." }
    guard !(env["BOO_ORIGINAL_RAY_DIR"] ?? "").isEmpty else { return "Raster fallback. No ray shader library selected or bundled." }
    guard graphStatus != "Off" else { return "Raster fallback. Original opaque renderer or ray pass unavailable." }
    if graphStatus.hasPrefix("Ray fallback:") && !graphStatus.contains("no validated source scene") { return graphStatus }
    guard env["BOO_ORIGINAL_LIVE_SCENE"] == "1", directorEnabled else { return "Raster fallback. Enable the source live scene and director for exact camera inputs." }
    return nil
}
