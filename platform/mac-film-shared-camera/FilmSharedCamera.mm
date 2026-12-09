#import "FilmSharedCamera.h"
#include "../mac-film-scene-constants/FilmSceneConstants.hpp"
#include <algorithm>
#include <cmath>
#include <cstring>
#include <optional>
using namespace boo;
using namespace boo::mac;
@implementation FilmSharedCamera {
    std::optional<uint64_t> _waiting,_lastTimeline,_expectedEditionToken;
    bool _invalid;
}
- (instancetype)init { if((self=[super init])) _invalid=true; return self; }
- (void)beginSeek:(uint64_t)sequence { _waiting=sequence;_invalid=true; }
- (void)invalidateTiming { _invalid=true; }
- (void)expectEditionToken:(uint64_t)token { _expectedEditionToken=token; }
- (BOOL)resolve:(const FilmLiveSceneResult*)live frame:(uint64_t)frame timeline:(uint64_t)timeline
          width:(uint32_t)width height:(uint32_t)height out:(FilmSharedCameraSnapshot*)out error:(NSError**)error {
    if(out) *out={};
    auto fail=[&](NSString* why) { if(error)*error=[NSError errorWithDomain:@"FilmSharedCamera" code:1 userInfo:@{NSLocalizedDescriptionKey:why}];return NO; };
    if(!out || !live || !live->valid || live->status!=FilmLiveSceneReady || !width || !height || frame>=360ULL*48000 ||
       live->frame!=frame || live->timeline!=timeline || (_waiting && *_waiting!=timeline)) return fail(@"Camera input is stale or unavailable");
    if(_expectedEditionToken && (live->editionToken!=*_expectedEditionToken || bool(live->editionToken&1u)!=bool(live->midnight)))
        return fail(@"Camera edition generation is stale or inconsistent");
    if((_invalid || (_lastTimeline && *_lastTimeline!=timeline)) && !live->seeking)
        return fail(@"Camera input has not crossed the required timeline reset");
    if(live->quality>4 || live->effectsDetail>2 || !std::isfinite(live->motionScale) || live->motionScale<0 || live->motionScale>1)
        return fail(@"Camera options are invalid");
    FrameContext f{};f.samplePosition=static_cast<int64_t>(frame);f.reducedFlash=live->reducedFlash;f.motionScale=live->motionScale;
    f.edition=live->midnight?Edition::Midnight:Edition::Family;f.qualityPreset=static_cast<QualityPresetId>(live->quality);f.effectsDetail=live->effectsDetail;
    f.moodIrisAngle=live->irisAngle;f.moodIntensity=live->lightTension;f.moodPaletteAccent=live->spectralShift;f.moodBloomStrength=live->bloom;f.moodCutAccent=live->cutAccent;
    f.audioReactive={live->low,live->mid,live->high,live->beat,live->level};
    const auto mode=ShowVisualMode::FullFilm360s;const auto river=shanghaiRiverSample(mode,f);
    auto camera=river>=0?evaluateShanghaiRiverCamera(river,f.sampleRate,f.reducedFlash,f.motionScale):
        evaluateShowCamera(mode,f.samplePosition,f.sampleRate,f.moodIrisAngle,f.reducedFlash,f.motionScale);
    for(int i=0;i<3;++i) if(live->camera.eye[i]!=camera.eye[i] || live->camera.target[i]!=camera.target[i] || live->camera.up[i]!=camera.up[i])
        return fail(@"Camera does not match the original film evaluation");
    if(live->camera.fovYRadians!=camera.fovYRadians || live->camera.reveal!=camera.revealOpen01 || live->camera.pulse!=camera.emissivePulse ||
       live->camera.shotIndex!=camera.shotIndex || live->camera.focusDistance!=camera.focusDistance || live->camera.focusWeight!=camera.focusWeight ||
       live->camera.rasterFocusDistance!=camera.rasterFocusDistance || live->camera.anamorphicWeight!=camera.anamorphicWeight ||
       live->camera.insert!=static_cast<uint32_t>(camera.insert))return fail(@"Camera metadata does not match the original film evaluation");
    FilmSceneConstants actual{};std::memcpy(&actual,live->scene.bytes,sizeof(actual));
    FilmSceneOptions options{};options.width=width;options.height=height;options.canonical=actual.canonical==1;
    options.integratedTensorSubstitute=(actual.interFlags&(1u<<21u))!=0;
    FilmSceneResult expected{};std::string why;
    if(!buildFilmSceneConstants(f,camera,options,expected,why) || std::memcmp(&actual,&expected.constants,sizeof(actual))!=0 ||
       live->omissions!=expected.omissions || bool(live->river)!=expected.river || bool(live->orbital)!=expected.orbital)
        return fail(@"Source Scene bytes do not match camera, controls or viewport");
    FilmSharedCameraSnapshot next{};next.frame=frame;next.timeline=timeline;next.editionToken=live->editionToken;next.width=width;next.height=height;next.reducedFlash=live->reducedFlash;next.midnight=live->midnight;
    next.motionScale=live->motionScale;next.irisAngle=live->irisAngle;next.audioLow=live->low;next.quality=live->quality;next.effectsDetail=live->effectsDetail;
    next.camera=live->camera;next.originalScene=live->scene;
    for(int k=0;k<3;++k) { next.sceneWords[k]=actual.eye[k];next.sceneWords[4+k]=actual.right[k];next.sceneWords[8+k]=actual.up[k];next.sceneWords[12+k]=actual.forward[k]; }
    next.sceneWords[3]=actual.fov;next.sceneWords[7]=actual.aspect;next.sceneWords[11]=float(double(frame)/48000);next.sceneWords[15]=actual.reveal;next.sceneWords[20]=actual.pulse;
    *out=next;_waiting.reset();_lastTimeline=timeline;_invalid=false;return YES;
}
@end
