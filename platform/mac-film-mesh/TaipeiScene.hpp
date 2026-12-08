#pragma once
#include "CathedralScene.hpp"
#include <cstdint>

namespace macfilm {
struct TaipeiPlacement { float x,y,z,scale; };
// Original authored static Taipei-kit parts 0..8; generated scene parts have
// separate rules and are not yet included in this component.
inline bool taipeiPartActive(uint32_t part,float t) noexcept {
    if (part>8 || t<0 || t>360 || (t>=245 && t<275)) return false;
    if (t>=338.5f) return part==0 || part==3 || part==4 || part==6;
    return true;
}
inline TaipeiPlacement taipeiPlacement(float t) noexcept {
    const float care=smooth((t-335.5f)/6.f);
    return {18.5f+14.5f*care,-9.6f*care,60.f+6.f*care,.080f-.016f*care};
}
}
