#import "FilmLiveScene.h"
#include "LiveScene.hpp"
#include <algorithm>
#include <cstring>
#include <mach/mach_time.h>
#include <memory>
#include <optional>
#include <stdexcept>
static_assert(sizeof(FilmShaderSceneBytes)==sizeof(boo::mac::FilmSceneConstants));
@implementation FilmLiveScene {
    std::unique_ptr<boo::mac::LiveScene> _scene;
    double _nsPerTick;
    std::optional<uint64_t> _expectedEditionToken;
}
- (instancetype)initWithCuePath:(NSString*)cuePath modelPath:(NSString*)modelPath error:(NSError**)error {
    if(!(self=[super init]))return nil;
    try {
        mach_timebase_info_data_t base{};
        if(mach_timebase_info(&base)!=KERN_SUCCESS || !base.numer || !base.denom)throw std::runtime_error("Monotonic timebase unavailable");
        _nsPerTick=double(base.numer)/base.denom;
        _scene=std::make_unique<boo::mac::LiveScene>(cuePath.UTF8String,modelPath.UTF8String);
    } catch(const std::exception& ex) {
        if(error)*error=[NSError errorWithDomain:@"FilmLiveScene" code:1 userInfo:@{NSLocalizedDescriptionKey:@(ex.what())}];
        return nil;
    }
    return self;
}
- (void)beginSeek:(uint64_t)sequence { _scene->beginSeek(sequence); }
- (void)invalidateTiming { _scene->invalidateTiming(); }
- (void)expectEditionToken:(uint64_t)token { _expectedEditionToken=token; }
- (FilmLiveSceneResult)updateFrame:(uint64_t)frame timelineSequence:(uint64_t)sequence
    timingValid:(BOOL)timingValid dtSeconds:(double)dt paused:(BOOL)paused muted:(BOOL)muted
    reducedFlash:(BOOL)reducedFlash midnight:(BOOL)midnight hasBands:(BOOL)hasBands bands:(FilmAudioBandSnapshot)bands
    width:(uint32_t)width height:(uint32_t)height motionScale:(float)motionScale quality:(uint32_t)quality
    effectsDetail:(uint32_t)effectsDetail scalarTensor:(BOOL)scalarTensor {
    if(_expectedEditionToken && bool(*_expectedEditionToken&1u)!=bool(midnight)) {FilmLiveSceneResult invalid{};invalid.status=FilmLiveSceneInvalidInput;return invalid;}
    boo::mac::LiveScene::Input i{};auto& c=i.controls;
    c.frame=frame;c.timeline=sequence;c.timingValid=timingValid;c.nowTicks=mach_absolute_time();c.nanosecondsPerTick=_nsPerTick;c.dt=dt;
    c.paused=paused;c.muted=muted;c.reducedFlash=reducedFlash;c.edition=midnight?boo::Edition::Midnight:boo::Edition::Family;
    if(hasBands)c.bands=bands;
    i.scene.width=width;i.scene.height=height;i.scene.integratedTensorSubstitute=scalarTensor;
    i.motionScale=motionScale;i.quality=quality<=4?static_cast<boo::QualityPresetId>(quality):static_cast<boo::QualityPresetId>(255);i.effectsDetail=effectsDetail;
    const auto o=_scene->update(i);FilmLiveSceneResult r{};r.status=static_cast<FilmLiveSceneStatus>(o.status);if(!o.valid)return r;
    r.valid=YES;r.liveBands=o.controls.liveBands;r.modelSample=o.controls.neural;r.seeking=o.controls.seeking;
    r.river=o.scene.river;r.orbital=o.scene.orbital;r.frame=frame;r.timeline=sequence;r.omissions=o.scene.omissions;
    r.editionToken=_expectedEditionToken.value_or(midnight?1u:0u);
    r.reducedFlash=reducedFlash;r.midnight=midnight;r.motionScale=motionScale;r.quality=quality;r.effectsDetail=effectsDetail;
    r.irisAngle=o.controls.mood.irisAngle;r.lightTension=o.controls.mood.lightTension;r.spectralShift=o.controls.mood.spectralShift;
    r.bloom=o.controls.mood.bloomStrength;r.cutAccent=o.controls.mood.cutAccent;
    const auto a=o.controls.frame.audioReactive;r.low=a.low;r.mid=a.mid;r.high=a.high;r.beat=a.beat;r.level=a.level;
    std::copy_n(o.camera.eye,3,r.camera.eye);std::copy_n(o.camera.target,3,r.camera.target);std::copy_n(o.camera.up,3,r.camera.up);
    r.camera.fovYRadians=o.camera.fovYRadians;r.camera.reveal=o.camera.revealOpen01;r.camera.pulse=o.camera.emissivePulse;r.camera.shotIndex=o.camera.shotIndex;
    r.camera.focusDistance=o.camera.focusDistance;r.camera.focusWeight=o.camera.focusWeight;r.camera.rasterFocusDistance=o.camera.rasterFocusDistance;
    r.camera.anamorphicWeight=o.camera.anamorphicWeight;r.camera.insert=static_cast<uint32_t>(o.camera.insert);
    std::memcpy(r.scene.bytes,&o.scene.constants,sizeof(o.scene.constants));return r;
}
@end
