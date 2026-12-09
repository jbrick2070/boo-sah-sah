#import <Foundation/Foundation.h>
#import "FilmDirectorPilot.h"
#include <mach/mach_time.h>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <thread>

static void require(bool ok,const char* message) { if(!ok) { std::fprintf(stderr,"PILOT FAIL: %s\n",message); std::exit(1); } }
template<class F> bool waitFor(F f) {
    auto end=std::chrono::steady_clock::now()+std::chrono::seconds(10);
    while(std::chrono::steady_clock::now()<end) { if(f()) return true; std::this_thread::sleep_for(std::chrono::milliseconds(10)); }
    return f();
}
int main(int argc,char** argv) { @autoreleasepool {
    require(argc==3,"model and cue paths required");
    NSError* error=nil;
    FilmDirectorPilot* pilot=[[FilmDirectorPilot alloc] initWithCuePath:@(argv[2]) modelPath:@(argv[1]) error:&error];
    require(pilot!=nil,"pilot init");
    FilmAudioBandSnapshot b{}; b.rms=.7f; b.frameCount=512; b.filmFrameStart=175ULL*48000; b.sequence=2; b.hostTime=mach_absolute_time();
    auto result=[pilot updateFrame:175ULL*48000 timelineSequence:0 dtSeconds:1.0/60 paused:NO hasBands:YES bands:b];
    require(result.valid && result.liveAudio && !result.neural,"first frame must use live bands with scripted warmup");
    require(waitFor([&]{ return [pilot.statusDescription containsString:@"sample available"]; }),"Core ML worker did not complete");
    b.hostTime=mach_absolute_time();
    result=[pilot updateFrame:175ULL*48000 timelineSequence:0 dtSeconds:1.0/60 paused:NO hasBands:YES bands:b];
    require(result.valid && result.neural && result.liveAudio,"neural sample was not consumed");
    [pilot beginSeek:41];
    result=[pilot updateFrame:175ULL*48000 timelineSequence:0 dtSeconds:1.0/60 paused:NO hasBands:YES bands:b];
    require(!result.valid && [pilot.statusDescription containsString:@"Waiting"],"old presented timeline was not rejected");
    result=[pilot updateFrame:250ULL*48000 timelineSequence:41 dtSeconds:1.0/60 paused:NO hasBands:YES bands:b];
    require(result.valid && !result.neural && !result.liveAudio,"post-seek frame must reject old neural and band samples");
    require(result.lightTension==.35f && result.bloom==.4f && result.spectralShift==.2f,"authored cue modulation guard lost");
    b.timelineSequence=41; b.filmFrameStart=250ULL*48000; b.hostTime=mach_absolute_time();
    result=[pilot updateFrame:250ULL*48000 timelineSequence:41 dtSeconds:1.0/60 paused:NO hasBands:YES bands:b];
    require(result.valid && result.liveAudio,"new timeline live sample was rejected");
    b.hostTime=1;
    result=[pilot updateFrame:250ULL*48000 timelineSequence:41 dtSeconds:1.0/60 paused:NO hasBands:YES bands:b];
    require(result.valid && !result.liveAudio,"stale host time was accepted");
    b.hostTime=mach_absolute_time(); b.filmFrameStart=200ULL*48000;
    result=[pilot updateFrame:250ULL*48000 timelineSequence:41 dtSeconds:1.0/60 paused:NO hasBands:YES bands:b];
    require(result.valid && !result.liveAudio,"distant source block was accepted");
    [pilot invalidateTiming];
    require([pilot.statusDescription containsString:@"valid presentation"],"timing invalidation not reported");
    result=[pilot updateFrame:250ULL*48000 timelineSequence:41 dtSeconds:1.0/60 paused:YES hasBands:NO bands:b];
    require(result.valid && !result.neural && !result.liveAudio,"recovered timing reused old neural sample");
    result=[pilot updateFrame:360ULL*48000 timelineSequence:41 dtSeconds:1.0/60 paused:NO hasBands:NO bands:b];
    require(!result.valid,"out-of-range presented frame accepted");
    error=nil;
    require(![[FilmDirectorPilot alloc] initWithCuePath:@"/no-such-film-cues.json" modelPath:@(argv[1]) error:&error] && error!=nil,"missing cue sheet not reported");
    FilmDirectorPilot* missing=[[FilmDirectorPilot alloc] initWithCuePath:@(argv[2]) modelPath:@"/no-such-director-model.mlmodelc" error:&error];
    require(missing!=nil,"missing model must preserve scripted controller");
    result=[missing updateFrame:175ULL*48000 timelineSequence:0 dtSeconds:1.0/60 paused:NO hasBands:NO bands:b];
    require(result.valid && !result.neural && !result.liveAudio,"missing model did not start with scripted/analytical fallback");
    require(waitFor([&]{ return [missing.statusDescription containsString:@"Core ML unavailable"]; }),"model loading failure not reported");
    std::puts("PASS: Core ML warmup/completion; timeline seek gate; stale/mismatched audio fallback; invalid timing and cue guard");
    std::puts("ANE execution and live player presentation remain unverified.");
}}
