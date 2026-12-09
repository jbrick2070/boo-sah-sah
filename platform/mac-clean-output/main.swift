import Foundation
import Metal
import Darwin

struct PreviewError: Error, CustomStringConvertible { let description:String; init(_ description:String){self.description=description} }
func require(_ condition:@autoclosure () -> Bool,_ message:String) throws { if !condition() { throw PreviewError(message) } }
func waitFor(_ predicate:() -> Bool,seconds:Double=5) -> Bool {
    let end=Date().addingTimeInterval(seconds)
    while Date()<end { if predicate() { return true }; Thread.sleep(forTimeInterval:0.01) }
    return predicate()
}

do {
    guard CommandLine.arguments.count==4 else { throw PreviewError("Usage: clean-graph <metallib> <assets> <dump-dir>") }
    let libURL=URL(fileURLWithPath:CommandLine.arguments[1]), root=URL(fileURLWithPath:CommandLine.arguments[2],isDirectory:true)
    let dump=URL(fileURLWithPath:CommandLine.arguments[3],isDirectory:true)
    let serviceName="org.boosahsah.cleangraph.receiver"
    guard let portsBefore=CleanRegisteredPortsSnapshot() else { throw PreviewError("Could not audit registered ports") }
    let width=Int(ProcessInfo.processInfo.environment["BOO_CLEAN_WIDTH"] ?? "640") ?? 640
    try require(width>=640 && width<=2560 && width%16==0,"Unsupported verification width")
    let height=width*9/16, rowBytes=width*4, frameBytes=width*height*4
    let graph=try TaipeiPipeline(libraryURL:libURL,useNeuralCaustics:true,assetRoot:root)
    let library=try graph.device.makeLibrary(URL:libURL)
    let codec=try FilmCodecView(device:graph.device,library:library,forceFallback:true)
    let missing=try CleanFramePublisher(device:graph.device,width:UInt(width),height:UInt(height),serviceName:"org.boosahsah.cleangraph.missing",receiverConfiguration:[:])
    try require(waitFor({missing.failureReason != nil}),"Missing XPC service did not fail closed")
    missing.stop()
    guard let overlay=library.makeFunction(name:"cleanTestOverlay") else { throw PreviewError("Overlay fixture missing") }
    let overlayPipeline=try graph.device.makeComputePipelineState(function:overlay)
    let publisher=try CleanFramePublisher(device:graph.device,width:UInt(width),height:UInt(height),serviceName:serviceName,receiverConfiguration:["dumpDir":dump.path,"stallMs":80])
    try require(waitFor({publisher.connected}),"Receiver did not connect: \(publisher.failureReason ?? "unknown")")
    try require(publisher.receiverPID>0 && publisher.receiverPID != getpid(),"Receiver did not run in a distinct process")
    let td=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:width,height:height,mipmapped:false)
    td.storageMode = .shared; td.usage = [.renderTarget,.shaderRead,.shaderWrite]
    guard let output=graph.device.makeTexture(descriptor:td),
          let reference=graph.device.makeBuffer(length:frameBytes,options:.storageModeShared) else { throw PreviewError("Verification textures unavailable") }
    let samples:[Int64]=[48*48000,250*48000,350*48000,86*48000]
    var totalBytes=0, totalVisualDifferences=0
    for (index,sample) in samples.enumerated() {
        if index>0 { _=publisher.invalidate() }
        let generation=publisher.generation, sequence=UInt64(index+1)
        guard let command=graph.queue.makeCommandBuffer() else { throw PreviewError("Missing command buffer") }
        let pass=MTLRenderPassDescriptor(); pass.colorAttachments[0].texture=output; pass.colorAttachments[0].storeAction = .store
        let status=try codec.encode(command,destination:pass,filmFrame:sample,mode:.fullscreen) { clean in
            try graph.encode(command,to:clean,seconds:Float(sample)/48000,filmSample:sample)
            guard let texture=clean.colorAttachments[0].texture, let b=command.makeBlitCommandEncoder() else { throw PreviewError("Missing clean graph canvas") }
            b.copy(from:texture,sourceSlice:0,sourceLevel:0,sourceOrigin:MTLOrigin(x:0,y:0,z:0),sourceSize:MTLSize(width:width,height:height,depth:1),to:reference,destinationOffset:0,destinationBytesPerRow:rowBytes,destinationBytesPerImage:frameBytes); b.endEncoding()
            let published=publisher.publishTexture(texture,commandBuffer:command,sequence:sequence,filmSample:sample)
            try require(published.rawValue==0,"Clean frame submission rejected (\(published.rawValue))")
            let busy=publisher.publishTexture(texture,commandBuffer:command,sequence:sequence+100,filmSample:sample)
            try require(busy.rawValue==1,"Occupied slot did not reject the second frame")
        }
        guard case .fallback = status else { throw PreviewError("Test did not select codec shader fallback") }
        guard let mark=command.makeComputeCommandEncoder() else { throw PreviewError("Cannot create UI overlay fixture") }
        mark.setComputePipelineState(overlayPipeline); mark.setTexture(output,index:0)
        mark.dispatchThreads(MTLSize(width:80,height:40,depth:1),threadsPerThreadgroup:MTLSize(width:16,height:8,depth:1)); mark.endEncoding()
        command.commit(); command.waitUntilCompleted()
        try require(command.status == .completed,"Producer graph GPU command failed")
        guard let duringRead=graph.queue.makeCommandBuffer() else { throw PreviewError("Missing backpressure command") }
        try require(publisher.publishTexture(output,commandBuffer:duringRead,sequence:sequence+100,filmSample:sample).rawValue==1,"Surface reused while receiver held the frame")
        try require(waitFor({publisher.acknowledgedFrames>=UInt64(index+1)}),"Receiver did not acknowledge: \(publisher.failureReason ?? "unknown")")
        let name="frame_\(sequence)_\(generation)_\(sample).bgra"
        let received=try Data(contentsOf:dump.appendingPathComponent(name))
        let expected=Data(bytes:reference.contents(),count:frameBytes)
        try require(received==expected,"Receiver pixels differ from the exact clean graph buffer at \(sample)")
        var displayed=[UInt8](repeating:0,count:frameBytes)
        displayed.withUnsafeMutableBytes { output.getBytes($0.baseAddress!,bytesPerRow:rowBytes,from:MTLRegionMake2D(0,0,width,height),mipmapLevel:0) }
        let cleanBytes=[UInt8](expected)
        var changed=0
        for i in stride(from:0,to:cleanBytes.count,by:4) where displayed[i] != cleanBytes[i] || displayed[i+1] != cleanBytes[i+1] || displayed[i+2] != cleanBytes[i+2] { changed += 1 }
        try require(changed>1000,"Codec/UI fixture failed to alter final presentation")
        try require(displayed[0]==255 && displayed[1]==0 && displayed[2]==255,"Test UI marker was not drawn")
        if index>0 { try require(FileManager.default.fileExists(atPath:dump.appendingPathComponent("reset_\(generation)").path),"Receiver did not process generation reset") }
        try FileManager.default.removeItem(at:dump.appendingPathComponent(name))
        totalBytes += received.count; totalVisualDifferences += changed
    }
    // Exercise the same pre-codec snapshot with an actual hardware-decoded
    // presentation, not only the shader substitute used in the fixture frames.
    let hwMailbox=try CodecMailbox(device:graph.device,library:library,inputWidth:1280,inputHeight:720,pixelFormat:.bgra8Unorm)
    let hardwareCodec=try FilmCodecView(device:graph.device,library:library,readyMailbox:hwMailbox)
    var hardwareVerified=false, sequenceAfterHardware:UInt64=99
    for attempt in 0..<20 {
        let sequence=UInt64(100+attempt), generation=publisher.generation, sample:Int64=250*48000
        guard let cb=graph.queue.makeCommandBuffer() else { throw PreviewError("Missing hardware-codec command") }
        let pass=MTLRenderPassDescriptor(); pass.colorAttachments[0].texture=output; pass.colorAttachments[0].storeAction = .store
        let beforeAck=publisher.acknowledgedFrames
        let result=try hardwareCodec.encode(cb,destination:pass,filmFrame:sample,mode:.fullscreen) { clean in
            try graph.encode(cb,to:clean,seconds:250,filmSample:sample)
            guard let texture=clean.colorAttachments[0].texture, let b=cb.makeBlitCommandEncoder() else { throw PreviewError("Missing hardware test clean canvas") }
            b.copy(from:texture,sourceSlice:0,sourceLevel:0,sourceOrigin:MTLOrigin(x:0,y:0,z:0),sourceSize:MTLSize(width:width,height:height,depth:1),to:reference,destinationOffset:0,destinationBytesPerRow:rowBytes,destinationBytesPerImage:frameBytes); b.endEncoding()
            try require(publisher.publishTexture(texture,commandBuffer:cb,sequence:sequence,filmSample:sample).rawValue==0,"Hardware clean frame submission rejected")
        }
        guard let mark=cb.makeComputeCommandEncoder() else { throw PreviewError("Cannot create hardware UI marker") }
        mark.setComputePipelineState(overlayPipeline); mark.setTexture(output,index:0)
        mark.dispatchThreads(MTLSize(width:80,height:40,depth:1),threadsPerThreadgroup:MTLSize(width:16,height:8,depth:1)); mark.endEncoding()
        cb.commit(); cb.waitUntilCompleted(); try require(cb.status == .completed,"Hardware test GPU command failed")
        try require(waitFor({publisher.acknowledgedFrames>beforeAck}),"Hardware test receiver did not acknowledge")
        let path=dump.appendingPathComponent("frame_\(sequence)_\(generation)_\(sample).bgra")
        let shared=try Data(contentsOf:path), clean=Data(bytes:reference.contents(),count:frameBytes)
        try require(shared==clean,"Hardware-codec view contaminated the shared clean frame")
        try FileManager.default.removeItem(at:path)
        sequenceAfterHardware=sequence
        if case .hardware = result {
            try require(hwMailbox.encoderHardwareVerified && hwMailbox.decoderHardwareVerified,"Hardware codec was not verified")
            var pixels=[UInt8](repeating:0,count:frameBytes)
            pixels.withUnsafeMutableBytes { output.getBytes($0.baseAddress!,bytesPerRow:rowBytes,from:MTLRegionMake2D(0,0,width,height),mipmapLevel:0) }
            try require(pixels[0]==255 && pixels[1]==0 && pixels[2]==255,"Hardware test UI marker missing")
            let source=[UInt8](clean); var codecDifferences=0
            for y in 40..<height { for x in 0..<width {
                let i=(y*width+x)*4
                if pixels[i] != source[i] || pixels[i+1] != source[i+1] || pixels[i+2] != source[i+2] { codecDifferences += 1 }
            }}
            try require(codecDifferences>100,"Hardware codec presentation did not change the clean image")
            hardwareVerified=true; break
        }
    }
    try require(hardwareVerified,"No hardware-decoded presentation frame was exercised")
    let beforeSeekAck=publisher.acknowledgedFrames
    let previousGeneration=publisher.generation
    guard let oldCopy=graph.queue.makeCommandBuffer() else { throw PreviewError("Missing invalidation test command") }
    let oldSequence=sequenceAfterHardware+1, newSequence=oldSequence+1
    try require(publisher.publishTexture(output,commandBuffer:oldCopy,sequence:oldSequence,filmSample:444).rawValue==0,"Could not queue pre-seek frame")
    let nextGeneration=publisher.invalidate()
    oldCopy.commit(); oldCopy.waitUntilCompleted()
    var afterSeek:MTLCommandBuffer?
    let seekDeadline=Date().addingTimeInterval(5)
    while Date()<seekDeadline && afterSeek==nil {
        guard let cb=graph.queue.makeCommandBuffer() else { throw PreviewError("Missing post-seek command") }
        let result=publisher.publishTexture(output,commandBuffer:cb,sequence:newSequence,filmSample:123)
        if result.rawValue==0 { afterSeek=cb }
        else { try require(result.rawValue==1,"Post-seek publisher failed"); Thread.sleep(forTimeInterval:0.01) }
    }
    guard let afterSeek else { throw PreviewError("Old generation did not drain") }
    afterSeek.commit(); afterSeek.waitUntilCompleted()
    try require(waitFor({publisher.acknowledgedFrames>beforeSeekAck}),"Post-seek frame was not acknowledged")
    try require(!FileManager.default.fileExists(atPath:dump.appendingPathComponent("frame_\(oldSequence)_\(previousGeneration)_444.bgra").path),"Pre-seek pending frame was delivered")
    try require(FileManager.default.fileExists(atPath:dump.appendingPathComponent("frame_\(newSequence)_\(nextGeneration)_123.bgra").path),"Post-seek generation was not delivered")
    try FileManager.default.removeItem(at:dump.appendingPathComponent("frame_\(newSequence)_\(nextGeneration)_123.bgra"))
    publisher.stop()
    try require(!publisher.connected,"Normal publisher did not stop")
    let stalled=try CleanFramePublisher(device:graph.device,width:UInt(width),height:UInt(height),serviceName:serviceName,receiverConfiguration:["stallMs":3500])
    try require(waitFor({stalled.connected}),"Timeout-test receiver did not start")
    guard let timeoutCommand=graph.queue.makeCommandBuffer() else { throw PreviewError("Missing timeout test command") }
    try require(stalled.publishTexture(output,commandBuffer:timeoutCommand,sequence:1,filmSample:0).rawValue==0,"Timeout test submission failed")
    timeoutCommand.commit(); timeoutCommand.waitUntilCompleted()
    try require(waitFor({!stalled.connected},seconds:5),"Stalled receiver was not retired")
    guard let afterTimeout=graph.queue.makeCommandBuffer() else { throw PreviewError("Missing timeout retry command") }
    try require(stalled.publishTexture(output,commandBuffer:afterTimeout,sequence:2,filmSample:0).rawValue==3,"Timed-out surface could be reused")
    stalled.stop(); try require(!stalled.connected,"Stalled publisher did not stop")
    let stopped=try CleanFramePublisher(device:graph.device,width:UInt(width),height:UInt(height),serviceName:serviceName,receiverConfiguration:[:])
    try require(waitFor({stopped.connected}),"Stop-test receiver did not start")
    guard let pending=graph.queue.makeCommandBuffer() else { throw PreviewError("Missing stop test command") }
    try require(stopped.publishTexture(output,commandBuffer:pending,sequence:1,filmSample:0).rawValue==0,"Stop test submission failed")
    stopped.stop(); pending.commit(); pending.waitUntilCompleted()
    try require(waitFor({!stopped.connected}),"Stop during GPU copy did not retire receiver")
    let bad=try CleanFramePublisher(device:graph.device,width:UInt(width),height:UInt(height),serviceName:serviceName,receiverConfiguration:["disconnectBeforeAck":true])
    try require(waitFor({bad.connected}),"Disconnect-test receiver did not start")
    guard let command=graph.queue.makeCommandBuffer() else { throw PreviewError("Missing disconnect test command") }
    try require(bad.publishTexture(output,commandBuffer:command,sequence:1,filmSample:0).rawValue==0,"Disconnect test submission failed")
    command.commit(); command.waitUntilCompleted()
    try require(waitFor({!bad.connected && bad.failureReason != nil}),"Receiver exit was not detected")
    guard let retry=graph.queue.makeCommandBuffer() else { throw PreviewError("Missing retry command") }
    try require(bad.publishTexture(output,commandBuffer:retry,sequence:2,filmSample:0).rawValue==3,"Disconnected surface could be reused")
    bad.stop()
    guard let portsAfter=CleanRegisteredPortsSnapshot(), portsBefore==portsAfter else { throw PreviewError("Task registered ports changed") }
    print("Registered Mach ports unchanged across XPC lifecycle")
    print("CLEAN GRAPH PASS: 4 actual \(width)×\(height) scene frames, \(totalBytes) BGRA bytes identical across processes; codec/UI fixture changed \(totalVisualDifferences) final pixels; hardware codec plus UI excluded; backpressure, pending-copy seek, reset, stop, receiver disconnect and timeout passed")
    print("Private bundled XPC receiver only; onscreen presentation, third-party sharing and full-film behavior not tested")
} catch {
    fputs("CLEAN GRAPH FAIL: \(error)\n",stderr); exit(1)
}
