#!/usr/bin/env python3
"""Extract the unchanged parcel pose branches from the Windows renderer."""
from pathlib import Path
import re,sys
s=Path('src/render/trilogy_renderer.cpp').read_text()
def take(a,b):
    if s.count(a)!=1:raise SystemExit('Windows parcel pose marker changed: '+a)
    i=s.index(a);return s[i:s.index(b,i)]
compact=lambda x:re.sub(r'\s+','',x)
for clause in ('for (auto part : {kParcelCase,kParcelLine,kParcelDock}) appendKit(buildParcelHardware(part));',
               'append(part,draw,0,true,false);'):
    if compact(clause) not in compact(s):raise SystemExit('Windows parcel routing changed: '+clause)
flight=take('float cityFlightMotion(const FrameContext& f)','\nvoid poseOrchid(')
parcel=take('        if(p.kit==2 && p.sub.part==kParcelDock) {','        const float position[3] = {x, y, z};')
matrix=take('        const float position[3] = {x, y, z};','        if(p.kit==2 && p.sub.part==kTaipeiDamperPart) {')
baked=take('        if(p.kit==2 && (p.sub.part==kParcelCase || p.sub.part==kParcelLine)) {\n            // Baked PhysX swing','        if (police && p.sub.part!=kShanghaiPoliceCabin) {')
text='''// Generated unchanged source branches from src/render/trilogy_renderer.cpp.
'''+('inline '+flight)+'''
struct ParcelPart { boo::BmeshSubmesh sub; uint32_t kit; };
struct ParcelDraw { float rows[12]{}; };
struct ParcelPoseSource {
    const boo::BakedPhysics& physics;
    const boo::BakedPhysics& filmBakedPhysics() const { return physics; }
    ParcelDraw transform(const ParcelPart& p,const boo::FrameContext& f,float time) const {
#if defined(__clang__)
#pragma clang fp contract(off)
#endif
        ParcelDraw dc{};float scale=1,x=0,y=0,z=0,yaw=0,pitch=0,roll=0,lineLength=1;
'''+parcel+matrix+baked+'''        return dc;
    }
};
'''
p=Path('platform/mac-film-ray-parcel/ParcelPose.inc')
if sys.argv[1:]==['--write']:p.write_text(text)
elif sys.argv[1:]==['--check']:
    if p.read_text()!=text:raise SystemExit('Windows parcel pose changed; review source')
else:raise SystemExit('pass --write or --check')
