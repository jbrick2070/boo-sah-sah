import Foundation
import CoreML

@main struct DirectorComputePlan {
    static func main() async {
        guard CommandLine.arguments.count == 2 else {
            fputs("Usage: compute_plan compiled-model.mlmodelc\n", stderr)
            exit(2)
        }
        do {
            let url = URL(fileURLWithPath: CommandLine.arguments[1])
            for (label, units) in [("CPU only", MLComputeUnits.cpuOnly), ("CPU + Neural Engine", MLComputeUnits.cpuAndNeuralEngine), ("All", MLComputeUnits.all)] {
                let configuration = MLModelConfiguration()
                configuration.computeUnits = units
                let plan = try await MLComputePlan.load(contentsOf: url, configuration: configuration)
                print("Allowed units: \(label)")
                switch plan.modelStructure {
                case .neuralNetwork(let network):
                    for layer in network.layers {
                        if let usage = plan.deviceUsage(for: layer) {
                            print("  \(layer.name) [\(layer.type)]: preferred=\(usage.preferred); supported=\(usage.supported)")
                        } else { print("  \(layer.name) [\(layer.type)]: device usage unavailable") }
                    }
                case .program(let program):
                    for (name, function) in program.functions.sorted(by: { $0.key < $1.key }) {
                        print("  function \(name)")
                        for op in function.block.operations {
                            if let usage = plan.deviceUsage(for: op) {
                                print("    \(op.operatorName): preferred=\(usage.preferred); supported=\(usage.supported)")
                            } else { print("    \(op.operatorName): device usage unavailable") }
                        }
                    }
                default: print("  unsupported model structure")
                }
            }
            print("Plan reports anticipated/preferred devices, not a runtime execution trace.")
        } catch {
            fputs("Compute plan failed: \(error)\n", stderr)
            exit(1)
        }
    }
}
