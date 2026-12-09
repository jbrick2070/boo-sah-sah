#import <AVFoundation/AVFoundation.h>
#import "FilmAudioBands.h"
#import "FilmPresentedTime.h"

NS_ASSUME_NONNULL_BEGIN
// Experimental isolated manual-switch mixer. Not connected to the film player.
// Calls are made on one control thread; the source callback never decodes files.
@interface ManualSoundtrack : NSObject
@property(nonatomic, readonly) NSUInteger activeSlot;
@property(nonatomic, readonly) uint64_t activeFrame;
@property(nonatomic, readonly) uint64_t switchCount;
@property(nonatomic, readonly) uint64_t underrunFrames;
@property(nonatomic, readonly) uint64_t decoderFailures;
@property(nonatomic, readonly) uint64_t lastSwitchOldFrame;
@property(nonatomic, readonly) uint64_t lastSwitchNewFrame;
@property(nonatomic, readonly) uint64_t latestCommandSequence;
@property(nonatomic, readonly) uint64_t appliedCommandSequence;
@property(nonatomic, readonly) uint64_t failedCommandSequence;
@property(nonatomic, readonly) uint64_t renderedFilmFrame;
@property(nonatomic, readonly) BOOL filmEnded;
@property(nonatomic, getter=isLooping) BOOL looping;
@property(nonatomic, readonly) BOOL presentationTimingInvalid;
@property(nonatomic, readonly) NSTimeInterval reportedOutputPresentationLatency;
@property(nonatomic, getter=isPaused) BOOL paused;
@property(nonatomic, getter=isMuted) BOOL muted;
// Prepared for an eventual coherent player-wide edition selection; Family is
// the default. The renderer and captions must use the same edition snapshot.
@property(nonatomic) BOOL midnightEdition;
// Low bit is Midnight; upper bits are a monotonically increasing generation.
@property(nonatomic, readonly) uint64_t editionToken;
// Callback has applied this target to the synths, not necessarily presented it.
@property(nonatomic, readonly) uint64_t appliedEditionToken;
@property(nonatomic) float outputVolume;
- (nullable instancetype)initWithAssetRoot:(NSURL*)root offline:(BOOL)offline error:(NSError**)error;
- (BOOL)start:(NSError**)error;
- (void)stop;
// Slot 0 is the 360-second procedural synth, slots 1–4 are the original FLACs.
// Track starts at zero; synth starts at the supplied 48 kHz film frame.
- (BOOL)selectSlot:(NSUInteger)slot filmFrame:(uint64_t)filmFrame;
// A worker has validated the file and its 48 kHz output length. Publication
// and selection happen on the control thread; the callback never opens files.
- (BOOL)installExternalURL:(NSURL*)url outputFrames:(uint32_t)frames;
- (void)selectSynthAtFilmHead;
// Seek the current track only; film-timeline seeks must not reset soundtrack tracks.
- (BOOL)seekTrackToFrame:(uint64_t)frame;
- (void)seekFilmToFrame:(uint64_t)frame;
- (void)seekFilmToFrame:(uint64_t)frame rephaseSynth:(BOOL)rephase;
- (BOOL)estimatePresentedTime:(FilmPresentedTime*)snapshot;
- (BOOL)estimatePresentedFilmFrame:(uint64_t*)frame;
- (BOOL)estimatePresentedFilmFrame:(uint64_t*)frame timelineSequence:(uint64_t*)sequence;
// Latest completed source block; returns NO during startup, underruns or stop.
- (BOOL)copyBandSnapshot:(FilmAudioBandSnapshot*)snapshot;
- (AVAudioEngineManualRenderingStatus)renderOffline:(AVAudioFrameCount)frames toBuffer:(AVAudioPCMBuffer*)buffer error:(NSError**)error;
@end
NS_ASSUME_NONNULL_END
