import AppKit
import Foundation
import Metal

enum ProbeError: Error { case failure(String) }
func require(_ ok: Bool, _ message: String) throws { if !ok { throw ProbeError.failure(message) } }

let width = 640, height = 360
guard CommandLine.arguments.count == 4 else { fatalError("Usage: MeshProbe <mesh.bmesh> <shader.metallib> <capture.png>") }
guard let mesh = CommandLine.arguments[1].withCString({ filmProbeLoadMesh($0) }) else { fatalError("Unable to load original mesh") }
defer { filmProbeFreeMesh(mesh) }
let vertexCount = Int(filmProbeVertexCount(mesh)), indexCount = Int(filmProbeIndexCount(mesh))
try require(vertexCount > 0 && indexCount > 0 && indexCount % 3 == 0, "Invalid mesh counts")
guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
      let vb = device.makeBuffer(bytes: filmProbeVertices(mesh), length: vertexCount * 64, options: .storageModeShared),
      let ib = device.makeBuffer(bytes: filmProbeIndices(mesh), length: indexCount * 4, options: .storageModeShared) else {
    fatalError("Could not create Metal resources")
}
let library = try device.makeLibrary(URL: URL(fileURLWithPath: CommandLine.arguments[2]))
let descriptor = MTLRenderPipelineDescriptor()
descriptor.vertexFunction = library.makeFunction(name: "meshVertex")
descriptor.fragmentFunction = library.makeFunction(name: "meshFragment")
descriptor.colorAttachments[0].pixelFormat = .rgba8Unorm
descriptor.depthAttachmentPixelFormat = .depth32Float
let pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
let depthDescriptor = MTLDepthStencilDescriptor()
depthDescriptor.depthCompareFunction = .less
depthDescriptor.isDepthWriteEnabled = true
guard let depthState = device.makeDepthStencilState(descriptor: depthDescriptor) else { fatalError("No depth state") }

func frame(seconds: Float) throws -> ([UInt8], Double) {
    let colorDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
    colorDesc.storageMode = .shared
    colorDesc.usage = .renderTarget
    let depthDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: width, height: height, mipmapped: false)
    depthDesc.storageMode = .private
    depthDesc.usage = .renderTarget
    guard let color = device.makeTexture(descriptor: colorDesc), let depth = device.makeTexture(descriptor: depthDesc),
          let command = queue.makeCommandBuffer() else { throw ProbeError.failure("Could not allocate render targets") }
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = color
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0.015, 0.02, 0.03, 1)
    pass.depthAttachment.texture = depth
    pass.depthAttachment.loadAction = .clear
    pass.depthAttachment.storeAction = .dontCare
    pass.depthAttachment.clearDepth = 1
    guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { throw ProbeError.failure("Could not create render encoder") }
    var uniforms = [Float](repeating: 0, count: 32)
    uniforms.withUnsafeMutableBufferPointer { filmProbeUniforms(seconds, Float(width) / Float(height), $0.baseAddress) }
    encoder.setRenderPipelineState(pipeline)
    encoder.setDepthStencilState(depthState)
    encoder.setCullMode(.none)
    encoder.setVertexBuffer(vb, offset: 0, index: 0)
    uniforms.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 1) }
    encoder.drawIndexedPrimitives(type: .triangle, indexCount: indexCount, indexType: .uint32, indexBuffer: ib, indexBufferOffset: 0)
    encoder.endEncoding()
    command.commit()
    command.waitUntilCompleted()
    try require(command.status == .completed, "Metal command failed: \(String(describing: command.error))")
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    pixels.withUnsafeMutableBytes { color.getBytes($0.baseAddress!, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0) }
    return (pixels, (command.gpuEndTime - command.gpuStartTime) * 1000)
}

let (first, gpuMs) = try frame(seconds: 48)
let (repeatFrame, _) = try frame(seconds: 48)
let (second, _) = try frame(seconds: 72)
try require(first == repeatFrame, "Repeated capture was not deterministic")
let background = Array(first[0..<4])
var drawn = 0, changed = 0
for i in stride(from: 0, to: first.count, by: 4) {
    if first[i] != background[0] || first[i+1] != background[1] || first[i+2] != background[2] { drawn += 1 }
    if first[i] != second[i] || first[i+1] != second[i+1] || first[i+2] != second[i+2] { changed += 1 }
}
try require(drawn > 500 && changed > 500, "Expected geometry and camera motion; drawn=\(drawn), changed=\(changed)")
guard let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: width * 4, bitsPerPixel: 32),
    let dst = image.bitmapData else { throw ProbeError.failure("Could not create capture image") }
first.withUnsafeBytes { dst.update(from: $0.baseAddress!.assumingMemoryBound(to: UInt8.self), count: first.count) }
guard let png = image.representation(using: .png, properties: [:]) else { throw ProbeError.failure("Could not encode PNG") }
try png.write(to: URL(fileURLWithPath: CommandLine.arguments[3]))
print("\(device.name) | original orchid BMESH CRC \(String(format: "%08x", filmProbeCrc(mesh))) | \(vertexCount) vertices | \(indexCount / 3) triangles")
print("48s camera: \(drawn) rendered pixels; 72s camera changes \(changed) pixels; repeated capture identical | GPU \(String(format: "%.2f", gpuMs)) ms")
print("Capture: \(CommandLine.arguments[3])")
