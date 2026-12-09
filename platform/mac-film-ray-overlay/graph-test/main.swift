import Foundation
import Metal
struct PreviewError: Error, CustomStringConvertible { let description: String; init(_ text: String) { description = text } }

let args = CommandLine.arguments
guard args.count >= 3, let model = ProcessInfo.processInfo.environment["BOO_DIRECTOR_MODEL"],
      ProcessInfo.processInfo.environment["BOO_ORIGINAL_RAY_DIR"] != nil,
      ProcessInfo.processInfo.environment["BOO_ALLOW_PARTIAL_RAY_SCENE"] == "1" else {
    throw PreviewError("The guarded ray graph test requires its model and explicit partial scene.")
}
let library = URL(fileURLWithPath: args[1]), assets = URL(fileURLWithPath: args[2])
let graph = try TaipeiPipeline(libraryURL: library, useNeuralCaustics: false, assetRoot: assets)
let director = try FilmLiveScene(cuePath: assets.appendingPathComponent("cues/film_360s.json").path, modelPath: model)
let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 320, height: 180, mipmapped: false)
desc.usage = [.renderTarget,.shaderRead]; desc.storageMode = .shared
guard let target = graph.device.makeTexture(descriptor: desc) else { throw PreviewError("No offscreen graph target") }
func pixels() -> [UInt8] {
    var p = [UInt8](repeating: 0, count: 320*180*4)
    target.getBytes(&p,bytesPerRow: 320*4,from: MTLRegionMake2D(0,0,320,180),mipmapLevel: 0)
    return p
}
func render(_ seconds: Int, _ seq: UInt64, _ live: FilmLiveSceneResult?) throws -> [UInt8] {
    _ = try graph.renderAndWait(to: target, seconds: Float(seconds), showParticles: false,
                                filmSample: Int64(seconds)*48000, filmTimeline: seq, liveScene: live)
    return pixels()
}
for (seconds,seq) in [(105,UInt64(1)), (250,UInt64(2)), (105,UInt64(3))] {
    let frame = UInt64(seconds)*48000
    director.beginSeek(seq)
    let onSeek = director.updateFrame(frame,timelineSequence: seq,timingValid: true,dtSeconds: 0.016,paused: true,
                                     muted: true,reducedFlash: false,midnight: false,hasBands: false,
                                     bands: FilmAudioBandSnapshot(),width: 320,height: 180,motionScale: 1,
                                     quality: 1,effectsDetail: 1,scalarTensor: true)
    guard onSeek.valid.boolValue, onSeek.seeking.boolValue else { throw PreviewError("Seek input unavailable") }
    let baseline = try render(seconds,seq,onSeek)
    guard !graph.originalRayEncoded else { throw PreviewError("Ray pass encoded during seek") }
    var same = onSeek; same.seeking = false
    let until = Date().addingTimeInterval(20)
    var actual = baseline
    repeat {
        actual = try render(seconds,seq,same)
        if graph.originalRayEncoded { break }
        Thread.sleep(forTimeInterval: 0.01)
    } while Date() < until
    guard graph.originalRayEncoded, graph.originalRayStatus.contains("partial") else {
        throw PreviewError("Exact ray graph did not encode at \(seconds)s: \(graph.originalRayStatus)")
    }
    let changed = stride(from: 0, to: actual.count, by: 4).filter { i in
        (0..<3).contains { actual[i+$0] != baseline[i+$0] }
    }.count
    guard changed > 8 else { throw PreviewError("Original RT did not reach final graph output") }
    if seq == 1 {
        let subsequent = frame + 800 // one 60 Hz frame at 48 kHz
        let upcoming = director.updateFrame(subsequent,timelineSequence:seq,timingValid:true,dtSeconds:1.0/60,paused:false,
            muted:true,reducedFlash:false,midnight:false,hasBands:false,bands:FilmAudioBandSnapshot(),
            width:320,height:180,motionScale:1,quality:1,effectsDetail:1,scalarTensor:true)
        guard upcoming.valid.boolValue && !upcoming.seeking.boolValue else { throw PreviewError("Invalid upcoming film frame") }
        let gate = FilmSharedCamera()
        var anchor = onSeek, future = upcoming, scratch = FilmSharedCameraSnapshot(), validated = FilmSharedCameraSnapshot()
        try gate.resolve(&anchor,frame:frame,timeline:seq,width:320,height:180,out:&scratch)
        try gate.resolve(&future,frame:subsequent,timeline:seq,width:320,height:180,out:&validated)
        let until = Date().addingTimeInterval(20)
        while !graph.prefetchOriginalRay(sample:Int64(subsequent),timeline:seq,live:future,camera:validated) {
            guard Date() < until else { throw PreviewError("Validated future ray scene did not become ready") }
            Thread.sleep(forTimeInterval:0.01)
        }
        _ = try graph.renderAndWait(to:target,seconds:Float(Double(subsequent)/48000),showParticles:false,
            filmSample:Int64(subsequent),filmTimeline:seq,liveScene:future)
        guard graph.originalRayEncoded else { throw PreviewError("Prepared future scene missed its first presentation") }
        print("Complete offscreen graph accepted a prefetched exact next-frame scene at its first presentation")
    }
    let counts = graph.originalRayStatus
    _ = try render(seconds,seq,nil)
    guard !graph.originalRayEncoded else { throw PreviewError("Ray pass used missing timing/camera") }
    print("Complete offscreen graph \(seconds)s, changed final pixels \(changed)/57600, \(counts)")
}
// The ray shader has not been wired to these light buffers. Requesting both
// modes must retain the exact practically-lit raster frame and report fallback.
let rayDirectory=ProcessInfo.processInfo.environment["BOO_ORIGINAL_RAY_DIR"]!
setenv("BOO_ORIGINAL_PRACTICAL_LIGHTS","1",1)
let litRay=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
unsetenv("BOO_ORIGINAL_RAY_DIR")
let litRaster=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
setenv("BOO_ORIGINAL_RAY_DIR",rayDirectory,1);unsetenv("BOO_ORIGINAL_PRACTICAL_LIGHTS")
let seq:UInt64=4,frame:UInt64=250*48000
director.beginSeek(seq)
var live=director.updateFrame(frame,timelineSequence:seq,timingValid:true,dtSeconds:0.016,paused:true,muted:true,reducedFlash:false,midnight:false,hasBands:false,bands:FilmAudioBandSnapshot(),width:320,height:180,motionScale:1,quality:1,effectsDetail:1,scalarTensor:true)
guard live.valid.boolValue && live.seeking.boolValue else {throw PreviewError("Practical ray control input unavailable")}
let seekAnchor=live
_ = try litRaster.renderAndWait(to:target,seconds:250,showParticles:false,filmSample:Int64(frame),filmTimeline:seq,liveScene:seekAnchor)
_ = try litRay.renderAndWait(to:target,seconds:250,showParticles:false,filmSample:Int64(frame),filmTimeline:seq,liveScene:seekAnchor)
live.seeking=false
_ = try litRaster.renderAndWait(to:target,seconds:250,showParticles:false,filmSample:Int64(frame),filmTimeline:seq,liveScene:live)
let expectedLit=pixels()
_ = try litRay.renderAndWait(to:target,seconds:250,showParticles:false,filmSample:Int64(frame),filmTimeline:seq,liveScene:live)
guard !litRay.originalRayEncoded,litRay.originalRayStatus.contains("source practical lights unavailable"),litRay.originalOpaqueStatus.contains("practical lights active"),pixels()==expectedLit else {throw PreviewError("Ray did not preserve practically-lit source raster: \(litRay.originalRayStatus)")}
let gate=FilmSharedCamera();var snapshot=FilmSharedCameraSnapshot(),anchor=seekAnchor
try gate.resolve(&anchor,frame:frame,timeline:seq,width:320,height:180,out:&snapshot)
try gate.resolve(&live,frame:frame,timeline:seq,width:320,height:180,out:&snapshot)
guard !litRay.prefetchOriginalRay(sample:Int64(frame),timeline:seq,live:live,camera:snapshot) else {throw PreviewError("Practical light ray prefetch should fail closed")}
print("PASS practical lights block ray replacement and preserve exact raster HDR output")
// Original facades are raster-only in the source. Verify their prepass remains
// visible when the guarded ray pass later shades underlying authored geometry.
unsetenv("BOO_ORIGINAL_RAY_DIR");unsetenv("BOO_ORIGINAL_FACADES")
let noFacade=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
setenv("BOO_ORIGINAL_FACADES","1",1)
let rasterFacade=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
setenv("BOO_ORIGINAL_RAY_DIR",rayDirectory,1)
let rayFacade=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
unsetenv("BOO_ORIGINAL_FACADES")
let facadeSeq:UInt64=5;director.beginSeek(facadeSeq)
var facadeLive=director.updateFrame(frame,timelineSequence:facadeSeq,timingValid:true,dtSeconds:0.016,paused:true,muted:true,reducedFlash:false,midnight:false,hasBands:false,bands:FilmAudioBandSnapshot(),width:320,height:180,motionScale:1,quality:1,effectsDetail:1,scalarTensor:true)
guard facadeLive.valid.boolValue && facadeLive.seeking.boolValue else {throw PreviewError("Facade ray seek anchor unavailable")}
for g in [noFacade,rasterFacade,rayFacade] { _ = try g.renderAndWait(to:target,seconds:250,showParticles:false,filmSample:Int64(frame),filmTimeline:facadeSeq,liveScene:facadeLive) }
facadeLive.seeking=false
_ = try noFacade.renderAndWait(to:target,seconds:250,showParticles:false,filmSample:Int64(frame),filmTimeline:facadeSeq,liveScene:facadeLive);let unmarked=pixels()
_ = try rasterFacade.renderAndWait(to:target,seconds:250,showParticles:false,filmSample:Int64(frame),filmTimeline:facadeSeq,liveScene:facadeLive);let marked=pixels()
guard rasterFacade.originalFacadeStatus.hasPrefix("Encoded") else {throw PreviewError("Source facade control unavailable")}
let untilFacade=Date().addingTimeInterval(20);var rayMarked=[UInt8]()
repeat {
    _ = try rayFacade.renderAndWait(to:target,seconds:250,showParticles:false,filmSample:Int64(frame),filmTimeline:facadeSeq,liveScene:facadeLive);rayMarked=pixels()
    if rayFacade.originalRayEncoded {break};Thread.sleep(forTimeInterval:0.01)
} while Date()<untilFacade
guard rayFacade.originalRayEncoded,rayFacade.originalFacadeStatus.hasPrefix("Encoded") else {throw PreviewError("Ray and facade graph did not both encode: \(rayFacade.originalRayStatus); \(rayFacade.originalFacadeStatus)")}
var mask=0,preserved=0
for i in stride(from:0,to:marked.count,by:4) {
    let signal=(0..<3).reduce(0){$0+abs(Int(marked[i+$1])-Int(unmarked[i+$1]))}
    if signal<15 {continue};mask+=1
    let toMarked=(0..<3).reduce(0){$0+abs(Int(rayMarked[i+$1])-Int(marked[i+$1]))}
    let toUnmarked=(0..<3).reduce(0){$0+abs(Int(rayMarked[i+$1])-Int(unmarked[i+$1]))}
    if toMarked<toUnmarked {preserved+=1}
}
guard mask>10 && preserved>10 else {throw PreviewError("Original facade signal did not persist with ray shading (\(preserved)/\(mask))")}
print("PASS original ray plus source facade: \(preserved)/\(mask) facade-signal pixels remain closer to raster facade control")
// Motion is raster-primary but its source solid packets must also be present
// in the exact ray scene. A failed raster preparation must never leave ghost
// ray-only boats and buoys.
setenv("BOO_ORIGINAL_CITY_MOTION","1",1);setenv("BOO_ORIGINAL_FACADES","1",1)
let motionRay=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
unsetenv("BOO_ORIGINAL_RAY_DIR")
let motionRaster=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
unsetenv("BOO_ORIGINAL_CITY_MOTION")
let baseRaster=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
setenv("BOO_ORIGINAL_RAY_DIR",rayDirectory,1);unsetenv("BOO_ORIGINAL_FACADES")
for (seconds,sequence) in [(105,UInt64(6)),(250,UInt64(7))] {
    let sample=UInt64(seconds*48000);director.beginSeek(sequence)
    var state=director.updateFrame(sample,timelineSequence:sequence,timingValid:true,dtSeconds:0.016,paused:true,muted:true,reducedFlash:false,midnight:false,hasBands:false,bands:FilmAudioBandSnapshot(),width:320,height:180,motionScale:1,quality:1,effectsDetail:1,scalarTensor:true)
    guard state.valid.boolValue && state.seeking.boolValue else {throw PreviewError("City-motion ray seek unavailable")}
    for g in [motionRay,motionRaster,baseRaster] { _ = try g.renderAndWait(to:target,seconds:Float(seconds),showParticles:false,filmSample:Int64(sample),filmTimeline:sequence,liveScene:state) }
    guard !motionRay.originalRayEncoded else {throw PreviewError("Motion ray encoded during seek")}
    state.seeking=false
    _ = try motionRaster.renderAndWait(to:target,seconds:Float(seconds),showParticles:false,filmSample:Int64(sample),filmTimeline:sequence,liveScene:state);let expectedMotion=pixels()
    _ = try baseRaster.renderAndWait(to:target,seconds:Float(seconds),showParticles:false,filmSample:Int64(sample),filmTimeline:sequence,liveScene:state);let expectedBase=pixels()
    let end=Date().addingTimeInterval(20);var combined=[UInt8]()
    repeat {
        _ = try motionRay.renderAndWait(to:target,seconds:Float(seconds),showParticles:false,filmSample:Int64(sample),filmTimeline:sequence,liveScene:state);combined=pixels()
        if motionRay.originalRayEncoded {break};Thread.sleep(forTimeInterval:0.01)
    } while Date()<end
    guard motionRay.originalRayEncoded,motionRay.originalRayStatus.contains("vessel/buoy") else {throw PreviewError("Combined motion ray not ready: \(motionRay.originalRayStatus)")}
    if seconds==250 {
        guard motionRay.originalCityMotionSolidPackets==23,motionRay.originalCityMotionStatus.hasPrefix("Encoded") else {throw PreviewError("Source motion solids missing")}
        var mask=0,preserved=0
        for i in stride(from:0,to:combined.count,by:4) {
            let signal=(0..<3).reduce(0){$0+abs(Int(expectedMotion[i+$1])-Int(expectedBase[i+$1]))}
            if signal<15 {continue};mask+=1
            let a=(0..<3).reduce(0){$0+abs(Int(combined[i+$1])-Int(expectedMotion[i+$1]))}
            let b=(0..<3).reduce(0){$0+abs(Int(combined[i+$1])-Int(expectedBase[i+$1]))}
            if a<b {preserved+=1}
        }
        guard mask>10 && preserved>10 else {throw PreviewError("Motion signal not preserved with rays (\(preserved)/\(mask))")}
        print("PASS city motion plus original rays: \(preserved)/\(mask) motion-signal pixels preserved; 23 solid source packets")
        motionRay.failCityMotionForTesting=true
        _ = try motionRay.renderAndWait(to:target,seconds:250,showParticles:false,filmSample:Int64(sample),filmTimeline:sequence,liveScene:state)
        guard !motionRay.originalRayEncoded,motionRay.originalCityMotionSolidPackets==0,motionRay.originalCityMotionStatus.hasPrefix("Fallback"),motionRay.originalRayStatus.contains("raster preparation failed"),pixels()==expectedBase else {throw PreviewError("Motion failure did not fail closed: \(motionRay.originalRayStatus)")}
        motionRay.failCityMotionForTesting=false
        let recovery=Date().addingTimeInterval(20)
        repeat {
            _ = try motionRay.renderAndWait(to:target,seconds:250,showParticles:false,filmSample:Int64(sample),filmTimeline:sequence,liveScene:state)
            if motionRay.originalRayEncoded {break};Thread.sleep(forTimeInterval:0.01)
        } while Date()<recovery
        guard motionRay.originalRayEncoded,motionRay.originalCityMotionSolidPackets==23 else {throw PreviewError("Motion ray did not recover: \(motionRay.originalRayStatus)")}
        guard motionRay.setOriginalPathLevel(1) else {throw PreviewError("Low path setting unavailable")}
        let pathDeadline=Date().addingTimeInterval(20)
        repeat {
            _ = try motionRay.renderAndWait(to:target,seconds:250,showParticles:false,filmSample:Int64(sample),filmTimeline:sequence,liveScene:state)
            if motionRay.originalRayEncoded {break};Thread.sleep(forTimeInterval:0.01)
        } while Date()<pathDeadline
        guard motionRay.originalRayEncoded,motionRay.originalPathEvidence == nil,motionRay.originalCityMotionSolidPackets==23 else {throw PreviewError("Motion plus low path did not encode: \(motionRay.originalRayStatus)")}
        print("PASS city motion plus low path setting: GPU-completed graph encoded with 23 matching solid packets; no path-query receipt at low")
    } else if motionRay.originalCityMotionSolidPackets != 0 {throw PreviewError("Inactive motion produced solids")}
}
print("PASS city-motion ray seek, inactive state, raster failure rollback and recovery")
// Explicit city shading uses exactly the source city raster's packet selection.
setenv("BOO_ORIGINAL_CITY","1",1);setenv("BOO_ORIGINAL_CITY_RAYS","1",1)
setenv("BOO_ORIGINAL_FACADES","1",1);setenv("BOO_ORIGINAL_CITY_MOTION","1",1)
let cityRay=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
unsetenv("BOO_ORIGINAL_CITY_RAYS")
let cityBaseRay=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
unsetenv("BOO_ORIGINAL_RAY_DIR")
let cityRaster=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
unsetenv("BOO_ORIGINAL_FACADES")
let cityNoFacade=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
setenv("BOO_ORIGINAL_FACADES","1",1);unsetenv("BOO_ORIGINAL_CITY_MOTION")
let cityNoMotion=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
setenv("BOO_ORIGINAL_RAY_DIR",rayDirectory,1);unsetenv("BOO_ORIGINAL_CITY");unsetenv("BOO_ORIGINAL_FACADES")
for (seconds,sequence) in [(105,UInt64(8)),(250,UInt64(9))] {
    let sample=UInt64(seconds*48000);director.beginSeek(sequence)
    var state=director.updateFrame(sample,timelineSequence:sequence,timingValid:true,dtSeconds:0.016,paused:true,muted:true,reducedFlash:false,midnight:false,hasBands:false,bands:FilmAudioBandSnapshot(),width:320,height:180,motionScale:1,quality:1,effectsDetail:1,scalarTensor:true)
    for g in [cityRay,cityBaseRay,cityRaster,cityNoFacade,cityNoMotion] { _ = try g.renderAndWait(to:target,seconds:Float(seconds),showParticles:false,filmSample:Int64(sample),filmTimeline:sequence,liveScene:state) }
    guard !cityRay.originalRayEncoded else {throw PreviewError("City ray encoded during seek")}
    state.seeking=false
    _ = try cityRaster.renderAndWait(to:target,seconds:Float(seconds),showParticles:false,filmSample:Int64(sample),filmTimeline:sequence,liveScene:state);let raster=pixels()
    func ready(_ g:TaipeiPipeline) throws -> [UInt8] {
        let deadline=Date().addingTimeInterval(20)
        repeat {
            _ = try g.renderAndWait(to:target,seconds:Float(seconds),showParticles:false,filmSample:Int64(sample),filmTimeline:sequence,liveScene:state)
            if g.originalRayEncoded {return pixels()};Thread.sleep(forTimeInterval:0.01)
        } while Date()<deadline
        throw PreviewError("City ray not ready: \(g.originalRayStatus)")
    }
    let base=try ready(cityBaseRay);let shaded=try ready(cityRay)
    let changed=stride(from:0,to:shaded.count,by:4).filter { i in (0..<3).contains { shaded[i+$0] != base[i+$0] } }.count
    guard cityRay.originalRayCityStatus.hasPrefix("Encoded"),cityRay.originalCityPackets>0,changed>8 else {throw PreviewError("City ray produced no source output: \(cityRay.originalRayCityStatus), \(changed) pixels")}
    print("PASS city rays \(seconds)s: \(cityRay.originalRayCityStatus), \(changed) changed final pixels")
    if seconds==250 {
        for (label,control) in [("facades",cityNoFacade),("motion",cityNoMotion)] {
            _ = try control.renderAndWait(to:target,seconds:250,showParticles:false,filmSample:Int64(sample),filmTimeline:sequence,liveScene:state)
            let absent=pixels();var signal=0,preserved=0
            for i in stride(from:0,to:shaded.count,by:4) {
                let delta=(0..<3).reduce(0){$0+abs(Int(raster[i+$1])-Int(absent[i+$1]))}
                if delta<15 {continue};signal+=1
                let a=(0..<3).reduce(0){$0+abs(Int(shaded[i+$1])-Int(raster[i+$1]))}
                let b=(0..<3).reduce(0){$0+abs(Int(shaded[i+$1])-Int(absent[i+$1]))}
                if a<b {preserved+=1}
            }
            guard signal>10 && preserved*10>=signal*9 else {throw PreviewError("City rays did not preserve \(label): \(preserved)/\(signal)")}
            print("PASS city rays preserve \(label) signal: \(preserved)/\(signal) pixels")
        }
    }
    cityRay.failRayCityCountForTesting=true
    _ = try cityRay.renderAndWait(to:target,seconds:Float(seconds),showParticles:false,filmSample:Int64(sample),filmTimeline:sequence,liveScene:state)
    guard !cityRay.originalRayEncoded,cityRay.originalRayCityStatus.contains("selections differ"),pixels()==raster else {throw PreviewError("City selection mismatch did not preserve raster: \(cityRay.originalRayCityStatus)")}
    cityRay.failRayCityCountForTesting=false
    _ = try ready(cityRay)
}
print("PASS city ray exact selection, seek, mismatch fallback and recovery")
if let resolveDir=ProcessInfo.processInfo.environment["BOO_TEST_CITY_RESOLVE_DIR"], !resolveDir.isEmpty {
    setenv("BOO_ORIGINAL_CITY","1",1);setenv("BOO_ORIGINAL_CITY_RAYS","1",1);setenv("BOO_ORIGINAL_RAY_RESOLVE_DIR",resolveDir,1)
    let resolvedCity=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
    unsetenv("BOO_ORIGINAL_CITY");unsetenv("BOO_ORIGINAL_CITY_RAYS");unsetenv("BOO_ORIGINAL_RAY_RESOLVE_DIR")
    let sample=UInt64(250*48000),sequence=UInt64(10);director.beginSeek(sequence)
    var state=director.updateFrame(sample,timelineSequence:sequence,timingValid:true,dtSeconds:0.016,paused:true,muted:true,reducedFlash:false,midnight:false,hasBands:false,bands:FilmAudioBandSnapshot(),width:320,height:180,motionScale:1,quality:1,effectsDetail:1,scalarTensor:true)
    _ = try resolvedCity.renderAndWait(to:target,seconds:250,showParticles:false,filmSample:Int64(sample),filmTimeline:sequence,liveScene:state)
    state.seeking=false;let deadline=Date().addingTimeInterval(20)
    repeat {
        _ = try resolvedCity.renderAndWait(to:target,seconds:250,showParticles:false,filmSample:Int64(sample),filmTimeline:sequence,liveScene:state)
        if resolvedCity.originalRayEncoded && resolvedCity.sourceSpatialEncoded {break};Thread.sleep(forTimeInterval:0.01)
    } while Date()<deadline
    guard resolvedCity.originalRayEncoded,resolvedCity.sourceSpatialEncoded,resolvedCity.originalRayCityStatus.hasPrefix("Encoded") else {throw PreviewError("City plus source spatial resolve failed: \(resolvedCity.originalRayCityStatus); \(resolvedCity.sourceResolveStatus)")}
    print("PASS source city rays plus spatial resolve: \(resolvedCity.originalRayCityStatus)")
}
print("PASS guarded graph seek, exact-frame publication, HDR presentation, missing-live fallback and backward seek")

// Inactive routes must clear per-frame controls even immediately after a real source draw.
let opaqueStatusGraph=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:true,assetRoot:assets)
func verifyOpaqueStatus(_ seconds:Float,_ mesh:Bool,_ expected:String)throws {
    _=try opaqueStatusGraph.renderAndWait(to:target,seconds:seconds,showMesh:mesh)
    guard opaqueStatusGraph.originalOpaqueStatus.hasPrefix(expected) else {
        throw PreviewError("Stale source opaque status: "+opaqueStatusGraph.originalOpaqueStatus)
    }
}
try verifyOpaqueStatus(250,true,"Encoded:")
try verifyOpaqueStatus(298,true,"Inactive: orbital")
try verifyOpaqueStatus(250,true,"Encoded:")
try verifyOpaqueStatus(250,false,"Inactive: mesh rendering disabled")
try verifyOpaqueStatus(250,true,"Encoded:")
print("PASS opaque status is current across orbital, disabled mesh and restored source draws")
