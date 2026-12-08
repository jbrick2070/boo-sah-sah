#import <AVFoundation/AVFoundation.h>

NS_ASSUME_NONNULL_BEGIN
// One instance is owned and started/stopped by a single control thread. Control
// setters are safe while rendering; renderedFrame is the source-render head,
// not an estimate of what the hardware has already played.
@interface FilmAudio : NSObject
@property (nonatomic, readonly) uint64_t renderedFrame;
@property (nonatomic, readonly) uint64_t callbackCount;
@property (nonatomic, readonly) uint64_t renderErrors;
// The documented maximum downstream pipeline latency, not a measured acoustic delay.
@property (nonatomic, readonly) NSTimeInterval reportedOutputPresentationLatency;
// A route/configuration change invalidates the timing map until stop/start.
@property (nonatomic, readonly) BOOL presentationTimingInvalid;
@property (atomic, getter=isPaused) BOOL paused;
@property (atomic, getter=isMuted) BOOL muted;
@property (atomic) BOOL midnightEdition;
// Mixer output gain; set on the control thread. Defaults to 1.
@property (nonatomic) float outputVolume;
- (nullable instancetype)initOffline:(BOOL)offline error:(NSError **)error;
- (BOOL)start:(NSError **)error;
- (void)stop;
- (void)seekToFrame:(uint64_t)frame;
// Conservative host-time estimate, or NO if unavailable/stale. No claim of
// sample-accurate speaker presentation; do not call from the audio callback.
- (BOOL)estimatePresentedFrame:(uint64_t *)frame;
// For test/offline rendering only; do not invoke while using device output.
- (AVAudioEngineManualRenderingStatus)renderOffline:(AVAudioFrameCount)frames toBuffer:(AVAudioPCMBuffer *)buffer error:(NSError **)error;
@end
NS_ASSUME_NONNULL_END
