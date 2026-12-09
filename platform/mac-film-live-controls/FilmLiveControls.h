#import <Foundation/Foundation.h>
#import "../mac-film-audio/FilmAudioBands.h"
NS_ASSUME_NONNULL_BEGIN
// Output is only valid for this update's presented frame and timeline.
typedef struct FilmLiveControlsResult {
    BOOL valid,liveBands,neural,seeking;
    float irisAngle,lightTension,spectralShift,bloom,cutAccent;
    float low,mid,high,beat,level;
    uint32_t packedAudio;
} FilmLiveControlsResult;
// Calls on one owner thread; does not block the audio render callback.
@interface FilmLiveControls : NSObject
- (nullable instancetype)initWithCuePath:(NSString*)cuePath modelPath:(NSString*)modelPath error:(NSError**)error;
- (void)beginSeek:(uint64_t)sequence;
- (void)invalidateTiming;
- (FilmLiveControlsResult)updateFrame:(uint64_t)frame timelineSequence:(uint64_t)sequence
    timingValid:(BOOL)timingValid dtSeconds:(double)dt paused:(BOOL)paused muted:(BOOL)muted
    reducedFlash:(BOOL)reducedFlash midnight:(BOOL)midnight hasBands:(BOOL)hasBands bands:(FilmAudioBandSnapshot)bands;
@end
NS_ASSUME_NONNULL_END
