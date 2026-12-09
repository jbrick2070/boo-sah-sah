#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <limits>

namespace macfilm::glass {
struct Rect { unsigned left,top,right,bottom; };
// Mirrors trilogy_renderer.cpp's unjittered cameraClipRows / accumulateGlassBounds
// and 60% cutoff. Include each visible glass draw's indexed-vertex local bounds.
// Tiled renders or a visible deforming glass draw must call requireFullCopy().
class Bounds {
    float lo_[2]={INFINITY,INFINITY},hi_[2]={-INFINITY,-INFINITY};
    bool full_=false,seen_=false;
public:
    void requireFullCopy() { full_=true; }
    void include(const float lo[3],const float hi[3],const float world[12],const float clip[12]) {
        if(full_)return;
        for(unsigned a=0;a<3;a++) if(!std::isfinite(lo[a])||!std::isfinite(hi[a])||lo[a]>hi[a]) { full_=true;return; }
        for(unsigned i=0;i<8;i++){
            float p[3]={i&1?hi[0]:lo[0],i&2?hi[1]:lo[1],i&4?hi[2]:lo[2]},v[3],c[3];
            auto apply=[](const float* r,const float* q){return r[0]*q[0]+r[1]*q[1]+r[2]*q[2]+r[3];};
            for(unsigned a=0;a<3;a++)v[a]=apply(world+4*a,p);
            for(unsigned a=0;a<3;a++)c[a]=apply(clip+4*a,v);
            if(!std::isfinite(c[2])||c[2]<=.1f){full_=true;return;}
            for(unsigned a=0;a<2;a++){float n=c[a]/c[2];if(!std::isfinite(n)){full_=true;return;}
                lo_[a]=std::min(lo_[a],n);hi_[a]=std::max(hi_[a],n);}
            seen_=true;
        }
    }
    Rect rectangle(unsigned w,unsigned h,float jitterX=0,float jitterY=0) const {
        Rect full{0,0,w,h};
        if(full_||!seen_||!std::isfinite(jitterX)||!std::isfinite(jitterY))return full;
        float pad=std::ceil(.114f*float(h))+2.f;
        auto clamp=[](float n,unsigned size){return static_cast<unsigned>(std::clamp(n,0.f,float(size)));};
        Rect box{clamp(std::floor(((lo_[0]+jitterX)*.5f+.5f)*w-pad),w),
                 clamp(std::floor((.5f-(hi_[1]+jitterY)*.5f)*h-pad),h),
                 clamp(std::ceil(((hi_[0]+jitterX)*.5f+.5f)*w+pad),w),
                 clamp(std::ceil((.5f-(lo_[1]+jitterY)*.5f)*h+pad),h)};
        if(box.right<=box.left||box.bottom<=box.top)return full;
        return uint64_t(box.right-box.left)*(box.bottom-box.top)*100<=uint64_t(w)*h*60 ? box : full;
    }
};
}
