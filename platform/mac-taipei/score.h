#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

void taipeiRenderScore(float* stereo);
void taipeiRenderScoreEdition(float* stereo, int frameCount, uint32_t edition);

#ifdef __cplusplus
}
#endif
