import Foundation
import AppKit
import Metal
import Darwin

struct PreviewError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
if CommandLine.arguments.contains("--verify-baked-cloth") {
    let library=URL(fileURLWithPath:CommandLine.arguments[1]), assets=URL(fileURLWithPath:CommandLine.arguments[2])
    let sourceRequested=ProcessInfo.processInfo.environment["BOO_ORIGINAL_OPAQUE_DIR"] != nil
    let graph=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
    let descriptor=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:640,height:360,mipmapped:false)
    descriptor.storageMode = .shared; descriptor.usage = .renderTarget
    guard let target=graph.device.makeTexture(descriptor:descriptor) else {throw PreviewError("Cloth output unavailable")}
    var opening:[UInt8]?
    for (seconds,expected) in [(8,"banner"), (105,"canopy"), (154,"Inactive"), (330,"canopy"), (8,"banner")] {
        _ = try graph.renderAndWait(to:target,seconds:Float(seconds),showParticles:false,filmSample:Int64(seconds)*48000)
        guard graph.bakedClothStatus.contains(expected),
              expected=="Inactive" || graph.bakedClothStatus.hasPrefix("Encoded") else {
            throw PreviewError("Incorrect cloth route at \(seconds)s: \(graph.bakedClothStatus)")
        }
        if seconds==105 && sourceRequested && !graph.bakedClothStatus.contains("4 source draws") {
            throw PreviewError("Source raster did not draw with the current canopy binding")
        }
        if seconds==8 {
            var pixels=[UInt8](repeating:0,count:640*360*4)
            target.getBytes(&pixels,bytesPerRow:640*4,from:MTLRegionMake2D(0,0,640,360),mipmapLevel:0)
            if let opening, opening != pixels { throw PreviewError("Opening cloth changed on a backward seek") }
            opening=pixels
        }
        print("Cloth graph \(seconds)s: \(graph.bakedClothStatus); \(graph.originalOpaqueStatus)")
    }
    exit(0)
}
if CommandLine.arguments.contains("--verify-original-city-motion") {
    let library=URL(fileURLWithPath:CommandLine.arguments[1]),assets=URL(fileURLWithPath:CommandLine.arguments[2])
    guard let shader=ProcessInfo.processInfo.environment["BOO_ORIGINAL_OPAQUE_DIR"],!shader.isEmpty else {throw PreviewError("Source shader directory required")}
    setenv("BOO_ORIGINAL_CITY","1",1);setenv("BOO_ORIGINAL_GLASS","1",1);setenv("BOO_ORIGINAL_GLASS_EXTENDED","1",1);setenv("BOO_ORIGINAL_FACADES","1",1)
    setenv("BOO_ORIGINAL_CITY_MOTION","1",1);let enabled=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
    setenv("BOO_ORIGINAL_CITY_MOTION","0",1);let disabled=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
    let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:320,height:180,mipmapped:false);d.storageMode = .shared;d.usage = .renderTarget
    guard let target=enabled.device.makeTexture(descriptor:d) else {throw PreviewError("City-motion test target unavailable")}
    func read()->[UInt8]{var p=[UInt8](repeating:0,count:320*180*4);target.getBytes(&p,bytesPerRow:320*4,from:MTLRegionMake2D(0,0,320,180),mipmapLevel:0);return p}
    var first250:[UInt8]?=nil
    for seconds:Float in [86,105,250,275,250] {
        _ = try enabled.renderAndWait(to:target,seconds:seconds,showParticles:false,filmSample:Int64(seconds*48000));let actual=read(),selected=seconds==250
        guard enabled.originalCityMotionStatus.hasPrefix(selected ? "Encoded" : "Inactive") else {throw PreviewError("City-motion route at \(seconds): \(enabled.originalCityMotionStatus)")}
        guard selected ? enabled.originalCityMotionSolidPackets>0 : enabled.originalCityMotionSolidPackets==0 else {throw PreviewError("Incorrect city-motion solid packet count")}
        if seconds==250 {if let first250 {guard actual==first250 else{throw PreviewError("City-motion seek/repeat differs")}}else{first250=actual}}
        _ = try disabled.renderAndWait(to:target,seconds:seconds,showParticles:false,filmSample:Int64(seconds*48000));let baseline=read()
        let changed=stride(from:0,to:actual.count,by:4).filter{actual[$0] != baseline[$0] || actual[$0+1] != baseline[$0+1] || actual[$0+2] != baseline[$0+2]}.count
        guard selected ? changed>0 : changed==0 else {throw PreviewError("City motion changed \(changed) pixels at \(seconds)")}
        if selected {
            enabled.failCityMotionForTesting=true
            _ = try enabled.renderAndWait(to:target,seconds:seconds,showParticles:false,filmSample:Int64(seconds*48000));let recovered=read()
            enabled.failCityMotionForTesting=false
            guard enabled.originalCityMotionStatus.hasPrefix("Fallback"),enabled.originalCityMotionSolidPackets==0,recovered==baseline else {throw PreviewError("City-motion preparation failure did not preserve source frame")}
            _ = try enabled.renderAndWait(to:target,seconds:seconds,showParticles:false,filmSample:Int64(seconds*48000));guard read()==actual else{throw PreviewError("City motion did not recover after failure")}
        }
        print("City-motion graph \(seconds)s: \(changed) changed pixels; \(enabled.originalCityMotionStatus)")
    }
    setenv("BOO_ORIGINAL_OPAQUE_DIR","/nonexistent-boo-shaders",1);setenv("BOO_ORIGINAL_CITY_MOTION","1",1);let missing=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
    setenv("BOO_ORIGINAL_CITY_MOTION","0",1);let missingControl=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
    _ = try missing.renderAndWait(to:target,seconds:250,showParticles:false,filmSample:250*48000);let fallback=read()
    guard missing.originalCityMotionStatus.hasPrefix("Fallback") else {throw PreviewError("Missing source shader did not select city-motion fallback")}
    _ = try missingControl.renderAndWait(to:target,seconds:250,showParticles:false,filmSample:250*48000);guard read()==fallback else {throw PreviewError("Missing source shader changed fallback frame")}
    setenv("BOO_ORIGINAL_OPAQUE_DIR",shader,1);unsetenv("BOO_ORIGINAL_CITY_MOTION")
    print("PASS source city motion: cue, seek, source glass/facades, preparation failure and missing-shader fallback")
    exit(0)
}
if CommandLine.arguments.contains("--verify-original-facades") {
    let library=URL(fileURLWithPath:CommandLine.arguments[1]),assets=URL(fileURLWithPath:CommandLine.arguments[2])
    guard let shader=ProcessInfo.processInfo.environment["BOO_ORIGINAL_OPAQUE_DIR"],!shader.isEmpty else {throw PreviewError("Source shader directory required")}
    setenv("BOO_ORIGINAL_CITY","1",1);setenv("BOO_ORIGINAL_GLASS","1",1);setenv("BOO_ORIGINAL_GLASS_EXTENDED","1",1)
    setenv("BOO_ORIGINAL_FACADES","1",1);let enabled=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
    setenv("BOO_ORIGINAL_FACADES","0",1);let disabled=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
    let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:320,height:180,mipmapped:false);d.storageMode = .shared;d.usage = .renderTarget
    guard let target=enabled.device.makeTexture(descriptor:d) else {throw PreviewError("Facade test output unavailable")}
    func read()->[UInt8]{var p=[UInt8](repeating:0,count:320*180*4);target.getBytes(&p,bytesPerRow:320*4,from:MTLRegionMake2D(0,0,320,180),mipmapLevel:0);return p}
    var first250:[UInt8]?=nil
    for seconds:Float in [86,105,250,275,250] {
        _ = try enabled.renderAndWait(to:target,seconds:seconds,showParticles:false,filmSample:Int64(seconds*48000))
        let actual=read(),selected=seconds==86 || seconds==250
        guard enabled.originalFacadeStatus.hasPrefix(selected ? "Encoded" : "Inactive") else {throw PreviewError("Facade route at \(seconds): \(enabled.originalFacadeStatus)")}
        if seconds==250 {if let first250 {guard actual==first250 else{throw PreviewError("Facade seek/repeat changed 250s")}}else{first250=actual}}
        _ = try disabled.renderAndWait(to:target,seconds:seconds,showParticles:false,filmSample:Int64(seconds*48000));let baseline=read()
        let changed=stride(from:0,to:actual.count,by:4).filter{actual[$0] != baseline[$0] || actual[$0+1] != baseline[$0+1] || actual[$0+2] != baseline[$0+2]}.count
        guard selected ? changed>10 : changed==0 else {throw PreviewError("Facade cue changed \(changed) pixels at \(seconds)")}
        print("Facade graph \(seconds)s: \(changed) changed pixels; \(enabled.originalFacadeStatus)")
    }
    let bad=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);try FileManager.default.createDirectory(at:bad,withIntermediateDirectories:true);defer{try? FileManager.default.removeItem(at:bad)}
    try FileManager.default.copyItem(at:URL(fileURLWithPath:shader).appendingPathComponent("raster.metallib"),to:bad.appendingPathComponent("raster.metallib"))
    var map=try JSONSerialization.jsonObject(with:Data(contentsOf:URL(fileURLWithPath:shader).appendingPathComponent("metal-bindings.json"))) as! [String:Any]
    map.removeValue(forKey:"PSMediaFacade");try JSONSerialization.data(withJSONObject:map).write(to:bad.appendingPathComponent("metal-bindings.json"))
    setenv("BOO_ORIGINAL_OPAQUE_DIR",bad.path,1);setenv("BOO_ORIGINAL_FACADES","1",1);let missing=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
    setenv("BOO_ORIGINAL_FACADES","0",1);let missingControl=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
    _ = try missing.renderAndWait(to:target,seconds:250,showParticles:false,filmSample:250*48000);let fallback=read()
    guard missing.originalFacadeStatus.hasPrefix("Fallback") else {throw PreviewError("Missing facade ABI did not report fallback")}
    _ = try missingControl.renderAndWait(to:target,seconds:250,showParticles:false,filmSample:250*48000)
    guard fallback==read() else {throw PreviewError("Missing facade ABI changed fallback frame")}
    setenv("BOO_ORIGINAL_OPAQUE_DIR",shader,1);unsetenv("BOO_ORIGINAL_FACADES")
    print("PASS original facade graph cue gates, source city/glass, backward seek and missing-ABI fallback")
    exit(0)
}
if CommandLine.arguments.contains("--verify-original-live") {
    let library=URL(fileURLWithPath:CommandLine.arguments[1]),assets=URL(fileURLWithPath:CommandLine.arguments[2])
    guard let shader=ProcessInfo.processInfo.environment["BOO_ORIGINAL_OPAQUE_DIR"],!shader.isEmpty,
          let model=ProcessInfo.processInfo.environment["BOO_DIRECTOR_MODEL"] else { throw PreviewError("Live source graph needs shader and director model") }
    unsetenv("BOO_ORIGINAL_CITY");unsetenv("BOO_ORIGINAL_GLASS");unsetenv("BOO_ORIGINAL_GLASS_EXTENDED");unsetenv("BOO_ORIGINAL_WETNESS");unsetenv("BOO_ORIGINAL_PRACTICAL_LIGHTS")
    let graph=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
    setenv("BOO_ORIGINAL_OPAQUE_DIR","/nonexistent-boo-shaders",1)
    let pureFallback=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
    setenv("BOO_ORIGINAL_OPAQUE_DIR",shader,1);setenv("BOO_ORIGINAL_WETNESS","0",1)
    let dryGraph=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
    unsetenv("BOO_ORIGINAL_WETNESS");setenv("BOO_ORIGINAL_PRACTICAL_LIGHTS","1",1)
    let litGraph=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
    unsetenv("BOO_ORIGINAL_PRACTICAL_LIGHTS");setenv("BOO_ORIGINAL_FACADES","1",1)
    let facadeGraph=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
    unsetenv("BOO_ORIGINAL_FACADES")
    let director=try FilmLiveScene(cuePath:assets.appendingPathComponent("cues/film_360s.json").path,modelPath:model)
    let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:320,height:180,mipmapped:false)
    desc.storageMode = .shared;desc.usage = .renderTarget
    guard let target=graph.device.makeTexture(descriptor:desc) else {throw PreviewError("Live graph target unavailable")}
    func pixels() -> [UInt8] {var p=[UInt8](repeating:0,count:320*180*4);target.getBytes(&p,bytesPerRow:320*4,from:MTLRegionMake2D(0,0,320,180),mipmapLevel:0);return p}
    func render(_ time:Float,_ result:FilmLiveSceneResult?,_ sample:Int64,_ timeline:UInt64?,particles:Bool=true) throws -> [UInt8] {
        _ = try graph.renderAndWait(to:target,seconds:time,showParticles:particles,filmSample:sample,filmTimeline:timeline,liveScene:result)
        return pixels()
    }
    func update(_ frame:UInt64,_ sequence:UInt64,_ bands:FilmAudioBandSnapshot) -> FilmLiveSceneResult {
        director.updateFrame(frame,timelineSequence:sequence,timingValid:true,dtSeconds:0.016,paused:false,muted:false,
            reducedFlash:false,midnight:false,hasBands:true,bands:bands,width:320,height:180,motionScale:1,quality:1,effectsDetail:1,scalarTensor:true)
    }
    var bands=FilmAudioBandSnapshot();bands.rms=0.4;bands.low=0.6;bands.mid=0.4;bands.high=0.2;bands.frameCount=512;bands.sequence=2
    var live105=FilmLiveSceneResult(),live250=FilmLiveSceneResult(),baseline250=[UInt8]()
    for (time,sequence) in [(105,UInt64(1)),(154,UInt64(2)),(250,UInt64(3))] {
        let frame=UInt64(time*48000)
        let baseline=try render(Float(time),nil,Int64(frame),nil)
        director.beginSeek(sequence);bands.filmFrameStart=frame;bands.timelineSequence=sequence;bands.hostTime=mach_absolute_time()
        let live=update(frame,sequence,bands)
        guard live.valid.boolValue && live.liveBands.boolValue && live.seeking.boolValue else {throw PreviewError("Live seek input unavailable at \(time)s")}
        let actual=try render(Float(time),live,Int64(frame),sequence)
        guard graph.originalLiveStatus.contains("validated camera"),graph.originalOpaqueStatus.hasPrefix("Encoded") else {throw PreviewError("Shared camera did not encode at \(time)s: \(graph.originalLiveStatus)")}
        if time==105 || time==154 {
            if time==105 {live105=live}
            guard graph.orchidGlassActive else {throw PreviewError("Fallback glass was not active at \(time)s")}
            guard case .drawn = graph.particleStatus else {throw PreviewError("Shared-camera particles were not drawn at \(time)s")}
        } else { guard case .rotorWash = graph.particleStatus else {throw PreviewError("Shared-camera rotor wash was not drawn")};live250=live;baseline250=baseline }
        let changed=stride(from:0,to:baseline.count,by:4).filter { baseline[$0] != actual[$0] || baseline[$0+1] != actual[$0+1] || baseline[$0+2] != actual[$0+2] }.count
        guard changed>0 else {throw PreviewError("Shared camera changed no output at \(time)s")}
        let replay=try render(Float(time),live,Int64(frame),sequence)
        guard replay==actual else {throw PreviewError("Shared-camera frame was not deterministic at \(time)s")}
        if time==105 {
            _ = try pureFallback.renderAndWait(to:target,seconds:105,showParticles:true,filmSample:Int64(frame))
            let purePixels=pixels()
            graph.failSourcePoolForTesting=true
            let poolRestored=try render(Float(time),live,Int64(frame),sequence)
            graph.failSourcePoolForTesting=false
            guard graph.originalOpaqueStatus.contains("complete fallback frame restored"),poolRestored==purePixels else {throw PreviewError("Live pool failure did not restore neutral fallback frame")}
            let poolRecovered=try render(Float(time),live,Int64(frame),sequence)
            guard graph.originalOpaqueStatus.contains("reflecting pool replaced"),poolRecovered==actual else {throw PreviewError("Live pool did not recover after failure")}
            graph.failSharedCameraForTesting=true
            let recovered=try render(Float(time),live,Int64(frame),sequence)
            graph.failSharedCameraForTesting=false
            guard graph.originalLiveStatus.contains("Fallback to neutral camera"),recovered==baseline else {throw PreviewError("Partial shifted draw did not restart as neutral graph")}
        }
        print("Shared-camera source graph \(time)s: \(changed) final pixels changed; GPU completed with fallback glass/particles as applicable")
    }
    let frame:UInt64=250*48000
    let normalFacadeControl=try render(250,live250,Int64(frame),3,particles:false)
    _ = try facadeGraph.renderAndWait(to:target,seconds:250,showParticles:false,filmSample:Int64(frame),filmTimeline:3,liveScene:live250)
    guard facadeGraph.originalLiveStatus.contains("validated camera"),facadeGraph.originalFacadeStatus.hasPrefix("Encoded"),pixels() != normalFacadeControl else {throw PreviewError("Facades failed with validated live camera")}
    var staleFrame=live250;staleFrame.frame += 1
    let mismatched=try render(250,staleFrame,Int64(frame),3)
    guard graph.originalLiveStatus.hasPrefix("Fallback"),mismatched==baseline250 else {throw PreviewError("Wrong sample did not preserve neutral graph")}
    director.beginSeek(4);bands.timelineSequence=3;bands.filmFrameStart=frame;bands.hostTime=mach_absolute_time()
    guard !update(frame,3,bands).valid.boolValue else {throw PreviewError("Old seek sequence accepted")}
    var corrupted=live250
    withUnsafeMutableBytes(of:&corrupted.scene.bytes) { $0[0] ^= 1 }
    let corruptedOutput=try render(250,corrupted,Int64(frame),3)
    guard graph.originalLiveStatus.hasPrefix("Fallback"),corruptedOutput==baseline250 else {throw PreviewError("Corrupt Scene did not preserve neutral graph")}
    let liteSequence:UInt64=99;let liteFrame:UInt64=250*48000
    director.beginSeek(liteSequence);bands.timelineSequence=liteSequence;bands.filmFrameStart=liteFrame;bands.hostTime=mach_absolute_time()
    let lite=director.updateFrame(liteFrame,timelineSequence:liteSequence,timingValid:true,dtSeconds:0.016,paused:false,muted:false,
        reducedFlash:false,midnight:false,hasBands:true,bands:bands,width:320,height:180,motionScale:1,quality:4,effectsDetail:1,scalarTensor:true)
    guard lite.valid.boolValue else {throw PreviewError("Lite director result unavailable")}
    let liteEnabled=try render(250,lite,Int64(liteFrame),liteSequence,particles:false)
    guard graph.originalOpaqueStatus.contains("wetness-v2 off"),graph.originalLiveStatus.contains("validated camera") else {throw PreviewError("Lite source draw enabled wetness")}
    _ = try dryGraph.renderAndWait(to:target,seconds:250,showParticles:false,filmSample:Int64(liteFrame),filmTimeline:liteSequence,liveScene:lite)
    guard pixels()==liteEnabled else {throw PreviewError("Lite source wetness differs from disabled control")}
    _ = try litGraph.renderAndWait(to:target,seconds:250,showParticles:false,filmSample:Int64(liteFrame),filmTimeline:liteSequence,liveScene:lite)
    guard litGraph.originalOpaqueStatus.contains("practical lights Ready"),pixels()==liteEnabled else {throw PreviewError("Lite source practical lights did not remain off")}
    _ = try facadeGraph.renderAndWait(to:target,seconds:250,showParticles:false,filmSample:Int64(liteFrame),filmTimeline:liteSequence,liveScene:lite)
    guard facadeGraph.originalFacadeStatus.hasPrefix("Inactive"),pixels()==liteEnabled else {throw PreviewError("Lite media facades did not remain off")}
    print("PASS source wetness, practical lights and media facades: Lite quality matches disabled controls")
    setenv("BOO_ORIGINAL_CITY","1",1);let city=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets);unsetenv("BOO_ORIGINAL_CITY")
    _ = try city.renderAndWait(to:target,seconds:250,showParticles:false,filmSample:Int64(frame),filmTimeline:3,liveScene:live250)
    guard city.originalLiveStatus.contains("validated camera"),city.originalCityStatus.hasPrefix("Encoded"),city.originalCityPackets>0 else {throw PreviewError("Shared source city did not encode: \(city.originalCityStatus)")}
    // Exercise actual graph scheduling with exact snapshots. The ordinary source
    // graph is the pixel reference while the cache warms, after seeks, and on
    // timeline changes. The recent-frame certificate is deliberately disabled.
    setenv("BOO_ORIGINAL_CITY","1",1);setenv("BOO_ORIGINAL_CITY_CACHE","1",1);setenv("BOO_ORIGINAL_PRACTICAL_LIGHTS","1",1)
    let cachedCity=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
    unsetenv("BOO_ORIGINAL_CITY_CACHE")
    let exactCity=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
    unsetenv("BOO_ORIGINAL_CITY");unsetenv("BOO_ORIGINAL_PRACTICAL_LIGHTS")
    for (seconds,sequence,seekInput) in [(Float(105),UInt64(1),live105),(Float(250),UInt64(3),live250)] {
        let sample=Int64(seconds*48000)
        _ = try cachedCity.renderAndWait(to:target,seconds:seconds,showParticles:false,filmSample:sample,filmTimeline:sequence,liveScene:seekInput)
        guard cachedCity.originalCityCacheStatus.hasPrefix("Fallback"),cachedCity.originalCityStatus.hasPrefix("Encoded") else {throw PreviewError("Seeking did not use source city: \(cachedCity.originalCityCacheStatus)")}
        var stable=seekInput;stable.seeking=false
        _ = try exactCity.renderAndWait(to:target,seconds:seconds,showParticles:false,filmSample:sample,filmTimeline:sequence,liveScene:seekInput)
        _ = try exactCity.renderAndWait(to:target,seconds:seconds,showParticles:false,filmSample:sample,filmTimeline:sequence,liveScene:stable)
        guard exactCity.originalCityStatus.hasPrefix("Encoded"),exactCity.originalLiveStatus.contains("validated camera"),exactCity.originalOpaqueStatus.contains("practical lights active") else {throw PreviewError("Uncached city reference rejected live input: \(exactCity.originalLiveStatus)")}
        let expected=pixels()
        var ready=false
        for _ in 0..<100 {
            _ = try cachedCity.renderAndWait(to:target,seconds:seconds,showParticles:false,filmSample:sample,filmTimeline:sequence,liveScene:stable)
            guard pixels()==expected else {throw PreviewError("Cached or pending city pixels differ from exact source at \(seconds)s: \(cachedCity.originalCityCacheStatus)")}
            if cachedCity.originalCityCacheStatus.hasPrefix("Encoded: exact cached") {ready=true;break}
        }
        guard ready else {throw PreviewError("Exact city cache did not become ready at \(seconds)s: \(cachedCity.originalCityCacheStatus)")}
        print("Exact cached city \(seconds)s: cached and fallback output match uncached source pixels")
    }
    _ = try cachedCity.renderAndWait(to:target,seconds:105,showParticles:false,filmSample:105*48000)
    guard cachedCity.originalCityCacheStatus.hasPrefix("Fallback") else {throw PreviewError("Missing timing did not invalidate city cache")}
    print("PASS exact city cache: seek and missing timing fall back, matching frames reuse exact immutable GPU buffers; recent proof disabled")
    setenv("BOO_ORIGINAL_GLASS","1",1);let glass=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets);unsetenv("BOO_ORIGINAL_GLASS")
    _ = try glass.renderAndWait(to:target,seconds:105,showParticles:false,filmSample:105*48000)
    let glassBaseline=pixels()
    _ = try glass.renderAndWait(to:target,seconds:105,showParticles:false,filmSample:105*48000,filmTimeline:1,liveScene:live105)
    guard glass.originalLiveStatus.contains("validated camera"),glass.originalGlassStatus.hasPrefix("Encoded"),glass.originalGlassPackets>0,pixels() != glassBaseline else {throw PreviewError("Source glass did not use shared camera: \(glass.originalGlassStatus)")}
    _ = try graph.renderAndWait(to:target,seconds:105,showParticles:false,filmSample:105*48000)
    let legacyGlassBaseline=pixels()
    glass.failSharedGlassForTesting=true
    _ = try glass.renderAndWait(to:target,seconds:105,showParticles:false,filmSample:105*48000,filmTimeline:1,liveScene:live105)
    glass.failSharedGlassForTesting=false
    guard glass.originalGlassStatus.contains("Fallback to neutral glass"),pixels()==legacyGlassBaseline else {throw PreviewError("Source glass failure did not restore complete neutral frame")}
    setenv("BOO_ORIGINAL_GLASS","1",1);setenv("BOO_ORIGINAL_GLASS_EXTENDED","1",1)
    let extended=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
    unsetenv("BOO_ORIGINAL_GLASS_EXTENDED")
    let noExtended=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets);unsetenv("BOO_ORIGINAL_GLASS")
    var sawCropped=false
    for (time,sequence) in [(86,UInt64(5)),(250,UInt64(6)),(350,UInt64(7))] {
        let f=UInt64(time*48000);director.beginSeek(sequence);bands.filmFrameStart=f;bands.timelineSequence=sequence;bands.hostTime=mach_absolute_time()
        let live=update(f,sequence,bands)
        guard live.valid.boolValue else {throw PreviewError("Extended live camera unavailable at \(time)s")}
        extended.forceFullGlassCopyForTesting=false
        _ = try extended.renderAndWait(to:target,seconds:Float(time),showParticles:false,filmSample:Int64(f),filmTimeline:sequence,liveScene:live)
        let crop=pixels(),cropCount=extended.extendedGlassCopiedPixels
        guard extended.originalLiveStatus.contains("validated camera"),extended.originalGlassStatus.hasPrefix("Encoded"),extended.originalGlassPackets>0 else {throw PreviewError("Shared extended glass failed at \(time)s: \(extended.originalGlassStatus), \(extended.extendedGlassStatus)")}
        if cropCount<320*180 {sawCropped=true}
        extended.forceFullGlassCopyForTesting=true
        _ = try extended.renderAndWait(to:target,seconds:Float(time),showParticles:false,filmSample:Int64(f),filmTimeline:sequence,liveScene:live)
        guard extended.extendedGlassCopiedPixels==320*180,pixels()==crop else {throw PreviewError("Cropped shared-camera glass differs from full snapshot at \(time)s")}
        if time==250 {
            _ = try noExtended.renderAndWait(to:target,seconds:Float(time),showParticles:false,filmSample:Int64(f),filmTimeline:sequence,liveScene:live)
            let fallback=pixels();extended.forceFullGlassCopyForTesting=false;extended.failSharedExtendedCameraForTesting=true
            _ = try extended.renderAndWait(to:target,seconds:Float(time),showParticles:false,filmSample:Int64(f),filmTimeline:sequence,liveScene:live)
            extended.failSharedExtendedCameraForTesting=false
            guard extended.extendedGlassStatus.contains("Fallback after omission"),pixels()==fallback else {throw PreviewError("Mismatched extended preflight did not restore coherent fallback")}
            extended.failSharedExtendedIrisForTesting=true
            _ = try extended.renderAndWait(to:target,seconds:Float(time),showParticles:false,filmSample:Int64(f),filmTimeline:sequence,liveScene:live)
            extended.failSharedExtendedIrisForTesting=false
            guard extended.extendedGlassStatus.contains("Fallback after omission"),pixels()==fallback else {throw PreviewError("Changed iris after preflight did not restore coherent fallback")}
        }
        print("Shared-camera extended glass \(time)s: copied \(cropCount) pixels; cropped/full images matched")
    }
    guard sawCropped else {throw PreviewError("No extended glass case exercised a cropped snapshot")}
    print("PASS: shared camera across source city and glass, sky, fallback mesh/glass, particles and rotor; seek, corrupt input and post-draw failures preserved fallback")
    // Strict edition preflight is opt-in; this does not enable a player mode.
    let editionGraph=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
    let editionDirector=try FilmLiveScene(cuePath:assets.appendingPathComponent("cues/film_360s.json").path,modelPath:model)
    let cue=try FilmTensorCueSheet(url:assets.appendingPathComponent("cues/film_360s.json"))
    let editionFrame:UInt64=105*48000
    func editionLive(_ token:UInt64,_ sequence:UInt64,_ midnight:Bool) -> FilmLiveSceneResult {
        editionDirector.expectEditionToken(token);editionDirector.beginSeek(sequence)
        return editionDirector.updateFrame(editionFrame,timelineSequence:sequence,timingValid:true,dtSeconds:0.016,paused:false,muted:false,
            reducedFlash:false,midnight:midnight,hasBands:false,bands:FilmAudioBandSnapshot(),width:320,height:180,motionScale:1,quality:1,effectsDetail:1,scalarTensor:true)
    }
    func editionRender(_ live:FilmLiveSceneResult,_ sequence:UInt64) throws {
        _ = try editionGraph.renderAndWait(to:target,seconds:105,showParticles:false,filmSample:Int64(editionFrame),filmTimeline:sequence,liveScene:live)
    }
    editionGraph.expectSourceEditionToken(0);let oldFamily=editionLive(0,41,false);try editionRender(oldFamily,41)
    guard editionGraph.originalTensorPhase == cue.phase(sample:Int64(editionFrame),midnight:false) else {throw PreviewError("Family source tensor phase missing")}
    editionGraph.expectSourceEditionToken(3);let midnight=editionLive(3,42,true);try editionRender(midnight,42)
    guard editionGraph.originalTensorPhase == cue.phase(sample:Int64(editionFrame),midnight:true),editionGraph.originalLiveStatus.contains("validated camera") else {throw PreviewError("Midnight source tensor or camera missing")}
    editionGraph.expectSourceEditionToken(4);try editionRender(oldFamily,41)
    guard editionGraph.originalTensorPhase == nil,editionGraph.originalTensorStatus.contains("zero field") else {throw PreviewError("Stale Family edition generation reached tensor field")}
    let newFamily=editionLive(4,43,false);try editionRender(newFamily,43)
    guard editionGraph.originalTensorPhase == cue.phase(sample:Int64(editionFrame),midnight:false),editionGraph.originalLiveStatus.contains("validated camera") else {throw PreviewError("New Family edition generation failed to recover")}
    print("PASS source tensor graph: Family/Midnight phase, stale generation zero-field fallback and Family recovery")
    setenv("BOO_ORIGINAL_OPAQUE_DIR",shader,1);exit(0)
}
if CommandLine.arguments.contains("--verify-original-city") {
    let library=URL(fileURLWithPath:CommandLine.arguments[1]),assets=URL(fileURLWithPath:CommandLine.arguments[2])
    guard let shader=ProcessInfo.processInfo.environment["BOO_ORIGINAL_OPAQUE_DIR"], !shader.isEmpty else {throw PreviewError("Original shader directory required")}
    setenv("BOO_ORIGINAL_GLASS","1",1);setenv("BOO_ORIGINAL_CITY","1",1);unsetenv("BOO_ORIGINAL_WETNESS")
    unsetenv("BOO_ORIGINAL_PRACTICAL_LIGHTS")
    let city=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
    setenv("BOO_ORIGINAL_PRACTICAL_LIGHTS","1",1)
    let litCity=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
    unsetenv("BOO_ORIGINAL_PRACTICAL_LIGHTS");setenv("BOO_ORIGINAL_WETNESS","0",1)
    let dryCity=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
    unsetenv("BOO_ORIGINAL_WETNESS");setenv("BOO_ORIGINAL_CITY","0",1)
    let normal=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
    setenv("BOO_ORIGINAL_CITY","1",1);setenv("BOO_ORIGINAL_OPAQUE_DIR","/nonexistent-boo-shaders",1)
    let missing=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
    guard missing.originalOpaqueStatus.hasPrefix("Fallback") else {throw PreviewError("Missing source shader did not select fallback")}
    unsetenv("BOO_ORIGINAL_OPAQUE_DIR");setenv("BOO_ORIGINAL_CITY","0",1)
    let plain=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
    let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:320,height:180,mipmapped:false)
    desc.storageMode = .shared;desc.usage = .renderTarget
    guard let target=city.device.makeTexture(descriptor:desc) else {throw PreviewError("City graph target allocation failed")}
    var summary=[String](),first105:[UInt8]?=nil
    for seconds:Float in [86,105,175,250,275,335.5,350,105] {
        _ = try city.renderAndWait(to:target,seconds:seconds,showParticles:false)
        let selected=OriginalOpaqueRenderer.supportsCitySeconds(seconds)
        guard selected ? city.originalCityPackets>0 && city.originalCityBatches>0 && city.originalCityStatus.hasPrefix("Encoded") : city.originalCityPackets==0 && city.originalCityStatus.hasPrefix("Inactive") else {throw PreviewError("City route at \(seconds): \(city.originalCityStatus)")}
        if seconds==105 || seconds==175 || seconds==350 {guard city.originalGlassPackets>0 else {throw PreviewError("City overlay interrupted original glass at \(seconds): \(city.originalGlassStatus)")}}
        var actual=[UInt8](repeating:0,count:320*180*4);target.getBytes(&actual,bytesPerRow:320*4,from:MTLRegionMake2D(0,0,320,180),mipmapLevel:0)
        if seconds==105 {if let first105 {guard first105==actual else {throw PreviewError("City overlay seek/repeat differs")}} else {first105=actual}}
        if seconds==250 {
            guard city.originalOpaqueStatus.contains("wetness-v2 active") else {throw PreviewError("Source wetness not reported active")}
            _ = try dryCity.renderAndWait(to:target,seconds:seconds,showParticles:false)
            guard dryCity.originalOpaqueStatus.contains("wetness-v2 off") else {throw PreviewError("Disabled source wetness not reported")}
            var dry=[UInt8](repeating:0,count:actual.count);target.getBytes(&dry,bytesPerRow:320*4,from:MTLRegionMake2D(0,0,320,180),mipmapLevel:0)
            let changes=stride(from:0,to:actual.count,by:4).filter{actual[$0] != dry[$0] || actual[$0+1] != dry[$0+1] || actual[$0+2] != dry[$0+2]}.count
            guard changes>100 else {throw PreviewError("Source wetness changed only \(changes) pixels")}
            print("Source wetness on/off changed \(changes) pixels at 250s")
            _ = try litCity.renderAndWait(to:target,seconds:seconds,showParticles:false)
            guard litCity.originalOpaqueStatus.contains("practical lights active"),litCity.originalCityStatus.hasPrefix("Encoded") else {throw PreviewError("Source practical lights unavailable: \(litCity.originalOpaqueStatus)")}
            var lit=[UInt8](repeating:0,count:actual.count);target.getBytes(&lit,bytesPerRow:320*4,from:MTLRegionMake2D(0,0,320,180),mipmapLevel:0)
            let lightChanges=stride(from:0,to:actual.count,by:4).filter{actual[$0] != lit[$0] || actual[$0+1] != lit[$0+1] || actual[$0+2] != lit[$0+2]}.count
            guard lightChanges>10 else {throw PreviewError("Source practical lights changed only \(lightChanges) pixels")}
            print("Source practical lights on/off changed \(lightChanges) pixels at 250s")
        }
        _ = try normal.renderAndWait(to:target,seconds:seconds,showParticles:false)
        var base=[UInt8](repeating:0,count:actual.count);target.getBytes(&base,bytesPerRow:320*4,from:MTLRegionMake2D(0,0,320,180),mipmapLevel:0)
        let changed=stride(from:0,to:base.count,by:4).filter{base[$0] != actual[$0] || base[$0+1] != actual[$0+1] || base[$0+2] != actual[$0+2]}.count
        if selected {guard changed>0 else {throw PreviewError("City source overlay changed no pixels at \(seconds)")}} else {guard changed==0 else {throw PreviewError("Inactive city changed output at \(seconds)")}}
        summary.append("\(seconds):\(changed) (\(city.originalCityPackets)/\(city.originalCityBatches))")
    }
    _ = try missing.renderAndWait(to:target,seconds:105,showParticles:false)
    guard missing.originalCityStatus.hasPrefix("Fallback") && missing.originalCityPackets==0 else {throw PreviewError("City fallback was not reported")}
    var fallback=[UInt8](repeating:0,count:320*180*4);target.getBytes(&fallback,bytesPerRow:320*4,from:MTLRegionMake2D(0,0,320,180),mipmapLevel:0)
    _ = try plain.renderAndWait(to:target,seconds:105,showParticles:false)
    var expected=[UInt8](repeating:0,count:fallback.count);target.getBytes(&expected,bytesPerRow:320*4,from:MTLRegionMake2D(0,0,320,180),mipmapLevel:0)
    guard fallback==expected else {throw PreviewError("Missing-shader city fallback changed baseline")}
    setenv("BOO_ORIGINAL_OPAQUE_DIR",shader,1)
    print("PASS original city graph pixels changed vs existing city: \(summary.joined(separator:", ")); source glass, seek, cue and missing-shader fallback passed")
    exit(0)
}
if CommandLine.arguments.contains("--verify-extended-glass") {
    let film=URL(fileURLWithPath:CommandLine.arguments[1]), assets=URL(fileURLWithPath:CommandLine.arguments[2])
    guard let path=ProcessInfo.processInfo.environment["BOO_ORIGINAL_OPAQUE_DIR"] else {throw PreviewError("Source shader directory required")}
    let ref=URL(fileURLWithPath:path),bad=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:bad,withIntermediateDirectories:true);defer{try? FileManager.default.removeItem(at:bad)}
    try FileManager.default.copyItem(at:ref.appendingPathComponent("raster.metallib"),to:bad.appendingPathComponent("raster.metallib"))
    var bindings=try JSONSerialization.jsonObject(with:Data(contentsOf:ref.appendingPathComponent("metal-bindings.json"))) as! [String:Any]
    bindings.removeValue(forKey:"PSGlass");try JSONSerialization.data(withJSONObject:bindings).write(to:bad.appendingPathComponent("metal-bindings.json"))
    struct Sample {let t:Float;let w:Int;let active:Bool;let dawn:Bool}
    let samples=[Sample(t:86,w:320,active:true,dawn:true),Sample(t:90,w:320,active:false,dawn:true),
        Sample(t:250,w:320,active:true,dawn:true),Sample(t:275,w:320,active:false,dawn:true),
        Sample(t:350,w:448,active:true,dawn:true),Sample(t:350,w:320,active:false,dawn:false),Sample(t:86,w:320,active:true,dawn:true)]
    func captures(_ dir:String,_ extended:Bool,_ inject:Bool,_ badMap:Bool, prewarm:Bool=false)throws->[[UInt8]]{
        setenv("BOO_ORIGINAL_OPAQUE_DIR",dir,1);setenv("BOO_ORIGINAL_GLASS","1",1);setenv("BOO_ORIGINAL_CITY","1",1)
        setenv("BOO_ORIGINAL_GLASS_EXTENDED",extended ? "1":"0",1)
        let g=try TaipeiPipeline(libraryURL:film,useNeuralCaustics:false,assetRoot:assets);g.failExtendedGlassForTesting=inject
        if prewarm {
            g.prewarmSourceGlass()
            g.prewarmSourceGlass()
        }
        var rows=[[UInt8]]()
        for s in samples {
            let h=s.w*9/16,d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:s.w,height:h,mipmapped:false)
            d.usage = .renderTarget;d.storageMode = .shared
            guard let dest=g.device.makeTexture(descriptor:d) else{throw PreviewError("Output allocation failed")}
            _ = try g.renderAndWait(to:dest,seconds:s.t,showDawnGlass:s.dawn,showParticles:false)
            if prewarm && s.active && !badMap {
                let deadline = ProcessInfo.processInfo.systemUptime + 5
                while g.extendedGlassStatus.contains("still preparing") {
                    guard ProcessInfo.processInfo.systemUptime < deadline else { throw PreviewError("Async glass compilation timed out") }
                    Thread.sleep(forTimeInterval:0.01)
                    _ = try g.renderAndWait(to:dest,seconds:s.t,showDawnGlass:s.dawn,showParticles:false)
                }
            }
            if s.active && extended {
                let tag=badMap ? "Fallback before omission" : inject ? "Fallback after omission" : "Encoded"
                guard g.extendedGlassStatus.hasPrefix(tag) else{throw PreviewError("Extended glass state at \(s.t): \(g.extendedGlassStatus)")}
                if !badMap && !inject {
                    guard g.extendedGlassCopiedPixels>0 && g.extendedGlassCopiedPixels*100<=s.w*h*60 && g.originalGlassPackets==(s.t==350 ? 2:1) else{throw PreviewError("Invalid accepted glass plan")}
                    print("Extended glass at \(s.t)s encoded \(g.originalGlassPackets) packets and copied \(g.extendedGlassCopiedPixels) of \(s.w*h) pixels")
                }
            } else if g.extendedGlassCopiedPixels != 0 {throw PreviewError("Glass copy outside enabled cue")}
            var a=[UInt8](repeating:0,count:s.w*h*4)
            a.withUnsafeMutableBytes{dest.getBytes($0.baseAddress!,bytesPerRow:s.w*4,from:MTLRegionMake2D(0,0,s.w,h),mipmapLevel:0)}
            rows.append(a)
        }
        return rows
    }
    let old=try captures(path,false,false,false), active=try captures(path,true,false,false),recovered=try captures(path,true,true,false)
    let badOld=try captures(bad.path,false,false,true), badNew=try captures(bad.path,true,false,true)
    let warmed=try captures(path,true,false,false,prewarm:true)
    let warmBad=try captures(bad.path,true,false,true,prewarm:true)
    guard warmed==active && warmBad==badNew else {throw PreviewError("Prewarmed source glass or invalid binding fallback differs")}
    guard old==recovered && badOld==badNew && active.first==active.last else{throw PreviewError("Extended fallback, GPU recovery or reseek mismatch")}
    for i in samples.indices {
        let delta=stride(from:0,to:old[i].count,by:4).filter{j in (0..<3).contains{old[i][j+$0] != active[i][j+$0]}}.count
        print("Extended glass at \(samples[i].t)s: \(delta) final RGB pixels changed")
        if !samples[i].active && delta != 0 {throw PreviewError("Extended glass leaked outside cue")}
        if samples[i].active && delta==0 {throw PreviewError("No visible extended glass at \(samples[i].t)")}
    }
    print("PASS extended glass scene selection, full and cropped copies, missing-ABI fallback, exact recovery after draws, resize, seek and async prewarm image parity")
    exit(0)
}
if CommandLine.arguments.contains("--verify-original-glass") {
    let film=URL(fileURLWithPath:CommandLine.arguments[1]), assets=URL(fileURLWithPath:CommandLine.arguments[2])
    guard let path=ProcessInfo.processInfo.environment["BOO_ORIGINAL_OPAQUE_DIR"] else {throw PreviewError("Source shader directory required")}
    let ref=URL(fileURLWithPath:path),bad=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:bad,withIntermediateDirectories:true);defer{try? FileManager.default.removeItem(at:bad)}
    try FileManager.default.copyItem(at:ref.appendingPathComponent("raster.metallib"),to:bad.appendingPathComponent("raster.metallib"))
    var map=try JSONSerialization.jsonObject(with:Data(contentsOf:ref.appendingPathComponent("metal-bindings.json"))) as! [String:Any]
    map.removeValue(forKey:"PSGlass")
    try JSONSerialization.data(withJSONObject:map).write(to:bad.appendingPathComponent("metal-bindings.json"))
    struct Case {let t:Float;let w:Int;let expect:Bool;let allow:Bool}
    let cases=[Case(t:105,w:320,expect:true,allow:true),Case(t:175,w:320,expect:true,allow:true),
               Case(t:250,w:320,expect:false,allow:true),Case(t:350,w:448,expect:true,allow:true),
               Case(t:105,w:320,expect:false,allow:false),Case(t:350,w:320,expect:false,allow:false),
               Case(t:105,w:320,expect:true,allow:true)]
    func captures(_ dir:String,_ on:Bool,_ badMap:Bool)throws->[[UInt8]]{
        setenv("BOO_ORIGINAL_OPAQUE_DIR",dir,1);setenv("BOO_ORIGINAL_GLASS",on ? "1":"0",1)
        let g=try TaipeiPipeline(libraryURL:film,useNeuralCaustics:false,assetRoot:assets)
        var rows=[[UInt8]]()
        for c in cases {
            let h=c.w*9/16, d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:c.w,height:h,mipmapped:false)
            d.usage = .renderTarget;d.storageMode = .shared
            guard let target=g.device.makeTexture(descriptor:d) else{throw PreviewError("Glass test target allocation failed")}
            _ = try g.renderAndWait(to:target,seconds:c.t,showDawnGlass:c.allow,showParticles:false,showOrchidGlass:c.allow)
            guard (g.originalGlassPackets>0)==(on && !badMap && c.expect) else{throw PreviewError("Glass packet gate failed at \(c.t): \(g.originalGlassStatus)")}
            if badMap && c.expect {guard g.originalGlassStatus.hasPrefix("Fallback") else{throw PreviewError("Glass ABI fallback was not reported")}}
            var pixels=[UInt8](repeating:0,count:c.w*h*4)
            pixels.withUnsafeMutableBytes{target.getBytes($0.baseAddress!,bytesPerRow:c.w*4,from:MTLRegionMake2D(0,0,c.w,h),mipmapLevel:0)}
            rows.append(pixels)
        }
        return rows
    }
    let off=try captures(path,false,false), on=try captures(path,true,false), fallback=try captures(bad.path,true,true)
    guard off==fallback && on.first==on.last else{throw PreviewError("Glass fallback or repeat differs")}
    for i in cases.indices {
        var delta=0
        for j in stride(from:0,to:on[i].count,by:4) where (0..<3).contains(where:{on[i][j+$0] != off[i][j+$0]}) {delta+=1}
        print("Original glass graph at \(cases[i].t)s, width \(cases[i].w): \(delta) changed composite pixels")
        guard cases[i].expect ? delta>0 : delta==0 else{throw PreviewError("Unexpected glass difference at \(cases[i].t)")}
    }
    print("PASS original glass graph, selected HDR path vs prior glass, missing-ABI fallback, resize, cue gates, repeat seek")
    exit(0)
}
if CommandLine.arguments.contains("--verify-original-graph") {
    let library=URL(fileURLWithPath:CommandLine.arguments[1]), assets=URL(fileURLWithPath:CommandLine.arguments[2])
    guard let shader=ProcessInfo.processInfo.environment["BOO_ORIGINAL_OPAQUE_DIR"], !shader.isEmpty else { throw PreviewError("Original shader directory required") }
    let active=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
    guard active.originalOpaqueStatus.hasPrefix("Configured") else { throw PreviewError(active.originalOpaqueStatus) }
    let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:320,height:180,mipmapped:false)
    d.storageMode = .shared; d.usage = .renderTarget
    guard let target=active.device.makeTexture(descriptor:d) else { throw PreviewError("Original graph output allocation failed") }
    setenv("BOO_ORIGINAL_OPAQUE_DIR","/nonexistent-boo-shaders",1)
    let fallback=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
    guard fallback.originalOpaqueStatus.hasPrefix("Fallback") else { throw PreviewError("Missing shader did not select fallback") }
    unsetenv("BOO_ORIGINAL_OPAQUE_DIR")
    let normal=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:false,assetRoot:assets)
    var differences=[String]()
    for seconds:Float in [81,86,105,175,250,275,335.5,350] {
        _ = try active.renderAndWait(to:target,seconds:seconds,showParticles:false)
        let selected=OriginalOpaqueRenderer.supportsSeconds(seconds)
        guard active.originalOpaqueStatus.hasPrefix(selected ? "Encoded" : "Inactive") else { throw PreviewError("Overlay route at \(seconds): \(active.originalOpaqueStatus)") }
        if seconds==105 || seconds==175 { guard active.orchidGlassActive else { throw PreviewError("Overlay omitted orchid glass") } }
        if seconds==350 { guard active.dawnWindowActive else { throw PreviewError("Overlay omitted dawn window") } }
        var original=[UInt8](repeating:0,count:320*180*4); target.getBytes(&original,bytesPerRow:320*4,from:MTLRegionMake2D(0,0,320,180),mipmapLevel:0)
        _ = try normal.renderAndWait(to:target,seconds:seconds,showParticles:false)
        var base=[UInt8](repeating:0,count:original.count); target.getBytes(&base,bytesPerRow:320*4,from:MTLRegionMake2D(0,0,320,180),mipmapLevel:0)
        let changed=stride(from:0,to:base.count,by:4).filter { base[$0] != original[$0] || base[$0+1] != original[$0+1] || base[$0+2] != original[$0+2] }.count
        if selected { guard changed>10 else { throw PreviewError("Overlay changed only \(changed) pixels at \(seconds)") } }
        else { guard changed==0 else { throw PreviewError("Inactive overlay changed output at \(seconds)") } }
        differences.append("\(seconds):\(changed)")
        if seconds==105 {
            guard active.originalOpaqueStatus.contains("reflecting pool replaced") else {throw PreviewError("Source pool replacement not selected")}
            active.failSourcePoolForTesting=true
            _ = try active.renderAndWait(to:target,seconds:seconds,showParticles:false)
            active.failSourcePoolForTesting=false
            var restored=[UInt8](repeating:0,count:base.count);target.getBytes(&restored,bytesPerRow:320*4,from:MTLRegionMake2D(0,0,320,180),mipmapLevel:0)
            guard active.originalOpaqueStatus.contains("complete fallback frame restored"),restored==base,active.orchidGlassActive else {throw PreviewError("Failed source pool draw did not restore normal frame and glass")}
            _ = try active.renderAndWait(to:target,seconds:seconds,showParticles:false)
            var recovered=[UInt8](repeating:0,count:base.count);target.getBytes(&recovered,bytesPerRow:320*4,from:MTLRegionMake2D(0,0,320,180),mipmapLevel:0)
            guard recovered==original,active.originalOpaqueStatus.contains("reflecting pool replaced") else {throw PreviewError("Source pool did not recover after failure")}
            _ = try fallback.renderAndWait(to:target,seconds:seconds,showParticles:false)
            var fallbackPixels=[UInt8](repeating:0,count:base.count); target.getBytes(&fallbackPixels,bytesPerRow:320*4,from:MTLRegionMake2D(0,0,320,180),mipmapLevel:0)
            guard base==fallbackPixels && normal.orchidGlassActive && fallback.orchidGlassActive else { throw PreviewError("Missing-shader fallback did not preserve normal graph and glass") }
        }
    }
    // Full-film source fields are generated before the overlay and consumed
    // in the same command. Invalid timing deliberately exercises zero fallback.
    var first105: [UInt8] = []
    for seconds: Float in [105, 148, 154, 105] {
        _ = try active.renderAndWait(to:target,seconds:seconds,showParticles:false)
        guard active.originalTensorStatus.hasPrefix("Fallback: source overlay scalar field") else {
            throw PreviewError("Scalar source field not dispatched at \(seconds): \(active.originalTensorStatus)")
        }
        var field=[UInt8](repeating:0,count:320*180*4)
        target.getBytes(&field,bytesPerRow:320*4,from:MTLRegionMake2D(0,0,320,180),mipmapLevel:0)
        if seconds==105 && first105.isEmpty { first105=field }
        else if seconds==105 && field != first105 { throw PreviewError("Source field seek return changed deterministic frame") }
        _ = try active.renderAndWait(to:target,seconds:seconds,showParticles:false,filmSample:-1)
        guard active.originalTensorStatus.contains("inconsistent film sample") else { throw PreviewError("Invalid sample did not select zero-field fallback") }
        var zero=[UInt8](repeating:0,count:field.count)
        target.getBytes(&zero,bytesPerRow:320*4,from:MTLRegionMake2D(0,0,320,180),mipmapLevel:0)
        let changed=stride(from:0,to:field.count,by:4).filter { field[$0] != zero[$0] || field[$0+1] != zero[$0+1] || field[$0+2] != zero[$0+2] }.count
        guard changed>0 else { throw PreviewError("Source scalar field produced no visible change at \(seconds)") }
        print("Source scalar field at \(seconds)s: GPU-completed frame differs from zero-field fallback in \(changed) pixels")
    }
    setenv("BOO_ORIGINAL_OPAQUE_DIR",shader,1)
    let neural=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:true,assetRoot:assets)
    if neural.usesNeuralCaustics {
        for seconds:Float in [105,154] {
            _ = try neural.renderAndWait(to:target,seconds:seconds,showParticles:false)
            guard neural.originalTensorStatus.hasPrefix("Encoded: source overlay SIREN field"),
                  neural.originalOpaqueStatus.hasPrefix("Encoded") else { throw PreviewError("Neural source overlay was not encoded") }
            var field=[UInt8](repeating:0,count:320*180*4)
            target.getBytes(&field,bytesPerRow:320*4,from:MTLRegionMake2D(0,0,320,180),mipmapLevel:0)
            _ = try neural.renderAndWait(to:target,seconds:seconds,showParticles:false,filmSample:-1)
            guard neural.originalTensorStatus.contains("inconsistent film sample") else { throw PreviewError("Neural invalid-sample fallback failed") }
            var zero=[UInt8](repeating:0,count:field.count)
            target.getBytes(&zero,bytesPerRow:320*4,from:MTLRegionMake2D(0,0,320,180),mipmapLevel:0)
            let changed=stride(from:0,to:field.count,by:4).filter { field[$0] != zero[$0] || field[$0+1] != zero[$0+1] || field[$0+2] != zero[$0+2] }.count
            guard changed>0 else { throw PreviewError("SIREN source field produced no visible change at \(seconds)") }
            print("Source SIREN field at \(seconds)s: GPU-completed frame differs from zero-field fallback in \(changed) pixels")
        }
    } else { print("Source SIREN graph check skipped: supported GPU unavailable") }
    print("Original opaque graph: GPU-completed source overlay versus fallback changed pixels at \(differences.joined(separator:", ")); cue and glass fallbacks passed")
    exit(0)
}
if CommandLine.arguments.count == 5 && CommandLine.arguments[4] == "--verify-shadow-fallback" {
    let fallback = try TaipeiPipeline(libraryURL: URL(fileURLWithPath: CommandLine.arguments[1]), useNeuralCaustics: true,
                                      assetRoot: URL(fileURLWithPath: CommandLine.arguments[2]), useRayShadow: true)
    guard fallback.rayShadowUnavailableReason != nil && !fallback.rayShadowSelected(at: 48) else {
        throw PreviewError("Animated-orchid shadow guard did not report an inactive fallback")
    }
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 320, height: 180, mipmapped: false)
    d.storageMode = .private; d.usage = .renderTarget
    guard let texture = fallback.device.makeTexture(descriptor: d) else { throw PreviewError("Fallback target allocation failed") }
    _ = try fallback.renderAndWait(to: texture, seconds: 48)
    print("Partial ray shadows: animated-orchid guard reports fallback and baseline graph renders")
    exit(0)
}
if CommandLine.arguments.contains("--verify-particle-fallback") {
    let fallback=try TaipeiPipeline(libraryURL:URL(fileURLWithPath:CommandLine.arguments[1]),useNeuralCaustics:false,
                                    assetRoot:URL(fileURLWithPath:CommandLine.arguments[2]))
    let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:320,height:180,mipmapped:false)
    d.storageMode = .shared; d.usage = .renderTarget
    guard let active=fallback.device.makeTexture(descriptor:d),let disabled=fallback.device.makeTexture(descriptor:d) else { throw PreviewError("Particle fallback output allocation failed") }
    _ = try fallback.renderAndWait(to:active,seconds:48)
    guard case .unavailable(let reason)=fallback.particleStatus, !reason.isEmpty else { throw PreviewError("Particle failure was not reported") }
    _ = try fallback.renderAndWait(to:disabled,seconds:48,showParticles:false)
    var a=[UInt8](repeating:0,count:320*180*4), b=a
    a.withUnsafeMutableBytes { active.getBytes($0.baseAddress!,bytesPerRow:320*4,from:MTLRegionMake2D(0,0,320,180),mipmapLevel:0) }
    b.withUnsafeMutableBytes { disabled.getBytes($0.baseAddress!,bytesPerRow:320*4,from:MTLRegionMake2D(0,0,320,180),mipmapLevel:0) }
    guard a==b else { throw PreviewError("Particle fallback changed the baseline graph") }
    print("Particle fallback: missing shader or cue reported; baseline graph rendered unchanged")
    exit(0)
}
if CommandLine.arguments.contains("--verify-rotor-fallback") {
    let fallback=try TaipeiPipeline(libraryURL:URL(fileURLWithPath:CommandLine.arguments[1]),useNeuralCaustics:false,
                                    assetRoot:URL(fileURLWithPath:CommandLine.arguments[2]))
    let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:320,height:180,mipmapped:false)
    d.storageMode = .shared; d.usage = .renderTarget
    guard let active=fallback.device.makeTexture(descriptor:d),let disabled=fallback.device.makeTexture(descriptor:d) else { throw PreviewError("Rotor fallback output allocation failed") }
    _ = try fallback.renderAndWait(to:active,seconds:250)
    guard case .unavailable(let reason)=fallback.particleStatus, !reason.isEmpty else { throw PreviewError("Missing rotor shader was not reported") }
    _ = try fallback.renderAndWait(to:disabled,seconds:250,showParticles:false)
    var a=[UInt8](repeating:0,count:320*180*4),b=a
    a.withUnsafeMutableBytes { active.getBytes($0.baseAddress!,bytesPerRow:320*4,from:MTLRegionMake2D(0,0,320,180),mipmapLevel:0) }
    b.withUnsafeMutableBytes { disabled.getBytes($0.baseAddress!,bytesPerRow:320*4,from:MTLRegionMake2D(0,0,320,180),mipmapLevel:0) }
    guard a==b else { throw PreviewError("Rotor fallback changed the baseline graph") }
    _ = try fallback.renderAndWait(to:active,seconds:48)
    guard case .drawn(65536)=fallback.particleStatus else { throw PreviewError("Missing rotor shader disabled ordinary particles") }
    print("Rotor fallback: missing shader reported and baseline preserved; ordinary particles remain available")
    exit(0)
}
if CommandLine.arguments.contains("--verify-sanctuary-fallback") {
    let fallback=try TaipeiPipeline(libraryURL:URL(fileURLWithPath:CommandLine.arguments[1]),useNeuralCaustics:false,
                                    assetRoot:URL(fileURLWithPath:CommandLine.arguments[2]))
    guard fallback.sanctuaryUnavailableReason != nil else { throw PreviewError("Missing sanctuary shader was not reported") }
    let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:320,height:180,mipmapped:false)
    d.storageMode = .shared; d.usage = .renderTarget
    guard let actual=fallback.device.makeTexture(descriptor:d),let placeholder=fallback.device.makeTexture(descriptor:d) else { throw PreviewError("Sanctuary fallback output allocation failed") }
    _ = try fallback.renderAndWait(to:actual,seconds:175)
    _ = try fallback.renderAndWait(to:placeholder,seconds:175,showSanctuarySky:false)
    var a=[UInt8](repeating:0,count:320*180*4),b=a
    a.withUnsafeMutableBytes { actual.getBytes($0.baseAddress!,bytesPerRow:320*4,from:MTLRegionMake2D(0,0,320,180),mipmapLevel:0) }
    b.withUnsafeMutableBytes { placeholder.getBytes($0.baseAddress!,bytesPerRow:320*4,from:MTLRegionMake2D(0,0,320,180),mipmapLevel:0) }
    guard a==b else { throw PreviewError("Sanctuary fallback did not retain the neutral background") }
    print("Sanctuary fallback: missing sky shader reported and neutral background preserved")
    exit(0)
}
if CommandLine.arguments.contains("--verify-shanghai-fallback") {
    let fallback=try TaipeiPipeline(libraryURL:URL(fileURLWithPath:CommandLine.arguments[1]),useNeuralCaustics:false,
                                    assetRoot:URL(fileURLWithPath:CommandLine.arguments[2]))
    guard fallback.shanghaiUnavailableReason != nil else { throw PreviewError("Missing Shanghai sky shader was not reported") }
    let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:320,height:180,mipmapped:false)
    d.storageMode = .shared; d.usage = .renderTarget
    guard let actual=fallback.device.makeTexture(descriptor:d),let placeholder=fallback.device.makeTexture(descriptor:d) else { throw PreviewError("Shanghai fallback output allocation failed") }
    _ = try fallback.renderAndWait(to:actual,seconds:86)
    _ = try fallback.renderAndWait(to:placeholder,seconds:86,showShanghaiSky:false)
    var a=[UInt8](repeating:0,count:320*180*4),b=a
    a.withUnsafeMutableBytes { actual.getBytes($0.baseAddress!,bytesPerRow:320*4,from:MTLRegionMake2D(0,0,320,180),mipmapLevel:0) }
    b.withUnsafeMutableBytes { placeholder.getBytes($0.baseAddress!,bytesPerRow:320*4,from:MTLRegionMake2D(0,0,320,180),mipmapLevel:0) }
    guard a==b else { throw PreviewError("Shanghai fallback did not retain the neutral background") }
    print("Shanghai fallback: missing sky shader reported and neutral background preserved")
    exit(0)
}
if CommandLine.arguments.contains("--verify-shenzhen-fallback") {
    let fallback=try TaipeiPipeline(libraryURL:URL(fileURLWithPath:CommandLine.arguments[1]),useNeuralCaustics:false,
                                    assetRoot:URL(fileURLWithPath:CommandLine.arguments[2]))
    guard fallback.shenzhenUnavailableReason != nil else { throw PreviewError("Missing shenzhen shader was not reported") }
    let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:320,height:180,mipmapped:false)
    d.storageMode = .shared; d.usage = .renderTarget
    guard let actual=fallback.device.makeTexture(descriptor:d),let placeholder=fallback.device.makeTexture(descriptor:d) else { throw PreviewError("Shenzhen fallback output allocation failed") }
    _ = try fallback.renderAndWait(to:actual,seconds:250)
    _ = try fallback.renderAndWait(to:placeholder,seconds:250,showShenzhenSky:false)
    var a=[UInt8](repeating:0,count:320*180*4),b=a
    a.withUnsafeMutableBytes { actual.getBytes($0.baseAddress!,bytesPerRow:320*4,from:MTLRegionMake2D(0,0,320,180),mipmapLevel:0) }
    b.withUnsafeMutableBytes { placeholder.getBytes($0.baseAddress!,bytesPerRow:320*4,from:MTLRegionMake2D(0,0,320,180),mipmapLevel:0) }
    guard a==b else { throw PreviewError("Shenzhen fallback did not retain the neutral background") }
    print("Shenzhen fallback: missing sky shader reported and neutral background preserved")
    exit(0)
}
if CommandLine.arguments.contains("--verify-environment-fallback") {
    let fallback=try TaipeiPipeline(libraryURL:URL(fileURLWithPath:CommandLine.arguments[1]),useNeuralCaustics:false,
                                    assetRoot:URL(fileURLWithPath:CommandLine.arguments[2]))
    guard fallback.environmentUsesFallback else { throw PreviewError("Missing environment did not select fallback") }
    let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:320,height:180,mipmapped:false)
    d.storageMode = .private; d.usage = .renderTarget
    guard let texture=fallback.device.makeTexture(descriptor:d) else { throw PreviewError("Environment fallback output allocation failed") }
    _ = try fallback.renderAndWait(to:texture,seconds:350)
    guard fallback.dawnWindowActive else { throw PreviewError("Window failed with environment fallback") }
    print("Missing original HDRI: neutral source fallback selected; dawn window graph rendered")
    exit(0)
}
guard CommandLine.arguments.count == 4 else { fatalError("Usage: film-integration <metallib> <assets> <capture.png>") }
let pipeline = try TaipeiPipeline(libraryURL: URL(fileURLWithPath: CommandLine.arguments[1]), useNeuralCaustics: true,
                                  assetRoot: URL(fileURLWithPath: CommandLine.arguments[2]))
let width=640, height=360
let routeChecks: [(Float, FilmBackgroundRoute)] = [
    (81.999, .taipeiPrototype), (82, .shanghaiSky),
    (89.999, .shanghaiSky), (90, .sanctuarySky),
    (149.999, .sanctuarySky), (150, .sanctuarySky),
    (194.999, .sanctuarySky), (195, .sanctuarySky),
    (244.999, .sanctuarySky), (245, .shenzhenSky),
    (274.999, .shenzhenSky), (275, .taipeiPrototype),
    (294.999, .taipeiPrototype), (295, .orbital),
    (300.999, .orbital), (301, .taipeiPrototype),
    (335.499, .taipeiPrototype), (335.5, .neutralPlaceholder),
    (338.499, .neutralPlaceholder), (338.5, .dawnClearSky),
    (359.999, .dawnClearSky), (360, .taipeiPrototype),
]
for (seconds, expected) in routeChecks {
    guard filmBackgroundRoute(at: seconds) == expected else { throw PreviewError("Wrong background route at \(seconds)s") }
}
for (sample, expected): (Int64,FilmBackgroundRoute) in [
    (82*48000-1,.taipeiPrototype), (82*48000,.shanghaiSky),
    (90*48000-1,.shanghaiSky), (90*48000,.sanctuarySky)
] {
    guard filmBackgroundRoute(at:Float(Double(sample)/48000)) == expected else {
        throw PreviewError("Shanghai sky route mismatch at sample \(sample)")
    }
}
for seconds: Float in [335.5, 338.499] {
    let depth = try pipeline.backgroundDepthForVerification(seconds: seconds, width: width, height: height)
    guard depth.allSatisfy({ $0 == 1000 }) else { throw PreviewError("Placeholder depth is not uniformly far at \(seconds)s") }
}
for seconds: Float in [82, 86, 89.999, 90, 148, 150, 154, 175, 194.999, 195, 196, 244.999, 245, 250, 274.999, 295, 298, 300.999, 338.5, 350, 359.999] {
    let depth = try pipeline.backgroundDepthForVerification(seconds: seconds, width: width, height: height)
    guard depth.allSatisfy({ $0 == 3200 }) else { throw PreviewError("Authored sky distance differs from the source shader at \(seconds)s") }
}
let taipeiDepth = try pipeline.backgroundDepthForVerification(seconds: 48, width: width, height: height)
guard taipeiDepth.contains(where: { $0.isFinite && $0 > 0 && $0 < 999 }) else {
    throw PreviewError("Taipei scene did not retain a finite foreground occluder")
}
print("Background routes: placeholder and authored-sky far depths, Taipei foreground depth, and route boundaries verified")
// Exercise the exact mesh MRT shader with controlled distances. The main scene
// comparison alone cannot establish that hidden fragments were rejected.
func verifyMeshOcclusion() throws {
    let device=pipeline.device
    let library=try device.makeLibrary(URL:URL(fileURLWithPath:CommandLine.arguments[1]))
    let mesh=try FilmMeshRenderer(device:device,library:library,assetRoot:URL(fileURLWithPath:CommandLine.arguments[2]),
                                   colorFormat:.rgba16Float,sceneOcclusion:true)
    func run(_ sceneDepth: Float, _ seconds: Float) throws -> Int {
        func texture(_ format:MTLPixelFormat,_ usage:MTLTextureUsage) throws -> MTLTexture {
            let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:format,width:width,height:height,mipmapped:false)
            d.storageMode = .shared; d.usage=usage
            guard let t=device.makeTexture(descriptor:d) else { throw PreviewError("Occlusion test texture allocation failed") }
            return t
        }
        let source=try texture(.r32Float,.shaderRead), color=try texture(.rgba16Float,.renderTarget)
        let distance=try texture(.r32Float,.renderTarget), depth=try texture(.depth32Float,.renderTarget)
        let values=[Float](repeating:sceneDepth,count:width*height)
        values.withUnsafeBytes { source.replace(region:MTLRegionMake2D(0,0,width,height),mipmapLevel:0,withBytes:$0.baseAddress!,bytesPerRow:width*4) }
        let pass=MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture=color; pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor=MTLClearColorMake(0,0,0,0)
        pass.colorAttachments[1].texture=distance; pass.colorAttachments[1].loadAction = .clear; pass.colorAttachments[1].storeAction = .store
        pass.colorAttachments[1].clearColor=MTLClearColorMake(0,0,0,0)
        pass.depthAttachment.texture=depth; pass.depthAttachment.loadAction = .clear; pass.depthAttachment.clearDepth=1
        guard let command=pipeline.queue.makeCommandBuffer(), let encoder=command.makeRenderCommandEncoder(descriptor:pass) else {
            throw PreviewError("Occlusion test encoder failed")
        }
        mesh.encode(encoder,seconds:seconds,aspect:Float(width)/Float(height),textured:true,sceneDistance:source)
        encoder.endEncoding(); command.commit(); command.waitUntilCompleted()
        guard command.status == .completed else { throw PreviewError("Occlusion test GPU failed") }
        var distances=[Float](repeating:0,count:width*height)
        distances.withUnsafeMutableBytes { distance.getBytes($0.baseAddress!,bytesPerRow:width*4,from:MTLRegionMake2D(0,0,width,height),mipmapLevel:0) }
        guard distances.allSatisfy({ $0.isFinite && $0 >= 0 && $0 < 1000 }) else { throw PreviewError("Invalid mesh distance output") }
        return distances.filter { $0 > 0 }.count
    }
    guard mesh.dawnWindowSubmeshCount > 0 && !mesh.environmentUsesFallback && mesh.environmentTexture.width == 512 &&
          mesh.environmentTexture.height == 256 && mesh.environmentTexture.arrayLength == 3 && mesh.environmentTexture.mipmapLevelCount == 9 else {
        throw PreviewError("Dawn window mesh or authored environment texture missing")
    }
    let envData=try Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[2]).appendingPathComponent("textures/pbr_ibl_env.btex"))
    var sliceBytes=0
    for mip in 0..<9 { sliceBytes += max(1,512 >> mip) * max(1,256 >> mip) * 8 }
    for slice in [0,2] {
        let x=123,y=45,offset=64+slice*sliceBytes+(y*512+x)*8
        guard envData.count >= offset+8 else { throw PreviewError("Environment source is truncated") }
        var texel=[UInt8](repeating:0,count:8)
        texel.withUnsafeMutableBytes { mesh.environmentTexture.getBytes($0.baseAddress!,bytesPerRow:8,bytesPerImage:8,
            from:MTLRegionMake2D(x,y,1,1),mipmapLevel:0,slice:slice) }
        guard texel.elementsEqual(envData[offset..<(offset+8)]) else { throw PreviewError("Environment slice GPU upload differs from source") }
    }
    func runWindow(_ sceneDepth: Float, _ depthClear: Double, orchid: Bool = false, time: Float = 175) throws -> Int {
        func texture(_ format: MTLPixelFormat, _ usage: MTLTextureUsage) throws -> MTLTexture {
            let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:format,width:width,height:height,mipmapped:false)
            d.storageMode = .shared; d.usage=usage
            guard let t=device.makeTexture(descriptor:d) else { throw PreviewError("Window test texture allocation failed") }; return t
        }
        let source=try texture(.r32Float,.shaderRead), snapshot=try texture(.rgba16Float,.shaderRead)
        let color=try texture(.rgba16Float,.renderTarget), distance=try texture(.r32Float,.renderTarget), depth=try texture(.depth32Float,.renderTarget)
        let values=[Float](repeating:sceneDepth,count:width*height)
        values.withUnsafeBytes { source.replace(region:MTLRegionMake2D(0,0,width,height),mipmapLevel:0,withBytes:$0.baseAddress!,bytesPerRow:width*4) }
        let rgba=[UInt16](repeating:0x3800,count:width*height*4)
        rgba.withUnsafeBytes { snapshot.replace(region:MTLRegionMake2D(0,0,width,height),mipmapLevel:0,withBytes:$0.baseAddress!,bytesPerRow:width*8) }
        let pass=MTLRenderPassDescriptor(); pass.colorAttachments[0].texture=color; pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[1].texture=distance; pass.colorAttachments[1].loadAction = .clear; pass.colorAttachments[1].storeAction = .store
        pass.depthAttachment.texture=depth; pass.depthAttachment.loadAction = .clear; pass.depthAttachment.clearDepth=depthClear
        guard let command=pipeline.queue.makeCommandBuffer(),let encoder=command.makeRenderCommandEncoder(descriptor:pass) else { throw PreviewError("Window test encoder failed") }
        if orchid {
            mesh.encodeOrchidGlass(encoder,seconds:time,aspect:Float(width)/Float(height),sceneColor:snapshot,sceneDistance:source)
        } else {
            mesh.encodeDawnWindow(encoder,seconds:350,aspect:Float(width)/Float(height),sceneColor:snapshot,sceneDistance:source)
        }
        encoder.endEncoding();command.commit();command.waitUntilCompleted()
        guard command.status == .completed else { throw PreviewError("Window test GPU failed: \(String(describing:command.error))") }
        var result=[Float](repeating:0,count:width*height)
        result.withUnsafeMutableBytes { distance.getBytes($0.baseAddress!,bytesPerRow:width*4,from:MTLRegionMake2D(0,0,width,height),mipmapLevel:0) }
        guard result.allSatisfy({$0.isFinite && $0>=0 && $0<3200}) else { throw PreviewError("Invalid window distance") }
        return result.filter{$0>0}.count
    }
    let foreground=try runWindow(0.01,1), depthOccluded=try runWindow(3200,0), windowVisible=try runWindow(3200,1)
    guard foreground==0 && depthOccluded==0 && windowVisible>500 else { throw PreviewError("Window occlusion failed: \(foreground)/\(depthOccluded)/\(windowVisible)") }
    print("Dawn window: \(mesh.dawnWindowSubmeshCount) source submeshes; scene-distance and depth occlude all fragments; \(windowVisible) appear against far background")
    guard mesh.orchidGlassAvailable else { throw PreviewError("Orchid glass pipeline unavailable") }
    for time: Float in [105, 175, 196] {
        let orchidNear=try runWindow(0.01,1,orchid:true,time:time), orchidDepth=try runWindow(3200,0,orchid:true,time:time), orchidFar=try runWindow(3200,1,orchid:true,time:time)
        guard orchidNear==0 && orchidDepth==0 && orchidFar>500 else { throw PreviewError("Orchid glass occlusion failed at \(time)s: \(orchidNear)/\(orchidDepth)/\(orchidFar)") }
        print("Orchid glass \(time)s: scene-distance and hardware depth occlude all fragments; \(orchidFar) appear against far background")
    }
    for seconds: Float in [48, 86, 175, 250, 350] {
        let hidden=try run(0.01, seconds), visible=try run(1000, seconds)
        guard hidden == 0 && visible > 500 else { throw PreviewError("Depth occlusion failed at \(seconds): hidden \(hidden), visible \(visible)") }
        print("Mesh depth \(seconds)s: \(hidden) fragments behind near surface; \(visible) visible against far surface")
    }
}
try verifyMeshOcclusion()
func frame(_ seconds: Float, _ mesh: Bool, _ renderer: TaipeiPipeline = pipeline, _ glass: Bool = true, _ clouds: Bool = true, _ particles: Bool = true, _ sanctuary: Bool = true, _ orchid: Bool = true, _ shenzhenSky: Bool = true, _ shanghaiSky: Bool = true) throws -> ([UInt8], Double) {
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
    d.storageMode = .shared
    d.usage = .renderTarget
    guard let texture=renderer.device.makeTexture(descriptor:d) else { throw PreviewError("No output texture") }
    let ms=try renderer.renderAndWait(to:texture, seconds:seconds, showMesh:mesh, showDawnGlass:glass, showDawnClouds:clouds, showParticles:particles, showSanctuarySky:sanctuary, showOrchidGlass:orchid, showShenzhenSky:shenzhenSky, showShanghaiSky:shanghaiSky)
    var bytes=[UInt8](repeating:0,count:width*height*4)
    bytes.withUnsafeMutableBytes { texture.getBytes($0.baseAddress!, bytesPerRow:width*4, from:MTLRegionMake2D(0,0,width,height), mipmapLevel:0) }
    return (bytes,ms)
}
func directorSky(_ seconds:Float,_ mood:FilmDirectorMood?) throws -> [UInt8] {
    let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:width,height:height,mipmapped:false)
    d.storageMode = .shared; d.usage = .renderTarget
    guard let t=pipeline.device.makeTexture(descriptor:d) else { throw PreviewError("Director sky test allocation failed") }
    _ = try pipeline.renderAndWait(to:t,seconds:seconds,showMesh:false,showParticles:false,directorMood:mood)
    var bytes=[UInt8](repeating:0,count:width*height*4)
    bytes.withUnsafeMutableBytes { t.getBytes($0.baseAddress!,bytesPerRow:width*4,from:MTLRegionMake2D(0,0,width,height),mipmapLevel:0) }
    return bytes
}
let defaultHaze=try directorSky(175,nil)
let controlledHaze=try directorSky(175,FilmDirectorMood(lightTension:0,bloom:1,spectralShift:1))
let changedHaze=stride(from:0,to:defaultHaze.count,by:4).reduce(0) { count,i in
    count + ((defaultHaze[i] != controlledHaze[i] || defaultHaze[i+1] != controlledHaze[i+1] || defaultHaze[i+2] != controlledHaze[i+2]) ? 1 : 0)
}
guard changedHaze>100, try directorSky(140,nil)==directorSky(140,FilmDirectorMood(lightTension:0,bloom:1,spectralShift:1)) else {
    throw PreviewError("Director spotlight inputs did not affect only the sanctuary haze")
}
print("Director spotlight: \(changedHaze) pixels changed at 175s; 140s sky unchanged")
if let model=ProcessInfo.processInfo.environment["BOO_DIRECTOR_MODEL"] {
    let cues=URL(fileURLWithPath:CommandLine.arguments[2]).appendingPathComponent("cues/film_360s.json").path
    let pilot=try FilmDirectorPilot(cuePath:cues,modelPath:model)
    var bands=FilmAudioBandSnapshot(); bands.rms=0.4; bands.frameCount=512; bands.sequence=2
    bands.filmFrameStart=175*48000; bands.hostTime=mach_absolute_time()
    let first=pilot.updateFrame(175*48000,timelineSequence:0,dtSeconds:1.0/60,paused:false,hasBands:true,bands:bands)
    guard first.valid.boolValue && !first.neural.boolValue && first.liveAudio.boolValue else { throw PreviewError("Director did not enter scripted warmup with the test audio block") }
    let deadline=Date().addingTimeInterval(10)
    while !pilot.statusDescription.contains("sample available") && Date()<deadline { Thread.sleep(forTimeInterval:0.01) }
    bands.hostTime=mach_absolute_time()
    let inference=pilot.updateFrame(175*48000,timelineSequence:0,dtSeconds:1.0/60,paused:false,hasBands:true,bands:bands)
    guard inference.valid.boolValue && inference.neural.boolValue && inference.liveAudio.boolValue else { throw PreviewError("Core ML director sample unavailable") }
    let actual=try directorSky(175,FilmDirectorMood(lightTension:inference.lightTension,bloom:inference.bloom,spectralShift:inference.spectralShift))
    let pixels=stride(from:0,to:actual.count,by:4).reduce(0) { count,i in
        count + ((actual[i] != defaultHaze[i] || actual[i+1] != defaultHaze[i+1] || actual[i+2] != defaultHaze[i+2]) ? 1 : 0)
    }
    guard pixels>100 else { throw PreviewError("Core ML sample did not affect the sanctuary spotlight") }
    pilot.beginSeek(7)
    let stale=pilot.updateFrame(175*48000,timelineSequence:0,dtSeconds:1.0/60,paused:false,hasBands:true,bands:bands)
    guard !stale.valid.boolValue else { throw PreviewError("Old presented timeline was accepted after seek") }
    print("Director pilot: Core ML sample and live-block fixture changed \(pixels) sanctuary pixels; pre-seek timeline rejected")
}
// Compare the film-only scene against the unchanged prototype translation.
// 48s exercises the Taipei route; 95s and 105s use the sanctuary sky.
if let refPath = ProcessInfo.processInfo.environment["BOO_ORCHID_REFERENCE_LIBRARY"] {
    let reference = try TaipeiPipeline(libraryURL: URL(fileURLWithPath:refPath), useNeuralCaustics:true,
                                      assetRoot: URL(fileURLWithPath:CommandLine.arguments[2]))
    func pixelDifferences(_ a:[UInt8],_ b:[UInt8]) -> Int {
        stride(from:0,to:a.count,by:4).reduce(0) { n,i in
            n + ((a[i] != b[i] || a[i+1] != b[i+1] || a[i+2] != b[i+2]) ? 1 : 0)
        }
    }
    let (old48,_) = try frame(48,true,reference)
    let (new48,_) = try frame(48,true)
    let (old95,_) = try frame(95,true,reference)
    let (new95,_) = try frame(95,true)
    let (old105,_) = try frame(105,true,reference)
    let (new105,_) = try frame(105,true)
    let (background95,_) = try frame(95,false)
    let (background105,_) = try frame(105,false)
    let (old175,_) = try frame(175,true,reference)
    let (new175,_) = try frame(175,true)
    let diff48=pixelDifferences(old48,new48), diff95=pixelDifferences(old95,new95), diff105=pixelDifferences(old105,new105)
    let mesh95=pixelDifferences(new95,background95), mesh105=pixelDifferences(new105,background105)
    guard diff48 > 1000 && mesh95 > 1000 && mesh105 > 1000 && old95 == new95 && old105 == new105 && old175 == new175 else {
        throw PreviewError("Film-only flower suppression check failed: 48s \(diff48), 95s \(diff95), 105s \(diff105), mesh \(mesh95)/\(mesh105), sanctuary unchanged \(old175 == new175)")
    }
    print("Film-only flower suppression: \(diff48) pixels differ at 48s; 95/105s sky output and 175s sanctuary unchanged by shader; authored meshes change \(mesh95)/\(mesh105) pixels at 95/105s")
}
// Verify the original sample-level cue/scene boundaries through the actual
// encoder, including the Shenzhen rotor-wash interval.
let particleBoundaryCases:[(Int64,Bool,Int)] = [
    (0,true,65536), (45*48000-1,true,65536), (45*48000,true,65536),
    (82*48000-1,true,65536), (82*48000,false,0), (90*48000-1,false,0), (90*48000,true,65536),
    (100*48000,true,65536), (150*48000,true,65536), (195*48000-1,true,65536), (195*48000,true,102400),
    (245*48000-1,true,102400), (245*48000,true,-1), (275*48000-1,true,-1), (275*48000,true,65536),
    (295*48000-1,true,65536), (295*48000,false,0), (301*48000-1,false,0), (301*48000,true,65536),
    (338*48000,true,65536), (360*48000,false,0),
]
let particleTargetDesc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:320,height:180,mipmapped:false)
particleTargetDesc.storageMode = .private; particleTargetDesc.usage = .renderTarget
guard let particleTarget=pipeline.device.makeTexture(descriptor:particleTargetDesc) else { throw PreviewError("Particle boundary target allocation failed") }
for (sample,expectedDraw,count) in particleBoundaryCases {
    _ = try pipeline.renderAndWait(to:particleTarget,seconds:Float(Double(sample)/48000),filmSample:sample)
    switch pipeline.particleStatus {
    case .drawn(let actual) where expectedDraw && actual==count: break
    case .rotorWash where expectedDraw && count == -1: break
    case .skipped where !expectedDraw: break
    default: throw PreviewError("Particle route/count mismatch at sample \(sample): \(pipeline.particleStatus)")
    }
}
print("Particle scene/cue boundaries: \(particleBoundaryCases.count) exact samples and source budgets verified")
let (withMesh, ms)=try frame(48,true)
let (repeatFrame,_)=try frame(48,true)
let (withoutParticles,_)=try frame(48,true,pipeline,true,true,false)
let (mutinyWithParticles,_)=try frame(220,true)
let (mutinyWithoutParticles,_)=try frame(220,true,pipeline,true,true,false)
let (withoutMesh,_)=try frame(48,false)
let (shanghai,_)=try frame(86,true)
let (shanghaiNeutral,_)=try frame(86,true,pipeline,true,true,true,true,true,true,false)
let shanghaiSkyPixels=stride(from:0,to:shanghai.count,by:4).reduce(0) { n,i in
    n + ((shanghai[i] != shanghaiNeutral[i] || shanghai[i+1] != shanghaiNeutral[i+1] || shanghai[i+2] != shanghaiNeutral[i+2]) ? 1 : 0)
}
guard shanghaiSkyPixels>1000 else { throw PreviewError("Shanghai sky did not affect the graph") }
print("Shanghai sky: \(shanghaiSkyPixels) final pixels differ from neutral fallback at 86s")
let (shanghaiReference,_)=try frame(86,false)
let (shenzhen,_)=try frame(250,true)
let (shenzhenWithoutWash,_)=try frame(250,true,pipeline,true,true,false)
let (shenzhenReference,_)=try frame(250,false)
let (shenzhenNeutral,_)=try frame(250,true,pipeline,true,true,true,true,true,false)
let shenzhenSkyPixels=stride(from:0,to:shenzhen.count,by:4).reduce(0) { n,i in
    n + ((shenzhen[i] != shenzhenNeutral[i] || shenzhen[i+1] != shenzhenNeutral[i+1] || shenzhen[i+2] != shenzhenNeutral[i+2]) ? 1 : 0)
}
guard shenzhenSkyPixels > 1000 else { throw PreviewError("Shenzhen sky did not affect the graph") }
print("Shenzhen sky: \(shenzhenSkyPixels) final pixels differ from the neutral fallback")
let (microbial,_)=try frame(175,true)
guard pipeline.orchidGlassActive else { throw PreviewError("Orchid glass did not activate") }
let (microbialOpaque,_)=try frame(175,true,pipeline,true,true,true,true,false)
guard !pipeline.orchidGlassActive else { throw PreviewError("Orchid opaque fallback did not activate") }
for (t,active): (Float,Bool) in [(89.99,false),(90,true),(105,true),(149.99,true),(150,true),(194.99,true),(195,true),(196,true),(244.99,true),(245,false)] {
    _ = try pipeline.renderAndWait(to:particleTarget,seconds:t)
    guard pipeline.orchidGlassActive == active else { throw PreviewError("Orchid glass boundary mismatch at \(t)") }
}
for seconds: Float in [105, 196] {
    let (glass,_) = try frame(seconds,true)
    guard pipeline.orchidGlassActive else { throw PreviewError("Orchid glass inactive at \(seconds)s") }
    let (opaque,_) = try frame(seconds,true,pipeline,true,true,true,true,false)
    guard !pipeline.orchidGlassActive else { throw PreviewError("Orchid fallback inactive at \(seconds)s") }
    let changed = stride(from:0,to:glass.count,by:4).reduce(0) { n,i in
        n + ((glass[i] != opaque[i] || glass[i+1] != opaque[i+1] || glass[i+2] != opaque[i+2]) ? 1 : 0)
    }
    guard changed > 100 else { throw PreviewError("Orchid glass had no visible effect at \(seconds)s") }
    print("Orchid glass \(seconds)s: \(changed) final pixels differ from opaque fallback")
}
let (microbialPlaceholder,_)=try frame(175,true,pipeline,true,true,true,false)
let (microbialReference,_)=try frame(175,false)
let (dawn,_)=try frame(350,true)
guard pipeline.dawnWindowActive else { throw PreviewError("Dawn window did not activate") }
let (dawnOpaque,_)=try frame(350,true,pipeline,false)
let (dawnNoClouds,_)=try frame(350,true,pipeline,true,false)
let (dawnReference,_)=try frame(350,false)
let (dawnReferenceNoClouds,_)=try frame(350,false,pipeline,true,false)
let (dawnStart,_)=try frame(338.5,false)
let (dawnPreceding,_)=try frame(338.499,false)
let (orbit,_)=try frame(298,true)
let (orbitWithoutMesh,_)=try frame(298,false)
let (orbitEarly,_)=try frame(295.1,true)
let (orbitLate,_)=try frame(300.9,true)
let shadowPipeline = try TaipeiPipeline(libraryURL: URL(fileURLWithPath: CommandLine.arguments[1]), useNeuralCaustics: true,
                                        assetRoot: URL(fileURLWithPath: CommandLine.arguments[2]), useRayShadow: true)
guard let reason=shadowPipeline.rayShadowUnavailableReason, reason.contains("Animated orchid geometry"),
      !shadowPipeline.rayShadowSelected(at: 45), !shadowPipeline.rayShadowSelected(at: 48),
      !shadowPipeline.rayShadowSelected(at: 81.999), !shadowPipeline.rayShadowSelected(at: 82) else {
    throw PreviewError("Animated-orchid shadow fallback was not reported")
}
let (withRayShadow,_) = try frame(48,true,shadowPipeline)
let (shadowWithoutParticles,_) = try frame(48,true,shadowPipeline,true,true,false)
let (outsideRayShadow,_) = try frame(82,true,shadowPipeline)
let (outsideBaseline,_) = try frame(82,true)
guard outsideRayShadow == outsideBaseline else { throw PreviewError("Opt-in shadows changed a frame outside their supported interval") }
guard withMesh == repeatFrame else { throw PreviewError("Repeat comparison failed") }
guard orbit == orbitWithoutMesh else { throw PreviewError("Ordinary meshes were drawn during the orbital cutaway") }
var changed=0, shanghaiChanged=0, shenzhenChanged=0, microbialChanged=0, dawnChanged=0, orbitChanged=0, rayShadowChanged=0, dawnSkyChanged=0, dawnSkyVaried=0, glassChanged=0, cloudBackgroundChanged=0, cloudFrameChanged=0, particleChanged=0, mutinyParticleChanged=0, shadowParticleChanged=0, rotorChanged=0, sanctuaryBackgroundChanged=0, orchidGlassChanged=0
for i in stride(from:0,to:withMesh.count,by:4) {
    if withMesh[i] != withoutMesh[i] || withMesh[i+1] != withoutMesh[i+1] || withMesh[i+2] != withoutMesh[i+2] { changed += 1 }
    if shanghai[i] != shanghaiReference[i] || shanghai[i+1] != shanghaiReference[i+1] || shanghai[i+2] != shanghaiReference[i+2] { shanghaiChanged += 1 }
    if shenzhen[i] != shenzhenReference[i] || shenzhen[i+1] != shenzhenReference[i+1] || shenzhen[i+2] != shenzhenReference[i+2] { shenzhenChanged += 1 }
    if microbial[i] != microbialOpaque[i] || microbial[i+1] != microbialOpaque[i+1] || microbial[i+2] != microbialOpaque[i+2] { orchidGlassChanged += 1 }
    if microbial[i] != microbialReference[i] || microbial[i+1] != microbialReference[i+1] || microbial[i+2] != microbialReference[i+2] { microbialChanged += 1 }
    if microbial[i] != microbialPlaceholder[i] || microbial[i+1] != microbialPlaceholder[i+1] || microbial[i+2] != microbialPlaceholder[i+2] { sanctuaryBackgroundChanged += 1 }
    if shenzhen[i] != shenzhenWithoutWash[i] || shenzhen[i+1] != shenzhenWithoutWash[i+1] || shenzhen[i+2] != shenzhenWithoutWash[i+2] { rotorChanged += 1 }
    if withMesh[i] != withoutParticles[i] || withMesh[i+1] != withoutParticles[i+1] || withMesh[i+2] != withoutParticles[i+2] { particleChanged += 1 }
    if mutinyWithParticles[i] != mutinyWithoutParticles[i] || mutinyWithParticles[i+1] != mutinyWithoutParticles[i+1] || mutinyWithParticles[i+2] != mutinyWithoutParticles[i+2] { mutinyParticleChanged += 1 }
    if withRayShadow[i] != shadowWithoutParticles[i] || withRayShadow[i+1] != shadowWithoutParticles[i+1] || withRayShadow[i+2] != shadowWithoutParticles[i+2] { shadowParticleChanged += 1 }
    if dawnReference[i] != dawnReferenceNoClouds[i] || dawnReference[i+1] != dawnReferenceNoClouds[i+1] || dawnReference[i+2] != dawnReferenceNoClouds[i+2] { cloudBackgroundChanged += 1 }
    if dawn[i] != dawnNoClouds[i] || dawn[i+1] != dawnNoClouds[i+1] || dawn[i+2] != dawnNoClouds[i+2] { cloudFrameChanged += 1 }
    if dawn[i] != dawnOpaque[i] || dawn[i+1] != dawnOpaque[i+1] || dawn[i+2] != dawnOpaque[i+2] { glassChanged += 1 }
    if dawnStart[i] != dawnPreceding[i] || dawnStart[i+1] != dawnPreceding[i+1] || dawnStart[i+2] != dawnPreceding[i+2] { dawnSkyChanged += 1 }
    if dawnReference[i] != dawnReference[0] || dawnReference[i+1] != dawnReference[1] || dawnReference[i+2] != dawnReference[2] { dawnSkyVaried += 1 }
    if dawn[i] != dawnReference[i] || dawn[i+1] != dawnReference[i+1] || dawn[i+2] != dawnReference[i+2] { dawnChanged += 1 }
    if orbitEarly[i] != orbitLate[i] || orbitEarly[i+1] != orbitLate[i+1] || orbitEarly[i+2] != orbitLate[i+2] { orbitChanged += 1 }
    if withMesh[i] != withRayShadow[i] || withMesh[i+1] != withRayShadow[i+1] || withMesh[i+2] != withRayShadow[i+2] { rayShadowChanged += 1 }
}
print("Particles: \(particleChanged) final pixels at 48s, \(mutinyParticleChanged) at 220s, \(shadowParticleChanged) with shadow fallback")
print("Orchid glass: \(orchidGlassChanged) pixels differ from opaque fallback at 175s; routing boundaries passed")
guard orchidGlassChanged>100 else { throw PreviewError("Orchid glass did not affect the full graph") }
print("Sanctuary sky: \(sanctuaryBackgroundChanged) final pixels differ from the neutral background at 175s")
guard sanctuaryBackgroundChanged>1000 else { throw PreviewError("Sanctuary sky did not affect the full graph") }
print("Shenzhen rotor wash: \(rotorChanged) final pixels differ at 250s")
guard rotorChanged>25 else { throw PreviewError("Rotor wash did not affect the full graph") }
guard particleChanged>100 && mutinyParticleChanged>100 && shadowParticleChanged>100 else { throw PreviewError("Particles did not affect the full graph") }
guard changed > 100 else { throw PreviewError("Integrated mesh changed only \(changed) pixels") }
guard shanghaiChanged > 100 else { throw PreviewError("Integrated Shanghai mesh changed only \(shanghaiChanged) pixels") }
guard shenzhenChanged > 100 else { throw PreviewError("Integrated Shenzhen mesh changed only \(shenzhenChanged) pixels") }
guard microbialChanged > 100 else { throw PreviewError("Integrated microbial scene changed only \(microbialChanged) pixels") }
print("Dawn clouds: \(cloudBackgroundChanged) background and \(cloudFrameChanged) final pixels differ from clear sky")
guard cloudBackgroundChanged > 1000 && cloudFrameChanged > 100 else { throw PreviewError("Dawn cloud graph comparison failed") }
guard glassChanged > 500 else { throw PreviewError("Dawn window changed only \(glassChanged) pixels") }
print("Dawn window: \(glassChanged) final pixels differ from the opaque fallback")
guard dawnSkyChanged > 1000 && dawnSkyVaried > 1000 else { throw PreviewError("Dawn sky background did not render varied output") }
print("Dawn sky background: \(dawnSkyChanged) pixels differ from the preceding fallback; \(dawnSkyVaried) differ from the first pixel at 350s")
guard dawnChanged > 100 else { throw PreviewError("Integrated dawn scene changed only \(dawnChanged) pixels") }
guard orbitChanged > 1000 else { throw PreviewError("Orbital scene changed only \(orbitChanged) pixels across the cutaway") }
guard rayShadowChanged == 0 else { throw PreviewError("Shadow fallback changed \(rayShadowChanged) final pixels") }
func save(_ bgra: [UInt8], to path: String) throws {
    var rgba=bgra
    for i in stride(from:0,to:rgba.count,by:4) { rgba.swapAt(i,i+2) }
    guard let image=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:width,pixelsHigh:height,bitsPerSample:8,samplesPerPixel:4,
                                 hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:width*4,bitsPerPixel:32),
          let dest=image.bitmapData else { throw PreviewError("Could not allocate image") }
    rgba.withUnsafeBytes { dest.update(from:$0.baseAddress!.assumingMemoryBound(to:UInt8.self),count:rgba.count) }
    guard let png=image.representation(using:.png,properties:[:]) else { throw PreviewError("Could not encode PNG") }
    try png.write(to:URL(fileURLWithPath:path))
}
try verifyFilmCodec(pipeline:pipeline,library:try pipeline.device.makeLibrary(URL:URL(fileURLWithPath:CommandLine.arguments[1])))
if ProcessInfo.processInfo.environment["BOO_PROFILE_CODEC"] == "1" { try profileFilmCodec(pipeline:pipeline,library:try pipeline.device.makeLibrary(URL:URL(fileURLWithPath:CommandLine.arguments[1]))) }
let path=CommandLine.arguments[3]
if ProcessInfo.processInfo.environment["BOO_CAPTURE_ORCHID"] == "1" {
    for t: Float in [48, 95, 105, 120, 145, 148, 154, 196] {
        let (image, _) = try frame(t, true)
        try save(image, to: path+".orchid-\(Int(t)).png")
        if t == 105 || t == 196 {
            let (opaque, _) = try frame(t,true,pipeline,true,true,true,true,false)
            try save(opaque, to: path+".orchid-\(Int(t))-opaque.png")
        }
    }
}
try save(shanghai,to:path+".shanghai.png")
try save(shanghaiNeutral,to:path+".shanghai-neutral.png")
try save(shenzhen,to:path)
try save(shenzhenNeutral,to:path+".shenzhen-neutral.png")
try save(microbial,to:path+".microbial.png")
try save(dawn,to:path+".dawn.png")
try save(orbit,to:path+".orbital.png")
try save(microbialReference,to:path+".microbial-background.png")
try save(dawnReference,to:path+".dawn-background.png")
try save(withRayShadow,to:path+".ray-shadow.png")
print("\(pipeline.device.name) | integrated mesh changed \(changed) pixels at 48s, \(shanghaiChanged) at 86s, \(microbialChanged) at 175s, \(shenzhenChanged) at 250s and \(dawnChanged) at 350s; repeat identical")
print("Orbital scene: \(orbitChanged) pixels change during cutaway; city and hero meshes suppressed")
print("Partial ray shadows: animated-orchid fallback preserves the 48s and 82s output")
print(String(format:"640x360 full graph GPU %.2f ms",ms))
print("250s capture: \(path); 175s and 350s captures use .microbial.png and .dawn.png suffixes")
if ProcessInfo.processInfo.environment["BOO_PROFILE_DAWN"] == "1" {
    let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:2560,height:1440,mipmapped:false)
    d.storageMode = .private; d.usage = .renderTarget
    guard let output=pipeline.device.makeTexture(descriptor:d) else { throw PreviewError("Could not allocate dawn 1440p profile output") }
    for (name,glass,clouds) in [("opaque fallback",false,true),("window with clear sky",true,false),("window with clouds",true,true)] {
        for _ in 0..<3 { _ = try pipeline.renderAndWait(to:output,seconds:350,showDawnGlass:glass,showDawnClouds:clouds) }
        let timings=try (0..<30).map { _ in try pipeline.renderAndWait(to:output,seconds:350,showDawnGlass:glass,showDawnClouds:clouds) }.sorted()
        print(String(format:"1440p dawn %@ 30 serial full-graph GPU frames: median %.2f ms, p95 %.2f ms, max %.2f ms",name,timings[15],timings[28],timings[29]))
    }
}
if ProcessInfo.processInfo.environment["BOO_PROFILE_PARTICLES"] == "1" {
    let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:2560,height:1440,mipmapped:false)
    d.storageMode = .private; d.usage = .renderTarget
    guard let output=pipeline.device.makeTexture(descriptor:d) else { throw PreviewError("Could not allocate particle 1440p profile output") }
    for (seconds,enabled) in [(Float(48),false),(Float(48),true),(Float(220),false),(Float(220),true),(Float(350),true)] {
        for _ in 0..<3 { _ = try pipeline.renderAndWait(to:output,seconds:seconds,showParticles:enabled) }
        var gpu=[Double](),wall=[Double]()
        for _ in 0..<30 {
            let begin=DispatchTime.now().uptimeNanoseconds
            gpu.append(try pipeline.renderAndWait(to:output,seconds:seconds,showParticles:enabled))
            wall.append(Double(DispatchTime.now().uptimeNanoseconds-begin)/1_000_000)
        }
        gpu.sort(); wall.sort()
        print(String(format:"1440p full graph %.0fs particles %@: GPU median %.2f p95 %.2f ms, serial wall p95 %.2f ms",seconds,enabled ? "on" : "off",gpu[15],gpu[28],wall[28]))
    }
}
if ProcessInfo.processInfo.environment["BOO_PROFILE_ROTOR_INTERLEAVED"] == "1" {
    let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:2560,height:1440,mipmapped:false)
    d.storageMode = .private; d.usage = .renderTarget
    guard let output=pipeline.device.makeTexture(descriptor:d) else { throw PreviewError("Could not allocate rotor comparison output") }
    var gpu=[[Double](),[Double]()],wall=[[Double](),[Double]()]
    for i in 0..<72 {
        let enabled=i%2==1,begin=DispatchTime.now().uptimeNanoseconds
        let ms=try pipeline.renderAndWait(to:output,seconds:250,showParticles:enabled)
        let elapsed=Double(DispatchTime.now().uptimeNanoseconds-begin)/1_000_000
        if i>=12 { gpu[enabled ? 1:0].append(ms);wall[enabled ? 1:0].append(elapsed) }
    }
    for i in 0..<2 {
        gpu[i].sort();wall[i].sort()
        print(String(format:"1440p full graph 250s interleaved rotor %@: 30 serial GPU p50 %.2f p95 %.2f ms; serial wall p95 %.2f ms",i==0 ? "off":"on",gpu[i][15],gpu[i][28],wall[i][28]))
    }
}
if ProcessInfo.processInfo.environment["BOO_PROFILE_ROTOR"] == "1" {
    let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:2560,height:1440,mipmapped:false)
    d.storageMode = .private; d.usage = .renderTarget
    guard let output=pipeline.device.makeTexture(descriptor:d) else { throw PreviewError("Could not allocate rotor 1440p profile output") }
    for (seconds,enabled) in [(Float(250),false),(Float(250),true),(Float(260),true)] {
        for _ in 0..<3 { _ = try pipeline.renderAndWait(to:output,seconds:seconds,showParticles:enabled) }
        var gpu=[Double](),wall=[Double]()
        for _ in 0..<30 {
            let begin=DispatchTime.now().uptimeNanoseconds
            gpu.append(try pipeline.renderAndWait(to:output,seconds:seconds,showParticles:enabled))
            wall.append(Double(DispatchTime.now().uptimeNanoseconds-begin)/1_000_000)
        }
        gpu.sort();wall.sort()
        print(String(format:"1440p full graph %.0fs rotor %@: GPU median %.2f p95 %.2f ms, serial wall p95 %.2f ms",seconds,enabled ? "on" : "off",gpu[15],gpu[28],wall[28]))
    }
}
if ProcessInfo.processInfo.environment["BOO_PROFILE_SANCTUARY"] == "1" {
    let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:2560,height:1440,mipmapped:false)
    d.storageMode = .private; d.usage = .renderTarget
    guard let output=pipeline.device.makeTexture(descriptor:d) else { throw PreviewError("Could not allocate sanctuary comparison output") }
    var gpu=[[Double](),[Double]()],wall=[[Double](),[Double]()]
    for i in 0..<72 {
        let enabled=i%2==1,begin=DispatchTime.now().uptimeNanoseconds
        let ms=try pipeline.renderAndWait(to:output,seconds:175,showSanctuarySky:enabled)
        let elapsed=Double(DispatchTime.now().uptimeNanoseconds-begin)/1_000_000
        if i>=12 { gpu[enabled ? 1:0].append(ms);wall[enabled ? 1:0].append(elapsed) }
    }
    for i in 0..<2 {
        gpu[i].sort();wall[i].sort()
        print(String(format:"1440p full graph 175s interleaved sanctuary %@: 30 serial GPU p50 %.2f p95 %.2f ms; serial wall p95 %.2f ms",i==0 ? "neutral":"sky",gpu[i][15],gpu[i][28],wall[i][28]))
    }
}
if ProcessInfo.processInfo.environment["BOO_PROFILE_ORCHID"] == "1" {
    let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:2560,height:1440,mipmapped:false)
    d.storageMode = .private; d.usage = .renderTarget
    guard let output=pipeline.device.makeTexture(descriptor:d) else { throw PreviewError("Could not allocate orchid profile output") }
    for enabled in [false,true] {
        for _ in 0..<3 { _ = try pipeline.renderAndWait(to:output,seconds:175,showOrchidGlass:enabled) }
        let timings=try (0..<30).map { _ in try pipeline.renderAndWait(to:output,seconds:175,showOrchidGlass:enabled) }.sorted()
        print(String(format:"1440p sanctuary %@ 30 serial full-graph GPU frames: median %.2f ms, p95 %.2f ms, max %.2f ms",enabled ? "partial orchid glass" : "opaque fallback",timings[15],timings[28],timings[29]))
    }
}
