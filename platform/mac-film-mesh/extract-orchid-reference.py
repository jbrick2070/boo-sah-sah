#!/usr/bin/env python3
"""Compile the original Windows pose implementation as a Mac-side reference."""
from pathlib import Path
import sys
source=Path('src/render/trilogy_renderer.cpp').read_text()
def extract(start,end):
    if source.count(start)!=1 or end not in source[source.index(start):]:
        raise SystemExit('Windows orchid pose source changed; review reference extraction')
    pos=source.index(start)
    return source[pos:source.index(end,pos)]
compose=extract('void composeAffine(', '\nusing BirdTransforms')
pose=extract('void poseOrchid(', '\nDrawConstants driftingPetal')
Path(sys.argv[1]).write_text('''#include "boo/m1_scene.hpp"
#include "boo/wind_field.hpp"
#include <algorithm>
#include <cmath>
#include <cstdint>
namespace boo {
struct DrawConstants { float rows[12]{}; };
constexpr float kOrchidRoot[3]{0.03f,-2.68f,0.34f};
'''+compose+pose+'''
}
void sourceOrchidPose(const float* base,uint32_t part,float reveal,float t,float movement,float phase,float gust,float* result) {
    boo::DrawConstants draw{};
    std::copy_n(base,12,draw.rows);
    boo::poseOrchid(draw,part,reveal,t,movement,phase,gust);
    std::copy_n(draw.rows,12,result);
}
''')
