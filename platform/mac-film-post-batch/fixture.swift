import Foundation
import Metal
struct Failure: Error {let message:String; init(_ s:String){message=s}}
let build=URL(fileURLWithPath:CommandLine.arguments[1]), input=URL(fileURLWithPath:CommandLine.arguments[2])
let prototype=CommandLine.arguments.contains("--prototype")
guard let device=MTLCreateSystemDefaultDevice(),let queue=device.makeCommandQueue() else {throw Failure("Metal unavailable")}
let lib=try device.makeLibrary(URL:build.appendingPathComponent("post.metallib"))
func texture(_ format:MTLPixelFormat,_ data:String) throws -> MTLTexture {
 let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:format,width:64,height:36,mipmapped:false);d.usage=[.shaderRead];d.storageMode = .shared
 guard let t=device.makeTexture(descriptor:d) else {throw Failure("texture")}
 let bytes=try Data(contentsOf:input.appendingPathComponent(data));let row=format == .rgba16Float ? 512 : 256
 guard bytes.count==row*36 else {throw Failure("bad input size")};bytes.withUnsafeBytes {t.replace(region:MTLRegionMake2D(0,0,64,36),mipmapLevel:0,withBytes:$0.baseAddress!,bytesPerRow:row)};return t
}
let hdr=try texture(.rgba16Float,"hdr.rgba16f"),depth=try texture(.r32Float,"depth.r32f")
let sd=MTLSamplerDescriptor();sd.minFilter = .linear;sd.magFilter = .linear;sd.mipFilter = .linear;sd.sAddressMode = .clampToEdge;sd.tAddressMode = .clampToEdge
guard let sampler=device.makeSamplerState(descriptor:sd) else {throw Failure("sampler")}
let cases:[(String,String,String,Int,Int)] = [("down-first","VSMain","PSBloomDownsample",32,18),("down-later","VSMain","PSBloomDownsample",32,18),("up","VSMain","PSBloomUpsample",64,36),("up-add","VSMain","PSBloomUpsample",64,36),("composite-film","VSCompositeCanvas","PSCompositeCanvas",64,36),("composite-nodof","VSCompositeCanvas","PSCompositeCanvas",64,36),("composite-aov","VSCompositeCanvas","PSCompositeCanvas",64,36)]
for (name,vs,ps,w,h) in cases {
 let descriptor=MTLRenderPipelineDescriptor();descriptor.vertexFunction=lib.makeFunction(name:prototype && vs == "VSMain" ? "previewVertex" : vs);descriptor.fragmentFunction=lib.makeFunction(name:ps);descriptor.colorAttachments[0].pixelFormat = .rgba16Float
 if name == "up-add" {let b=descriptor.colorAttachments[0]!;b.isBlendingEnabled=true;b.sourceRGBBlendFactor = .one;b.destinationRGBBlendFactor = .one;b.rgbBlendOperation = .add;b.sourceAlphaBlendFactor = .one;b.destinationAlphaBlendFactor = .zero;b.alphaBlendOperation = .add}
 let pipeline=try device.makeRenderPipelineState(descriptor:descriptor)
 let td=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba16Float,width:w,height:h,mipmapped:false);td.usage = [.renderTarget];td.storageMode = .shared
 guard let out=device.makeTexture(descriptor:td),let command=queue.makeCommandBuffer() else {throw Failure("target/command")}
 let pass=MTLRenderPassDescriptor();pass.colorAttachments[0].texture=out;pass.colorAttachments[0].loadAction = .clear;pass.colorAttachments[0].storeAction = .store;pass.colorAttachments[0].clearColor = name == "up-add" ? MTLClearColorMake(0.25,0.5,0.125,0.75) : MTLClearColorMake(0,0,0,0)
 guard let enc=command.makeRenderCommandEncoder(descriptor:pass) else {throw Failure("encoder")}
 let constants=try Data(contentsOf:input.appendingPathComponent(name+".constants"));guard constants.count==112 else {throw Failure("constants")}
 enc.setRenderPipelineState(pipeline);constants.withUnsafeBytes {enc.setVertexBytes($0.baseAddress!,length:112,index:0);enc.setFragmentBytes($0.baseAddress!,length:112,index:0)}
 if vs == "VSCompositeCanvas" {enc.setVertexTexture(depth,index:0)}
 if ps == "PSCompositeCanvas" {enc.setFragmentTexture(hdr,index:0);enc.setFragmentTexture(hdr,index:1);enc.setFragmentTexture(depth,index:2);enc.setFragmentTexture(hdr,index:3);enc.setFragmentTexture(hdr,index:4)} else {enc.setFragmentTexture(hdr,index:0)}
 enc.setFragmentSamplerState(sampler,index:0);enc.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3);enc.endEncoding();command.commit();command.waitUntilCompleted()
 guard command.status == .completed else {throw Failure("Metal command failed: \(String(describing:command.error))")}
 var bytes=[UInt8](repeating:0,count:w*h*8);out.getBytes(&bytes,bytesPerRow:w*8,from:MTLRegionMake2D(0,0,w,h),mipmapLevel:0);try Data(bytes).write(to:input.appendingPathComponent((prototype ? "preview-" : "metal-")+name+".rgba16f"))
 print("Metal \(name): \(w)x\(h) complete")
}
