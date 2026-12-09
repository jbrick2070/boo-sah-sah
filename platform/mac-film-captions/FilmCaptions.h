#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
// The returned UTF-8 text is owned by the calling thread and is valid until
// that thread's next call. Samples use the original 48 kHz film clock.
typedef struct {
    const char *text;
    float alpha;
    uint8_t active;
    uint8_t endCard;
} FilmCaption;
void FilmCaptionEvaluate(uint64_t frame, uint8_t enabled, FilmCaption *out);
#ifdef __cplusplus
}
#endif
