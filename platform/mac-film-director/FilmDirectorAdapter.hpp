#pragma once

#include "Director.hpp"
#include "boo/cues.hpp"
#include <optional>

namespace boo::mac {
// Owner-thread adapter for the full-film timeline. Feed it the audio
// coordinator's presented film sample once per rendered frame.
class FilmDirectorAdapter {
public:
    enum class AudioSource { LiveRms, AnalyticalFallback };
    struct Input {
        int64_t presentedSample = 0;
        double dtSeconds = 0;
        bool seeking = false;
        bool paused = false;
        // Supply the playback edition when the user changes it; otherwise the
        // cue sheet's authored edition is used.
        std::optional<Edition> edition;
        // Only supply a source-compatible pre-volume mixed RMS. The current
        // Mac audio coordinator does not yet expose one.
        std::optional<float> liveRms;
    };
    FilmDirectorAdapter(const std::string& cuePath, const std::string& compiledModelPath);
    DirectorMoodState evaluate(const Input&);
    void reset();
    const FrameContext& lastFrame() const noexcept { return frame_; }
    const SceneCue& lastCue() const noexcept { return sheet_.scenes[frame_.actIndex]; }
    AudioSource audioSource() const noexcept { return audioSource_; }
    Director::Telemetry telemetry() const { return director_.telemetry(); }
private:
    static CueSheet loadSheet(const std::string&);
    CueSheet sheet_;
    Director director_;
    FrameContext frame_{};
    AudioSource audioSource_ = AudioSource::AnalyticalFallback;
    std::optional<int64_t> lastSample_;
};
}
