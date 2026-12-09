#pragma once
#include "boo/city_modules.hpp"
#include "boo/m1_scene.hpp"
#include "boo/wind_field.hpp"
#include <algorithm>
#include <cmath>
#include <cstdint>

namespace macfilm {
// Source: TrilogyMeshRenderer::render's two planter instances and poseOrchid.
// Motion assumes the default Family / non-reduced-flash full-motion settings.
inline constexpr float planterRoot[3]{.03f,-2.68f,.34f};
inline bool planterOrchidsActive(float t) noexcept {
    return t>=0 && t<338.5f && !(t>=82 && t<90) &&
           !(t>=245 && t<275) && !(t>=295 && t<301);
}
inline void orchidCompose(const float* a,const float* b,float* out) noexcept {
    for(int row=0;row<3;++row) for(int col=0;col<4;++col) {
        out[row*4+col]=a[row*4]*b[col]+a[row*4+1]*b[4+col]+a[row*4+2]*b[8+col];
        if(col==3) out[row*4+col]+=a[row*4+3];
    }
}
// Source poseOrchid: anchor the stem at the sculpted root and pose each
// blade independently. Base, reveal and motion are supplied by the caller.
inline void applyOrchidPose(const float base[12],uint32_t part,float t,float reveal,float movement,float phase,float gust,float rows[12]) noexcept {
    const float wind=boo::terraceBreeze(t,phase),nod=std::sin(t*.62f+.65f+phase);
    const float origin[3]{};
    float stem[12]; boo::writeModelTransform(stem,origin,0,movement*(.043f*nod-.13f*gust),movement*(.07f*wind+.28f*gust),1);
    for(int row=0;row<3;++row) stem[row*4+3]=planterRoot[row]-(stem[row*4]*planterRoot[0]+stem[row*4+1]*planterRoot[1]+stem[row*4+2]*planterRoot[2]);
    float rooted[12]; orchidCompose(base,stem,rooted);
    if(part<10 || part>16) { std::copy_n(rooted,12,rows); return; }
    float pitch=0,yaw=0,roll=0;
    if(part<=14) {
        const float wingPhase=float(part-10)*.58f+phase;
        const float wave=std::sin(t*.97f+wingPhase)+.28f*std::sin(t*1.61f+wingPhase);
        const float wingSide=(part==11 || part==13) ? -1.f : 1.f;
        yaw=part==10 ? 0.f : wingSide*.13f*wave*movement;
        pitch=(part==10 ? .09f : .036f)*wave*movement;
        roll=part>=13 ? wingSide*.065f*wave*movement : 0.f;
    }
    float blade[12]; boo::writeModelTransform(blade,origin,yaw,pitch,roll,.35f+.65f*reveal);
    orchidCompose(rooted,blade,rows);
}
inline void heroOrchidTransform(uint32_t part,float t,float reveal,float rows[12]) noexcept {
    const float x=std::clamp((t-335.5f)/6.f,0.f,1.f),care=x*x*x*(x*(x*6.f-15.f)+10.f);
    const float position[]{.402f*care,5.85f-2.113f*care,5.5f+.735f*care};
    float base[12]; boo::writeModelTransform(base,position,-.10f-.08f*care,0,0,1.05f*(1.f-.962f*care));
    applyOrchidPose(base,part,t,reveal,1.f,0.f,0.f,rows);
}
inline void planterOrchidTransform(uint32_t part,float t,uint32_t plant,float rows[12]) noexcept {
    const float side=plant ? 1.f : -1.f;
    const float fade=std::clamp((338.5f-t)/3.f,0.f,1.f);
    const float scale=(plant ? .50f : .62f)*fade;
    const float hub[3]{side*4.85f,2.86f-scale*planterRoot[1],7.02f};
    float base[12]; boo::writeModelTransform(base,hub,-side*.46f,0,0,scale);
    const auto courier=boo::sanctuaryCourierPosition(t-(plant ? 0.f : 9.7f/4.f),1.f);
    const float dx=courier[0]-4.85f,dz=courier[2]-7.02f;
    const float pulse=std::clamp(1.f-(dx*dx+dz*dz)/11.f,0.f,1.f);
    const float gust=(plant ? 1.f : .55f)*pulse*pulse*fade;
    const float phase=side*1.8f,movement=.87f;
    applyOrchidPose(base,part,t,1.f,movement,phase,gust,rows);
}
}
