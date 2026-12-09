#pragma once
#include "../mac-film-director/FilmDirectorAdapter.hpp"
#include "../mac-film-audio/FilmAudioBands.h"
#include "boo/audio_reactive.hpp"
#include "boo/audio.hpp"
#include <optional>

namespace boo::mac {
// Owner-thread only. Snapshot timestamps use mach absolute ticks; the caller
// supplies now and the number of nanoseconds per tick from mach_timebase_info.
class LiveControls {
public:
    struct Input {
        bool timingValid=false;
        uint64_t frame=0,timeline=0,nowTicks=0;
        double nanosecondsPerTick=0,dt=0;
        bool paused=false,muted=false,reducedFlash=false;
        std::optional<Edition> edition;
        std::optional<FilmAudioBandSnapshot> bands;
    };
    struct Output {
        bool valid=false,liveBands=false,neural=false,seeking=false;
        DirectorMoodState mood{};
        FrameContext frame{};
        AudioBandSnapshot inputBands{};
    };
    LiveControls(const std::string& cuePath,const std::string& modelPath);
    void beginSeek(uint64_t requestedSequence);
    void invalidateTiming();
    Output update(const Input& input);
    const AudioReactiveState& reactiveState() const noexcept { return follower_.state(); }
private:
    FilmDirectorAdapter director_;
    AudioReactiveFollower follower_;
    std::optional<uint64_t> waitingSeek_,lastTimeline_;
    std::optional<uint64_t> lastFrame_;
    Edition cueEdition_=Edition::Family;
    bool invalidTiming_=true;
};
}
