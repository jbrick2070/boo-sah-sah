#!/usr/bin/env python3
"""Extract portable Windows scene rules without changing their source or behavior."""
from pathlib import Path
import sys
source=Path('src/render/trilogy_renderer.cpp').read_text()
def take(start,end):
    if source.count(start)!=1 or end not in source[source.index(start):]:
        raise SystemExit('Windows scene source changed; review extraction')
    pos=source.index(start)
    return source[pos:source.index(end,pos)]
compose=take('void composeAffine(', '\nusing BirdTransforms')
pose=take('void poseOrchid(', '\nDrawConstants driftingPetal')
active=take('    bool isPartActiveInShow(', '\n    // The buildings of one city')
result='''// Generated from src/render/trilogy_renderer.cpp; run extract-source.py --write.
// Do not edit: the exact source method and pose body are compiled here.
namespace boo::scene::source {
struct DrawConstants { float rows[12]{}; };
struct Part { BmeshSubmesh sub{}; uint32_t kit=0; };
constexpr float kOrchidRoot[3]{0.03f,-2.68f,0.34f};
'''+compose+'\n'+pose+'''\nstruct Selector {
    ShowVisualMode visualMode=ShowVisualMode::FullFilm360s;
'''+active+'''\n};
}
'''
path=Path('platform/mac-scene-evaluator/SourceRules.inc')
if sys.argv[1:] == ['--write']:
    path.write_text(result)
elif sys.argv[1:] == ['--check']:
    if not path.exists() or path.read_text()!=result: raise SystemExit('Generated scene source is stale; review and run --write')
else: raise SystemExit('Usage: extract-source.py --write | --check')
