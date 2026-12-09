#pragma once
#include "CathedralScene.hpp"
#include "boo/bmesh.hpp"
#include <cstdint>
#include <span>

namespace macfilm {
struct TaipeiPlacement { float x,y,z,scale; };
inline constexpr uint32_t kTaipeiDepthPart = 7;
inline constexpr uint32_t kTaipeiDepthMaterial = 1;
inline constexpr uint32_t kTaipeiHeroPayloadCrc = 0x252bd557u;

inline const boo::BmeshSubmesh* taipeiDepthSubmesh(std::span<const boo::BmeshSubmesh> submeshes) noexcept {
    const boo::BmeshSubmesh* found = nullptr;
    for (const auto& submesh : submeshes) {
        if (submesh.part != kTaipeiDepthPart) continue;
        if (found || submesh.material != kTaipeiDepthMaterial || !submesh.indexCount) return nullptr;
        found = &submesh;
    }
    return found;
}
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
