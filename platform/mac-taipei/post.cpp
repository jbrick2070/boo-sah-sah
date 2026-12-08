#include "post.h"
#include "camera.h"
#include "m1_post.hpp"

#include <cstring>

static_assert(TaipeiBloomLevels == boo::kNumBloomMips);
static_assert(sizeof(boo::GpuM1PostConstants) == TaipeiPostWordCount * sizeof(uint32_t));

void taipeiBloomDown(uint32_t width, uint32_t height, uint32_t level, uint32_t* words)
{
    const auto constants = boo::makeM1BloomDownConstants(
        width, height, level, boo::bloomPrefilterGainM(TaipeiBloomLevels));
    std::memcpy(words, &constants, sizeof(constants));
}

void taipeiBloomUp(uint32_t width, uint32_t height, uint32_t sourceLevel, uint32_t* words)
{
    const auto constants = boo::makeM1BloomUpConstants(width, height, sourceLevel);
    std::memcpy(words, &constants, sizeof(constants));
}

void taipeiComposite(uint32_t width, uint32_t height, float seconds, float revealOpen01, uint32_t* words)
{
    const auto sample = static_cast<uint64_t>(seconds * static_cast<double>(TaipeiSampleRate));
    auto constants = boo::makeM1CompositeConstants(
        width, height, 0u, TaipeiBloomLevels, static_cast<uint32_t>(sample / 800u) ^ taipeiCueSeed(seconds),
        revealOpen01, boo::kGradeSanctuary);
    constants.isFirstDownsample |= 0x200u; // Lens ghosts and halo, matching the M1 film pass.
    constants.bloomThreshold = 0.0f; // This slot carries the live beat envelope in the composite.
    std::memcpy(words, &constants, sizeof(constants));
}
