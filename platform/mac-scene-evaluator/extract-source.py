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
iris_base=take('                const float iris=std::clamp(f.moodIrisAngle,0.f,1.f);', '\n            } else if(pt>=224&&pt<=227)')
iris_baked=take('        if(p.kit>=4 && p.sub.part>=220 && p.sub.part<=223) {', '\n        if(p.kit==2 && (p.sub.part==kParcelCase || p.sub.part==kParcelLine))')
damper_constants=take('constexpr float kDamperCentre[3]', '\n\n// Moves the damper ball')
damper_split=take('uint32_t splitTaipeiDamper(Bmesh& mesh)', '\n#if defined(BOO_HAS_PHYSX)')
damper_base=take('        if(p.kit==2) {\n            scale=.080f;', '\n        if(p.kit==3) {')
damper_pose=take('        if(p.kit==2 && p.sub.part==kTaipeiDamperPart) {', '\n        if(p.kit>=4 && p.sub.part>=220 && p.sub.part<=223)')
flight=take('float cityFlightMotion(const FrameContext& f)', '\nvoid poseOrchid(')
vector_math=take('void normalize(float v[3])', '\nbool isCutoutMaterial')
chunks=take('    void buildChunks() {', '\n    void selectCity(')
select_city=take('    void selectCity(', '\n    bool isPartActiveInShow(')
result='''// Generated from src/render/trilogy_renderer.cpp; run extract-source.py --write.
// Do not edit: the exact source method and pose body are compiled here.
namespace boo::scene::source {
struct DrawConstants { float rows[12]{}; };
struct Part { BmeshSubmesh sub{}; uint32_t kit=0; };
constexpr float kOrchidRoot[3]{0.03f,-2.68f,0.34f};
'''+compose+'\n'+flight+'\n'+pose+'\n'+damper_constants+'\n'+damper_split+'\n'+vector_math+'''
struct CityChunk { uint32_t kit=0; std::array<float,3> center{}; float radius=0; std::vector<uint32_t> placements; };
struct SelectedPlacement { uint32_t id; std::array<float,3> detailScale; };
struct ModuleSelection { std::vector<SelectedPlacement> visible,rayOnly; };
struct CityBuilder {
    const CityModuleLayout& city;
    std::vector<CityChunk> chunks;
'''+chunks+'''
};
struct CitySelector {
    const CityModuleLayout& city;
    const std::vector<CityChunk>& chunks;
    std::vector<ModuleSelection> selectedModules;
'''+select_city+'''
};
struct Selector {
    ShowVisualMode visualMode=ShowVisualMode::FullFilm360s;
'''+active+'''\n};
// Scoped adapter: exact source iris initialization and baked-pivot blocks.
std::array<float,12> irisTransform(uint32_t pt,const FrameContext& f,float time,const BakedPhysics& physics) {
    Part p{}; p.kit=5; p.sub.part=pt;
    float x=0,y=0,z=0,yaw=0,pitch=0,roll=0,scale=1;
    auto filmBakedPhysics=[&]() -> const BakedPhysics& { return physics; };
'''+iris_base+'''
    const float position[3]={x,y,z};
    float rows[12];
    writeModelTransform(rows,position,yaw,pitch,roll,scale);
    DrawConstants dc{};
    std::copy_n(rows,12,dc.rows);
'''+iris_baked+'''
    std::array<float,12> result{}; std::copy_n(dc.rows,12,result.begin()); return result;
}
// Scoped adapter: exact source Taipei placement and baked damper transform.
std::array<float,12> damperTransform(const FrameContext& f,float time,const BakedPhysics& physics) {
    Part p{}; p.kit=2; p.sub.part=kTaipeiDamperPart;
    ShowVisualMode visualMode=ShowVisualMode::FullFilm360s;
    float x=0,y=0,z=0,yaw=0,pitch=0,roll=0,scale=1;
    auto smoother=[](float v){v=std::clamp(v,0.f,1.f);return v*v*v*(v*(v*6.f-15.f)+10.f);};
    auto filmBakedPhysics=[&]() -> const BakedPhysics& { return physics; };
'''+damper_base+'''
    const float position[3]={x,y,z}; float rows[12];
    writeModelTransform(rows,position,yaw,pitch,roll,scale);
    DrawConstants dc{}; std::copy_n(rows,12,dc.rows);
'''+damper_pose+'''
    std::array<float,12> result{}; std::copy_n(dc.rows,12,result.begin()); return result;
}
}
'''
path=Path('platform/mac-scene-evaluator/SourceRules.inc')
if sys.argv[1:] == ['--write']:
    path.write_text(result)
elif sys.argv[1:] == ['--check']:
    if not path.exists() or path.read_text()!=result: raise SystemExit('Generated scene source is stale; review and run --write')
else: raise SystemExit('Usage: extract-source.py --write | --check')
