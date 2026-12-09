import Foundation
import AppKit
import Metal
struct PreviewError: Error, CustomStringConvertible { let description: String; init(_ description: String) { self.description = description } }
let pipeline=try TaipeiPipeline(libraryURL:URL(fileURLWithPath:CommandLine.arguments[1]),useNeuralCaustics:true,assetRoot:URL(fileURLWithPath:CommandLine.arguments[2]))
let w=640,h=360
func save(_ label:String) throws {
    let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:w,height:h,mipmapped:false)
    d.storageMode = .shared; d.usage = .renderTarget
    guard let texture=pipeline.device.makeTexture(descriptor:d) else { fatalError("texture") }
    _ = try pipeline.renderAndWait(to:texture,seconds:86)
    var rgba=[UInt8](repeating:0,count:w*h*4)
    rgba.withUnsafeMutableBytes { texture.getBytes($0.baseAddress!,bytesPerRow:w*4,from:MTLRegionMake2D(0,0,w,h),mipmapLevel:0) }
    for i in stride(from:0,to:rgba.count,by:4) { rgba.swapAt(i,i+2) }
    guard let image=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:w,pixelsHigh:h,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:w*4,bitsPerPixel:32),let dest=image.bitmapData else {fatalError("image")}
    rgba.withUnsafeBytes { dest.update(from:$0.baseAddress!.assumingMemoryBound(to:UInt8.self),count:rgba.count) }
    try image.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"/tmp/boo-shanghai-eval/"+label+".png"))
}
try save("mac-sky")
setenv("BOO_SHANGHAI_NEUTRAL","1",1)
try save("mac-neutral")
print("Shanghai temporary graph renders saved")
