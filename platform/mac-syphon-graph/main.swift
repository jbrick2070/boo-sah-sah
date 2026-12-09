import Foundation
import Metal

struct PreviewError: Error, CustomStringConvertible { let description:String; init(_ description:String){self.description=description} }
func require(_ condition:@autoclosure () -> Bool,_ message:String) throws { if !condition() { throw PreviewError(message) } }
func spin(_ seconds:Double) { RunLoop.current.run(until:Date().addingTimeInterval(seconds)) }

do {
    let args = CommandLine.arguments
    guard args.count == 5 || args.count == 6 else {
        throw PreviewError("usage: graph-server <metallib> <assets> <shared-dir> <server-name> [360|1440]")
    }
    let resolution = args.count == 6 ? args[5] : "360"
    guard resolution == "360" || resolution == "1440" else { throw PreviewError("Expected 360 or 1440") }
    let root=URL(fileURLWithPath:args[2],isDirectory:true)
    let dir=URL(fileURLWithPath:args[3],isDirectory:true)
    let graph=try TaipeiPipeline(libraryURL:URL(fileURLWithPath:args[1]),useNeuralCaustics:true,assetRoot:root)
    let library=try graph.device.makeLibrary(URL:URL(fileURLWithPath:args[1]))
    let codec=try FilmCodecView(device:graph.device,library:library,forceFallback:true)
    let publisher=FilmSyphonOutput(device:graph.device,name:args[4])
    publisher.setEnabled(true)
    try require(publisher.failure == nil,"Syphon server unavailable")
    guard let overlay=library.makeFunction(name:"cleanTestOverlay") else { throw PreviewError("overlay fixture missing") }
    let overlayPipeline=try graph.device.makeComputePipelineState(function:overlay)
    let (width, height) = resolution == "1440" ? (2560, 1440) : (640, 360)
    let rowBytes = width * 4, frameBytes = rowBytes * height
    let td=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:width,height:height,mipmapped:false)
    td.storageMode = .shared; td.usage = [.renderTarget,.shaderRead,.shaderWrite]
    guard let display=graph.device.makeTexture(descriptor:td),
          let reference=graph.device.makeBuffer(length:frameBytes,options:.storageModeShared) else { throw PreviewError("test textures unavailable") }
    for (index,sample) in [48,175,350,86].enumerated() {
        guard let command=graph.queue.makeCommandBuffer() else { throw PreviewError("missing graph command") }
        let pass=MTLRenderPassDescriptor(); pass.colorAttachments[0].texture=display; pass.colorAttachments[0].storeAction = .store
        var cleanTexture:MTLTexture?
        let mode:FilmCodecMode = index == 1 ? .fullscreen : .off
        let status=try codec.encode(command,destination:pass,filmFrame:Int64(sample)*48000,mode:mode) { clean in
            try graph.encode(command,to:clean,seconds:Float(sample),filmSample:Int64(sample)*48000)
            guard let texture=clean.colorAttachments[0].texture, let blit=command.makeBlitCommandEncoder() else { throw PreviewError("missing clean canvas") }
            cleanTexture=texture
            blit.copy(from:texture,sourceSlice:0,sourceLevel:0,sourceOrigin:MTLOrigin(x:0,y:0,z:0),sourceSize:MTLSize(width:width,height:height,depth:1),to:reference,destinationOffset:0,destinationBytesPerRow:rowBytes,destinationBytesPerImage:frameBytes); blit.endEncoding()
        }
        if index == 1 { guard case .fallback = status else { throw PreviewError("expected shader codec fallback") } }
        else { guard case .off = status else { throw PreviewError("expected codec off") } }
        guard let texture=cleanTexture else { throw PreviewError("missing clean canvas") }
        publisher.publish(texture,on:command)
        // In codec-off mode the clean texture is the displayed destination.
        // Preserve it before the artificial overlay so repeated publications
        // model fresh clean draws, rather than republishing the marked fixture.
        let savedDescriptor=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:width,height:height,mipmapped:false)
        savedDescriptor.storageMode = .private; savedDescriptor.usage = [.shaderRead]
        guard let saved=graph.device.makeTexture(descriptor:savedDescriptor), let save=command.makeBlitCommandEncoder() else { throw PreviewError("cannot save clean test frame") }
        save.copy(from:texture,sourceSlice:0,sourceLevel:0,sourceOrigin:MTLOrigin(x:0,y:0,z:0),sourceSize:MTLSize(width:width,height:height,depth:1),to:saved,destinationSlice:0,destinationLevel:0,destinationOrigin:MTLOrigin(x:0,y:0,z:0)); save.endEncoding()
        guard let mark=command.makeComputeCommandEncoder() else { throw PreviewError("missing UI fixture encoder") }
        mark.setComputePipelineState(overlayPipeline); mark.setTexture(display,index:0)
        mark.dispatchThreads(MTLSize(width:80,height:40,depth:1),threadsPerThreadgroup:MTLSize(width:16,height:8,depth:1)); mark.endEncoding()
        command.commit(); command.waitUntilCompleted()
        try require(command.status == .completed,"graph GPU command failed")
        let expected=Data(bytes:reference.contents(),count:frameBytes)
        var shown=[UInt8](repeating:0,count:frameBytes)
        shown.withUnsafeMutableBytes { display.getBytes($0.baseAddress!,bytesPerRow:rowBytes,from:MTLRegionMake2D(0,0,width,height),mipmapLevel:0) }
        try require(shown[0]==255 && shown[1]==0 && shown[2]==255,"synthetic UI marker not drawn")
        try require(Data(shown) != expected,"codec/UI fixture did not change final output")
        try expected.write(to:dir.appendingPathComponent("reference-\(index).bgra"),options:.atomic)
        let deadline=Date().addingTimeInterval(15)
        let ack=dir.appendingPathComponent("ack-\(index)").path
        while !FileManager.default.fileExists(atPath:ack) && Date()<deadline {
            guard let repeatCommand=graph.queue.makeCommandBuffer() else { throw PreviewError("missing publication command") }
            publisher.publish(saved,on:repeatCommand); repeatCommand.commit()
            spin(0.05)
        }
        try require(FileManager.default.fileExists(atPath:ack),"client did not acknowledge graph frame \(index); completed=\(publisher.completed), skipped=\(publisher.skippedBusy), failure=\(publisher.failure ?? "none"), client=\(publisher.hasClients)")
        print("PASS: clean graph frame at \(sample)s reached Syphon before codec/UI fixture")
    }
    publisher.setEnabled(false); spin(0.2)
} catch {
    fputs("SYPHON GRAPH FAIL: \(error)\n",stderr); exit(1)
}
