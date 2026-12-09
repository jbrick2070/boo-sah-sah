#include "LiveControls.hpp"
#include <algorithm>
#include <cmath>
#include <stdexcept>
namespace boo::mac {
namespace {
constexpr int64_t duration=360LL*48000;
bool compatible(const FilmAudioBandSnapshot& b,const LiveControls::Input& i) {
    auto good=[](float v) { return std::isfinite(v) && v>=0 && v<=1; };
    if(b.timelineSequence!=i.timeline || !b.sequence || !b.hostTime || !b.frameCount || b.frameCount>8192 ||
       b.filmFrameStart>=duration || !good(b.rms)||!good(b.low)||!good(b.mid)||!good(b.high) || !i.nowTicks ||
       !std::isfinite(i.nanosecondsPerTick)||i.nanosecondsPerTick<=0) return false;
    int64_t difference=int64_t(b.filmFrameStart)-int64_t(i.frame);
    if(difference>duration/2)difference-=duration;
    if(difference<-duration/2)difference+=duration;
    if(difference < -4800 || difference > 24000) return false;
    const uint64_t delta=i.nowTicks>b.hostTime?i.nowTicks-b.hostTime:b.hostTime-i.nowTicks;
    return static_cast<long double>(delta)*i.nanosecondsPerTick<=1000000000.0L;
}
}
LiveControls::LiveControls(const std::string& cuePath,const std::string& modelPath):director_(cuePath,modelPath) {
    CueSheet sheet;ValidationReport report;
    if(!loadCueSheetFromFile(cuePath,sheet,report) || !validateCueSheet(sheet,true).valid) throw std::runtime_error("Invalid full-film cue sheet");
    cueEdition_=sheet.edition;
}
void LiveControls::beginSeek(uint64_t requested) {
    director_.reset(); waitingSeek_=requested; invalidTiming_=true;
    // Windows holds/decays the follower on a seek; it does not reset it.
}
void LiveControls::invalidateTiming() {
    if(!invalidTiming_) director_.reset();
    invalidTiming_=true;
}
LiveControls::Output LiveControls::update(const Input& i) {
    Output o{};
    const double dt=std::isfinite(i.dt)?std::clamp(i.dt,0.0,0.1):0.0;
    if(!i.timingValid || i.frame>=duration || (waitingSeek_ && *waitingSeek_!=i.timeline)) {
        invalidateTiming(); follower_.update(0,0,0,0,dt,i.reducedFlash,true); return o;
    }
    const bool seek=invalidTiming_ || waitingSeek_.has_value() || (lastTimeline_ && *lastTimeline_!=i.timeline) ||
        (lastFrame_ && i.frame < *lastFrame_ && *lastFrame_ - i.frame > 4800);
    const Edition edition=i.edition.value_or(cueEdition_);
    AudioBandSnapshot bands=computeAnalyticalAudioBands(i.frame,48000,duration,edition);
    const bool live=i.bands && compatible(*i.bands,i);
    if(live) bands={i.bands->rms,i.bands->low,i.bands->mid,i.bands->high};
    const auto reactive=follower_.update(bands.low,bands.mid,bands.high,bands.rms,dt,i.reducedFlash,seek||i.paused||i.muted);
    FilmDirectorAdapter::Input d{};d.presentedSample=i.frame;d.dtSeconds=dt;d.seeking=seek;d.paused=i.paused;d.edition=i.edition;
    if(live)d.liveRms=bands.rms;
    const auto mood=director_.evaluate(d);
    o.valid=true;o.liveBands=live;o.neural=!mood.isScriptedFallback;o.seeking=seek;o.mood=mood;o.inputBands=bands;
    o.frame=director_.lastFrame();o.frame.audioReactive=reactive;o.frame.reducedFlash=i.reducedFlash;
    // Windows writes all five controller outputs to FrameContext after evaluate.
    o.frame.moodIrisAngle=mood.irisAngle;o.frame.moodIntensity=mood.lightTension;o.frame.moodPaletteAccent=mood.spectralShift;
    o.frame.moodBloomStrength=mood.bloomStrength;o.frame.moodCutAccent=mood.cutAccent;
    waitingSeek_.reset();invalidTiming_=false;lastTimeline_=i.timeline;lastFrame_=i.frame;
    return o;
}
}
