#!/usr/bin/env python3
"""Connect path scheduling probes to a private instrumented graph."""
from pathlib import Path
import subprocess
import sys

HERE = Path(__file__).resolve().parent
root = HERE.parents[1]
work = Path(sys.argv[1]).resolve()
subprocess.run([sys.executable, str(HERE.parent / "mac-film-ray-profile/prepare.py"), work], cwd=root, check=True)


def edit(relative, replacements):
    path = work / "checkout" / relative
    if path.is_symlink() or not path.resolve().is_relative_to(work):
        raise ValueError(f"Not a private copy: {path}")
    source = path.read_text()
    for old, new in replacements:
        if source.count(old) != 1:
            raise ValueError(f"Unexpected anchor in {relative}: {old!r}")
        source = source.replace(old, new, 1)
    path.write_text(source)


edit("platform/mac-film-ray-overlay/RayOverlay.mm", [
    ('#include <array>', '''#include <array>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <optional>'''),
    ('} // namespace\nstruct RayOverlay::Impl {', '''} // namespace
#include "../mac-film-ray-scheduling/ReplayOverlay.inc"
struct RayOverlay::Impl {'''),
    ('id<MTLRenderPipelineState> pso,splitPSO;', 'id<MTLRenderPipelineState> pso,splitPSO;\n    ReplayPipelines replay{};'),
    ('    why=p_->splitPSO?"":', '''    if (const char* path = getenv("BOO_PATH_REPLAY_LIBRARY"); path && p_->splitPSO) {
        auto library = [p_->device newLibraryWithURL:[NSURL fileURLWithPath:@(path)] error:&error];
        MTLRenderPipelineDescriptor* capture = [pd copy];
        capture.fragmentFunction = [library newFunctionWithName:@"PSMain"];
        if (capture.fragmentFunction) p_->replay.capture = [p_->device newRenderPipelineStateWithDescriptor:capture error:&error];
        auto compute = [&](NSString *name) -> id<MTLComputePipelineState> {
            auto function = [library newFunctionWithName:name];
            return function ? [p_->device newComputePipelineStateWithFunction:function error:&error] : nil;
        };
        p_->replay.perPixel = compute(@"replayFourPathsPerPixel");
        p_->replay.perPath = compute(@"replayOnePathPerThread");
        p_->replay.combine = compute(@"combineDiffusePaths");
        if (!p_->replay.capture || !p_->replay.perPixel || !p_->replay.perPath || !p_->replay.combine) {
            p_->splitPSO = nil;
        }
    }
    why=p_->splitPSO?"":'''),
    ('        auto en = BooProfRender(cb,pass,@"original.ray");', '''        std::optional<ReplayBuffers> capture;
        const char* replayOutput = getenv("BOO_PATH_REPLAY_OUTPUT");
        if (replayOutput && split && sampling.level == 3 && scene.interFlags == 0x01099010u) {
            ok(p_->replay.capture, "Missing private scheduling pipelines");
            capture.emplace(p_->device, size_t(scene.width) * scene.height);
            auto clear = BooProfBlit(cb,@"replay.clear");
            ok(clear, "No path scheduling clear encoder");
            [clear fillBuffer:capture->claims range:NSMakeRange(0,capture->claims.length) value:0];
            [clear endEncoding];
        }
        auto en = BooProfRender(cb,pass,@"original.ray");'''),
    ('[en setRenderPipelineState:split ? p_->splitPSO : p_->pso];',
     '[en setRenderPipelineState:capture ? p_->replay.capture : split ? p_->splitPSO : p_->pso];'),
    ('        [en setFragmentBuffer:material.cityLightCells offset:0 atIndex:9];',
     '''        [en setFragmentBuffer:material.cityLightCells offset:0 atIndex:9];
        if (capture) {
            [en setFragmentBuffer:capture->receivers offset:0 atIndex:10];
            [en setFragmentBuffer:capture->claims offset:0 atIndex:11];
            [en setFragmentBuffer:capture->reference offset:0 atIndex:12];
        }'''),
    ('        return {true, s.authoredOpaque.size()', '''        if (capture) encodeReplay(cb,p_->replay,*capture,s,scene,textures,samplers,@(replayOutput));
        return {true, s.authoredOpaque.size()''')
])


entry = work / "checkout/platform/mac-film-quality-sweep/main.swift"
source = entry.read_text()
entry.write_text(source[:source.index("func run(_ w:Int")] + (HERE / "main.swift.inc").read_text())
