#include "FilmTransport.hpp"
#include "boo/api.hpp"
#include <algorithm>
namespace macfilm::transport {
namespace {
float endFade(const boo::TimelineClock& clock,const boo::ClockSnapshot& tick,bool explore) noexcept {
    using boo::PlaybackMode;
    struct {boo::PlaybackMode playbackMode=boo::PlaybackMode::FullFilm;} settings;
    struct {bool exploreActive;} interactiveCtrl{explore};
    struct {int32_t sampleRate=48000;} cueSheet;
#include "OriginalEndFade.inc"
    return endFade;
}
}
FilmTransport::FilmTransport() {
    clock_.configure(48000,boo::TimelineClock::kFullFilmSamples);
    clock_.setAudioSampleReader([this](int64_t& value){value=driver_;return true;});
}
bool FilmTransport::accept(int64_t presented) noexcept {
    if(!started_ || presented<driver_) return false;
    driver_=presented;return true;
}
bool FilmTransport::start(int64_t presented,bool loop) noexcept {
    if(started_ || presented<0)return false;
    driver_=presented;clock_.start(true,loop);started_=true;return true;
}
std::optional<Tick> FilmTransport::tick(int64_t presented,bool explore) noexcept {
    if(!accept(presented))return {};
    auto tick=clock_.tickFrame();
    return Tick{tick,endFade(clock_,tick,explore),
        tick.state==boo::TransportState::Paused || tick.state==boo::TransportState::Ended,
        clock_.state()==boo::TransportState::Paused || clock_.state()==boo::TransportState::Ended,
        tick.loopedThisTick};
}
bool FilmTransport::seek(int64_t presented,int64_t film) noexcept {
    if(!accept(presented))return false;clock_.seekToSample(film);return true;
}
bool FilmTransport::togglePause(int64_t presented) noexcept {
    if(!accept(presented))return false;clock_.togglePause();return true;
}
bool FilmTransport::restart(int64_t presented) noexcept {
    if(!accept(presented))return false;clock_.seekToSample(0);return true;
}
bool FilmTransport::rebaseAudioEpoch(int64_t presented) noexcept {
    if(!started_ || presented<0)return false;
    driver_=presented;return clock_.switchToAudioClock();
}
bool FilmTransport::setLoop(int64_t presented,bool enabled) noexcept {
    if(!accept(presented))return false;clock_.setLoopEnabled(enabled);return true;
}
bool FilmTransport::setLoopRange(int64_t presented,int64_t start,int64_t end) noexcept {
    if(start<0 || end<=start || end>boo::TimelineClock::kFullFilmSamples || !accept(presented))return false;
    clock_.setLoopRange(start,end);return true;
}
bool FilmTransport::clearLoopRange(int64_t presented) noexcept {
    if(!accept(presented))return false;clock_.clearLoopRange();return true;
}
}
