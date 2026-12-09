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
    func render(_ graph: TaipeiPipeline, _ live: FilmLiveSceneResult?) throws -> [UInt8] {
        guard let command = graph.queue.makeCommandBuffer() else { throw PreviewError("No offscreen Metal command") }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        try graph.encode(command,to:pass,seconds:Float(seconds),showParticles:false,filmSample:Int64(sample),filmTimeline:timeline,liveScene:live)
        let token = status.submit(sample:sample,timeline:timeline,encoded:graph.originalRayEncoded,detail:graph.originalRayStatus)
        let finished = DispatchSemaphore(value:0)
        command.addCompletedHandler { _ in finished.signal() }
        command.commit()
        guard finished.wait(timeout:.now()+25) == .success else { throw PreviewError("GPU callback timed out") }
        let error = command.status == .completed ? nil : (command.error?.localizedDescription ?? "Metal command failed")
        status.finish(token,error:error)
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
    let ray = try graph()
    guard ray.originalRayStatus.contains("Waiting") else { throw PreviewError("Original ray pass unavailable. \(ray.originalRayStatus)") }
    _ = try render(ray,seek)
    guard !ray.originalRayEncoded else { throw PreviewError("Ray command encoded during seek") }
    if practical {
        let image = try render(ray,live)
        let detail = sourceRayConfiguration(env,directorEnabled:true,graphStatus:ray.originalRayStatus)
        guard !ray.originalRayEncoded, ray.originalOpaqueStatus.contains("practical lights active"),
              detail?.contains("source practical lights unavailable") == true, image == baseline else {
            throw PreviewError("Practical lights did not preserve the exact raster image. \(ray.originalRayStatus)")
        }
        print("PASS at 250s. Source practical lights active, ray fallback reported and all 57600 raster pixels unchanged.")
        return
    }
    let deadline = ProcessInfo.processInfo.systemUptime + 25
    var result = baseline
    repeat {
        result = try render(ray,live)
        if ray.originalRayEncoded { break }
        Thread.sleep(forTimeInterval:0.015)
    } while ProcessInfo.processInfo.systemUptime < deadline
    guard ray.originalRayEncoded && ray.originalRayStatus.contains("partial") else { throw PreviewError("Ray scene did not become available. \(ray.originalRayStatus)") }
    let changed = stride(from:0,to:result.count,by:4).filter { i in (0..<3).contains { result[i+$0] != baseline[i+$0] } }.count
    guard changed > 8 else { throw PreviewError("Ray draw did not change the completed graph output") }
    guard status.message.hasPrefix("GPU completed") else { throw PreviewError("Ray completion was not attributed to its command") }
    print("PASS relocated original ray shader at 105s. \(changed)/57600 RGB pixels changed. \(status.message)")
    _ = try render(ray,nil)
    guard !ray.originalRayEncoded else { throw PreviewError("Ray command accepted missing live source and camera") }
    print("PASS seek and missing-live frames used raster fallback.")
}
#endif
