import Foundation
import CoreAI

// Isolated Core AI runtime fidelity probe. Input is packed 16-float vectors;
// output is packed 10-float vectors. No device claim is inferred from options.
@main struct CoreAIDirectorProbe {
    static func main() async throws {
        guard CommandLine.arguments.count==5 else { fatalError("usage: probe model.aimodel input.f32 output.f32 cpu|ane") }
        guard ["cpu","ane"].contains(CommandLine.arguments[4]) else { fatalError("expected cpu or ane") }
        let url=URL(fileURLWithPath:CommandLine.arguments[1]), input=try Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[2]))
        guard input.count>0 && input.count%(16*4)==0 else { fatalError("invalid input vectors") }
        let options:SpecializationOptions = CommandLine.arguments[4]=="cpu" ? .cpuOnly : SpecializationOptions(preferredComputeUnitKind:.neuralEngine)
        print("Core AI available=\(ComputeUnitKind.availableKinds) allowed=\(options.allowedComputeUnitKinds) preferred=\(String(describing:options.preferredComputeUnitKind))")
        let model=try await AIModel(contentsOf:url,options:options)
        guard let function=try model.loadFunction(named:"main") else { fatalError("missing main") }
        var output=Data()
        for vector in 0..<(input.count/(16*4)) {
            var array=NDArray(shape:[1,1,16],scalarType:.float32)
            do {
                let view=array.mutableView(as:Float.self)
                guard var values=view.contiguousElements else { fatalError("noncontiguous input") }
                for i in 0..<16 {
                    values[i]=input.withUnsafeBytes { $0.loadUnaligned(fromByteOffset:(vector*16+i)*4,as:Float.self) }
                }
            }
            var outputs=try await function.run(inputs:["features":array])
            guard let prediction=outputs.remove("director_out")?.ndArray else { fatalError("missing output") }
            let view=prediction.view(as:Float.self)
            guard let values=view.contiguousElements, values.count==10 else { fatalError("invalid output") }
            for i in 0..<10 { var value=values[i]; withUnsafeBytes(of:&value) { output.append(contentsOf:$0) } }
        }
        try output.write(to:URL(fileURLWithPath:CommandLine.arguments[3]),options:.atomic)
        print("Completed \(input.count/(16*4)) Core AI predictions. Actual device is not identified by these options.")
    }
}
