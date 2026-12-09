#import "FilmLiveControls.h"
#include "LiveControls.hpp"
#include <mach/mach_time.h>
#include <memory>
@implementation FilmLiveControls {
    std::unique_ptr<boo::mac::LiveControls> _controls;
    double _nsPerTick;
}
- (instancetype)initWithCuePath:(NSString*)cuePath modelPath:(NSString*)modelPath error:(NSError**)error {
    if(!(self=[super init]))return nil;
    try {
        mach_timebase_info_data_t base{};
        if(mach_timebase_info(&base)!=KERN_SUCCESS || !base.numer || !base.denom)throw std::runtime_error("Monotonic timebase unavailable");
        _nsPerTick=double(base.numer)/double(base.denom);
        _controls=std::make_unique<boo::mac::LiveControls>(cuePath.UTF8String,modelPath.UTF8String);
    } catch(const std::exception& ex) {
        if(error)*error=[NSError errorWithDomain:@"FilmLiveControls" code:1 userInfo:@{NSLocalizedDescriptionKey:@(ex.what())}];
        return nil;
    }
    return self;
}
- (void)beginSeek:(uint64_t)sequence { _controls->beginSeek(sequence); }
- (void)invalidateTiming { _controls->invalidateTiming(); }
- (FilmLiveControlsResult)updateFrame:(uint64_t)frame timelineSequence:(uint64_t)sequence
    timingValid:(BOOL)timingValid dtSeconds:(double)dt paused:(BOOL)paused muted:(BOOL)muted
    reducedFlash:(BOOL)reducedFlash midnight:(BOOL)midnight hasBands:(BOOL)hasBands bands:(FilmAudioBandSnapshot)bands {
    boo::mac::LiveControls::Input i{};i.frame=frame;i.timeline=sequence;i.timingValid=timingValid;
    i.nowTicks=mach_absolute_time();i.nanosecondsPerTick=_nsPerTick;i.dt=dt;
    i.paused=paused;i.muted=muted;i.reducedFlash=reducedFlash;i.edition=midnight?boo::Edition::Midnight:boo::Edition::Family;
    if(hasBands)i.bands=bands;
    const auto o=_controls->update(i);FilmLiveControlsResult result{};
    if(!o.valid)return result;
    result.valid=YES;result.liveBands=o.liveBands;result.neural=o.neural;result.seeking=o.seeking;
    result.irisAngle=o.mood.irisAngle;result.lightTension=o.mood.lightTension;result.spectralShift=o.mood.spectralShift;
    result.bloom=o.mood.bloomStrength;result.cutAccent=o.mood.cutAccent;
    const auto a=o.frame.audioReactive;result.low=a.low;result.mid=a.mid;result.high=a.high;result.beat=a.beat;result.level=a.level;
    result.packedAudio=boo::AudioReactiveFollower::pack(a);
    if(reducedFlash)result.packedAudio&=0x00ffffffu;
    return result;
}
@end
