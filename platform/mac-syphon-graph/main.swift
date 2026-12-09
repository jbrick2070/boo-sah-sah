import Foundation
import Metal

struct PreviewError: Error, CustomStringConvertible { let description:String; init(_ description:String){self.description=description} }
func require(_ condition:@autoclosure () -> Bool,_ message:String) throws { if !condition() { throw PreviewError(message) } }
func spin(_ seconds:Double) { RunLoop.current.run(until:Date().addingTimeInterval(seconds)) }

do {
    guard CommandLine.arguments.count == 5 else { throw PreviewError("usage: graph-server <metallib> <assets> <shared-dir> <server-name>") }
    let root=URL(fileURLWithPath:CommandLine.arguments[2],isDirectory:true)
    let dir=URL(fileURLWithPath:CommandLine.arguments[3],isDirectory:true)
    let graph=try TaipeiPipeline(libraryURL:URL(fileURLWithPath:CommandLine.arguments[1]),useNeuralCaustics:true,assetRoot:root)
    let library=try graph.device.makeLibrary(URL:URL(fileURLWithPath:CommandLine.arguments[1]))
    let codec=try FilmCodecView(device:graph.device,library:library,forceFallback:true)
    guard let publisher=GraphSyphonPublisher(name:CommandLine.arguments[4],device:graph.device) else { throw PreviewError("Syphon server unavailable") }
    guard let overlay=library.makeFunction(name:"cleanTestOverlay") else { throw PreviewError("overlay fixture missing") }
    let overlayPipeline=try graph.device.makeComputePipelineState(function:overlay)
    let width=640,height=360,rowBytes=width*4,frameBytes=rowBytes*height
    let td=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:width,height:height,mipmapped:false)
    td.storageMode = .shared; td.usage = [.renderTarget,.shaderRead,.shaderWrite]
    guard let display=graph.device.makeTexture(descriptor:td),
          let reference=graph.device.makeBuffer(length:frameBytes,options:.storageModeShared) else { throw PreviewError("test textures unavailable") }
    for (index,sample) in [48,175,350].enumerated() {
        guard let command=graph.queue.makeCommandBuffer() else { throw PreviewError("missing graph command") }
        let pass=MTLRenderPassDescriptor(); pass.colorAttachments[0].texture=display; pass.colorAttachments[0].storeAction = .store
        var cleanTexture:MTLTexture?
        let status=try codec.encode(command,destination:pass,filmFrame:Int64(sample)*48000,mode:.fullscreen) { clean in
            try graph.encode(command,to:clean,seconds:Float(sample),filmSample:Int64(sample)*48000)
            guard let texture=clean.colorAttachments[0].texture, let blit=command.makeBlitCommandEncoder() else { throw PreviewError("missing clean canvas") }
            cleanTexture=texture
            blit.copy(from:texture,sourceSlice:0,sourceLevel:0,sourceOrigin:MTLOrigin(x:0,y:0,z:0),sourceSize:MTLSize(width:width,height:height,depth:1),to:reference,destinationOffset:0,destinationBytesPerRow:rowBytes,destinationBytesPerImage:frameBytes); blit.endEncoding()
            publisher.publish(texture,commandBuffer:command)
        }
        guard case .fallback = status, let texture=cleanTexture else { throw PreviewError("expected shader codec fallback and clean canvas") }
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
            publisher.publish(texture,commandBuffer:repeatCommand); repeatCommand.commit()
            spin(0.05)
        }
        try require(FileManager.default.fileExists(atPath:ack),"client did not acknowledge graph frame \(index)")
        print("PASS: clean graph frame at \(sample)s reached Syphon before codec/UI fixture")
    }
    publisher.stop(); spin(0.2)
} catch {
    fputs("SYPHON GRAPH FAIL: \(error)\n",stderr); exit(1)
}
