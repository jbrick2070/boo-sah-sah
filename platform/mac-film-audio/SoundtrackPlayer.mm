#import "SoundtrackPlayer.h"
#import "SoundtrackTransition.h"
#include "SoundtrackCrossfade.hpp"
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <limits>

namespace {
NSError* soundtrackError(NSString* message) {
    return [NSError errorWithDomain:@"BooFilmSoundtrack" code:1 userInfo:@{NSLocalizedDescriptionKey: message}];
}
}

@implementation SoundtrackPlayer {
    AVAudioEngine* _engine;
    AVAudioPlayerNode* _player;
    NSArray<AVAudioFile*>* _files;
    NSArray<AVAudioFile*>* _transitionReaders;
    NSArray<AVAudioPCMBuffer*>* _headsFromZero;
    NSArray<AVAudioPCMBuffer*>* _headsAfterOverlap;
    NSArray<AVAudioPCMBuffer*>* _tails;
    NSArray<AVAudioPCMBuffer*>* _albumOverlaps;
    dispatch_queue_t _completionQueue;
    BOOL _offline, _paused, _started;
    NSUInteger _slot, _autoAdvances;
    uint64_t _startFrame, _generation, _timelineBase, _queuedFrames;
    NSError* _lastPlaybackError;
}
+ (NSString*)titleForSlot:(NSUInteger)slot {
    NSArray<NSString*>* titles = @[@"Procedural Synth", @"1. Neon Orchid - Taiwanese Spy Jazz", @"2. Acid Lotus - Taiwanese Detroit Techno", @"3. Velvet Cipher - Cinematic Taiwanese Synth-Funk", @"4. Glass Dragon - Progressive Demoscene Electronica"];
    return slot < titles.count ? titles[slot] : nil;
}
- (BOOL)playNode:(NSError**)error {
    if (@available(macOS 27.0, *)) return [_player playAndReturnError:error];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    [_player play];
#pragma clang diagnostic pop
    return YES;
}
- (instancetype)initWithAssetRoot:(NSURL*)root offline:(BOOL)offline error:(NSError**)error {
    self = [super init];
    if (!self) return nil;
    NSArray<NSString*>* names = @[@"01_neon_orchid.flac", @"02_acid_lotus.flac", @"03_velvet_cipher.flac", @"04_glass_dragon.flac"];
    NSMutableArray<AVAudioFile*>* files = [NSMutableArray arrayWithCapacity:names.count];
    for (NSString* name in names) {
        NSURL* path = [[root URLByAppendingPathComponent:@"audio" isDirectory:YES] URLByAppendingPathComponent:name];
        AVAudioFile* file = [[AVAudioFile alloc] initForReading:path error:error];
        if (!file) return nil;
        if (file.processingFormat.sampleRate != 48000 || file.processingFormat.channelCount != 2 ||
            file.processingFormat.commonFormat != AVAudioPCMFormatFloat32 || file.processingFormat.isInterleaved ||
            file.length <= 0 || file.length > UINT32_MAX) {
            if (error) *error = soundtrackError([NSString stringWithFormat:@"Unsupported soundtrack format or duration: %@", name]);
            return nil;
        }
        [files addObject:file];
    }
    _files = [files copy];
    NSMutableArray<AVAudioFile*>* readers = [NSMutableArray arrayWithCapacity:4];
    NSMutableArray<AVAudioPCMBuffer*> *heads0=[NSMutableArray arrayWithCapacity:4], *heads768=[NSMutableArray arrayWithCapacity:4],
        *tails=[NSMutableArray arrayWithCapacity:4], *overlaps=[NSMutableArray arrayWithCapacity:4];
    for (NSUInteger i=0;i<4;++i) {
        AVAudioFile* reader=[[AVAudioFile alloc] initForReading:_files[i].url error:error];
        AVAudioPCMBuffer* head0=BooPrepareSeamRange(_files[i].url,0,2400,error);
        AVAudioPCMBuffer* head768=BooPrepareSeamRange(_files[i].url,768,1632,error);
        AVAudioPCMBuffer* tail=BooPrepareSeamRange(_files[i].url,_files[i].length-2400,1200,error);
        AVAudioPCMBuffer* overlap=BooPrepareAlbumTransition(_files[i].url,_files[(i+1)%4].url,error);
        if (!reader || !head0 || !head768 || !tail || !overlap) return nil;
        [readers addObject:reader]; [heads0 addObject:head0]; [heads768 addObject:head768]; [tails addObject:tail]; [overlaps addObject:overlap];
    }
    _transitionReaders=[readers copy]; _headsFromZero=[heads0 copy]; _headsAfterOverlap=[heads768 copy];
    _tails=[tails copy]; _albumOverlaps=[overlaps copy];
    _offline = offline;
    _engine = [[AVAudioEngine alloc] init];
    _player = [[AVAudioPlayerNode alloc] init];
    _completionQueue = dispatch_queue_create("org.boosahsah.soundtrack.completion", DISPATCH_QUEUE_SERIAL);
    [_engine attachNode:_player];
    AVAudioFormat* format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:2];
    if (@available(macOS 27.0, *)) {
        if (![_engine connect:_player to:_engine.mainMixerNode format:format error:error]) return nil;
    } else {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        [_engine connect:_player to:_engine.mainMixerNode format:format];
#pragma clang diagnostic pop
    }
    if (offline && ![_engine enableManualRenderingMode:AVAudioEngineManualRenderingModeOffline format:format maximumFrameCount:4096 error:error]) return nil;
    // Match the Windows film's initial album slot; no file samples are read here.
    if (![self scheduleSlot:1 frame:0 error:error]) return nil;
    return self;
}
- (void)dealloc { [_player stop]; [_engine stop]; }
- (BOOL)start:(NSError**)error {
    @synchronized(self) {
        [_engine prepare];
        if (![_engine startAndReturnError:error]) return NO;
        _started = YES;
        if (_slot != 0 && !_paused && ![self playNode:error]) { _started = NO; [_engine stop]; return NO; }
        return YES;
    }
}
- (void)stop {
    @synchronized(self) { ++_generation; _started = NO; [_player stop]; [_engine stop]; _slot = 0; _startFrame = 0; }
}
- (NSUInteger)selectedSlot { @synchronized(self) { return _slot; } }
- (NSUInteger)automaticAdvanceCount { @synchronized(self) { return _autoAdvances; } }
- (NSError*)lastPlaybackError { @synchronized(self) { return _lastPlaybackError; } }
- (BOOL)paused { @synchronized(self) { return _paused; } }
- (float)outputVolume { return _engine.mainMixerNode.outputVolume; }
- (void)setOutputVolume:(float)value { _engine.mainMixerNode.outputVolume = std::isfinite(value) ? std::clamp(value, 0.f, 1.f) : 0.f; }
- (uint64_t)durationFramesForSlot:(NSUInteger)slot { return slot >= 1 && slot <= _files.count ? static_cast<uint64_t>(_files[slot-1].length) : 0; }
- (uint64_t)trackFrame {
    @synchronized(self) {
        if (_slot == 0) return 0;
        AVAudioTime* nodeTime = _player.lastRenderTime;
        AVAudioTime* playerTime = nodeTime ? [_player playerTimeForNodeTime:nodeTime] : nil;
        if (!playerTime || !playerTime.isSampleTimeValid || playerTime.sampleTime < 0) return _startFrame;
        const uint64_t timeline = static_cast<uint64_t>(playerTime.sampleTime);
        return std::min<uint64_t>(_startFrame + (timeline > _timelineBase ? timeline - _timelineBase : 0), [self durationFramesForSlot:_slot]);
    }
}
- (BOOL)enqueueSlot:(NSUInteger)slot frame:(uint64_t)frame generation:(uint64_t)generation error:(NSError**)error {
    AVAudioFile* file = _files[slot - 1];
    const uint64_t length = static_cast<uint64_t>(file.length);
    const uint64_t cutoff = length - 1200;
    uint64_t pos = frame;
    // Original seam envelope is needed only in the first and final 50 ms.
    if (pos < 2400 && pos < cutoff) {
        uint32_t count = static_cast<uint32_t>(std::min<uint64_t>(2400,cutoff)-pos);
        AVAudioPCMBuffer* head = pos==0 && count==2400 ? _headsFromZero[slot-1] :
            (pos==768 && count==1632 ? _headsAfterOverlap[slot-1] : BooPrepareSeamRange(file.url,pos,count,error));
        if (!head) return NO;
        [_player scheduleBuffer:head atTime:nil options:0 completionHandler:nil];
        pos += count; _queuedFrames += count;
    }
    if (pos < length-2400 && pos < cutoff) {
        uint32_t count = static_cast<uint32_t>(std::min<uint64_t>(length-2400,cutoff)-pos);
        [_player scheduleSegment:file startingFrame:static_cast<AVAudioFramePosition>(pos) frameCount:count atTime:nil completionHandler:nil];
        pos += count; _queuedFrames += count;
    }
    if (pos < cutoff) {
        uint32_t count = static_cast<uint32_t>(cutoff-pos);
        AVAudioPCMBuffer* tail = pos==length-2400 && count==1200 ? _tails[slot-1] : BooPrepareSeamRange(file.url,pos,count,error);
        if (!tail) return NO;
        [_player scheduleBuffer:tail atTime:nil options:0 completionHandler:nil];
        pos += count; _queuedFrames += count;
    }
    NSUInteger next = slot % _files.count + 1;
    AVAudioPCMBuffer* overlap = pos==cutoff ? _albumOverlaps[slot-1] : BooPrepareTrackTransitionWithFiles(_transitionReaders[slot-1],pos,_transitionReaders[next-1],error);
    if (!overlap) return NO;
    uint64_t nextBase = _queuedFrames;
    _queuedFrames += macsoundtrack::kCrossfadeSamples;
    __weak SoundtrackPlayer* weakSelf = self;
    dispatch_queue_t queue = _completionQueue;
    [_player scheduleBuffer:overlap atTime:nil options:0 completionCallbackType:AVAudioPlayerNodeCompletionDataRendered completionHandler:^(AVAudioPlayerNodeCompletionCallbackType) {
        dispatch_async(queue, ^{
            SoundtrackPlayer* player = weakSelf;
            if (!player) return;
            @synchronized(player) {
                if (player->_generation != generation || !player->_started) return;
                player->_slot = next; player->_startFrame = 0; player->_timelineBase = nextBase;
                ++player->_autoAdvances;
                NSError* advanceError = nil;
                const NSUInteger following = next % player->_files.count + 1;
                if (![player enqueueSlot:following frame:macsoundtrack::kCrossfadeSamples generation:generation error:&advanceError])
                    player->_lastPlaybackError = advanceError ?: soundtrackError(@"Automatic soundtrack queue failed");
            }
        });
    }];
    return YES;
}
- (BOOL)scheduleSlot:(NSUInteger)slot frame:(uint64_t)frame error:(NSError**)error {
    if (slot > _files.count || (slot && frame >= [self durationFramesForSlot:slot])) {
        if (error) *error = soundtrackError(@"Invalid soundtrack slot or frame"); return NO;
    }
    ++_generation;
    uint64_t generation = _generation;
    [_player stop];
    _slot = slot; _startFrame = slot ? frame : 0; _timelineBase = 0; _queuedFrames = 0;
    if (!slot) return YES;
    if (![self enqueueSlot:slot frame:frame generation:generation error:error] ||
        ![self enqueueSlot:slot % _files.count + 1 frame:macsoundtrack::kCrossfadeSamples generation:generation error:error]) {
        ++_generation; [_player stop]; _slot = 0; _startFrame = 0; _timelineBase = 0; _queuedFrames = 0;
        return NO;
    }
    if (_started && !_paused && ![self playNode:error]) return NO;
    _lastPlaybackError = nil;
    return YES;
}
- (BOOL)selectSlot:(NSUInteger)slot error:(NSError**)error { @synchronized(self) { return [self scheduleSlot:slot frame:0 error:error]; } }
- (BOOL)seekTrackToFrame:(uint64_t)frame error:(NSError**)error {
    @synchronized(self) {
        if (!_slot) { if (error) *error = soundtrackError(@"Procedural slot has no soundtrack file to seek"); return NO; }
        return [self scheduleSlot:_slot frame:frame error:error];
    }
}
- (BOOL)cycleForward:(NSError**)error { @synchronized(self) { return [self scheduleSlot:(_slot == 4 ? 0 : _slot + 1) frame:0 error:error]; } }
- (BOOL)cycleBackward:(NSError**)error { @synchronized(self) { return [self scheduleSlot:(_slot == 0 ? 4 : _slot - 1) frame:0 error:error]; } }
- (BOOL)setPaused:(BOOL)paused error:(NSError**)error {
    @synchronized(self) {
        if (_paused == paused) return YES;
        _paused = paused;
        if (_started && _slot) {
            if (paused) [_player pause];
            else if (![self playNode:error]) { _paused = YES; return NO; }
        }
        return YES;
    }
}
- (AVAudioEngineManualRenderingStatus)renderOffline:(AVAudioFrameCount)frames toBuffer:(AVAudioPCMBuffer*)buffer error:(NSError**)error {
    if (!_offline) return AVAudioEngineManualRenderingStatusError;
    return [_engine renderOffline:frames toBuffer:buffer error:error];
}
#ifdef BOO_AUDIO_VERIFY
- (void)installVerificationTap:(AVAudioNodeTapBlock)block {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    [_player installTapOnBus:0 bufferSize:512 format:nil block:block];
#pragma clang diagnostic pop
}
- (void)removeVerificationTap { [_player removeTapOnBus:0]; }
#endif
@end
