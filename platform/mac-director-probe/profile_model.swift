import Foundation
import CoreML

// Headless Instruments target for an experimental compiled legacy convolution
// model. The loop is diagnostic load, not a film-performance measurement.
guard CommandLine.arguments.count == 2 else { fatalError("provide model.mlmodelc") }
let config=MLModelConfiguration(); config.computeUnits = .cpuAndNeuralEngine
let model=try MLModel(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1]),configuration:config)
let features=try MLMultiArray(shape:[16,1,1],dataType:.float32)
for i in 0..<16 { features[i]=NSNumber(value:Float(i)/16) }
let provider=try MLDictionaryFeatureProvider(dictionary:["features":features])
let until=Date().addingTimeInterval(5)
var count=0, checksum:Double=0
while Date()<until {
    autoreleasepool {
        do {
            let result=try model.prediction(from:provider)
            guard let output=result.featureValue(for:"director_out")?.multiArrayValue, output.count==10 else { fatalError("invalid model output") }
            checksum += output[0].doubleValue; count += 1
        } catch { fatalError("prediction failed: \(error)") }
    }
}
print("Completed \(count) diagnostic predictions; checksum \(checksum)")
