#pragma once
#include "boo/clock.hpp"
#include <cstdint>
#include <optional>
namespace macfilm::transport {
// The caller serializes these calls on one control thread and supplies the
// monotonic count of audio samples actually presented, not a wrapped film time.
// This isolated policy does not start audio, choose a UI state or render.
struct Tick {
    boo::ClockSnapshot clock;
    float endGain=1;
    bool sourcePauseAudio=false; // Literal Windows snapshot-state decision.
    bool holdAudio=false;        // Stable underlying state; use for paused seeks.
    bool rephaseAfterLoop=false;
};
class FilmTransport {
public:
    FilmTransport();
    FilmTransport(const FilmTransport&)=delete;
    FilmTransport& operator=(const FilmTransport&)=delete;
    bool start(int64_t presentedSamples,bool loopEnabled=false) noexcept;
    std::optional<Tick> tick(int64_t presentedSamples,bool explore=false) noexcept;
    bool seek(int64_t presentedSamples,int64_t targetFilmSample) noexcept;
    bool togglePause(int64_t presentedSamples) noexcept;
    bool restart(int64_t presentedSamples) noexcept;
    // Only after the presented-sample source has explicitly restarted.
    bool rebaseAudioEpoch(int64_t firstPresentedSample) noexcept;
    bool setLoop(int64_t presentedSamples,bool enabled) noexcept;
    bool setLoopRange(int64_t presentedSamples,int64_t start,int64_t end) noexcept;
    bool clearLoopRange(int64_t presentedSamples) noexcept;
    boo::TransportState state() const noexcept {return clock_.state();}
    int64_t sample() const noexcept {return clock_.currentSample();}
private:
    bool accept(int64_t presentedSamples) noexcept;
    boo::TimelineClock clock_;
    int64_t driver_=0;
    bool started_=false;
};
}
