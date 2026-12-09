import Foundation
import Metal
let args=CommandLine.arguments
guard args.count==3,let device=MTLCreateSystemDefaultDevice(),let q=device.makeCommandQueue() else {throw HistoryError("fixture <metallib> <work>")}
let w=URL(fileURLWithPath:args[2]),inputs=w.appendingPathComponent("inputs")
try device.name.write(to:w.appendingPathComponent("metal-device.txt"),atomically:true,encoding:.utf8)
let library=try device.makeLibrary(URL:URL(fileURLWithPath:args[1])), pass=try SourceHistory(queue:q,library:library)
func tex(_ name:String,_ file:String,_ width:Int,_ height:Int,_ format:MTLPixelFormat,_ stride:Int)throws->MTLTexture {
    let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:format,width:width,height:height,mipmapped:false)
    d.storageMode = .shared;d.usage=file=="hdr" ? [.shaderRead,.renderTarget] : .shaderRead
    guard let t=device.makeTexture(descriptor:d) else {throw HistoryError("Texture allocation")}
    let b=try Data(contentsOf:inputs.appendingPathComponent(name+"/"+file))
    guard b.count==width*height*stride else {throw HistoryError("Bad input size")}
    b.withUnsafeBytes { t.replace(region:MTLRegionMake2D(0,0,width,height),mipmapLevel:0,withBytes:$0.baseAddress!,bytesPerRow:width*stride) }
    return t
}
for line in try String(contentsOf:inputs.appendingPathComponent("cases.txt"),encoding:.utf8).split(separator:"\n") {
    let v=line.split(separator:" ").map(String.init);let name=v[0],route=v[1],width=Int(v[2])!,height=Int(v[3])!
    let identity=HistoryIdentity(timeline:UInt64(v[4])!,filmSample:Int64(v[5])!,viewRevision:UInt64(v[6])!,sceneRevision:UInt64(v[7])!,mode:UInt32(v[8])!)
    let n=UInt32(v[9])!,hdr=try tex(name,"hdr",width,height,.rgba16Float,8)
    guard let cmd=q.makeCommandBuffer() else {throw HistoryError("No command")}
    if route != "A" {
        let g=try SpatialGuides(normalRoughness:tex(name,"normal",width,height,.rgba16Float,8),diffuse:tex(name,"diffuse",width,height,.rgba16Float,8),specular:tex(name,"specular",width,height,.rgba16Float,8),modulationDepth:tex(name,"mod",width,height,.rgba32Uint,16))
        try pass.resolveSpatial(cmd,hdr:hdr,guides:g,scale:Float(v[10])!,centerClamp:v[11]=="1")
    }
    if route != "S" {
        guard try pass.priorSamples(identity:identity,width:width,height:height)==n else {throw HistoryError("Wrong sample plan")}
        let step=try pass.accumulate(cmd,hdr:hdr,identity:identity)
        guard step.samples==n+1 && step.reset==(n==0) else {throw HistoryError("Unexpected history identity at "+name)}
        // Before commit, history must not be reused by another command.
        if name=="hold0" {
            let attempt=q.makeCommandBuffer()!
            do { _ = try pass.accumulate(attempt,hdr:hdr,identity:identity);throw HistoryError("Concurrent history was accepted") }
            catch let e as HistoryError { guard e.description.contains("in flight") else {throw e} }
        }
    } else {pass.invalidate()}
    cmd.commit();cmd.waitUntilCompleted()
    guard cmd.status == .completed else {throw HistoryError("GPU failed: "+String(describing:cmd.error))}
    var raw=Data(count:width*height*8)
    raw.withUnsafeMutableBytes { hdr.getBytes($0.baseAddress!,bytesPerRow:width*8,from:MTLRegionMake2D(0,0,width,height),mipmapLevel:0) }
    try raw.write(to:w.appendingPathComponent("metal-"+name+".bin"))
}
// Incomplete command construction must have a recovery path without waiting on a never-committed command.
let same=HistoryIdentity(timeline:12,filmSample:0,viewRevision:0,sceneRevision:0,mode:3)
let abandoned=q.makeCommandBuffer()!,fixtureHDR=try tex("hold0","hdr",64,36,.rgba16Float,8)
_ = try pass.accumulate(abandoned,hdr:fixtureHDR,identity:same)
pass.discardUncommitted(abandoned)
let recover=q.makeCommandBuffer()!
guard try pass.accumulate(recover,hdr:fixtureHDR,identity:same).reset else {throw HistoryError("Did not reset abandoned history")}
recover.commit();recover.waitUntilCompleted()
guard recover.status == .completed else {throw HistoryError("Recovery failed")}
let wrong=device.makeCommandQueue()!.makeCommandBuffer()!
do { _ = try pass.accumulate(wrong,hdr:fixtureHDR,identity:same);throw HistoryError("Accepted wrong queue") }
catch let e as HistoryError { guard e.description.contains("initialization queue") else {throw e} }
let bad=q.makeCommandBuffer()!
let malformed=SpatialGuides(normalRoughness:fixtureHDR,diffuse:fixtureHDR,specular:fixtureHDR,modulationDepth:fixtureHDR)
do { try pass.resolveSpatial(bad,hdr:fixtureHDR,guides:malformed,scale:1,centerClamp:false);throw HistoryError("Accepted invalid guides") }
catch let e as HistoryError { guard e.description.contains("Invalid split output") else {throw e} }
guard SourceHistory.nextSample(after:4096)==4097, SourceHistory.nextSample(after:.max) == .max, SourceHistory.weight(prior:0)==1,SourceHistory.weight(prior:4095)==1/4096,SourceHistory.weight(prior:65535)==1/4096 else {throw HistoryError("Weight cap changed")}
print("PASS original spatial and progressive Metal passes, GPU history lifetime, seek/view/geometry/mode/resize resets")
