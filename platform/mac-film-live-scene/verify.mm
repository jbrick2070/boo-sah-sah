#import "FilmLiveScene.h"
#import "../mac-film-audio/FilmAudioCoordinator.h"
#include "LiveScene.hpp"
#include <mach/mach_time.h>
#include <chrono>
#include <thread>
#include <cmath>
#include <cstring>
#include <iostream>
#include <stdexcept>
using namespace boo;
using namespace boo::mac;
FilmSceneConstants windowsSourceReference(const FrameContext&,const M1CameraState&,const FilmSceneOptions&);
void check(bool ok,const char* why) { if(!ok)throw std::runtime_error(why); }
int main(int argc,char** argv) { @autoreleasepool {
    check(argc==4,"cue, asset and compiled model paths required");NSError* error=nil;
    NSString* cues=@(argv[1]);NSURL* assets=[NSURL fileURLWithPath:@(argv[2])];
    auto audio=[[FilmAudioCoordinator alloc] initWithAssetRoot:assets offline:YES error:&error];
    check(audio && [audio start:&error],"offline coordinator start failed");
    auto format=[[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:2];
    auto buffer=[[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:512];
    FilmAudioBandSnapshot block{};bool ready=false;
    for(int n=0;n<100&&!ready;++n){check([audio renderOffline:512 toBuffer:buffer error:&error]==AVAudioEngineManualRenderingStatusSuccess,"offline startup failed");ready=[audio copyBandSnapshot:&block];if(!ready)[NSThread sleepForTimeInterval:.003];}
    check(ready,"offline source snapshot missing");
    // Missing model produces deterministic source scripted controls on both adapters.
    LiveScene cpp(argv[1],"/nonexistent-boo-model");
    auto bridge=[[FilmLiveScene alloc] initWithCuePath:cues modelPath:@"/nonexistent-boo-model" error:&error];check(bridge!=nil,"bridge init failed");
    mach_timebase_info_data_t base{};check(mach_timebase_info(&base)==KERN_SUCCESS && base.denom,"timebase unavailable");
    const uint64_t seconds[]={5,65,86,110,154,220,250,298,350};
    bool sawReactiveSignal=false;
    for(auto t:seconds) {
        const uint64_t seq=[audio requestFilmSeekToFrame:t*48000];cpp.beginSeek(seq);[bridge beginSeek:seq];
        // The old sequence must never publish scene bytes after seek.
        LiveScene::Input staleInput{};staleInput.controls.timingValid=true;staleInput.controls.frame=block.filmFrameStart;
        staleInput.controls.timeline=block.timelineSequence;staleInput.controls.dt=.016;staleInput.scene.width=640;staleInput.scene.height=360;
        check(!cpp.update(staleInput).valid,"C++ old scene survived seek");
        auto stale=[bridge updateFrame:block.filmFrameStart timelineSequence:block.timelineSequence timingValid:YES dtSeconds:.016 paused:NO muted:NO reducedFlash:NO midnight:NO hasBands:YES bands:block width:640 height:360 motionScale:1 quality:1 effectsDetail:1 scalarTensor:NO];
        check(!stale.valid && stale.status==FilmLiveSceneWaiting,"old scene survived seek");
        bool obtained=false;
        for(int n=0;n<100&&!obtained;++n) {
            check([audio renderOffline:512 toBuffer:buffer error:&error]==AVAudioEngineManualRenderingStatusSuccess,"offline seek render failed");
            obtained=[audio copyBandSnapshot:&block] && block.timelineSequence==seq;
            if(!obtained)[NSThread sleepForTimeInterval:.003];
        }
        check(obtained,"new coordinator snapshot missing");
        // Offline rendering has no presentation clock or real source timestamp.
        // Use the source block's first frame with a synthetic fresh host time.
        block.hostTime=mach_absolute_time();
        LiveScene::Input i{};i.controls.timingValid=true;i.controls.frame=block.filmFrameStart;i.controls.timeline=seq;
        i.controls.nowTicks=mach_absolute_time();i.controls.nanosecondsPerTick=double(base.numer)/base.denom;i.controls.dt=.016;i.controls.bands=block;
        i.scene.width=640;i.scene.height=360;
        auto c=cpp.update(i);
        auto o=[bridge updateFrame:block.filmFrameStart timelineSequence:seq timingValid:YES dtSeconds:.016 paused:NO muted:NO reducedFlash:NO midnight:NO hasBands:YES bands:block width:640 height:360 motionScale:1 quality:1 effectsDetail:1 scalarTensor:NO];
        check(c.valid && c.controls.liveBands && c.controls.seeking && o.valid && o.status==FilmLiveSceneReady && o.liveBands && o.seeking,"live Scene seek did not land");
        const auto reference=windowsSourceReference(c.controls.frame,c.camera,i.scene);
        check(std::memcmp(&c.scene.constants,&reference,sizeof(reference))==0,"live Scene differs from Windows source");
        check(std::memcmp(o.scene.bytes,&c.scene.constants,sizeof(reference))==0,"Objective-C scene bytes differ from C++ bridge");
        check(o.irisAngle==c.controls.mood.irisAngle && o.lightTension==c.controls.mood.lightTension && o.spectralShift==c.controls.mood.spectralShift &&
              o.bloom==c.controls.mood.bloomStrength && o.cutAccent==c.controls.mood.cutAccent,"five mood controls changed across bridge");
        check(o.camera.eye[0]==c.camera.eye[0] && o.camera.target[1]==c.camera.target[1] && o.camera.shotIndex==c.camera.shotIndex,"camera changed across bridge");
        check(o.frame==block.filmFrameStart && o.timeline==seq && o.omissions==c.scene.omissions,"scene metadata mismatch");
        check((t==86)==bool(o.river) && (t==298)==bool(o.orbital),"river/orbital route mismatch");
        // Process the next actual audio block while playing, so matching bytes
        // exercise nonzero smoothed values rather than only seek-held zeros.
        bool next=false;
        for(int n=0;n<100&&!next;++n) {
            check([audio renderOffline:512 toBuffer:buffer error:&error]==AVAudioEngineManualRenderingStatusSuccess,"offline steady render failed");
            next=[audio copyBandSnapshot:&block] && block.timelineSequence==seq;
            if(!next)[NSThread sleepForTimeInterval:.003];
        }
        check(next,"steady source snapshot missing");block.hostTime=mach_absolute_time();
        i.controls.frame=block.filmFrameStart;i.controls.nowTicks=mach_absolute_time();i.controls.bands=block;
        auto running=cpp.update(i);
        auto visible=[bridge updateFrame:block.filmFrameStart timelineSequence:seq timingValid:YES dtSeconds:.016 paused:NO muted:NO reducedFlash:NO midnight:NO hasBands:YES bands:block width:640 height:360 motionScale:1 quality:1 effectsDetail:1 scalarTensor:NO];
        check(running.valid && !running.controls.seeking && visible.valid && !visible.seeking && visible.liveBands,"steady frame not accepted");
        check(std::memcmp(visible.scene.bytes,&running.scene.constants,sizeof(reference))==0,"steady live bytes differ across bridge");
        auto steadyRef=windowsSourceReference(running.controls.frame,running.camera,i.scene);
        check(std::memcmp(&running.scene.constants,&steadyRef,sizeof(steadyRef))==0,"steady live bytes differ from source");
        if(visible.low>0 || visible.mid>0 || visible.high>0)sawReactiveSignal=true;
    }
    check(sawReactiveSignal,"offline source never produced a nonzero reactive signal");
    auto bad=[bridge updateFrame:block.filmFrameStart timelineSequence:block.timelineSequence timingValid:YES dtSeconds:.016 paused:NO muted:NO reducedFlash:NO midnight:NO hasBands:YES bands:block width:0 height:360 motionScale:1 quality:1 effectsDetail:1 scalarTensor:NO];
    check(!bad.valid && bad.status==FilmLiveSceneInvalidInput,"invalid viewport accepted");
    block.hostTime=mach_absolute_time();auto recovered=[bridge updateFrame:block.filmFrameStart timelineSequence:block.timelineSequence timingValid:YES dtSeconds:.016 paused:NO muted:NO reducedFlash:NO midnight:NO hasBands:YES bands:block width:640 height:360 motionScale:1 quality:1 effectsDetail:1 scalarTensor:NO];
    check(recovered.valid && recovered.seeking,"invalid viewport recovery was not guarded");
    [audio stop];
    LiveScene neural(argv[1],argv[3]);LiveScene::Input n{};n.controls.timingValid=true;n.controls.timeline=1;n.controls.frame=154*48000;
    n.controls.dt=.016;n.scene.width=640;n.scene.height=360;bool completed=false;
    for(int j=0;j<120&&!completed;++j) {
        auto o=neural.update(n);check(o.valid,"model Scene failed");
        if(o.controls.neural) {
            auto ref=windowsSourceReference(o.controls.frame,o.camera,n.scene);
            check(std::memcmp(&o.scene.constants,&ref,sizeof(ref))==0 && o.controls.frame.moodIrisAngle==o.controls.mood.irisAngle,
                  "model controls did not reach source Scene");completed=true;
        }
        n.controls.frame+=800;if(!completed)std::this_thread::sleep_for(std::chrono::milliseconds(30));
    }
    check(completed,"Core ML sample did not reach live Scene bridge");
    std::cout<<"PASS: nine source-band seek/cue cases, five mood values, camera and 160-byte Windows Scene comparisons, actual Core ML sample, bridge and invalid/recovery guards (offline synthetic timing)\n";
}}
