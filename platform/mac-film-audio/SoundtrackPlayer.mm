#import "SoundtrackPlayer.h"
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
    dispatch_queue_t _completionQueue;
    BOOL _offline, _paused, _started;
    NSUInteger _slot, _autoAdvances;
    uint64_t _startFrame, _generation;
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
        return std::min<uint64_t>(_startFrame + static_cast<uint64_t>(playerTime.sampleTime), [self durationFramesForSlot:_slot]);
    }
}
- (BOOL)scheduleSlot:(NSUInteger)slot frame:(uint64_t)frame error:(NSError**)error {
    if (slot > _files.count || (slot && frame >= [self durationFramesForSlot:slot])) {
        if (error) *error = soundtrackError(@"Invalid soundtrack slot or frame"); return NO;
    }
    ++_generation;
    uint64_t generation = _generation;
    [_player stop];
    _slot = slot; _startFrame = slot ? frame : 0;
    if (!slot) return YES;
    AVAudioFile* file = _files[slot - 1];
    AVAudioFrameCount count = static_cast<AVAudioFrameCount>(file.length - static_cast<AVAudioFramePosition>(frame));
    __weak SoundtrackPlayer* weakSelf = self;
    dispatch_queue_t queue = _completionQueue;
    [_player scheduleSegment:file startingFrame:static_cast<AVAudioFramePosition>(frame) frameCount:count atTime:nil
     completionCallbackType:AVAudioPlayerNodeCompletionDataPlayedBack completionHandler:^(AVAudioPlayerNodeCompletionCallbackType) {
        dispatch_async(queue, ^{
            SoundtrackPlayer* player = weakSelf;
            if (!player) return;
            @synchronized(player) {
                if (player->_generation != generation || !player->_started || player->_slot != slot) return;
                NSError* advanceError = nil;
                NSUInteger next = slot % player->_files.count + 1;
                if ([player scheduleSlot:next frame:0 error:&advanceError]) ++player->_autoAdvances;
                else player->_lastPlaybackError = advanceError ?: soundtrackError(@"Automatic soundtrack advance failed");
            }
        });
    }];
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
@end
