#import "FilmDirectorPilot.h"
#include "FilmDirectorAdapter.hpp"
#include <mach/mach_time.h>
#include <cmath>
#include <memory>
#include <optional>

namespace {
constexpr int64_t duration=360LL*48000;
bool compatibleBands(FilmAudioBandSnapshot b,uint64_t frame,uint64_t sequence) {
    if(b.timelineSequence!=sequence || !b.sequence || !b.hostTime || !b.frameCount || b.frameCount>8192 ||
       !std::isfinite(b.rms) || b.rms<0 || b.rms>1 || b.filmFrameStart>=duration) return false;
    int64_t difference=int64_t(b.filmFrameStart)-int64_t(frame);
    if(difference>duration/2) difference-=duration;
    if(difference<-duration/2) difference+=duration;
    if(difference < -4800 || difference > 24000) return false;
    mach_timebase_info_data_t base{};
    if(mach_timebase_info(&base)!=KERN_SUCCESS || !base.numer || !base.denom) return false;
    const uint64_t now=mach_absolute_time();
    const uint64_t delta=now>b.hostTime ? now-b.hostTime : b.hostTime-now;
    return static_cast<long double>(delta)*base.numer/base.denom <= 1000000000.0L;
}
}

@implementation FilmDirectorPilot {
    std::unique_ptr<boo::mac::FilmDirectorAdapter> _adapter;
    std::optional<uint64_t> _waitingSeek;
    std::optional<uint64_t> _lastTimeline;
    bool _invalidTiming;
}
- (instancetype)initWithCuePath:(NSString*)cuePath modelPath:(NSString*)modelPath error:(NSError**)error {
    if(!(self=[super init])) return nil;
    try { _adapter=std::make_unique<boo::mac::FilmDirectorAdapter>(cuePath.UTF8String,modelPath.UTF8String); }
    catch(const std::exception& e) {
        if(error) *error=[NSError errorWithDomain:@"BooDirector" code:1 userInfo:@{NSLocalizedDescriptionKey:@(e.what())}];
        return nil;
    }
    _invalidTiming=true;
    return self;
}
- (void)beginSeek:(uint64_t)sequence {
    _adapter->reset(); _waitingSeek=sequence; _invalidTiming=true;
}
- (void)invalidateTiming {
    if(!_invalidTiming) _adapter->reset();
    _invalidTiming=true;
}
- (FilmDirectorPilotResult)updateFrame:(uint64_t)frame timelineSequence:(uint64_t)sequence
                             dtSeconds:(double)dt paused:(BOOL)paused
                              hasBands:(BOOL)hasBands bands:(FilmAudioBandSnapshot)bands {
    FilmDirectorPilotResult output{};
    if(frame>=uint64_t(duration) || (_waitingSeek && *_waitingSeek!=sequence)) return output;
    boo::mac::FilmDirectorAdapter::Input input{};
    input.presentedSample=frame; input.dtSeconds=dt; input.paused=paused;
    input.seeking=_invalidTiming || _waitingSeek.has_value() || (_lastTimeline && *_lastTimeline!=sequence);
    if(hasBands && compatibleBands(bands,frame,sequence)) input.liveRms=bands.rms;
    _waitingSeek.reset(); _invalidTiming=false; _lastTimeline=sequence;
    auto mood=_adapter->evaluate(input);
    output.valid=YES; output.neural=!mood.isScriptedFallback;
    output.liveAudio=_adapter->audioSource()==boo::mac::FilmDirectorAdapter::AudioSource::LiveRms;
    output.lightTension=mood.lightTension; output.bloom=mood.bloomStrength; output.spectralShift=mood.spectralShift;
    return output;
}
- (NSString*)statusDescription {
    const auto t=_adapter->telemetry();
    if(_waitingSeek) return @"Waiting for the requested timeline to reach the presentation estimate";
    if(_invalidTiming) return @"Waiting for a valid presentation estimate";
    switch(t.status) {
      case boo::mac::Director::Status::Loading: return @"Core ML loading; scripted fallback";
      case boo::mac::Director::Status::Ready: return t.hasCurrentSample ? @"Core ML sample available; execution device unverified" : @"Core ML ready; waiting for a sample";
      case boo::mac::Director::Status::Failed: return [NSString stringWithFormat:@"Core ML unavailable; scripted fallback (%s)",t.detail.c_str()];
      case boo::mac::Director::Status::Stopped: return @"Core ML stopped; scripted fallback";
    }
    return @"Director status unavailable";
}
@end
