import Metal
import Foundation
import CoreGraphics
import ImageIO
import CryptoKit
struct PreviewError:Error,CustomStringConvertible{let description:String;init(_ s:String){description=s}}
let env=ProcessInfo.processInfo.environment
let args=CommandLine.arguments
guard args.count>=3,let out=env["BOO_SWEEP_OUTPUT"],let bandFile=env["BOO_SWEEP_BANDS"],let model=env["BOO_DIRECTOR_MODEL"] else{throw PreviewError("Missing sweep paths")}
let dest=URL(fileURLWithPath:out),lib=URL(fileURLWithPath:args[1]),assets=URL(fileURLWithPath:args[2])
let shots=[32,86,105,148,154,175,196,250,298,350],warm=8,n=24
let records=dest.appendingPathComponent("frames.jsonl")
guard FileManager.default.createFile(atPath:records.path,contents:nil) else{throw PreviewError("Cannot create report")}
let stream=try FileHandle(forWritingTo:records)
var bands=[Int:[[Float]]]()
for row in try String(contentsOfFile:bandFile,encoding:.utf8).split(separator:"\n"){
    let a=row.split(separator:",").map{Float($0)!};bands[Int(a[0]),default:[]].append(Array(a.dropFirst(2)))
}
func ticks()->Double{ProcessInfo.processInfo.systemUptime}
func log(_ x:[String:Any])throws{
    try stream.write(contentsOf:JSONSerialization.data(withJSONObject:x,options:[.sortedKeys]));try stream.write(contentsOf:Data([10]))
}
func jpeg(_ image:CGImage,_ file:URL,_ quality:Double)throws{
    guard let out=CGImageDestinationCreateWithURL(file as CFURL,"public.jpeg" as CFString,1,nil)else{throw PreviewError("JPEG destination unavailable")}
    CGImageDestinationAddImage(out,image,[kCGImageDestinationLossyCompressionQuality:quality] as CFDictionary)
    guard CGImageDestinationFinalize(out) else{throw PreviewError("JPEG write failed")}
}
func capture(_ t:MTLTexture,_ prefix:String,_ native:Bool)throws->String{
    let w=t.width,h=t.height;var pixels=Data(count:w*h*4)
    pixels.withUnsafeMutableBytes{t.getBytes($0.baseAddress!,bytesPerRow:w*4,from:MTLRegionMake2D(0,0,w,h),mipmapLevel:0)}
    let space=CGColorSpace(name:CGColorSpace.sRGB)!
    let info=CGBitmapInfo.byteOrder32Little.union(CGBitmapInfo(rawValue:CGImageAlphaInfo.noneSkipFirst.rawValue))
    let img=CGImage(width:w,height:h,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:w*4,space:space,bitmapInfo:info,provider:CGDataProvider(data:pixels as CFData)!,decode:nil,shouldInterpolate:true,intent:.defaultIntent)!
    let c=CGContext(data:nil,width:480,height:270,bitsPerComponent:8,bytesPerRow:480*4,space:space,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.interpolationQuality = .high;c.draw(img,in:CGRect(x:0,y:0,width:480,height:270))
    try jpeg(c.makeImage()!,dest.appendingPathComponent(prefix+".jpg"),0.88)
    if native{try jpeg(img,dest.appendingPathComponent(prefix+"-native.jpg"),0.92)}
    return SHA256.hash(data:pixels).map{String(format:"%02x",$0)}.joined()
}
func run(_ w:Int,_ h:Int,_ practical:Bool)throws {
    setenv("BOO_ORIGINAL_PRACTICAL_LIGHTS",practical ? "1":"0",1)
    let mode=practical ? "practical":"path"
    let director=try FilmLiveScene(cuePath:assets.appendingPathComponent("cues/film_360s.json").path,modelPath:model)
    let g=try TaipeiPipeline(libraryURL:lib,useNeuralCaustics:true,assetRoot:assets)
    guard g.usesNeuralCaustics && g.originalPathLevel==3 else{throw PreviewError("Requested source SIREN or high path unavailable")}
    let td=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:w,height:h,mipmapped:false);td.usage=[.renderTarget,.shaderRead];td.storageMode = .shared
    guard let target=g.device.makeTexture(descriptor:td)else{throw PreviewError("No sweep texture")}
    let pass=MTLRenderPassDescriptor();pass.colorAttachments[0].texture=target;pass.colorAttachments[0].loadAction = .dontCare;pass.colorAttachments[0].storeAction = .store
    for (idx,sec) in shots.enumerated(){
        let seq=UInt64(1+idx),start=UInt64(sec*48000-warm*800)
        director.beginSeek(seq)
        func step(_ i:Int,_ phase:String,_ save:Bool=false)throws->Bool{
            let frame=start+UInt64(i*800),v=bands[sec]![i];var b=FilmAudioBandSnapshot()
            b.rms=v[0];b.low=v[1];b.mid=v[2];b.high=v[3];b.filmFrameStart=frame;b.frameCount=800;b.sequence=UInt64(i+1);b.timelineSequence=seq;b.hostTime=mach_absolute_time()
            let t0=ticks()
            let live=director.updateFrame(frame,timelineSequence:seq,timingValid:true,dtSeconds:1/60,paused:false,muted:false,reducedFlash:false,midnight:false,hasBands:true,bands:b,width:UInt32(w),height:UInt32(h),motionScale:1,quality:1,effectsDetail:1,scalarTensor:false)
            guard live.valid.boolValue && live.liveBands.boolValue,let cb=g.queue.makeCommandBuffer() else{throw PreviewError("Live source controls or command unavailable")}
            let mood=FilmDirectorMood(lightTension:live.lightTension,bloom:live.bloom,spectralShift:live.spectralShift)
            try g.encode(cb,to:pass,seconds:Float(Double(frame)/48000),filmSample:Int64(frame),filmTimeline:seq,directorMood:mood,liveScene:live)
            let path=g.originalPathEvidence;let t1=ticks();cb.commit();cb.waitUntilCompleted();let t2=ticks()
            guard cb.status == .completed && cb.gpuEndTime>cb.gpuStartTime else{throw PreviewError("Invalid GPU result or timestamps")}
            let stats:[String:Any]=["route":String(describing:filmBackgroundRoute(at:Float(Double(frame)/48000))),"live":g.originalLiveStatus,"opaque":g.originalOpaqueStatus,"city":g.originalCityStatus,"cityPackets":g.originalCityPackets,"facade":g.originalFacadeStatus,"glass":g.originalGlassStatus,"glassPackets":g.originalGlassPackets,"extendedGlass":g.extendedGlassStatus,"motion":g.originalCityMotionStatus,"motionSolids":g.originalCityMotionSolidPackets,"tensor":g.originalTensorStatus,"rays":g.originalRayStatus,"rayEncoded":g.originalRayEncoded,"cityRays":g.originalRayCityStatus,"pathMarker":path?.fourPathMarker(for:cb) ?? -1,"spatial":g.sourceSpatialEncoded,"resolve":g.sourceResolveStatus,"particles":String(describing:g.particleStatus),"model":live.modelSample.boolValue,"seek":live.seeking.boolValue,"sceneOmissions":live.omissions]
            var rec:[String:Any]=["device":g.device.name,"mode":mode,"width":w,"height":h,"cue":sec,"phase":phase,"frame":frame,"gpuMS":1000*(cb.gpuEndTime-cb.gpuStartTime),"encodeMS":1000*(t1-t0),"serialMS":1000*(t2-t0),"status":stats]
            if save {
                let prefix="\(h)-\(mode)-\(sec)";rec["image"]=prefix+".jpg";rec["rawBGRA256"]=try capture(target,prefix,h==1440 && [105,250].contains(sec))
            }
            try log(rec)
            return g.originalRayEncoded
        }
        _=try autoreleasepool{try step(0,"seek")}
        // Give cold asynchronous source geometry an opportunity to settle before moving.
        var attempts=0
        while true{
            let ready=try autoreleasepool{try step(0,"cold")};attempts+=1
            if ready || practical || sec==298 || attempts>=8{break}
        }
        for i in 0..<warm{_=try autoreleasepool{try step(i,"warm")}}
        for i in warm..<(warm+n){_=try autoreleasepool{try step(i,"measure",i==warm)}}
        print("Finished \(w)x\(h) \(mode) \(sec)s, \(n) moving frames");fflush(stdout)
    }
}
for (w,h,practical) in [(2560,1440,false),(1920,1080,true),(1920,1080,false),(2560,1440,true)] {try autoreleasepool{try run(w,h,practical)}}
try stream.close()
