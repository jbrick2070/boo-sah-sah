#include "boo/audio.hpp"
#include "boo/cues.hpp"
#include "boo/m1_scene.hpp"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <iostream>
#include <vector>

namespace {
constexpr int64_t rate = 48000;
constexpr int64_t duration = 360 * rate;
constexpr std::array<int64_t, 8> boundaries{0, 45, 100, 150, 195, 245, 275, 360};
constexpr std::array<const char*, 7> ids{"taipei_intro", "mirror_intelligence", "neural_velvet", "madame_n", "particle_mutiny", "signal_hijack", "silicon_rebellion"};

void check(bool condition, const char* message) {
    if (!condition) { std::cerr << "FAIL: " << message << '\n'; std::exit(1); }
}

void checkCamera(int64_t sample) {
    const auto a = boo::evaluateShowCamera(boo::ShowVisualMode::FullFilm360s, sample, rate);
    const auto b = boo::evaluateShowCamera(boo::ShowVisualMode::FullFilm360s, sample, rate);
    for (int i = 0; i < 3; ++i) {
        check(std::isfinite(a.eye[i]) && std::isfinite(a.target[i]) && std::isfinite(a.up[i]), "camera has nonfinite coordinates");
        check(a.eye[i] == b.eye[i] && a.target[i] == b.target[i] && a.up[i] == b.up[i], "camera is not deterministic after seek");
    }
    check(std::isfinite(a.fovYRadians) && a.fovYRadians > 0.2f && a.fovYRadians < 1.8f, "invalid camera field of view");
}

void checkScore(boo::Edition edition) {
    constexpr uint32_t block = 4096;
    boo::AudioSynthesizer48k synth;
    synth.setDurationSamples(duration);
    synth.setEdition(edition);
    synth.reset(0);
    std::vector<float> pcm(block * 2);
    double energy = 0;
    for (int64_t pos = 0; pos < duration;) {
        const auto count = static_cast<uint32_t>(std::min<int64_t>(block, duration - pos));
        check(synth.renderFrames(pcm.data(), count, false, false, 1.0f) == count, "score did not advance");
        for (size_t i = 0; i < count * 2; ++i) {
            check(std::isfinite(pcm[i]) && std::abs(pcm[i]) <= 1.0f, "score output is nonfinite or out of range");
            energy += double(pcm[i]) * pcm[i];
        }
        pos += count;
    }
    check(synth.primarySamplePosition() == uint64_t(duration), "score duration differs from cue duration");
    check(energy > 1.0, "score is silent");

    for (auto seconds : boundaries) {
        const auto position = static_cast<uint64_t>(std::min(seconds * rate, duration - 1));
        synth.seekTo(position);
        check(synth.primarySamplePosition() == position, "score seek landed at the wrong sample");
        check(synth.renderFrames(pcm.data(), 1024, false, false, 1.0f) == 1024, "score failed after seeking");
        for (size_t i = 0; i < 2048; ++i) check(std::isfinite(pcm[i]) && std::abs(pcm[i]) <= 1.0f, "invalid audio after seek");
    }
    std::cout << (edition == boo::Edition::Family ? "Family" : "Midnight") << " procedural score: 17,280,000 samples plus boundary seeks passed\n";
}
}

int main(int argc, char** argv) {
    check(argc == 2, "expected full-film cue path");
    boo::CueSheet sheet;
    boo::ValidationReport report;
    if (!boo::loadCueSheetFromFile(argv[1], sheet, report)) {
        for (const auto& issue : report.issues) std::cerr << issue.code << ": " << issue.message << '\n';
        check(false, "could not load full-film cues");
    }
    check(boo::validateCueSheet(sheet, true).valid, "invalid full-film cue sheet");
    check(sheet.sampleRate == rate && sheet.durationSamples == duration && sheet.scenes.size() == ids.size(), "film duration, sample rate, or act count differs");
    check(boo::resolveShowVisualMode(sheet) == boo::ShowVisualMode::FullFilm360s, "full-film visual mode not selected");
    for (size_t i = 0; i < ids.size(); ++i) {
        const auto start = boundaries[i] * rate, end = boundaries[i + 1] * rate;
        check(sheet.scenes[i].sceneId == ids[i] && sheet.scenes[i].startSample == start && sheet.scenes[i].endSample == end, "act differs from authored timeline");
        check(boo::findSceneIndexAtSample(sheet, start) == i && boo::findSceneIndexAtSample(sheet, end - 1) == i, "act boundary lookup failed");
        if (i) check(boo::findSceneIndexAtSample(sheet, start - 1) == i - 1, "previous act boundary lookup failed");
        checkCamera(start);
        checkCamera(end - 1);
        checkCamera((start + end) / 2);
    }
    check(sheet.scenes[0].revealSample == 36 * rate && sheet.scenes[3].revealSample == 175 * rate && sheet.scenes[6].revealSample == 342 * rate, "reveal positions differ");
    checkCamera(duration);
    std::cout << "Seven acts, cue boundaries, three reveals, and seek-deterministic cameras passed\n";
    checkScore(boo::Edition::Family);
    checkScore(boo::Edition::Midnight);
}
