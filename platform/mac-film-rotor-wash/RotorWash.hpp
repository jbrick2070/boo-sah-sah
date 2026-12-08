#pragma once
#include "boo/m1_scene.hpp"
#include <algorithm>
#include <cmath>
#include <cstdint>
namespace macfilm::rotor {
struct RotorWash { float hubs[6][4]{}; float axisMotion[4]{}; };
static_assert(sizeof(RotorWash)==112);
// Source rotorWashConstants, deterministic Family film / no live audio.
inline RotorWash evaluate(int64_t sample,int32_t rate,float motionScale=1.f,float audioLow=0.f,bool reducedFlash=false) {
    RotorWash wash{}; if(rate<=0 || sample<245LL*rate || sample>=275LL*rate) return wash;
    const float seconds=float(double(sample)/rate);
    const auto pose=boo::evaluateEvtolPose(boo::ShowVisualMode::FullFilm360s,seconds);
    float model[12]; boo::writeModelTransform(model,pose.position,pose.yaw,pose.pitch,pose.roll);
    const float ct=std::cos(pose.rotorTilt()),st=std::sin(pose.rotorTilt());
    for(uint32_t row=0;row<3;++row) {
        const float* m=model+4*row;
        wash.axisMotion[row]=-m[1]*ct+m[2]*st;
        for(uint32_t i=0;i<6;++i) {
            const auto& p=boo::kEvtolRotorPivots[i];
            wash.hubs[i][row]=m[0]*p[0]+m[1]*p[1]+m[2]*p[2]+m[3]-.32f*wash.axisMotion[row];
        }
    }
    const float bass=reducedFlash?0.f:std::clamp(audioLow,0.f,1.f);
    for(auto& hub:wash.hubs) hub[3]=.64f+.10f*bass;
    wash.axisMotion[3]=std::clamp(motionScale,.15f,1.f);return wash;
}
}
