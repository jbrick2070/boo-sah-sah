#import "SoundtrackPlayer.h"
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>

static void require(bool condition, const char* message) { if (!condition) { std::fprintf(stderr, "FAIL: %s\n", message); std::exit(1); } }
static NSURL* rootURL(const char* path) { return [NSURL fileURLWithPath:[NSString stringWithUTF8String:path] isDirectory:YES]; }
static void offline(NSURL* root) {
    NSError* error = nil;
    NSURL* missing = [root URLByAppendingPathComponent:@"__missing_soundtrack_test__" isDirectory:YES];
    SoundtrackPlayer* absent = [[SoundtrackPlayer alloc] initWithAssetRoot:missing offline:YES error:&error];
    require(absent == nil && error != nil, "missing soundtrack assets did not return an error");
    error = nil;
    SoundtrackPlayer* player = [[SoundtrackPlayer alloc] initWithAssetRoot:root offline:YES error:&error];
    require(player != nil, error ? error.localizedDescription.UTF8String : "soundtrack init");
    require(player.selectedSlot == 1 && [SoundtrackPlayer titleForSlot:4] != nil && [SoundtrackPlayer titleForSlot:5] == nil, "default soundtrack slot or titles");
    require([player start:&error], error ? error.localizedDescription.UTF8String : "offline start");
    AVAudioFormat* fmt = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:2];
    AVAudioPCMBuffer* rendered = [[AVAudioPCMBuffer alloc] initWithPCMFormat:fmt frameCapacity:4096];
    NSArray<NSString*>* names = @[@"01_neon_orchid.flac", @"02_acid_lotus.flac", @"03_velvet_cipher.flac", @"04_glass_dragon.flac"];
    float maxError = 0;
    for (NSUInteger slot = 1; slot <= 4; ++slot) {
        require([player durationFramesForSlot:slot] > 48000ull * 60, "track duration too short");
        NSURL* url = [[root URLByAppendingPathComponent:@"audio" isDirectory:YES] URLByAppendingPathComponent:names[slot-1]];
        AVAudioFile* file = [[AVAudioFile alloc] initForReading:url error:&error];
        require(file != nil, "reference FLAC open");
        AVAudioPCMBuffer* direct = [[AVAudioPCMBuffer alloc] initWithPCMFormat:file.processingFormat frameCapacity:4096];
        require([player selectSlot:slot error:&error], error ? error.localizedDescription.UTF8String : "track selection");
        for (uint64_t frame : {uint64_t(0), uint64_t(30 * 48000)}) {
            if (frame) require([player seekTrackToFrame:frame error:&error], error ? error.localizedDescription.UTF8String : "track seek");
            require([player renderOffline:4096 toBuffer:rendered error:&error] == AVAudioEngineManualRenderingStatusSuccess && rendered.frameLength == 4096,
                    error ? error.localizedDescription.UTF8String : "offline decode/render");
            file.framePosition = static_cast<AVAudioFramePosition>(frame);
            require([file readIntoBuffer:direct frameCount:4096 error:&error] && direct.frameLength == 4096, "reference FLAC read");
            double energy = 0;
            for (int c = 0; c < 2; ++c) for (int i = 0; i < 4096; ++i) {
                float actual = rendered.floatChannelData[c][i], expected = direct.floatChannelData[c][i];
                require(std::isfinite(actual), "nonfinite soundtrack sample");
                maxError = std::max(maxError, std::fabs(actual - expected)); energy += actual * actual;
            }
            require(energy > 1e-10, "decoded soundtrack block was silent");
        }
    }
    require(maxError < 1e-5f, "AVAudioPlayerNode samples differ from direct FLAC decode");
    require([player selectSlot:4 error:&error] && [player cycleForward:&error] && player.selectedSlot == 0, "forward cycle 4 to synth");
    require([player cycleForward:&error] && player.selectedSlot == 1, "forward cycle synth to 1");
    require([player cycleBackward:&error] && player.selectedSlot == 0 && [player cycleBackward:&error] && player.selectedSlot == 4, "backward cycle");
    NSUInteger before = player.selectedSlot;
    require(![player selectSlot:5 error:&error] && player.selectedSlot == before, "invalid slot changed playback");
    require(![player seekTrackToFrame:[player durationFramesForSlot:before] error:&error] && player.selectedSlot == before, "invalid seek changed playback");
    [player stop];
    std::printf("Soundtrack offline: PASS; four original FLACs, start and 30s decode vs direct AVAudioFile, max difference %.9g; slot cycle and invalid inputs passed\n", maxError);
}
static void live(NSURL* root) {
    NSError* error = nil;
    SoundtrackPlayer* player = [[SoundtrackPlayer alloc] initWithAssetRoot:root offline:NO error:&error];
    require(player != nil, error ? error.localizedDescription.UTF8String : "live soundtrack init");
    player.outputVolume = 0;
    require([player start:&error] && [player selectSlot:1 error:&error], error ? error.localizedDescription.UTF8String : "live soundtrack start");
    [NSThread sleepForTimeInterval:.3];
    uint64_t first = player.trackFrame;
    require(first > 0, "live soundtrack did not advance");
    require([player setPaused:YES error:&error], "pause failed");
    [NSThread sleepForTimeInterval:.15];
    uint64_t held = player.trackFrame;
    [NSThread sleepForTimeInterval:.15];
    require(player.trackFrame == held, "soundtrack pause did not hold");
    require([player seekTrackToFrame:120ull * 48000 error:&error] && player.trackFrame == 120ull * 48000, "paused soundtrack seek failed");
    [NSThread sleepForTimeInterval:.1];
    require(player.trackFrame == 120ull * 48000, "paused seek did not hold");
    require([player setPaused:NO error:&error], "resume failed");
    for (NSUInteger slot = 1; slot <= 4; ++slot) {
        require([player selectSlot:slot error:&error], "select album track");
        uint64_t nearEnd = [player durationFramesForSlot:slot] - 24000;
        require([player seekTrackToFrame:nearEnd error:&error], error ? error.localizedDescription.UTF8String : "live seek");
        for (int i = 0; i < 40 && player.selectedSlot == slot; ++i) [NSThread sleepForTimeInterval:.1];
        require(player.selectedSlot == slot % 4 + 1 && player.automaticAdvanceCount == slot, "album auto-advance failed");
    }
    // A stale end callback from a superseded selection must not override the new one.
    require([player selectSlot:1 error:&error] && [player seekTrackToFrame:[player durationFramesForSlot:1] - 12000 error:&error], "prepare stale callback test");
    require([player selectSlot:4 error:&error], "manual switch after seek");
    [NSThread sleepForTimeInterval:.7];
    require(player.selectedSlot == 4 && player.automaticAdvanceCount == 4 && !player.lastPlaybackError, "stale completion changed selection");
    std::printf("Soundtrack live: PASS; device mixer muted; playback advanced, pause held, near-end seeks, 1->2->3->4->1 automatic transitions and stale-callback suppression passed\n");
    [player stop];
}
int main(int argc, char** argv) {
    @autoreleasepool {
        if (argc != 3) { std::fprintf(stderr, "Usage: verify_soundtrack --offline|--live <asset-root>\n"); return 2; }
        if (!std::strcmp(argv[1], "--offline")) offline(rootURL(argv[2]));
        else if (!std::strcmp(argv[1], "--live")) live(rootURL(argv[2]));
        else return 2;
    }
    return 0;
}
