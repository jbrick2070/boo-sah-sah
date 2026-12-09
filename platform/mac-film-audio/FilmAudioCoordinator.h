#import <AVFoundation/AVFoundation.h>
#import "FilmAudioBands.h"
#import "FilmPresentedTime.h"

NS_ASSUME_NONNULL_BEGIN
// Standalone experiment. All control and status calls belong to one thread.
@interface FilmAudioCoordinator : NSObject
@property(nonatomic, readonly) NSUInteger selectedSlot;
@property(nonatomic, readonly) NSUInteger activeSlot;
@property(nonatomic, readonly) uint64_t filmFrame;
@property(nonatomic, readonly) BOOL filmEnded;
@property(nonatomic, getter=isLooping) BOOL looping;
@property(nonatomic, readonly) uint64_t trackFrame;
@property(nonatomic, readonly) uint64_t underrunFrames;
@property(nonatomic, readonly) uint64_t decoderFailures;
@property(nonatomic, readonly, nullable) NSString *customTrackName;
@property(nonatomic, readonly, nullable) NSString *customImportError;
@property(nonatomic, readonly) BOOL presentationTimingInvalid;
@property(nonatomic, readonly) NSTimeInterval reportedOutputPresentationLatency;
@property(nonatomic, getter=isPaused) BOOL paused;
@property(nonatomic, getter=isMuted) BOOL muted;
@property(nonatomic) BOOL midnightEdition;
@property(nonatomic, readonly) uint64_t editionToken;
@property(nonatomic, readonly) uint64_t appliedEditionToken;
@property(nonatomic) float outputVolume;
- (nullable instancetype)initWithAssetRoot:(NSURL*)root offline:(BOOL)offline error:(NSError**)error;
- (BOOL)start:(NSError**)error;
- (void)stop;
// Slots 0–4: procedural score and four bundled tracks. Slot 5 is a validated custom track.
- (BOOL)selectSlot:(NSUInteger)slot;
// Completion runs on the control/main thread when validation finishes and the
// switch has been queued; inspect selection/status for the later worker result.
- (void)loadExternalURL:(NSURL*)url completion:(void (^)(NSError * _Nullable error))completion;
- (NSUInteger)cycleForward;
- (NSUInteger)cycleBackward;
// Scene seeks reposition the film and procedural score, never an active song.
- (void)seekFilmToFrame:(uint64_t)frame;
// The returned sequence identifies the requested seek in presented-time maps.
- (uint64_t)requestFilmSeekToFrame:(uint64_t)frame;
- (BOOL)seekTrackToFrame:(uint64_t)frame;
- (BOOL)estimatePresentedTime:(FilmPresentedTime*)snapshot;
- (BOOL)estimatePresentedFilmFrame:(uint64_t*)frame;
- (BOOL)estimatePresentedFilmFrame:(uint64_t*)frame timelineSequence:(uint64_t*)sequence;
// Snapshot belongs to the latest rendered source block, ahead of presentation.
- (BOOL)copyBandSnapshot:(FilmAudioBandSnapshot*)snapshot NS_SWIFT_NAME(readBandSnapshot(_:));
- (AVAudioEngineManualRenderingStatus)renderOffline:(AVAudioFrameCount)frames toBuffer:(AVAudioPCMBuffer*)buffer error:(NSError**)error;
@end
NS_ASSUME_NONNULL_END
