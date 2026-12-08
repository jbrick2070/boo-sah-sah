#import "SoundtrackPlayer.h"
#import "SoundtrackTransition.h"
#include "SoundtrackCrossfade.hpp"
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <vector>

@interface SoundtrackPlayer (Verification)
- (void)installVerificationTap:(AVAudioNodeTapBlock)block;
- (void)removeVerificationTap;
@end

struct CapturedSamples {
    static constexpr size_t capacity=48000;
    float left[capacity]{}, right[capacity]{};
    std::atomic<size_t> count{0};
};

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
        for (uint64_t frame : {uint64_t(0), uint64_t(30 * 48000)}) {
            require([player setPaused:YES error:&error] && [player selectSlot:slot error:&error], "paused track selection");
            if (frame) require([player seekTrackToFrame:frame error:&error], error ? error.localizedDescription.UTF8String : "track seek");
            require([player setPaused:NO error:&error], "resume for decode check");
            require([player renderOffline:4096 toBuffer:rendered error:&error] == AVAudioEngineManualRenderingStatusSuccess && rendered.frameLength == 4096,
                    error ? error.localizedDescription.UTF8String : "offline decode/render");
            file.framePosition = static_cast<AVAudioFramePosition>(frame);
            require([file readIntoBuffer:direct frameCount:4096 error:&error] && direct.frameLength == 4096, "reference FLAC read");
            double energy = 0;
            for (int c = 0; c < 2; ++c) for (int i = 0; i < 4096; ++i) {
                float actual = rendered.floatChannelData[c][i], expected = direct.floatChannelData[c][i] * macsoundtrack::seamGain(frame+i, [player durationFramesForSlot:slot]);
                require(std::isfinite(actual), "nonfinite soundtrack sample");
                maxError = std::max(maxError, std::fabs(actual - expected)); energy += actual * actual;
            }
            require(energy > 1e-10, "decoded soundtrack block was silent");
        }
    }
    require(maxError < 1e-5f, "AVAudioPlayerNode samples differ from direct FLAC decode");
    float boundaryError = 0;
    for (NSUInteger slot = 1; slot <= 4; ++slot) {
        NSURL* oldURL = [[root URLByAppendingPathComponent:@"audio" isDirectory:YES] URLByAppendingPathComponent:names[slot-1]];
        NSURL* nextURL = [[root URLByAppendingPathComponent:@"audio" isDirectory:YES] URLByAppendingPathComponent:names[slot%4]];
        AVAudioPCMBuffer* tail = BooPrepareSeamRange(oldURL, [player durationFramesForSlot:slot]-2400, 1200, &error);
        AVAudioPCMBuffer* overlap = BooPrepareAlbumTransition(oldURL, nextURL, &error);
        AVAudioPCMBuffer* head = BooPrepareSeamRange(nextURL, 768, 1632, &error);
        require(tail && overlap && head, "prepare expected album boundary");
        require([player setPaused:YES error:&error] && [player selectSlot:slot error:&error] && [player seekTrackToFrame:[player durationFramesForSlot:slot]-2400 error:&error] && [player setPaused:NO error:&error], "schedule album boundary");
        require([player renderOffline:3600 toBuffer:rendered error:&error] == AVAudioEngineManualRenderingStatusSuccess && rendered.frameLength == 3600, "render player album boundary");
        for (int c=0;c<2;++c) {
            for (int i=0;i<1200;++i) boundaryError=std::max(boundaryError,std::fabs(rendered.floatChannelData[c][i]-tail.floatChannelData[c][i]));
            for (int i=0;i<768;++i) boundaryError=std::max(boundaryError,std::fabs(rendered.floatChannelData[c][1200+i]-overlap.floatChannelData[c][i]));
            for (int i=0;i<1632;++i) boundaryError=std::max(boundaryError,std::fabs(rendered.floatChannelData[c][1968+i]-head.floatChannelData[c][i]));
        }
        uint64_t wrappedStart = [player durationFramesForSlot:slot]-100;
        AVAudioPCMBuffer* wrapped = BooPrepareTrackTransition(oldURL,wrappedStart,nextURL,&error);
        require(wrapped && [player setPaused:YES error:&error] && [player selectSlot:slot error:&error] && [player seekTrackToFrame:wrappedStart error:&error] && [player setPaused:NO error:&error], "prepare end-wrapped transition");
        require([player renderOffline:768 toBuffer:rendered error:&error] == AVAudioEngineManualRenderingStatusSuccess, "render end-wrapped transition");
        for (int c=0;c<2;++c) for (int i=0;i<768;++i)
            boundaryError=std::max(boundaryError,std::fabs(rendered.floatChannelData[c][i]-wrapped.floatChannelData[c][i]));
    }
    require(boundaryError < 1e-6f, "runtime queued album boundary sample mismatch");
    require([player selectSlot:4 error:&error] && [player cycleForward:&error] && player.selectedSlot == 0, "forward cycle 4 to synth");
    require([player cycleForward:&error] && player.selectedSlot == 1, "forward cycle synth to 1");
    require([player cycleBackward:&error] && player.selectedSlot == 0 && [player cycleBackward:&error] && player.selectedSlot == 4, "backward cycle");
    NSUInteger before = player.selectedSlot;
    require(![player selectSlot:5 error:&error] && player.selectedSlot == before, "invalid slot changed playback");
    require(![player seekTrackToFrame:[player durationFramesForSlot:before] error:&error] && player.selectedSlot == before, "invalid seek changed playback");
    [player stop];
    std::printf("Soundtrack offline: PASS; four FLAC starts/seeks error %.9g; all four queued album boundaries error %.9g; slot cycle and invalid inputs passed\n", maxError, boundaryError);
}
static void live(NSURL* root) {
    NSError* error = nil;
    // Capture the actual standalone player's prequeued automatic boundary
    // before the muted output mixer, then compare every rendered sample.
    {
        NSURL* oldURL = [[root URLByAppendingPathComponent:@"audio" isDirectory:YES] URLByAppendingPathComponent:@"01_neon_orchid.flac"];
        NSURL* nextURL = [[root URLByAppendingPathComponent:@"audio" isDirectory:YES] URLByAppendingPathComponent:@"02_acid_lotus.flac"];
        AVAudioFile* oldFile = [[AVAudioFile alloc] initForReading:oldURL error:&error];
        AVAudioFile* nextFile = [[AVAudioFile alloc] initForReading:nextURL error:&error];
        require(oldFile && nextFile, "open live boundary files");
        AVAudioPCMBuffer* tail = BooPrepareSeamRange(oldURL,oldFile.length-2400,1200,&error);
        AVAudioPCMBuffer* overlap = BooPrepareAlbumTransition(oldURL,nextURL,&error);
        AVAudioPCMBuffer* head = BooPrepareSeamRange(nextURL,768,1632,&error);
        AVAudioPCMBuffer* next = [[AVAudioPCMBuffer alloc] initWithPCMFormat:nextFile.processingFormat frameCapacity:256];
        nextFile.framePosition=2400;
        require(tail && overlap && head && [nextFile readIntoBuffer:next frameCount:256 error:&error], "prepare live boundary reference");
        constexpr int sequenceLength=3856;
        std::vector<float> left(sequenceLength),right(sequenceLength);
        for (int c=0;c<2;++c) {
            auto& ref=c?right:left;
            for(int i=0;i<1200;++i) ref[i]=tail.floatChannelData[c][i];
            for(int i=0;i<768;++i) ref[1200+i]=overlap.floatChannelData[c][i];
            for(int i=0;i<1632;++i) ref[1968+i]=head.floatChannelData[c][i];
            for(int i=0;i<256;++i) ref[3600+i]=next.floatChannelData[c][i];
        }
        SoundtrackPlayer* measured = [[SoundtrackPlayer alloc] initWithAssetRoot:root offline:NO error:&error];
        require(measured != nil, "create measured player");
        measured.outputVolume=0;
        auto capture=std::make_unique<CapturedSamples>();
        CapturedSamples* state=capture.get();
        [measured installVerificationTap:^(AVAudioPCMBuffer* buffer, AVAudioTime*) {
            size_t start=state->count.load(std::memory_order_relaxed);
            size_t n=std::min<size_t>(buffer.frameLength,CapturedSamples::capacity-start);
            if(n && buffer.floatChannelData) {
                std::copy_n(buffer.floatChannelData[0],n,state->left+start);
                std::copy_n(buffer.floatChannelData[1],n,state->right+start);
                state->count.store(start+n,std::memory_order_release);
            }
        }];
        require([measured seekTrackToFrame:[measured durationFramesForSlot:1]-2400 error:&error] && [measured start:&error], "start measured boundary");
        [NSThread sleepForTimeInterval:.6];
        [measured stop]; [measured removeVerificationTap];
        size_t n=state->count.load(std::memory_order_acquire);
        double best=1e9;
        for(size_t pos=0;pos+sequenceLength<=n;++pos) {
            bool possible=true;
            for(int k: {256,800,1300,1800,2200,2800,3400,3800}) if(std::fabs(state->left[pos+k]-left[k])>1e-5f) { possible=false; break; }
            if(!possible) continue;
            double diff=0;
            for(int i=0;i<sequenceLength;++i) {
                diff=std::max(diff,double(std::fabs(state->left[pos+i]-left[i])));
                diff=std::max(diff,double(std::fabs(state->right[pos+i]-right[i])));
            }
            best=std::min(best,diff);
        }
        require(best<1e-5,"live player boundary was not contiguous or sample-accurate");
        std::printf("Soundtrack live boundary: PASS; %d contiguous samples through actual player tap, max error %.9g\n",sequenceLength,best);
    }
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
