#pragma once

#include <algorithm>
#include <array>
#include <cstdint>

namespace boo {

inline constexpr uint32_t kNumBloomMips = 6;
inline constexpr std::array<float, kNumBloomMips> kBloomUpsampleWeights{
    0.28f, 0.24f, 0.19f, 0.14f, 0.09f, 0.06f
};

constexpr float bloomPrefilterGainM(uint32_t levels) noexcept {
    const uint32_t n = std::clamp(levels, 1u, kNumBloomMips);
    if (n == 1u) return 1.000000f;
    float sumW = 0.0f;
    for (uint32_t i = 0; i < n; ++i) sumW += kBloomUpsampleWeights[i];
    return 2.5725f * kBloomUpsampleWeights[0] / sumW;
}

using ActGrade = std::array<float, 16>;
inline constexpr ActGrade kGradeSanctuary{
    0.90f, 0.93f, 0.99f, 1.10f, 0.0010f, 0.0013f, 0.0018f, 0.98f,
    0.98f, 0.97f, 0.93f, 0.99f, 1.06f, 0.98f, 1.01f, 1.04f
};

struct alignas(16) GpuM1PostConstants {
    float invSize[2]{};
    float bloomThreshold = 1.35f;
    float scaleOrVignette = 1.0f;
    uint32_t isFirstDownsample = 0;
    uint32_t ditherSeed = 0;
    float preExposure = 0.92f;
    float bloomIntensity = 0.22f;
    float focusDistance = 0.0f;
    float focusWeight = 0.0f;
    float anamorphicWeight = 0.0f;
    float padding = 0.0f;
    // Four packed float4s; see M1PostCB in the composite shader.
    float grade[16]{};
};
static_assert(sizeof(GpuM1PostConstants) == 112, "GpuM1PostConstants must match the composite shader");

inline GpuM1PostConstants makeM1BloomDownConstants(
    uint32_t width, uint32_t height, uint32_t level, float prefilterGain) noexcept {
    GpuM1PostConstants constants{};
    constants.invSize[0] = 1.0f / static_cast<float>(width);
    constants.invSize[1] = 1.0f / static_cast<float>(height);
    // The soft knee lights windows while keeping unlit facades out of bloom.
    constants.bloomThreshold = 0.80f;
    constants.isFirstDownsample = (level == 0u) ? 1u : 0u;
    constants.bloomIntensity = (level == 0u) ? prefilterGain : 1.0f;
    return constants;
}

inline GpuM1PostConstants makeM1BloomUpConstants(
    uint32_t width, uint32_t height, uint32_t sourceLevel) noexcept {
    GpuM1PostConstants constants{};
    constants.invSize[0] = 1.0f / static_cast<float>(width);
    constants.invSize[1] = 1.0f / static_cast<float>(height);
    constants.bloomIntensity = kBloomUpsampleWeights[sourceLevel] / kBloomUpsampleWeights[sourceLevel - 1u];
    return constants;
}

inline GpuM1PostConstants makeM1CompositeConstants(
    uint32_t width, uint32_t height, uint32_t aovMode, uint32_t bloomCount,
    uint32_t ditherSeed, float revealOpen01, const ActGrade& grade) noexcept {
    GpuM1PostConstants constants{};
    constants.invSize[0] = 1.0f / static_cast<float>(width);
    constants.invSize[1] = 1.0f / static_cast<float>(height);
    constants.scaleOrVignette = (aovMode != 0u) ? 0.0f : 0.24f;
    constants.isFirstDownsample = aovMode | ((bloomCount & 0xFu) << 12u);
    constants.ditherSeed = ditherSeed;
    constants.preExposure = 0.94f;
    constants.bloomIntensity = (aovMode != 0u) ? 0.0f : (0.18f + 0.06f * revealOpen01);
    std::copy(grade.begin(), grade.end(), constants.grade);
    return constants;
}

} // namespace boo
