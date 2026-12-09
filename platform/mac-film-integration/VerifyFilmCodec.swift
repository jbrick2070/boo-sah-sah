import Foundation
import Metal

func verifyFilmCodec(pipeline:TaipeiPipeline, library:MTLLibrary) throws {
    let width=640,height=360
    let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:width,height:height,mipmapped:false)
    d.storageMode = .shared; d.usage = [.renderTarget,.shaderRead]
    guard let output=pipeline.device.makeTexture(descriptor:d) else { throw PreviewError("Codec verification output unavailable") }
    func render(_ wrapper:FilmCodecView,_ frame:Int64,_ mode:FilmCodecMode) throws -> (FilmCodecStatus,[UInt8]) {
        guard let command=pipeline.queue.makeCommandBuffer() else { throw PreviewError("Codec verification command unavailable") }
        let pass=MTLRenderPassDescriptor(); pass.colorAttachments[0].texture=output
        pass.colorAttachments[0].loadAction = .dontCare; pass.colorAttachments[0].storeAction = .store
        let result=try wrapper.encode(command,destination:pass,filmFrame:frame,mode:mode) { clean in
            try pipeline.encode(command,to:clean,seconds:Float(frame)/48000,filmSample:frame)
        }
        command.commit(); command.waitUntilCompleted()
        guard command.status == .completed else { throw PreviewError("Codec graph command failed: \(String(describing:command.error))") }
        var bytes=[UInt8](repeating:0,count:width*height*4)
        bytes.withUnsafeMutableBytes { output.getBytes($0.baseAddress!,bytesPerRow:width*4,from:MTLRegionMake2D(0,0,width,height),mipmapLevel:0) }
        return (result,bytes)
    }
    let fallback=try FilmCodecView(device:pipeline.device,library:library,forceFallback:true)
    let sample:Int64=250*48000
    let (_,clean)=try render(fallback,sample,.off)
    let (fallbackStatus,substituted)=try render(fallback,sample,.fullscreen)
    guard case .fallback = fallbackStatus else { throw PreviewError("Forced shader fallback did not activate") }
    var changed=0
    for i in stride(from:0,to:clean.count,by:4) where clean[i] != substituted[i] || clean[i+1] != substituted[i+1] || clean[i+2] != substituted[i+2] { changed += 1 }
    guard changed>1000 else { throw PreviewError("Codec fallback changed only \(changed) film pixels") }
    let (monitorStatus,monitor)=try render(fallback,sample,.monitor)
    guard case .fallback = monitorStatus else { throw PreviewError("Cue monitor fallback was not selected") }
    var insideChanged=0,outsideChanged=0
    let x0=Double(width)*0.81-Double(height)*0.026, y0=Double(height)*0.026
    let x1=x0+Double(width)*0.19, y1=y0+Double(height)*0.19
    for y in 0..<height { for x in 0..<width {
        let i=(y*width+x)*4
        if clean[i] != monitor[i] || clean[i+1] != monitor[i+1] || clean[i+2] != monitor[i+2] {
            if Double(x)+0.5>=x0 && Double(x)+0.5<x1 && Double(y)+0.5>=y0 && Double(y)+0.5<y1 { insideChanged += 1 }
            else { outsideChanged += 1 }
        }
    }}
    guard insideChanged>100 && outsideChanged==0 else { throw PreviewError("Codec monitor diff inside \(insideChanged), outside \(outsideChanged)") }
    for boundary:Int64 in [245*48000-1,275*48000] {
        let (status,_)=try render(fallback,boundary,.monitor)
        guard case .waitingForCue = status else { throw PreviewError("Codec cue boundary not inactive at \(boundary)") }
    }
    for boundary:Int64 in [245*48000,275*48000-1] {
        let (status,_)=try render(fallback,boundary,.monitor)
        guard case .fallback = status else { throw PreviewError("Codec cue boundary not active at \(boundary)") }
    }
    let mailbox=try CodecMailbox(device:pipeline.device,library:library,inputWidth:1280,inputHeight:720,pixelFormat:.bgra8Unorm)
    let hardware=try FilmCodecView(device:pipeline.device,library:library,readyMailbox:mailbox)
    var hwBytes:[UInt8]?, hwAge:UInt64=0
    for _ in 0..<100 {
        let (status,bytes)=try render(hardware,sample,.fullscreen)
        if case .hardware(_,let age)=status { hwBytes=bytes; hwAge=age; break }
        Thread.sleep(forTimeInterval:0.008)
    }
    guard let hwBytes, mailbox.encoderHardwareVerified, mailbox.decoderHardwareVerified else { throw PreviewError("No verified hardware film frame was returned") }
    guard hardware.acceptedReplacements>0 else { throw PreviewError("Hardware result did not schedule a same-buffer replacement") }
    var sum=0.0,n=0
    for i in stride(from:0,to:clean.count,by:4) { for c in 0..<3 { let diff=Double(Int(clean[i+c])-Int(hwBytes[i+c])); sum += diff*diff; n += 1 } }
    let psnr=10*log10(255.0*255.0*Double(n)/sum)
    guard psnr.isFinite && psnr>20 else { throw PreviewError("Hardware film-frame RGB PSNR \(psnr) too low") }
    let (cachedStatus,cachedBytes)=try render(hardware,sample,.fullscreen)
    guard case .hardware(_,let cachedAge)=cachedStatus, cachedAge<=2 else { throw PreviewError("Recent hardware frame was not held consistently") }
    if cachedAge==2 && cachedBytes != hwBytes { throw PreviewError("Cached codec frame changed before replacement") }
    hardware.invalidate()
    let (afterSeek,_)=try render(hardware,Int64(86*48000),.fullscreen)
    guard case .fallback = afterSeek else { throw PreviewError("Codec reused a frame from before seek") }
    print(String(format:"Codec graph: shader changed %d film pixels; monitor %d inside/%d outside; boundaries passed; hardware frame age %llu, cached frame age %llu, static-scene RGB PSNR %.2f dB; seek invalidation passed",changed,insideChanged,outsideChanged,hwAge,cachedAge,psnr))
}

func profileFilmCodec(pipeline:TaipeiPipeline, library:MTLLibrary) throws {
    let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:2560,height:1440,mipmapped:false)
    d.storageMode = .private; d.usage = [.renderTarget,.shaderRead]
    guard let output=pipeline.device.makeTexture(descriptor:d) else { throw PreviewError("Codec profile output unavailable") }
    let mailbox=try CodecMailbox(device:pipeline.device,library:library,inputWidth:1280,inputHeight:720,pixelFormat:.bgra8Unorm)
    let previousMailbox=try CodecMailbox(device:pipeline.device,library:library,inputWidth:1280,inputHeight:720,pixelFormat:.bgra8Unorm)
    let baseline=try FilmCodecView(device:pipeline.device,library:library,forceFallback:true)
    let hardware=try FilmCodecView(device:pipeline.device,library:library,readyMailbox:mailbox)
    let previous=try FilmCodecView(device:pipeline.device,library:library,readyMailbox:previousMailbox,replaceLeases:false)
    let requested=Int(ProcessInfo.processInfo.environment["BOO_CODEC_SAMPLES"] ?? "30") ?? 30
    let samples=max(30,min(240,requested)), warm=6
    for (label,wrapper,mode) in [("off",baseline,FilmCodecMode.off),("shader fallback",baseline,FilmCodecMode.fullscreen),("previous mailbox",previous,FilmCodecMode.fullscreen),("replacement mailbox",hardware,FilmCodecMode.fullscreen)] {
        var gpu=[Double](),wall=[Double](), hardwareFrames=0, fallbackFrames=0
        var acceptedStart=0,busyStart=0
        let anchor=DispatchTime.now().uptimeNanoseconds
        for i in 0..<(samples+warm) {
            if i==warm { acceptedStart=wrapper.acceptedReplacements; busyStart=wrapper.busyReplacements }
            let deadline=anchor+UInt64(i)*1_000_000_000/60
            let now=DispatchTime.now().uptimeNanoseconds
            if deadline>now { Thread.sleep(forTimeInterval:Double(deadline-now)/1_000_000_000) }
            let start=DispatchTime.now().uptimeNanoseconds
            guard let command=pipeline.queue.makeCommandBuffer() else { throw PreviewError("Codec profile command unavailable") }
            let pass=MTLRenderPassDescriptor(); pass.colorAttachments[0].texture=output; pass.colorAttachments[0].storeAction = .store
            let frame:Int64=250*48000+Int64(i)*800
            let status=try wrapper.encode(command,destination:pass,filmFrame:frame,mode:mode) { clean in
                try pipeline.encode(command,to:clean,seconds:Float(frame)/48000,filmSample:frame)
            }
            command.commit(); command.waitUntilCompleted()
            guard command.status == .completed else { throw PreviewError("Codec profile GPU failed") }
            if i>=warm {
                let t=(command.gpuEndTime-command.gpuStartTime)*1000
                if t>0 && t.isFinite { gpu.append(t) }
                wall.append(Double(DispatchTime.now().uptimeNanoseconds-start)/1_000_000)
                if case .hardware = status { hardwareFrames += 1 }
                if case .fallback = status { fallbackFrames += 1 }
            }
        }
        gpu.sort(); wall.sort()
        guard gpu.count==samples && wall.count==samples else { throw PreviewError("Missing codec profile timestamps") }
        let p95=(samples*95+99)/100-1
        print(String(format:"Codec 1440p %@ %d paced 60Hz frames: GPU p50 %.2f p95 %.2f ms, work wall p95 %.2f ms; hardware %d fallback %d; replacements %d accepted %d busy",label,samples,gpu[samples/2],gpu[p95],wall[p95],hardwareFrames,fallbackFrames,wrapper.acceptedReplacements-acceptedStart,wrapper.busyReplacements-busyStart))
    }
}
