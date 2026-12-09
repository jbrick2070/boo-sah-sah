import Foundation
import CryptoKit

enum PlayerSpatialFrame { case off, fallback(String), encoded }

// Owned by the main thread. Old command completions cannot replace a newer
// submission or survive a seek. An encoded command can still fail on the GPU.
struct RayPlayerStatus {
    struct Submission {
        fileprivate let serial: UInt64, epoch: UInt64, sample: UInt64, timeline: UInt64
        fileprivate let pathLevel: Int
        fileprivate let spatial: Bool
    }
    private var serial: UInt64 = 0, epoch: UInt64 = 0
    private var lastTimeline: UInt64?, pending: UInt64?, lastCompleted: Submission?
    private(set) var pathMessage = "Waiting for a submitted frame."
    private(set) var spatialMessage="Waiting for a submitted frame."
    private var earlierSpatial:Submission?
    var spatialDescription:String {
        guard let old=earlierSpatial,!spatialMessage.hasPrefix("GPU completed"),spatialMessage != "Off." else {return spatialMessage}
        return spatialMessage+" Earlier spatial resolve completed at sample "+String(old.sample)+" on this timeline."
    }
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
        earlierSpatial=nil;spatialMessage="Waiting for a submitted frame after a seek or mode change."
        lastMarked=nil; pathMessage="Waiting for a submitted frame after a seek or mode change."
        message = "Waiting for a film frame after seek."
    }
    mutating func submit(sample: UInt64, timeline: UInt64?, encoded: Bool, detail: String, pathLevel: Int = 0, spatial:PlayerSpatialFrame = .off) -> Submission? {
        if timeline != lastTimeline { reset(); lastTimeline = timeline }
        serial &+= 1; pending = nil
        var spatialEncoded=false
        switch spatial {
        case .off:spatialMessage="Off.";earlierSpatial=nil
        case let .fallback(reason):spatialMessage=reason
        case .encoded:
            spatialEncoded=encoded && timeline != nil
            spatialMessage=spatialEncoded ? "Original spatial resolve encoded at sample "+String(sample)+". Awaiting GPU completion." : "No submitted source spatial resolve."
        }
        pathMessage = pathLevel == 0 ? "Off." : detail
        guard encoded, let timeline else { message = detail; return nil }
        if pathLevel > 0 { pathMessage="Encoded with path level \(pathLevel) at sample \(sample). Awaiting GPU completion." }
        pending = serial
        message = "Encoded at sample \(sample), timeline \(timeline). Awaiting GPU completion. Scene geometry is partial."
        return Submission(serial:serial,epoch:epoch,sample:sample,timeline:timeline,pathLevel:pathLevel,spatial:spatialEncoded)
    }
    mutating func finish(_ token: Submission?, error: String?, pathMarker: Int? = nil) {
        guard let token, token.epoch == epoch, token.timeline == lastTimeline else { return }
        if error == nil, lastCompleted.map({ $0.serial < token.serial }) ?? true { lastCompleted = token }
        if error == nil, token.pathLevel == 3, pathMarker == 1, lastMarked.map({ $0.serial < token.serial }) ?? true { lastMarked=token }
        if token.spatial && error == nil && (earlierSpatial.map{$0.serial<token.serial} ?? true) {earlierSpatial=token}
        guard token.serial == pending else { return }
        if token.spatial {
            if let error {spatialMessage="Source spatial resolve command failed at sample "+String(token.sample)+". "+error}
            else {spatialMessage="GPU completed the original spatial resolve at sample "+String(token.sample)+", timeline "+String(token.timeline)+". Authored ray surfaces only. No temporal accumulation or presentation evidence."}
        }
        pending = nil
        if token.pathLevel > 0 {
            if let error { pathMessage="Path command failed. \(error)" }
            else if token.pathLevel == 3 && pathMarker == 1 { pathMessage="GPU completed original High diffuse path shading at sample \(token.sample), timeline \(token.timeline); four-path marker confirmed. Scene geometry is partial. The path marker does not establish denoising or presentation." }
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


func spatialRequested(_ env:[String:String])->Bool {
    env["BOO_USE_BUNDLED_RESOLVE"]=="1" || !(env["BOO_ORIGINAL_RAY_RESOLVE_DIR"] ?? "").isEmpty
}

func playerSpatialFrame(_ env:[String:String],encoded:Bool,rayEncoded:Bool,detail:String,rayDetail:String)->PlayerSpatialFrame {
    guard spatialRequested(env) else {return .off}
    guard !(env["BOO_ORIGINAL_RAY_RESOLVE_DIR"] ?? "").isEmpty else {
        return .fallback("Source spatial resolve unavailable. No verified resolve payload selected. "+(rayEncoded ? "Fully lit original rays retained." : "No original ray resolve executed."))
    }
    if encoded && rayEncoded {return .encoded}
    return .fallback(rayEncoded ? "Fully lit original ray fallback. "+detail : "No source ray resolve on this frame. "+rayDetail)
}

// An explicitly supplied external directory takes precedence. Bundled resources
// also need the normal ray opt-ins and all three signed package manifest entries.
func configureBundledResolve(_ resources:URL,env:[String:String]) {
    guard env["BOO_USE_BUNDLED_RESOLVE"]=="1",env["BOO_USE_BUNDLED_ORIGINAL"]=="1",env["BOO_ALLOW_PARTIAL_RAY_SCENE"]=="1",
          (env["BOO_ORIGINAL_RAY_RESOLVE_DIR"] ?? "").isEmpty else {return}
    struct Entry:Decodable {let bytes:Int,sha256:String}
    struct Manifest:Decodable {let optional_resolve_shaders:[String:Entry]}
    let dir=resources.appendingPathComponent("original-resolve-shaders",isDirectory:true)
    let names=["history.metallib","bindings.json","translation.json"]
    do {
        let manifest=try JSONDecoder().decode(Manifest.self,from:Data(contentsOf:resources.appendingPathComponent("asset-manifest.json")))
        guard Set(manifest.optional_resolve_shaders.keys)==Set(names),
              try dir.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink != true else {return}
        for name in names {
            let url=dir.appendingPathComponent(name)
            let v=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
            guard v.isRegularFile==true,v.isSymbolicLink != true,let entry=manifest.optional_resolve_shaders[name] else {return}
            let bytes=try Data(contentsOf:url)
            guard entry.bytes==bytes.count,SHA256.hash(data:bytes).map({ String(format:"%02x",$0) }).joined()==entry.sha256 else {return}
        }
        setenv("BOO_ORIGINAL_RAY_RESOLVE_DIR",dir.path,1)
    } catch {return}
}
