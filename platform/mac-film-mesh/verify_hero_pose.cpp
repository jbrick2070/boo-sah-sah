#include "OrchidPlanters.hpp"
#include "FilmCamera.hpp"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstdio>
void sourceOrchidPose(const float*,uint32_t,float,float,float,float,float,float*);
int main() {
    size_t checked=0; float maxError=0;
    for(float t : {0.f,30.f,40.f,45.f,48.f,95.f,105.f,150.f,196.f,275.f,335.5f,338.5f,341.5f,350.f,359.f}) {
        // Original Windows transform: FullFilm360s orchid placement and dawn scale.
        float p=std::clamp((t-335.5f)/6.f,0.f,1.f);
        float care=p*p*p*(p*(p*6.f-15.f)+10.f);
        const float xyz[]{.402f*care,5.85f-2.113f*care,5.5f+.735f*care};
        float base[12]; boo::writeModelTransform(base,xyz,-.10f-.08f*care,0,0,1.05f*(1.f-.962f*care));
        const auto camera=macfilm::filmCamera(static_cast<int64_t>(t*48000));
        for(uint32_t part=0;part<24;++part) for(float reveal : {0.f,.25f,1.f,camera.revealOpen01}) {
            float expected[12],actual[12]; sourceOrchidPose(base,part,reveal,t,1.f,0.f,0.f,expected);
            macfilm::heroOrchidTransform(part,t,reveal,actual);
            for(int i=0;i<12;++i) {
                float d=std::abs(actual[i]-expected[i]); maxError=std::max(maxError,d);
                if(!std::isfinite(actual[i])||d>1e-6f) { std::fprintf(stderr,"Pose mismatch t=%.2f part=%u reveal=%.3f component=%d: %.8f vs %.8f\n",t,part,reveal,i,actual[i],expected[i]); return 1; }
                ++checked;
            }
        }
    }
    // The planted stem remains anchored and each moving blade follows the
    // current reveal, including before, through and after the opening cue.
    for(float t : {30.f,40.f,45.f,48.f,105.f,196.f,350.f}) {
        auto camera=macfilm::filmCamera(static_cast<int64_t>(t*48000));
        float stem[12],blade[12],closed[12],open[12];
        macfilm::heroOrchidTransform(1,t,camera.revealOpen01,stem);
        macfilm::heroOrchidTransform(11,t,camera.revealOpen01,blade);
        macfilm::heroOrchidTransform(11,t,0,closed); macfilm::heroOrchidTransform(11,t,1,open);
        float bladeDifference=0,revealDifference=0;
        for(int i=0;i<12;++i) { bladeDifference=std::max(bladeDifference,std::abs(stem[i]-blade[i])); revealDifference=std::max(revealDifference,std::abs(closed[i]-open[i])); }
        if(bladeDifference<1e-5f || revealDifference<1e-5f) { std::fprintf(stderr,"Blade pose or reveal did not vary at %.1f\n",t); return 1; }
    }
    std::printf("Hero orchid pose: %zu matrix components match extracted Windows pose (max error %.8f); camera reveal and per-part motion exercised\n",checked,maxError);
}
