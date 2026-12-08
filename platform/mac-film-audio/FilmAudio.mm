#import "FilmAudio.h"
#include "boo/audio.hpp"
#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <limits>

namespace {
constexpr uint64_t kDuration = 360ull * 48000ull;
constexpr uint32_t kChunk = 512;
constexpr uint64_t kNoSeek = std::numeric_limits<uint64_t>::max();
static_assert(std::atomic<uint64_t>::is_always_lock_free && std::atomic<bool>::is_always_lock_free);
struct AudioState {
    boo::AudioSynthesizer48k synth;
    std::array<float, kChunk * 2> scratch{};
    std::atomic<uint64_t> seek{kNoSeek}, head{0}, callbacks{0}, errors{0};
    std::atomic<bool> paused{false}, muted{false}, midnight{false};
    bool lastPaused = false;
    AudioState() { synth.setDurationSamples(kDuration); }

    OSStatus render(AudioBufferList* output, AVAudioFrameCount frameCount) noexcept {
        if (!output || output->mNumberBuffers != 2 || !output->mBuffers[0].mData || !output->mBuffers[1].mData ||
            output->mBuffers[0].mDataByteSize < frameCount * sizeof(float) ||
            output->mBuffers[1].mDataByteSize < frameCount * sizeof(float)) {
            errors.fetch_add(1, std::memory_order_relaxed);
            if (output) for (UInt32 i = 0; i < output->mNumberBuffers; ++i)
                if (output->mBuffers[i].mData) memset(output->mBuffers[i].mData, 0, output->mBuffers[i].mDataByteSize);
            return kAudio_ParamError;
        }
        callbacks.fetch_add(1, std::memory_order_relaxed);
        uint64_t position = head.load(std::memory_order_relaxed);
        uint64_t target = seek.exchange(kNoSeek, std::memory_order_acq_rel);
        if (target != kNoSeek) { position = target; synth.seekTo(position); }
        bool isPaused = paused.load(std::memory_order_relaxed);
        bool isMuted = muted.load(std::memory_order_relaxed);
        synth.setEdition(midnight.load(std::memory_order_relaxed) ? boo::Edition::Midnight : boo::Edition::Family);
        // The synth advances briefly during its pause fade. Align it back to the
        // held transport when playback resumes, using its existing seek crossfade.
        if (lastPaused && !isPaused && target == kNoSeek) synth.seekTo(position);
        lastPaused = isPaused;
        auto *left = static_cast<float*>(output->mBuffers[0].mData);
        auto *right = static_cast<float*>(output->mBuffers[1].mData);
        for (uint32_t offset = 0; offset < frameCount;) {
            uint32_t count = std::min<uint32_t>(kChunk, frameCount - offset);
            if (!isPaused) count = static_cast<uint32_t>(std::min<uint64_t>(count, kDuration - position));
            synth.renderFrames(scratch.data(), count, isPaused, isMuted, 1.0f);
            for (uint32_t i = 0; i < count; ++i) { left[offset + i] = scratch[2*i]; right[offset + i] = scratch[2*i + 1]; }
            offset += count;
            if (!isPaused) {
                position += count;
                if (position == kDuration) { position = 0; synth.seekTo(0); }
            }
        }
        head.store(position, std::memory_order_release);
        return noErr;
    }
};
}

@implementation FilmAudio {
    AVAudioEngine* _engine;
    AVAudioSourceNode* _source;
    AudioState* _state;
    BOOL _offline;
}
- (instancetype)initOffline:(BOOL)offline error:(NSError **)error {
    self = [super init];
    if (!self) return nil;
    _state = new AudioState;
    _offline = offline;
    _engine = [[AVAudioEngine alloc] init];
    AVAudioFormat* format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:2];
    AudioState* state = _state;
    _source = [[AVAudioSourceNode alloc] initWithFormat:format renderBlock:^OSStatus(BOOL* silence, const AudioTimeStamp*, AVAudioFrameCount count, AudioBufferList* output) {
        *silence = NO;
        return state->render(output, count);
    }];
    [_engine attachNode:_source];
    if (@available(macOS 27.0, *)) {
        if (![_engine connect:_source to:_engine.mainMixerNode format:format error:error]) return nil;
    } else {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        [_engine connect:_source to:_engine.mainMixerNode format:format];
#pragma clang diagnostic pop
    }
    if (offline && ![_engine enableManualRenderingMode:AVAudioEngineManualRenderingModeOffline format:format maximumFrameCount:512 error:error]) return nil;
    return self;
}
- (void)dealloc { [_engine stop]; delete _state; }
- (BOOL)start:(NSError **)error { [_engine prepare]; return [_engine startAndReturnError:error]; }
- (void)stop { [_engine stop]; }
- (void)seekToFrame:(uint64_t)frame { _state->seek.store(frame % kDuration, std::memory_order_release); }
- (uint64_t)renderedFrame { return _state->head.load(std::memory_order_acquire); }
- (uint64_t)callbackCount { return _state->callbacks.load(std::memory_order_relaxed); }
- (uint64_t)renderErrors { return _state->errors.load(std::memory_order_relaxed); }
- (BOOL)isPaused { return _state->paused.load(std::memory_order_relaxed); }
- (void)setPaused:(BOOL)value { _state->paused.store(value, std::memory_order_relaxed); }
- (BOOL)isMuted { return _state->muted.load(std::memory_order_relaxed); }
- (void)setMuted:(BOOL)value { _state->muted.store(value, std::memory_order_relaxed); }
- (BOOL)midnightEdition { return _state->midnight.load(std::memory_order_relaxed); }
- (void)setMidnightEdition:(BOOL)value { _state->midnight.store(value, std::memory_order_relaxed); }
- (float)outputVolume { return _engine.mainMixerNode.outputVolume; }
- (void)setOutputVolume:(float)value { _engine.mainMixerNode.outputVolume = std::isfinite(value) ? std::clamp(value, 0.0f, 1.0f) : 0.0f; }
- (AVAudioEngineManualRenderingStatus)renderOffline:(AVAudioFrameCount)frames toBuffer:(AVAudioPCMBuffer *)buffer error:(NSError **)error {
    if (!_offline) return AVAudioEngineManualRenderingStatusError;
    return [_engine renderOffline:frames toBuffer:buffer error:error];
}
@end
