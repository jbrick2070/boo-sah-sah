#import "FilmAudioCoordinator.h"
#import "ManualSoundtrack.h"
#import "../mac-film-custom-audio/StreamDecoder.h"
#include <algorithm>
#include "PresentationGate.hpp"

namespace { constexpr uint64_t kFilmFrames=360ull*48000; }
@implementation FilmAudioCoordinator {
    ManualSoundtrack* _audio;
    NSUInteger _desiredSlot;
    uint64_t _expectedCommand;
    BOOL _pending, _offline, _presentedEnded;
    PresentationGate _gate;
    uint64_t _loadGeneration;
    NSString *_customTrackName, *_pendingCustomName, *_customImportError;
    uint64_t _customCommand;
}
- (instancetype)initWithAssetRoot:(NSURL*)root offline:(BOOL)offline error:(NSError**)error {
    if(!(self=[super init])) return nil;
    _audio=[[ManualSoundtrack alloc] initWithAssetRoot:root offline:offline error:error];
    if(!_audio) return nil;
    _desiredSlot=1;_offline=offline;_audio.looping=NO;return self;
}
- (void)refreshSelection {
    if(_customCommand) {
        uint64_t applied=_audio.appliedCommandSequence,failed=_audio.failedCommandSequence;
        if(applied==_customCommand) {_customTrackName=_pendingCustomName;_pendingCustomName=nil;_customCommand=0;_customImportError=nil;}
        else if(applied>_customCommand || failed>=_customCommand) {
            if(failed>=_customCommand)_customImportError=@"Custom soundtrack could not be decoded; the previous track is retained.";
            _pendingCustomName=nil;_customCommand=0;
        }
    }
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
- (NSString*)customTrackName { [self refreshSelection];return _customTrackName; }
- (NSString*)customImportError { [self refreshSelection];return _customImportError; }
- (BOOL)presentationTimingInvalid { return _audio.presentationTimingInvalid; }
- (NSTimeInterval)reportedOutputPresentationLatency { return _audio.reportedOutputPresentationLatency; }
- (BOOL)isPaused { return _audio.isPaused; }
- (void)setPaused:(BOOL)value { _audio.paused=value; }
- (BOOL)isMuted { return _audio.isMuted; }
- (void)setMuted:(BOOL)value { _audio.muted=value; }
- (BOOL)midnightEdition { return _audio.midnightEdition; }
- (void)setMidnightEdition:(BOOL)value { _audio.midnightEdition=value; }
- (uint64_t)editionToken { return _audio.editionToken; }
- (uint64_t)appliedEditionToken { return _audio.appliedEditionToken; }
- (float)outputVolume { return _audio.outputVolume; }
- (void)setOutputVolume:(float)value { _audio.outputVolume=value; }
- (BOOL)selectSlot:(NSUInteger)slot {
    if(slot>5) return NO;
    ++_loadGeneration;
    [self refreshSelection];
    if(slot==0) [_audio selectSynthAtFilmHead];
    else if(![_audio selectSlot:slot filmFrame:0]) return NO;
    _desiredSlot=slot; _pending=YES;
    _expectedCommand=_audio.latestCommandSequence;
    return YES;
}
- (NSUInteger)cycleForward { NSUInteger next=(self.selectedSlot+1)%5; [self selectSlot:next]; return next; }
- (NSUInteger)cycleBackward { NSUInteger current=self.selectedSlot;NSUInteger next=current==5?1:(current+4)%5; [self selectSlot:next]; return next; }
- (void)loadExternalURL:(NSURL*)url completion:(void (^)(NSError * _Nullable))completion {
    const uint64_t generation=++_loadGeneration;
    __weak FilmAudioCoordinator *weakSelf=self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        NSError *error=nil;FilmStreamDecoder *decoder=[[FilmStreamDecoder alloc] initWithURL:url error:&error];
        AVAudioFramePosition length=decoder.outputLength;
        if(decoder && (length<6000 || length>=0x10000000ll))error=[NSError errorWithDomain:@"BooCustomAudio" code:5 userInfo:@{NSLocalizedDescriptionKey:@"Custom soundtrack duration is unsupported."}];
        if(decoder && !error) {
            AVAudioPCMBuffer *probe=[[AVAudioPCMBuffer alloc] initWithPCMFormat:decoder.outputFormat frameCapacity:512];
            if(!probe || [decoder readIntoBuffer:probe error:&error]<=0) {
                if(!error)error=[NSError errorWithDomain:@"BooCustomAudio" code:6 userInfo:@{NSLocalizedDescriptionKey:@"Custom soundtrack contains no readable audio."}];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            FilmAudioCoordinator *self=weakSelf;
            if(!self)return;
            if(generation!=self->_loadGeneration) {completion([NSError errorWithDomain:@"BooCustomAudio" code:7 userInfo:@{NSLocalizedDescriptionKey:@"A newer import replaced this request."}]);return;}
            if(error || !decoder) {self->_customImportError=error.localizedDescription ?: @"Custom soundtrack could not be opened.";completion(error ?: [NSError errorWithDomain:@"BooCustomAudio" code:8 userInfo:@{NSLocalizedDescriptionKey:self->_customImportError}]);return;}
            [self refreshSelection];
            if(![self->_audio installExternalURL:url outputFrames:uint32_t(length)]) {NSError *e=[NSError errorWithDomain:@"BooCustomAudio" code:9 userInfo:@{NSLocalizedDescriptionKey:@"Custom soundtrack could not be queued."}];self->_customImportError=e.localizedDescription;completion(e);return;}
            self->_desiredSlot=5;self->_pending=YES;self->_expectedCommand=self->_audio.latestCommandSequence;
            self->_customCommand=self->_expectedCommand;self->_pendingCustomName=url.lastPathComponent;self->_customImportError=nil;completion(nil);
        });
    });
}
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
