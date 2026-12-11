#pragma once

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct BooTimelineScene {
    const char* id;
    int64_t start_sample;
    int64_t end_sample;
    const char* visual;
    const char* fallback_visual;
    const char* audio_section;
    int64_t reveal_sample;
    const char* preferred_engine;
} BooTimelineScene;

typedef struct BooTimelineInfo {
    int32_t sample_rate;
    int64_t duration_samples;
    const char* edition;
    uint64_t seed;
} BooTimelineInfo;

bool boo_timeline_load(const char* path);
int32_t boo_timeline_scene_at(int64_t sample);
int32_t boo_timeline_scene_count(void);
BooTimelineScene boo_timeline_scene(int32_t index);
BooTimelineInfo boo_timeline_info(void);

#ifdef __cplusplus
}
#endif
