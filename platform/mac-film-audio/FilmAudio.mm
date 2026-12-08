#import "FilmAudio.h"
#import <CoreAudio/CoreAudio.h>
#include <mach/mach_time.h>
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
constexpr size_t kTimingSlots = 256;
struct TimingSlot {
    std::atomic<uint64_t> sequence{0}, host{0}, position{0}, frames{0}, paused{0}, epoch{0};
};
struct AudioState {
    boo::AudioSynthesizer48k synth;
    std::array<float, kChunk * 2> scratch{};
    std::atomic<uint64_t> seek{kNoSeek}, head{0}, callbacks{0}, errors{0};
    std::atomic<bool> paused{false}, muted{false}, midnight{false};
    std::atomic<bool> timingInvalid{true};
    std::atomic<uint64_t> epoch{1}, timingCount{0}, latencyTicks{0};
    std::array<TimingSlot, kTimingSlots> timing{};
    double ticksPerSecond = 0;
    bool lastPaused = false;
    AudioState() {
        synth.setDurationSamples(kDuration);
        mach_timebase_info_data_t base{};
        if (mach_timebase_info(&base) == KERN_SUCCESS && base.numer && base.denom)
            ticksPerSecond = 1.0e9 * base.denom / base.numer;
    }

    void publishTiming(uint64_t host, uint64_t position, uint64_t frames, bool paused) noexcept {
        if (!host || !frames || ticksPerSecond <= 0) return;
        const uint64_t index = timingCount.fetch_add(1, std::memory_order_relaxed);
        auto& slot = timing[index % kTimingSlots];
        const uint64_t version = index * 2 + 1;
        slot.sequence.store(version);
        slot.host.store(host); slot.position.store(position); slot.frames.store(frames);
        slot.paused.store(paused); slot.epoch.store(epoch.load());
        slot.sequence.store(version + 1);
    }

    bool estimate(uint64_t now, uint64_t& result) const noexcept {
        if (timingInvalid.load() || ticksPerSecond <= 0) return false;
        uint64_t latency = latencyTicks.load();
        if (now < latency) return false;
        uint64_t target = now - latency;
        uint64_t count = timingCount.load();
        uint64_t generation = epoch.load();
        for (uint64_t i = count; i > 0 && count - i < kTimingSlots; --i) {
            const auto& slot = timing[(i - 1) % kTimingSlots];
            uint64_t version = slot.sequence.load();
            if (version != (i - 1) * 2 + 2) continue;
            uint64_t host = slot.host.load(), position = slot.position.load(), frames = slot.frames.load();
            bool paused = slot.paused.load();
            uint64_t sampleEpoch = slot.epoch.load();
            if (slot.sequence.load() != version || sampleEpoch != generation || target < host) continue;
            double elapsedFrames = (target - host) * 48000.0 / ticksPerSecond;
            if (elapsedFrames >= 0 && elapsedFrames < frames) {
                result = paused ? position : (position + static_cast<uint64_t>(elapsedFrames)) % kDuration;
                return !timingInvalid.load() && epoch.load() == generation;
            }
        }
        return false;
    }

    OSStatus render(AudioBufferList* output, AVAudioFrameCount frameCount, const AudioTimeStamp* timestamp) noexcept {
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
            if (timestamp && (timestamp->mFlags & kAudioTimeStampHostTimeValid)) {
                const uint64_t offsetTicks = static_cast<uint64_t>(offset * ticksPerSecond / 48000.0);
                publishTiming(timestamp->mHostTime + offsetTicks, position, count, isPaused);
            }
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
    BOOL _routeTrackingAvailable;
    id _configurationObserver;
    AudioObjectPropertyListenerBlock _routeListener;
    dispatch_queue_t _routeQueue;
}
- (instancetype)initOffline:(BOOL)offline error:(NSError **)error {
    self = [super init];
    if (!self) return nil;
    _state = new AudioState;
    _offline = offline;
    _engine = [[AVAudioEngine alloc] init];
    AVAudioFormat* format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:2];
    AudioState* state = _state;
    _source = [[AVAudioSourceNode alloc] initWithFormat:format renderBlock:^OSStatus(BOOL* silence, const AudioTimeStamp* timestamp, AVAudioFrameCount count, AudioBufferList* output) {
        *silence = NO;
        return state->render(output, count, timestamp);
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
    if (!offline) {
        __weak FilmAudio* weakSelf = self;
        _configurationObserver = [[NSNotificationCenter defaultCenter] addObserverForName:AVAudioEngineConfigurationChangeNotification object:_engine queue:nil usingBlock:^(NSNotification*) {
            FilmAudio* player = weakSelf;
            if (player) { player->_state->epoch.fetch_add(1); player->_state->timingInvalid.store(true); }
        }];
        _routeQueue = dispatch_queue_create("org.boosahsah.film-audio.route", DISPATCH_QUEUE_SERIAL);
        _routeListener = ^(UInt32, const AudioObjectPropertyAddress*) {
            FilmAudio* player = weakSelf;
            if (player) { player->_state->epoch.fetch_add(1); player->_state->timingInvalid.store(true); }
        };
        AudioObjectPropertyAddress address{kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
        _routeTrackingAvailable = AudioObjectAddPropertyListenerBlock(kAudioObjectSystemObject, &address, _routeQueue, _routeListener) == noErr;
    }
    return self;
}
- (void)dealloc {
    if (_configurationObserver) [[NSNotificationCenter defaultCenter] removeObserver:_configurationObserver];
    if (_routeTrackingAvailable) {
        AudioObjectPropertyAddress address{kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
        AudioObjectRemovePropertyListenerBlock(kAudioObjectSystemObject, &address, _routeQueue, _routeListener);
    }
    [_engine stop]; delete _state;
}
- (BOOL)start:(NSError **)error {
    _state->timingInvalid.store(true);
    uint64_t generation = _state->epoch.fetch_add(1) + 1;
    [_engine prepare];
    if (![_engine startAndReturnError:error]) return NO;
    if (!_offline && _routeTrackingAvailable && _state->ticksPerSecond > 0) {
        double latency = _source.outputPresentationLatency;
        if (std::isfinite(latency) && latency >= 0 && latency < 10.0) {
            _state->latencyTicks.store(static_cast<uint64_t>(latency * _state->ticksPerSecond));
            // If a route event raced with startup, fail closed until the next start.
            if (_state->epoch.load() == generation) _state->timingInvalid.store(false);
            if (_state->epoch.load() != generation) _state->timingInvalid.store(true);
        }
    }
    return YES;
}
- (void)stop { _state->timingInvalid.store(true); _state->epoch.fetch_add(1); [_engine stop]; }
- (void)seekToFrame:(uint64_t)frame { _state->seek.store(frame % kDuration, std::memory_order_release); }
- (uint64_t)renderedFrame { return _state->head.load(std::memory_order_acquire); }
- (uint64_t)callbackCount { return _state->callbacks.load(std::memory_order_relaxed); }
- (uint64_t)renderErrors { return _state->errors.load(std::memory_order_relaxed); }
- (NSTimeInterval)reportedOutputPresentationLatency { return _state->ticksPerSecond > 0 ? _state->latencyTicks.load() / _state->ticksPerSecond : 0; }
- (BOOL)presentationTimingInvalid { return !_offline && _state->timingInvalid.load(); }
- (BOOL)estimatePresentedFrame:(uint64_t*)frame {
    if (!frame || _offline || !_engine.isRunning) return NO;
    uint64_t estimate = 0;
    if (!_state->estimate(mach_absolute_time(), estimate)) return NO;
    *frame = estimate;
    return YES;
}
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
#ifdef BOO_AUDIO_VERIFY
- (void)simulateConfigurationChangeForTest {
    [[NSNotificationCenter defaultCenter] postNotificationName:AVAudioEngineConfigurationChangeNotification object:_engine];
}
#endif
@end
