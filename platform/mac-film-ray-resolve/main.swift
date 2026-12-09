import Metal
import Foundation
let args=CommandLine.arguments
guard args.count==3,let device=MTLCreateSystemDefaultDevice(),let queue=device.makeCommandQueue() else {throw HistoryError("Expected shader library and work directory")}
let work=URL(fileURLWithPath:args[2]), library=try device.makeLibrary(URL:URL(fileURLWithPath:args[1]))
let resolve=try SourceRayResolve(queue:queue,library:library)
let size=MTLSizeMake(320,180,1),region=MTLRegionMake2D(0,0,320,180)
func make(_ format:MTLPixelFormat)->MTLTexture {
    let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:format,width:320,height:180,mipmapped:false)
    d.storageMode = .shared;d.usage=[.shaderRead,.renderTarget]
    return device.makeTexture(descriptor:d)!
}
let background:[Float16]=(0..<320*180).flatMap {i -> [Float16] in
    [Float16(i%31)/8,Float16(i%7)/8,0.5,0.75]
}
func target()->MTLTexture {
    let t=make(.rgba16Float)
    background.withUnsafeBytes{t.replace(region:region,mipmapLevel:0,withBytes:$0.baseAddress!,bytesPerRow:320*8)}
    return t
}
func snapshot(_ t:MTLTexture)->Data {
    var a=Data(count:320*180*8)
    a.withUnsafeMutableBytes{t.getBytes($0.baseAddress!,bytesPerRow:320*8,from:region,mipmapLevel:0)}
    return a
}
func source(_ seed:Int,_ cmd:MTLCommandBuffer,_ t:RaySplitTargets)throws->Bool {
    let blit=cmd.makeBlitCommandEncoder()!
    defer {blit.endEncoding()}
    let dest=[t.base,t.guides.normalRoughness,t.guides.diffuse,t.guides.specular,t.guides.modulationDepth]
    for (i,slot) in [0,2,3,4,5].enumerated() {
        let f=i==4 ? MTLPixelFormat.rgba32Uint:.rgba16Float, stride=i==4 ? 16:8
        let tex=make(f),bytes=try Data(contentsOf:work.appendingPathComponent("split\(seed)/metal-\(slot).bin"))
        guard bytes.count==320*180*stride else {throw HistoryError("Invalid guide capture")}
        bytes.withUnsafeBytes{tex.replace(region:region,mipmapLevel:0,withBytes:$0.baseAddress!,bytesPerRow:320*stride)}
        blit.copy(from:tex,sourceSlice:0,sourceLevel:0,sourceOrigin:MTLOriginMake(0,0,0),sourceSize:size,to:dest[i],destinationSlice:0,destinationLevel:0,destinationOrigin:MTLOriginMake(0,0,0))
    }
    return true
}
func key(_ generation:UInt64)->HistoryIdentity { .init(timeline:generation,filmSample:5040000,viewRevision:1,sceneRevision:1,mode:3) }
func run(_ name:String,_ seed:Int,_ mode:SourceRayFilter)throws {
    let cmd=queue.makeCommandBuffer()!,hdr=target()
    guard try resolve.encode(cmd,into:hdr,mode:mode,produce:{ t in try source(seed,cmd,t) }) else {throw HistoryError("Unexpected unresolved fixture")}
    cmd.commit();cmd.waitUntilCompleted()
    guard cmd.status == .completed else {throw HistoryError("Resolution GPU command failed "+String(describing:cmd.error))}
    try snapshot(hdr).write(to:work.appendingPathComponent(name+".bin"))
}
// Separately execute just the original spatial stage so the CPU can integrate each
// held frame independently at its exact upstream spatial scale.
let spatial=try SourceHistory(queue:queue,library:library)
for seed in 0..<3 {
    let cb=queue.makeCommandBuffer()!,base=make(.rgba16Float)
    let g=SpatialGuides(normalRoughness:make(.rgba16Float),diffuse:make(.rgba16Float),specular:make(.rgba16Float),modulationDepth:make(.rgba32Uint))
    _=try source(seed,cb,.init(base:base,guides:g))
    try spatial.resolveSpatial(cb,hdr:base,guides:g,scale:1/(1+0.35*Float(seed)),centerClamp:false)
    cb.commit();cb.waitUntilCompleted();guard cb.status == .completed else {throw HistoryError("Independent spatial reference failed")}
    try snapshot(base).write(to:work.appendingPathComponent("sample"+String(seed)+".bin"))
}
try snapshot(target()).write(to:work.appendingPathComponent("background.bin"))
for seed in 0..<3 {
    try run("raw\(seed)",seed,.raw);try run("spatial\(seed)",seed,.spatial)
    try run("first\(seed)",seed,.held(key(UInt64(8+seed)),0))
}
for seed in 0..<3 {try run("held\(seed)",seed,.held(key(1),UInt32(seed)))}
try run("seek",2,.held(key(2),0))
let c=queue.makeCommandBuffer()!,hdr=target(),unmodified=snapshot(hdr)
do {_=try resolve.encode(c,into:hdr,mode:.held(key(2),0),produce:{_ in true});throw HistoryError("Accepted stale seed")}
catch let e as HistoryError {guard e.description.contains("Stale held-image") else {throw e}}
guard try !resolve.encode(c,into:hdr,mode:.spatial,produce:{ t in _=try source(0,c,t);return false }) else {throw HistoryError("Accepted missing ray source")}
let busy=queue.makeCommandBuffer()!
do {_=try resolve.encode(busy,into:hdr,mode:.raw,produce:{_ in true});throw HistoryError("Accepted busy split textures")}
catch let e as HistoryError {guard e.description.contains("in flight") else {throw e}}
c.commit();c.waitUntilCompleted();guard c.status == .completed,snapshot(hdr)==unmodified else {throw HistoryError("Failed source corrupted existing graph HDR")}
print("PASS source split resolve, held/seek, fallback and GPU ownership")
