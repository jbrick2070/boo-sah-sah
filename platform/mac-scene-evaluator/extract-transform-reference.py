#!/usr/bin/env python3
"""Compile the entire unchanged Windows transform method for a test oracle."""
from pathlib import Path
import sys
src=Path('src/render/trilogy_renderer.cpp').read_text()
def take(start,end):
    if src.count(start)!=1 or end not in src[src.index(start):]: raise SystemExit('Windows transform source changed')
    i=src.index(start); return src[i:src.index(end,i)]
compose=take('void composeAffine(', '\nusing BirdTransforms')
flight=take('float cityFlightMotion(const FrameContext& f)', '\nvoid poseOrchid(')
damper_constants=take('constexpr float kDamperCentre[3]', '\n\n// Moves the damper ball')
damper_split=take('uint32_t splitTaipeiDamper(Bmesh& mesh)', '\n#if defined(BOO_HAS_PHYSX)')
transform=take('    DrawConstants transform(const Part& p,const FrameContext& f,float time,bool oppositeAirliner=false)', '\n};\nTrilogyMeshRenderer::TrilogyMeshRenderer')
Path(sys.argv[1]).write_text('''#include "boo/api.hpp"
#include "boo/bmesh.hpp"
#include "boo/baked_physics.hpp"
#include "boo/m1_scene.hpp"
#include "boo/city_modules.hpp"
#include "boo/wind_banner.hpp"
#include <algorithm>
#include <cmath>
#include <string>
#include <unordered_map>
namespace boo {
namespace {
struct DrawConstants {float rows[12]{}; uint32_t first=0,mat=0,part=0,pad=0;};
'''+damper_constants+'\n'+damper_split+'\n'+compose+flight+'''
struct SourceTransformForTest {
    struct Part { BmeshSubmesh sub; uint32_t kit; };
    ShowVisualMode visualMode=ShowVisualMode::FullFilm360s;
    const BakedPhysics& physics;
    const BakedPhysics& filmBakedPhysics() const { return physics; }
'''+transform+'''
};
}
uint32_t sourceSplitDamperReference(Bmesh& mesh) { return splitTaipeiDamper(mesh); }
void sourceTransformReference(uint32_t kit,uint32_t part,const FrameContext& frame,float time,const BakedPhysics& physics,float* rows) {
    SourceTransformForTest::Part p{}; p.kit=kit; p.sub.part=part;
    auto draw=SourceTransformForTest{ShowVisualMode::FullFilm360s,physics}.transform(p,frame,time);
    std::copy_n(draw.rows,12,rows);
}
}
''')
