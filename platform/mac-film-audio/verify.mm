#import "FilmAudio.h"
#include "boo/audio.hpp"
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>

@interface FilmAudio (Verification)
- (void)simulateConfigurationChangeForTest;
@end

static void require(bool value, const char* message) {
    if (!value) { std::fprintf(stderr, "FAIL: %s\n", message); std::exit(1); }
}
static void offline() {
    NSError* error = nil;
    FilmAudio* audio = [[FilmAudio alloc] initOffline:YES error:&error];
    require(audio != nil, error ? error.localizedDescription.UTF8String : "offline initialization");
    require([audio start:&error], error ? error.localizedDescription.UTF8String : "start offline engine");
    AVAudioFormat* format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:2];
    AVAudioPCMBuffer* output = [[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:512];
    auto render = [&] {
        NSError* renderError = nil;
        auto status = [audio renderOffline:512 toBuffer:output error:&renderError];
        require(status == AVAudioEngineManualRenderingStatusSuccess && output.frameLength == 512,
                renderError ? renderError.localizedDescription.UTF8String : "offline render status");
        for (int channel = 0; channel < 2; ++channel) for (int i = 0; i < 512; ++i)
            require(std::isfinite(output.floatChannelData[channel][i]), "nonfinite sample");
    };
    render();
    boo::AudioSynthesizer48k reference;
    reference.setDurationSamples(360ll * 48000);
    float expected[1024]{};
    reference.renderFrames(expected, 512, false, false, 1.0f);
    float maxError = 0;
    for (int i = 0; i < 512; ++i) for (int c = 0; c < 2; ++c)
        maxError = std::max(maxError, std::fabs(output.floatChannelData[c][i] - expected[i*2+c]));
    require(maxError < 1e-5f, "offline AVAudioEngine output differs from original synthesizer");
    require(audio.renderedFrame == 512, "initial transport advance");
    audio.paused = YES;
    render(); render(); render();
    require(audio.renderedFrame == 512, "pause did not hold transport");
    float peak = 0;
    for (int c = 0; c < 2; ++c) for (int i = 0; i < 512; ++i) peak = std::max(peak, std::fabs(output.floatChannelData[c][i]));
    require(peak < 1e-6f, "pause fade did not reach silence");
    audio.paused = NO;
    render();
    require(audio.renderedFrame == 1024, "resume did not advance held transport");
    const int seconds[] = {0, 45, 100, 150, 195, 245, 275, 359};
    for (int sec : seconds) {
        [audio seekToFrame:static_cast<uint64_t>(sec) * 48000];
        render();
        require(audio.renderedFrame == static_cast<uint64_t>(sec) * 48000 + 512, "seek did not apply at callback boundary");
    }
    [audio seekToFrame:360ull * 48000 - 256];
    render();
    require(audio.renderedFrame == 256, "360-second wrap did not preserve excess frames");
    audio.muted = YES;
    render(); render(); render();
    peak = 0;
    for (int c = 0; c < 2; ++c) for (int i = 0; i < 512; ++i) peak = std::max(peak, std::fabs(output.floatChannelData[c][i]));
    require(peak < 1e-6f, "mute fade did not reach silence");
    require(audio.renderedFrame == 1792, "muted playback failed to advance");
    require(audio.renderErrors == 0, "audio callback format error");
    auto callbacks = audio.callbackCount;
    [audio stop];
    for (int edition = 0; edition < 2; ++edition) for (int sec : seconds) {
        NSError* sampleError = nil;
        FilmAudio* sample = [[FilmAudio alloc] initOffline:YES error:&sampleError];
        require(sample != nil && [sample start:&sampleError], sampleError ? sampleError.localizedDescription.UTF8String : "sample engine startup");
        sample.midnightEdition = edition != 0;
        [sample seekToFrame:static_cast<uint64_t>(sec) * 48000];
        auto status = [sample renderOffline:512 toBuffer:output error:&sampleError];
        require(status == AVAudioEngineManualRenderingStatusSuccess, "sample engine render");
        boo::AudioSynthesizer48k direct;
        direct.setDurationSamples(360ll * 48000);
        direct.setEdition(edition ? boo::Edition::Midnight : boo::Edition::Family);
        direct.seekTo(static_cast<uint64_t>(sec) * 48000);
        direct.renderFrames(expected, 512, false, false, 1.0f);
        float energy = 0;
        for (int i = 0; i < 512; ++i) for (int c = 0; c < 2; ++c) {
            float actual = output.floatChannelData[c][i];
            require(std::isfinite(actual), "nonfinite act sample");
            maxError = std::max(maxError, std::fabs(actual - expected[i*2+c]));
            energy += actual * actual;
        }
        require(energy > 1e-12f, "act sample unexpectedly silent");
        [sample stop];
    }
    require(maxError < 1e-5f, "act samples differ from original synthesizer");
    std::printf("AVAudioEngine offline: PASS; original-synth max difference %.9g across 8 positions in both editions; pause/resume, wrap, mute passed; callbacks %llu\n", maxError, callbacks);
}
static void live() {
    NSError* error = nil;
    FilmAudio* audio = [[FilmAudio alloc] initOffline:NO error:&error];
    require(audio != nil, error ? error.localizedDescription.UTF8String : "hardware initialization");
    audio.outputVolume = 0; // Verify the device callback without audible output.
    require([audio start:&error], error ? error.localizedDescription.UTF8String : "start hardware engine");
    [NSThread sleepForTimeInterval:.4];
    require(audio.callbackCount > 0 && audio.renderedFrame > 0, "hardware output did not request source audio");
    auto estimate = [&] {
        uint64_t position = 0;
        for (int i = 0; i < 30; ++i) {
            if ([audio estimatePresentedFrame:&position]) return position;
            [NSThread sleepForTimeInterval:.01];
        }
        require(false, "presentation estimate unavailable");
        return uint64_t(0);
    };
    uint64_t beforePause = estimate();
    require(beforePause < audio.renderedFrame, "initial presentation estimate is not behind render head");
    uint64_t observedLead = audio.renderedFrame - beforePause;
    require(observedLead < 48000, "initial presentation estimate exceeds one-second lead bound");
    audio.paused = YES;
    [NSThread sleepForTimeInterval:.1];
    uint64_t held = audio.renderedFrame;
    [NSThread sleepForTimeInterval:.1];
    require(audio.renderedFrame == held, "hardware pause did not hold source head");
    require(estimate() == held, "presentation estimate did not settle at paused head");
    [audio seekToFrame:150ull * 48000];
    [NSThread sleepForTimeInterval:.1];
    require(audio.renderedFrame == 150ull * 48000, "hardware paused seek failed");
    require(estimate() == 150ull * 48000, "presentation estimate did not follow paused seek");
    audio.paused = NO;
    [NSThread sleepForTimeInterval:.2];
    require(audio.renderedFrame > 150ull * 48000, "hardware resume after seek failed");
    uint64_t afterResume = estimate();
    require(afterResume >= 150ull * 48000 && afterResume < audio.renderedFrame, "presentation estimate did not follow resume");
    require(audio.renderErrors == 0, "hardware callback format error");
    [audio simulateConfigurationChangeForTest];
    uint64_t stalePosition = 0;
    require(audio.presentationTimingInvalid && ![audio estimatePresentedFrame:&stalePosition], "configuration change did not invalidate timing");
    [audio stop];
    require([audio start:&error], error ? error.localizedDescription.UTF8String : "restart after configuration change");
    [NSThread sleepForTimeInterval:.2];
    require(!audio.presentationTimingInvalid, "timing remained invalid after restart");
    require(estimate() >= 150ull * 48000, "timing did not recover after restart");
    std::printf("AVAudioEngine hardware output: PASS; mixer muted; %llu callbacks; reported downstream latency %.3f ms; initial estimated head lead %.3f ms; pause/seek/resume and simulated configuration invalidation/restart passed\n", audio.callbackCount, audio.reportedOutputPresentationLatency * 1000, double(observedLead) / 48);
    [audio stop];
    uint64_t stoppedPosition = 0;
    require(![audio estimatePresentedFrame:&stoppedPosition], "stopped engine exposed stale presentation estimate");
}
int main(int argc, char** argv) {
    @autoreleasepool {
        if (argc == 2 && std::strcmp(argv[1], "--offline") == 0) offline();
        else if (argc == 2 && std::strcmp(argv[1], "--live") == 0) live();
        else { std::fprintf(stderr, "Usage: verify [--offline|--live]\n"); return 2; }
    }
    return 0;
}
