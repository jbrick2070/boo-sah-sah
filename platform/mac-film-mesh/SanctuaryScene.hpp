#pragma once
#include "CathedralScene.hpp"
#include "boo/baked_physics.hpp"
#include "boo/m1_scene.hpp"
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <string>

namespace macfilm {
inline bool microbialActive(uint32_t part,float t) noexcept {
    return part>=220 && part<=227 && ((t>=150 && t<195) || (t>=275 && t<338.5f));
}
inline bool dawnActive(uint32_t part,float t) noexcept {
    return part>=230 && part<=249 && t>=335.5f && t<=360.f;
}
inline void dawnTransform(float t,float rows[12]) noexcept {
    const float position[3]{0,-4.8f*(1.f-smooth((t-335.5f)/6.f)),0};
    boo::writeModelTransform(rows,position,0,0,0,1);
}
// This experimental renderer currently uses the neutral director value 0.5.
// The original baked vane's pivot/quaternion is applied when available.
inline void microbialTransform(uint32_t part,float t,const boo::BakedPhysics& physics,float rows[12]) noexcept {
    const float iris=.5f;
    float position[3]{0,0,0}, yaw=0,roll=0,scale=1;
    const boo::BakedTrack* vane=nullptr;
    if (part>=220 && part<=223) {
        position[1]=5.75f; position[2]=5.5f;
        scale=.96f+.08f*iris;
        const float direction=(part&1u)?-1.f:1.f;
        const bool geared=physics.find("iris_vane_0")!=nullptr;
        roll=direction*(.04f*std::sin(t*.32f)+(geared ? 0.f : (iris-.5f)*.12f));
        yaw=.018f*std::sin(t*.4f+float(part-220));
        vane=physics.find("iris_vane_"+std::to_string(part-220));
    }
    boo::writeModelTransform(rows,position,yaw,0,roll,scale);
    if (!vane) return;
    const auto turn=vane->sample(iris);
    const float qx=turn.rotation[0],qy=turn.rotation[1],qz=turn.rotation[2],qw=turn.rotation[3];
    const float r[9]{1.f-2.f*(qy*qy+qz*qz),2.f*(qx*qy-qz*qw),2.f*(qx*qz+qy*qw),
                     2.f*(qx*qy+qz*qw),1.f-2.f*(qx*qx+qz*qz),2.f*(qy*qz-qx*qw),
                     2.f*(qx*qz-qy*qw),2.f*(qy*qz+qx*qw),1.f-2.f*(qx*qx+qy*qy)};
    float local[12];
    for (int row=0;row<3;++row) {
        for (int col=0;col<3;++col) local[row*4+col]=r[row*3+col];
        local[row*4+3]=turn.position[row]-(r[row*3]*turn.position[0]+r[row*3+1]*turn.position[1]+r[row*3+2]*turn.position[2]);
    }
    float combined[12];
    for (int row=0;row<3;++row) {
        for (int col=0;col<3;++col)
            combined[row*4+col]=rows[row*4]*local[col]+rows[row*4+1]*local[4+col]+rows[row*4+2]*local[8+col];
        combined[row*4+3]=rows[row*4]*local[3]+rows[row*4+1]*local[7]+rows[row*4+2]*local[11]+rows[row*4+3];
    }
    std::copy_n(combined,12,rows);
}
}
