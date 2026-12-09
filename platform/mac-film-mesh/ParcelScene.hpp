#pragma once
#include "boo/baked_physics.hpp"
#include "boo/city_modules.hpp"
#include "boo/m1_scene.hpp"
#include <algorithm>
#include <cmath>
#include <cstdint>

namespace macfilm {
// Full-film kit-2 visibility. The caller also suppresses screen-space inserts.
inline bool parcelActive(float t) noexcept {
    return t>=0 && t<335.5f && !(t>=245.f && t<275.f);
}
// The experimental player currently runs the original default motion setting (1).
// At that setting the source's scaled baked pose simplifies to the track pose.
inline void parcelTransform(uint32_t part,float t,const boo::BakedPhysics& physics,float rows[12]) noexcept {
    const auto rest=boo::sanctuaryParcelPose(t,1.f);
    const bool line=part==boo::kParcelLine;
    const auto& pos=part==boo::kParcelDock ? boo::kParcelDockPosition : (line ? rest.lineOrigin : rest.center);
    boo::writeModelTransform(rows,pos.data(),part==boo::kParcelCase ? rest.yaw : 0,0,0,1);
    if (line) rows[5]*=rest.lineLength;
    if (part==boo::kParcelDock) return;
    const auto* track=physics.find("parcel_case");
    if (!track || !track->covers(t)) return;
    const auto baked=track->sample(t);
    const float x=baked.rotation[0],y=baked.rotation[1],z=baked.rotation[2],w=baked.rotation[3];
    const float r[9]{1-2*(y*y+z*z),2*(x*y-z*w),2*(x*z+y*w),
                     2*(x*y+z*w),1-2*(x*x+z*z),2*(y*z-x*w),
                     2*(x*z-y*w),2*(y*z+x*w),1-2*(x*x+y*y)};
    if (!line) {
        for(int row=0;row<3;++row) { for(int col=0;col<3;++col) rows[row*4+col]=r[row*3+col]; rows[row*4+3]=baked.position[row]; }
        return;
    }
    float d[3]; for(int i=0;i<3;++i) d[i]=baked.position[i]+r[i*3+1]*.26f-rest.lineOrigin[i];
    const float length=std::max(.018f,std::sqrt(d[0]*d[0]+d[1]*d[1]+d[2]*d[2]));
    const float a[3]{-d[0]/length,-d[1]/length,-d[2]/length};
    const float ref[3]{std::abs(a[2])<.9f?0.f:1.f,0.f,std::abs(a[2])<.9f?1.f:0.f};
    float b[3]{a[1]*ref[2]-a[2]*ref[1],a[2]*ref[0]-a[0]*ref[2],a[0]*ref[1]-a[1]*ref[0]};
    const float bl=std::max(1e-6f,std::sqrt(b[0]*b[0]+b[1]*b[1]+b[2]*b[2])); for(float& v:b) v/=bl;
    const float c[3]{b[1]*a[2]-b[2]*a[1],b[2]*a[0]-b[0]*a[2],b[0]*a[1]-b[1]*a[0]};
    for(int row=0;row<3;++row) { rows[row*4]=b[row]; rows[row*4+1]=a[row]*length; rows[row*4+2]=c[row]; rows[row*4+3]=rest.lineOrigin[row]; }
}
}
