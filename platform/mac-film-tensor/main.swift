import Foundation

do {
    let path=CommandLine.arguments[1]
    let cues=try FilmTensorCueSheet(url:URL(fileURLWithPath:path))
    let samples:[Int64]=[0,2160000-1,2160000,4800000-1,4800000,7200000-1,7200000,9360000-1,9360000,11760000-1,11760000,13200000-1,13200000,17280000-1,17280000]
    for s in samples { print("\(s) \(cues.seed(sample:s)) \(cues.phase(sample:s,midnight:false).bitPattern) \(cues.phase(sample:s,midnight:true).bitPattern)") }
    for seed:UInt32 in 0...255 { print("seed \(seed) \(FilmTensorCueSheet.phase(seed:seed,midnight:false).bitPattern) \(FilmTensorCueSheet.phase(seed:seed,midnight:true).bitPattern)") }
} catch {
    fputs("Cue sheet rejected: \(error)\n",stderr)
    exit(1)
}
