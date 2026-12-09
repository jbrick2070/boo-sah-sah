#if BOO_ORIGINAL_RAY_OVERLAY
import Foundation
import Metal
import CryptoKit

extension SourceRayResolve {
    convenience init(queue:MTLCommandQueue,checkedDirectory dir:URL)throws {
        func data(_ name:String)throws->Data {try Data(contentsOf:dir.appendingPathComponent(name))}
        func digest(_ d:Data)->String {SHA256.hash(data:d).map{String(format:"%02x",$0)}.joined()}
        struct Manifest:Decodable {let inputs:[String:String], metallib:String, bindings:String}
        let m=try JSONDecoder().decode(Manifest.self,from:data("translation.json"))
        let binary=try data("history.metallib"),bindings=try data("bindings.json")
        guard m.inputs["m2_mesh.hlsl"]=="9e427b34f2282beb381f6c9aa2d70ee411734185b1e368877c8a0e5f554304c6",
              m.inputs["stages.json"]=="de01d62c327813c96005e47100da07f17390f425bd78c0c1f55d525780c0f930",
              digest(binary)==m.metallib,digest(bindings)==m.bindings else {throw HistoryError("Source resolve shader provenance mismatch")}
        // Use the exact verified in-memory bytes, avoiding a second read of the path.
        try self.init(queue:queue,library:queue.device.makeLibrary(data:binary.withUnsafeBytes { DispatchData(bytes:$0) }))
    }
}

/// Held history requires an explicit owner request. Ordinary player frames remain spatial.
struct SourceRayHold: Equatable {
    let sample:Int64,timeline:UInt64,revision:UInt64
}
final class SourceRayGraphResolve {
    let pass:SourceRayResolve
    var hold:SourceRayHold? {didSet {if oldValue != hold {invalidate()}}}
    private var signature:Data?
    private var revision:UInt64=0
    init(queue:MTLCommandQueue,directory:URL)throws {pass=try SourceRayResolve(queue:queue,checkedDirectory:directory)}
    func invalidate() {signature=nil;pass.invalidate()}
    func plan(live:FilmLiveSceneResult,camera:FilmSharedCameraSnapshot,seconds:Float,level:Int,routeFlags:UInt32)throws->SourceRayFilter {
        guard live.valid.boolValue,!live.seeking.boolValue,live.frame==camera.frame,live.timeline==camera.timeline else {
            invalidate();throw HistoryError("No stationary source ray identity")
        }
        guard let h=hold,h.sample>=0,UInt64(h.sample)==live.frame,h.timeline==live.timeline,level>0 else {invalidate();return .spatial}
        // No hash collision risk. Compare stable fields, including the full source Scene.
        var a=Data()
        func append<T>(_ v:T){var copy=v;withUnsafeBytes(of:&copy){a.append(contentsOf:$0)}}
        append(live.scene.bytes);append(camera.sceneWords);append(camera.camera.eye);append(camera.camera.target);append(camera.camera.up)
        append(camera.camera.fovYRadians);append(camera.camera.reveal);append(camera.camera.pulse);append(camera.camera.shotIndex)
        append(camera.camera.focusDistance);append(camera.camera.focusWeight);append(camera.camera.rasterFocusDistance)
        append(camera.camera.anamorphicWeight);append(camera.camera.insert)
        append(live.quality);append(live.effectsDetail);append(live.motionScale);append(live.irisAngle);append(live.lightTension)
        append(live.spectralShift);append(live.bloom);append(live.cutAccent);append(live.low);append(live.mid);append(live.high)
        append(live.beat);append(live.level);append(live.reducedFlash.boolValue);append(live.midnight.boolValue)
        append(seconds.bitPattern);append(routeFlags);append(level);append(h.revision)
        if a != signature {pass.invalidate();revision &+= 1;signature=a}
        let key=HistoryIdentity(timeline:h.timeline,filmSample:h.sample,viewRevision:revision,sceneRevision:h.revision,mode:UInt32(level))
        return try .held(key,pass.priorSamples(key,width:Int(camera.width),height:Int(camera.height)))
    }
}
#endif
