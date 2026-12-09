// Generated from src/app/main.cpp by extract-fade.py; do not edit.
constexpr double kEndFadeSeconds = 8.0;
float endFade = 1.0f;
int64_t loopStart = 0, loopEnd = 0;
if (settings.playbackMode == PlaybackMode::FullFilm && !clock.loopEnabled() &&
    !clock.getLoopRange(loopStart, loopEnd) && !interactiveCtrl.exploreActive) {
    const double remaining = static_cast<double>(clock.durationSamples() - tick.samplePosition) /
                             static_cast<double>(std::max<int32_t>(1, cueSheet.sampleRate));
    endFade = static_cast<float>(std::clamp(remaining / kEndFadeSeconds, 0.0, 1.0));
}
