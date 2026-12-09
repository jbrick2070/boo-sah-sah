#import <AVFoundation/AVFoundation.h>
#import "../mac-film-audio/FilmAudioCoordinator.h"
#include "FilmDirectorAdapter.hpp"
#include "boo/audio.hpp"
#include <array>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <limits>
#include <thread>

static void require(bool value,const char* message) { if(!value) { std::fprintf(stderr,"ADAPTER FAIL: %s\n",message); std::exit(1); } }
template<class F> static bool waitFor(F pred) {
    auto deadline=std::chrono::steady_clock::now()+std::chrono::seconds(10);
    while(std::chrono::steady_clock::now()<deadline) { if(pred()) return true; std::this_thread::sleep_for(std::chrono::milliseconds(10)); }
    return pred();
}
int main(int argc,char** argv) { @autoreleasepool {
    require(argc==4,"model, cue sheet and asset root required");
    const std::array<int64_t,8> edges{0,45,100,150,195,245,275,360};
    boo::mac::FilmDirectorAdapter adapter(argv[2],argv[1]);
    boo::mac::FilmDirectorAdapter::Input input{};
    input.dtSeconds=1.0/60;
    require(waitFor([&]{return adapter.telemetry().status!=boo::mac::Director::Status::Loading;}),"model load timed out");
    require(adapter.telemetry().status==boo::mac::Director::Status::Ready,"model load failed");
    for(size_t i=0;i<7;++i) {
        input.presentedSample=edges[i]*48000;
        input.seeking=true;
        const auto mood=adapter.evaluate(input);
        const auto& frame=adapter.lastFrame();
        require(frame.actIndex==i && frame.samplePosition==input.presentedSample && frame.actProgress==0.f,"authored act boundary");
        require(frame.seeking && mood.isScriptedFallback,"seek did not invalidate previous inference before output");
        require(frame.sampleRate==48000 && frame.edition==boo::Edition::Family,"film sample rate or edition");
        const auto expected=boo::computeAnalyticalAudioBands(input.presentedSample,48000,360LL*48000,boo::Edition::Family).rms;
        require(std::abs(frame.audioEnvelope-expected)<1e-6f && adapter.audioSource()==boo::mac::FilmDirectorAdapter::AudioSource::AnalyticalFallback,"original analytical RMS fallback");
        input.presentedSample=(edges[i+1]*48000)-1; input.seeking=false;
        adapter.evaluate(input);
        require(adapter.lastFrame().actIndex==i && adapter.lastFrame().actProgress>.999f,"end of act or progress");
    }
    input.presentedSample=245LL*48000; input.seeking=true; input.liveRms=.72f;
    adapter.evaluate(input);
    require(adapter.audioSource()==boo::mac::FilmDirectorAdapter::AudioSource::LiveRms && std::abs(adapter.lastFrame().audioEnvelope-.72f)<1e-6f,"valid live RMS selection");
    require(!adapter.lastCue().allowDirectorModulation,"source no-modulation cue at 245 seconds");
    input.seeking=false;
    require(waitFor([&]{return adapter.telemetry().hasCurrentSample;}),"no worker inference completed");
    auto protectedMood=adapter.evaluate(input);
    require(!protectedMood.isScriptedFallback && std::abs(protectedMood.bloomStrength-.4f)<1e-5f &&
            std::abs(protectedMood.irisAngle-.5f)<1e-5f && std::abs(protectedMood.lightTension-.35f)<1e-5f &&
            std::abs(protectedMood.spectralShift-.2f)<1e-5f && protectedMood.cutAccent==0,
            "neural output did not honor source cue restriction");
    input.liveRms=std::numeric_limits<float>::quiet_NaN();
    adapter.evaluate(input);
    require(adapter.audioSource()==boo::mac::FilmDirectorAdapter::AudioSource::AnalyticalFallback && std::isfinite(adapter.lastFrame().audioEnvelope),"invalid RMS did not fall back");
    input.liveRms.reset(); input.edition=boo::Edition::Midnight; adapter.evaluate(input);
    const auto midnight=boo::computeAnalyticalAudioBands(input.presentedSample,48000,360LL*48000,boo::Edition::Midnight).rms;
    require(adapter.lastFrame().edition==boo::Edition::Midnight && std::abs(adapter.lastFrame().audioEnvelope-midnight)<1e-6f,"selected edition did not reach director and analytical fallback");
    input.edition.reset();
    input.liveRms.reset(); input.presentedSample=359LL*48000; input.seeking=true; adapter.evaluate(input);
    input.presentedSample=0; input.seeking=false; adapter.evaluate(input);
    require(adapter.lastFrame().seeking && adapter.lastFrame().actIndex==0,"loop did not invalidate timeline");
    adapter.reset();
    input.presentedSample=100; input.dtSeconds=std::numeric_limits<double>::quiet_NaN();
    require(adapter.evaluate(input).isScriptedFallback && adapter.lastFrame().dtSeconds==0,"reset or invalid delta");
    input.presentedSample=-1; adapter.evaluate(input);
    require(adapter.lastFrame().samplePosition==0,"negative sample not clamped");
    input.presentedSample=360LL*48000; adapter.evaluate(input);
    require(adapter.lastFrame().samplePosition==360LL*48000-1,"end sample not clamped");
    input.presentedSample=105LL*48000; input.dtSeconds=1.0/60.0; input.seeking=true; adapter.evaluate(input);
    input.seeking=false;
    const auto before=adapter.telemetry().completed;
    const auto deadline=std::chrono::steady_clock::now()+std::chrono::milliseconds(1100);
    while(std::chrono::steady_clock::now()<deadline) {
        input.presentedSample+=800;
        adapter.evaluate(input);
        std::this_thread::sleep_for(std::chrono::milliseconds(16));
    }
    const auto count=adapter.telemetry().completed-before;
    require(count>=1 && count<=6,"worker cadence did not remain bounded at 5 Hz under frame updates");

    // Offline rendering advances the real coordinator without touching the
    // machine's audio output. Its rendered head stands in for presentation
    // only in this lifecycle test; offline mode has no presentation clock.
    NSError* error=nil;
    auto* audio=[[FilmAudioCoordinator alloc] initWithAssetRoot:[NSURL fileURLWithPath:@(argv[3])] offline:YES error:&error];
    require(audio && [audio start:&error],"offline coordinator start");
    auto* fmt=[[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:2];
    auto* buffer=[[AVAudioPCMBuffer alloc] initWithPCMFormat:fmt frameCapacity:512];
    auto render=[&] { require([audio renderOffline:512 toBuffer:buffer error:&error]==AVAudioEngineManualRenderingStatusSuccess,"offline coordinator render"); [NSThread sleepForTimeInterval:.003]; };
    for(int i=0;i<100 && audio.filmFrame<4096;++i) render();
    require(audio.filmFrame>=4096,"offline audio did not advance");
    input.presentedSample=audio.filmFrame; input.dtSeconds=512.0/48000; input.seeking=false; adapter.evaluate(input);
    uint64_t oldTrack=audio.trackFrame;
    [audio seekFilmToFrame:150LL*48000]; render();
    require(audio.filmFrame==150LL*48000+512 && audio.trackFrame==oldTrack+512,"film seek changed song timeline");
    input.presentedSample=audio.filmFrame; input.seeking=true; adapter.evaluate(input);
    require(adapter.lastFrame().actIndex==3 && adapter.lastFrame().seeking,"coordinator seek did not select new cue");
    audio.paused=YES; render(); input.paused=true; input.seeking=false; input.presentedSample=audio.filmFrame; adapter.evaluate(input);
    require(adapter.lastFrame().paused && adapter.lastFrame().samplePosition==int64_t(audio.filmFrame),"coordinator paused timeline not passed through");
    uint64_t presented=0;
    require(![audio estimatePresentedFilmFrame:&presented],"offline coordinator should not claim presentation timing");
    [audio stop];
    std::puts("PASS: original cue boundaries, analytical/live RMS selection, cue guard, seek/reset/loop, and offline coordinator timeline");
    std::puts("Offline rendered audio head used as test input; live presented timing and Neural Engine execution not established.");
}}
