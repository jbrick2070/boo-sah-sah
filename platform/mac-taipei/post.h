#include <stdint.h>

enum { TaipeiBloomLevels = 6, TaipeiPostWordCount = 28 };

#ifdef __cplusplus
extern "C" {
#endif

void taipeiBloomDown(uint32_t width, uint32_t height, uint32_t level, uint32_t* words);
void taipeiBloomUp(uint32_t width, uint32_t height, uint32_t sourceLevel, uint32_t* words);
void taipeiComposite(uint32_t width, uint32_t height, float seconds, float revealOpen01, uint32_t* words);

#ifdef __cplusplus
}
#endif
