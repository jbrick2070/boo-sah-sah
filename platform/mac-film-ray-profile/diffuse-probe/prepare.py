#!/usr/bin/env python3
"""Wire a trace-only fragment into the private attachment comparison."""
from pathlib import Path
import subprocess
import sys

here = Path(__file__).resolve().parent
work = Path(sys.argv[1]).resolve()
root = here.parents[2]
subprocess.run([sys.executable, str(here.parent / "stage-repeat/prepare.py"), work], cwd=root, check=True)
checkout = work / "checkout"


def edit(relative, *patches):
    path = checkout / relative
    if path.is_symlink() or not path.resolve().is_relative_to(checkout):
        raise ValueError(f"Expected a private copy of {relative}")
    source = path.read_text()
    for before, after in patches:
        if source.count(before) != 1:
            raise ValueError(f"Unexpected source anchor in {relative}: {before}")
        source = source.replace(before, after)
    path.write_text(source)


edit("platform/mac-film-ray-overlay/RayOverlay.mm",
     ('#include <CommonCrypto/CommonDigest.h>', '''#include <CommonCrypto/CommonDigest.h>
#include "../mac-film-original-city/CityPacking.hpp"
#include "../mac-film-ray-profile/diffuse-probe/WitnessGeometry.inc"'''),
     ("id<MTLRenderPipelineState> pso,splitPSO;", "id<MTLRenderPipelineState> pso,splitPSO,diffuseTracePSO;"),
     ('    why=p_->splitPSO?"":', '''    if (const char *path = getenv("BOO_DIFFUSE_PROBE_LIBRARY"); path && p_->splitPSO) {
        auto library = [p_->device newLibraryWithURL:[NSURL fileURLWithPath:@(path)] error:&error];
        MTLRenderPipelineDescriptor *trace = [pd copy];
        trace.fragmentFunction = [library newFunctionWithName:@"PSMain"];
        if (trace.fragmentFunction)
            p_->diffuseTracePSO = [p_->device newRenderPipelineStateWithDescriptor:trace error:&error];
        if (!p_->diffuseTracePSO) p_->splitPSO = nil;
    }
    why=p_->splitPSO?"":'''),
     ('        auto en = BooProfRender(cb,pass,@"original.ray");', '''        constexpr unsigned tracePixels=11, samples=4, words=24;
        id<MTLBuffer> claims=nil, pathRecords=nil;
        const char *traceFile = getenv("BOO_DIFFUSE_PROBE_REPORT");
        const bool record = traceFile && split && demand.frame.samplePosition==12003200 &&
            scene.width==2560 && scene.height==1440 && sampling.level==3;
        if (record) {
            ok(p_->diffuseTracePSO, "Diffuse witness pipeline unavailable");
            unsigned counts[tracePixels]{}, records[tracePixels*samples*words]{};
            claims = [p_->device newBufferWithBytes:counts length:sizeof counts options:MTLResourceStorageModeShared];
            pathRecords = [p_->device newBufferWithBytes:records length:sizeof records options:MTLResourceStorageModeShared];
            ok(claims && pathRecords, "Diffuse witness allocation failed");
        }
        auto en = BooProfRender(cb,pass,@"original.ray");'''),
     ('[en setRenderPipelineState:split ? p_->splitPSO : p_->pso];',
      '[en setRenderPipelineState:record ? p_->diffuseTracePSO : split ? p_->splitPSO : p_->pso];'),
     ('        [en setFragmentBuffer:material.cityLightCells offset:0 atIndex:9];',
      '''        [en setFragmentBuffer:material.cityLightCells offset:0 atIndex:9];
        if (record) {
            [en setFragmentBuffer:claims offset:0 atIndex:10];
            [en setFragmentBuffer:pathRecords offset:0 atIndex:11];
        }'''),
     ('        [en endEncoding];', '''        [en endEncoding];
        if (record) {
            NSString *output = @(traceFile);
            auto retained = ready.snapshot;
            [cb addCompletedHandler:^(id<MTLCommandBuffer> done) {
                if (done.status != MTLCommandBufferStatusCompleted) return;
                auto counts = static_cast<const uint32_t *>(claims.contents);
                auto data = static_cast<const uint32_t *>(pathRecords.contents);
                NSMutableArray *perPixel = [NSMutableArray arrayWithCapacity:tracePixels];
                NSMutableDictionary *triangles = [NSMutableDictionary new];
                for (unsigned i=0; i<tracePixels; ++i) {
                    NSMutableArray *paths = [NSMutableArray arrayWithCapacity:samples];
                    if (counts[i]==1u) {
                        for (unsigned sample=0; sample<samples; ++sample) {
                            NSMutableArray *values = [NSMutableArray arrayWithCapacity:words];
                            const uint32_t *sampleWords = data+(i*samples+sample)*words;
                            for (unsigned word=0; word<words; ++word) [values addObject:@(sampleWords[word])];
                            [paths addObject:values];
                            if (sampleWords[23]==2u) {
                                const uint32_t hit=sampleWords[8], primitive=sampleWords[9];
                                NSString *key=[NSString stringWithFormat:@"%u:%u",hit,primitive];
                                if (!triangles[key]) {
                                    if (auto row = witnessTriangle(*retained,hit,primitive)) triangles[key]=row;
                                }
                            }
                        }
                    }
                    [perPixel addObject:@{@"claims":@(counts[i]), @"paths":paths}];
                }
                // Retain both sides of the previously observed ties even when
                // this run selects only one side of each pair.
                const uint32_t observed[][2] = {{299,0},{240,36},{1683,134},{1683,14},{1683,135},{1684,3},{1684,14},{1684,15}};
                for (const auto &pair : observed) {
                    NSString *key=[NSString stringWithFormat:@"%u:%u",pair[0],pair[1]];
                    if (!triangles[key]) {
                        if (auto row=witnessTriangle(*retained,pair[0],pair[1])) triangles[key]=row;
                    }
                }
                NSData *report = [NSJSONSerialization dataWithJSONObject:@{@"pixels":perPixel, @"triangles":triangles} options:0 error:nil];
                [report writeToFile:output atomically:YES];
            }];
        }'''))

# A controlled traversal-order comparison only. User IDs, BLAS references
# and shader instance data remain untouched. Published scenes use stock order.
edit("platform/mac-film-ray-atlas/RayAtlas.mm",
     ("        auto ib = [device newBufferWithBytes:desc.data()", '''        if (current && getenv("BOO_DIFFUSE_PROBE_REVERSE_DESCRIPTORS"))
            std::reverse(desc.begin(), desc.end());
        auto ib = [device newBufferWithBytes:desc.data()'''))

entry = checkout / "platform/mac-film-quality-sweep/main.swift"
assert not entry.is_symlink() and entry.resolve().is_relative_to(checkout)
source = entry.read_text()
begin = source.index("func runTrace()")
body = source[begin:source.index("    for index in 0..<15", begin)]
before = body.index("    let graphs =")
after = body.index("    let descriptor =", before)
body = body[:before] + '''    let graph = try TaipeiPipeline(libraryURL: lib, useNeuralCaustics: true, assetRoot: assets)
    guard graph.usesNeuralCaustics, graph.originalPathLevel == 3 else { throw PreviewError("Original paths and tensor required") }
''' + body[after:]
body = body.replace("let target = graphs[0].device", "let target = graph.device")
body = body.replace("trace: StageTrace? = nil, expectCurrent:", "trace: StageTrace? = nil, paths: Bool = false, expectCurrent:")
body = body.replace('    let receipt = dest.appendingPathComponent("ray-inputs.json")',
                    '    let receipt = dest.appendingPathComponent("ray-inputs.json")\n    let witness = dest.appendingPathComponent("diffuse-paths.json")')
body = body.replace('''        stageTrace = trace
        if trace != nil''','''        stageTrace = trace
        if paths {
            if FileManager.default.fileExists(atPath: witness.path) { try FileManager.default.removeItem(at: witness) }
            setenv("BOO_DIFFUSE_PROBE_REPORT", witness.path, 1)
        }
        if trace != nil''')
body = body.replace('            unsetenv("BOO_STAGE_INPUT_RECEIPT")', '            unsetenv("BOO_STAGE_INPUT_RECEIPT")\n            unsetenv("BOO_DIFFUSE_PROBE_REPORT")')
body = body.replace('''        return ["queries": Int(evidence?.queryCount(forCommand: command) ?? 0), "inputs": inputs]''',
                    '''        var result = ["queries": Int(evidence?.queryCount(forCommand: command) ?? 0), "inputs": inputs]
        if paths {
            guard let report = try JSONSerialization.jsonObject(with: Data(contentsOf: witness)) as? [String: Any],
                  let pixels = report["pixels"], let triangles = report["triangles"] else {
                throw PreviewError("Incomplete diffuse witness")
            }
            result["pixels"] = pixels
            result["triangles"] = triangles
        }
        return result''')
entry.write_text(source[:begin] + body + (here / "trials.swift.inc").read_text())
