import Foundation
import Metal

struct CheckFailure: Error { let message: String }
func require(_ condition: @autoclosure () -> Bool, _ message: String) throws { if !condition() { throw CheckFailure(message:message) } }
let cues = try FilmTensorCueSheet(url:URL(fileURLWithPath:CommandLine.arguments[2]))
guard let device=MTLCreateSystemDefaultDevice(), let queue=device.makeCommandQueue() else { throw CheckFailure(message:"Metal unavailable") }
let library=try device.makeLibrary(URL:URL(fileURLWithPath:CommandLine.arguments[1]))
let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba16Float,width:320,height:180,mipmapped:false)
desc.storageMode = .shared; desc.usage = [.shaderRead,.shaderWrite]
guard let field=device.makeTexture(descriptor:desc),let scalar=library.makeFunction(name:"CSLiveTensorSub") else { throw CheckFailure(message:"Field resources unavailable") }
let scalarPipeline=try device.makeComputePipelineState(function:scalar)
let neural:MTLComputePipelineState?
if #available(macOS 26.0,*),device.supportsFamily(.apple10),let function=library.makeFunction(name:"taipeiSirenCaustics") {
    neural=try device.makeComputePipelineState(function:function)
} else { neural=nil }
let weightBytes=Int(TaipeiSirenHalfWords)*MemoryLayout<UInt16>.stride
guard let weights=device.makeBuffer(length:weightBytes,options:.storageModeShared) else { throw CheckFailure(message:"Weights unavailable") }
taipeiSirenWeights(weights.contents().assumingMemoryBound(to:UInt16.self))
let points=[(0,0),(17,8),(159,87),(299,147),(319,179)]
var seekFirst=[[UInt16](),[UInt16]()], maxError:Float=0
for seconds:Float in [105,148,154,105] {
  for midnight in [false,true] {
    let phase=cues.phase(sample:Int64(seconds*48000),midnight:midnight)
    for useNeural in [false,true] {
        if useNeural && neural == nil { continue }
        guard let command=queue.makeCommandBuffer(),let encoder=command.makeComputeCommandEncoder() else { throw CheckFailure(message:"Command unavailable") }
        encoder.setComputePipelineState(useNeural ? neural! : scalarPipeline)
        var params=SIMD4<Float>(seconds,1,phase,0)
        encoder.setBytes(&params,length:MemoryLayout.size(ofValue:params),index:0)
        encoder.setTexture(field,index:0)
        if useNeural {
            encoder.setBuffer(weights,offset:0,index:1)
            encoder.dispatchThreadgroups(MTLSize(width:10,height:180,depth:1),threadsPerThreadgroup:MTLSize(width:32,height:1,depth:1))
        } else {
            encoder.dispatchThreadgroups(MTLSize(width:40,height:23,depth:1),threadsPerThreadgroup:MTLSize(width:8,height:8,depth:1))
        }
        encoder.endEncoding();command.commit();command.waitUntilCompleted()
        try require(command.status == .completed,"GPU field command failed")
        var pixels=[UInt16](repeating:0,count:320*180*4)
        pixels.withUnsafeMutableBytes { field.getBytes($0.baseAddress!,bytesPerRow:320*8,from:MTLRegionMake2D(0,0,320,180),mipmapLevel:0) }
        for (x,y) in points {
            let i=(y*320+x)*4
            let actual=(0..<4).map { Float(Float16(bitPattern:pixels[i+$0])) }
            try require(actual.allSatisfy(\.isFinite),"Nonfinite field value")
            if useNeural {
                var reference=[Float](repeating:0,count:4)
                taipeiSirenReference(weights.contents().assumingMemoryBound(to:UInt16.self),UInt32(x),UInt32(y),seconds,1,phase,&reference)
                for c in 0..<4 { maxError=max(maxError,abs(reference[c]-actual[c])) }
            } else {
                let u=(Float(x)+0.5)/320, v=(Float(y)+0.5)/180
                let mod=(0.5+0.5*sin(u*Float.pi*2+seconds*0.25)*cos(v*Float.pi*2))
                let expected:[Float]=[0.035+0.004*mod,0.045+0.008*mod,0.055+0.007*mod,0.5]
                for c in 0..<4 { try require(abs(expected[c]-actual[c])<0.0001,"Scalar formula mismatch") }
            }
        }
        if useNeural && seconds==105 {
            let edition=midnight ? 1 : 0
            if seekFirst[edition].isEmpty { seekFirst[edition]=pixels }
            else { try require(seekFirst[edition] == pixels,"SIREN seek return differs") }
        }
    }
  }
}
if neural != nil {
    try require(maxError<0.008,"SIREN differs from CPU reference")
    try require(!seekFirst[0].isEmpty && !seekFirst[1].isEmpty && seekFirst[0] != seekFirst[1],"edition shift did not change the neural field")
}
print("Scalar fallback matches source formula in both editions; \(neural != nil ? "SIREN sampled CPU reference max error \(maxError), including both edition seek returns" : "SIREN unavailable on this GPU")")
