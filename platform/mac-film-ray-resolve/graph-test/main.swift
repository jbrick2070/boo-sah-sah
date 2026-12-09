import Foundation
import Metal
struct PreviewError:Error,CustomStringConvertible {let description:String;init(_ x:String){description=x}}
let args=CommandLine.arguments,env=ProcessInfo.processInfo.environment
guard args.count>=3,let model=env["BOO_DIRECTOR_MODEL"],let dir=env["BOO_ORIGINAL_RAY_RESOLVE_DIR"] else {throw PreviewError("Missing film shader, model or history directory")}
let scene=URL(fileURLWithPath:args[1]),assets=URL(fileURLWithPath:args[2])
let director=try FilmLiveScene(cuePath:assets.appendingPathComponent("cues/film_360s.json").path,modelPath:model)
let sequence=UInt64(18),seconds=105,frame=UInt64(105*48000)
director.beginSeek(sequence)
let seek=director.updateFrame(frame,timelineSequence:sequence,timingValid:true,dtSeconds:0.016,paused:true,muted:true,reducedFlash:false,midnight:false,hasBands:false,bands:FilmAudioBandSnapshot(),width:320,height:180,motionScale:1,quality:1,effectsDetail:1,scalarTensor:true)
guard seek.valid.boolValue,seek.seeking.boolValue else {throw PreviewError("Invalid fixture seek")}
var live=seek;live.seeking=false
func graph(_ history:String?)throws->TaipeiPipeline {
    if let history {setenv("BOO_ORIGINAL_RAY_RESOLVE_DIR",history,1)} else {unsetenv("BOO_ORIGINAL_RAY_RESOLVE_DIR")}
    return try TaipeiPipeline(libraryURL:scene,useNeuralCaustics:false,assetRoot:assets)
}
func render(_ g:TaipeiPipeline,_ l:FilmLiveSceneResult)throws->[UInt8] {
    let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:320,height:180,mipmapped:false)
    d.usage=[.renderTarget,.shaderRead];d.storageMode = .shared
    let t=g.device.makeTexture(descriptor:d)!
    _=try g.renderAndWait(to:t,seconds:Float(seconds),showParticles:false,filmSample:Int64(l.frame),filmTimeline:l.timeline,liveScene:l)
    var data=[UInt8](repeating:0,count:320*180*4)
    t.getBytes(&data,bytesPerRow:320*4,from:MTLRegionMake2D(0,0,320,180),mipmapLevel:0);return data
}
func ready(_ g:TaipeiPipeline,_ l:FilmLiveSceneResult = live,_ expected:String="")throws->[UInt8] {
    let stop=Date().addingTimeInterval(40)
    repeat {
        let image=try render(g,l)
        if g.originalRayEncoded && (expected.isEmpty || g.sourceResolveStatus.contains(expected)) {return image}
        Thread.sleep(forTimeInterval:0.008)
    } while Date()<stop
    throw PreviewError("Timed out waiting for \(expected). \(g.originalRayStatus) / \(g.sourceResolveStatus)")
}
func changed(_ a:[UInt8],_ b:[UInt8])->Int {stride(from:0,to:a.count,by:4).reduce(0){n,i in n+((0..<3).contains{j in a[i+j] != b[i+j]} ? 1:0)}}
let original=try {let g=try graph(nil);_=try render(g,seek);return try ready(g)}()
try {
    let g=try graph(dir+"/missing");_=try render(g,seek)
    let fallback=try ready(g)
    guard fallback==original,g.sourceResolveStatus.contains("fallback") else {throw PreviewError("Missing resolve changed original ray fallback")}
}()
let g=try graph(dir);_=try render(g,seek)
let spatial=try ready(g,live,"Encoded original spatial")
let filtered=changed(original,spatial)
guard filtered>25 else {throw PreviewError("Spatial graph signal too small: \(filtered)")}
// Simulate a command the render owner has not submitted. A second submission
// must use the ordinary original ray shader without touching the private staging.
let pending=g.queue.makeCommandBuffer()!
let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:320,height:180,mipmapped:false)
desc.usage = .renderTarget
let privateTarget=g.device.makeTexture(descriptor:desc)!,out=MTLRenderPassDescriptor()
out.colorAttachments[0].texture=privateTarget;out.colorAttachments[0].loadAction = .dontCare;out.colorAttachments[0].storeAction = .store
try g.encode(pending,to:out,seconds:Float(seconds),showParticles:false,filmSample:Int64(frame),filmTimeline:sequence,liveScene:live)
guard g.originalRayEncoded,g.sourceResolveStatus.contains("Encoded original spatial") else {throw PreviewError("Held command did not acquire private staging")}
let busyFallback=try render(g,live)
guard g.originalRayEncoded,g.sourceResolveStatus.contains("in flight"),busyFallback==original else {throw PreviewError("Busy split resources failed to preserve fully lit ray fallback")}
g.discardOriginalRayCommand(pending)
guard try ready(g,live,"Encoded original spatial")==spatial else {throw PreviewError("Abandoned private resolve did not recover")}
g.setHeldRayFrame(.init(sample:Int64(frame),timeline:sequence,revision:1))
let one=try ready(g,live,"held-image resolve, sample 1")
let two=try ready(g,live,"held-image resolve, sample 2")
let three=try ready(g,live,"held-image resolve, sample 3")
guard changed(one,two)>20,changed(two,three)>20 else {throw PreviewError("Held sources did not change")}
g.setHeldRayFrame(.init(sample:Int64(frame),timeline:sequence,revision:2))
let reset=try ready(g,live,"held-image resolve, sample 1")
guard reset==one else {throw PreviewError("Held revision failed to reset cleanly")}
_=try render(g,seek);guard !g.originalRayEncoded else {throw PreviewError("Seek encoded source rays")}
let replay=try ready(g,live,"held-image resolve, sample 1");guard replay==one else {throw PreviewError("Seek retained history")}
g.setHeldRayFrame(nil)
guard try ready(g,live,"Encoded original spatial")==spatial else {throw PreviewError("Leaving held mode changed spatial output")}
print("PASS completed graph source split/resolve. Spatial changed \(filtered) final pixels vs fully lit ray. Held 1→2 and 2→3 changed \(changed(one,two)), \(changed(two,three)) final pixels. Revision, seek and mode exit replayed exactly. Missing-library and in-flight fully lit fallbacks were exact, and abandoned resources recovered.")
