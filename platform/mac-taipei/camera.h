#include <stdint.h>

enum { TaipeiDurationSeconds = 60, TaipeiSampleRate = 48000, TaipeiSceneWordCount = 28 };

#ifdef __cplusplus
extern "C" {
#endif

float taipeiCamera(float seconds, float aspect, float* constants);
uint32_t taipeiCueSeed(float seconds);

#ifdef __cplusplus
}
#endif
