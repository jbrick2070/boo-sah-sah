#import <Foundation/Foundation.h>
#import "../mac-film-audio/FilmAudioBands.h"

NS_ASSUME_NONNULL_BEGIN
typedef struct FilmDirectorPilotResult {
    BOOL valid;
    BOOL neural;
    BOOL liveAudio;
    float lightTension;
    float bloom;
    float spectralShift;
} FilmDirectorPilotResult;

// Control/evaluate calls belong to one owner thread. Inference remains on the
// existing background worker. Do not interpret CPU_AND_NE as proof of ANE use.
@interface FilmDirectorPilot : NSObject
- (nullable instancetype)initWithCuePath:(NSString*)cuePath modelPath:(NSString*)modelPath error:(NSError**)error;
- (void)beginSeek:(uint64_t)sequence;
- (void)invalidateTiming;
- (FilmDirectorPilotResult)updateFrame:(uint64_t)frame timelineSequence:(uint64_t)sequence
                             dtSeconds:(double)dt paused:(BOOL)paused
                              hasBands:(BOOL)hasBands bands:(FilmAudioBandSnapshot)bands;
@property(nonatomic, readonly) NSString* statusDescription;
@end
NS_ASSUME_NONNULL_END
