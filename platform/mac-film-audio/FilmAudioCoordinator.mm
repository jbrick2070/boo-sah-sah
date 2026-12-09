#import "FilmAudioCoordinator.h"
#import "ManualSoundtrack.h"
#include <algorithm>
#include "PresentationGate.hpp"

namespace { constexpr uint64_t kFilmFrames=360ull*48000; }
@implementation FilmAudioCoordinator {
    ManualSoundtrack* _audio;
    NSUInteger _desiredSlot;
    uint64_t _expectedCommand;
    BOOL _pending, _offline, _presentedEnded;
    PresentationGate _gate;
}
- (instancetype)initWithAssetRoot:(NSURL*)root offline:(BOOL)offline error:(NSError**)error {
    if(!(self=[super init])) return nil;
    _audio=[[ManualSoundtrack alloc] initWithAssetRoot:root offline:offline error:error];
    if(!_audio) return nil;
    _desiredSlot=1;_offline=offline;_audio.looping=NO;return self;
}
- (void)refreshSelection {
    if(_pending && (_audio.appliedCommandSequence>=_expectedCommand || _audio.failedCommandSequence>=_expectedCommand)) _pending=NO;
    if(!_pending) _desiredSlot=_audio.activeSlot;
}
- (BOOL)start:(NSError**)error { _gate.reset();_presentedEnded=NO;return [_audio start:error]; }
- (void)stop { [_audio stop]; }
- (NSUInteger)selectedSlot { [self refreshSelection]; return _desiredSlot; }
- (NSUInteger)activeSlot { return _audio.activeSlot; }
- (uint64_t)filmFrame { return _audio.renderedFilmFrame; }
- (BOOL)filmEnded { return _offline ? _audio.filmEnded : _presentedEnded; }
- (BOOL)isLooping { return _audio.isLooping; }
- (void)setLooping:(BOOL)value { _audio.looping=value; }
- (uint64_t)trackFrame { return _audio.activeFrame; }
- (uint64_t)underrunFrames { return _audio.underrunFrames; }
- (uint64_t)decoderFailures { return _audio.decoderFailures; }
- (BOOL)presentationTimingInvalid { return _audio.presentationTimingInvalid; }
- (NSTimeInterval)reportedOutputPresentationLatency { return _audio.reportedOutputPresentationLatency; }
- (BOOL)isPaused { return _audio.isPaused; }
- (void)setPaused:(BOOL)value { _audio.paused=value; }
- (BOOL)isMuted { return _audio.isMuted; }
- (void)setMuted:(BOOL)value { _audio.muted=value; }
- (float)outputVolume { return _audio.outputVolume; }
- (void)setOutputVolume:(float)value { _audio.outputVolume=value; }
- (BOOL)selectSlot:(NSUInteger)slot {
    if(slot>4) return NO;
    [self refreshSelection]; _desiredSlot=slot; _pending=YES;
    if(slot==0) [_audio selectSynthAtFilmHead];
    else if(![_audio selectSlot:slot filmFrame:0]) return NO;
    _expectedCommand=_audio.latestCommandSequence;
    return YES;
}
- (NSUInteger)cycleForward { NSUInteger next=(self.selectedSlot+1)%5; [self selectSlot:next]; return next; }
- (NSUInteger)cycleBackward { NSUInteger next=(self.selectedSlot+4)%5; [self selectSlot:next]; return next; }
- (void)seekFilmToFrame:(uint64_t)frame { [self requestFilmSeekToFrame:frame]; }
- (uint64_t)requestFilmSeekToFrame:(uint64_t)frame {
    frame=std::min(frame,kFilmFrames); NSUInteger slot=self.selectedSlot;
    [_audio seekFilmToFrame:frame rephaseSynth:slot==0];
    if(slot==0) { _pending=YES; _expectedCommand=_audio.latestCommandSequence; }
    const uint64_t sequence=_audio.latestCommandSequence;_gate.awaitTimeline(sequence);_presentedEnded=NO;
    return sequence;
}
- (BOOL)seekTrackToFrame:(uint64_t)frame { return [_audio seekTrackToFrame:frame]; }
- (BOOL)estimatePresentedTime:(FilmPresentedTime*)snapshot {
    if(!snapshot)return NO;FilmPresentedTime result{};
    if(![_audio estimatePresentedTime:&result])return NO;
    if(!_gate.accept(result))return NO;
    _presentedEnded=result.ended;*snapshot=result;return YES;
}
- (BOOL)estimatePresentedFilmFrame:(uint64_t*)frame {uint64_t sequence=0;return [self estimatePresentedFilmFrame:frame timelineSequence:&sequence];}
- (BOOL)estimatePresentedFilmFrame:(uint64_t*)frame timelineSequence:(uint64_t*)sequence {
    if(!frame||!sequence)return NO;FilmPresentedTime result{};if(![self estimatePresentedTime:&result])return NO;
    *frame=result.filmFrame;*sequence=result.timelineSequence;return YES;
}
- (BOOL)copyBandSnapshot:(FilmAudioBandSnapshot*)snapshot { return [_audio copyBandSnapshot:snapshot]; }
- (AVAudioEngineManualRenderingStatus)renderOffline:(AVAudioFrameCount)n toBuffer:(AVAudioPCMBuffer*)buffer error:(NSError**)error { return [_audio renderOffline:n toBuffer:buffer error:error]; }
#ifdef BOO_AUDIO_VERIFY
- (uint64_t)testingLoopCount { return [(id)_audio testingLoopCount]; }
- (void)simulateConfigurationChangeForTest { [(id)_audio simulateConfigurationChangeForTest]; }
#endif
@end
