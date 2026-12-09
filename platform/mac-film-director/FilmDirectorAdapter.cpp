#include "FilmDirectorAdapter.hpp"
#include "boo/audio.hpp"
#include <algorithm>
#include <cmath>
#include <stdexcept>

namespace boo::mac {
CueSheet FilmDirectorAdapter::loadSheet(const std::string& path) {
    CueSheet sheet;
    ValidationReport report;
    if (!loadCueSheetFromFile(path, sheet, report) || !validateCueSheet(sheet, true).valid ||
        sheet.sampleRate != 48000 || sheet.durationSamples != 360LL * 48000 || sheet.scenes.size() != 7)
        throw std::runtime_error("Invalid full-film cue sheet for director");
    return sheet;
}
FilmDirectorAdapter::FilmDirectorAdapter(const std::string& cues, const std::string& model)
    : sheet_(loadSheet(cues)), director_(model, sheet_.seed) {}

void FilmDirectorAdapter::reset() {
    director_.reset(sheet_.seed);
    lastSample_.reset();
    frame_ = {};
    audioSource_ = AudioSource::AnalyticalFallback;
}

DirectorMoodState FilmDirectorAdapter::evaluate(const Input& input) {
    const int64_t sample=std::clamp<int64_t>(input.presentedSample,0,sheet_.durationSamples-1);
    const size_t index=findSceneIndexAtSample(sheet_,sample);
    const SceneCue& cue=sheet_.scenes[index];
    const double span=std::max(1.0,double(cue.endSample-cue.startSample));
    FrameContext next{};
    next.samplePosition=sample;
    next.sampleRate=sheet_.sampleRate;
    next.playbackMode=PlaybackMode::FullFilm;
    next.filmTimeSeconds=double(sample)/sheet_.sampleRate;
    next.dtSeconds=std::isfinite(input.dtSeconds) ? std::clamp(input.dtSeconds,0.0,0.1) : 0.0;
    // Explicit seeks are authoritative. Detect a large backward jump as a
    // safety net for a film loop; small presentation-clock jitter is ignored.
    next.seeking=input.seeking || (lastSample_ && sample < *lastSample_ && *lastSample_-sample > sheet_.sampleRate/10);
    next.paused=input.paused;
    next.randomSeed=cue.deterministicSeed;
    next.actIndex=static_cast<uint32_t>(index);
    next.actProgress=static_cast<float>(std::clamp(double(sample-cue.startSample)/span,0.0,1.0));
    next.edition=input.edition.value_or(sheet_.edition);
    if (input.liveRms && std::isfinite(*input.liveRms) && *input.liveRms>=0 && *input.liveRms<=1) {
        next.audioEnvelope=*input.liveRms;
        audioSource_=AudioSource::LiveRms;
    } else {
        next.audioEnvelope=computeAnalyticalAudioBands(sample,sheet_.sampleRate,sheet_.durationSamples,next.edition).rms;
        audioSource_=AudioSource::AnalyticalFallback;
    }
    frame_=next;
    lastSample_=sample;
    return director_.evaluate(frame_,&cue);
}
}
