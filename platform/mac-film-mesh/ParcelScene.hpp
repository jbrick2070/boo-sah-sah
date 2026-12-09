#pragma once
#include "boo/baked_physics.hpp"
#include "boo/bmesh.hpp"
#include "boo/city_modules.hpp"
#include "boo/m1_scene.hpp"
#include <algorithm>
#include <cmath>
#include <cstdint>

namespace macfilm {
namespace parcel {
using namespace boo;
#include "../mac-film-ray-parcel/ParcelPose.inc"
}

// Full-film kit-2 visibility. The caller also suppresses the river and orbital inserts.
inline bool parcelActive(float seconds) noexcept {
    return seconds >= 0 && seconds < 335.5f && !(seconds >= 245.f && seconds < 275.f);
}

inline void parcelTransform(uint32_t part, float seconds, const boo::BakedPhysics &physics,
                            float rows[12], float motionScale = 1.f, bool reducedFlash = false) noexcept {
    boo::BmeshSubmesh sub{};
    sub.part = part;
    boo::FrameContext frame{};
    frame.motionScale = motionScale;
    frame.reducedFlash = reducedFlash;
    const auto pose = parcel::ParcelPoseSource{physics}.transform({sub, 2}, frame, seconds);
    std::copy_n(pose.rows, 12, rows);
}
}
