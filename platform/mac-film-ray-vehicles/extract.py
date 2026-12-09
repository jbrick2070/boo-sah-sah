"""Compile the flight/lift branches and assembly from the current Windows renderer."""
from pathlib import Path
import re
import sys
s=Path('src/render/trilogy_renderer.cpp').read_text()
def compact(text):return re.sub(r"\s+", "", text)
for clause in (
    'if(!mesh.proceduralFallback && !fault && k<3) appendKit(buildCityAircraft(kSkyPlane));',
    'if(k==0) appendKit(buildShanghaiPoliceHelicopter());',
    'if(k==1) appendKit(buildCityAircraft(kShenzhenRelay));',
    'appendKit(buildCityAircraft(kSkyDrone));',
    'appendKit(buildCityBlimp(cityBlimpSigns(UiStrings::instance().languageTag())));',
    'if(part.kit==2 && part.sub.part==kSkyPlane) append(part,s.transform(part,f,sceneTime,true),0,true,false,1u);',
    'append(part,jDraw,0u,true,false,10u,false);',
    'appendKit(buildCityLift(kObservatoryLiftShaft));appendKit(buildCityLift(kObservatoryLiftCab));',
    'appendKit(buildCityLift(kWaterfrontLiftRails));appendKit(buildCityLift(kWaterfrontLiftCab));',
):
    if compact(clause) not in compact(s):raise SystemExit('Windows generated geometry routing changed: '+clause)
def take(a,b):
    if s.count(a)!=1: raise SystemExit('Windows transform marker changed: '+a)
    i=s.index(a);return s[i:s.index(b,i)]
flight=take('float cityFlightMotion(const FrameContext& f)', '\nvoid poseOrchid(')
# Preserve source default scale and the separate police rotor matrix multiplication.
header=take('    DrawConstants transform(const Part& p,const FrameContext& f,float time,bool oppositeAirliner=false)', '        float rotorTilt')
police=take('        const bool police = p.kit==0', '        if (p.kit == 1 && p.sub.part >= 20u')
taipei=take('        if(p.kit==2) {\n            scale=.080f;', '        if(p.kit==3)')
air=take('        if(p.sub.part==kSkyDrone && p.kit==2)', '        if(p.kit>=4)')
matrix=take('        const float position[3] = {x, y, z};','        rows[5]*=lineLength;')
rotors=take('        if (police && p.sub.part!=kShanghaiPoliceCabin)', '        if(p.kit==1 && p.sub.part>=110')
source='// Generated from src/render/trilogy_renderer.cpp by extract.py.\n'+take('void composeAffine(', '\nusing BirdTransforms')+flight+'''
struct Part {BmeshSubmesh sub;uint32_t kit;};
struct DrawConstants {float rows[12]{};};
struct Pose {
    static constexpr auto visualMode=ShowVisualMode::FullFilm360s;
'''+header+police+taipei+air+matrix+'        std::copy_n(rows,12,dc.rows);\n'+rotors+'        return dc;\n    }\n};\n'
path=Path('platform/mac-film-ray-vehicles/VehiclePose.inc')
if sys.argv[1:]==['--write']:path.write_text(source)
elif sys.argv[1:]==['--check']:
    if path.read_text()!=source:raise SystemExit('Windows vehicle pose changed; review generated file')
else:raise SystemExit('pass --write or --check')
