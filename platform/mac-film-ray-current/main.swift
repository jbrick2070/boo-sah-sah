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
guard let device=MTLCreateSystemDefaultDevice() else { throw PreviewError("Metal unavailable") }
let director = try FilmLiveScene(cuePath: assets.appendingPathComponent("cues/film_360s.json").path, modelPath: model)
let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 320, height: 180, mipmapped: false)
desc.usage = [.renderTarget,.shaderRead]; desc.storageMode = .shared
guard let target = device.makeTexture(descriptor: desc) else { throw PreviewError("No offscreen graph target") }
func pixels() -> [UInt8] {
    var p = [UInt8](repeating: 0, count: 320*180*4)
    target.getBytes(&p,bytesPerRow: 320*4,from: MTLRegionMake2D(0,0,320,180),mipmapLevel: 0)
    return p
}

let env=ProcessInfo.processInfo.environment
let initial=env["BOO_ORIGINAL_RAY_PIPELINE"]
defer { if let initial {setenv("BOO_ORIGINAL_RAY_PIPELINE",initial,1)} else {unsetenv("BOO_ORIGINAL_RAY_PIPELINE")} }
for sec in [105,250] {
    let seq=UInt64(sec+30),base=UInt64(sec)*48000
    director.beginSeek(seq)
    let seek=director.updateFrame(base,timelineSequence:seq,timingValid:true,dtSeconds:0.016,paused:false,
        muted:true,reducedFlash:false,midnight:false,hasBands:false,bands:FilmAudioBandSnapshot(),width:320,height:180,motionScale:1,
        quality:1,effectsDetail:1,scalarTensor:false)
    guard seek.valid.boolValue,seek.seeking.boolValue else {throw PreviewError("Need valid moving-fixture seek")}
    let samples=(0..<6).map{i in director.updateFrame(base+UInt64(i)*800,timelineSequence:seq,timingValid:true,dtSeconds:1/60,paused:false,
        muted:true,reducedFlash:false,midnight:false,hasBands:false,bands:FilmAudioBandSnapshot(),width:320,height:180,motionScale:1,
        quality:1,effectsDetail:1,scalarTensor:false)}
    func series(_ pipelined:Bool)throws->([[UInt8]],[Bool],[Bool]) {
        setenv("BOO_ORIGINAL_RAY_PIPELINE",pipelined ? "1":"0",1)
        let g=try TaipeiPipeline(libraryURL:library,useNeuralCaustics:true,assetRoot:assets)
        func step(_ scene:FilmLiveSceneResult)throws->[UInt8] {
            _=try g.renderAndWait(to:target,seconds:Float(Double(scene.frame)/48000),filmSample:Int64(scene.frame),filmTimeline:seq,liveScene:scene)
            return pixels()
        }
        _=try step(seek)
        guard !g.originalRayEncoded else {throw PreviewError("Ray scene encoded during seek")}
        var images=[[UInt8]](),first=[Bool](),fresh=[Bool]()
        for (i,scene) in samples.enumerated() {
            var a=try step(scene);let initiallyReady=g.originalRayEncoded
            if !pipelined || i==0 { // Only independent oracle and cold initial warmup may retry.
                let stop=Date().addingTimeInterval(30)
                while !g.originalRayEncoded && Date()<stop {Thread.sleep(forTimeInterval:0.01);a=try step(scene)}
                guard g.originalRayEncoded else {throw PreviewError("Exact source control unavailable: "+g.originalRayStatus)}
            }
            if g.originalRayEncoded {
                guard g.originalTensorStatus.contains("SIREN"),g.originalRayCityStatus.hasPrefix("Encoded"),
                      env["BOO_ORIGINAL_RAY_RESOLVE_DIR"] == nil || g.sourceSpatialEncoded else {
                    throw PreviewError("Incomplete source graph fixture: \(g.originalTensorStatus), \(g.originalRayCityStatus), \(g.sourceResolveStatus)")
                }
            }
            images.append(a);first.append(initiallyReady);fresh.append(g.originalRayStatus.contains("exact current TLAS"))
        }
        return (images,first,fresh)
    }
    let reference=try autoreleasepool{try series(false)},moving=try autoreleasepool{try series(true)}
    let hits=(1..<samples.count).filter{moving.1[$0]}
    guard hits.count>=4,hits.allSatisfy({moving.2[$0] && moving.0[$0]==reference.0[$0]}),
          hits.contains(where:{reference.0[$0] != reference.0[$0-1]}) else {
        throw PreviewError("Moving ray mismatch at \(sec)s. First inputs \(moving.1) exact current TLAS \(moving.2)")
    }
    print("PASS moving source graph \(sec)s. \(hits.count)/5 first presentations used new exact TLAS; all matched independently prepared source BGRA bytes. Ordinary async path initially ready on \(reference.1.dropFirst().filter{$0}.count)/5. No clock-rate measurement.")
}
