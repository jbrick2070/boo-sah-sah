let n=16
for (w,h) in [(640,360),(2560,1440)]{
 try autoreleasepool {
  let dir=try FilmLiveScene(cuePath:assets.appendingPathComponent("cues/film_360s.json").path,modelPath:model)
  let graph=try TaipeiPipeline(libraryURL:lib,useNeuralCaustics:true,assetRoot:assets)
  let td=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:w,height:h,mipmapped:false);td.usage=[.renderTarget,.shaderRead];td.storageMode = .shared
  let t=graph.device.makeTexture(descriptor:td)!,p=MTLRenderPassDescriptor();p.colorAttachments[0].texture=t;p.colorAttachments[0].loadAction = .dontCare;p.colorAttachments[0].storeAction = .store
  func read()->Data{var x=Data(count:w*h*4);x.withUnsafeMutableBytes{t.getBytes($0.baseAddress!,bytesPerRow:w*4,from:MTLRegionMake2D(0,0,w,h),mipmapLevel:0)};return x}
  for sec in [154,250]{let seq=UInt64(sec);dir.beginSeek(seq)
   func live(_ i:Int)->FilmLiveSceneResult{let f=UInt64(sec*48000+(i-8)*800),v=bands[sec]![i];var b=FilmAudioBandSnapshot();b.rms=v[0];b.low=v[1];b.mid=v[2];b.high=v[3];b.filmFrameStart=f;b.hostTime=mach_absolute_time();b.frameCount=800;b.sequence=UInt64(i+1);b.timelineSequence=seq
    return dir.updateFrame(f,timelineSequence:seq,timingValid:true,dtSeconds:1/60,paused:false,muted:false,reducedFlash:false,midnight:false,hasBands:true,bands:b,width:UInt32(w),height:UInt32(h),motionScale:1,quality:1,effectsDetail:1,scalarTensor:false)}
   func draw(_ l:FilmLiveSceneResult,_ variant:Bool,_ i:Int,_ measured:Bool=false)throws->(Double,Int,Bool,UInt32){
    setenv("BOO_USE_SPECIALIZED",variant ? "1":"0",1);BooProfRecipe(false,0)
    let guide=(w==640 && measured && i==8);let label="\(h)-\(sec)-\(i)-\(variant ? "variant":"original")"
    if guide{let folder=dest.appendingPathComponent(label);try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true);setenv("BOO_COMPARE_GUIDES",folder.path,1)}else{unsetenv("BOO_COMPARE_GUIDES")}
    let cb=graph.queue.makeCommandBuffer()!,profile=measured && w==2560
    if profile{BooProfBegin(cb,dest.appendingPathComponent("stage-"+label+".json").path)}
    let mood=FilmDirectorMood(lightTension:l.lightTension,bloom:l.bloom,spectralShift:l.spectralShift)
    try graph.encode(cb,to:p,seconds:Float(Double(l.frame)/48000),filmSample:Int64(l.frame),filmTimeline:seq,directorMood:mood,liveScene:l)
    let receipt=graph.originalPathEvidence;cb.commit();cb.waitUntilCompleted()
    guard cb.status == .completed else{throw PreviewError("GPU error")};if profile{BooProfEnd(cb)}
    let marker=receipt?.fourPathMarker(for:cb) ?? -1
    return (1000*(cb.gpuEndTime-cb.gpuStartTime),marker,BooProfUsedRecipe(),BooProfFlags())}
   for i in 0..<8{let l=live(i);_=try draw(l,false,i);if i==1 && !graph.originalRayEncoded{
     let stop=Date().addingTimeInterval(10);while !graph.originalRayEncoded && Date()<stop{_=try draw(l,false,i)}
    }}
   for i in 8..<(8+n){try autoreleasepool{let l=live(i);guard l.valid.boolValue && l.liveBands.boolValue else{throw PreviewError("Invalid shared live inputs")}
     let first=i%2==0;let a=try draw(l,first,i,true),imgA=read(),b=try draw(l,!first,i,true),imgB=read()
     guard graph.originalRayEncoded && graph.sourceSpatialEncoded && a.1==1 && b.1==1 else{throw PreviewError("Missing high path / spatial resolve")}
     let v=first ? a:b,base=first ? b:a
     guard !base.2 && v.2 && base.3==0x01099010 && v.3==base.3 else{throw PreviewError("Unexpected variant selection")}
     var diff=0,peak=0,sum=0
     imgA.withUnsafeBytes{(a:UnsafeRawBufferPointer) in imgB.withUnsafeBytes{(b:UnsafeRawBufferPointer) in let aa=a.bindMemory(to:UInt8.self),bb=b.bindMemory(to:UInt8.self);for j in 0..<aa.count{let e=abs(Int(aa[j])-Int(bb[j]));sum+=e;if e>0{diff+=1};peak=max(peak,e)}}}
     let baseHash=SHA256.hash(data:first ? imgB:imgA).map{String(format:"%02x",$0)}.joined(),otherHash=SHA256.hash(data:first ? imgA:imgB).map{String(format:"%02x",$0)}.joined()
     var row:[String:Any]=["w":w,"h":h,"sec":sec,"i":i,"frame":l.frame,"originalMS":base.0,"variantMS":v.0,"variantUsed":v.2,"flags":v.3,"marker":v.1,"diffBytes":diff,"maxDifference":peak,"sumDifference":sum,"originalHash":baseHash,"variantHash":otherHash]
     if i==8{row["lastImage"]=try capture(t,"paired-\(h)-\(sec)-"+(!first ? "variant":"original"),false)}
     try log(row)
   }}
   print("Completed paired \(w)x\(h) at \(sec)s");fflush(stdout)
  }
 }
}
try stream.close()
