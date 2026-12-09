#pragma once
#include <algorithm>
#include <cstdint>
namespace macsoundtrack {
inline constexpr uint64_t filmDuration=360ull*48000, fadeFrames=8ull*48000;
// Windows full-film rule: last eight seconds fade linearly unless looping.
inline float filmEndGain(uint64_t frame,bool looping) noexcept {
    if(looping)return 1.f;
    const uint64_t remaining=filmDuration-std::min(frame,filmDuration);
    return static_cast<float>(std::min(1.0,double(remaining)/double(fadeFrames)));
}
}
