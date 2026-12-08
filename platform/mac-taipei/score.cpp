#include "boo/audio.hpp"
#include "camera.h"
#include "score.h"

void taipeiRenderScore(float* stereo)
{
    constexpr int totalFrames = TaipeiSampleRate * TaipeiDurationSeconds;
    constexpr int fadeFrames = boo::AudioSynthesizer48k::kGainRampSamples;
    boo::AudioSynthesizer48k synth;
    synth.setDurationSamples(totalFrames);
    synth.renderFrames(stereo, totalFrames - fadeFrames, false, false, 1.0f);
    synth.renderFrames(stereo + (totalFrames - fadeFrames) * 2, fadeFrames, false, true, 1.0f);
}
