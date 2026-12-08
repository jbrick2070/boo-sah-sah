#pragma once
#include "boo/m1_scene.hpp"
#include <cstdint>

namespace macfilm {
inline bool shanghaiActive(int64_t sample,int32_t rate=48000) noexcept {
    return rate>0 && sample>=82LL*rate && sample<90LL*rate;
}
inline bool orbitalActive(int64_t sample,int32_t rate=48000) noexcept {
    boo::FrameContext frame{};
    frame.samplePosition=sample; frame.sampleRate=rate;
    return boo::isOrbitalCutaway(boo::ShowVisualMode::FullFilm360s,frame);
}
inline boo::M1CameraState filmCamera(int64_t sample,int32_t rate=48000) noexcept {
    if (shanghaiActive(sample,rate)) return boo::evaluateShanghaiRiverCamera(sample-36LL*rate,rate,false,1.f);
    return boo::evaluateShowCamera(boo::ShowVisualMode::FullFilm360s,sample,rate,.5f,false,1.f);
}
}
