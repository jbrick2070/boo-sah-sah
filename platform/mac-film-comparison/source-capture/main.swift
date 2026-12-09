import Foundation
import AppKit
import Metal

struct PreviewError: Error, CustomStringConvertible { let description:String; init(_ s:String){description=s} }
struct CaptureFrame: Codable {
    let seconds:Int;let frame:UInt64;let timeline:UInt64;let file:String
    let director:String;let audio:String;let opaque:String;let city:String;let glass:String;let extendedGlass:String;let caustics:String;let sharedCamera:String;let facades:String;let cityMotion:String
    let cityPackets:Int;let glassPackets:Int;let extendedCopiedPixels:Int
}
struct CaptureInfo: Codable {
    let device:String;let renderMode:String;let width:Int;let height:Int
    let directorMode:String;let model:String;let audio:String;let codec:String;let particleMode:String
    let shaderLibrarySHA256:String;let bindingMapSHA256:String;let filmLibrarySHA256:String;let operatingSystem:String;let shaderDirectory:String
    let shaderProvenance:String;let sourceRevision:String;let frames:[CaptureFrame]
}
let args=CommandLine.arguments
guard args.count==10 else {throw PreviewError("Expected film library, assets, prefix, metadata, shader directory, library hash, bindings hash, revision and film library hash")}
let library=URL(fileURLWithPath:args[1]),assets=URL(fileURLWithPath:args[2]),prefix=args[3],metadata=args[4]
let pipeline=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:true,assetRoot:assets)
guard pipeline.originalOpaqueStatus.hasPrefix("Configured") else {throw PreviewError("Original shader setup failed: \(pipeline.originalOpaqueStatus)")}
let director=try FilmLiveScene(cuePath:assets.appendingPathComponent("cues/film_360s.json").path,modelPath:library.deletingLastPathComponent().appendingPathComponent("intentionally-missing-director-model").path)
let width=640,height=360
let descriptor=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:width,height:height,mipmapped:false)
descriptor.storageMode = .shared;descriptor.usage = .renderTarget
guard let target=pipeline.device.makeTexture(descriptor:descriptor) else {throw PreviewError("Output texture unavailable")}
let shots:[(Int,String)] = [(86,".shanghai.png"),(105,".orchid-105.png"),(148,".orchid-148.png"),(154,".orchid-154.png"),(175,".microbial.png"),(196,".orchid-196.png"),(250,"")]
var frames=[CaptureFrame]()
for (index,shot) in shots.enumerated() {
    let sample=UInt64(shot.0*48000),sequence=UInt64(index+1)
    director.beginSeek(sequence)
    let live=director.updateFrame(sample,timelineSequence:sequence,timingValid:true,dtSeconds:0.016,paused:false,muted:false,
        reducedFlash:false,midnight:false,hasBands:false,bands:FilmAudioBandSnapshot(),width:UInt32(width),height:UInt32(height),
        motionScale:1,quality:1,effectsDetail:1,scalarTensor:!pipeline.usesNeuralCaustics)
    guard live.valid.boolValue && live.seeking.boolValue && !live.modelSample.boolValue && !live.liveBands.boolValue else {
        throw PreviewError("Unexpected director/audio state at \(shot.0)s")
    }
    let mood=FilmDirectorMood(lightTension:live.lightTension,bloom:live.bloom,spectralShift:live.spectralShift)
    _ = try pipeline.renderAndWait(to:target,seconds:Float(shot.0),showParticles:true,filmSample:Int64(sample),filmTimeline:sequence,directorMood:mood,liveScene:live)
    guard pipeline.originalOpaqueStatus.hasPrefix("Encoded"),pipeline.originalLiveStatus.contains("validated camera") else {
        throw PreviewError("Source or shared camera did not encode at \(shot.0)s: \(pipeline.originalOpaqueStatus), \(pipeline.originalLiveStatus)")
    }
    if shot.0 != 86 {
        guard pipeline.originalCityStatus.hasPrefix("Encoded"),pipeline.originalCityPackets>0 else {throw PreviewError("Source city did not encode at \(shot.0)s: \(pipeline.originalCityStatus)")}
    }
    guard pipeline.originalGlassStatus.hasPrefix("Encoded"),pipeline.originalGlassPackets>0 else {throw PreviewError("Source glass did not encode at \(shot.0)s: \(pipeline.originalGlassStatus)")}
    if shot.0==86 || shot.0==250 {
        guard pipeline.extendedGlassStatus.hasPrefix("Encoded"),pipeline.extendedGlassCopiedPixels>0 else {throw PreviewError("Extended glass did not encode at \(shot.0)s")}
    }
    var bgra=[UInt8](repeating:0,count:width*height*4)
    bgra.withUnsafeMutableBytes { target.getBytes($0.baseAddress!,bytesPerRow:width*4,from:MTLRegionMake2D(0,0,width,height),mipmapLevel:0) }
    for i in stride(from:0,to:bgra.count,by:4) {bgra.swapAt(i,i+2)}
    guard let image=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:width,pixelsHigh:height,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:width*4,bitsPerPixel:32),let dest=image.bitmapData else {throw PreviewError("PNG allocation failed")}
    bgra.withUnsafeBytes { dest.update(from:$0.baseAddress!.assumingMemoryBound(to:UInt8.self),count:bgra.count) }
    guard let png=image.representation(using:.png,properties:[:]) else {throw PreviewError("PNG encoding failed")}
    try png.write(to:URL(fileURLWithPath:prefix+shot.1))
    frames.append(CaptureFrame(seconds:shot.0,frame:sample,timeline:sequence,file:shot.1,director:"scripted fallback",audio:"analytical fallback",opaque:pipeline.originalOpaqueStatus,city:pipeline.originalCityStatus,glass:pipeline.originalGlassStatus,extendedGlass:pipeline.extendedGlassStatus,caustics:pipeline.originalTensorStatus,sharedCamera:pipeline.originalLiveStatus,facades:pipeline.originalFacadeStatus,cityMotion:pipeline.originalCityMotionStatus,cityPackets:pipeline.originalCityPackets,glassPackets:pipeline.originalGlassPackets,extendedCopiedPixels:pipeline.extendedGlassCopiedPixels))
    print("Captured \(shot.0)s with source graph; shared camera and source glass encoded")
}
let info=CaptureInfo(device:pipeline.device.name,renderMode:"source opaque/city/glass/extended opt-in; non-Lite wetness \(ProcessInfo.processInfo.environment["BOO_ORIGINAL_WETNESS"] == "0" ? "off" : "on"); practical lights \(ProcessInfo.processInfo.environment["BOO_ORIGINAL_PRACTICAL_LIGHTS"] == "1" ? "on" : "off"); media facades \(ProcessInfo.processInfo.environment["BOO_ORIGINAL_FACADES"] == "1" ? "on" : "off"); city motion \(ProcessInfo.processInfo.environment["BOO_ORIGINAL_CITY_MOTION"] == "1" ? "on" : "off"); city cache off; 640x360 offscreen",width:width,height:height,
    directorMode:"scripted fallback, fresh seek for every frame",model:"intentionally unavailable; no model inference",audio:"analytical fallback; no live snapshot",codec:"off",particleMode:"graph defaults; rain/motes or rotor wash where selected",
    shaderLibrarySHA256:args[6],bindingMapSHA256:args[7],filmLibrarySHA256:args[9],operatingSystem:ProcessInfo.processInfo.operatingSystemVersionString,shaderDirectory:args[5],shaderProvenance:"supplied prebuilt artifact; hashes recorded; source correspondence not independently attested by capture",sourceRevision:args[8],frames:frames)
let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys]
try encoder.encode(info).write(to:URL(fileURLWithPath:metadata),options:.atomic)
