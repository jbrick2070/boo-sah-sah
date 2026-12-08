import AppKit
import Foundation
import Metal

struct OrbitalError: Error { let message: String; init(_ message: String) { self.message=message } }
guard CommandLine.arguments.count == 3, let device=MTLCreateSystemDefaultDevice(), let queue=device.makeCommandQueue() else {
    throw OrbitalError("Usage: verify <orbital.metallib> <capture.png>, on a Metal device")
}
let width=640, height=360
let library=try device.makeLibrary(URL:URL(fileURLWithPath:CommandLine.arguments[1]))
let descriptor=MTLRenderPipelineDescriptor()
descriptor.vertexFunction=library.makeFunction(name:"previewVertex")
descriptor.fragmentFunction=library.makeFunction(name:"PSOrbital")
descriptor.colorAttachments[0].pixelFormat = .rgba16Float
descriptor.colorAttachments[1].pixelFormat = .r32Float
let pipeline=try device.makeRenderPipelineState(descriptor:descriptor)
struct OrbitalConstants { var time:Float; var aspect:Float; var height:UInt32; var flags:UInt32 }
func render(_ seconds: Float, reducedMotion: Bool = false) throws -> ([UInt16], Double) {
    func target(_ format:MTLPixelFormat) throws -> MTLTexture {
        let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:format,width:width,height:height,mipmapped:false)
        d.storageMode = .shared; d.usage = .renderTarget
        guard let t=device.makeTexture(descriptor:d) else { throw OrbitalError("Could not allocate output") }
        return t
    }
    let color=try target(.rgba16Float), distance=try target(.r32Float)
    let pass=MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture=color; pass.colorAttachments[0].loadAction = .dontCare; pass.colorAttachments[0].storeAction = .store
    pass.colorAttachments[1].texture=distance; pass.colorAttachments[1].loadAction = .dontCare; pass.colorAttachments[1].storeAction = .store
    guard let command=queue.makeCommandBuffer(), let encoder=command.makeRenderCommandEncoder(descriptor:pass) else { throw OrbitalError("No encoder") }
    var constants=OrbitalConstants(time:seconds,aspect:Float(width)/Float(height),height:UInt32(height),flags:reducedMotion ? 1<<14 : 0)
    encoder.setRenderPipelineState(pipeline)
    encoder.setFragmentBytes(&constants,length:MemoryLayout<OrbitalConstants>.stride,index:0)
    encoder.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
    encoder.endEncoding(); command.commit(); command.waitUntilCompleted()
    guard command.status == .completed else { throw OrbitalError("GPU render failed: \(String(describing:command.error))") }
    var output=[UInt16](repeating:0,count:width*height*4), distances=[Float](repeating:0,count:width*height)
    output.withUnsafeMutableBytes { color.getBytes($0.baseAddress!,bytesPerRow:width*8,from:MTLRegionMake2D(0,0,width,height),mipmapLevel:0) }
    distances.withUnsafeMutableBytes { distance.getBytes($0.baseAddress!,bytesPerRow:width*4,from:MTLRegionMake2D(0,0,width,height),mipmapLevel:0) }
    guard distances.allSatisfy({ $0 == 3200 }), output.allSatisfy({ Float(Float16(bitPattern:$0)).isFinite }) else {
        throw OrbitalError("Output contains invalid color or unexpected distance")
    }
    return (output,(command.gpuEndTime-command.gpuStartTime)*1000)
}
let (center,ms)=try render(298)
let (again,_)=try render(298)
let (early,_)=try render(295.1), (late,_)=try render(300.9)
let (reducedEarly,_)=try render(295.1,reducedMotion:true), (reducedLate,_)=try render(300.9,reducedMotion:true)
guard center == again && reducedEarly == reducedLate else { throw OrbitalError("Determinism or reduced-motion check failed") }
var changed=0, luminous=0
for i in stride(from:0,to:center.count,by:4) {
    if early[i] != late[i] || early[i+1] != late[i+1] || early[i+2] != late[i+2] { changed += 1 }
    if Float(Float16(bitPattern:center[i]))+Float(Float16(bitPattern:center[i+1]))+Float(Float16(bitPattern:center[i+2])) > 0.1 { luminous += 1 }
}
guard changed>1000 && luminous>1000 else { throw OrbitalError("Unexpected orbital output: motion \(changed), luminous \(luminous)") }
guard let bitmap=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:width,pixelsHigh:height,bitsPerSample:8,samplesPerPixel:4,
    hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:width*4,bitsPerPixel:32), let dest=bitmap.bitmapData else {
    throw OrbitalError("Could not allocate PNG")
}
for i in stride(from:0,to:center.count,by:4) {
    for c in 0..<3 {
        let linear=max(0,Float(Float16(bitPattern:center[i+c])))
        dest[i+c]=UInt8(min(255,max(0,Int(pow(linear/(1+linear),1/2.2)*255))))
    }
    dest[i+3]=255
}
guard let png=bitmap.representation(using:.png,properties:[:]) else { throw OrbitalError("PNG encoding failed") }
try png.write(to:URL(fileURLWithPath:CommandLine.arguments[2]))
print("\(device.name) | 298s orbital shader | \(changed) pixels change over cut, \(luminous) non-dark pixels")
print(String(format:"Repeat and reduced-motion captures match; distance 3200; 640x360 GPU %.2f ms",ms))
print("Tone-mapped diagnostic capture: \(CommandLine.arguments[2])")
