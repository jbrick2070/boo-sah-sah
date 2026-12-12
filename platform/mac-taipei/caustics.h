#include <stdint.h>

enum { TaipeiSirenLayers = 64, TaipeiSirenHalfWords = 64 * 1024 };

#ifdef __cplusplus
extern "C" {
#endif

void taipeiSirenWeights(uint16_t* dense);
void taipeiSirenReference(const uint16_t* dense, uint32_t x, uint32_t y,
                          float seconds, float reveal, float phaseShift, float* rgba);

#ifdef __cplusplus
}
#endif
