#import <AVFoundation/AVFoundation.h>

NS_ASSUME_NONNULL_BEGIN
// Standalone streamed OST player; this component retains no full decoded PCM.
// Slot 0 requests the procedural score;
// the host must enable its own synthesizer for that slot. Select/seek/start/stop
// must be called from one control thread; completion-driven album advancement is
// serialized internally. This is not yet wired into FilmAudio or the film player.
@interface SoundtrackPlayer : NSObject
+ (nullable NSString *)titleForSlot:(NSUInteger)slot;
@property (nonatomic, readonly) NSUInteger selectedSlot;
@property (nonatomic, readonly) uint64_t trackFrame;
@property (nonatomic, readonly) NSUInteger automaticAdvanceCount;
@property (nonatomic, readonly) BOOL paused;
@property (nonatomic, readonly, nullable) NSError *lastPlaybackError;
@property (nonatomic) float outputVolume;
- (nullable instancetype)initWithAssetRoot:(NSURL *)assetRoot offline:(BOOL)offline error:(NSError **)error;
- (BOOL)start:(NSError **)error;
- (void)stop;
- (uint64_t)durationFramesForSlot:(NSUInteger)slot;
- (BOOL)selectSlot:(NSUInteger)slot error:(NSError **)error;
- (BOOL)seekTrackToFrame:(uint64_t)frame error:(NSError **)error;
- (BOOL)cycleForward:(NSError **)error;
- (BOOL)cycleBackward:(NSError **)error;
- (BOOL)setPaused:(BOOL)paused error:(NSError **)error;
- (AVAudioEngineManualRenderingStatus)renderOffline:(AVAudioFrameCount)frames toBuffer:(AVAudioPCMBuffer *)buffer error:(NSError **)error;
@end
NS_ASSUME_NONNULL_END
