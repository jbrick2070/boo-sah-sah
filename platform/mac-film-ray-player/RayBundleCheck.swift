#if BOO_ORIGINAL_RAY_OVERLAY
import Foundation
import Metal

// Headless only. Never wait for a scene in the interactive render loop.
func verifyBundledRayPlayer(resources: URL, assets: URL) throws {
    guard assets.standardizedFileURL == resources.appendingPathComponent("assets",isDirectory:true).standardizedFileURL else { throw PreviewError("Ray test requires bundled assets") }
    let env = ProcessInfo.processInfo.environment
    guard env["BOO_ALLOW_PARTIAL_RAY_SCENE"] == "1", env["BOO_USE_BUNDLED_ORIGINAL"] == "1",
          env["BOO_ORIGINAL_LIVE_SCENE"] == "1" else { throw PreviewError("Ray test requires bundled original, live-scene and partial-ray opt-ins") }
    for (key,folder) in [("BOO_ORIGINAL_OPAQUE_DIR","original-shaders"),("BOO_ORIGINAL_RAY_DIR","original-ray-shaders")] {
        guard env[key] == resources.appendingPathComponent(folder,isDirectory:true).path else { throw PreviewError("Ray test requires relocated bundled \(folder)") }
    }
    func graph() throws -> TaipeiPipeline {
        try TaipeiPipeline(libraryURL:resources.appendingPathComponent("film.metallib"),useNeuralCaustics:false,assetRoot:assets)
    }
    let director = try FilmLiveScene(cuePath:assets.appendingPathComponent("cues/film_360s.json").path,
                                     modelPath:resources.appendingPathComponent("madame_n_director.mlmodelc").path)
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:320,height:180,mipmapped:false)
    desc.storageMode = .shared; desc.usage = [.renderTarget,.shaderRead]
    guard let target = MTLCreateSystemDefaultDevice()?.makeTexture(descriptor:desc) else { throw PreviewError("No ray test target") }
    let practical = env["BOO_ORIGINAL_PRACTICAL_LIGHTS"] == "1"
    let seconds: UInt64 = practical ? 250 : 105
    let sample = seconds * 48000, timeline: UInt64 = 1
    var status = RayPlayerStatus()
    func render(_ graph: TaipeiPipeline, _ live: FilmLiveSceneResult?, at presented: UInt64? = nil) throws -> [UInt8] {
        let frame=presented ?? sample
        guard let command = graph.queue.makeCommandBuffer() else { throw PreviewError("No offscreen Metal command") }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        try graph.encode(command,to:pass,seconds:Float(Double(frame)/48000),showParticles:false,filmSample:Int64(frame),filmTimeline:timeline,liveScene:live)
        let token = status.submit(sample:frame,timeline:timeline,encoded:graph.originalRayEncoded,detail:graph.originalRayStatus,pathLevel:graph.originalPathLevel,
            spatial:playerSpatialFrame(ProcessInfo.processInfo.environment,encoded:graph.sourceSpatialEncoded,rayEncoded:graph.originalRayEncoded,detail:graph.sourceResolveStatus,rayDetail:graph.originalRayStatus))
        let evidence=graph.originalPathEvidence
        guard (evidence?.fourPathMarker(for:command) ?? -1) == -1 else { throw PreviewError("Path marker visible before command completion") }
        let finished = DispatchSemaphore(value:0)
        command.addCompletedHandler { _ in finished.signal() }
        command.commit()
        guard finished.wait(timeout:.now()+25) == .success else { throw PreviewError("GPU callback timed out") }
        let error = command.status == .completed ? nil : (command.error?.localizedDescription ?? "Metal command failed")
        status.finish(token,error:error,pathMarker:evidence?.fourPathMarker(for:command))
        if let error { throw PreviewError(error) }
        var bytes = [UInt8](repeating:0,count:320*180*4)
        target.getBytes(&bytes,bytesPerRow:320*4,from:MTLRegionMake2D(0,0,320,180),mipmapLevel:0)
        return bytes
    }
    director.beginSeek(timeline)
    func directorSample() -> FilmLiveSceneResult {
        director.updateFrame(sample,timelineSequence:timeline,timingValid:true,dtSeconds:1.0/60,paused:true,muted:true,
                                    reducedFlash:false,midnight:false,hasBands:false,bands:FilmAudioBandSnapshot(),
                                    width:320,height:180,motionScale:1,quality:1,effectsDetail:1,scalarTensor:true)
    }
    let seek = directorSample(), live = directorSample()
    guard seek.valid.boolValue && seek.seeking.boolValue && live.valid.boolValue && !live.seeking.boolValue else {
        throw PreviewError("Could not obtain a seek frame and its settled director sample")
    }
    // Compare the identical live sample after the identical seek. The source
    // camera may change when leaving seek, so a seek-frame baseline is invalid.
    let baseline: [UInt8] = try autoreleasepool {
        unsetenv("BOO_ALLOW_PARTIAL_RAY_SCENE")
        defer { setenv("BOO_ALLOW_PARTIAL_RAY_SCENE","1",1) }
        let raster = try graph()
        guard raster.originalRayStatus == "Off" else { throw PreviewError("Raster comparison enabled rays") }
        _ = try render(raster,seek)
        let image = try render(raster,live)
        guard raster.originalOpaqueStatus.hasPrefix("Encoded") else { throw PreviewError("Raster comparison lacked original opaque draws") }
        return image
    }
    if !practical {
        try autoreleasepool {
            let dir=env["BOO_ORIGINAL_RAY_DIR"]!, old=env["BOO_ORIGINAL_PATH_LEVEL"]
            let missing=resources.appendingPathComponent("unbundled-ray-test-library").path
            setenv("BOO_ORIGINAL_RAY_DIR",missing,1);setenv("BOO_ORIGINAL_PATH_LEVEL","3",1)
            defer {
                setenv("BOO_ORIGINAL_RAY_DIR",dir,1)
                if let old { setenv("BOO_ORIGINAL_PATH_LEVEL",old,1) } else { unsetenv("BOO_ORIGINAL_PATH_LEVEL") }
            }
            let fallback=try graph()
            _ = try render(fallback,seek);let image=try render(fallback,live)
            guard fallback.originalPathLevel==3, !fallback.originalRayEncoded, fallback.originalPathEvidence == nil,
                  fallback.originalRayStatus.hasPrefix("Ray fallback:"), image==baseline else { throw PreviewError("Missing High shader did not preserve raster fallback") }
            print("PASS missing High shader returned the exact 57600-pixel source raster control.")
        }
    }
    let ray = try graph()
    guard ray.originalRayStatus.contains("Waiting") else { throw PreviewError("Original ray pass unavailable. \(ray.originalRayStatus)") }
    let initialLevel=Int(env["BOO_ORIGINAL_PATH_LEVEL"] ?? "0") ?? -1
    guard ray.originalPathLevel == initialLevel else { throw PreviewError("Configured path level was not retained") }
    _ = try render(ray,seek)
    guard !ray.originalRayEncoded && ray.originalPathEvidence == nil else { throw PreviewError("Ray command encoded during seek") }
    if practical {
        let image = try render(ray,live)
        let detail = sourceRayConfiguration(env,directorEnabled:true,graphStatus:ray.originalRayStatus)
        guard !ray.originalRayEncoded, ray.originalPathEvidence == nil, ray.originalOpaqueStatus.contains("practical lights active"),
              detail?.contains("source practical lights unavailable") == true, image == baseline else {
            throw PreviewError("Practical lights did not preserve the exact raster image. \(ray.originalRayStatus)")
        }
        print("PASS at 250s. Source practical lights active, ray fallback reported and all 57600 raster pixels unchanged.")
        return
    }
    func ready() throws -> [UInt8] {
        let deadline = ProcessInfo.processInfo.systemUptime + 25
        var result = baseline
        repeat {
            result = try render(ray,live)
            if ray.originalRayEncoded { break }
            Thread.sleep(forTimeInterval:0.015)
        } while ProcessInfo.processInfo.systemUptime < deadline
        guard ray.originalRayEncoded && ray.originalRayStatus.contains("partial") else { throw PreviewError("Ray scene did not become available. \(ray.originalRayStatus)") }
        return result
    }
    let result=try ready()
    if env["BOO_USE_BUNDLED_RESOLVE"]=="1" {
        let dir=resources.appendingPathComponent("original-resolve-shaders",isDirectory:true)
        guard env["BOO_ORIGINAL_RAY_RESOLVE_DIR"]==dir.path,ray.sourceSpatialEncoded,status.spatialMessage.hasPrefix("GPU completed the original spatial resolve") else {throw PreviewError("Relocated source spatial resolve was not completed. "+status.spatialDescription)}
        let verifiedStatus=status.spatialMessage
        func control(_ path:String?)throws->[UInt8] {
            if let path {setenv("BOO_ORIGINAL_RAY_RESOLVE_DIR",path,1)} else {unsetenv("BOO_ORIGINAL_RAY_RESOLVE_DIR")}
            defer {setenv("BOO_ORIGINAL_RAY_RESOLVE_DIR",dir.path,1)}
            let other=try graph();_=try render(other,seek)
            let stop=Date().addingTimeInterval(25)
            repeat {
                let image=try render(other,live)
                if other.originalRayEncoded {
                    guard !other.sourceSpatialEncoded,!status.spatialMessage.hasPrefix("GPU completed"),
                          path==nil || other.sourceResolveStatus.contains("Fully lit ray fallback") else {throw PreviewError("Bad spatial resource claimed execution")}
                    return image
                }
                Thread.sleep(forTimeInterval:0.01)
            } while Date()<stop
            throw PreviewError("Ordinary packaged rays unavailable")
        }
        let original=try control(nil)
        let difference=stride(from:0,to:result.count,by:4).filter{i in (0..<3).contains{j in original[i+j] != result[i+j]}}.count
        guard difference>25 else {throw PreviewError("Packaged spatial resolve did not reach output")}
        let scratch=FileManager.default.temporaryDirectory.appendingPathComponent("boo-resolve-rejection-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:scratch,withIntermediateDirectories:false)
        defer {try? FileManager.default.removeItem(at:scratch)}
        guard try control(scratch.path)==original else {throw PreviewError("Missing resolve changed fully lit rays")}
        for n in ["history.metallib","translation.json","bindings.json"] {try FileManager.default.copyItem(at:dir.appendingPathComponent(n),to:scratch.appendingPathComponent(n))}
        let bin=scratch.appendingPathComponent("history.metallib");var corrupt=try Data(contentsOf:bin);corrupt[corrupt.count-1] ^= 1;try corrupt.write(to:bin)
        guard try control(scratch.path)==original else {throw PreviewError("Tampered resolve changed fully lit rays")}
        print("PASS relocated spatial resolve, \(difference)/57600 changed RGB pixels against fully lit original rays. Missing and tampered resolve preserved every control pixel. "+verifiedStatus)
        _=try ready()
    }
    let changed = stride(from:0,to:result.count,by:4).filter { i in (0..<3).contains { result[i+$0] != baseline[i+$0] } }.count
    guard changed > 8 else { throw PreviewError("Ray draw did not change the completed graph output") }
    guard status.message.hasPrefix("GPU completed") else { throw PreviewError("Ray completion was not attributed to its command") }
    print("PASS relocated original ray shader at 105s. \(changed)/57600 RGB pixels changed. \(status.message)")
    guard ray.setOriginalPathLevel(0) else { throw PreviewError("Ordinary ray mode unavailable") }
    status.reset()
    let ordinary=try ready()
    guard ray.originalPathEvidence == nil, status.pathMessage == "Off." else { throw PreviewError("Ordinary ray draw reported path evidence") }
    var high=[UInt8]()
    for level in [1,2,3] {
        guard ray.setOriginalPathLevel(level), !ray.setOriginalPathLevel(4), ray.originalPathLevel==level,
              ray.originalPathEvidence == nil else { throw PreviewError("Invalid path mode transition") }
        status.reset()
        let image=try ready()
        let changes=stride(from:0,to:image.count,by:4).filter { i in
            (0..<3).contains { image[i+$0] != ordinary[i+$0] }
        }.count
        guard changes>8 else { throw PreviewError("Path mode did not reach output") }
        guard level==3 ? status.pathMessage.contains("four-path marker confirmed") : status.pathMessage.contains("Per-pixel path execution is unverified") else { throw PreviewError("Inaccurate path status. \(status.pathMessage)") }
        print("PASS source path level \(level), \(changes)/57600 RGB pixels differ from ordinary rays. \(status.pathMessage)")
        if level==3 {high=image}
    }
    if initialLevel==3 && result != high { throw PreviewError("High mode did not reproduce its startup image") }
    let next=sample+800
    var upcoming=director.updateFrame(next,timelineSequence:timeline,timingValid:true,dtSeconds:1.0/60,paused:false,muted:true,
        reducedFlash:false,midnight:false,hasBands:false,bands:FilmAudioBandSnapshot(),width:320,height:180,motionScale:1,quality:1,effectsDetail:1,scalarTensor:true)
    let gate=FilmSharedCamera()
    var anchor=seek, scratch=FilmSharedCameraSnapshot(), snapshot=FilmSharedCameraSnapshot()
    try gate.resolve(&anchor,frame:sample,timeline:timeline,width:320,height:180,out:&scratch)
    try gate.resolve(&upcoming,frame:next,timeline:timeline,width:320,height:180,out:&snapshot)
    let until=ProcessInfo.processInfo.systemUptime+25
    while !ray.prefetchOriginalRay(sample:Int64(next),timeline:timeline,live:upcoming,camera:snapshot) {
        guard ProcessInfo.processInfo.systemUptime<until else { throw PreviewError("Future High scene did not become ready") }
        Thread.sleep(forTimeInterval:0.01)
    }
    _ = try render(ray,upcoming,at:next)
    guard ray.originalRayEncoded && status.pathMessage.contains("four-path marker confirmed") else { throw PreviewError("Future High scene missed its first draw") }
    print("PASS prefetched next High sample confirmed the four-path GPU marker on its first draw.")
    _ = try render(ray,nil)
    guard !ray.originalRayEncoded else { throw PreviewError("Ray command accepted missing live source and camera") }
    guard ray.originalPathEvidence == nil && !status.pathMessage.contains("four-path marker confirmed") else { throw PreviewError("Missing live inputs inherited path evidence") }
    _ = try render(ray,seek)
    guard !ray.originalRayEncoded && ray.originalPathEvidence == nil else { throw PreviewError("High mode accepted a seek frame") }
    guard !ray.sourceSpatialEncoded,!status.spatialMessage.hasPrefix("GPU completed") else {throw PreviewError("Seek inherited source resolve completion")}
    print("PASS seek, missing-live and mode changes clear current path and spatial evidence.")
}
#endif
