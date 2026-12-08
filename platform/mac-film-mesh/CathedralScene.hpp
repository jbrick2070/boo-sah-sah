#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>

// Enamel cathedral's static parts and translation, transcribed from the full
// film branches in TrilogyMeshRenderer::isPartActiveInShow and ::transform.
// Only part IDs contained in enamel_cathedral.bmesh are handled here.
namespace macfilm {
inline float smooth(float x) noexcept {
    x=std::clamp(x,0.f,1.f);
    return x*x*x*(x*(x*6.f-15.f)+10.f);
}
inline bool cathedralPartActive(uint32_t part,float t) noexcept {
    const bool arch=part>=200 && part<=207;
    const bool terrace=part>=210 && part<=215;
    const bool ribbons=part>=216 && part<=219;
    if (t<0 || t>360) return false;
    if (t<45) return terrace && t>=30.5f;
    if (t<100) return arch || terrace;
    if (t<150) return terrace || ribbons;
    if (t<245) return terrace;
    if (t<275) return false;
    if (t<338.5f) return arch || terrace || ribbons;
    return terrace && t<341.8f;
}
inline float cathedralPartY(uint32_t part,float t) noexcept {
    float y=0;
    if (part>=200 && part<=207) {
        if (t>=335.5f) y=-6.2f*smooth((t-335.5f)/3.f);
    } else if (part>=210 && part<=215) {
        if (t<45) y=-4.5f*(1.f-smooth((t-30.5f)/7.5f));
        if (t>=335.5f) y=-9.f*smooth((t-335.5f)/6.f);
    } else if (part>=216 && part<=219) {
        y=.14f*std::sin(t*.85f+float(part-216)*1.15f);
        if (t>=335.5f) y+=5.5f*smooth((t-335.5f)/3.f);
    }
    return y;
}
}
