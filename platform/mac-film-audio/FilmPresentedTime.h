#pragma once
#import <Foundation/Foundation.h>
#include <stdint.h>
// One host-time estimate: output stream count never wraps at the film end.
typedef struct FilmPresentedTime {
    uint64_t filmFrame, streamFrame, timelineSequence, epoch, loopCount;
    BOOL held, ended, looping, looped;
} FilmPresentedTime;
