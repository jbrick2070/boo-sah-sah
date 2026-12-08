import Foundation
import AppKit
import Metal

struct PreviewError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
guard CommandLine.arguments.count == 4 else { fatalError("Usage: film-integration <metallib> <assets> <capture.png>") }
let pipeline = try TaipeiPipeline(libraryURL: URL(fileURLWithPath: CommandLine.arguments[1]), useNeuralCaustics: true,
                                  assetRoot: URL(fileURLWithPath: CommandLine.arguments[2]))
let width=640, height=360
let routeChecks: [(Float, FilmBackgroundRoute)] = [
    (81.999, .taipeiPrototype), (82, .neutralPlaceholder),
    (89.999, .neutralPlaceholder), (90, .taipeiPrototype),
    (149.999, .taipeiPrototype), (150, .neutralPlaceholder),
    (194.999, .neutralPlaceholder), (195, .taipeiPrototype),
    (244.999, .taipeiPrototype), (245, .neutralPlaceholder),
    (274.999, .neutralPlaceholder), (275, .taipeiPrototype),
    (294.999, .taipeiPrototype), (295, .orbital),
    (300.999, .orbital), (301, .taipeiPrototype),
    (335.499, .taipeiPrototype), (335.5, .neutralPlaceholder),
    (359.999, .neutralPlaceholder), (360, .taipeiPrototype),
]
for (seconds, expected) in routeChecks {
    guard filmBackgroundRoute(at: seconds) == expected else { throw PreviewError("Wrong background route at \(seconds)s") }
}
for seconds: Float in [86, 150, 175, 194.999, 250, 335.5, 350, 359.999] {
    let depth = try pipeline.backgroundDepthForVerification(seconds: seconds, width: width, height: height)
    guard depth.allSatisfy({ $0 == 1000 }) else { throw PreviewError("Placeholder depth is not uniformly far at \(seconds)s") }
}
for seconds: Float in [295, 298, 300.999] {
    let depth = try pipeline.backgroundDepthForVerification(seconds: seconds, width: width, height: height)
    guard depth.allSatisfy({ $0 == 3200 }) else { throw PreviewError("Orbital distance differs from the source shader at \(seconds)s") }
}
let taipeiDepth = try pipeline.backgroundDepthForVerification(seconds: 48, width: width, height: height)
guard taipeiDepth.contains(where: { $0.isFinite && $0 > 0 && $0 < 999 }) else {
    throw PreviewError("Taipei scene did not retain a finite foreground occluder")
}
print("Background routes: placeholder intervals clear to far depth; Taipei retains scene depth; boundaries verified")
// Exercise the exact mesh MRT shader with controlled distances. The main scene
// comparison alone cannot establish that hidden fragments were rejected.
func verifyMeshOcclusion() throws {
    let device=pipeline.device
    let library=try device.makeLibrary(URL:URL(fileURLWithPath:CommandLine.arguments[1]))
    let mesh=try FilmMeshRenderer(device:device,library:library,assetRoot:URL(fileURLWithPath:CommandLine.arguments[2]),
                                   colorFormat:.rgba16Float,sceneOcclusion:true)
    func run(_ sceneDepth: Float, _ seconds: Float) throws -> Int {
        func texture(_ format:MTLPixelFormat,_ usage:MTLTextureUsage) throws -> MTLTexture {
            let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:format,width:width,height:height,mipmapped:false)
            d.storageMode = .shared; d.usage=usage
            guard let t=device.makeTexture(descriptor:d) else { throw PreviewError("Occlusion test texture allocation failed") }
            return t
        }
        let source=try texture(.r32Float,.shaderRead), color=try texture(.rgba16Float,.renderTarget)
        let distance=try texture(.r32Float,.renderTarget), depth=try texture(.depth32Float,.renderTarget)
        let values=[Float](repeating:sceneDepth,count:width*height)
        values.withUnsafeBytes { source.replace(region:MTLRegionMake2D(0,0,width,height),mipmapLevel:0,withBytes:$0.baseAddress!,bytesPerRow:width*4) }
        let pass=MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture=color; pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor=MTLClearColorMake(0,0,0,0)
        pass.colorAttachments[1].texture=distance; pass.colorAttachments[1].loadAction = .clear; pass.colorAttachments[1].storeAction = .store
        pass.colorAttachments[1].clearColor=MTLClearColorMake(0,0,0,0)
        pass.depthAttachment.texture=depth; pass.depthAttachment.loadAction = .clear; pass.depthAttachment.clearDepth=1
        guard let command=pipeline.queue.makeCommandBuffer(), let encoder=command.makeRenderCommandEncoder(descriptor:pass) else {
            throw PreviewError("Occlusion test encoder failed")
        }
        mesh.encode(encoder,seconds:seconds,aspect:Float(width)/Float(height),textured:true,sceneDistance:source)
        encoder.endEncoding(); command.commit(); command.waitUntilCompleted()
        guard command.status == .completed else { throw PreviewError("Occlusion test GPU failed") }
        var distances=[Float](repeating:0,count:width*height)
        distances.withUnsafeMutableBytes { distance.getBytes($0.baseAddress!,bytesPerRow:width*4,from:MTLRegionMake2D(0,0,width,height),mipmapLevel:0) }
        guard distances.allSatisfy({ $0.isFinite && $0 >= 0 && $0 < 1000 }) else { throw PreviewError("Invalid mesh distance output") }
        return distances.filter { $0 > 0 }.count
    }
    for seconds: Float in [48, 86, 175, 250, 350] {
        let hidden=try run(0.01, seconds), visible=try run(1000, seconds)
        guard hidden == 0 && visible > 500 else { throw PreviewError("Depth occlusion failed at \(seconds): hidden \(hidden), visible \(visible)") }
        print("Mesh depth \(seconds)s: \(hidden) fragments behind near surface; \(visible) visible against far surface")
    }
}
try verifyMeshOcclusion()
func frame(_ seconds: Float, _ mesh: Bool) throws -> ([UInt8], Double) {
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
    d.storageMode = .shared
    d.usage = .renderTarget
    guard let texture=pipeline.device.makeTexture(descriptor:d) else { throw PreviewError("No output texture") }
    let ms=try pipeline.renderAndWait(to:texture, seconds:seconds, showMesh:mesh)
    var bytes=[UInt8](repeating:0,count:width*height*4)
    bytes.withUnsafeMutableBytes { texture.getBytes($0.baseAddress!, bytesPerRow:width*4, from:MTLRegionMake2D(0,0,width,height), mipmapLevel:0) }
    return (bytes,ms)
}
let (withMesh, ms)=try frame(48,true)
let (repeatFrame,_)=try frame(48,true)
let (withoutMesh,_)=try frame(48,false)
let (shanghai,_)=try frame(86,true)
let (shanghaiReference,_)=try frame(86,false)
let (shenzhen,_)=try frame(250,true)
let (shenzhenReference,_)=try frame(250,false)
let (microbial,_)=try frame(175,true)
let (microbialReference,_)=try frame(175,false)
let (dawn,_)=try frame(350,true)
let (dawnReference,_)=try frame(350,false)
let (orbit,_)=try frame(298,true)
let (orbitWithoutMesh,_)=try frame(298,false)
let (orbitEarly,_)=try frame(295.1,true)
let (orbitLate,_)=try frame(300.9,true)
guard withMesh == repeatFrame else { throw PreviewError("Repeat comparison failed") }
guard orbit == orbitWithoutMesh else { throw PreviewError("Ordinary meshes were drawn during the orbital cutaway") }
var changed=0, shanghaiChanged=0, shenzhenChanged=0, microbialChanged=0, dawnChanged=0, orbitChanged=0
for i in stride(from:0,to:withMesh.count,by:4) {
    if withMesh[i] != withoutMesh[i] || withMesh[i+1] != withoutMesh[i+1] || withMesh[i+2] != withoutMesh[i+2] { changed += 1 }
    if shanghai[i] != shanghaiReference[i] || shanghai[i+1] != shanghaiReference[i+1] || shanghai[i+2] != shanghaiReference[i+2] { shanghaiChanged += 1 }
    if shenzhen[i] != shenzhenReference[i] || shenzhen[i+1] != shenzhenReference[i+1] || shenzhen[i+2] != shenzhenReference[i+2] { shenzhenChanged += 1 }
    if microbial[i] != microbialReference[i] || microbial[i+1] != microbialReference[i+1] || microbial[i+2] != microbialReference[i+2] { microbialChanged += 1 }
    if dawn[i] != dawnReference[i] || dawn[i+1] != dawnReference[i+1] || dawn[i+2] != dawnReference[i+2] { dawnChanged += 1 }
    if orbitEarly[i] != orbitLate[i] || orbitEarly[i+1] != orbitLate[i+1] || orbitEarly[i+2] != orbitLate[i+2] { orbitChanged += 1 }
}
guard changed > 100 else { throw PreviewError("Integrated mesh changed only \(changed) pixels") }
guard shanghaiChanged > 100 else { throw PreviewError("Integrated Shanghai mesh changed only \(shanghaiChanged) pixels") }
guard shenzhenChanged > 100 else { throw PreviewError("Integrated Shenzhen mesh changed only \(shenzhenChanged) pixels") }
guard microbialChanged > 100 else { throw PreviewError("Integrated microbial scene changed only \(microbialChanged) pixels") }
guard dawnChanged > 100 else { throw PreviewError("Integrated dawn scene changed only \(dawnChanged) pixels") }
guard orbitChanged > 1000 else { throw PreviewError("Orbital scene changed only \(orbitChanged) pixels across the cutaway") }
func save(_ bgra: [UInt8], to path: String) throws {
    var rgba=bgra
    for i in stride(from:0,to:rgba.count,by:4) { rgba.swapAt(i,i+2) }
    guard let image=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:width,pixelsHigh:height,bitsPerSample:8,samplesPerPixel:4,
                                 hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:width*4,bitsPerPixel:32),
          let dest=image.bitmapData else { throw PreviewError("Could not allocate image") }
    rgba.withUnsafeBytes { dest.update(from:$0.baseAddress!.assumingMemoryBound(to:UInt8.self),count:rgba.count) }
    guard let png=image.representation(using:.png,properties:[:]) else { throw PreviewError("Could not encode PNG") }
    try png.write(to:URL(fileURLWithPath:path))
}
let path=CommandLine.arguments[3]
try save(shenzhen,to:path)
try save(microbial,to:path+".microbial.png")
try save(dawn,to:path+".dawn.png")
try save(orbit,to:path+".orbital.png")
try save(microbialReference,to:path+".microbial-background.png")
try save(dawnReference,to:path+".dawn-background.png")
print("\(pipeline.device.name) | integrated mesh changed \(changed) pixels at 48s, \(shanghaiChanged) at 86s, \(microbialChanged) at 175s, \(shenzhenChanged) at 250s and \(dawnChanged) at 350s; repeat identical")
print("Orbital scene: \(orbitChanged) pixels change during cutaway; city and hero meshes suppressed")
print(String(format:"640x360 full graph GPU %.2f ms",ms))
print("250s capture: \(path); 175s and 350s captures use .microbial.png and .dawn.png suffixes")
