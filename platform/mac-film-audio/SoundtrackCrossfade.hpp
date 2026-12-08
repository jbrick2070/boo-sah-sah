#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>

// Sample math shared by the experimental bounded-buffer soundtrack transition.
// Mirrors AudioSynthesizer48k's track seam and 768-sample C1 voice crossfade.
namespace macsoundtrack {
constexpr uint32_t kCrossfadeSamples = 768;
constexpr uint64_t kTrackSeamSamples = 2400;
constexpr double kPi = 3.14159265358979323846;
inline float seamGain(uint64_t sample, uint64_t length) noexcept {
    if (length <= 6000) return 1.0f;
    const uint64_t index = sample % length;
    if (index < kTrackSeamSamples) {
        const float u = float(index) / float(kTrackSeamSamples);
        return 0.5f - 0.5f * std::cos(float(kPi) * u);
    }
    if (length - index < kTrackSeamSamples) {
        const float u = float(length - index) / float(kTrackSeamSamples);
        return 0.5f - 0.5f * std::cos(float(kPi) * u);
    }
    return 1.0f;
}
inline float incomingGain(uint32_t position) noexcept {
    if (position >= kCrossfadeSamples) return 1.0f;
    const float u = float(position) / float(kCrossfadeSamples);
    return 0.5f * (1.0f - std::cos(float(kPi) * u));
}
inline float blendSample(float oldSample, float newSample, uint64_t oldFrame, uint64_t oldLength,
                         uint64_t newFrame, uint64_t newLength, uint32_t fadeFrame) noexcept {
    const float in = incomingGain(fadeFrame);
    return std::clamp(oldSample * seamGain(oldFrame, oldLength) * (1.0f - in) +
                      newSample * seamGain(newFrame, newLength) * in, -1.0f, 1.0f);
}
}
