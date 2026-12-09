#import "FilmLiveControls.h"
#import "../mac-film-audio/FilmAudioCoordinator.h"
#include "LiveControls.hpp"
#include "../mac-film-scene-constants/FilmSceneConstants.hpp"
#include "../mac-film-mesh/FilmCamera.hpp"
#include <mach/mach_time.h>
#include <chrono>
#include <cmath>
#include <iostream>
#include <stdexcept>
#include <thread>
using namespace boo;
using namespace boo::mac;
void check(bool b,const char* s){if(!b)throw std::runtime_error(s);}
bool same(const AudioReactiveState& a,const AudioReactiveState& b) {
    return a.low==b.low && a.mid==b.mid && a.high==b.high && a.beat==b.beat && a.level==b.level;
}
void moodMatch(const LiveControls::Output& o) {
    check(o.valid && o.frame.moodIrisAngle==o.mood.irisAngle && o.frame.moodIntensity==o.mood.lightTension &&
          o.frame.moodPaletteAccent==o.mood.spectralShift && o.frame.moodBloomStrength==o.mood.bloomStrength &&
          o.frame.moodCutAccent==o.mood.cutAccent,"five controller values not passed through");
}
int main(int argc,char** argv) { @autoreleasepool {
    check(argc==4,"model, cue and asset paths required");
    LiveControls adapter(argv[2],argv[1]); AudioReactiveFollower reference;
    LiveControls::Input i{};i.timingValid=true;i.frame=105*48000;i.timeline=4;i.nowTicks=10000000000ULL;i.nanosecondsPerTick=1;i.dt=1.0/60;
    FilmAudioBandSnapshot b{};b.rms=.4f;b.low=.5f;b.mid=.3f;b.high=.2f;b.filmFrameStart=i.frame;b.hostTime=i.nowTicks;b.frameCount=512;b.sequence=1;b.timelineSequence=i.timeline;i.bands=b;
    auto run=[&](bool hold,bool expectedLive) {
        auto o=adapter.update(i);moodMatch(o);check(o.liveBands==expectedLive,"snapshot source mismatch");
        auto s=reference.update(o.inputBands.low,o.inputBands.mid,o.inputBands.high,o.inputBands.rms,i.dt,i.reducedFlash,hold);
        check(same(s,o.frame.audioReactive),"follower differs from original AudioReactiveFollower");return o;
    };
    auto first=run(true,true);check(first.seeking,"initial frame should be seek guarded");
    for(int n=0;n<60;++n){i.frame+=800;i.bands->filmFrameStart=i.frame;run(false,true);}
    i.paused=true;auto paused=run(true,true);check(paused.frame.paused,"pause missing");
    i.paused=false;i.muted=true;run(true,true);i.muted=false;
    i.reducedFlash=true;auto reduced=run(false,true);check(reduced.frame.audioReactive.beat==0,"reduced flash beat not suppressed");i.reducedFlash=false;
    auto bad=*i.bands;bad.timelineSequence=3;i.bands=bad;run(false,false);
    bad.timelineSequence=4;bad.low=std::numeric_limits<float>::quiet_NaN();i.bands=bad;run(false,false);
    bad.low=.5f;bad.hostTime=i.nowTicks-1000000001ULL;i.bands=bad;run(false,false);
    bad.hostTime=i.nowTicks;bad.filmFrameStart=i.frame+24001;i.bands=bad;run(false,false);
    i.bands.reset();auto fallback=run(false,false);
    auto analytical=computeAnalyticalAudioBands(i.frame,48000,360LL*48000,Edition::Family);
    check(fallback.inputBands.rms==analytical.rms && fallback.inputBands.low==analytical.low,"analytical fallback mismatch");
    adapter.beginSeek(9);i.dt=.05;i.timeline=4;i.timingValid=true;auto waiting=adapter.update(i);
    reference.update(0,0,0,0,i.dt,false,true);check(!waiting.valid && same(reference.state(),adapter.reactiveState()),"waiting seek did not hold follower or reject timeline");
    i.timeline=9;i.frame=154*48000;i.bands.reset();auto landed=run(true,false);check(landed.seeking,"seek arrival not marked");
    i.frame+=800;run(false,false);i.frame-=6000;auto backward=run(true,false);check(backward.seeking,"backward seek was not detected");
    i.timingValid=false;auto invalid=adapter.update(i);reference.update(0,0,0,0,i.dt,false,true);
    check(!invalid.valid && same(reference.state(),adapter.reactiveState()),"timing loss did not hold follower");
    i.timingValid=true;auto resume=run(true,false);check(resume.seeking,"timing recovery not guarded");
    i.frame=359*48000;run(false,false);i.frame=0;auto loop=run(true,false);check(loop.seeking,"film loop was not detected");
    auto loopBands=b;loopBands.filmFrameStart=360LL*48000-256;loopBands.timelineSequence=i.timeline;loopBands.hostTime=i.nowTicks;
    i.bands=loopBands;auto wrapped=run(false,true);check(wrapped.inputBands.low==loopBands.low,"wrapped audio block was rejected");
    i.bands.reset();i.frame=154*48000;
    bool inference=false;LiveControls::Output inferenceOutput{};
    for(int n=0;n<120&&!inference;++n) { std::this_thread::sleep_for(std::chrono::milliseconds(30)); i.frame+=800; auto o=adapter.update(i);moodMatch(o);inference=o.neural;if(inference)inferenceOutput=o; }
    check(inference,"Core ML director sample did not complete");
    FilmSceneOptions sceneOptions{};sceneOptions.width=640;sceneOptions.height=360;FilmSceneResult scene{};std::string sceneError;
    const auto camera=macfilm::filmCamera(inferenceOutput.frame.samplePosition);
    check(buildFilmSceneConstants(inferenceOutput.frame,camera,sceneOptions,scene,sceneError),"Director output could not construct Scene constants");
    check(scene.constants.moodAccent==inferenceOutput.mood.spectralShift && scene.constants.moodBloom==inferenceOutput.mood.bloomStrength &&
          scene.constants.moodLight==inferenceOutput.mood.lightTension && scene.constants.moodCut==inferenceOutput.mood.cutAccent &&
          scene.constants.audioPacked==AudioReactiveFollower::pack(inferenceOutput.frame.audioReactive),"Scene constants do not match director and follower outputs");
    NSError* error=nil;FilmLiveControls* wrapper=[[FilmLiveControls alloc] initWithCuePath:@(argv[2]) modelPath:@(argv[1]) error:&error];
    check(wrapper!=nil,error.localizedDescription.UTF8String);
    b.hostTime=mach_absolute_time();b.filmFrameStart=105*48000;b.timelineSequence=4;
    auto c=[wrapper updateFrame:b.filmFrameStart timelineSequence:4 timingValid:YES dtSeconds:.016 paused:NO muted:NO reducedFlash:NO midnight:NO hasBands:YES bands:b];
    check(c.valid && c.liveBands && c.seeking && std::isfinite(c.irisAngle) && std::isfinite(c.cutAccent),"Objective-C bridge rejected fresh first frame");
    LiveControls fallbackCpp(argv[2],"/nonexistent-boo-model");
    FilmLiveControls* fallbackObjc=[[FilmLiveControls alloc] initWithCuePath:@(argv[2]) modelPath:@"/nonexistent-boo-model" error:&error];
    check(fallbackObjc!=nil,"Fallback wrapper init failed");
    mach_timebase_info_data_t base{};check(mach_timebase_info(&base)==KERN_SUCCESS && base.denom,"Timebase unavailable");
    LiveControls::Input bridgeInput{};bridgeInput.timingValid=true;bridgeInput.frame=b.filmFrameStart;bridgeInput.timeline=4;
    bridgeInput.nowTicks=mach_absolute_time();bridgeInput.nanosecondsPerTick=double(base.numer)/base.denom;bridgeInput.dt=.016;bridgeInput.bands=b;
    auto cppOutput=fallbackCpp.update(bridgeInput);
    auto objcOutput=[fallbackObjc updateFrame:b.filmFrameStart timelineSequence:4 timingValid:YES dtSeconds:.016 paused:NO muted:NO reducedFlash:NO midnight:NO hasBands:YES bands:b];
    check(objcOutput.valid && objcOutput.liveBands && cppOutput.liveBands && objcOutput.irisAngle==cppOutput.mood.irisAngle &&
          objcOutput.lightTension==cppOutput.mood.lightTension && objcOutput.spectralShift==cppOutput.mood.spectralShift &&
          objcOutput.bloom==cppOutput.mood.bloomStrength && objcOutput.cutAccent==cppOutput.mood.cutAccent &&
          objcOutput.packedAudio==AudioReactiveFollower::pack(cppOutput.frame.audioReactive),"Objective-C bridge changed output mapping");
    [wrapper beginSeek:8];c=[wrapper updateFrame:b.filmFrameStart timelineSequence:4 timingValid:YES dtSeconds:.016 paused:NO muted:NO reducedFlash:NO midnight:NO hasBands:YES bands:b];
    check(!c.valid,"Objective-C bridge accepted pre-seek timeline");
    // Manual rendering has no presentation clock. Exercise real source bands
    // with an explicitly synthetic presentation time and callback timestamp.
    auto audio=[[FilmAudioCoordinator alloc] initWithAssetRoot:[NSURL fileURLWithPath:@(argv[3])] offline:YES error:&error];
    check(audio && [audio start:&error],"Offline audio coordinator start failed");
    auto format=[[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:2];
    auto buffer=[[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:512];
    FilmAudioBandSnapshot real{};bool got=false;
    for(int n=0;n<100&&!got;++n) {
        check([audio renderOffline:512 toBuffer:buffer error:&error]==AVAudioEngineManualRenderingStatusSuccess,"Offline audio render failed");
        got=[audio copyBandSnapshot:&real];if(!got)[NSThread sleepForTimeInterval:.003];
    }
    check(got && real.sequence && real.frameCount==512,"Offline source snapshot unavailable");
    auto offline=[[FilmLiveControls alloc] initWithCuePath:@(argv[2]) modelPath:@(argv[1]) error:&error];check(offline!=nil,"Offline controls init failed");
    real.hostTime=mach_absolute_time();
    c=[offline updateFrame:real.filmFrameStart timelineSequence:real.timelineSequence timingValid:YES dtSeconds:.016 paused:NO muted:NO reducedFlash:NO midnight:NO hasBands:YES bands:real];
    check(c.valid && c.liveBands,"Real offline source bands not accepted with synthetic timing");
    const auto seekSequence=[audio requestFilmSeekToFrame:150ULL*48000];[offline beginSeek:seekSequence];
    c=[offline updateFrame:real.filmFrameStart timelineSequence:real.timelineSequence timingValid:YES dtSeconds:.016 paused:NO muted:NO reducedFlash:NO midnight:NO hasBands:YES bands:real];
    check(!c.valid,"Offline control accepted old timeline after seek");
    check([audio renderOffline:512 toBuffer:buffer error:&error]==AVAudioEngineManualRenderingStatusSuccess && [audio copyBandSnapshot:&real] && real.timelineSequence==seekSequence,"Offline seek snapshot missing");
    real.hostTime=mach_absolute_time();
    c=[offline updateFrame:real.filmFrameStart timelineSequence:real.timelineSequence timingValid:YES dtSeconds:.016 paused:NO muted:NO reducedFlash:NO midnight:NO hasBands:YES bands:real];
    check(c.valid && c.liveBands && c.seeking,"Offline seek arrival rejected");[audio stop];
    std::cout << "PASS: original follower lifecycle, live/fallback validation, pause/mute/seek/loop/timing guards, all five mood controls, Core ML completion, Objective-C bridge and offline source-band seek (synthetic timing)\n";
}}
