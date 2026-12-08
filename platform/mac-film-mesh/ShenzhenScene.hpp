#pragma once
#include "boo/m1_scene.hpp"
#include <algorithm>
#include <cmath>
#include <cstdint>

namespace macfilm {
inline bool shenzhenActive(float t) noexcept { return t>=245.f && t<275.f; }

// The static Shenzhen kit is in world coordinates. Aircraft and rotor
// transforms follow TrilogyMeshRenderer::transform for FullFilm360s.
inline void shenzhenPartTransform(uint32_t part,float t,float rows[12]) noexcept {
    float position[3]{0,0,0}, yaw=0,pitch=0,roll=0,rotorTilt=0;
    if (part>=100 && part<=125) {
        const auto pose=boo::evaluateEvtolPose(boo::ShowVisualMode::FullFilm360s,t);
        std::copy_n(pose.position,3,position);
        yaw=pose.yaw; pitch=pose.pitch; roll=pose.roll; rotorTilt=pose.rotorTilt();
    }
    boo::writeModelTransform(rows,position,yaw,pitch,roll,1.f);
    if (part>=110 && part<126) {
        const uint32_t rotor=std::min<uint32_t>(5u,part>=120 ? part-120 : part-110);
        const auto& pivot=boo::kEvtolRotorPivots[rotor];
        const float px=pivot[0],py=pivot[1],pz=pivot[2];
        const float direction=(rotor&1u) ? -1.f : 1.f;
        const float spin=part>=120 ? direction*t*38.f+float(rotor)*1.05f : 0.f;
        const float cs=std::cos(spin),ss=std::sin(spin),ct=std::cos(rotorTilt),st=std::sin(rotorTilt);
        const float local[12]{
            cs,0,-ss,px-cs*px+ss*pz,
            ss*st,ct,cs*st,py-ss*st*px-ct*py-cs*st*pz,
            ss*ct,-st,cs*ct,pz-ss*ct*px+st*py-cs*ct*pz
        };
        float combined[12];
        for (int row=0;row<3;++row) {
            for (int col=0;col<3;++col)
                combined[row*4+col]=rows[row*4]*local[col]+rows[row*4+1]*local[4+col]+rows[row*4+2]*local[8+col];
            combined[row*4+3]=rows[row*4]*local[3]+rows[row*4+1]*local[7]+rows[row*4+2]*local[11]+rows[row*4+3];
        }
        std::copy_n(combined,12,rows);
    }
}
}
