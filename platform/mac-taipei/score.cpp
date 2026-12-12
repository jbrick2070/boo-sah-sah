#include "boo/audio.hpp"
#include "camera.h"
#include "score.h"

#include <algorithm>
#include <cstddef>

void taipeiRenderScoreEdition(float* stereo, int frameCount, uint32_t edition)
{
    if (!stereo || frameCount <= 0) return;
    const int fadeFrames = std::min(frameCount, static_cast<int>(boo::AudioSynthesizer48k::kGainRampSamples));
    boo::AudioSynthesizer48k synth;
    synth.setDurationSamples(frameCount);
    synth.setEdition(edition == 1u ? boo::Edition::Midnight : boo::Edition::Family);
    const int bodyFrames = frameCount - fadeFrames;
    if (bodyFrames > 0) {
        synth.renderFrames(stereo, static_cast<uint32_t>(bodyFrames), false, false, 1.0f);
    }
    if (fadeFrames > 0) {
        synth.renderFrames(stereo + static_cast<size_t>(bodyFrames) * 2u,
                           static_cast<uint32_t>(fadeFrames), false, true, 1.0f);
    }
}

void taipeiRenderScore(float* stereo)
{
    taipeiRenderScoreEdition(stereo, TaipeiSampleRate * TaipeiDurationSeconds, 0u);
}
