import Foundation
import Metal

struct FixtureError: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
}
func require(_ ok: Bool, _ message: String) throws {
    if !ok { throw FixtureError(message) }
}
guard CommandLine.arguments.count == 2, let device = MTLCreateSystemDefaultDevice(),
      let queue = device.makeCommandQueue() else { throw FixtureError("Requires a Metal device and a build directory") }
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
let lib = try device.makeLibrary(URL: folder.appendingPathComponent("raster.metallib"))
let ref = try device.makeLibrary(URL: folder.appendingPathComponent("reference.metallib"))
let width = 320, height = 180, aspect = Float(width) / Float(height)
let bindings = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("metal-bindings.json"))) as! [String:[String:[Any]]]
func slot(_ stage: String, _ name: String, _ kind: String) throws -> Int {
    guard let b = bindings[stage]?[name], b.count == 2, b[0] as? String == kind, let i = b[1] as? Int else {
        throw FixtureError("Missing \(stage) \(kind) \(name)")
    }
    return i
}
func pipeline(_ vertex: String, _ fragment: String, _ fLib: MTLLibrary, _ testDoF: Bool) throws -> MTLRenderPipelineState {
    let desc = MTLRenderPipelineDescriptor()
    guard let v = lib.makeFunction(name:vertex), let f = fLib.makeFunction(name:fragment) else { throw FixtureError("Missing pipeline functions") }
    desc.vertexFunction = v; desc.fragmentFunction = f
    desc.colorAttachments[0].pixelFormat = .rgba16Float
    desc.colorAttachments[1].pixelFormat = .r32Float
    if testDoF { desc.colorAttachments[7].pixelFormat = .r32Float }
    return try device.makeRenderPipelineState(descriptor:desc)
}
let sky = try pipeline("VSSky","PSSky",lib,true)
let reference = try pipeline("VSSky","PSOrbital",ref,false)
let mesh = try pipeline("VSMain","PSMain",lib,true)
// Check link-time stage compatibility for all newly translated variants.
for name in ["PSCutout","PSGlass","PSDepthCutout","PSMediaFacade"] {
    let pd=MTLRenderPipelineDescriptor()
    pd.vertexFunction=lib.makeFunction(name:"VSMain"); pd.fragmentFunction=lib.makeFunction(name:name)
    try require(pd.vertexFunction != nil && pd.fragmentFunction != nil,"Missing variant function " + name)
    pd.depthAttachmentPixelFormat = .depth32Float
    if name != "PSDepthCutout" {
        pd.colorAttachments[0].pixelFormat = .rgba16Float
        pd.colorAttachments[1].pixelFormat = .r32Float
        pd.colorAttachments[7].pixelFormat = .r32Float
    }
    if name == "PSMediaFacade" {
        for i in [2,3,4,6] { pd.colorAttachments[i].pixelFormat = .rgba16Float }
        pd.colorAttachments[5].pixelFormat = .rgba32Uint
    }
    _ = try device.makeRenderPipelineState(descriptor:pd)
    print("Created variant pipeline " + name)
}
func texture(_ format: MTLPixelFormat, _ w: Int, _ h: Int, _ slices: Int = 1, input: Bool = false) throws -> MTLTexture {
    let t = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:format,width:w,height:h,mipmapped:false)
    t.storageMode = .shared; t.usage = input ? .shaderRead : .renderTarget
    if slices > 1 { t.textureType = .type2DArray; t.arrayLength = slices }
    guard let result=device.makeTexture(descriptor:t) else { throw FixtureError("Texture allocation failed") }
    return result
}
let tensor = try texture(.rgba8Unorm,1,1,input:true)
let env = try texture(.rgba8Unorm,1,1,3,input:true)
let gray = [UInt8](repeating:127,count:4)
gray.withUnsafeBytes {
    tensor.replace(region:MTLRegionMake2D(0,0,1,1),mipmapLevel:0,withBytes:$0.baseAddress!,bytesPerRow:4)
    for i in 0..<3 { env.replace(region:MTLRegionMake2D(0,0,1,1),mipmapLevel:0,slice:i,withBytes:$0.baseAddress!,bytesPerRow:4,bytesPerImage:4) }
}
let sampler = device.makeSamplerState(descriptor:MTLSamplerDescriptor())!
func render(_ time: Float, _ full: Bool, orbital: Bool = true) throws -> [Float] {
    let color = try texture(.rgba16Float,width,height), distance = try texture(.r32Float,width,height), dof = try texture(.r32Float,width,height)
    let pass = MTLRenderPassDescriptor()
    for (i,t) in [(0,color),(1,distance),(7,dof)] where full || i != 7 {
        let att = pass.colorAttachments[i]!
        att.texture = t; att.loadAction = .clear; att.storeAction = .store; att.clearColor = MTLClearColor(red:-1,green:-1,blue:-1,alpha:-1)
    }
    guard let command=queue.makeCommandBuffer(), let enc=command.makeRenderCommandEncoder(descriptor:pass) else { throw FixtureError("Encoder allocation failed") }
    enc.setRenderPipelineState(full ? sky : reference)
    if full {
        var c = [UInt32](repeating:0,count:40)
        c[3] = Float(1).bitPattern; c[4] = Float(1).bitPattern; c[7] = aspect.bitPattern
        c[9] = Float(1).bitPattern; c[11] = time.bitPattern; c[14] = Float(1).bitPattern
        c[16] = UInt32(width); c[17] = UInt32(height); c[22] = orbital ? 128 : 0
        let si = try slot("PSSky","Scene","buffer")
        c.withUnsafeBytes { enc.setFragmentBytes($0.baseAddress!, length:$0.count,index:si) }
        enc.setFragmentTexture(tensor,index:try slot("PSSky","tensorField","texture"))
        enc.setFragmentTexture(env,index:try slot("PSSky","gEnvHdrTex","texture"))
        for n in ["linearClamp","equirectSampler"] { enc.setFragmentSamplerState(sampler,index:try slot("PSSky",n,"sampler")) }
    } else {
        let c = [time.bitPattern,aspect.bitPattern,UInt32(height),0]
        c.withUnsafeBytes { enc.setFragmentBytes($0.baseAddress!,length:$0.count,index:0) }
    }
    enc.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3); enc.endEncoding(); command.commit(); command.waitUntilCompleted()
    try require(command.status == .completed, "GPU draw failed: \(String(describing: command.error))")
    let area = MTLRegionMake2D(0,0,width,height)
    for t in full ? [distance,dof] : [distance] {
        var d = [Float](repeating:0,count:width*height)
        d.withUnsafeMutableBytes { t.getBytes($0.baseAddress!,bytesPerRow:width*4,from:area,mipmapLevel:0) }
        try require(d.allSatisfy{$0 == 3200}, "Distance target was not fully covered or was incorrect")
    }
    var rgba = [UInt16](repeating:0,count:width*height*4)
    rgba.withUnsafeMutableBytes { color.getBytes($0.baseAddress!,bytesPerRow:width*8,from:area,mipmapLevel:0) }
    let rgb = rgba.enumerated().compactMap { $0.offset % 4 == 3 ? nil : Float(Float16(bitPattern:$0.element)) }
    try require(rgb.allSatisfy{$0.isFinite} && rgb.max()! - rgb.min()! > 0.1,"Expected spatially varying finite HDR")
    return rgb
}
for t: Float in [295.5,298,300.5] {
    let a = try render(t,true), b = try render(t,false)
    let differences = zip(a,b).map { abs($0-$1) }.sorted()
    let mean = differences.reduce(0.0){$0+Double($1)}/Double(differences.count)
    let p99 = differences[(differences.count*99)/100]
    print("Orbital \(t)s, mean absolute linear HDR error \(mean), p99 \(p99), max \(differences.last!)")
    try require(mean < 0.005 && p99 < 0.02, "Orbital reference tolerance exceeded")
}
_ = try render(175,true,orbital:false)
print("\(device.name): both full raster PSOs created; 320x180 sky draws and distance targets passed. The separate BMESH fixture exercises the mesh draw.")
