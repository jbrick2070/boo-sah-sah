#pragma once
#include <stdint.h>

// Latest source-render block, not an acoustic or presentation-aligned sample.
typedef struct FilmAudioBandSnapshot {
    float rms, low, mid, high;
    uint64_t filmFrameStart;
    uint64_t hostTime;
    uint32_t frameCount;
    uint64_t sequence;
    uint64_t timelineSequence;
} FilmAudioBandSnapshot;
