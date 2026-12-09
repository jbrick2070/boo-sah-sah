#import "FilmSharedCamera.h"
#import <Metal/Metal.h>
#import <simd/simd.h>
#include "../mac-film-scene-constants/FilmSceneConstants.hpp"
#include "../mac-film-mesh/FilmCamera.hpp"
#include "../mac-film-particles/ParticleTimeline.hpp"
#include "CameraInterop.hpp"
#include <cmath>
#include <cstring>
#include <iostream>
#include <stdexcept>
using namespace boo::mac;
void check(bool ok,const char* why) {if(!ok)throw std::runtime_error(why?why:"failure");}
int main(int argc,char** argv) { @autoreleasepool {
    check(argc==3,"cue path and Metal library required");NSError* error=nil;
    auto director=[[FilmLiveScene alloc] initWithCuePath:@(argv[1]) modelPath:@"/nonexistent-boo-model" error:&error];
    auto shared=[FilmSharedCamera new];check(director && shared,"camera controls unavailable");
    auto device=MTLCreateSystemDefaultDevice();auto queue=[device newCommandQueue];
    auto lib=[device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[2])] error:&error];check(lib,error.localizedDescription.UTF8String);
    auto kernel=[device newComputePipelineStateWithFunction:[lib newFunctionWithName:@"cameraProjection"] error:&error];check(kernel,error.localizedDescription.UTF8String);
    FilmAudioBandSnapshot noBands{};FilmSharedCameraSnapshot camera{};
    boo::CueSheet cues;boo::ValidationReport report;check(boo::loadCueSheetFromFile(argv[1],cues,report),"cue sheet unavailable");
    uint64_t sequence=0;unsigned shifted=0;
    for(uint64_t seconds:{86ULL,105ULL,154ULL,175ULL,250ULL,350ULL}) {
        const uint64_t frame=seconds*48000; ++sequence;[director beginSeek:sequence];[shared beginSeek:sequence];
        const BOOL reduced=seconds==175, midnight=seconds==250, scalar=seconds==250;
        const float motion=seconds==350?.4f:1.f;const uint32_t quality=seconds==250?4:1;
        auto live=[director updateFrame:frame timelineSequence:sequence timingValid:YES dtSeconds:.016 paused:NO muted:NO reducedFlash:reduced midnight:midnight hasBands:NO bands:noBands width:640 height:360 motionScale:motion quality:quality effectsDetail:1 scalarTensor:scalar];
        check(live.valid && live.seeking,"director did not return seek-valid camera");error=nil;
        check([shared resolve:&live frame:frame timeline:sequence width:640 height:360 out:&camera error:&error],error.localizedDescription.UTF8String);
        check(camera.frame==frame && camera.timeline==sequence && camera.width==640 && camera.height==360,"snapshot metadata mismatch");
        FilmSceneConstants scene{};std::memcpy(&scene,camera.originalScene.bytes,sizeof(scene));
        check(camera.sceneWords[11]==float(seconds) && camera.sceneWords[20]==scene.pulse,"film-time or pulse mismatch");
        if(seconds==86)check(scene.time==50 && camera.sceneWords[11]==86,"river shader/sky times were conflated");
        const auto sharedFilmCamera=macfilm::shared::camera(camera);
        const auto particles=macfilm::particles::evaluate(cues,frame,camera.width,camera.height,camera.effectsDetail,100000,camera.midnight,&sharedFilmCamera);
        const float* rows[]={particles.scene.eyeFov,particles.scene.rightAspect,particles.scene.upTime,particles.scene.forwardReveal};
        for(int r=0;r<4;++r)for(int k=0;k<4;++k)
            check(std::abs(rows[r][k]-camera.sceneWords[r*4+k])<.00001f,"actual particle camera rows differ from shared sky rows");
        const auto neutral=macfilm::filmCamera(frame);
        if(camera.camera.eye[0]!=neutral.eye[0] || camera.camera.target[0]!=neutral.target[0])++shifted;
        auto& w=camera.sceneWords;
        simd_float4 points[4];for(int n=0;n<4;++n) {
            const float dx=float(n-2)*1.3f,dy=float(n%2)*.7f,z=8.f+float(n);
            points[n]={w[0]+w[4]*dx+w[8]*dy+w[12]*z,w[1]+w[5]*dx+w[9]*dy+w[13]*z,w[2]+w[6]*dx+w[10]*dy+w[14]*z,1};
        }
        auto pointBuffer=[device newBufferWithBytes:points length:sizeof(points) options:MTLResourceStorageModeShared];
        auto skyBuffer=[device newBufferWithBytes:w length:sizeof(camera.sceneWords) options:MTLResourceStorageModeShared];
        auto sceneBuffer=[device newBufferWithBytes:&scene length:sizeof(scene) options:MTLResourceStorageModeShared];
        auto output=[device newBufferWithLength:8*sizeof(simd_float4) options:MTLResourceStorageModeShared];
        auto cmd=[queue commandBuffer];auto encoder=[cmd computeCommandEncoder];[encoder setComputePipelineState:kernel];
        [encoder setBuffer:pointBuffer offset:0 atIndex:0];[encoder setBuffer:skyBuffer offset:0 atIndex:1];[encoder setBuffer:sceneBuffer offset:0 atIndex:2];[encoder setBuffer:output offset:0 atIndex:3];
        [encoder dispatchThreads:MTLSizeMake(4,1,1) threadsPerThreadgroup:MTLSizeMake(4,1,1)];[encoder endEncoding];[cmd commit];[cmd waitUntilCompleted];
        check(cmd.status==MTLCommandBufferStatusCompleted,"projection kernel failed");auto clip=(simd_float4*)output.contents;
        for(int p=0;p<4;++p)for(int k=0;k<4;++k)check(std::isfinite(clip[2*p][k]) && std::abs(clip[2*p][k]-clip[2*p+1][k])<.00001f,"sky/mesh/particle projection mismatch");
        FilmSharedCameraSnapshot stale{};error=nil;
        check(![shared resolve:&live frame:frame+1 timeline:sequence width:640 height:360 out:&stale error:&error] && error && stale.width==0,"wrong frame was accepted");
        error=nil;check(![shared resolve:&live frame:frame timeline:sequence width:1280 height:720 out:&stale error:&error] && stale.width==0,"wrong viewport was accepted");
        auto corrupt=live;corrupt.scene.bytes[0]^=1;error=nil;
        check(![shared resolve:&corrupt frame:frame timeline:sequence width:640 height:360 out:&stale error:&error] && stale.width==0,"corrupt scene accepted");
        auto badCamera=live;badCamera.camera.eye[0]+=.1f;error=nil;
        check(![shared resolve:&badCamera frame:frame timeline:sequence width:640 height:360 out:&stale error:&error],"mismatched camera accepted");
    }
    check(shifted>=2,"director-driven test cameras did not move");
    auto old=[director updateFrame:350*48000 timelineSequence:sequence timingValid:YES dtSeconds:.016 paused:NO muted:NO reducedFlash:NO midnight:NO hasBands:NO bands:noBands width:640 height:360 motionScale:1 quality:1 effectsDetail:1 scalarTensor:NO];
    auto viewport=[director updateFrame:350*48000 timelineSequence:sequence timingValid:YES dtSeconds:.016 paused:NO muted:NO reducedFlash:NO midnight:NO hasBands:NO bands:noBands width:1280 height:720 motionScale:1 quality:1 effectsDetail:1 scalarTensor:NO];
    check(!viewport.seeking && [shared resolve:&viewport frame:350*48000 timeline:sequence width:1280 height:720 out:&camera error:&error],"in-place resize failed");
    [shared invalidateTiming];error=nil;check(![shared resolve:&old frame:350*48000 timeline:sequence width:640 height:360 out:&camera error:&error],"old camera survived timing invalidation");
    [director invalidateTiming];auto resumed=[director updateFrame:350*48000 timelineSequence:sequence timingValid:YES dtSeconds:.016 paused:NO muted:NO reducedFlash:NO midnight:NO hasBands:NO bands:noBands width:640 height:360 motionScale:1 quality:1 effectsDetail:1 scalarTensor:NO];
    check(resumed.seeking && [shared resolve:&resumed frame:350*48000 timeline:sequence width:640 height:360 out:&camera error:&error],"timeline recovery failed");
    [director beginSeek:++sequence];[shared beginSeek:sequence];check(![shared resolve:&resumed frame:350*48000 timeline:sequence width:640 height:360 out:&camera error:&error],"old timeline survived seek");
    auto resized=[director updateFrame:105*48000 timelineSequence:sequence timingValid:YES dtSeconds:.016 paused:NO muted:NO reducedFlash:NO midnight:NO hasBands:NO bands:noBands width:1280 height:720 motionScale:1 quality:1 effectsDetail:1 scalarTensor:NO];
    check([shared resolve:&resized frame:105*48000 timeline:sequence width:1280 height:720 out:&camera error:&error],"new viewport snapshot failed");
    // A return to Family can have identical frame, timeline and camera bytes,
    // so the edition generation must participate in validation independently.
    [director expectEditionToken:0];[shared expectEditionToken:0];
    auto family=[director updateFrame:105*48000 timelineSequence:sequence timingValid:YES dtSeconds:.016 paused:NO muted:NO reducedFlash:NO midnight:NO hasBands:NO bands:noBands width:1280 height:720 motionScale:1 quality:1 effectsDetail:1 scalarTensor:NO];
    check(family.valid && family.editionToken==0 && [shared resolve:&family frame:family.frame timeline:sequence width:1280 height:720 out:&camera error:&error] && camera.editionToken==0,"Family token propagation");
    [director expectEditionToken:3];[shared expectEditionToken:3];
    check(![shared resolve:&family frame:family.frame timeline:sequence width:1280 height:720 out:&camera error:&error] && !camera.width,"old Family token accepted after Midnight switch");
    auto wrong=[director updateFrame:105*48000 timelineSequence:sequence timingValid:YES dtSeconds:.016 paused:NO muted:NO reducedFlash:NO midnight:NO hasBands:NO bands:noBands width:1280 height:720 motionScale:1 quality:1 effectsDetail:1 scalarTensor:NO];
    check(!wrong.valid && wrong.status==FilmLiveSceneInvalidInput,"edition bit mismatch accepted by producer");
    auto midnight=[director updateFrame:105*48000 timelineSequence:sequence timingValid:YES dtSeconds:.016 paused:NO muted:NO reducedFlash:NO midnight:YES hasBands:NO bands:noBands width:1280 height:720 motionScale:1 quality:1 effectsDetail:1 scalarTensor:NO];
    check(midnight.valid && midnight.editionToken==3 && [shared resolve:&midnight frame:midnight.frame timeline:sequence width:1280 height:720 out:&camera error:&error] && camera.editionToken==3,"Midnight token propagation");
    auto malformed=midnight;malformed.midnight=NO;check(![shared resolve:&malformed frame:malformed.frame timeline:sequence width:1280 height:720 out:&camera error:&error],"edition bit/token mismatch accepted by consumer");
    [director expectEditionToken:4];[shared expectEditionToken:4];
    check(![shared resolve:&family frame:family.frame timeline:sequence width:1280 height:720 out:&camera error:&error],"old Family generation accepted after return");
    auto familyAgain=[director updateFrame:105*48000 timelineSequence:sequence timingValid:YES dtSeconds:.016 paused:NO muted:NO reducedFlash:NO midnight:NO hasBands:NO bands:noBands width:1280 height:720 motionScale:1 quality:1 effectsDetail:1 scalarTensor:NO];
    check(familyAgain.valid && familyAgain.editionToken==4 && [shared resolve:&familyAgain frame:familyAgain.frame timeline:sequence width:1280 height:720 out:&camera error:&error] && camera.editionToken==4,"new Family generation rejected");
    std::cout<<"PASS: six shared live cameras and Metal projection agreement; director shifts, river time, frame/viewport/corruption/seek/resize guards\n";
}}
