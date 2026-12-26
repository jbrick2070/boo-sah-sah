#include "boo/api.hpp"
#include "boo/audio.hpp"
#include "boo/audio_reactive.hpp"
#include "boo/bmesh.hpp"
#include "boo/film_flights.hpp"
#include "boo/btex.hpp"
#include "boo/canopy_cloth.hpp"
#include "boo/city_modules.hpp"
#include <cstdio>
#include <fstream>
#include "boo/camera_session.hpp"
#include "boo/clock.hpp"
#include "boo/crc32.hpp"
#include "boo/cues.hpp"
#include "boo/diagnostics.hpp"
#include "boo/director.hpp"
#include "boo/frame_generation.hpp"
#include "boo/health.hpp"
#include "boo/json.hpp"
#include "boo/live_accelerators.hpp"
#include "boo/localization.hpp"
#include "boo/logging.hpp"
#include "boo/m1_scene.hpp"
#include "boo/media_input.hpp"
#include "boo/pipeline_compiler.hpp"
#include "boo/settings.hpp"
#include "boo/spout_sender.hpp"
#include "boo/startup_progress.hpp"
#include "../../src/app/world_portal.h"
#include "../../src/render/bird_flight.hpp"
#include "boo/ui_text.hpp"
#include "boo/wind_banner.hpp"
#include "boo/results_text.hpp"
#include "boo/results_card.hpp"

#include <algorithm>
#include <atomic>
#include <bit>
#include <charconv>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstdlib>
#include <iostream>
#include <limits>
#include <mutex>
#include <stdexcept>
#include <string>
#include <string_view>
#include <thread>
#include <vector>

namespace {

int gTestsRun = 0;
int gTestsFailed = 0;

#define BOO_CHECK(cond)                                                                                  \
    do {                                                                                                 \
        if (!(cond)) {                                                                                   \
            std::cerr << "  [FAIL] " << __FILE__ << ":" << __LINE__ << " -> " << #cond << "\n";          \
            return false;                                                                                \
        }                                                                                                \
    } while (0)

// "--part 2/4" runs every fourth test, starting with the second, so four processes can share the suite.
int gPart = 1;
int gParts = 1;
int gTestIndex = 0;

void runTest(const char* name, bool (*fn)()) {
    if (gTestIndex++ % gParts != gPart - 1) return;
    ++gTestsRun;
    const auto started = std::chrono::steady_clock::now();
    const bool passed = fn();
    const std::chrono::duration<double> took = std::chrono::steady_clock::now() - started;
    if (passed) {
        std::cout << "[PASS] " << name << " (" << took.count() << " s)" << std::endl;
    } else {
        ++gTestsFailed;
        std::cerr << "[FAIL] " << name << " (" << took.count() << " s)" << std::endl;
    }
}

bool hasErrorCode(const boo::ValidationReport& rep, std::string_view code) {
    for (const auto& iss : rep.issues) {
        if (iss.isError && iss.code == code) return true;
    }
    return false;
}

bool testPublicWorldLocators() {
    using boo::isPublicWorldLocator;
    const std::wstring path = L"/worlds/9a693db7-51ee-4622-a118-1966f080c8a8";
    const std::wstring address = L"https://room-1.host.example" + path;
    BOO_CHECK(isPublicWorldLocator(address));
    BOO_CHECK(boo::worldVisitorUri(address) == L"demoverse://visit/room-1.host.example" + path);
    BOO_CHECK(boo::worldVisitorUri(address + L"#invite").empty());
    for (const auto* origin : {L"http://host.example", L"file://host.example", L"https://local",
             L"https://user@host.example", L"https://host.example:443", L"https://host.example.",
             L"https://host..example", L"https://-host.example", L"https://host-.example",
             L"https://host.123", L"https://HOST.example", L"https://host.example\\other",
             L"https://host.example%2fother", L"https://example.test?x=", L"https://example.test#x"}) {
        BOO_CHECK(!isPublicWorldLocator(origin + path));
    }
    for (const auto* suffix : {L"#invite", L"?arg=1", L"/", L"\r\n", L" "})
        BOO_CHECK(!isPublicWorldLocator(address + suffix));
    BOO_CHECK(!isPublicWorldLocator(address.substr(0, address.size() - 1)));
    BOO_CHECK(!isPublicWorldLocator(L"https://host.example/worlds/9a693db7-51ee-4622-A118-1966f080c8a8"));
    const std::wstring label(63, L'a');
    const auto maxAddress = L"https://" + label + L"." + label + L"." + label + L"." + std::wstring(61, L'b') + path;
    BOO_CHECK(maxAddress.size() == 305 && isPublicWorldLocator(maxAddress));
    BOO_CHECK(!isPublicWorldLocator(L"https://" + label + L"a.example" + path));
    return true;
}

bool testJsonParserAndSerializer() {
    using namespace boo;
    const char* raw = R"({
        "title": "BOO SAH SAH \u2014 Glass Orchid",
        "samples": 17280000,
        "active": true,
        "empty": null,
        "tags": ["rt", "tensor", "npu", "cuda"]
    })";
    const auto parsed = parseJson(raw);
    BOO_CHECK(parsed.ok);
    BOO_CHECK(parsed.value.isObject());
    BOO_CHECK(parsed.value["samples"].asInt64() == 17280000);
    BOO_CHECK(parsed.value["active"].asBool() == true);
    BOO_CHECK(parsed.value["empty"].isNull());
    BOO_CHECK(parsed.value["tags"].asArray().size() == 4);
    BOO_CHECK(parsed.value["tags"].asArray()[2].asString() == "npu");

    const std::string roundTrip = serializeJson(parsed.value, 2);
    const auto reparsed = parseJson(roundTrip);
    BOO_CHECK(reparsed.ok);
    BOO_CHECK(reparsed.value["samples"].asInt64() == 17280000);

    const auto bad = parseJson("{\n  \"broken\": [1, 2,\n}");
    BOO_CHECK(!bad.ok);
    BOO_CHECK(bad.line == 3);
    BOO_CHECK(!parseJson("\"\\uD800\"").ok);
    BOO_CHECK(!parseJson("\"\\uDC00\"").ok);
    const auto flower = parseJson("\"\\uD83C\\uDF38\"");
    BOO_CHECK(flower.ok && flower.value.asString() == "\xF0\x9F\x8C\xB8");

    BOO_CHECK(serializeJson(JsonValue(17280000), 0) == "17280000");
    for (double value : {0.123456789123, -1234567.875, std::numeric_limits<double>::max()}) {
        const auto number = parseJson(serializeJson(JsonValue(value), 0));
        BOO_CHECK(number.ok && number.value.asNumber() == value);
    }
    BOO_CHECK(JsonValue(-0x1p63).asInt64(7) == std::numeric_limits<int64_t>::min());
    BOO_CHECK(JsonValue(0x1p63).asInt64(7) == 7);
    BOO_CHECK(JsonValue(-1e50).asInt64(7) == 7);
    return true;
}

bool testProductionCueSheetsAndManifest() {
    using namespace boo;
    AssetManifest manifest{};
    ValidationReport manRep{};
    const auto manPath = resolveResourcePath("assets/manifest.json");
    BOO_CHECK(loadAssetManifestFromFile(manPath, manifest, manRep));
    BOO_CHECK(manRep.valid);

    const auto repoRoot = manPath.parent_path().parent_path();

    CueSheet fullSheet{};
    ValidationReport cueRep{};
    BOO_CHECK(loadCueSheetFromFile(resolveResourcePath("assets/cues/film_360s.json"), fullSheet, cueRep));
    validateCueSheetAgainstManifest(fullSheet, manifest, repoRoot, cueRep);
    BOO_CHECK(cueRep.valid);
    BOO_CHECK(fullSheet.scenes.size() == 7);
    BOO_CHECK(fullSheet.durationSamples == 17280000);
    BOO_CHECK(fullSheet.sampleRate == 48000);
    BOO_CHECK(!cueUsesM1Visuals(fullSheet));

    // Verify Milestone M1 60-second vertical slice cue sheet & manifest presets
    CueSheet m1Sheet{};
    ValidationReport m1Rep{};
    BOO_CHECK(loadCueSheetFromFile(resolveResourcePath("assets/cues/m1_taipei_60s.json"), m1Sheet, m1Rep));
    validateCueSheetAgainstManifest(m1Sheet, manifest, repoRoot, m1Rep);
    BOO_CHECK(m1Rep.valid);
    BOO_CHECK(m1Sheet.scenes.size() == 3);
    BOO_CHECK(m1Sheet.durationSamples == 2880000);
    BOO_CHECK(m1Sheet.sampleRate == 48000);
    BOO_CHECK(cueUsesM1Visuals(m1Sheet));
    BOO_CHECK(findSceneIndexAtSample(m1Sheet, 0) == 0);
    BOO_CHECK(findSceneIndexAtSample(m1Sheet, 959999) == 0);
    BOO_CHECK(findSceneIndexAtSample(m1Sheet, 960000) == 1);
    BOO_CHECK(findSceneIndexAtSample(m1Sheet, 1919999) == 1);
    BOO_CHECK(findSceneIndexAtSample(m1Sheet, 1920000) == 2);
    BOO_CHECK(findSceneIndexAtSample(m1Sheet, 2879999) == 2);
    BOO_CHECK(m1Sheet.scenes[2].revealId == "opening_scale_reveal");
    BOO_CHECK(m1Sheet.scenes[2].revealSample == 2160000);

    // Mixed M0/M1 scene sheet must NOT report cueUsesM1Visuals == true
    CueSheet mixedSheet = m1Sheet;
    mixedSheet.scenes[1].visualPreset = "enamel_monolith";
    BOO_CHECK(!cueUsesM1Visuals(mixedSheet));

    // Verify exact boundary lookup (left-inclusive, right-exclusive)
    BOO_CHECK(findSceneIndexAtSample(fullSheet, 0) == 0);
    BOO_CHECK(findSceneIndexAtSample(fullSheet, 2159999) == 0);
    BOO_CHECK(findSceneIndexAtSample(fullSheet, 2160000) == 1);
    BOO_CHECK(findSceneIndexAtSample(fullSheet, 17279999) == 6);

    SoloLoopRange rtRange{};
    BOO_CHECK(resolvePlaybackLoopRange(fullSheet, PlaybackMode::SoloRT, rtRange));
    BOO_CHECK(rtRange.startSample == 2160000 && rtRange.endSample == 4800000);

    const char* solos[] = {
        "assets/cues/solo_rt.json",
        "assets/cues/solo_tensor.json",
        "assets/cues/solo_npu.json",
        "assets/cues/solo_cuda.json"
    };
    for (const char* sp : solos) {
        CueSheet s{};
        ValidationReport sr{};
        BOO_CHECK(loadCueSheetFromFile(resolveResourcePath(sp), s, sr));
        validateCueSheetAgainstManifest(s, manifest, repoRoot, sr);
        BOO_CHECK(sr.valid);
    }
    return true;
}

bool testInvalidCueFixturesRejected() {
    using namespace boo;
    {
        CueSheet s{};
        ValidationReport r{};
        BOO_CHECK(!loadCueSheetFromFile(resolveResourcePath("tests/fixtures/invalid_gap.json"), s, r));
        BOO_CHECK(hasErrorCode(r, "TIMELINE_GAP"));
    }
    {
        CueSheet s{};
        ValidationReport r{};
        BOO_CHECK(!loadCueSheetFromFile(resolveResourcePath("tests/fixtures/invalid_overlap.json"), s, r));
        BOO_CHECK(hasErrorCode(r, "TIMELINE_OVERLAP"));
    }
    {
        CueSheet s{};
        ValidationReport r{};
        BOO_CHECK(!loadCueSheetFromFile(resolveResourcePath("tests/fixtures/invalid_duration.json"), s, r));
        BOO_CHECK(hasErrorCode(r, "FULL_FILM_DURATION_MISMATCH"));
    }
    return true;
}

bool testManifestProvenanceAndByteIntegrity() {
    using namespace boo;
    const auto source = std::filesystem::absolute(resolveResourcePath("assets/manifest.json"));
    const auto root = source.parent_path().parent_path();
    ValidationReport report;
    AssetManifest manifest;
    BOO_CHECK(loadAssetManifestFromFile(source, manifest, report));
    BOO_CHECK(manifest.schema == 2);
    const auto cue = std::find_if(manifest.assets.begin(), manifest.assets.end(),
        [](const AssetManifestEntry& entry) { return entry.id == "cue_film_360s"; });
    BOO_CHECK(cue != manifest.assets.end());
    BOO_CHECK(cue->license == "CC-BY-NC-4.0" && cue->attributionRequired);
    AssetManifest single;
    single.assets.push_back(*cue);
    verifyManifestAssetFiles(single, root, report);
    BOO_CHECK(report.valid);
    single.assets.front().sha256.assign(64, '0');
    verifyManifestAssetFiles(single, root, report);
    BOO_CHECK(hasErrorCode(report, "MANIFEST_SHA256_MISMATCH"));

    auto parsed = parseJsonFile(source);
    BOO_CHECK(parsed.ok);
    parsed.value["assets"].asArrayMut().front()["author"] = "";
    auto invalid = std::filesystem::temp_directory_path() /
        ("boo-invalid-provenance-" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()) + ".json");
    std::ofstream(invalid, std::ios::binary) << serializeJson(parsed.value);
    const bool accepted = loadAssetManifestFromFile(invalid, manifest, report);
    std::filesystem::remove(invalid);
    BOO_CHECK(!accepted && hasErrorCode(report, "MANIFEST_PROVENANCE_ERROR"));
    return true;
}

bool testTimelineClockArithmeticAndFailover() {
    using namespace boo;
    BOO_CHECK(std::abs(TimelineClock::samplesToSeconds(17280000, 48000) - 360.0) < 1e-9);
    BOO_CHECK(TimelineClock::secondsToSamples(360.0, 48000) == 17280000);
    BOO_CHECK(TimelineClock::formatTimecode(0, 48000) == "00:00.000");
    BOO_CHECK(TimelineClock::formatTimecode(1728000, 48000) == "00:36.000");
    BOO_CHECK(TimelineClock::formatTimecode(17280000, 48000) == "06:00.000");

    int64_t fakeAudioSamples = 0;
    bool audioAlive = true;
    int64_t fakeMonoTicks = 1000000; // 1.0s at 1 MHz

    TimelineClock clk;
    clk.configure(48000, 17280000);
    clk.setCustomMonotonicSource([&]() { return fakeMonoTicks; }, 1000000);
    clk.setAudioSampleReader([&](int64_t& out) {
        if (!audioAlive) return false;
        out = fakeAudioSamples;
        return true;
    });

    clk.start(true, false);
    BOO_CHECK(clk.source() == ClockSource::AudioSampleClock);

    // Advance 1.5 seconds via audio sample counter
    fakeAudioSamples += 72000;
    fakeMonoTicks += 1500000;
    auto snap1 = clk.tickFrame();
    BOO_CHECK(snap1.samplePosition == 72000);
    BOO_CHECK(std::abs(snap1.filmTimeSeconds - 1.5) < 1e-6);
    // Stall clamp check: 1.5s wall jump must clamp dtSeconds to 0.100s
    BOO_CHECK(std::abs(snap1.dtSeconds - TimelineClock::kMaxClampedDtSec) < 1e-6);

    // Simulate sudden audio endpoint drop mid-show -> must preserve exact 72,000 sample position!
    audioAlive = false;
    auto snapDrop = clk.tickFrame();
    BOO_CHECK(snapDrop.source == ClockSource::SilentMonotonicClock);
    BOO_CHECK(snapDrop.samplePosition == 72000);

    // Advance 0.5 seconds on monotonic QPC fallback clock -> 72,000 + 24,000 = 96,000 samples
    fakeMonoTicks += 500000;
    auto snapMono = clk.tickFrame();
    BOO_CHECK(snapMono.samplePosition == 96000);

    // Test pause & resume without drift
    clk.pause();
    fakeMonoTicks += 2000000;
    auto snapPaused = clk.tickFrame();
    BOO_CHECK(snapPaused.samplePosition == 96000);
    clk.resume();
    fakeMonoTicks += 250000;
    auto snapResumed = clk.tickFrame();
    BOO_CHECK(snapResumed.samplePosition == 108000);

    // Test exact solo loop boundary wraparound [2160000, 2208000)
    clk.setLoopRange(2160000, 2208000);
    clk.setLoopEnabled(true);
    BOO_CHECK(clk.currentSample() == 2160000);
    fakeMonoTicks += 1250000; // +60,000 samples across a 48,000-sample loop -> wraps to 2160000 + 12000!
    auto snapLoop = clk.tickFrame();
    BOO_CHECK(snapLoop.loopedThisTick);
    BOO_CHECK(snapLoop.samplePosition == 2172000);
    BOO_CHECK(snapLoop.loopCount == 1);
    return true;
}

bool testPrecisionTransport() {
    using namespace boo;
    int64_t ticks = 0;
    TimelineClock clock;
    clock.configure(48000, 2880000);
    clock.setCustomMonotonicSource([&] { return ticks; }, 48000);
    clock.start(false, false);
    clock.stepFrame(1);
    BOO_CHECK(clock.currentSample() == 0);
    clock.pause();
    clock.stepFrame(-1);
    BOO_CHECK(clock.currentSample() == 0);
    clock.stepFrame(1);
    BOO_CHECK(clock.currentSample() == 800);
    clock.stepFrame(-1);
    BOO_CHECK(clock.currentSample() == 0);
    clock.seekRelativeSeconds(2);
    BOO_CHECK(clock.currentSample() == 96000);
    clock.seekRelativeSeconds(10);
    BOO_CHECK(clock.currentSample() == 576000);
    clock.seekRelativeSeconds(-10);
    clock.seekRelativeSeconds(-2);
    BOO_CHECK(clock.currentSample() == 0);
    clock.seekToSeconds(43);
    BOO_CHECK(clock.currentSample() == 2064000);
    clock.seekToSample(2880000);
    clock.stepFrame(1);
    BOO_CHECK(clock.currentSample() == 2880000);
    ticks += 48000;
    BOO_CHECK(clock.tickFrame().samplePosition == 2880000);
    BOO_CHECK(clock.state() == TransportState::Paused);
    return true;
}

// A Solo plays one act in a loop. Nothing the viewer does inside it may show another act.
bool testSoloTransportStaysInItsRange() {
    using namespace boo;
    constexpr int64_t kFrame = 800;
    // The ranges the player uses: five from the film's cue sheet, and the Codec Solo at 245 to 275 s.
    CueSheet sheet;
    ValidationReport report;
    BOO_CHECK(loadCueSheetFromFile(resolveResourcePath("assets/cues/film_360s.json"), sheet, report));
    std::vector<std::pair<int64_t, int64_t>> ranges{{245 * 48000, 275 * 48000}};
    for (const PlaybackMode mode : {PlaybackMode::SoloRT, PlaybackMode::SoloTensor, PlaybackMode::SoloNPU,
                                    PlaybackMode::SoloCUDA, PlaybackMode::FinaleLoop}) {
        SoloLoopRange range;
        BOO_CHECK(resolvePlaybackLoopRange(sheet, mode, range));
        ranges.emplace_back(range.startSample, range.endSample);
    }
    const auto npu = ranges[3];
    BOO_CHECK(ranges.back().second == TimelineClock::kFullFilmSamples); // One ends with the film.
    for (const auto& [start, end] : ranges) {
        for (const bool paused : {true, false}) {
            int64_t ticks = 0;
            TimelineClock clock;
            clock.configure(48000, TimelineClock::kFullFilmSamples);
            clock.setCustomMonotonicSource([&] { return ticks; }, 48000);
            clock.start(false, false);
            if (paused) clock.pause();
            clock.setLoopRange(start, end);
            clock.setLoopEnabled(true);
            const auto inside = [&] { return clock.currentSample() >= start && clock.currentSample() < end; };

            for (const int seconds : {-2, -10}) {
                clock.seekToSample(start);
                clock.seekRelativeSeconds(seconds);
                BOO_CHECK(clock.currentSample() == start);
                ticks += kFrame;
                BOO_CHECK(clock.tickFrame().samplePosition == (paused ? start : start + kFrame));
            }
            for (const int seconds : {2, 10}) {
                clock.seekToSample(end - kFrame);
                clock.seekRelativeSeconds(seconds);
                BOO_CHECK(clock.currentSample() == end - kFrame);
            }
            clock.seekToSample(start + 48000);
            clock.seekRelativeSeconds(2);
            BOO_CHECK(clock.currentSample() == start + 3 * 48000); // Ordinary jogs are untouched.

            clock.pause();
            clock.seekToSample(start);
            clock.stepFrame(-1);
            BOO_CHECK(clock.currentSample() == start);
            clock.stepFrame(1);
            BOO_CHECK(clock.currentSample() == start + kFrame);
            clock.seekToSample(end - kFrame);
            clock.stepFrame(1);
            BOO_CHECK(clock.currentSample() == end - kFrame);
            clock.resume();
            ticks += kFrame;
            const auto wrapped = clock.tickFrame();
            BOO_CHECK(wrapped.loopedThisTick && wrapped.samplePosition == start);

            // With looping switched off the solo stops on its own last frame, never on the next act's first.
            clock.setLoopEnabled(false);
            ticks += end - start + 48000;
            BOO_CHECK(clock.tickFrame().endedThisTick);
            BOO_CHECK(clock.state() == TransportState::Ended && inside());
            BOO_CHECK(clock.currentSample() == end - kFrame);
            // Playing on starts over, and says so: the picture's history belongs to the end of the act.
            clock.resume();
            const auto again = clock.tickFrame();
            BOO_CHECK(again.samplePosition == start && again.state == TransportState::Seeking);
            BOO_CHECK(clock.tickFrame().state == TransportState::Playing);

            // A jump that names a film time leaves the solo first, and then lands where it says.
            clock.clearLoopRange();
            clock.seekToSeconds(338.0);
            BOO_CHECK(clock.currentSample() == 16224000);

            // A picture already closer to the end than that last frame stays: nothing here moves it back.
            const int64_t late = end - kFrame / 2;
            clock.setLoopRange(start, end);
            clock.setLoopEnabled(false);
            clock.seekToSample(late);
            clock.pause();
            clock.stepFrame(1);
            BOO_CHECK(clock.currentSample() == late);
            clock.seekRelativeSeconds(2);
            BOO_CHECK(clock.currentSample() == late);
            clock.resume();
            ticks += kFrame;
            BOO_CHECK(clock.tickFrame().endedThisTick);
            BOO_CHECK(clock.state() == TransportState::Ended && clock.currentSample() == late && inside());

            // Leaving the NPU view puts an ended solo back where it stopped. Looping armed since then waits for Play.
            clock.setLoopRange(npu.first, npu.second);
            clock.seekToSample(npu.first);
            clock.setLoopRange(start, end);
            clock.setLoopEnabled(true);
            clock.restoreEnded(late);
            BOO_CHECK(clock.state() == TransportState::Ended && clock.loopEnabled() && clock.currentSample() == late);
            ticks += 48000;
            BOO_CHECK(!clock.tickFrame().loopedThisTick);
            BOO_CHECK(clock.state() == TransportState::Ended && clock.currentSample() == late);
            clock.resume();
            BOO_CHECK(clock.state() == TransportState::Loop && clock.tickFrame().samplePosition == start);
        }
    }
    // The whole film still ends on its closing sample.
    int64_t ticks = 0;
    TimelineClock film;
    film.configure(48000, TimelineClock::kFullFilmSamples);
    film.setCustomMonotonicSource([&] { return ticks; }, 48000);
    film.start(false, false);
    film.seekToSample(TimelineClock::kFullFilmSamples - kFrame);
    ticks += 2 * kFrame;
    BOO_CHECK(film.tickFrame().endedThisTick);
    BOO_CHECK(film.currentSample() == TimelineClock::kFullFilmSamples && film.activeStartSample() == 0);
    return true;
}

bool testQualityLadderHysteresisAndVramPressure() {
    using namespace boo;
    QualityLadder ladder(QualityPresetId::Showcase, 10);
    const uint64_t cap = 12ULL << 30;
    const uint64_t normalVram = 2ULL << 30;

    // Tiered Showcase threshold is 33 ms: sustained 30 ms must NOT step down Showcase!
    for (int i = 0; i < 30; ++i) ladder.pushFrameSample(30.0, normalVram, cap, false);
    BOO_CHECK(ladder.currentPreset() == QualityPresetId::Showcase);
    BOO_CHECK(!ladder.isStabilized());

    // 1 single window > 33 ms should NOT step down yet (requires 2 consecutive windows)
    for (int i = 0; i < 10; ++i) ladder.pushFrameSample(36.0, normalVram, cap, false);
    BOO_CHECK(ladder.currentPreset() == QualityPresetId::Showcase);

    // 2nd consecutive window > 33 ms -> steps down to Balanced and marks stabilized
    for (int i = 0; i < 10; ++i) ladder.pushFrameSample(36.0, normalVram, cap, false);
    BOO_CHECK(ladder.currentPreset() == QualityPresetId::Balanced);
    BOO_CHECK(ladder.isStabilized());
    BOO_CHECK(ladder.lastChange().cause == QualityChangeCause::SlowFrames);
    BOO_CHECK(ladder.lastChange().p50Ms > 34.0 && ladder.lastChange().p95Ms > 34.0);

    // Tiered Balanced threshold is 30 ms: sustained 28 ms stays on Balanced (preserves DXR)
    for (int i = 0; i < 30; ++i) ladder.pushFrameSample(28.0, normalVram, cap, false);
    BOO_CHECK(ladder.currentPreset() == QualityPresetId::Balanced);

    // Immediate VRAM pressure (> cap) sheds immediately to Safe even with fast GPU frame time!
    ladder.pushFrameSample(4.0, 13ULL << 30, cap, false);
    BOO_CHECK(ladder.currentPreset() == QualityPresetId::Safe);
    BOO_CHECK(ladder.isStabilized());
    BOO_CHECK(ladder.memoryPressureActive());
    BOO_CHECK(ladder.lastChange().cause == QualityChangeCause::MemoryPressure);
    BOO_CHECK(ladder.lastChange().usageBytes == (13ULL << 30));

    // Sustained headroom (3 windows < 11.5 ms) upgrades ONLY when atSafeSceneCut == true
    for (int w = 0; w < 3; ++w) {
        for (int i = 0; i < 9; ++i) ladder.pushFrameSample(5.0, normalVram, cap, false);
        ladder.pushFrameSample(5.0, normalVram, cap, w == 2); // Safe cut at end of 3rd window
    }
    BOO_CHECK(ladder.currentPreset() == QualityPresetId::Balanced);
    BOO_CHECK(ladder.upgradeCount() == 1);
    // Explicit user selection clears stabilized state
    ladder.setPreset(QualityPresetId::Balanced, QualityChangeCause::Explicit);
    BOO_CHECK(!ladder.isStabilized());

    // Tiered Experimental4K threshold is 42 ms: 38 ms holds 4K, 44 ms x 2 windows steps down
    QualityLadder uhd(QualityPresetId::Experimental4K, 10);
    for (int i = 0; i < 30; ++i) uhd.pushFrameSample(38.0, normalVram, cap, false);
    BOO_CHECK(uhd.currentPreset() == QualityPresetId::Experimental4K);
    for (int i = 0; i < 20; ++i) uhd.pushFrameSample(44.0, normalVram, cap, false);
    BOO_CHECK(uhd.currentPreset() == QualityPresetId::Showcase);
    BOO_CHECK(uhd.isStabilized());

    // Discrete-GPU --lock-quality disables SlowFrames & SustainedHeadroom, but ALWAYS keeps MemoryPressure armed
    QualityLadder locked(QualityPresetId::Showcase, 10);
    locked.setSlowFrameDowngrades(false);
    BOO_CHECK(locked.slowFrameDowngradesLocked());
    for (int i = 0; i < 40; ++i) locked.pushFrameSample(50.0, normalVram, cap, false);
    BOO_CHECK(locked.currentPreset() == QualityPresetId::Showcase);
    locked.pushFrameSample(4.0, 13ULL << 30, cap, false);
    BOO_CHECK(locked.currentPreset() == QualityPresetId::Balanced);
    BOO_CHECK(locked.isStabilized());
    BOO_CHECK(locked.lastChange().cause == QualityChangeCause::MemoryPressure);
    // Locked discrete GPU also skips SustainedHeadroom auto-upgrade
    for (int i = 0; i < 40; ++i) locked.pushFrameSample(5.0, normalVram, cap, true);
    BOO_CHECK(locked.currentPreset() == QualityPresetId::Balanced);

    // Integrated GPU ignores --lock-quality AND keeps the 18 ms EmergencyWallTime threshold on Balanced+
    QualityLadder igpuLocked(QualityPresetId::Balanced, 10);
    igpuLocked.setIntegratedGraphics(true);
    igpuLocked.setSlowFrameDowngrades(false);
    BOO_CHECK(!igpuLocked.slowFrameDowngradesLocked());
    // 22 ms exceeds legacy 18 ms emergency guard (>2 s accumulated) even though Balanced SlowFrames is 30 ms
    for (int i = 0; i < 4; ++i) igpuLocked.pushFrameSample(22.0, normalVram, cap, false, 0.6f);
    BOO_CHECK(igpuLocked.currentPreset() == QualityPresetId::Safe);
    BOO_CHECK(igpuLocked.lastChange().cause == QualityChangeCause::EmergencyWallTime);
    return true;
}

bool testLiteStartupAndLadder() {
    using namespace boo;
    constexpr uint64_t GiB = 1024ULL * 1024ULL * 1024ULL;
    BOO_CHECK(isIntelGen9Gpu(0x8086u, 0x5917u));
    BOO_CHECK(isIntelGen9Gpu(0x8086u, 0x1902u));
    constexpr uint32_t addedGen9Ids[] = {
        0x190A, 0x190E, 0x1913, 0x1915, 0x1917, 0x191A, 0x192A,
        0x5908, 0x590A, 0x590E, 0x5913, 0x5915, 0x591A, 0x593B,
        0x3E9C, 0x3EA9, 0x9BA2, 0x9BC2
    };
    for (const auto id : addedGen9Ids) BOO_CHECK(isIntelGen9Gpu(0x8086u, id));
    BOO_CHECK(isIntelGen9Gpu(0x8086u, 0x9B41u));
    BOO_CHECK(!isIntelGen9Gpu(0x8086u, 0x9A49u)); // Iris Xe
    BOO_CHECK(!isIntelGen9Gpu(0x10DEu, 0x5917u));
    BOO_CHECK(!isIntelGen9Gpu(0x8086u, 0x59FFu)); // not an enumerated device
    BOO_CHECK(selectStartupPreset(QualityPresetId::Balanced, false, true, false, 0x8086u, 0x5917u, 16 * GiB, 4 * GiB) == QualityPresetId::Lite);
    BOO_CHECK(selectStartupPreset(QualityPresetId::Balanced, false, true, false, 0x8086u, 0x9A49u, 16 * GiB, 4 * GiB) == QualityPresetId::Safe);
    BOO_CHECK(selectStartupPreset(QualityPresetId::Balanced, false, true, false, 0x8086u, 0x9A49u, 8 * GiB, 4 * GiB) == QualityPresetId::Lite);
    BOO_CHECK(selectStartupPreset(QualityPresetId::Balanced, false, true, false, 0x8086u, 0x9A49u, 16 * GiB, 3 * GiB - 1) == QualityPresetId::Lite);
    BOO_CHECK(selectStartupPreset(QualityPresetId::Balanced, false, true, false, 0x8086u, 0x9A49u, 16 * GiB, 3 * GiB) == QualityPresetId::Safe);
    BOO_CHECK(selectStartupPreset(QualityPresetId::Balanced, false, true, false, 0x8086u, 0x9A49u, 0, 0) == QualityPresetId::Safe);
    BOO_CHECK(selectStartupPreset(QualityPresetId::Balanced, false, false, false, 0x10DEu, 0x2C02u, 8 * GiB, 2 * GiB) == QualityPresetId::Balanced);
    BOO_CHECK(selectStartupPreset(QualityPresetId::Lite, false, true, false, 0x8086u, 0x9A49u, 16 * GiB, 4 * GiB) == QualityPresetId::Lite);
    BOO_CHECK(selectStartupPreset(QualityPresetId::Showcase, true, true, false, 0x8086u, 0x5917u, 8 * GiB, 2 * GiB) == QualityPresetId::Showcase);
    BOO_CHECK(selectStartupPreset(QualityPresetId::Balanced, false, false, true, 0u, 0u, 8 * GiB, 2 * GiB) == QualityPresetId::Lite);
    BOO_CHECK(std::string(startupPresetReason(QualityPresetId::Showcase, true, true, false, 0x8086u, 0x5917u, 8 * GiB, 2 * GiB)) == "explicit");
    BOO_CHECK(std::string(startupPresetReason(QualityPresetId::Balanced, false, false, true, 0u, 0u, 8 * GiB, 2 * GiB)) == "WARP");
    BOO_CHECK(std::string(startupPresetReason(QualityPresetId::Balanced, false, true, false, 0x8086u, 0x5917u, 16 * GiB, 4 * GiB)) == "Gen9");
    BOO_CHECK(std::string(startupPresetReason(QualityPresetId::Balanced, false, true, false, 0x8086u, 0x9A49u, 8 * GiB, 4 * GiB)) == "low RAM");
    BOO_CHECK(std::string(startupPresetReason(QualityPresetId::Balanced, false, true, false, 0x8086u, 0x9A49u, 16 * GiB, 2 * GiB)) == "low budget");
    BOO_CHECK(std::string(startupPresetReason(QualityPresetId::Balanced, false, false, false, 0x10DEu, 0x2C02u, 16 * GiB, 8 * GiB)) == "default");
    QualityPresetId parsed{};
    BOO_CHECK(parseQualityPreset("lite", parsed) && parsed == QualityPresetId::Lite);
    QualityLadder ladder(QualityPresetId::Safe, 60);
    ladder.setIntegratedGraphics(true);
    for (int i = 0; i < 120; ++i) ladder.pushFrameSample(45.0f, 0, 0, true);
    BOO_CHECK(ladder.currentPreset() == QualityPresetId::Lite);
    for (int i = 0; i < 299; ++i) ladder.pushFrameSample(10.0f, 0, 0, true, 0.02f);
    BOO_CHECK(ladder.currentPreset() == QualityPresetId::Lite);
    ladder.pushFrameSample(10.0f, 0, 0, true, 0.02f);
    BOO_CHECK(ladder.currentPreset() == QualityPresetId::Safe);
    QualityLadder offWindowCut(QualityPresetId::Lite, 60);
    offWindowCut.setIntegratedGraphics(true);
    for (int i = 0; i < 300; ++i) offWindowCut.pushFrameSample(10.0f, 0, 0, false, 0.02f);
    for (int i = 0; i < 3; ++i) offWindowCut.pushFrameSample(30.0f, 0, 0, false);
    offWindowCut.pushFrameSample(30.0f, 0, 0, true);
    BOO_CHECK(offWindowCut.currentPreset() == QualityPresetId::Lite); // cut is no longer fast
    for (int i = 0; i < 360; ++i) offWindowCut.pushFrameSample(10.0f, 0, 0, false, 0.02f);
    offWindowCut.pushFrameSample(10.0f, 0, 0, true, 0.02f); // not aligned to an evaluation
    BOO_CHECK(offWindowCut.currentPreset() == QualityPresetId::Safe);
    QualityLadder veryFast(QualityPresetId::Lite, 60);
    veryFast.setIntegratedGraphics(true);
    for (int i = 0; i < 300; ++i) veryFast.pushFrameSample(1.0f, 0, 0, true, 0.001f);
    BOO_CHECK(veryFast.currentPreset() == QualityPresetId::Lite); // 300 frames are not five seconds
    for (int i = 0; i < 240; ++i) veryFast.pushFrameSample(1.0f, 0, 0, true, 0.02f);
    BOO_CHECK(veryFast.currentPreset() == QualityPresetId::Safe);
    // The final safety rung needs two sustained windows above 55 ms, and
    // changes the actual requested canvas without adding a selectable preset.
    QualityLadder emergency(QualityPresetId::Lite, 10);
    for (int i = 0; i < 20; ++i) emergency.pushFrameSample(54.0, 0, 0, false);
    BOO_CHECK(!emergency.safetyResolutionActive());
    for (int i = 0; i < 20; ++i) emergency.pushFrameSample(56.0, 0, 0, false);
    BOO_CHECK(emergency.safetyResolutionActive());
    QualityPresetSpec liteSpec{};
    liteSpec.id = QualityPresetId::Lite;
    liteSpec.renderWidth = 960;
    liteSpec.renderHeight = 540;
    const auto emergencySpec = emergency.effectiveSpec(liteSpec);
    BOO_CHECK(emergencySpec.renderWidth == 640 && emergencySpec.renderHeight == 360);
    for (int i = 0; i < 100; ++i) emergency.pushFrameSample(1.0, 0, 0, true);
    BOO_CHECK(emergency.safetyResolutionActive());
    QualityLadder pressuredLite(QualityPresetId::Lite, 10);
    for (int i = 0; i < 20; ++i) pressuredLite.pushFrameSample(101.0, 2, 1, true);
    BOO_CHECK(pressuredLite.memoryPressureActive());
    BOO_CHECK(pressuredLite.safetyResolutionActive());
    QualityLadder pressuredFast(QualityPresetId::Lite, 10);
    for (int i = 0; i < 100; ++i) pressuredFast.pushFrameSample(1.0, 2, 1, true);
    BOO_CHECK(pressuredFast.memoryPressureActive());
    BOO_CHECK(pressuredFast.currentPreset() == QualityPresetId::Lite);
    BOO_CHECK(!pressuredFast.safetyResolutionActive());
    emergency.setPreset(QualityPresetId::Lite);
    BOO_CHECK(!emergency.safetyResolutionActive());
    BOO_CHECK(emergency.effectiveSpec(liteSpec).renderWidth == 960);

    // Emergency wall-time rules bypass the normal 60-frame/two-window delay.
    QualityLadder verySlow(QualityPresetId::Safe, 60);
    verySlow.setIntegratedGraphics(true);
    verySlow.pushFrameSample(450.0, 0, 0, false, 0.45f);
    BOO_CHECK(verySlow.currentPreset() == QualityPresetId::Safe);
    verySlow.pushFrameSample(450.0, 0, 0, false, 0.45f);
    BOO_CHECK(verySlow.currentPreset() == QualityPresetId::Lite);
    verySlow.pushFrameSample(450.0, 0, 0, false, 0.45f);
    BOO_CHECK(!verySlow.safetyResolutionActive());
    verySlow.pushFrameSample(450.0, 0, 0, false, 0.45f);
    BOO_CHECK(verySlow.safetyResolutionActive());
    const uint64_t floorSerial = verySlow.lastChange().serial;
    verySlow.pushFrameSample(450.0, 0, 0, false, 0.45f);
    verySlow.pushFrameSample(450.0, 0, 0, false, 0.45f);
    BOO_CHECK(verySlow.lastChange().serial == floorSerial);
    BOO_CHECK(verySlow.recentStats().sampleCount == 2); // Only frames recorded at the final rung.

    QualityLadder wallSlow(QualityPresetId::Safe, 60);
    wallSlow.setIntegratedGraphics(true);
    for (int i = 0; i < 3; ++i) wallSlow.pushFrameSample(50.0, 0, 0, false, 0.51f);
    BOO_CHECK(wallSlow.currentPreset() == QualityPresetId::Safe);
    wallSlow.pushFrameSample(50.0, 0, 0, false, 0.51f);
    BOO_CHECK(wallSlow.currentPreset() == QualityPresetId::Lite);
    QualityLadder acrossWindow(QualityPresetId::Safe, 8);
    acrossWindow.setIntegratedGraphics(true);
    for (int i = 0; i < 6; ++i) acrossWindow.pushFrameSample(10.0, 0, 0);
    for (int i = 0; i < 4; ++i) acrossWindow.pushFrameSample(50.0, 0, 0, false, 0.51f);
    BOO_CHECK(acrossWindow.lastChange().cause == QualityChangeCause::EmergencyWallTime);

    QualityLadder intermittent(QualityPresetId::Safe, 60);
    intermittent.setIntegratedGraphics(true);
    for (int i = 0; i < 4; ++i) {
        intermittent.pushFrameSample(180.0, 0, 0, false, 0.75f);
        intermittent.pushFrameSample(10.0, 0, 0);
    }
    BOO_CHECK(intermittent.currentPreset() == QualityPresetId::Safe);
    // A discrete GPU's slow first frames (shader warm-up) do not trigger the emergency rule.
    QualityLadder discrete(QualityPresetId::Showcase, 60);
    discrete.pushFrameSample(450.0, 0, 0, false, 0.45f);
    discrete.pushFrameSample(450.0, 0, 0, false, 0.45f);
    BOO_CHECK(discrete.currentPreset() == QualityPresetId::Showcase);
    for (int i = 0; i < 120; ++i) discrete.pushFrameSample(450.0, 0, 0, false, 0.45f, 0, false);
    BOO_CHECK(discrete.currentPreset() == QualityPresetId::Showcase);
    BOO_CHECK(discrete.recentStats().sampleCount == 2);
    discrete.pushFrameSample(450.0, 900, 850, false, 0.45f, 1000, false);
    BOO_CHECK(discrete.lastChange().cause == QualityChangeCause::MemoryPressure);
    BOO_CHECK(discrete.lastChange().budgetBytes == 1000);
    BOO_CHECK(discrete.recentStats().sampleCount == 0);
    // One isolated hitch, even a multi-second one, never trips the emergency rule.
    QualityLadder spike(QualityPresetId::Safe, 60);
    spike.setIntegratedGraphics(true);
    spike.pushFrameSample(1477.0, 0, 0, false, 1.5f);
    for (int i = 0; i < 5; ++i) spike.pushFrameSample(10.0, 0, 0, false, 0.016f);
    BOO_CHECK(spike.currentPreset() == QualityPresetId::Safe);
    QualityLadder hitch(QualityPresetId::Safe, 60);
    hitch.setIntegratedGraphics(true);
    hitch.pushFrameSample(3000.0, 0, 0, false, 3.0f); // one 3 s frame counts for at most 1 s of the 2 s limit
    BOO_CHECK(hitch.currentPreset() == QualityPresetId::Safe);
    // A repeated (stale) measurement is not a new frame and is not counted.
    QualityLadder stale(QualityPresetId::Safe, 60);
    stale.setIntegratedGraphics(true);
    stale.pushFrameSample(450.0, 0, 0, false, 0.45f, 0, true);
    for (int i = 0; i < 20; ++i) stale.pushFrameSample(450.0, 0, 0, false, 0.45f, 0, false);
    BOO_CHECK(stale.currentPreset() == QualityPresetId::Safe);
    stale.pushFrameSample(450.0, 0, 0, false, 0.45f, 0, true);
    BOO_CHECK(stale.currentPreset() == QualityPresetId::Lite);

    QualityLadder capped(QualityPresetId::Safe, 10);
    capped.setIntegratedGraphics(true);
    for (int i = 0; i < 400; ++i) capped.pushFrameSample(1.0, 0, 0, true, 0.02f);
    BOO_CHECK(capped.currentPreset() == QualityPresetId::Safe);
    QualityLadder failedUpgrade(QualityPresetId::Lite, 10);
    for (int i = 0; i < 30; ++i) failedUpgrade.pushFrameSample(1.0, 0, 0, true);
    BOO_CHECK(failedUpgrade.currentPreset() == QualityPresetId::Safe);
    for (int i = 0; i < 20; ++i) failedUpgrade.pushFrameSample(50.0, 0, 0, true);
    BOO_CHECK(failedUpgrade.currentPreset() == QualityPresetId::Lite);
    for (int i = 0; i < 100; ++i) failedUpgrade.pushFrameSample(1.0, 0, 0, true);
    BOO_CHECK(failedUpgrade.currentPreset() == QualityPresetId::Lite);
    failedUpgrade.setPreset(QualityPresetId::Lite);
    for (int i = 0; i < 30; ++i) failedUpgrade.pushFrameSample(1.0, 0, 0, true);
    BOO_CHECK(failedUpgrade.currentPreset() == QualityPresetId::Safe);

    QualityPresetSpec unsafe{};
    unsafe.id = QualityPresetId::Lite;
    const auto safeSpec = findQualityPresetSpec({unsafe}, QualityPresetId::Lite);
    BOO_CHECK(!safeSpec.allowDxr && !safeSpec.allowCuda && !safeSpec.allowTensor && !safeSpec.allowNpu);
    const auto missingSafe = findQualityPresetSpec({unsafe}, QualityPresetId::Safe);
    BOO_CHECK(missingSafe.id == QualityPresetId::Safe && missingSafe.renderWidth == 1280u && missingSafe.renderHeight == 720u);
    BOO_CHECK(!missingSafe.allowDxr && !missingSafe.allowCuda && !missingSafe.allowTensor && !missingSafe.allowNpu);
    return true;
}

class MockEffect final : public boo::IEffect {
public:
    MockEffect(const char* nm, bool failInit, int* renderCounter)
        : name_(nm), failInit_(failInit), counter_(renderCounter) {}
    const char* name() const noexcept override { return name_; }
    boo::HardwareResult probeAndInitialize() override {
        boo::HardwareResult r{};
        r.engine = boo::EngineKind::RT;
        r.status = failInit_ ? boo::BackendStatus::Faulted : boo::BackendStatus::Substituted;
        r.humanReadableReason = failInit_ ? "Mock failure" : "Mock ready";
        return r;
    }
    void preload(double) override {}
    void resetTo(double) override {}
    void render(const boo::FrameContext&) override { ++(*counter_); }
    void shutdown() noexcept override {}

private:
    const char* name_;
    bool failInit_;
    int* counter_;
};

bool testFallbackOrchestratorFaultIsolation() {
    using namespace boo;
    int primRenders = 0;
    int fbRenders = 0;

    FallbackOrchestrator orch;
    HardwareResult npuState{};
    npuState.engine = EngineKind::NPU;
    npuState.status = BackendStatus::Substituted;
    npuState.humanReadableReason = "Scripted fallback";
    orch.registerEngineState(npuState);

    orch.setPrimaryAndFallbackEffects(
        std::make_unique<MockEffect>("PrimaryMock", false, &primRenders),
        std::make_unique<MockEffect>("FallbackMock", false, &fbRenders));
    orch.initializeEffects(false);
    BOO_CHECK(!orch.isUsingFallbackEffect());

    FrameContext ctx{};
    orch.renderFrame(ctx, false);
    BOO_CHECK(primRenders == 1 && fbRenders == 0);

    // Inject runtime fault on primary -> must catch, switch to fallback, and render fallback this frame!
    orch.renderFrame(ctx, true);
    BOO_CHECK(orch.isUsingFallbackEffect());
    BOO_CHECK(orch.faultCount() == 1);
    BOO_CHECK(fbRenders == 1);

    // Verify scene boundary toast does not duplicate across repeated scene boundaries
    orch.onSceneBoundary(1, 45.0);
    const size_t toastCountAfterFirst = orch.toasts().size();
    orch.onSceneBoundary(2, 100.0);
    BOO_CHECK(orch.toasts().size() == toastCountAfterFirst);

    orch.shutdown();
    return true;
}

bool testScriptedDirectorDeterminismAndBounds() {
    using namespace boo;
    ScriptedDirector d1, d2;
    d1.reset(266203);
    d2.reset(266203);

    SceneCue cue{};
    cue.sceneId = "madame_n";
    cue.allowDirectorModulation = true;

    for (int step = 0; step < 30; ++step) {
        FrameContext ctx{};
        ctx.samplePosition = step * 8000;
        ctx.filmTimeSeconds = static_cast<double>(ctx.samplePosition) / 48000.0;
        ctx.dtSeconds = 8000.0 / 48000.0;
        ctx.actIndex = 3;
        ctx.actProgress = static_cast<float>(step) / 30.0f;
        ctx.audioEnvelope = 0.5f;

        const auto m1 = d1.evaluate(ctx, &cue);
        const auto m2 = d2.evaluate(ctx, &cue);
        BOO_CHECK(m1.category == m2.category);
        BOO_CHECK(std::abs(m1.bloomStrength - m2.bloomStrength) < 1e-6f);
        BOO_CHECK(m1.bloomStrength >= 0.0f && m1.bloomStrength <= 1.0f);
        BOO_CHECK(m1.irisAngle >= 0.0f && m1.irisAngle <= 1.0f);
        BOO_CHECK(m1.lightTension >= 0.0f && m1.lightTension <= 1.0f);
        BOO_CHECK(m1.spectralShift >= 0.0f && m1.spectralShift <= 1.0f);
        BOO_CHECK(m1.cutAccent >= 0.0f && m1.cutAccent <= 1.0f);
        BOO_CHECK(m1.isScriptedFallback);
    }
    return true;
}

bool testBenchmarkFileExports() {
    using namespace boo;
    const auto dir = std::filesystem::temp_directory_path() /
        ("boo-report-" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
    const auto json = dir / "report.json";
    const auto csv = dir / "report.csv";
    BenchmarkSuiteReport report{};
    auto& entry = report.entries.emplace_back();
    entry.backendName = "Adapter \"A\", primary";
    entry.primaryScore = 1.23456789;
    BOO_CHECK(exportBenchmarkJson(json, report));
    BOO_CHECK(exportBenchmarkCsv(csv, report));
    const auto data = parseJsonFile(json);
    BOO_CHECK(data.ok && data.value["benchmarks"].asArray().size() == 1);
    BOO_CHECK(data.value["benchmarks"].asArray()[0]["primary_score"].asNumber() == entry.primaryScore);
    {
        std::ifstream file(csv);
        const std::string text((std::istreambuf_iterator<char>(file)), {});
        BOO_CHECK(text.find("\"Adapter \"\"A\"\", primary\"") != std::string::npos);
    }
    std::string error;
    BOO_CHECK(!exportBenchmarkCsv(dir, report, &error) && !error.empty());
    BOO_CHECK(std::filesystem::remove(json) && std::filesystem::remove(csv));
    BOO_CHECK(std::filesystem::is_empty(dir) && std::filesystem::remove(dir));
    return true;
}

bool testSettingsAndPathRedaction() {
    using namespace boo;
    BOO_CHECK(redactUserPath("C:\\Users\\alice\\Videos\\clip.mp4") == "<USER_HOME>/Videos/clip.mp4");
    BOO_CHECK(redactUserPath(R"(Failed "C:\Users\alice\a.txt" and "D:\USERS\bob\b.txt")") ==
              R"(Failed "<USER_HOME>/a.txt" and "<USER_HOME>/b.txt")");
    BOO_CHECK(redactUserPath("D:/boo-sah-sah/assets/cues/film_360s.json") == "D:/boo-sah-sah/assets/cues/film_360s.json");
    BOO_CHECK(nextRunLogFileName({"run-1.log", "run-9.log", "notes.txt", "run-bad.log"}) == "run-10.log");
    BOO_CHECK(nextRunLogFileName({}) == "run-1.log");
    BOO_CHECK(nextRunLogFileName({"run-18446744073709551615.log"}).empty());
    {
        const auto logDir = std::filesystem::temp_directory_path() /
            ("boo-log-test-" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
        std::error_code ec;
        std::filesystem::remove_all(logDir, ec);
        std::filesystem::create_directories(logDir, ec);
        for (const char* f : {"run-1.log", "run-2.log", "run-3.log", "run-4.log"}) {
            std::ofstream(logDir / f) << "log\n";
        }
        std::ofstream(logDir / std::wstring(L"\u65E5\u8A8C.txt")) << "note\n";
        const std::filesystem::path nextLog = prepareRunLogFile(logDir, 3);
        BOO_CHECK(nextLog.filename() == "run-5.log");
        BOO_CHECK(!std::filesystem::exists(logDir / "run-1.log", ec));
        BOO_CHECK(!std::filesystem::exists(logDir / "run-2.log", ec));
        BOO_CHECK(std::filesystem::exists(logDir / "run-3.log", ec));
        BOO_CHECK(std::filesystem::exists(logDir / "run-4.log", ec));
        BOO_CHECK(std::filesystem::exists(logDir / std::wstring(L"\u65E5\u8A8C.txt"), ec));
        std::filesystem::remove_all(logDir, ec);
    }

    AppSettings s{};
    BOO_CHECK(loadSettingsFromToml(resolveResourcePath("config/default.toml"), s));
    BOO_CHECK(s.width == 1920 && s.height == 1080);

    std::vector<std::string> cli = {
        "--preset", "safe",
        "--edition", "midnight",
        "--disable-rt",
        "--disable-npu",
        "--reduced-flash",
        "--legacy-m0-visual",
        "--simulate-video-budget-mb", "2560",
        "--duration-seconds", "5.5"
    };
    BOO_CHECK(parseCommandLineArgs(cli, s));
    BOO_CHECK(s.qualityPreset == QualityPresetId::Safe);
    BOO_CHECK(s.edition == Edition::Midnight);
    BOO_CHECK(s.disableRT && s.disableNPU && !s.disableCUDA);
    BOO_CHECK(s.reducedFlash && s.legacyM0Visual);
    BOO_CHECK(s.simulateVideoBudgetMb && *s.simulateVideoBudgetMb == 2560u);
    BOO_CHECK(std::abs(s.autoExitSeconds - 5.5) < 1e-6);
    AppSettings badBudget{};
    BOO_CHECK(!parseCommandLineArgs({"--simulate-video-budget-mb", "2GB"}, badBudget));
    BOO_CHECK(!parseCommandLineArgs({"--simulate-video-budget-mb", "0"}, badBudget));
    BOO_CHECK(!parseCommandLineArgs({"--simulate-video-budget-mb", "17592186044416"}, badBudget));
    AppSettings badDuration{};
    BOO_CHECK(!parseCommandLineArgs({"--duration-seconds", "inf"}, badDuration));
    BOO_CHECK(!parseCommandLineArgs({"--duration-seconds", "3sec"}, badDuration));
    BOO_CHECK(!parseCommandLineArgs({"--duration-seconds", "-1"}, badDuration));
    {
        AppSettings options{};
        std::string error;
        for (const char* option : {"--width", "--cue", "--config", "--media-input", "--vsync"}) {
            BOO_CHECK(!parseCommandLineArgs({option, "--no-activate"}, options, &error));
            BOO_CHECK(error == std::string("Missing argument after ") + option);
        }
        BOO_CHECK(!parseCommandLineArgs({"--log-file", "-h"}, options));
        BOO_CHECK(!parseCommandLineArgs({"--width", "1920px"}, options));
        BOO_CHECK(!parseCommandLineArgs({"--height", "4294967296"}, options));
        BOO_CHECK(!parseCommandLineArgs({"--vsync", "sometimes"}, options));
        BOO_CHECK(!parseCommandLineArgs({"--log-level", "loud"}, options));
        BOO_CHECK(!parseCommandLineArgs({"--start-seconds", "inf"}, options));
        BOO_CHECK(!parseCommandLineArgs({"--gpu-workout", "7x"}, options));
        BOO_CHECK(!parseCommandLineArgs({"--workout-floor-fps", "nan"}, options));
        BOO_CHECK(!parseCommandLineArgs({"--bench-iterations", "4.5"}, options));
        BOO_CHECK(parseCommandLineArgs({"--start-seconds", "-3", "--bench-iterations", "-1",
                                        "--width", "+1280", "--workout-floor-fps", "59.94",
                                        "--vsync", "off", "--no-activate"}, options));
        BOO_CHECK(options.startSeconds == 0 && options.benchIterations == 3 && options.width == 1280);
        BOO_CHECK(options.workoutFloorFps == 59.94f && !options.vsync && options.noActivateWindow);
        // A start time is turned into samples, so it is capped. A run may last longer than a day.
        BOO_CHECK(parseCommandLineArgs({"--start-seconds", "1e20", "--duration-seconds", "1e20"}, options));
        BOO_CHECK(options.startSeconds == 86400.0 && options.autoExitSeconds == 1e20);
        BOO_CHECK(TimelineClock::secondsToSamples(options.startSeconds, 48000) == 4147200000LL);
    }
    {
        const auto config = std::filesystem::temp_directory_path() /
            ("boo-options-" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()) + ".toml");
        AppSettings options{};
        options.width = 800;
        for (const char* invalid : {"missing equals", "camera_input = typo", "[audio]\nmaster_volume = nan",
                                    "[hardware]\ngpu_workout = 3x"}) {
            std::ofstream(config) << "[display]\nwidth = 640\n[media]\ncamera_input = true\n"
                                     "input_file = 'test.mp4'\n" << invalid << '\n';
            std::string error;
            const bool accepted = loadSettingsFromToml(config, options, &error);
            std::filesystem::remove(config);
            BOO_CHECK(!accepted && !error.empty());
            BOO_CHECK(!options.enableCameraInput && options.mediaInputPath.empty() && options.width == 800);
        }
        std::ofstream(config) << "[media]\ncamera_input = true\n[audio]\nmaster_volume = +1.25\n";
        const bool accepted = loadSettingsFromToml(config, options);
        std::filesystem::remove(config);
        BOO_CHECK(accepted && options.enableCameraInput && options.masterVolume == 1.0f && options.width == 800);
        // One misspelled switch is reported and skipped. The settings around it still count.
        std::ofstream(config) << "[display]\nreduced_motion = true\nvsync = \"yse\"\nreduced_flash = true\n"
                                 "[app]\nedition = \"midnigt\"\n";
        AppSettings kept{};
        std::string skipped;
        const bool loaded = loadSettingsFromToml(config, kept, &skipped);
        std::filesystem::remove(config);
        BOO_CHECK(loaded && skipped.find("display.vsync") != std::string::npos);
        BOO_CHECK(kept.motionScale == 0.35f && kept.reducedFlash && kept.vsync == AppSettings{}.vsync);
    }

    // Neural rendering: off by default so the film is untouched; each network and the solo view parse.
    AppSettings n{};
    BOO_CHECK(loadSettingsFromToml(resolveResourcePath("config/default.toml"), n));
    BOO_CHECK(!n.neural.enabled && n.neural.solo == NeuralSolo::None);
    BOO_CHECK(!n.neural.runs(NeuralFeature::Shading) && !n.neural.runs(NeuralFeature::RadianceCache));
    std::vector<std::string> neuralCli = {"--neural", "on", "--neural-textures", "off", "--neural-solo", "cache"};
    BOO_CHECK(parseCommandLineArgs(neuralCli, n));
    BOO_CHECK(n.neural.enabled && n.neural.shading && !n.neural.textures && n.neural.radianceCache);
    BOO_CHECK(n.neural.solo == NeuralSolo::RadianceCache);
    BOO_CHECK(!n.neural.runs(NeuralFeature::Textures) && n.neural.runs(NeuralFeature::RadianceCache));
    // Solo runs its network even with the suite switched off.
    NeuralRenderingControls soloOnly{};
    soloOnly.solo = NeuralSolo::Textures;
    BOO_CHECK(soloOnly.runs(NeuralFeature::Textures) && !soloOnly.runs(NeuralFeature::Shading));
    std::vector<std::string> badNeural = {"--neural-solo", "everything"};
    BOO_CHECK(!parseCommandLineArgs(badNeural, n));
    BOO_CHECK(n.neural.tensorCores);
    std::vector<std::string> coresCli = {"--neural-tensor-cores", "off", "--dashboard", "mini"};
    BOO_CHECK(parseCommandLineArgs(coresCli, n));
    BOO_CHECK(!n.neural.tensorCores && n.dashboardPanel == 1u);
    std::vector<std::string> badPanel = {"--dashboard", "tiny"};
    BOO_CHECK(!parseCommandLineArgs(badPanel, n));
    // GPU workout: off by default; level, formation and bird camera parse, and levels clamp to 0..10.
    BOO_CHECK(n.gpuWorkout == 0u && n.flockFormation == 0u && !n.birdCam);
    std::vector<std::string> workoutCli = {"--gpu-workout", "7", "--flock", "kettle", "--bird-cam"};
    BOO_CHECK(parseCommandLineArgs(workoutCli, n));
    BOO_CHECK(n.gpuWorkout == 7u && n.flockFormation == 5u && n.birdCam);
    std::vector<std::string> overCli = {"--gpu-workout", "99"};
    BOO_CHECK(parseCommandLineArgs(overCli, n) && n.gpuWorkout == 10u);
    // The workout's frame-rate floor: film speed unless told otherwise, 0 switches it off.
    BOO_CHECK(n.workoutFloorFps == 24.0f);
    std::vector<std::string> floorCli = {"--workout-floor-fps", "60"};
    BOO_CHECK(parseCommandLineArgs(floorCli, n) && n.workoutFloorFps == 60.0f);
    std::vector<std::string> noFloorCli = {"--workout-floor-fps", "0"};
    BOO_CHECK(parseCommandLineArgs(noFloorCli, n) && n.workoutFloorFps == 0.0f);
    std::vector<std::string> lowFloorCli = {"--workout-floor-fps", "3"};
    BOO_CHECK(parseCommandLineArgs(lowFloorCli, n) && n.workoutFloorFps == 10.0f);
    std::vector<std::string> badFloorCli = {"--workout-floor-fps", "fast"};
    BOO_CHECK(!parseCommandLineArgs(badFloorCli, n));
    std::vector<std::string> badFlock = {"--flock", "murmuration"};
    BOO_CHECK(!parseCommandLineArgs(badFlock, n));

    // Test rig: every GPU feature on, including all three neural networks.
    AppSettings rig{};
    rig.disableCUDA = true;
    std::vector<std::string> rigCli = {"--test-rig"};
    BOO_CHECK(parseCommandLineArgs(rigCli, rig));
    BOO_CHECK(!rig.disableRT && !rig.disableCUDA && !rig.disableTensor);
    BOO_CHECK(rig.pathTracing == PathTracingLevel::High && rig.dlssMode == DlssMode::Quality && rig.rayReconstruction);
    BOO_CHECK(rig.frameGeneration == FrameGenerationMode::X6 && rig.reflex == ReflexMode::Boost);
    BOO_CHECK(rig.neural.enabled && rig.neural.runs(NeuralFeature::Shading) &&
              rig.neural.runs(NeuralFeature::Textures) && rig.neural.runs(NeuralFeature::RadianceCache));
    {
        AppSettings sw{};
        std::string swErr;
        BOO_CHECK(parseCommandLineArgs({"--no-froxel-fog", "--no-practical-lights", "--no-wetness-v2",
                                        "--force-froxel-fog", "--no-ca-defocus-fix", "--no-skyline-stage",
                                        "--no-aniso-metals", "--no-ms-ggx", "--no-local-probes",
                                        "--no-resolve-firefly-clamp", "--no-horizon-belt", "--no-media-facades",
                                        "--no-river-craft", "--no-far-traffic",
                                        "--no-airspace-corridors", "--no-rooftop-strobes",
                                        "--no-surface-relief", "--no-motion-blur", "--no-pool-light", "--no-ground-life", "--no-keepsake-light", "--lock-quality"}, sw, &swErr));
        BOO_CHECK(sw.graphicsSwitches.noFroxelFog && sw.graphicsSwitches.noPracticalLights &&
                  sw.graphicsSwitches.noWetnessV2 && sw.graphicsSwitches.forceFroxelFog &&
                  sw.graphicsSwitches.noCaDefocusFix && sw.graphicsSwitches.noSkylineStage &&
                  sw.graphicsSwitches.noAnisoMetals && sw.graphicsSwitches.noMsGgx &&
                  sw.graphicsSwitches.noLocalProbes &&
                  sw.graphicsSwitches.noResolveFireflyClamp && sw.graphicsSwitches.noHorizonBelt &&
                  sw.graphicsSwitches.noMediaFacades && sw.graphicsSwitches.noRiverCraft &&
                  sw.graphicsSwitches.noFarTraffic && sw.graphicsSwitches.noAirspaceCorridors &&
                  sw.graphicsSwitches.noRooftopStrobes && sw.graphicsSwitches.noSurfaceRelief &&
                  sw.graphicsSwitches.noMotionBlur && !AppSettings{}.graphicsSwitches.noMotionBlur &&
                  sw.graphicsSwitches.noPoolLight && !AppSettings{}.graphicsSwitches.noPoolLight &&
                  sw.graphicsSwitches.noGroundLife && !AppSettings{}.graphicsSwitches.noGroundLife &&
                  sw.graphicsSwitches.noKeepsakeLight && !AppSettings{}.graphicsSwitches.noKeepsakeLight && sw.lockQuality);
        AppSettings keepsakeOnly{};
        BOO_CHECK(parseCommandLineArgs({"--no-keepsake-light"}, keepsakeOnly));
        const auto& ks = keepsakeOnly.graphicsSwitches;
        BOO_CHECK(ks.noKeepsakeLight && !ks.noFroxelFog && !ks.noPracticalLights && !ks.noWetnessV2 &&
                  !ks.forceFroxelFog && !ks.noCaDefocusFix && !ks.noSkylineStage && !ks.noAnisoMetals &&
                  !ks.noMsGgx && !ks.noLocalProbes && !ks.noResolveFireflyClamp && !ks.noHorizonBelt &&
                  !ks.noMediaFacades && !ks.noRiverCraft && !ks.noFarTraffic && !ks.noAirspaceCorridors &&
                  !ks.noRooftopStrobes && !ks.noSurfaceRelief && !ks.noMotionBlur && !ks.noPoolLight &&
                  !ks.noGroundLife);
        const std::string help = buildCliHelpText();
        BOO_CHECK(help.find("--no-horizon-belt") != std::string::npos);
        BOO_CHECK(help.find("--no-media-facades") != std::string::npos);
        BOO_CHECK(help.find("--no-river-craft") != std::string::npos);
        BOO_CHECK(help.find("--no-far-traffic") != std::string::npos);
        BOO_CHECK(help.find("--no-airspace-corridors") != std::string::npos);
        BOO_CHECK(help.find("--no-rooftop-strobes") != std::string::npos);
        BOO_CHECK(help.find("--no-surface-relief") != std::string::npos);
    }
    {
        // Phase 4 BTEX format & fallback validation (R16G16_UNORM MS-GGX LUT & R11G11B10_FLOAT local probes)
        Btex msLut{}, probes{};
        std::string btexErr;
        BOO_CHECK(loadBtex(resolveResourcePath("assets/textures/ms_ggx_lut.btex"), msLut, &btexErr));
        BOO_CHECK(msLut.dxgiFormat == 35u && msLut.width == 64u && msLut.height == 64u &&
                  msLut.arraySize == 1u && msLut.mipCount == 1u && msLut.subresources.size() == 1u);
        BOO_CHECK(loadBtex(resolveResourcePath("assets/textures/local_probes.btex"), probes, &btexErr));
        BOO_CHECK(probes.dxgiFormat == 26u && probes.width == 64u && probes.height == 64u &&
                  probes.arraySize == 12u && probes.mipCount == 7u && probes.subresources.size() == 84u);
        const Btex fbLut = buildFallbackMsGgxLut();
        BOO_CHECK(fbLut.dxgiFormat == 35u && fbLut.width == 4u && fbLut.height == 4u &&
                  fbLut.arraySize == 1u && fbLut.mipCount == 1u && fbLut.payload.size() == 64u);
        const Btex fbProbes = buildFallbackLocalProbes(2u);
        BOO_CHECK(fbProbes.dxgiFormat == 26u && fbProbes.width == 4u && fbProbes.height == 4u &&
                  fbProbes.arraySize == 12u && fbProbes.mipCount == 1u && fbProbes.payload.size() == 12u * 64u);
        Btex heightTex{};
        BOO_CHECK(loadBtex(resolveResourcePath("assets/textures/pbr_height.btex"), heightTex, &btexErr));
        BOO_CHECK(heightTex.dxgiFormat == 80u && heightTex.width == 256u && heightTex.height == 256u &&
                  heightTex.arraySize == 5u && heightTex.mipCount == 9u && heightTex.subresources.size() == 45u);
        BOO_CHECK(heightTex.subresources[0].rowBytes == 512u && heightTex.subresources[0].numRows == 64u);
        BOO_CHECK(heightTex.subresources[7].rowBytes == 8u && heightTex.subresources[7].numRows == 1u);
        BOO_CHECK(heightTex.subresources[8].rowBytes == 8u && heightTex.subresources[8].numRows == 1u);
        const Btex fbHeight = buildFallbackHeightArray();
        BOO_CHECK(fbHeight.dxgiFormat == 28u && fbHeight.width == 4u && fbHeight.height == 4u &&
                  fbHeight.arraySize == 1u && fbHeight.mipCount == 1u && fbHeight.payload.size() == 64u);
    }
    return true;
}

bool testM1CameraLetterboxAndFlashSafety() {
    using namespace boo;

    // 1. Sample-deterministic camera evaluation across all 3 shots + 45.0s reveal
    const auto c0a = evaluateM1Camera(0, 48000, 0.5f, false);
    const auto c0b = evaluateM1Camera(0, 48000, 0.5f, false);
    BOO_CHECK(c0a.shotIndex == 0);
    BOO_CHECK(std::abs(c0a.eye[0] - c0b.eye[0]) < 1e-7f);
    BOO_CHECK(std::abs(c0a.eye[1] - c0b.eye[1]) < 1e-7f);
    BOO_CHECK(std::abs(c0a.eye[2] - c0b.eye[2]) < 1e-7f);

    const auto c1 = evaluateM1Camera(960000, 48000, 0.5f, false);
    BOO_CHECK(c1.shotIndex == 1);

    const auto cReveal = evaluateM1Camera(2160000, 48000, 0.5f, false);
    BOO_CHECK(cReveal.shotIndex == 2);
    BOO_CHECK(cReveal.revealOpen01 > 0.80f && cReveal.revealOpen01 <= 1.0f);

    const auto cEnd = evaluateM1Camera(2879999, 48000, 0.5f, false);
    BOO_CHECK(cEnd.shotIndex == 2);

    // 2. Bounded irisOffset modulation in [-0.15, +0.15] even under extreme mood inputs
    const auto cLow = evaluateM1Camera(2160000, 48000, -50.0f, false);
    const auto cHigh = evaluateM1Camera(2160000, 48000, 50.0f, false);
    BOO_CHECK(std::abs(cLow.eye[0] - cReveal.eye[0]) <= 0.1501f);
    BOO_CHECK(std::abs(cHigh.eye[0] - cReveal.eye[0]) <= 0.1501f);

    // 3. Flash-safe musical envelope bounds & --reduced-flash exact zeroing
    for (int64_t s = 0; s <= 2880000; s += 6000) {
        const float envNormal = evaluateM1MusicalEnvelope(s, 48000, false);
        const float envReduced = evaluateM1MusicalEnvelope(s, 48000, true);
        BOO_CHECK(envNormal >= 0.0f && envNormal <= 0.06001f);
        BOO_CHECK(envReduced == 0.0f);
    }

    // 4. Analytical 3-band audio envelope determinism for silent-clock & headless parity
    const auto b1 = computeAnalyticalAudioBands(2160000, 48000);
    const auto b2 = computeAnalyticalAudioBands(2160000, 48000);
    BOO_CHECK(std::abs(b1.low - b2.low) < 1e-7f);
    BOO_CHECK(std::abs(b1.mid - b2.mid) < 1e-7f);
    BOO_CHECK(std::abs(b1.high - b2.high) < 1e-7f);
    BOO_CHECK(b1.low >= 0.0f && b1.low <= 1.0f);
    BOO_CHECK(b1.mid >= 0.0f && b1.mid <= 1.0f);
    BOO_CHECK(b1.high >= 0.0f && b1.high <= 1.0f);

    // 5. 16:9 aspect-preserving letterbox / pillarbox geometry
    const auto vp1080 = computeLetterboxViewport16x9(1920, 1080);
    BOO_CHECK(std::abs(vp1080.x - 0.0f) < 1e-4f && std::abs(vp1080.y - 0.0f) < 1e-4f);
    BOO_CHECK(std::abs(vp1080.width - 1920.0f) < 1e-4f && std::abs(vp1080.height - 1080.0f) < 1e-4f);

    const auto vp16x10 = computeLetterboxViewport16x9(1280, 800);
    BOO_CHECK(std::abs(vp16x10.x - 0.0f) < 1e-4f && std::abs(vp16x10.y - 40.0f) < 1e-4f);
    BOO_CHECK(std::abs(vp16x10.width - 1280.0f) < 1e-4f && std::abs(vp16x10.height - 720.0f) < 1e-4f);

    const auto vp4x3 = computeLetterboxViewport16x9(1024, 768);
    BOO_CHECK(std::abs(vp4x3.x - 0.0f) < 1e-4f && std::abs(vp4x3.y - 96.0f) < 1e-4f);
    BOO_CHECK(std::abs(vp4x3.width - 1024.0f) < 1e-4f && std::abs(vp4x3.height - 576.0f) < 1e-4f);

    const auto vp21x9 = computeLetterboxViewport16x9(2560, 1080);
    BOO_CHECK(std::abs(vp21x9.x - 320.0f) < 1e-4f && std::abs(vp21x9.y - 0.0f) < 1e-4f);
    BOO_CHECK(std::abs(vp21x9.width - 1920.0f) < 1e-4f && std::abs(vp21x9.height - 1080.0f) < 1e-4f);

    return true;
}

bool testAudioClicklessCrossfadeAndGainRamps() {
    using namespace boo;

    AudioSynthesizer48k synth;
    synth.reset(2304000u, 0.0f); // Start at 48.0s Glass Orchid climax with 0.0 initial gain

    std::vector<float> pcm(480u * 2u, 0.0f);
    float prevL = 0.0f;
    float prevR = 0.0f;
    float maxStep = 0.0f;

    auto renderAndMeasure = [&](uint32_t frames, bool paused, bool muted, float vol) {
        pcm.assign(static_cast<size_t>(frames) * 2u, 0.0f);
        AudioBandSnapshot bands{};
        const uint32_t adv = synth.renderFrames(pcm.data(), frames, paused, muted, vol, &bands);
        for (uint32_t i = 0; i < frames; ++i) {
            const float curL = pcm[i * 2u + 0u];
            const float curR = pcm[i * 2u + 1u];
            maxStep = std::max(maxStep, std::abs(curL - prevL));
            maxStep = std::max(maxStep, std::abs(curR - prevR));
            prevL = curL;
            prevR = curR;
        }
        return adv;
    };

    // 1. The master ramps from silence to unity while the procedural mix retains its headroom.
    BOO_CHECK(renderAndMeasure(1024u, false, false, 1.0f) == 1024u);
    BOO_CHECK(std::abs(synth.currentGain() - 1.0f) < 1e-4f);
    BOO_CHECK(maxStep < 0.010f);

    // 2. Abrupt long-distance seek during full-scale playback (48.0s -> 5.0s -> 30.0s -> 56.0s)
    synth.seekTo(240000u);
    BOO_CHECK(renderAndMeasure(256u, false, false, 1.0f) == 256u);
    // Rapid overlapping seeks while previous crossfades are still mid-flight!
    synth.seekTo(1440000u);
    BOO_CHECK(renderAndMeasure(128u, false, false, 1.0f) == 128u);
    synth.seekTo(2688000u);
    BOO_CHECK(renderAndMeasure(96u, false, false, 1.0f) == 96u);
    synth.seekTo(0u); // Loop wrap simulation (end-of-film -> sample 0)
    BOO_CHECK(renderAndMeasure(1024u, false, false, 1.0f) == 1024u);
    BOO_CHECK(maxStep < 0.010f);

    // 3. Pause C1 ramp-down: must report 0 timeline frames advanced while smoothly ramping waveform to exact 0.0f
    BOO_CHECK(renderAndMeasure(AudioSynthesizer48k::kGainRampSamples + 64u, true, false, 1.0f) == 0u);
    const uint64_t posAfterRamp = synth.primarySamplePosition();
    BOO_CHECK(renderAndMeasure(256u, true, false, 1.0f) == 0u);
    BOO_CHECK(synth.primarySamplePosition() == posAfterRamp);
    BOO_CHECK(synth.currentGain() == 0.0f);
    BOO_CHECK(std::abs(prevL) < 1e-6f && std::abs(prevR) < 1e-6f);
    BOO_CHECK(maxStep < 0.010f);

    // 4. Seek while paused + resume C1 ramp-up: zero discontinuous jump
    synth.seekTo(2160000u);
    BOO_CHECK(renderAndMeasure(128u, true, false, 1.0f) == 0u);
    BOO_CHECK(std::abs(prevL) < 1e-6f && std::abs(prevR) < 1e-6f);
    BOO_CHECK(renderAndMeasure(1024u, false, false, 1.0f) == 1024u);
    BOO_CHECK(std::abs(synth.currentGain() - 1.0f) < 1e-4f);
    BOO_CHECK(maxStep < 0.010f);

    return true;
}

bool testTimelineClockSwitchAndTaipei101FinaleFraming() {
    using namespace boo;

    // 1. Seamless SilentMonotonicClock <-> AudioSampleClock migration & Ended state recovery
    int64_t monoTicks = 100000;
    int64_t hwPresentedSamples = 0;
    bool hwHealthy = false;

    TimelineClock clk;
    clk.configure(48000, 2880000);
    clk.setCustomMonotonicSource([&]() { return monoTicks; }, 48000);
    clk.setAudioSampleReader([&](int64_t& out) {
        if (!hwHealthy) return false;
        out = hwPresentedSamples;
        return true;
    });

    clk.start(false, false);
    BOO_CHECK(clk.source() == ClockSource::SilentMonotonicClock);
    monoTicks += 96000; // +2.0 s
    BOO_CHECK(clk.tickFrame().samplePosition == 96000);

    // Hot-migrate onto newly recovered WASAPI endpoint without jumping timeline position!
    hwHealthy = true;
    hwPresentedSamples = 5000;
    BOO_CHECK(clk.switchToAudioClock());
    BOO_CHECK(clk.source() == ClockSource::AudioSampleClock);
    BOO_CHECK(clk.currentSample() == 96000);

    hwPresentedSamples += 24000; // +0.5 s on hardware presentation clock -> 120,000
    monoTicks += 24000;
    const auto migratedSnap = clk.tickFrame();
    BOO_CHECK(migratedSnap.source == ClockSource::AudioSampleClock);
    BOO_CHECK(migratedSnap.samplePosition == 120000);

    // Advance to end of non-looping 60s film -> Ended state, then verify backward step recovers cleanly
    hwPresentedSamples += 3000000;
    monoTicks += 3000000;
    const auto endSnap = clk.tickFrame();
    BOO_CHECK(endSnap.samplePosition == 2880000);
    BOO_CHECK(endSnap.state == TransportState::Ended);

    clk.pause();
    clk.stepFrame(-1);
    BOO_CHECK(clk.currentSample() == 2879200);
    BOO_CHECK(clk.state() == TransportState::Paused);

    // 2. Verify Taipei 101 Grand Finale camera pullback & tilt-up framing (49.0s -> 58.0s)
    const auto cam48 = evaluateM1Camera(2304000, 48000, 0.5f, false); // 48.0s intimate Glass Orchid climax
    const auto cam58 = evaluateM1Camera(2784000, 48000, 0.5f, false); // 58.0s Taipei 101 Finale crown reveal
    BOO_CHECK(cam58.shotIndex == 2);
    BOO_CHECK(cam58.revealOpen01 > 0.99f);
    BOO_CHECK(cam58.eye[2] < cam48.eye[2] - 5.0f);        // Dramatic pullback down boulevard
    BOO_CHECK(cam58.target[1] > cam48.target[1] + 3.5f);  // Tilts upward toward Taipei 101 bamboo modules & TMD crown
    BOO_CHECK(cam58.target[2] > 16.0f);
    BOO_CHECK(cam58.fovYRadians > cam48.fovYRadians + 0.08f);

    return true;
}

bool testFilmOrbits() {
    using namespace boo;
    constexpr double tau = 6.283185307179586;
    struct Orbit { double start, end, centerX, centerZ, minRadius, maxRadius; };
    for (const Orbit orbit : {Orbit{46.0, 80.0, 0.0, 5.5, 2.8, 3.25},
                              Orbit{301.5, 330.5, 18.5, 60.0, 15.0, 30.0}}) {
        for (const float motion : {0.35f, 0.f}) { // full motion flies instead: film_flight_tests.hpp
            std::vector<M1CameraState> poses;
            double previousAngle = 0.0, signedSweep = 0.0, totalTravel = 0.0;
            double minSweep = 0.0, maxSweep = 0.0;
            for (double time = orbit.start; time <= orbit.end; time += 0.25) {
                const auto cam = evaluateShowCamera(ShowVisualMode::FullFilm360s, int64_t(time * 48000), 48000, 0.85f, false, motion);
                const double dx = cam.eye[0] - orbit.centerX, dz = cam.eye[2] - orbit.centerZ;
                const double radius = std::hypot(dx, dz), angle = std::atan2(dx, -dz);
                BOO_CHECK(radius >= orbit.minRadius && radius <= orbit.maxRadius);
                if (time <= 49.0 || time >= 71.0 || motion == 0.f) {
                    BOO_CHECK(std::hypot(cam.target[0] - orbit.centerX, cam.target[2] - orbit.centerZ) < 0.1 * radius);
                } else if (time >= 59.5 && time <= 64.0) {
                    // Keep the identifiable northeast mirror face centered throughout the close pass.
                    BOO_CHECK(std::abs(cam.target[0] - 3.86f) < 0.03f && std::abs(cam.target[1] - 7.20f) < 0.03f);
                    BOO_CHECK(std::abs(cam.target[2] - 7.57f) < 0.03f && cam.fovYRadians < 1.05f);
                }
                BOO_CHECK(cam.up[0] == 0.0f && cam.up[1] == 1.0f && cam.up[2] == 0.0f);
                if (!poses.empty()) {
                    const double delta = std::remainder(angle - previousAngle, tau);
                    BOO_CHECK(std::abs(delta) < 0.09); // A single quarter-second step cannot hide a cut.
                    if (time > 49.0 && time <= 71.0) {
                        const auto& previous = poses.back();
                        double dot = 0.0, currentLength2 = 0.0, previousLength2 = 0.0;
                        for (int axis = 0; axis < 3; ++axis) {
                            const double currentDirection = cam.target[axis] - cam.eye[axis];
                            const double previousDirection = previous.target[axis] - previous.eye[axis];
                            dot += currentDirection * previousDirection;
                            currentLength2 += currentDirection * currentDirection;
                            previousLength2 += previousDirection * previousDirection;
                        }
                        const double maxAngle = 12.0 * 0.25 * tau / 360.0;
                        BOO_CHECK(dot > std::cos(maxAngle) * std::sqrt(currentLength2 * previousLength2));
                    }
                    signedSweep += delta;
                    totalTravel += std::abs(delta);
                    minSweep = std::min(minSweep, signedSweep);
                    maxSweep = std::max(maxSweep, signedSweep);
                }
                previousAngle = angle;
                poses.push_back(cam);
            }
            if (motion > 0.f) {
                BOO_CHECK(maxSweep - minSweep > 0.05 && maxSweep - minSweep < 0.45);
                BOO_CHECK(totalTravel < 0.9);
            } else {
                BOO_CHECK(totalTravel == 0.0);
                for (const auto& cam : poses) {
                    for (int axis = 0; axis < 3; ++axis) {
                        BOO_CHECK(cam.eye[axis] == poses.front().eye[axis] && cam.target[axis] == poses.front().target[axis]);
                    }
                }
            }

            // Seek back through the same quarter-second frames at a different audio sample rate.
            for (size_t i = poses.size(); i-- > 0;) {
                const double time = orbit.start + 0.25 * static_cast<double>(i);
                const auto seek = evaluateShowCamera(ShowVisualMode::FullFilm360s, int64_t(time * 44100), 44100, 0.85f, false, motion);
                for (int axis = 0; axis < 3; ++axis) {
                    BOO_CHECK(seek.eye[axis] == poses[i].eye[axis] && seek.target[axis] == poses[i].target[axis]);
                }
                BOO_CHECK(seek.fovYRadians == poses[i].fovYRadians);
            }
        }
    }
    return true;
}

bool testMirrorWitnessFrustum() {
    using namespace boo;
    const Bmesh bird = buildCityBird(CityBirdSpecies::NightHeron);
    BOO_CHECK(!bird.vertices.empty());
    const float scale = mirrorWitnessPose(kMirrorWitnessCrossing, 1.f).scale;
    const float halfSpan = std::max(std::abs(bird.bounds[0]), std::abs(bird.bounds[3])) * scale;
    const float yExtent = std::max(std::abs(bird.bounds[1]), std::abs(bird.bounds[4]));
    const float zExtent = std::max(std::abs(bird.bounds[2]), std::abs(bird.bounds[5]));
    // Wing joints rotate in XY about points on X: this bounds every flap pose.
    const float radius = std::hypot(halfSpan / scale + yExtent, zExtent) * scale;
    for (float motion : {1.f}) {
        for (int irisStep = 0; irisStep <= 20; ++irisStep) {
            const float iris = irisStep * 0.05f;
            const int steps = int(std::lround((kMirrorWitnessEnd - kMirrorWitnessStart) / .05f));
            for (int step = 0; step <= steps; ++step) {
            const float time = std::min(kMirrorWitnessStart + 0.05f * step, kMirrorWitnessEnd);
                const auto cam = evaluateShowCamera(ShowVisualMode::FullFilm360s,
                    int64_t(std::lround(time * 48000.f)), 48000, iris, false, motion);
                const auto pose = mirrorWitnessPose(time, motion);
                const float dx = cam.target[0] - cam.eye[0];
                const float dy = cam.target[1] - cam.eye[1];
                const float dz = cam.target[2] - cam.eye[2];
                const float length = std::sqrt(dx * dx + dy * dy + dz * dz);
                const float horizontal = std::hypot(dx, dz);
                const std::array<float, 3> forward{dx / length, dy / length, dz / length};
                const std::array<float, 3> right{dz / horizontal, 0.f, -dx / horizontal};
                const std::array<float, 3> up{-dx * dy / (horizontal * length), horizontal / length,
                                               -dz * dy / (horizontal * length)};
                const std::array<float, 3> delta{pose.center[0] - cam.eye[0], pose.center[1] - cam.eye[1],
                                                  pose.center[2] - cam.eye[2]};
                const auto dot = [&](const std::array<float, 3>& v) {
                    return delta[0] * v[0] + delta[1] * v[1] + delta[2] * v[2];
                };
                const float depth = dot(forward), x = std::abs(dot(right)), y = std::abs(dot(up));
                const float tanY = std::tan(cam.fovYRadians * 0.5f);
                for (float aspect : {16.f / 9.f, 21.f / 9.f, 32.f / 9.f}) {
                    const float tanX = tanY * aspect;
                    // Sphere is fully outside at least one normalized frustum plane.
                    const bool outside = depth < -radius ||
                        x - depth * tanX > radius * std::sqrt(1.f + tanX * tanX) ||
                        y - depth * tanY > radius * std::sqrt(1.f + tanY * tanY);
                    // Seen only in the mirror until the camera turns round; then in plain sight as it leaves.
                    if (time <= 64.8f) BOO_CHECK(outside);
                    if (time >= 67.2f && time <= 68.4f) BOO_CHECK(depth > 0.f && x < depth * tanX && y < depth * tanY);
                }
            }
        }
    }
    Bmesh cathedral;
    std::string error;
    BOO_CHECK(loadBmesh(resolveResourcePath("assets/meshes/enamel_cathedral.bmesh"), cathedral, &error));
    // Sample triangles and interpolated smooth normals of the actual stela 205
    // pane at the hold, then trace each reflected ray against the actual body.
    const auto cam = evaluateShowCamera(ShowVisualMode::FullFilm360s,
        int64_t(kMirrorWitnessCrossing * 48000.f), 48000, .5f, false, 1.f);
    const auto birdAtHold = mirrorWitnessPose(kMirrorWitnessCrossing, 1.f);
    float model[12];
    writeModelTransform(model, birdAtHold.center.data(), birdAtHold.yaw, birdAtHold.pitch,
                        birdAtHold.roll, birdAtHold.scale);
    using Vec = std::array<float, 3>;
    const auto dot3 = [](const Vec& a, const Vec& b) { return a[0]*b[0]+a[1]*b[1]+a[2]*b[2]; };
    const auto sub3 = [](const Vec& a, const Vec& b) -> Vec { return {a[0]-b[0], a[1]-b[1], a[2]-b[2]}; };
    const auto cross = [](const Vec& a, const Vec& b) -> Vec {
        return {a[1]*b[2]-a[2]*b[1], a[2]*b[0]-a[0]*b[2], a[0]*b[1]-a[1]*b[0]};
    };
    bool reflected = false;
    for (const auto& sub : cathedral.submeshes) {
        if (sub.part != 205u || sub.material != 12u) continue;
        for (uint32_t j = 0; j + 2 < sub.indexCount && !reflected; j += 3) {
            const auto& a = cathedral.vertices[cathedral.indices[sub.firstIndex+j]];
            const auto& b = cathedral.vertices[cathedral.indices[sub.firstIndex+j+1]];
            const auto& c = cathedral.vertices[cathedral.indices[sub.firstIndex+j+2]];
            for (int iu = 0; iu <= 8 && !reflected; ++iu) for (int iv = 0; iv <= 8-iu && !reflected; ++iv) {
                const float u = iu/8.f, v = iv/8.f, w = 1.f-u-v;
                Vec p{}, normal{};
                for (int axis = 0; axis < 3; ++axis) {
                    p[axis] = w*a.positionMaterial[axis]+u*b.positionMaterial[axis]+v*c.positionMaterial[axis];
                    normal[axis] = w*a.normalPart[axis]+u*b.normalPart[axis]+v*c.normalPart[axis];
                }
                Vec incident{p[0]-cam.eye[0], p[1]-cam.eye[1], p[2]-cam.eye[2]};
                const float il = std::sqrt(dot3(incident, incident));
                const float nl = std::sqrt(dot3(normal, normal));
                if (il < 1.e-5f || nl < 1.e-5f) continue;
                for (int axis = 0; axis < 3; ++axis) { incident[axis] /= il; normal[axis] /= nl; }
                const float incidence = dot3(incident, normal);
                if (incidence >= 0.f) continue;
                Vec ray{};
                for (int axis = 0; axis < 3; ++axis) ray[axis] = incident[axis] - 2.f*incidence*normal[axis];
                const Vec toBird = sub3(birdAtHold.center, p);
                const float along = dot3(toBird, ray);
                Vec separation{};
                for (int axis = 0; axis < 3; ++axis) separation[axis] = toBird[axis]-along*ray[axis];
                if (along <= 0.f || dot3(separation, separation) >= .25f*.25f) continue;

                // Inverse of the renderer's uniform-scale model transform.
                Vec originLocal{}, rayLocal{};
                for (int axis = 0; axis < 3; ++axis) for (int row = 0; row < 3; ++row) {
                    originLocal[axis] += model[4*row+axis]*(p[row]-model[4*row+3])/(scale*scale);
                    rayLocal[axis] += model[4*row+axis]*ray[row]/(scale*scale);
                }
                for (const auto& body : bird.submeshes) {
                    if (body.part != kNightHeronBody) continue;
                    for (uint32_t k = 0; k + 2 < body.indexCount; k += 3) {
                        const auto& va = bird.vertices[bird.indices[body.firstIndex+k]].positionMaterial;
                        const auto& vb = bird.vertices[bird.indices[body.firstIndex+k+1]].positionMaterial;
                        const auto& vc = bird.vertices[bird.indices[body.firstIndex+k+2]].positionMaterial;
                        const Vec a0{va[0],va[1],va[2]}, b0{vb[0],vb[1],vb[2]}, c0{vc[0],vc[1],vc[2]};
                        const Vec e1 = sub3(b0,a0), e2 = sub3(c0,a0), h = cross(rayLocal,e2);
                        const float det = dot3(e1,h);
                        if (std::abs(det) < 1.e-7f) continue;
                        const Vec s = sub3(originLocal,a0);
                        const float hitU = dot3(s,h)/det;
                        const Vec q = cross(s,e1);
                        const float hitV = dot3(rayLocal,q)/det;
                        if (hitU >= 0.f && hitV >= 0.f && hitU+hitV <= 1.f && dot3(e2,q)/det > 0.f) {
                            reflected = true;
                            break;
                        }
                    }
                    if (reflected) break;
                }
            }
        }
    }
    BOO_CHECK(reflected);

    // Triangle AABBs enclose the loaded stelae, ribs, columns and canopy.
    // Their distance is a conservative lower bound on distance to the mesh.
    // Add half a sampling interval of travel to cover the continuous route.
    const int steps = int(std::lround((kMirrorWitnessEnd - kMirrorWitnessStart) / .05f));
    const auto first = mirrorWitnessPose(kMirrorWitnessStart, 1.f).center;
    const auto last = mirrorWitnessPose(kMirrorWitnessEnd, 1.f).center;
    const float routeLength = std::sqrt((last[0]-first[0])*(last[0]-first[0]) +
        (last[1]-first[1])*(last[1]-first[1]) + (last[2]-first[2])*(last[2]-first[2]));
    const float clearance = 5.f + halfSpan + routeLength / (2.f * steps);
    for (const auto& sub : cathedral.submeshes) {
        if (sub.part < 200u || sub.part > 219u) continue;
        for (uint32_t j = 0; j + 2 < sub.indexCount; j += 3) {
            const auto& a = cathedral.vertices[cathedral.indices[sub.firstIndex+j]].positionMaterial;
            const auto& b = cathedral.vertices[cathedral.indices[sub.firstIndex+j+1]].positionMaterial;
            const auto& c = cathedral.vertices[cathedral.indices[sub.firstIndex+j+2]].positionMaterial;
            std::array<float, 3> lo{}, hi{};
            for (int axis = 0; axis < 3; ++axis) {
                lo[axis] = std::min({a[axis], b[axis], c[axis]});
                hi[axis] = std::max({a[axis], b[axis], c[axis]});
            }
            for (int step = 0; step <= steps; ++step) {
                const float time = std::min(kMirrorWitnessStart + .05f * step, kMirrorWitnessEnd);
                const auto p = mirrorWitnessPose(time, 1.f).center;
                float distance2 = 0.f;
                for (int axis = 0; axis < 3; ++axis) {
                    const float d = std::max({lo[axis]-p[axis], 0.f, p[axis]-hi[axis]});
                    distance2 += d*d;
                }
                BOO_CHECK(distance2 >= clearance*clearance);
            }
        }
    }
    return true;
}

bool testDawnEgretFramingAndClearance() {
    using namespace boo;
    using Vec = std::array<float, 3>;
    const auto sub = [](const Vec& a, const Vec& b) -> Vec { return {a[0]-b[0],a[1]-b[1],a[2]-b[2]}; };
    const auto dot = [](const Vec& a, const Vec& b) { return a[0]*b[0]+a[1]*b[1]+a[2]*b[2]; };
    const auto cross = [](const Vec& a, const Vec& b) -> Vec {
        return {a[1]*b[2]-a[2]*b[1],a[2]*b[0]-a[0]*b[2],a[0]*b[1]-a[1]*b[0]};
    };
    const Bmesh bird = buildCityBird(CityBirdSpecies::Egret);
    BOO_CHECK(!bird.vertices.empty());
    const float halfSpan = std::max(std::abs(bird.bounds[0]), std::abs(bird.bounds[3]));
    const float yExtent = std::max(std::abs(bird.bounds[1]), std::abs(bird.bounds[4]));
    const float zExtent = std::max(std::abs(bird.bounds[2]), std::abs(bird.bounds[5]));
    // The rotating wing joints stay inside this sphere, at every stroke and orientation.
    const float radius = std::hypot(halfSpan + yExtent, zExtent) * 1.08f;
    Bmesh alcove, city;
    std::string error;
    BOO_CHECK(loadBmesh(resolveResourcePath("assets/meshes/dawn_alcove.bmesh"), alcove, &error));
    BOO_CHECK(loadBmesh(resolveResourcePath("assets/meshes/taipei_101_hero.bmesh"), city, &error));
    // Measure the actual localized end-card blocks with the same rasterizer and
    // inputs as the renderer, including the pseudo-language used in layout QA.
    UiTextLayer textLayer;
    BOO_CHECK(textLayer.ready());
    UiStrings strings;
    const auto localeDir=resolveResourcePath("assets/strings");
    auto languages=uiAvailableLanguages(localeDir);
    languages.push_back("qps-ploc");
    constexpr char endCard[]="A CELEBRATION OF ORAL CARE - NOT MEDICAL ADVICE.";
    struct TextSize { float w=0.f, h=0.f; };
    std::array<TextSize,2> localized{};
    for (const auto& language:languages) {
        BOO_CHECK(strings.load(localeDir,language));
        if (!strings.active()) continue;
        const auto* caption=strings.findCaption(endCard);
        BOO_CHECK(caption);
        for (size_t i=0; i<localized.size(); ++i) {
            const float h=i==0?360.f:1080.f, lbW=h*16.f/9.f;
            const float scale=std::clamp(h/285.f,1.f,6.f)*.90f;
            const auto frame=textLayer.prepare(strings,uint32_t(std::clamp(std::floor(h/540.f),1.f,3.f)),
                                               caption,7.6f*scale,lbW*.86f);
            BOO_CHECK(frame.captionValid);
            localized[i].w=std::max(localized[i].w,float(frame.captionWidth));
            localized[i].h=std::max(localized[i].h,float(frame.captionHeight));
        }
    }

    // Trace to the actual glass, then reject sightlines blocked by the alcove's opaque triangles.
    const auto hitsWindow = [&](const Vec& eye, const Vec& point) {
        const Vec ray = sub(point, eye);
        float glassT=2.f, opaqueT=2.f;
        for (const auto& piece : alcove.submeshes) {
            for (uint32_t i=0; i+2<piece.indexCount; i+=3) {
                Vec a{}, b{}, c{};
                for (int axis=0; axis<3; ++axis) {
                    a[axis]=alcove.vertices[alcove.indices[piece.firstIndex+i]].positionMaterial[axis];
                    b[axis]=alcove.vertices[alcove.indices[piece.firstIndex+i+1]].positionMaterial[axis];
                    c[axis]=alcove.vertices[alcove.indices[piece.firstIndex+i+2]].positionMaterial[axis];
                }
                const Vec e1=sub(b,a), e2=sub(c,a), h=cross(ray,e2);
                const float det=dot(e1,h);
                if (std::abs(det)<1.e-7f) continue;
                const Vec v=sub(eye,a), q=cross(v,e1);
                const float u=dot(v,h)/det, w=dot(ray,q)/det, t=dot(e2,q)/det;
                if (u<0.f || w<0.f || u+w>1.f || t<=0.f || t>=1.f) continue;
                if (piece.material==40u && piece.part==237u) glassT=std::min(glassT,t);
                else if (piece.material!=40u) opaqueT=std::min(opaqueT,t);
            }
        }
        return glassT<1.f && glassT<opaqueT;
    };
    std::array<int, kDawnEgretCount> visibleRun{}, longestRun{};
    constexpr float aspect=16.f/9.f;
    const int steps=int(std::lround((kDawnEgretEnd-kDawnEgretStart)/.05f));
    // Projection is into the 16:9 letterbox, even when the output is wider.
    for (uint32_t b=0; b<kDawnEgretCount; ++b) {
        const auto p0=dawnEgretPose(kDawnEgretStart,b,1.f).center;
        const auto p1=dawnEgretPose(350.f,b,1.f).center;
        const auto p2=dawnEgretPose(kDawnEgretEnd,b,1.f).center;
        for (int axis=0; axis<3; ++axis)
            BOO_CHECK(std::abs((p1[axis]-p0[axis])/(350.f-kDawnEgretStart) -
                               (p2[axis]-p1[axis])/(kDawnEgretEnd-350.f)) < 1.e-5f);
        for (uint32_t other=0; other<b; ++other) {
            const Vec d=sub(p0,dawnEgretPose(kDawnEgretStart,other,1.f).center);
            BOO_CHECK(dot(d,d)>=9.f);
        }
    }
    for (int step=0; step<=steps; ++step) {
        const float time=std::min(kDawnEgretStart+.05f*step,kDawnEgretEnd);
        const auto cam=evaluateShowCamera(ShowVisualMode::FullFilm360s,
            int64_t(std::lround(time*48000.f)),48000,.5f,false,1.f);
        const Vec eye{cam.eye[0],cam.eye[1],cam.eye[2]};
        const Vec target{cam.target[0],cam.target[1],cam.target[2]};
        const Vec f0=sub(target,eye);
        const float length=std::sqrt(dot(f0,f0)), horizontal=std::hypot(f0[0],f0[2]);
        const Vec f{f0[0]/length,f0[1]/length,f0[2]/length};
        const Vec right{f0[2]/horizontal,0.f,-f0[0]/horizontal};
        const Vec up{-f0[0]*f0[1]/(horizontal*length),horizontal/length,-f0[2]*f0[1]/(horizontal*length)};
        const float tanY=std::tan(cam.fovYRadians*.5f), tanX=tanY*aspect;
        for (uint32_t b=0; b<kDawnEgretCount; ++b) {
            const auto pose=dawnEgretPose(time,b,1.f);
            const Vec delta=sub(pose.center,eye);
            const float depth=dot(delta,f), x=dot(delta,right), y=dot(delta,up);
            const bool outside=depth < -radius || std::abs(x)-depth*tanX > radius*std::hypot(1.f,tanX) ||
                std::abs(y)-depth*tanY > radius*std::hypot(1.f,tanY);
            if (step==0 || step==steps) {
                for (float wideAspect : {16.f/9.f,21.f/9.f,32.f/9.f}) {
                    const float wideTanX=tanY*wideAspect;
                    BOO_CHECK(depth < -radius || std::abs(x)-depth*wideTanX > radius*std::hypot(1.f,wideTanX) ||
                              std::abs(y)-depth*tanY > radius*std::hypot(1.f,tanY));
                }
            }
            if (outside || depth<=radius) { visibleRun[b]=0; continue; }
            // Conservative projected sphere box in 1920x1080 normalized canvas coordinates.
            const float pxRadius=radius*std::hypot(depth,x)/(depth*(depth-radius)*tanX);
            const float pyRadius=radius*std::hypot(depth,y)/(depth*(depth-radius)*tanY);
            const float px=.5f+.5f*x/(depth*tanX), py=.5f-.5f*y/(depth*tanY);
            const float x0=px-.5f*pxRadius, x1=px+.5f*pxRadius;
            const float y0=py-.5f*pyRadius, y1=py+.5f*pyRadius;
            const auto separate=[&](float l,float t,float r,float bottom) {
                return x1<l || x0>r || y1<t || y0>bottom;
            };
            // Mirror the Pass-4 title and card geometry in m1_taipei_slice.hlsl.
            // Check both ordinary and full-telemetry title placements, and both dock
            // states, at small and large 16:9, 21:9, and 32:9 output sizes.
            if (time>=351.f) {
                for (size_t sizeIndex=0; sizeIndex<localized.size(); ++sizeIndex) for (float outputAspect : {16.f/9.f,21.f/9.f,32.f/9.f}) {
                    const float h=sizeIndex==0?360.f:1080.f;
                    const float w=h*outputAspect, lbW=h*16.f/9.f, lbX=(w-lbW)*.5f;
                    const auto rect=[&](float l,float t,float r,float bottom) {
                        return separate((l-lbX)/lbW,t/h,(r-lbX)/lbW,bottom/h);
                    };
                    const float titleScale=std::clamp(h/115.f,2.f,18.f);
                    const float ox=lbX+lbW*.075f, oy=h*.30f;
                    // Glyph and motif envelopes (the scrim is intentionally excluded).
                    BOO_CHECK(rect(ox,oy-22.f*titleScale,ox+55.f*titleScale,oy+16.f*titleScale));
                    const float overlayScale=std::min(titleScale*.70f,lbW*.36f/55.f);
                    const float uiScale=std::clamp(std::floor(h/540.f),1.f,3.f);
                    const float top=std::max(h*.35f,148.f*uiScale);
                    const float tx=lbX+lbW*.94f-58.5f*overlayScale, ty=top+24.f*overlayScale;
                    BOO_CHECK(rect(tx-5.5f*overlayScale,ty-26.5f*overlayScale,
                                   tx+59.5f*overlayScale,ty+19.f*overlayScale));
                    const float capScale=std::clamp(h/285.f,1.f,6.f)*.90f;
                    const float padX=12.f*capScale, padY=6.f*capScale;
                    const float englishScale=std::max(1.f,std::min(capScale,lbW*.86f/(float(sizeof(endCard)-1)*5.f)));
                    for (bool translated : {false,true}) for (bool overlay : {false,true}) for (bool dock : {false,true}) {
                        const float sc=translated?capScale:englishScale;
                        const float pxPad=translated?padX:12.f*sc, pyPad=translated?padY:6.f*sc;
                        const float credit=std::max(1.f,.76f*sc);
                        const float textW=translated?localized[sizeIndex].w:float((sizeof(endCard)-1)*5-1)*sc;
                        const float textH=translated?localized[sizeIndex].h:6.f*sc;
                        const float boxW=std::max(textW+2.f*pxPad,110.f*credit+2.f*pxPad);
                        const float boxH=textH+2.f*pyPad+10.f*credit;
                        const float reserve=overlay ? (dock?112.f:52.f)*uiScale
                                                    : (dock?68.f*uiScale:16.f*sc);
                        const float boxY=std::max(8.f,std::min(h*.78f-.5f*boxH,h-reserve-boxH));
                        const float boxX=lbX+.5f*(lbW-boxW);
                        BOO_CHECK(rect(boxX,boxY,boxX+boxW,boxY+boxH));
                    }
                }
            }
            // Require a substantial body area through the glass, using a screen-aligned
            // square inside the conservative wing sphere, as well as its center.
            const float bodyRadius=radius*.20f;
            bool throughWindow=x0>=0.f && x1<=1.f && y0>=0.f && y1<=1.f && hitsWindow(eye,pose.center);
            for (int ix=-1; ix<=1 && throughWindow; ++ix) for (int iy=-1; iy<=1 && throughWindow; ++iy) {
                if (!ix && !iy) continue;
                Vec edge{};
                for (int axis=0; axis<3; ++axis)
                    edge[axis]=pose.center[axis]+bodyRadius*(float(ix)*right[axis]+float(iy)*up[axis]);
                throughWindow=hitsWindow(eye,edge);
            }
            if (throughWindow && time>=349.f && time<=353.f) {
                ++visibleRun[b];
                longestRun[b]=std::max(longestRun[b],visibleRun[b]);
            } else {
                visibleRun[b]=0;
            }
        }
    }
    // Twenty intervals at 50 ms establish at least one continuous second.
    for (int count : longestRun) BOO_CHECK(count >= 21);

    // Triangle AABBs conservatively enclose actual building geometry. Each coordinate of
    // the route is monotonic, so each segment AABB encloses its whole continuous piece.
    struct Box { Vec lo, hi; };
    std::vector<Box> route;
    for (uint32_t b=0; b<kDawnEgretCount; ++b) for (int i=0; i<128; ++i) {
        const float t0=kDawnEgretStart+(kDawnEgretEnd-kDawnEgretStart)*float(i)/128.f;
        const float t1=kDawnEgretStart+(kDawnEgretEnd-kDawnEgretStart)*float(i+1)/128.f;
        const auto a=dawnEgretPose(t0,b,1.f).center, c=dawnEgretPose(t1,b,1.f).center;
        Box box{};
        for (int axis=0; axis<3; ++axis) { box.lo[axis]=std::min(a[axis],c[axis]); box.hi[axis]=std::max(a[axis],c[axis]); }
        route.push_back(box);
    }
    const auto boxDistance2=[](const Box& a,const Box& b) {
        float d2=0.f;
        for (int axis=0; axis<3; ++axis) {
            const float d=std::max({a.lo[axis]-b.hi[axis],b.lo[axis]-a.hi[axis],0.f}); d2+=d*d;
        }
        return d2;
    };
    Box whole=route.front();
    for (const auto& segment:route) for (int axis=0; axis<3; ++axis) {
        whole.lo[axis]=std::min(whole.lo[axis],segment.lo[axis]);
        whole.hi[axis]=std::max(whole.hi[axis],segment.hi[axis]);
    }
    const auto checkMesh=[&](const Bmesh& mesh, const std::array<float,12>& transform, float clearance) {
        for (const auto& piece:mesh.submeshes) for (uint32_t i=0; i+2<piece.indexCount; i+=3) {
            Box tri{};
            for (int j=0; j<3; ++j) {
                const auto& v=mesh.vertices[mesh.indices[piece.firstIndex+i+j]].positionMaterial;
                for (int axis=0; axis<3; ++axis) {
                    const float* row=transform.data()+4*axis;
                    const float p=row[0]*v[0]+row[1]*v[1]+row[2]*v[2]+row[3];
                    if (!j) tri.lo[axis]=tri.hi[axis]=p;
                    else { tri.lo[axis]=std::min(tri.lo[axis],p); tri.hi[axis]=std::max(tri.hi[axis],p); }
                }
            }
            if (boxDistance2(whole,tri)>=clearance*clearance) continue;
            for (const auto& segment:route) if (boxDistance2(segment,tri)<clearance*clearance) return false;
        }
        return true;
    };
    // Surface-to-wing-sphere clearance: 5 m from the alcove and surrounding
    // modules, 10 m from the Taipei hero. These are the margins of this route.
    const float alcoveClearance=5.f+radius, cityClearance=10.f+radius, moduleClearance=5.f+radius;
    BOO_CHECK(checkMesh(alcove,{1,0,0,0, 0,1,0,0, 0,0,1,0},alcoveClearance));
    CityModuleLayout modules;
    appendCityModules(modules,2,city);
    // At this cue the renderer moves/scales the entire Taipei kit to (33,-9.6,66), .064.
    BOO_CHECK(checkMesh(city,{.064f,0,0,33.f, 0,.064f,0,-9.6f, 0,0,.064f,66.f},cityClearance));
    for (const auto& placement:modules.placements) {
        const Vec center{33.f+.064f*placement.center[0],-9.6f+.064f*placement.center[1],66.f+.064f*placement.center[2]};
        Box bounds{};
        for (int axis=0; axis<3; ++axis) {
            bounds.lo[axis]=center[axis]-.064f*placement.radius;
            bounds.hi[axis]=center[axis]+.064f*placement.radius;
        }
        if (boxDistance2(whole,bounds)>=moduleClearance*moduleClearance) continue;
        auto transform=placement.rows;
        for (int axis=0; axis<3; ++axis) {
            for (int col=0; col<4; ++col) transform[4*axis+col]*=.064f;
            transform[4*axis+3]+=(axis==0?33.f:axis==1?-9.6f:66.f);
        }
        for (uint32_t module:placement.modules) BOO_CHECK(checkMesh(modules.modules[module],transform,moduleClearance));
    }
    return true;
}

bool testAuthoredFocusCues() {
    using namespace boo;
    const auto camera = [](float time) {
        return evaluateShowCamera(ShowVisualMode::FullFilm360s, int64_t(time * 48000), 48000, 0.5f, false, 1.0f);
    };
    for (const auto [time, ribbon] : {std::pair{134.5f, 0}, std::pair{137.5f, 3}}) {
        const auto cam = camera(time);
        const float u = std::clamp(cam.target[0] / 9.2f + 0.5f, 0.0f, 1.0f);
        const auto point = canopyRibbonPoint(ribbon, u, 0.0f);
        const float expected = std::hypot(point[0] - cam.eye[0], point[1] - cam.eye[1], point[2] - cam.eye[2]);
        BOO_CHECK(std::abs(cam.focusDistance - expected) < 1e-4f);
        BOO_CHECK(cam.focusWeight == 1.0f && cam.anamorphicWeight == 1.0f);
    }
    for (float time : {344.0f, 344.5f}) {
        const auto cam = camera(time);
        const float tower = std::hypot(33.0f - cam.eye[0], (-9.6f + 409.5f * 0.064f) - cam.eye[1], 66.0f - cam.eye[2]);
        BOO_CHECK(std::abs(cam.focusDistance - tower) < 1e-4f);
        BOO_CHECK(cam.focusWeight == 1.0f && cam.anamorphicWeight == 1.0f);
    }
    BOO_CHECK(camera(347.0f).anamorphicWeight == 0.0f);
    BOO_CHECK(camera(260.0f).anamorphicWeight == 0.0f);
    return true;
}

// Trace shipped triangles along the authored dawn focus line. The renderer
// splits the damper from part 0 at load time; these are its rest vertices.
bool testDawnFocusSightline() {
    using namespace boo;
    using Vec = std::array<float, 3>;
    Bmesh alcove, city;
    BOO_CHECK(loadBmesh(resolveResourcePath("assets/meshes/dawn_alcove.bmesh"), alcove));
    BOO_CHECK(loadBmesh(resolveResourcePath("assets/meshes/taipei_101_hero.bmesh"), city));
    const auto sub = [](Vec a, Vec b) -> Vec { return {a[0]-b[0], a[1]-b[1], a[2]-b[2]}; };
    const auto dot = [](Vec a, Vec b) { return a[0]*b[0] + a[1]*b[1] + a[2]*b[2]; };
    const auto cross = [](Vec a, Vec b) -> Vec {
        return {a[1]*b[2]-a[2]*b[1], a[2]*b[0]-a[0]*b[2], a[0]*b[1]-a[1]*b[0]};
    };
    for (float time : {344.0f, 344.5f}) {
        const auto cam = evaluateShowCamera(ShowVisualMode::FullFilm360s, int64_t(time*48000), 48000, 0.5f, false, 1.0f);
        const Vec eye{cam.eye[0], cam.eye[1], cam.eye[2]};
        const Vec damper{33.f, -9.6f + 409.5f*.064f, 66.f};
        const Vec delta = sub(damper, eye);
        const float distance = std::sqrt(dot(delta, delta));
        const Vec ray{delta[0]/distance, delta[1]/distance, delta[2]/distance};
        auto nearest = [&](const Bmesh& mesh, float scale, Vec offset, bool partZero) {
            float closest = 1e6f;
            uint32_t material = ~0u, part = ~0u;
            for (const auto& piece : mesh.submeshes) {
                if (partZero && piece.part != 0u) continue;
                for (uint32_t n=0; n<piece.indexCount; n+=3) {
                    Vec p[3];
                    for (uint32_t j=0; j<3; ++j) {
                        const auto& v = mesh.vertices[mesh.indices[piece.firstIndex+n+j]].positionMaterial;
                        p[j] = {offset[0]+scale*v[0], offset[1]+scale*v[1], offset[2]+scale*v[2]};
                    }
                    const Vec e1 = sub(p[1],p[0]), e2 = sub(p[2],p[0]);
                    const Vec h = cross(ray,e2);
                    const float det = dot(e1,h);
                    if (std::abs(det) < 1e-8f) continue;
                    const Vec from = sub(eye,p[0]);
                    const float u = dot(from,h)/det;
                    const Vec q = cross(from,e1);
                    const float v = dot(ray,q)/det, t = dot(e2,q)/det;
                    if (u >= 0.f && v >= 0.f && u+v <= 1.f && t > 0.f && t < closest) {
                        closest = t; material = piece.material; part = piece.part;
                    }
                }
            }
            return std::tuple{closest, material, part};
        };
        const auto [paneT, paneMat, panePart] = nearest(alcove, 1.f, {0.f,0.f,0.f}, false);
        const auto [towerT, towerMat, towerPart] = nearest(city, .064f, {33.f,-9.6f,66.f}, true);
        BOO_CHECK(paneMat == 40u && panePart == 237u && paneT > 2.f && paneT < 3.f);
        BOO_CHECK(towerMat == 8u && towerPart == 0u && std::abs(towerT-distance) < .3f);
        BOO_CHECK(std::abs(cam.focusDistance-towerT) < .3f);
        Vec forward = sub({cam.target[0],cam.target[1],cam.target[2]},eye);
        const float fwdLength = std::sqrt(dot(forward,forward));
        for (float& c : forward) c /= fwdLength;
        Vec right = cross({0.f,1.f,0.f},forward);
        const float rightLength = std::sqrt(dot(right,right));
        for (float& c : right) c /= rightLength;
        const Vec up = cross(forward,right);
        const float z = dot(ray,forward), halfHeight = std::tan(cam.fovYRadians*.5f);
        BOO_CHECK(z > 0.f && std::abs(dot(ray,up)/z) < halfHeight);
        BOO_CHECK(std::abs(dot(ray,right)/z) < halfHeight*(16.f/9.f));
    }
    return true;
}

bool testAircraftHeroFraming() {
    using namespace boo;
    for (float motion : {1.0f, 0.35f}) {
        // The film uses the trilogy's 60-second flight in a 30-second cue. Stop before the outgoing camera blend.
        for (int step = 0; step <= 54; ++step) {
            const float filmTime = 245.0f + 0.5f * step;
            const auto cam = evaluateShowCamera(ShowVisualMode::FullFilm360s, int64_t(filmTime * 48000), 48000, 0.5f, false, motion);
            const auto trilogy = evaluateTrilogyCamera(int64_t(60 + step) * 48000, 48000, false, motion);
            const auto pose = evaluateEvtolPose(ShowVisualMode::FullFilm360s, filmTime);
            for (int i = 0; i < 3; ++i) {
                BOO_CHECK(std::abs(trilogy.eye[i] - cam.eye[i]) < 1e-4f);
                BOO_CHECK(std::abs(trilogy.target[i] - cam.target[i]) < 1e-4f);
            }
            BOO_CHECK(cam.focusWeight == 1.0f && cam.focusDistance > 9.0f);

            float dx = cam.target[0] - cam.eye[0], dy = cam.target[1] - cam.eye[1], dz = cam.target[2] - cam.eye[2];
            const float length = std::sqrt(dx*dx + dy*dy + dz*dz);
            dx /= length; dy /= length; dz /= length;
            const float horizontal = std::hypot(dx, dz);
            const auto relay=relayFlyby(float(step),motion);
            if (relay.cameraWeight>0.f) {
                BOO_CHECK(cam.focusDistance < 95.f && cam.fovYRadians >= .45f && cam.fovYRadians < .76f);
                if (step>=38 && step<=48) {
                    // At the cutaway hold the tanker and receiver should both fit comfortably
                    // inside the shot with the focus at their distance.
                    BOO_CHECK(cam.focusDistance>50.f);
                    float group[12];
                    writeModelTransform(group,relay.center.data(),relay.yaw,relay.pitch,relay.bank,1.8f);
                    for (const auto local : {std::array<float,3>{0,0,0}, std::array<float,3>{.58f,-.8f,-6.45f}}) {
                        float v[3];
                        for (int axis=0; axis<3; ++axis) {
                            const float* row=group+4*axis;
                            v[axis]=row[0]*local[0]+row[1]*local[1]+row[2]*local[2]+row[3]-cam.eye[axis];
                        }
                        const float depth=dx*v[0]+dy*v[1]+dz*v[2];
                        const float halfHeight=depth*std::tan(.5f*cam.fovYRadians);
                        BOO_CHECK(std::abs(depth-cam.focusDistance)<10.f);
                        BOO_CHECK(std::abs((dz*v[0]-dx*v[2])/horizontal)+5.3f < halfHeight*(16.f/9.f));
                        BOO_CHECK(std::abs((v[1]-dy*depth)/horizontal)+2.1f < halfHeight);
                    }
                }
                continue;
            }
            BOO_CHECK(cam.focusDistance<19.f);
            const float horizonY = 0.5f + 0.5f * dy / (horizontal * std::tan(0.5f * cam.fovYRadians));
            BOO_CHECK(horizonY > 0.24f && horizonY < 0.35f);
            if (step == 30) BOO_CHECK(horizonY > 0.32f); // 260s banking shot looks across the bay.
            const float slopeY = 0.90f * std::tan(0.5f * cam.fovYRadians);
            const float slopeX = slopeY * (16.0f / 9.0f);
            float rows[12];
            writeModelTransform(rows, pose.position, pose.yaw, pose.pitch, pose.roll);
            for (const auto& hub : kEvtolRotorPivots) {
                float v[3]{};
                for (int i = 0; i < 3; ++i) {
                    const float* row = rows + 4*i;
                    v[i] = row[0]*hub[0] + row[1]*hub[1] + row[2]*hub[2] + row[3] - cam.eye[i];
                }
                const float depth = dx*v[0] + dy*v[1] + dz*v[2];
                const float right = (dz*v[0] - dx*v[2]) / horizontal;
                const float up = (v[1] - dy*depth) / horizontal;
                // A 1.25-unit sphere encloses the mast and swept blades at any rotor phase.
                BOO_CHECK(std::abs(right) + 1.25f*std::hypot(1.0f, slopeX) < depth*slopeX);
                BOO_CHECK(std::abs(up) + 1.25f*std::hypot(1.0f, slopeY) < depth*slopeY);
            }
        }
    }
    return true;
}

bool testTrilogyMeshAudioAndCamera() {
    using namespace boo;
    for(const char* name:{"shanghai_trestle","shenzhen_evtol","taipei_101_hero","glass_orchid_hero"}) {
        Bmesh mesh;std::string err;BOO_CHECK(loadBmesh(resolveResourcePath(std::string("assets/meshes/")+name+".bmesh"),mesh,&err));
        BOO_CHECK(mesh.indices.size()>24000 && !mesh.submeshes.empty());
        if(std::string(name)=="glass_orchid_hero")BOO_CHECK(mesh.indices.size()/3>=24000 && mesh.indices.size()/3<=36000);
    }
    Bmesh missing;std::string err;BOO_CHECK(!loadBmesh("this-mesh-does-not-exist.bmesh",missing,&err));
    auto source=resolveResourcePath("assets/meshes/glass_orchid_hero.bmesh");
    std::ifstream input(source,std::ios::binary);std::vector<char> bytes((std::istreambuf_iterator<char>(input)),{});bytes.back()^=1;
    auto corrupt=std::filesystem::temp_directory_path()/"boo-corrupt-test.bmesh";
    {std::ofstream out(corrupt,std::ios::binary);out.write(bytes.data(),static_cast<std::streamsize>(bytes.size()));}
    BOO_CHECK(!loadBmesh(corrupt,missing,&err));std::filesystem::remove(corrupt);
    for(uint32_t k=0;k<4;++k) {auto fallback=buildTrilogyFallbackKit(k);BOO_CHECK(fallback.proceduralFallback&&!fallback.indices.empty());}
    AudioSynthesizer48k synth;synth.setDurationSamples(8640000);synth.reset(0,0);
    std::vector<float> audio(8192);float last[2]={};float maxStep=0;
    for(uint64_t sample:{0ULL,2879600ULL,2880000ULL,5759600ULL,5760000ULL,8064000ULL,8639600ULL,0ULL}) {
        synth.seekTo(sample);synth.renderFrames(audio.data(),4096,false,false,1);
        for(size_t i=0;i<audio.size();++i){maxStep=std::max(maxStep,std::abs(audio[i]-last[i%2]));last[i%2]=audio[i];}
    }
    std::cout<<"M2 maximum seek/wrap waveform step: "<<maxStep<<"\n";BOO_CHECK(maxStep<.010f);
    for(int sec:{15,45,75,108,168,176}) {auto a=evaluateTrilogyCamera(int64_t(sec)*48000),b=evaluateTrilogyCamera(int64_t(sec)*48000);for(int i=0;i<3;++i){BOO_CHECK(std::isfinite(a.eye[i]));BOO_CHECK(a.eye[i]==b.eye[i]);}}
    for(int64_t boundary:{2880000LL,5760000LL}) {auto a=evaluateTrilogyCamera(boundary-1),b=evaluateTrilogyCamera(boundary);for(int i=0;i<3;++i){BOO_CHECK(std::abs(a.eye[i]-b.eye[i])<.001f);BOO_CHECK(std::abs(a.target[i]-b.target[i])<.001f);}}
    BOO_CHECK(evaluateTrilogyCamera(8064000).revealOpen01>.99f);
    return true;
}

bool testShowVisualModeRoutingAndEnamelMicrocosmKit() {
    using namespace boo;

    struct ExpectedCueMode {
        const char* relPath;
        PlaybackMode playbackMode;
        ShowVisualMode expectedVisualMode;
    };
    const ExpectedCueMode kCases[] = {
        {"assets/cues/m1_taipei_60s.json", PlaybackMode::FullFilm, ShowVisualMode::M1Slice60s},
        {"assets/cues/m2_trilogy_180s.json", PlaybackMode::FullFilm, ShowVisualMode::M2Trilogy180s},
        {"assets/cues/film_360s.json", PlaybackMode::FullFilm, ShowVisualMode::FullFilm360s},
        {"assets/cues/solo_rt.json", PlaybackMode::SoloRT, ShowVisualMode::SoloRT},
        {"assets/cues/solo_cuda.json", PlaybackMode::SoloCUDA, ShowVisualMode::SoloCUDA},
        {"assets/cues/solo_tensor.json", PlaybackMode::SoloTensor, ShowVisualMode::SoloTensor},
        {"assets/cues/solo_npu.json", PlaybackMode::SoloNPU, ShowVisualMode::SoloNPU},
    };

    for (const auto& c : kCases) {
        CueSheet sheet{};
        ValidationReport rep{};
        BOO_CHECK(loadCueSheetFromFile(resolveResourcePath(c.relPath), sheet, rep));
        BOO_CHECK(rep.valid);
        BOO_CHECK(cueUses3dVisuals(sheet));
        BOO_CHECK(resolveShowVisualMode(sheet, c.playbackMode) == c.expectedVisualMode);
        BOO_CHECK(!std::string(toString(c.expectedVisualMode)).empty());
    }

    const Bmesh kit4 = buildEnamelMicrocosmKit();
    BOO_CHECK(!kit4.vertices.empty() && !kit4.indices.empty() && kit4.submeshes.size() >= 28);
    for (const auto& v : kit4.vertices) {
        for (int i = 0; i < 3; ++i) {
            BOO_CHECK(std::isfinite(v.positionMaterial[i]) && std::isfinite(v.normalPart[i]));
        }
        const float n2 = v.normalPart[0] * v.normalPart[0] + v.normalPart[1] * v.normalPart[1] + v.normalPart[2] * v.normalPart[2];
        BOO_CHECK(n2 >= 0.98f && n2 <= 1.02f);
    }

    for (const ShowVisualMode mode : {ShowVisualMode::SoloRT, ShowVisualMode::SoloCUDA, ShowVisualMode::SoloTensor, ShowVisualMode::SoloNPU, ShowVisualMode::FullFilm360s}) {
        const auto c0 = evaluateShowCamera(mode, 960000);
        const auto c1 = evaluateShowCamera(mode, 960000);
        for (int i = 0; i < 3; ++i) {
            BOO_CHECK(std::isfinite(c0.eye[i]) && std::isfinite(c0.target[i]));
            BOO_CHECK(c0.eye[i] == c1.eye[i] && c0.target[i] == c1.target[i]);
        }
        BOO_CHECK(c0.fovYRadians > 0.2f && c0.fovYRadians < 1.8f);
    }

    // Check continuous movements within each shot. Camera edits between cities and
    // the cut out of the ribbon insert at 140 seconds have their own coverage.
    for (const int64_t boundary : {1920000LL, 6480000LL, 9360000LL}) {
        const auto a = evaluateShowCamera(ShowVisualMode::FullFilm360s, boundary - 1);
        const auto b = evaluateShowCamera(ShowVisualMode::FullFilm360s, boundary);
        for (int i = 0; i < 3; ++i) {
            BOO_CHECK(std::abs(a.eye[i] - b.eye[i]) < 0.002f);
            BOO_CHECK(std::abs(a.target[i] - b.target[i]) < 0.002f);
        }
    }

    return true;
}

bool testMadameNModelManifestAndAsyncFallback() {
    using namespace boo;

    const auto xmlPath = resolveResourcePath("assets/models/madame_n_director.xml");
    const auto binPath = resolveResourcePath("assets/models/madame_n_director.bin");
    const auto metaPath = resolveResourcePath("assets/models/madame_n_metadata.json");
    BOO_CHECK(std::filesystem::exists(xmlPath));
    BOO_CHECK(std::filesystem::exists(binPath));
    BOO_CHECK(std::filesystem::exists(metaPath));

    const auto parsedMeta = parseJsonFile(metaPath);
    BOO_CHECK(parsedMeta.ok && parsedMeta.value.isObject());
    BOO_CHECK(parsedMeta.value["model_id"].asString() == "madame_n_director_v1");
    BOO_CHECK(parsedMeta.value["seed"].asInt64() == 266203);

    // Verify graceful fallback when disabled or when OpenVINO runtime DLL is simulated absent
    {
        OpenVinoDirector ovDir;
        OpenVinoDirectorConfig disCfg{};
        disCfg.modelXmlPath = xmlPath;
        disCfg.allowNpu = false;
        disCfg.allowCpuFallback = false;
        const auto disRes = ovDir.initialize(disCfg);
        BOO_CHECK(!ovDir.isReady());
        BOO_CHECK(disRes.status == BackendStatus::Substituted);
        BOO_CHECK(disRes.diagnosticCode == "DISABLED_BY_FLAG");
        BOO_CHECK(!disRes.successfullyExecutedTestWork);

        OpenVinoDirectorConfig missCfg{};
        missCfg.modelXmlPath = xmlPath;
        missCfg.simulateMissingRuntimeForTest = true;
        const auto missRes = ovDir.initialize(missCfg);
        BOO_CHECK(!ovDir.isReady());
        BOO_CHECK(missRes.status == BackendStatus::Substituted);
        BOO_CHECK(missRes.diagnosticCode == "OPENVINO_RUNTIME_ABSENT");
    }

    // Verify AsyncDirectorController simulated-missing-runtime fallback & bounded mood controls
    {
        AsyncDirectorController ctrl;
        ctrl.start(266203, xmlPath, false, false, true, true);
        (void)ctrl.waitForInitialCompile(500);
        FrameContext ctx{};
        ctx.samplePosition = 480000;
        ctx.sampleRate = 48000;
        ctx.filmTimeSeconds = 10.0;
        ctx.dtSeconds = 1.0 / 60.0;
        ctx.actIndex = 3;
        ctx.actProgress = 0.70f;
        const auto mood = ctrl.evaluateFrame(ctx, nullptr);
        BOO_CHECK(mood.isScriptedFallback);
        BOO_CHECK(mood.bloomStrength >= 0.0f && mood.bloomStrength <= 1.0f);
        BOO_CHECK(mood.irisAngle >= 0.0f && mood.irisAngle <= 1.0f);
        BOO_CHECK(mood.lightTension >= 0.0f && mood.lightTension <= 1.0f);
        BOO_CHECK(mood.spectralShift >= 0.0f && mood.spectralShift <= 1.0f);
        ctrl.shutdown();
    }

    return true;
}

bool testLateFilmEditionSeekAudioContinuity() {
    // Regression for absolute-time frequency interpolation: the prior score
    // chirped at late seeks while the Family/Midnight blend changed every sample.
    boo::AudioSynthesizer48k synth;
    synth.setDurationSamples(17280000);
    synth.reset(0, 0);
    std::array<float, 2048> pcm{};
    float previous[2]{}, maxStep=0;
    constexpr int seconds[]={18,95,145,175,225,255,318};
    for(uint32_t iteration=0;iteration<224;++iteration) {
        synth.setEdition((iteration&1u)?boo::Edition::Midnight:boo::Edition::Family);
        synth.seekTo(uint64_t(seconds[(iteration*3u)%7u])*48000+(iteration%11u)*800);
        const auto count=96u+(iteration%8u)*128u;
        synth.renderFrames(pcm.data(),count,iteration%19u==0u,iteration%23u==0u,1.f);
        for(uint32_t f=0;f<count;++f)for(size_t c=0;c<2;++c) {
            const float sample=pcm[f*2u+c];
            BOO_CHECK(std::isfinite(sample));
            maxStep=std::max(maxStep,std::abs(sample-previous[c]));previous[c]=sample;
        }
    }
    std::cout << "Late-film seek/edition maximum audio step: " << maxStep << '\n';
    BOO_CHECK(maxStep<.010f);
    return true;
}

bool testFullFilm360sScoreCaptionsAndEditions() {
    using namespace boo;

    FrameContext cut{};
    cut.sampleRate = 44100;
    auto orbitAt = [&](int64_t sample) {
        cut.samplePosition = sample;
        return isOrbitalCutaway(ShowVisualMode::FullFilm360s, cut);
    };
    BOO_CHECK(!orbitAt(295LL * cut.sampleRate - 1) && orbitAt(295LL * cut.sampleRate));
    BOO_CHECK(orbitAt(301LL * cut.sampleRate - 1) && !orbitAt(301LL * cut.sampleRate));
    BOO_CHECK(orbitAt(298LL * cut.sampleRate));
    BOO_CHECK(!isOrbitalCutaway(ShowVisualMode::M2Trilogy180s, cut));
    cut.interactive.exploreActive = true;
    BOO_CHECK(!isOrbitalCutaway(ShowVisualMode::FullFilm360s, cut));
    cut.interactive.exploreActive = false;
    cut.interactive.blendWeight = .5f;
    BOO_CHECK(!isOrbitalCutaway(ShowVisualMode::FullFilm360s, cut));

    // Neighboring terrace compositions blend across these four act boundaries.
    for (const int64_t boundary : {2160000LL, 4800000LL, 7200000LL, 9360000LL}) {
        const auto a = evaluateShowCamera(ShowVisualMode::FullFilm360s, boundary - 1, 48000, 0.5f, false, 1.0f);
        const auto b = evaluateShowCamera(ShowVisualMode::FullFilm360s, boundary, 48000, 0.5f, false, 1.0f);
        for (int i = 0; i < 3; ++i) {
            BOO_CHECK(std::abs(a.eye[i] - b.eye[i]) < 0.005f);
            BOO_CHECK(std::abs(a.target[i] - b.target[i]) < 0.005f);
        }
    }
    // Each city holds its own camera until the actual cut.
    for (const int64_t boundary : {11760000LL, 13200000LL}) {
        const auto earlier = evaluateShowCamera(ShowVisualMode::FullFilm360s, boundary - 480, 48000);
        const auto before = evaluateShowCamera(ShowVisualMode::FullFilm360s, boundary - 1, 48000);
        const auto after = evaluateShowCamera(ShowVisualMode::FullFilm360s, boundary, 48000);
        double cutDistanceSquared = 0;
        for (int i = 0; i < 3; ++i) {
            BOO_CHECK(std::abs(before.eye[i] - earlier.eye[i]) < 0.1f);
            const double delta = after.eye[i] - before.eye[i];
            cutDistanceSquared += delta * delta;
        }
        BOO_CHECK(cutDistanceSquared > 1.0);
    }
    // Verify exact reveal open states at 36.0s (1,728,000), 175.0s (8,400,000), and 342.0s (16,416,000)
    BOO_CHECK(evaluateShowCamera(ShowVisualMode::FullFilm360s, 1728000).revealOpen01 > 0.85f);
    BOO_CHECK(evaluateShowCamera(ShowVisualMode::FullFilm360s, 8400000).revealOpen01 > 0.99f);
    BOO_CHECK(evaluateShowCamera(ShowVisualMode::FullFilm360s, 16416000).revealOpen01 > 0.99f);

    // 2. Verify 7-movement 360.000s (17,280,000-sample) procedural score clickless seeks & Family vs Midnight differentiation
    {
        AudioSynthesizer48k synth;
        synth.setDurationSamples(17280000);
        synth.setEdition(Edition::Family);
        synth.reset(0, 0.85f);

        std::vector<float> buf(480 * 2, 0.0f);
        const int64_t seekTargets[] = {
            480000LL, 2160000LL, 4800000LL, 7200000LL, 8400000LL,
            9360000LL, 11760000LL, 13200000LL, 16416000LL, 17279000LL, 0LL
        };
        for (int64_t tgt : seekTargets) {
            synth.renderFrames(buf.data(), 240, false, false, 0.85f);
            const float prevL = buf[(239) * 2 + 0];
            const float prevR = buf[(239) * 2 + 1];
            synth.seekTo(static_cast<uint64_t>(tgt));
            synth.renderFrames(buf.data(), 480, false, false, 0.85f);

            const float seamStep = std::max(std::abs(buf[0] - prevL), std::abs(buf[1] - prevR));
            float peakAbs = 0.0f;
            for (uint32_t f = 0; f < 480; ++f) {
                peakAbs = std::max(peakAbs, std::max(std::abs(buf[f * 2 + 0]), std::abs(buf[f * 2 + 1])));
            }
            // < 0.010 across the seek crossfade seam (SPEC_v4 Section 13 M6) & finite non-clipping output
            BOO_CHECK(std::isfinite(seamStep) && seamStep < 0.010f);
            BOO_CHECK(peakAbs <= 0.99f);
        }

        // Family vs Midnight score differentiation at Act 3 (175.0s = 8,400,000 samples)
        AudioSynthesizer48k sFam, sMid;
        sFam.setDurationSamples(17280000);
        sMid.setDurationSamples(17280000);
        sFam.setEdition(Edition::Family);
        sMid.setEdition(Edition::Midnight);
        std::vector<float> warm(1024 * 2, 0.0f), outFam(512 * 2, 0.0f), outMid(512 * 2, 0.0f);
        sFam.reset(8400000, 0.85f);
        sMid.reset(8400000, 0.85f);
        sFam.renderFrames(warm.data(), 1024, false, false, 0.85f);
        sMid.renderFrames(warm.data(), 1024, false, false, 0.85f);
        sFam.renderFrames(outFam.data(), 512, false, false, 0.85f);
        sMid.renderFrames(outMid.data(), 512, false, false, 0.85f);
        double diffAccum = 0.0;
        for (size_t i = 0; i < outFam.size(); ++i) {
            diffAccum += std::abs(outFam[i] - outMid[i]);
        }
        BOO_CHECK(diffAccum > 0.5);

        const auto bFam = computeAnalyticalAudioBands(8400000, 48000, 17280000, Edition::Family);
        const auto bMid = computeAnalyticalAudioBands(8400000, 48000, 17280000, Edition::Midnight);
        BOO_CHECK(bFam.rms > 0.05f && bMid.rms > 0.05f);
        BOO_CHECK(std::abs(bFam.high - bMid.high) > 1e-4f || std::abs(bFam.low - bMid.low) > 1e-4f);
    }

    // 3. Verify Family vs Midnight captions, M1/M2 exclusion, and non-medical closing end card
    {
        BOO_CHECK(!evaluateFilmCaption(ShowVisualMode::M1Slice60s, 1728000, 48000, Edition::Family, true).active);
        BOO_CHECK(!evaluateFilmCaption(ShowVisualMode::M2Trilogy180s, 1728000, 48000, Edition::Family, true).active);
        BOO_CHECK(!evaluateFilmCaption(ShowVisualMode::FullFilm360s, 1728000, 48000, Edition::Family, false).active);

        const int64_t cueSamples[] = {384000LL, 1728000LL, 2688000LL, 5376000LL, 8400000LL, 9696000LL, 12096000LL, 13632000LL, 16416000LL};
        for (int64_t smp : cueSamples) {
            const auto cFam = evaluateFilmCaption(ShowVisualMode::FullFilm360s, smp, 48000, Edition::Family, true);
            const auto cMid = evaluateFilmCaption(ShowVisualMode::FullFilm360s, smp, 48000, Edition::Midnight, true);
            BOO_CHECK(cFam.active && cMid.active);
            BOO_CHECK(cFam.alpha > 0.5f && cMid.alpha > 0.5f);
            BOO_CHECK(!cFam.isEndCard && !cMid.isEndCard);
            BOO_CHECK(cFam.text != cMid.text);
            BOO_CHECK(cFam.text.size() <= 64u && cMid.text.size() <= 64u);
        }

        // End card at 355.0s (17,040,000 samples) is active regardless of captions toggle
        const auto endCard = evaluateFilmCaption(ShowVisualMode::FullFilm360s, 17040000, 48000, Edition::Family, false);
        BOO_CHECK(endCard.active && endCard.isEndCard && endCard.alpha > 0.95f);
        BOO_CHECK(endCard.text == "A CELEBRATION OF ORAL CARE - NOT MEDICAL ADVICE.");
    }

    // 4. Verify default settings now target film_360s.json with captions enabled & CLI overrides
    {
        AppSettings def{};
        BOO_CHECK(loadSettingsFromToml(resolveResourcePath("config/default.toml"), def));
        BOO_CHECK(def.cuePath.filename().string() == "film_360s.json");
        BOO_CHECK(def.showCaptions);
        BOO_CHECK(std::abs(def.motionScale - 1.0f) < 1e-6f);

        BOO_CHECK(def.effectsDetail == 1u);
        BOO_CHECK(def.pathTracing == PathTracingLevel::Low && def.dlssMode == DlssMode::Quality);
        BOO_CHECK(parseCommandLineArgs({"--path-tracing", "High", "--dlss", "Balanced"}, def));
        BOO_CHECK(def.pathTracing == PathTracingLevel::High && def.dlssMode == DlssMode::Balanced);
        BOO_CHECK(!parseCommandLineArgs({"--dlss", "fastest"}, def));
        BOO_CHECK(!parseCommandLineArgs({"--path-tracing", "quality"}, def));
        BOO_CHECK(def.rayReconstruction && def.frameGeneration == FrameGenerationMode::Auto && def.reflex == ReflexMode::On);
        BOO_CHECK(parseCommandLineArgs({"--ray-reconstruction", "off", "--frame-generation", "4x", "--reflex", "boost"}, def));
        BOO_CHECK(!def.rayReconstruction && def.frameGeneration == FrameGenerationMode::X4 && def.reflex == ReflexMode::Boost);
        BOO_CHECK(parseCommandLineArgs({"--frame-generation", "5x"}, def) && def.frameGeneration == FrameGenerationMode::X5);
        BOO_CHECK(parseCommandLineArgs({"--frame-generation", "6x"}, def) && def.frameGeneration == FrameGenerationMode::X6);
        BOO_CHECK(!parseCommandLineArgs({"--frame-generation", "7x"}, def));
        BOO_CHECK(availableFrameGenerationMode(FrameGenerationMode::X6,1) == FrameGenerationMode::X2);
        BOO_CHECK(availableFrameGenerationMode(FrameGenerationMode::X5,5) == FrameGenerationMode::X5);
        BOO_CHECK(availableFrameGenerationMode(FrameGenerationMode::X6,0) == FrameGenerationMode::Off);
        BOO_CHECK(nextFrameGenerationMode(FrameGenerationMode::Auto,0) == FrameGenerationMode::Off);
        BOO_CHECK(nextFrameGenerationMode(FrameGenerationMode::X2,1) == FrameGenerationMode::Off);
        BOO_CHECK(nextFrameGenerationMode(FrameGenerationMode::X4,5) == FrameGenerationMode::X5);
        BOO_CHECK(nextFrameGenerationMode(FrameGenerationMode::X5,5) == FrameGenerationMode::X6);
        BOO_CHECK(nextFrameGenerationMode(FrameGenerationMode::X6,8) == FrameGenerationMode::Off);
        BOO_CHECK(!parseCommandLineArgs({"--reflex", "4x"}, def));
        BOO_CHECK(!parseCommandLineArgs({"--ray-reconstruction", "sometimes"}, def));
        BOO_CHECK(!parseCommandLineArgs({"--effects-detail", "extreme"}, def));
        BOO_CHECK(parseCommandLineArgs({"--no-captions", "--reduced-motion", "--enable-spout", "--spout-name", "BooStage_Clean", "--effects-detail", "high"}, def));
        BOO_CHECK(def.effectsDetail == 2u);
        BOO_CHECK(!def.showCaptions);
        BOO_CHECK(std::abs(def.motionScale - 0.35f) < 1e-5f);
        BOO_CHECK(def.enableSpout);
        BOO_CHECK(def.spoutSenderName == "BooStage_Clean");

        SpoutSharedTextureInfo dummyInfo{};
        bool inList = true;
        BOO_CHECK(!querySpoutSenderInfo("NonExistentSender_BooTest_999", dummyInfo, &inList));
        BOO_CHECK(!inList);
    }

    return true;
}

bool testOptionalReflex() {
    using namespace boo;
    AppSettings settings{};
    BOO_CHECK(!settings.disableStreamline && !settings.reflexWarpRequested);
    for (const char* alias : {"warp", "frame_warp", "FrameWarp", "Reflex2"}) {
        BOO_CHECK(parseCommandLineArgs({"--reflex", alias}, settings));
        BOO_CHECK(settings.reflexWarpRequested && settings.reflex == ReflexMode::On);
        BOO_CHECK(parseCommandLineArgs({"--reflex", "Off"}, settings));
        BOO_CHECK(!settings.reflexWarpRequested && settings.reflex == ReflexMode::Off);
    }
    BOO_CHECK(parseCommandLineArgs({"--no-streamline", "--reflex", "warp", "--test-rig"}, settings));
    BOO_CHECK(settings.disableStreamline && !settings.reflexWarpRequested && settings.reflex == ReflexMode::Boost);
    BOO_CHECK(parseCommandLineArgs({"--reflex", "on", "--frame-generation", "off"}, settings));
    BOO_CHECK(settings.disableStreamline && settings.reflex == ReflexMode::On);
    BOO_CHECK(settings.frameGeneration == FrameGenerationMode::Off);

    // Exercise fallback without loading any vendor DLL, in both SDK and plain builds.
    FrameGeneration fg;
    fg.bypass("disabled");
    BOO_CHECK(!fg.attach(nullptr));
    fg.beginSimulation(FrameGenerationMode::Auto, ReflexMode::Boost);
    fg.recordInputMarkers(true, true);
    fg.endSimulation();
    fg.beginRender();
    BOO_CHECK(!fg.needsInputs() && !fg.hasScene() && !fg.needsNativeRecovery());
    fg.beforePresent();
    fg.afterPresent(true);
    const auto stats = fg.stats();
    BOO_CHECK(stats.reflexState == RendererFeatureState::Unavailable && stats.effectiveReflex == ReflexMode::Off);
    BOO_CHECK(stats.state == RendererFeatureState::Unavailable && stats.generatedPerFrame == 0);
    BOO_CHECK(stats.pclMessage == 0 && stats.simToGpuMs == 0 && std::string_view(stats.reflexReason) == "disabled");
    fg.invalidate();
    fg.shutdown();

    constexpr auto automatic = FrameGenerationMode::Auto;
    constexpr auto active = RendererFeatureState::Active;
    BOO_CHECK(frameGenerationReady(automatic, true, true, active));
    BOO_CHECK(!frameGenerationReady(FrameGenerationMode::Off, true, true, active));
    BOO_CHECK(!frameGenerationReady(automatic, false, true, active));
    BOO_CHECK(!frameGenerationReady(automatic, true, false, active));
    for (const auto state : {RendererFeatureState::Off, RendererFeatureState::Idle, RendererFeatureState::Unavailable})
        BOO_CHECK(!frameGenerationReady(automatic, true, true, state));
    BOO_CHECK(reflexSimToGpuMs(20, 15, 22, 1000, 13500) == 12.5);
    BOO_CHECK(reflexSimToGpuMs(20, 21, 22, 1000, 13500) == 0); // previous mode
    BOO_CHECK(reflexSimToGpuMs(20, 15, 84, 1000, 13500) == 0); // stale
    BOO_CHECK(reflexSimToGpuMs(20, 15, 19, 1000, 13500) == 0); // future
    BOO_CHECK(reflexSimToGpuMs(20, 15, 22, 0, 13500) == 0);
    BOO_CHECK(reflexSimToGpuMs(20, 15, 22, 1000, 999) == 0);
    FrameGenerationStats latency;
    FrameGenerationStats::LatencyWindow history{};
    for (size_t i=0; i<20; ++i) history[2+i*2] = static_cast<double>(20-i);
    latency.setLatencySamples(history);
    BOO_CHECK(latency.simToGpuMs == 20 && latency.reflexSamples == 20);
    BOO_CHECK(latency.simToGpuAvgMs == 10.5 && latency.simToGpuP95Ms == 19);
    history.fill(0);
    history[8] = 1;
    latency.setLatencySamples(history);
    BOO_CHECK(latency.reflexSamples == 0 && latency.simToGpuMs == 0 &&
              latency.simToGpuAvgMs == 0 && latency.simToGpuP95Ms == 0);
    return true;
}

bool testMediaPrivacyRedactionAndFaultFallback() {
    using namespace boo;

    // 1. Default settings & default MediaIngestSource are 100% opt-in idle (zero file or camera access)
    AppSettings def{};
    BOO_CHECK(loadSettingsFromToml(resolveResourcePath("config/default.toml"), def));
    BOO_CHECK(def.mediaInputPath.empty());
    BOO_CHECK(!def.enableCameraInput);
    BOO_CHECK(!def.injectMediaFail);

    BOO_CHECK(parseCommandLineArgs(
        {"--media-input", "C:\\Users\\secret_agent\\Videos\\sample.mp4", "--camera-input", "--inject-media-fail"}, def));
    BOO_CHECK(!def.mediaInputPath.empty());
    BOO_CHECK(def.enableCameraInput);
    BOO_CHECK(def.injectMediaFail);

    MediaIngestSource media;
    BOO_CHECK(!media.isActive());
    BOO_CHECK(!media.isLiveCameraActive());
    BOO_CHECK(media.mode() == MediaSourceMode::None);
    BOO_CHECK(media.decodedFrameCount() == 0ULL);
    BOO_CHECK(media.diagnosticCode() == "MEDIA_IDLE_OPT_IN");

    std::vector<uint8_t> nv12;
    uint64_t seq = 0;
    BOO_CHECK(!media.copyLatestNv12Frame(nv12, seq));

    // 2. Missing file under C:\Users\<username>\... must fail gracefully AND redact the username!
    const std::string homeSecretPath = "C:\\Users\\secret_agent_007\\Videos\\missing_orchid_clip.mp4";
    BOO_CHECK(!media.openLocalFile(homeSecretPath, false));
    BOO_CHECK(!media.isActive());
    BOO_CHECK(!media.isLiveCameraActive());
    BOO_CHECK(media.diagnosticCode() == "MEDIA_FILE_NOT_FOUND");
    BOO_CHECK(media.statusReason().find("secret_agent_007") == std::string::npos);

    // 3. Fault injection (--inject-media-fail) on both file and camera paths
    BOO_CHECK(!media.openLocalFile(resolveResourcePath("assets/manifest.json"), true));
    BOO_CHECK(!media.isActive());
    BOO_CHECK(media.diagnosticCode() == "MEDIA_FAULT_INJECTED");

    BOO_CHECK(!media.openLiveCamera(true));
    BOO_CHECK(!media.isActive());
    BOO_CHECK(!media.isLiveCameraActive());
    BOO_CHECK(media.diagnosticCode() == "MEDIA_FAULT_INJECTED");

    // 4. Malformed / truncated MP4 container fixture must be rejected safely without throwing
    const auto corruptMp4 = resolveResourcePath("tests/fixtures/corrupt_sample.mp4");
    BOO_CHECK(!media.openLocalFile(corruptMp4, false));
    BOO_CHECK(!media.isActive());
    BOO_CHECK(!media.isLiveCameraActive());
    BOO_CHECK(!media.copyLatestNv12Frame(nv12, seq));

    media.shutdown();
    return true;
}

bool testRecordedSoundtrackFidelity() {
    using namespace boo;
    constexpr uint32_t frames = 12000u;
    constexpr uint32_t block = 1024u;
    constexpr double radiansPerHz = 6.283185307179586 / 48000.0;
    std::vector<float> source(frames * 2u);
    for (uint32_t i = 0; i < frames; ++i) {
        // A strong bass note and quiet cymbal harmonics sit under distinct left and right attacks.
        source[i * 2u] = static_cast<float>(0.48 * std::sin(i * 96.0 * radiansPerHz) +
                                           0.014 * std::sin(i * 15000.0 * radiansPerHz));
        source[i * 2u + 1u] = static_cast<float>(0.022 * std::sin(i * 11500.0 * radiansPerHz));
        if (i % 73u == 0u) source[i * 2u] = 0.93f;
        if (i % 101u == 0u) source[i * 2u + 1u] = -0.81f;
    }

    for (const bool compact : {false, true}) {
        CustomAudioTrack48k track{};
        track.frameCount = frames;
        if (compact) {
            track.interleavedPcm16.resize(source.size());
            std::transform(source.begin(), source.end(), track.interleavedPcm16.begin(),
                [](float s) { return static_cast<int16_t>(std::lround(s * 32768.0f)); });
        } else {
            track.interleavedStereo = source;
        }
        AudioSynthesizer48k mixer;
        mixer.setCustomTrack(&track);
        mixer.reset(3200u); // Within the recording, clear of the deliberate loop seam.
        std::vector<float> output(block * 2u);
        for (const float volume : {1.0f, 0.37f}) {
            mixer.renderFrames(output.data(), block, false, false, volume); // Settle the volume ramp.
            const size_t sampleOffset = static_cast<size_t>(mixer.primarySamplePosition()) * 2u;
            BOO_CHECK(mixer.renderFrames(output.data(), block, false, false, volume) == block);
            const float tolerance = compact ? 0.00005f : 0.000001f;
            for (size_t i = 0; i < output.size(); ++i) {
                BOO_CHECK(std::abs(output[i] - source[sampleOffset + i] * volume) < tolerance);
            }
        }
    }
    return true;
}

bool testCustomAudioTrackDecoderAndCrossfade() {
    using namespace boo;

    // 1. CLI --audio-file parsing
    AppSettings cfg{};
    BOO_CHECK(parseCommandLineArgs({"--audio-file", "suno_orchid_demo.mp3"}, cfg));
    BOO_CHECK(cfg.audioInputPath == "suno_orchid_demo.mp3");

    // 2. Missing file & fault-injection privacy redaction
    CustomAudioTrack48k badTrack{};
    std::string errMsg;
    BOO_CHECK(!loadCustomAudioFile48k(LR"(C:\Users\secret_composer\éŸ³æ¨‚\å¤œæ›².mp3)", badTrack, &errMsg, false));
    BOO_CHECK(errMsg.find("secret_composer") == std::string::npos);
    // Paths are left out of the message entirely (stronger than redaction).

    errMsg.clear();
    BOO_CHECK(!loadCustomAudioFile48k(resolveResourcePath("assets/manifest.json"), badTrack, &errMsg, true));
    BOO_CHECK(!errMsg.empty());

    // 3. Generate a temporary 44,100 Hz stereo 16-bit PCM WAV file (0.50s warm chord) and decode to 48,000 Hz stereo float
    const std::filesystem::path tmpWav = std::filesystem::temp_directory_path() / L"boo_test_è‡ºåŒ—å¤œæ›²_44k1.wav";
    {
        constexpr uint32_t kSr = 44100u;
        constexpr uint32_t kFrames = 22050u; // 0.50s
        constexpr uint16_t kCh = 2u;
        constexpr uint32_t kDataBytes = kFrames * kCh * sizeof(int16_t);
        std::vector<int16_t> samples(kFrames * kCh);
        for (uint32_t i = 0; i < kFrames; ++i) {
            const double t = static_cast<double>(i) / static_cast<double>(kSr);
            const double sL = 0.45 * std::sin(2.0 * 3.14159265358979323846 * 220.0 * t);
            const double sR = 0.45 * std::sin(2.0 * 3.14159265358979323846 * 329.628 * t);
            samples[i * 2u + 0u] = static_cast<int16_t>(sL * 32767.0);
            samples[i * 2u + 1u] = static_cast<int16_t>(sR * 32767.0);
        }
        std::ofstream out(tmpWav, std::ios::binary);
        const uint32_t riffSize = 36u + kDataBytes;
        const uint32_t fmtSize = 16u;
        const uint16_t audioFmt = 1u;
        const uint32_t byteRate = kSr * kCh * 2u;
        const uint16_t blockAlign = kCh * 2u;
        const uint16_t bitsPerSample = 16u;
        out.write("RIFF", 4);
        out.write(reinterpret_cast<const char*>(&riffSize), 4);
        out.write("WAVEfmt ", 8);
        out.write(reinterpret_cast<const char*>(&fmtSize), 4);
        out.write(reinterpret_cast<const char*>(&audioFmt), 2);
        out.write(reinterpret_cast<const char*>(&kCh), 2);
        out.write(reinterpret_cast<const char*>(&kSr), 4);
        out.write(reinterpret_cast<const char*>(&byteRate), 4);
        out.write(reinterpret_cast<const char*>(&blockAlign), 2);
        out.write(reinterpret_cast<const char*>(&bitsPerSample), 2);
        out.write("data", 4);
        out.write(reinterpret_cast<const char*>(&kDataBytes), 4);
        out.write(reinterpret_cast<const char*>(samples.data()), kDataBytes);
    }

    CustomAudioTrack48k custom{};
    errMsg.clear();
    const bool decodedOk = loadCustomAudioFile48k(tmpWav, custom, &errMsg, false);
    std::error_code rmEc;
    std::filesystem::remove(tmpWav, rmEc);

    if (decodedOk) {
        // 0.50s @ 48 kHz ~= 24,000 frames
        BOO_CHECK(custom.frameCount >= 23500u && custom.frameCount <= 24500u);
        BOO_CHECK(custom.interleavedStereo.size() == custom.frameCount * 2u);
        BOO_CHECK(custom.label == "boo_test_è‡ºåŒ—å¤œæ›²_44k1.wav");
        // A quiet source keeps its authored level through 44.1 -> 48 kHz conversion.
        for (size_t channel = 0; channel < 2u; ++channel) {
            float peak = 0.0f;
            for (size_t frame = 2400u; frame < 21600u; ++frame) {
                peak = std::max(peak, std::abs(custom.interleavedStereo[frame * 2u + channel]));
            }
            BOO_CHECK(std::abs(peak - 0.45f) < 0.005f);
        }
    } else {
        // Fallback synthetic custom buffer if running in a headless server container without Media Foundation codecs
        custom.frameCount = 24000u;
        custom.label = "synthetic_fallback.wav";
        custom.interleavedStereo.resize(custom.frameCount * 2u);
        for (uint64_t i = 0; i < custom.frameCount; ++i) {
            const double t = static_cast<double>(i) / 48000.0;
            custom.interleavedStereo[static_cast<size_t>(i) * 2u + 0u] = static_cast<float>(0.6 * std::sin(6.2831853 * 220.0 * t));
            custom.interleavedStereo[static_cast<size_t>(i) * 2u + 1u] = static_cast<float>(0.6 * std::sin(6.2831853 * 329.628 * t));
        }
    }

    // 4. Verify live clickless crossfade: Built-in RTX Score -> Custom Track -> Built-in RTX Score
    AudioSynthesizer48k synth;
    synth.setDurationSamples(17280000);
    synth.reset(480000, 0.0f);

    std::vector<float> pcm(1024u * 2u, 0.0f);
    auto measure = [&](uint32_t frames, AudioBandSnapshot* outB = nullptr) -> bool {
        pcm.assign(static_cast<size_t>(frames) * 2u, 0.0f);
        synth.renderFrames(pcm.data(), frames, false, false, 0.85f, outB);
        for (const float sample : pcm) BOO_CHECK(std::isfinite(sample));
        return true;
    };

    AudioSynthesizer48k uninterrupted;
    uninterrupted.setDurationSamples(17280000);
    uninterrupted.reset(480000, 0.0f);
    std::vector<float> reference(1025u * 2u);
    uninterrupted.renderFrames(reference.data(), 1025u, false, false, 0.85f);
    BOO_CHECK(measure(1024u));
    synth.setCustomTrack(&custom);
    synth.seekTo(6000u);
    AudioBandSnapshot customBands{};
    BOO_CHECK(measure(1024u, &customBands));
    BOO_CHECK(customBands.rms > 0.02f);
    for (size_t channel = 0; channel < 2u; ++channel) {
        BOO_CHECK(std::abs(pcm[channel] - reference[1024u * 2u + channel]) < 0.00001f);
    }

    const size_t outgoingOffset = static_cast<size_t>(synth.primarySamplePosition()) * 2u;
    synth.setCustomTrack(nullptr);
    synth.seekTo(960000u);
    BOO_CHECK(measure(1024u));
    for (size_t channel = 0; channel < 2u; ++channel) {
        BOO_CHECK(std::abs(pcm[channel] - custom.interleavedStereo[outgoingOffset + channel] * 0.85f) < 0.00001f);
    }

    // 5. Verify bundled 4-track first-party OST assets, cooperative cancellation, compact PCM16, and playlist cycling
    const std::array<std::filesystem::path, AudioEngine::kBundledTrackCount> ostPaths = {
        resolveResourcePath("assets/audio/01_neon_orchid.flac"),
        resolveResourcePath("assets/audio/02_acid_lotus.flac"),
        resolveResourcePath("assets/audio/03_velvet_cipher.flac"),
        resolveResourcePath("assets/audio/04_glass_dragon.flac")
    };
    for (const auto& p : ostPaths) {
        BOO_CHECK(std::filesystem::exists(p));
        BOO_CHECK(std::filesystem::file_size(p) > (3ULL * 1024ULL * 1024ULL));
        std::ifstream file(p, std::ios::binary);
        char signature[4]{};
        BOO_CHECK(file.read(signature, sizeof(signature)));
        BOO_CHECK(std::string(signature, sizeof(signature)) == "fLaC");
    }

    std::atomic<bool> preCancelled{true};
    CustomAudioTrack48k cancelledTrack{};
    BOO_CHECK(!loadCustomAudioFile48k(ostPaths[0], cancelledTrack, &errMsg, false, &preCancelled, true));
    BOO_CHECK(cancelledTrack.frameCount == 0u);

    if (decodedOk) {
        for (const auto& path : ostPaths) {
            CustomAudioTrack48k ost{};
            BOO_CHECK(loadCustomAudioFile48k(path, ost, &errMsg, false, nullptr, true));
            BOO_CHECK(ost.frameCount > (180ULL * 48000ULL));
            BOO_CHECK(ost.interleavedStereo.empty());
            BOO_CHECK(ost.interleavedPcm16.size() == ost.frameCount * 2u);
            AudioSynthesizer48k ostMixer;
            ostMixer.setCustomTrack(&ost);
            ostMixer.reset(48000ULL * 30ULL);
            AudioBandSnapshot ostBands{};
            BOO_CHECK(ostMixer.renderFrames(pcm.data(), 1024u, false, false, 0.85f, &ostBands) == 1024u);
            BOO_CHECK(ostBands.rms > 0.01f);
            const size_t sourceOffset = static_cast<size_t>(ostMixer.primarySamplePosition()) * 2u;
            BOO_CHECK(ostMixer.renderFrames(pcm.data(), 1024u, false, false, 0.85f) == 1024u);
            for (size_t i = 0; i < pcm.size(); ++i) {
                const float mastered = static_cast<float>(ost.interleavedPcm16[sourceOffset + i]) / 32768.0f;
                BOO_CHECK(pcm[i] == mastered * 0.85f);
            }
        }
    }

    AudioEngine ostEngine;
    ostEngine.startBundledSoundtrack(ostPaths, 1u);
    BOO_CHECK(ostEngine.hasBundledSoundtrack());
    BOO_CHECK(ostEngine.activeSoundtrackSlot() == 1u);
    BOO_CHECK(ostEngine.cycleSoundtrackForward() == 2u);
    BOO_CHECK(ostEngine.cycleSoundtrackForward() == 3u);
    BOO_CHECK(ostEngine.cycleSoundtrackForward() == 4u);
    BOO_CHECK(ostEngine.cycleSoundtrackForward() == 0u);
    BOO_CHECK(ostEngine.cycleSoundtrackForward() == 1u);
    BOO_CHECK(ostEngine.cycleSoundtrackBackward() == 0u);
    BOO_CHECK(ostEngine.cycleSoundtrackBackward() == 4u);
    ostEngine.shutdown();

    return true;
}

bool testAudioReactiveFollowerBeatAndFlashSafety() {
    using boo::AudioReactiveFollower;
    using boo::AudioReactiveState;
    const double dt = 1.0 / 60.0;

    // 1. A quiet 2 Hz kick is auto-levelled and yields roughly one beat per kick.
    AudioReactiveFollower f;
    int beats = 0;
    float prevBeat = 0.0f, maxLow = 0.0f;
    for (int i = 0; i < 600; ++i) {
        const double ph = std::fmod(i * dt, 0.5);
        const AudioReactiveState s = f.update(0.02f + 0.10f * static_cast<float>(std::exp(-ph / 0.08)), 0.2f, 0.05f, 0.3f, dt, false);
        BOO_CHECK(s.low >= 0.0f && s.low <= 1.0f && s.beat >= 0.0f && s.beat <= 1.0f);
        if (i > 120) {
            if (s.beat > prevBeat + 0.2f) ++beats;
            maxLow = std::max(maxLow, s.low);
        }
        prevBeat = s.beat;
    }
    BOO_CHECK(beats >= 13 && beats <= 17); // 8 s of 2 Hz kicks
    BOO_CHECK(maxLow > 0.5f);              // 0.12 raw peak normalised by automatic gain

    // 2. Flash safety: an 8 Hz kick can never retrigger the beat 3 or more times per second.
    f.reset();
    beats = 0;
    prevBeat = 0.0f;
    for (int i = 0; i < 600; ++i) {
        const double ph = std::fmod(i * dt, 0.125);
        const AudioReactiveState s = f.update(0.05f + 0.5f * static_cast<float>(std::exp(-ph / 0.02)), 0.2f, 0.1f, 0.3f, dt, false);
        if (s.beat > prevBeat + 0.05f) ++beats;
        prevBeat = s.beat;
    }
    BOO_CHECK(beats < 30);

    // 3. Reduced flash: no beat envelope, band signals halved.
    f.reset();
    float maxBeat = 0.0f;
    maxLow = 0.0f;
    for (int i = 0; i < 600; ++i) {
        const double ph = std::fmod(i * dt, 0.5);
        const AudioReactiveState s = f.update(0.02f + 0.5f * static_cast<float>(std::exp(-ph / 0.08)), 0.2f, 0.1f, 0.3f, dt, true);
        maxBeat = std::max(maxBeat, s.beat);
        maxLow = std::max(maxLow, s.low);
    }
    BOO_CHECK(maxBeat == 0.0f);
    BOO_CHECK(maxLow <= 0.5f);

    // 4. Silence stays silent, hold glides to rest, non-finite input is ignored, packing is RGBA8.
    f.reset();
    AudioReactiveState s{};
    for (int i = 0; i < 300; ++i) s = f.update(0.0f, 0.0f, 0.0f, 0.0f, dt, false);
    BOO_CHECK(s.low == 0.0f && s.mid == 0.0f && s.high == 0.0f && s.beat == 0.0f);
    for (int i = 0; i < 60; ++i) s = f.update(0.9f, 0.9f, 0.9f, 0.9f, dt, false);
    BOO_CHECK(s.low > 0.5f);
    for (int i = 0; i < 180; ++i) s = f.update(0.9f, 0.9f, 0.9f, 0.9f, dt, false, true);
    BOO_CHECK(s.low < 0.01f && s.beat < 0.01f);
    s = f.update(std::nanf(""), std::nanf(""), std::nanf(""), std::nanf(""), dt, false);
    BOO_CHECK(std::isfinite(s.low) && std::isfinite(s.mid) && std::isfinite(s.high) && std::isfinite(s.beat));
    AudioReactiveState full{};
    full.low = 1.0f; full.mid = 0.5f; full.high = 0.0f; full.beat = 1.0f;
    BOO_CHECK(AudioReactiveFollower::pack(full) == 0xFF0080FFu);
    BOO_CHECK(AudioReactiveFollower::pack(AudioReactiveState{}) == 0u);
    return true;
}

// A D3D12 device made before the app identity is declared costs the app its on-disk shader cache: every launch
// then compiles the ray-traced city again, about 25 s on an RTX 5080 Laptop GPU (see d3d12_psdb_helpers.hpp).
bool testAppIdentityPrecedesEveryDevice() {
    size_t creators = 0;
    for (const auto& entry : std::filesystem::recursive_directory_iterator("src")) {
        if (entry.path().extension() != ".cpp") continue;
        std::ifstream file(entry.path(), std::ios::binary);
        const std::string text((std::istreambuf_iterator<char>(file)), {});
        const size_t device = text.find("D3D12CreateDevice(");
        if (device == std::string::npos) continue;
        ++creators;
        if (text.find("    declareD3D12ApplicationIdentity();") > device) {
            std::cerr << entry.path().string() << " creates a D3D12 device without declaring the app identity first\n";
            return false;
        }
    }
    return creators >= 2; // the capability probe and the renderer
}

bool testPipelineCompilerInlineFallbackWhenThreadFails() {
    using namespace boo;
    struct ResetGuard {
        ~ResetGuard() { setSimulatedThreadLaunchFailureForTest(false); }
    } guard;
    setSimulatedThreadLaunchFailureForTest(true);

    auto& progress = StartupProgress::instance();
    StartupProgress::Setup setup{};
    progress.begin(setup);

    PipelineCompiler compiler;
    int ran = 0;
    compiler.start("inline_ok.cso", 1200u, [&] { ++ran; return true; });
    BOO_CHECK(ran == 1 && compiler.waitAll());
    BOO_CHECK(progress.view().shaderBytesTotal == 1200u && progress.view().shaderBytesCompiled == 1200u);

    compiler.start("inline_fail.cso", 800u, [&] { ++ran; return false; });
    BOO_CHECK(ran == 2 && !compiler.waitAll());
    BOO_CHECK(progress.view().shaderBytesTotal == 2000u && progress.view().shaderBytesCompiled == 2000u);

    BOO_CHECK(compileWhilePainting("inline_paint.cso", 400u, [&] { ++ran; return 0L; }) == 0L);
    BOO_CHECK(ran == 3 && progress.view().shaderBytesCompiled == 2400u);

    progress.cancel();
    return true;
}

// Without ray tracing, m2_mesh.hlsl draws the night heron's reflection from its own copy of the bird's flight.
bool testMirrorWitnessMatchesItsReflection() {
    std::ifstream file(boo::resolveResourcePath("assets/shaders/m2_mesh.hlsl"), std::ios::binary);
    const std::string source((std::istreambuf_iterator<char>(file)), {});
    const auto from = source.find("float mirrorWitnessCover("), to = source.find("Targets PSMain(", from);
    BOO_CHECK(from != std::string::npos && to != std::string::npos);
    const std::string shader = source.substr(from, to - from);
    const auto numbersAfter = [&](std::string_view what, size_t count) {
        std::vector<float> numbers;
        size_t at = shader.find(what);
        if (at != std::string::npos) at += what.size();
        while (at < shader.size() && numbers.size() < count) {
            if (std::isdigit(static_cast<unsigned char>(shader[at])) || shader[at] == '-') {
                size_t used = 0;
                try { numbers.push_back(std::stof(shader.substr(at, 16), &used)); } catch (...) { used = 1; }
                at += used;
            } else ++at;
        }
        numbers.resize(count);
        return numbers;
    };
    const float crossing = numbersAfter("dt = time -", 1)[0];
    const auto speed = numbersAfter("velocity = float3(", 3), start = numbersAfter("bird = float3(", 3);
    const auto stroke = numbersAfter("stroke = dt *", 2), lift = numbersAfter("lift =", 2), bend = numbersAfter("hand = lift -", 2);
    BOO_CHECK(crossing == boo::kMirrorWitnessCrossing);
    for (float dt : {-1.f, -0.3f, 0.f, 0.4f, 1.9f}) {
        const auto pose = boo::mirrorWitnessPose(crossing + dt, 1.f);
        const float beat = dt * stroke[0] + stroke[1];
        for (size_t axis = 0; axis < 3; ++axis)
            BOO_CHECK(std::abs(start[axis] + speed[axis] * dt - pose.center[axis]) < 1e-3f);
        BOO_CHECK(std::abs(lift[0] + lift[1] * std::sin(beat) - pose.wingLift) < 1e-3f);
        BOO_CHECK(std::abs(-bend[0] - bend[1] * std::cos(beat) - pose.wingFlex) < 1e-3f);
    }
    return true;
}

// The keepsake light starts with the flight home, and never touches a benchmark, the orbital cut or a Solo.
// The shader's own times must follow the switch and the doorway.
bool testKeepsakeLightSwitch() {
    using namespace boo;
    BOO_CHECK(!keepsakeLightOn(true, false, 332.999, false, false) && keepsakeLightOn(true, false, 333.0, false, false));
    BOO_CHECK(keepsakeLightOn(true, false, 359.99, false, false));
    BOO_CHECK(!keepsakeLightOn(false, false, 340.0, false, false) && !keepsakeLightOn(true, true, 340.0, false, false));
    BOO_CHECK(!keepsakeLightOn(true, false, 340.0, true, false) && !keepsakeLightOn(true, false, 340.0, false, true));
    std::ifstream file(resolveResourcePath("assets/shaders/m2_mesh.hlsl"), std::ios::binary);
    const std::string source((std::istreambuf_iterator<char>(file)), {});
    BOO_CHECK(source.find("(showFlags & 1024u) != 0u") != std::string::npos);
    // The windows give their light, the veins carry it: nothing before the switch, all of it gone at the doorway.
    BOO_CHECK(source.find("smoothstep(334.0f, 337.4f, time)") != std::string::npos && 334.0 > kKeepsakeLightStart);
    BOO_CHECK(source.find("smoothstep(337.6f, 338.4f, time)") != std::string::npos && 338.4 < kKeepsakeDoorway);
    return true;
}

// The bathroom without ray tracing draws its shadows, contact lines and mirror from simple shapes in the shader.
// They must sit where the mesh really is.
bool testKeepsakeRoomMatchesMesh() {
    using namespace boo;
    std::ifstream file(resolveResourcePath("assets/shaders/m2_mesh.hlsl"), std::ios::binary);
    const std::string source((std::istreambuf_iterator<char>(file)), {});
    const auto floatsAfter = [](const std::string& text, std::string_view anchor, size_t count, size_t from = 0) {
        std::vector<float> out;
        size_t at = text.find(anchor, from);
        if (at == std::string::npos) return out;
        at += anchor.size();
        while (at < text.size() && out.size() < count) {
            const char ch = text[at];
            const bool inIdent = at > 0u &&
                (std::isalnum(static_cast<unsigned char>(text[at - 1u])) || text[at - 1u] == '_');
            const bool neg = ch == '-' && at + 1u < text.size() &&
                (std::isdigit(static_cast<unsigned char>(text[at + 1u])) || text[at + 1u] == '.');
            if (!inIdent && (std::isdigit(static_cast<unsigned char>(ch)) || neg)) {
                char* next = nullptr;
                out.push_back(std::strtof(text.c_str() + at, &next));
                at = next > text.c_str() + at ? static_cast<size_t>(next - text.c_str()) : at + 1u;
            } else {
                ++at;
            }
        }
        return out;
    };
    // Every number in the braces after a constant's name.
    const auto numbers = [&](const std::string& name) {
        std::vector<float> out;
        size_t at = source.find("static const float4 " + name);
        if (at == std::string::npos) return out;
        at = source.find('{', at);
        const size_t end = source.find("};", at);
        std::string body = source.substr(at, end - at);
        for (size_t c; (c = body.find("//")) != std::string::npos;) body.erase(c, body.find('\n', c) - c);
        for (size_t c = body.find("float4("); c != std::string::npos; c = body.find("float4(", c + 1u)) {
            const char* s = body.c_str() + c + 7u;
            for (int k = 0; k < 4; ++k) { char* next = nullptr; out.push_back(std::strtof(s, &next)); s = next + 2; }
        }
        return out;
    };
    const auto counterTopVals = floatsAfter(source, "static const float kCounterTop =", 1);
    BOO_CHECK(counterTopVals.size() == 1u);
    const float counterTop = counterTopVals[0];
    const auto objects = numbers("kCounterObjects["), leaves = numbers("kPlantLeaves[");
    BOO_CHECK(objects.size() == 20u && leaves.size() == 48u);
    Bmesh room;
    BOO_CHECK(loadBmesh(resolveResourcePath("assets/meshes/dawn_alcove.bmesh"), room));
    const auto boxWhere = [&](uint32_t part, uint32_t material, auto&& keep) {
        std::array<float, 6> b{1e9f, 1e9f, 1e9f, -1e9f, -1e9f, -1e9f};
        for (const auto& piece : room.submeshes) {
            if (piece.part != part || piece.material != material) continue;
            for (uint32_t v = 0; v < piece.vertexCount; ++v) {
                const float* p = room.vertices[piece.firstVertex + v].positionMaterial;
                if (!keep(p)) continue;
                for (int k = 0; k < 3; ++k) { b[k] = std::min(b[k], p[k]); b[k + 3] = std::max(b[k + 3], p[k]); }
            }
        }
        return b;
    };
    const auto box = [&](uint32_t part, uint32_t material) {
        return boxWhere(part, material, [](const float*) { return true; });
    };
    const auto near = [](float a, float b, float slack) { return std::abs(a - b) <= slack; };
    // The planter, tumbler, bottle and vase: one round body each in its part and material.
    for (const auto& [index, part, material] : {std::array<uint32_t, 3>{0u, 234u, 25u}, std::array<uint32_t, 3>{2u, 233u, 25u},
                                                std::array<uint32_t, 3>{3u, 233u, 35u}, std::array<uint32_t, 3>{4u, 233u, 4u}}) {
        const auto b = box(part, material);
        const float* o = &objects[index * 4u];
        BOO_CHECK(near(0.5f * (b[0] + b[3]), o[0], 0.004f) && near(0.5f * (b[2] + b[5]), o[1], 0.004f));
        BOO_CHECK(near(0.5f * (b[3] - b[0]), o[2], 0.0025f));
        BOO_CHECK(b[4] > counterTop + o[3] - 0.002f && b[4] < counterTop + o[3] + 0.030f);
    }
    // The basin: an oval 1.385 times as wide as it is deep.
    const auto basin = box(232u, 27u);
    BOO_CHECK(source.find("kBasinRound = float3(1.0f, 1.0f, 1.385f)") != std::string::npos);
    BOO_CHECK(source.find("kBasin = float4(-0.180f, 6.245f * 1.385f, 0.246f, 0.132f)") != std::string::npos);
    BOO_CHECK(near(0.5f * (basin[0] + basin[3]), -0.180f, 0.004f) && near(0.5f * (basin[2] + basin[5]), 6.245f, 0.004f));
    BOO_CHECK(near(0.5f * (basin[3] - basin[0]), 0.246f, 0.008f) && near(0.5f * (basin[5] - basin[2]) * 1.385f, 0.246f, 0.008f));
    BOO_CHECK(near(basin[4], counterTop + 0.132f, 0.002f));

    // The two windows in sunThroughRoomWindows.
    const size_t winFrom = source.find("float sunThroughRoomWindows(");
    const size_t winTo = source.find("\n}", winFrom);
    BOO_CHECK(winFrom != std::string::npos && winTo != std::string::npos);
    const std::string winBody = source.substr(winFrom, winTo - winFrom);
    const size_t winZAt = winBody.find("if (sun.z");
    BOO_CHECK(winZAt != std::string::npos);
    const auto rx = floatsAfter(winBody, "max(", 1);
    const auto ry = floatsAfter(winBody, "softSpan(q.x,", 2), rz = floatsAfter(winBody, "softSpan(q.y,", 2);
    const auto fz = floatsAfter(winBody, "max(", 1, winZAt);
    const auto fx = floatsAfter(winBody, "softSpan(q.x,", 2, winZAt), fy = floatsAfter(winBody, "softSpan(q.y,", 2, winZAt);
    BOO_CHECK(rx.size() == 1u && ry.size() == 2u && rz.size() == 2u && fz.size() == 1u && fx.size() == 2u && fy.size() == 2u);
    const auto winRight = boxWhere(237u, 40u, [](const float* p) { return p[0] > 1.50f && p[2] < 6.65f; });
    const auto winFront = boxWhere(237u, 40u, [](const float* p) { return p[0] < 1.50f && p[2] < 6.65f; });
    BOO_CHECK(near(0.5f * (winRight[0] + winRight[3]), rx[0], 0.004f));
    BOO_CHECK(near(winRight[1], ry[0], 0.015f) && near(winRight[4], ry[1], 0.025f));
    BOO_CHECK(near(winRight[2], rz[0], 0.015f) && near(winRight[5], rz[1], 0.015f));
    BOO_CHECK(near(0.5f * (winFront[2] + winFront[5]), fz[0], 0.004f));
    BOO_CHECK(near(winFront[0], fx[0], 0.015f) && near(winFront[3], fx[1], 0.015f));
    BOO_CHECK(near(winFront[1], fy[0], 0.015f) && near(winFront[4], fy[1], 0.025f));

    const size_t sunFrom = source.find("float3 roomSun(");
    const size_t sunTo = source.find("\n}", sunFrom);
    BOO_CHECK(sunFrom != std::string::npos && sunTo != std::string::npos);
    const std::string sunBody = source.substr(sunFrom, sunTo - sunFrom);

    // The faucet's upright body (isolated from the basin's drain/overflow and the side lever) and its spout arch.
    const float* faucet = &objects[4];
    const auto faucetBody = boxWhere(232u, 23u, [](const float* p) { return p[1] >= 3.715f && p[1] <= 3.725f && p[2] > 6.42f; });
    BOO_CHECK(near(0.5f * (faucetBody[0] + faucetBody[3]), faucet[0], 0.004f) &&
              near(0.5f * (faucetBody[2] + faucetBody[5]), faucet[1], 0.004f));
    BOO_CHECK(near(0.5f * (faucetBody[3] - faucetBody[0]), faucet[2], 0.0025f));
    const auto spoutX = floatsAfter(sunBody, "float s = (", 1);
    const auto archCenter = floatsAfter(sunBody, "p.yz + sun.yz * s - float2(", 2);
    const auto archPipe = floatsAfter(sunBody, "abs(length(q) -", 2);
    BOO_CHECK(spoutX.size() == 1u && archCenter.size() == 2u && archPipe.size() == 2u);
    BOO_CHECK(near(spoutX[0], faucet[0], 1e-4f) && near(archCenter[0], counterTop + faucet[3], 0.002f) &&
              near(archCenter[1], faucet[1] - archPipe[0], 0.002f));
    BOO_CHECK(near(box(232u, 23u)[4], archCenter[0] + archPipe[0] + archPipe[1], 0.003f));

    const auto towel = box(233u, 33u);
    BOO_CHECK(source.find("float2(0.195f, 6.115f)) - float2(0.1025f, 0.071f)") != std::string::npos);
    BOO_CHECK(near(towel[0], 0.0925f, 0.006f) && near(towel[3], 0.2975f, 0.006f) && near(towel[2], 6.044f, 0.008f) && near(towel[5], 6.186f, 0.008f));

    // The mirror's stadium shadow in roomSun against the bronze bezel and glass, plus the reflected wall sconce.
    const size_t mirrorAt = sunBody.find("partId != 230u");
    BOO_CHECK(mirrorAt != std::string::npos);
    const auto mirrorZ = floatsAfter(sunBody, "float s = (", 1, mirrorAt);
    const auto mirrorCenter = floatsAfter(sunBody, "p.xy + sun.xy * s - float2(", 2, mirrorAt);
    const auto mirrorSpan = floatsAfter(sunBody, ") - float2(", 2, mirrorAt);
    const auto mirrorRadius = floatsAfter(sunBody, "length(q) -", 1, mirrorAt);
    BOO_CHECK(mirrorZ.size() == 1u && mirrorCenter.size() == 2u && mirrorSpan.size() == 2u && mirrorRadius.size() == 1u);
    const auto bezel = box(230u, 38u), mirror = box(230u, 34u);
    BOO_CHECK(near(bezel[0], mirrorCenter[0] - mirrorSpan[0] - mirrorRadius[0], 0.004f) &&
              near(bezel[3], mirrorCenter[0] + mirrorSpan[0] + mirrorRadius[0], 0.004f));
    BOO_CHECK(near(bezel[1], mirrorCenter[1] - mirrorSpan[1] - mirrorRadius[0], 0.004f) &&
              near(bezel[4], mirrorCenter[1] + mirrorSpan[1] + mirrorRadius[0], 0.004f));
    BOO_CHECK(near(bezel[2], mirrorZ[0], 0.004f) && near(0.5f * (mirror[2] + mirror[5]), mirrorZ[0], 0.004f));
    BOO_CHECK(near(mirror[0], bezel[0] + 0.008f, 0.004f) && near(mirror[3], bezel[3] - 0.008f, 0.004f));
    BOO_CHECK(near(mirror[1], bezel[1] + 0.008f, 0.004f) && near(mirror[4], bezel[4] - 0.008f, 0.004f));
    const size_t mirroredAt = source.find("float3 mirroredRoom(");
    BOO_CHECK(mirroredAt != std::string::npos);
    const auto sconceSeg = floatsAfter(source, "raySegmentDistance(p, d, float3(", 6, mirroredAt);
    BOO_CHECK(sconceSeg.size() == 6u);
    const auto sconce = box(238u, 15u);
    for (const size_t end : {0u, 3u}) { // It stands upright: both ends lie on its middle line.
        BOO_CHECK(near(0.5f * (sconce[0] + sconce[3]), sconceSeg[end], 0.004f) &&
                  near(0.5f * (sconce[2] + sconce[5]), sconceSeg[end + 2u], 0.004f));
    }
    BOO_CHECK(near(sconce[1], sconceSeg[1], 0.008f) && near(sconce[4], sconceSeg[4], 0.008f));

    // The floating cabinet and counter slab box in roomSun.
    const size_t cabAt = sunBody.find("partId != 231u");
    BOO_CHECK(cabAt != std::string::npos && sunBody.find(", kCounterTop,", cabAt) != std::string::npos);
    const auto cabMin = floatsAfter(sunBody, "float3 a = (float3(", 3, cabAt);
    const auto cabMaxXZ = floatsAfter(sunBody, "float3 b = (float3(", 2, cabAt);
    BOO_CHECK(cabMin.size() == 3u && cabMaxXZ.size() == 2u);
    const auto oakCab = box(231u, 26u), marbleAll = box(231u, 31u);
    const auto counterSlab = boxWhere(231u, 31u, [](const float* p) { return p[2] < 6.51f; });
    BOO_CHECK(near(oakCab[1], cabMin[1], 0.003f) && near(counterSlab[4], counterTop, 0.003f));
    BOO_CHECK(near(marbleAll[0], cabMin[0], 0.004f) && near(marbleAll[3], cabMaxXZ[0], 0.004f));
    BOO_CHECK(near(marbleAll[2], cabMin[2], 0.004f) && near(marbleAll[5], cabMaxXZ[1], 0.004f));

    // Each leaf's ellipse, seen from the sun, lies on the plant.
    const auto dot = [](const std::array<float, 3>& a, const float* b) { return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]; };
    const float length = std::sqrt(0.80f * 0.80f + 0.34f * 0.34f + 0.49f * 0.49f);
    const std::array<float, 3> sun{0.80f / length, 0.34f / length, -0.49f / length};
    const float flat = std::hypot(sun[0], sun[2]);
    const std::array<float, 3> across{-sun[2] / flat, 0.0f, sun[0] / flat};
    const std::array<float, 3> up{across[1] * sun[2] - across[2] * sun[1], across[2] * sun[0] - across[0] * sun[2],
                                  across[0] * sun[1] - across[1] * sun[0]};
    for (size_t leaf = 0; leaf < 6u; ++leaf) {
        const float* middle = &leaves[leaf * 8u];
        const float* turn = middle + 4;
        uint32_t inside = 0;
        for (const auto& piece : room.submeshes) {
            if (piece.part != 234u || piece.material != 29u) continue;
            for (uint32_t v = 0; v < piece.vertexCount; ++v) {
                const float* p = room.vertices[piece.firstVertex + v].positionMaterial;
                const float x = dot(across, p) - middle[0], y = dot(up, p) - middle[1], depth = dot(sun, p) - middle[2];
                inside += std::abs(depth) < 0.08f && std::hypot(x * turn[0] + y * turn[1], x * turn[2] + y * turn[3]) < 1.0f;
            }
        }
        BOO_CHECK(inside > 500u);
    }
    return true;
}

std::string stripCCommentsForTest(std::string_view raw) {
    std::string out;
    out.reserve(raw.size());
    for (size_t i = 0; i < raw.size();) {
        if (i + 1u < raw.size() && raw[i] == '/' && raw[i + 1u] == '/') {
            i += 2u;
            while (i < raw.size() && raw[i] != '\n') ++i;
        } else if (i + 1u < raw.size() && raw[i] == '/' && raw[i + 1u] == '*') {
            i += 2u;
            while (i + 1u < raw.size() && !(raw[i] == '*' && raw[i + 1u] == '/')) ++i;
            i = std::min(raw.size(), i + 2u);
        } else {
            out.push_back(raw[i++]);
        }
    }
    return out;
}

std::string extractFunctionBodyForTest(const std::string& clean, std::string_view signature, size_t* outEnd = nullptr) {
    for (size_t pos = clean.find(signature); pos != std::string::npos; pos = clean.find(signature, pos + 1u)) {
        size_t paren = clean.find('(', pos);
        if (paren == std::string::npos) return {};
        int pDepth = 0;
        size_t p = paren;
        for (; p < clean.size(); ++p) {
            if (clean[p] == '(') ++pDepth;
            else if (clean[p] == ')' && --pDepth == 0) { ++p; break; }
        }
        while (p < clean.size() && std::isspace(static_cast<unsigned char>(clean[p]))) ++p;
        if (p >= clean.size() || clean[p] != '{') continue; // skip forward declarations
        int bDepth = 0;
        const size_t bodyStart = p + 1u;
        for (; p < clean.size(); ++p) {
            if (clean[p] == '{') ++bDepth;
            else if (clean[p] == '}' && --bDepth == 0) {
                if (outEnd) *outEnd = p + 1u;
                return clean.substr(bodyStart, p - bodyStart);
            }
        }
        return {};
    }
    return {};
}

// So that a search does not depend on how the source is spaced.
std::string withoutSpacesForTest(std::string text) {
    std::erase_if(text, [](unsigned char ch) { return std::isspace(ch) != 0; });
    return text;
}

// The condition under which a call is made: that of the nearest if before it, without spaces. Empty without one.
std::string conditionOfCallForTest(const std::string& body, std::string_view call) {
    const std::string text = withoutSpacesForTest(body);
    const size_t at = text.find(call);
    const size_t from = at == std::string::npos ? at : text.rfind("if(", at);
    if (from == std::string::npos) return {};
    int depth = 0;
    for (size_t i = from + 2u; i < at; ++i) {
        depth += text[i] == '(' ? 1 : text[i] == ')' ? -1 : 0;
        if (depth == 0) return text.substr(from + 3u, i - from - 3u);
    }
    return {};
}

// Secondary hits and bounces must evaluate the same keepsake lights as surfaces seen directly, and on the same ones.
bool testKeepsakeLightReachesTracedHits() {
    std::ifstream file(boo::resolveResourcePath("assets/shaders/m2_mesh.hlsl"), std::ios::binary);
    const std::string raw((std::istreambuf_iterator<char>(file)), {});
    const std::string shader = stripCCommentsForTest(raw);
    const std::string traceSceneEx = extractFunctionBodyForTest(shader, "bool traceSceneEx(");
    const std::string traceMirrorScene = extractFunctionBodyForTest(shader, "bool traceMirrorScene(");
    const std::string traceBathroomGiRay = extractFunctionBodyForTest(shader, "void traceBathroomGiRay(");
    const std::string traceDiffusePath = extractFunctionBodyForTest(shader, "float3 traceDiffusePath(");
    BOO_CHECK(!traceSceneEx.empty() && !traceMirrorScene.empty() &&
              !traceBathroomGiRay.empty() && !traceDiffusePath.empty());
    const auto calledIf = [](const std::string& body, std::string_view call, std::initializer_list<std::string_view> needs) {
        const std::string condition = conditionOfCallForTest(body, call);
        return !condition.empty() && std::all_of(needs.begin(), needs.end(), [&](std::string_view need) {
            return condition.find(need) != std::string::npos;
        });
    };
    BOO_CHECK(calledIf(traceSceneEx, "keepsakeWindowLight(", {"keepsakeLightEnabled()", "act==2u", "time<338.5f"}));
    // The veins run through the flower's petals, which are parts 10 to 16 near the middle of the scene.
    for (const std::string* body : {&traceSceneEx, &traceMirrorScene})
        BOO_CHECK(calledIf(*body, "keepsakeVein(", {">=10u", "<=16u", "<3.0f"}));
    // The pool lies on top of the marble counter: part 231, material 31.
    for (const std::string* body : {&traceSceneEx, &traceBathroomGiRay, &traceDiffusePath})
        BOO_CHECK(calledIf(*body, "keepsakePool(", {"keepsakeLightEnabled()", "==231u", "==31u", ".y>0.7f"}));
    return true;
}

// The partial glass snapshot box in trilogy_renderer.cpp must cover glassSceneRefraction's furthest sample.
bool testGlassSnapshotCoversRefractionReach() {
    const auto failMissing = [&](const char* what) {
        std::cerr << "  [FAIL] GlassSnapshotCoversRefractionReach: missing pattern '" << what << "'\n";
        return false;
    };
    const auto readFloatAt = [](const std::string& s, size_t at, float& out, size_t* after = nullptr) {
        if (at >= s.size() || (!std::isdigit(static_cast<unsigned char>(s[at])) && s[at] != '.')) return false;
        char* end = nullptr;
        out = std::strtof(s.c_str() + at, &end);
        if (end == s.c_str() + at) return false;
        size_t pos = static_cast<size_t>(end - s.c_str());
        if (pos < s.size() && s[pos] == 'f') ++pos;
        if (after) *after = pos;
        return true;
    };

    std::ifstream hlslFile(boo::resolveResourcePath("assets/shaders/m2_mesh.hlsl"), std::ios::binary);
    const std::string shader = withoutSpacesForTest(
        stripCCommentsForTest(std::string((std::istreambuf_iterator<char>(hlslFile)), {})));
    size_t fnEnd = 0;
    const std::string refractBody = extractFunctionBodyForTest(shader, "boolglassSceneRefraction(", &fnEnd);
    if (refractBody.empty()) return failMissing("glassSceneRefraction");

    // The shift is limited for round glass and for petals, and petals bend a little more at their edge.
    float roundLimit = 0.0f, flatLimit = 0.0f, edgeShift = 0.0f;
    {
        constexpr std::string_view limit = "deltaLimit=roundGlass?";
        const size_t limitAt = refractBody.find(limit);
        size_t after = 0;
        if (limitAt == std::string::npos || !readFloatAt(refractBody, limitAt + limit.size(), roundLimit, &after) ||
            refractBody.compare(after, 1u, ":") != 0 || !readFloatAt(refractBody, after + 1u, flatLimit))
            return failMissing("deltaLimit = roundGlass ? <limit> : <limit>");
    }
    {
        const size_t callAt = shader.find("glassSceneRefraction(", fnEnd);
        const size_t shiftAt = callAt == std::string::npos ? callAt : shader.rfind("edgeShift=-outward", callAt);
        const size_t factorAt = shiftAt == std::string::npos ? shiftAt : shader.find("*(", shiftAt);
        if (factorAt == std::string::npos || factorAt >= callAt || !readFloatAt(shader, factorAt + 2u, edgeShift))
            return failMissing("petal edgeShift (0.030f)");
    }
    // The picture itself is taken at the whole shift, red a little nearer and blue a little further out.
    float furthestTap = 1.0f;
    {
        constexpr std::string_view tap = "baseUv+delta*";
        size_t taps = 0;
        for (size_t at = refractBody.find(tap); at != std::string::npos; at = refractBody.find(tap, at + 1u), ++taps) {
            float factor = 0.0f;
            if (!readFloatAt(refractBody, at + tap.size(), factor)) return failMissing("a colour tap's factor");
            furthestTap = std::max(furthestTap, factor);
        }
        if (taps != 2u || refractBody.find("refrUv=baseUv+delta;") == std::string::npos)
            return failMissing("the picture's tap, the red one and the blue one");
    }
    float padFactor = 0.0f, padPixels = 0.0f;
    {
        std::ifstream cppFile(boo::resolveResourcePath("src/render/trilogy_renderer.cpp"), std::ios::binary);
        const std::string cpp = withoutSpacesForTest(
            stripCCommentsForTest(std::string((std::istreambuf_iterator<char>(cppFile)), {})));
        constexpr std::string_view prefix = "constfloatpad=std::ceil(", middle = "*float(height))+";
        const size_t padAt = cpp.find(prefix);
        size_t after = 0;
        if (padAt == std::string::npos || !readFloatAt(cpp, padAt + prefix.size(), padFactor, &after) ||
            cpp.compare(after, middle.size(), middle) != 0 || !readFloatAt(cpp, after + middle.size(), padPixels))
            return failMissing("const float pad=std::ceil(<factor>*float(height))+<pixels>;");
    }

    const double roundReach = double(roundLimit) * double(furthestTap);
    const double petalReach = (double(flatLimit) + double(edgeShift)) * double(furthestTap);
    const double required = std::max(roundReach, petalReach);
    // Two pixels more for the filter, which also reads the neighbours.
    if (double(padFactor) + 1e-6 < required || padPixels < 2.0f) {
        std::cerr << "  [FAIL] GlassSnapshotCoversRefractionReach: the box is wider by " << padFactor << " of the height and "
                  << padPixels << " pixels; it needs " << required << " (round " << roundReach << ", petal " << petalReach
                  << ") and 2 pixels\n";
        return false;
    }
    return true;
}

// The scene's pixel shaders write UAVs, so the GPU shades hidden surfaces too unless [earlydepthstencil] stands
// directly on the entry point. On any other function the attribute is ignored without a warning.
bool testSceneShadersTestDepthFirst() {
    constexpr std::string_view attribute = "[earlydepthstencil]";
    size_t entries = 0;
    for (const char* name : {"assets/shaders/m2_mesh.hlsl", "assets/shaders/m2_facade_ps.hlsl"}) {
        std::ifstream file(boo::resolveResourcePath(name), std::ios::binary);
        std::string source((std::istreambuf_iterator<char>(file)), {});
        std::erase(source, '\r');
        for (const char* entry : {"\nTargets PSMain(", "\nTargets PSMediaFacade("}) {
            const size_t at = source.find(entry);
            if (at == std::string::npos) continue;
            BOO_CHECK(at >= attribute.size() && source.compare(at - attribute.size(), attribute.size(), attribute) == 0);
            ++entries;
        }
    }
    BOO_CHECK(entries == 2);
    return true;
}

// Every shipped shader must run on every Direct3D 12 GPU the app supports. Intel Iris Xe graphics has no
// double-precision or 64-bit integer math: a shader that asks for either cannot be built there, and the app
// falls back to its test picture (Store versions 1.0.0 to 1.1.12 did). DXC types a choice between two plain
// numbers (c ? 0.5 : 1.0) as double, so such literals need an f.
bool testShadersRunOnEveryGpu() {
    // Beside this executable, where the build puts them: from the source tree (as CTest runs it) the relative
    // path finds only the .hlsl sources.
    char* program = nullptr;
    std::filesystem::path folder;
    if (_get_pgmptr(&program) == 0 && program) folder = std::filesystem::path(program).parent_path() / "assets" / "shaders";
    std::error_code ec;
    if (!std::filesystem::exists(folder, ec)) folder = boo::resolveResourcePath("assets/shaders");
    // The raster film, Safe and Lite load these even on GPUs without optional
    // shader features. Include the M1 fallback and Explore accumulation paths.
    constexpr const char* rasterShaders[] = {
        "m0_test_vs.cso", "m0_test_ps.cso", "m1_raster_scene.cso",
        "m1_bloom_down.cso", "m1_bloom_up.cso", "m1_composite_vs.cso", "m1_composite.cso",
        "m1_present_hud.cso", "m1_present_clean.cso", "m1_hud_cache.cso", "m1_hud_cache_clean.cso",
        "m1_present_cached.cso", "m1_present_cached_frame_generation.cso", "m1_present_frame_generation.cso",
        "m1_present_clean_frame_generation.cso", "m1_particles_sub_cs.cso",
        "m1_particles_vs.cso", "m1_particles_ps.cso", "m1_tensor_sub_cs.cso",
        "m1_nv12_pack_cs.cso", "m2_mesh_vs.cso", "m2_depth_cutout_ps.cso",
        "m2_mesh_ps.cso", "m2_mesh_city_ps.cso", "m2_facade_ps.cso", "m2_mesh_glass_ps.cso",
        "m2_mesh_cutout_ps.cso", "m2_sky_vs.cso", "m2_sky_ps.cso",
        "m2_accum_vs.cso", "m2_accum_blend_ps.cso", "m2_accum_resolve_ps.cso",
        "m2_motion_vs.cso", "m2_motion_ps.cso", "m2_motion_cutout_ps.cso", "m2_sky_motion_ps.cso"
    };
    for (const char* name : rasterShaders) {
        std::ifstream file(folder / name, std::ios::binary);
        const std::vector<char> bytes((std::istreambuf_iterator<char>(file)), {});
        if (bytes.size() <= 32 || std::memcmp(bytes.data(), "DXBC", 4) != 0) {
            std::cout << "  Missing or invalid raster shader: " << name << std::endl;
            BOO_CHECK(false);
        }
        const auto read32 = [&](size_t at) { uint32_t v = 0; if (at + 4 <= bytes.size()) std::memcpy(&v, bytes.data() + at, 4); return v; };
        bool foundFeatures = false, foundDxil = false;
        uint64_t features = 0;
        uint32_t version = 0;
        for (uint32_t part = 0, parts = read32(28); part < parts && part < 64; ++part) {
            const size_t at = read32(32 + 4 * static_cast<size_t>(part));
            if (at + 16 > bytes.size()) continue;
            if (std::memcmp(bytes.data() + at, "SFI0", 4) == 0 && read32(at + 4) >= 8) {
                std::memcpy(&features, bytes.data() + at + 8, 8);
                foundFeatures = true;
            }
            if (std::memcmp(bytes.data() + at, "DXIL", 4) == 0 && read32(at + 4) >= 8) {
                version = read32(at + 8);
                foundDxil = true;
            }
        }
        if (!foundFeatures || !foundDxil || features != 0 || (version & 0xffu) != 0x60u) {
            std::cout << "  Raster shader requires optional features or is not SM 6.0: " << name << std::endl;
            BOO_CHECK(false);
        }
    }
    size_t checked = 0;
    for (const auto& entry : std::filesystem::directory_iterator(folder, ec)) {
        if (entry.path().extension() != ".cso") continue;
        std::ifstream file(entry.path(), std::ios::binary);
        const std::vector<char> bytes((std::istreambuf_iterator<char>(file)), {});
        BOO_CHECK(bytes.size() > 32 && std::memcmp(bytes.data(), "DXBC", 4) == 0);
        const auto read32 = [&](size_t at) { uint32_t v = 0; if (at + 4 <= bytes.size()) std::memcpy(&v, bytes.data() + at, 4); return v; };
        uint64_t features = 0; // the container's SFI0 part: what the shader requires of the GPU
        for (uint32_t part = 0, parts = read32(28); part < parts && part < 64; ++part) {
            const size_t at = read32(32 + 4 * static_cast<size_t>(part));
            if (at + 16 <= bytes.size() && std::memcmp(bytes.data() + at, "SFI0", 4) == 0) std::memcpy(&features, bytes.data() + at + 8, 8);
        }
        constexpr uint64_t kDoubles = 0x1, kDoubleExtensions = 0x20, kInt64 = 0x8000;
        if ((features & (kDoubles | kDoubleExtensions | kInt64)) != 0) {
            std::cout << "  " << entry.path().filename().string() << " needs double or 64-bit integer math" << std::endl;
            BOO_CHECK(false);
        }
        ++checked;
    }
    BOO_CHECK(checked > 30);

    // Verify m2_facade_ps.cso ISG1 inputs match m2_mesh_vs.cso OSG1 outputs (semantic, index, register, mask).
    struct SigElem { std::string name; uint32_t semIdx, sysVal, reg; uint8_t mask, rwMask; };
    auto readSig = [&](const char* csoName, const char* fourcc) -> std::vector<SigElem> {
        std::vector<SigElem> out;
        std::ifstream f(folder / csoName, std::ios::binary);
        const std::vector<char> b((std::istreambuf_iterator<char>(f)), {});
        if (b.size() <= 32 || std::memcmp(b.data(), "DXBC", 4) != 0) return out;
        auto r32 = [&](size_t at) { uint32_t v = 0; if (at + 4 <= b.size()) std::memcpy(&v, b.data() + at, 4); return v; };
        for (uint32_t part = 0, parts = r32(28); part < parts && part < 64; ++part) {
            const size_t at = r32(32 + 4 * static_cast<size_t>(part));
            if (at + 16 > b.size() || std::memcmp(b.data() + at, fourcc, 4) != 0) continue;
            const size_t base = at + 8;
            const uint32_t count = r32(base);
            for (uint32_t e = 0; e < count; ++e) {
                const size_t eo = base + 8 + static_cast<size_t>(e) * 32; // ISG1/OSG1 32-byte records
                if (eo + 32 > b.size()) break;
                const uint32_t nameOff = r32(eo + 4);
                std::string sem;
                for (size_t k = base + nameOff; k < b.size() && b[k] != '\0'; ++k) sem.push_back(b[k]);
                out.push_back({std::move(sem), r32(eo + 8), r32(eo + 12), r32(eo + 20),
                               static_cast<uint8_t>(b[eo + 24]), static_cast<uint8_t>(b[eo + 25])});
            }
        }
        return out;
    };
    const auto vsOut = readSig("m2_mesh_vs.cso", "OSG1");
    const auto psIn  = readSig("m2_facade_ps.cso", "ISG1");
    BOO_CHECK(!vsOut.empty() && !psIn.empty());
    for (const auto& pe : psIn) {
        if (pe.sysVal != 0u && pe.name != "SV_Position") continue; // rasterizer-generated SV_IsFrontFace
        bool matched = false;
        for (const auto& ve : vsOut) {
            if (ve.name == pe.name && ve.semIdx == pe.semIdx && ve.reg == pe.reg && (ve.mask & pe.rwMask) == pe.rwMask) {
                matched = true;
                break;
            }
        }
        if (!matched) {
            std::cout << "  m2_facade_ps.cso input mismatch vs m2_mesh_vs.cso: " << pe.name << pe.semIdx << "\n";
            BOO_CHECK(false);
        }
    }
    return true;
}

bool testUiTextLanguages() {
    using boo::UiText;
    BOO_CHECK(boo::uiLanguageCount() == 25);
    BOO_CHECK(std::string(boo::uiLanguageTag(0)) == "en-US");
    for (size_t lang = 0; lang < boo::uiLanguageCount(); ++lang) {
        for (uint32_t id = 0; id < static_cast<uint32_t>(UiText::Count); ++id) {
            const std::wstring text = boo::uiTextAt(lang, static_cast<UiText>(id));
            // The words of the start-up list are short in some scripts.
            const bool stepWords = id >= static_cast<uint32_t>(UiText::LoadingDevice);
            BOO_CHECK(text.size() > (id == static_cast<uint32_t>(UiText::Loading) || stepWords ? 2u : 8u));
            // Every translation of the other strings keeps the product name; the box body keeps the API name.
            if (!stepWords && id != static_cast<uint32_t>(UiText::GraphicsFailureBody) && id != static_cast<uint32_t>(UiText::Loading))
                BOO_CHECK(text.find(L"BOO SAH SAH") != std::wstring::npos);
            if (id == static_cast<uint32_t>(UiText::UnsupportedGpuBody)) BOO_CHECK(text.find(L"Direct3D 12") != std::wstring::npos);
            if (lang > 0) BOO_CHECK(text != boo::uiTextAt(0, static_cast<UiText>(id)));
        }
    }
    // Windows LANGIDs: fr-FR, zh-CN, zh-TW, zh-HK, pt-PT, ar-SA; an unlisted language (Greek) falls back to English.
    BOO_CHECK(boo::uiTextForLanguage(UiText::UnsupportedGpuTitle, 0x040C) == boo::uiTextAt(1, UiText::UnsupportedGpuTitle));
    const wchar_t* simplified = boo::uiTextForLanguage(UiText::UnsupportedGpuTitle, 0x0804);
    const wchar_t* traditional = boo::uiTextForLanguage(UiText::UnsupportedGpuTitle, 0x0404);
    BOO_CHECK(simplified != traditional);
    BOO_CHECK(boo::uiTextForLanguage(UiText::UnsupportedGpuTitle, 0x0C04) == traditional);
    BOO_CHECK(boo::uiTextForLanguage(UiText::UnsupportedGpuTitle, 0x0816) == boo::uiTextForLanguage(UiText::UnsupportedGpuTitle, 0x0416));
    BOO_CHECK(boo::uiTextForLanguage(UiText::UnsupportedGpuTitle, 0x0408) == boo::uiTextAt(0, UiText::UnsupportedGpuTitle));
    BOO_CHECK(boo::uiLanguageIsRightToLeft(0x0401));
    BOO_CHECK(!boo::uiLanguageIsRightToLeft(0x0409) && !boo::uiLanguageIsRightToLeft(0x0408));
    return true;
}

bool testResultsStartupAndComparison() {
    using namespace boo;
    UiStrings::instance().clear();
    StartupTimingState state;
    BOO_CHECK(parseStartupTiming("BOO_STARTUP_1 \"2.1.1.0\" 123 58.0 7.0", state));
    BOO_CHECK(state.coldSeconds && *state.coldSeconds == 58.0 && state.warmSeconds && *state.warmSeconds == 7.0);
    BOO_CHECK(!startupIsCold(state, "2.1.1.0", 123, false));
    BOO_CHECK(startupIsCold(state, "2.1.2.0", 123, false));
    BOO_CHECK(startupIsCold(state, "2.1.1.0", 124, false));
    BOO_CHECK(startupIsCold(state, "2.1.1.0", 123, true));
    BOO_CHECK(!startupIsCold(state, "2.1.1.0", 0, false));
    BOO_CHECK(startupIsCold(state, "2.1.2.0", 0, false));
    BOO_CHECK(startupIsCold(state, "2.1.1.0", 0, true));

    auto newBuild = state;
    BOO_CHECK(recordStartupTiming(newBuild, "2.1.2.0", 123, false, 41.0));
    BOO_CHECK(newBuild.build == "2.1.2.0" && newBuild.driverVersion == 123 &&
              newBuild.coldSeconds == 41.0 && !newBuild.warmSeconds);
    BOO_CHECK(!recordStartupTiming(newBuild, "2.1.2.0", 123, false, 6.0));
    BOO_CHECK(newBuild.coldSeconds == 41.0 && newBuild.warmSeconds == 6.0);
    auto newDriver = state;
    BOO_CHECK(recordStartupTiming(newDriver, "2.1.1.0", 124, false, 42.0));
    BOO_CHECK(newDriver.driverVersion == 124 && newDriver.coldSeconds == 42.0 && !newDriver.warmSeconds);
    auto clearedCache = state;
    BOO_CHECK(recordStartupTiming(clearedCache, "2.1.1.0", 123, true, 43.0));
    BOO_CHECK(clearedCache.coldSeconds == 43.0 && clearedCache.warmSeconds == 7.0);
    auto unknownDriver = state;
    BOO_CHECK(!recordStartupTiming(unknownDriver, "2.1.1.0", 0, false, 8.0));
    BOO_CHECK(unknownDriver.driverVersion == 0 && unknownDriver.coldSeconds == 58.0 &&
              unknownDriver.warmSeconds == 8.0);
    BOO_CHECK(!startupIsCold(unknownDriver, "2.1.1.0", 0, false));
    BOO_CHECK(recordStartupTiming(unknownDriver, "2.1.2.0", 0, false, 44.0));
    BOO_CHECK(unknownDriver.driverVersion == 0 && unknownDriver.coldSeconds == 44.0 &&
              !unknownDriver.warmSeconds);

    AppSettings normal{};
    BOO_CHECK(startupTimingShouldSave(normal));
    BOO_CHECK(parseCommandLineArgs({"--cold-shader-cache"}, normal));
    BOO_CHECK(startupTimingShouldSave(normal));
    const std::vector<std::vector<std::string>> automationArgs = {
        {"--duration-seconds", "0"}, {"--duration-seconds", "5"}, {"--start-seconds", "0"},
        {"--legacy-m0-visual"}, {"--force-warp"}, {"--no-activate"},
        {"--no-activate", "--mute", "--windowed", "--preset", "safe", "--legacy-m0-visual"},
        {"--inject-device-lost"}, {"--warp-full-path"}, {"--slow-driver-ms", "5"},
        {"--simulate-video-budget-mb", "2560"}
    };
    for (const auto& args : automationArgs) {
        AppSettings automation{};
        BOO_CHECK(parseCommandLineArgs(args, automation));
        BOO_CHECK(!startupTimingShouldSave(automation));
    }
    BOO_CHECK(!parseStartupTiming("BOO_STARTUP_1 corrupt", state));
    BOO_CHECK(startupIsCold(state, "2.1.1.0", 123, false));
    BOO_CHECK(resultsComparisonLine(100, 104) == resultText(ResultText::SameAsReference));
    BOO_CHECK(resultsComparisonLine(100, 105) == resultText(ResultText::SameAsReference));
    BOO_CHECK(resultsComparisonLine(100, 95) == resultText(ResultText::SameAsReference));
    BOO_CHECK(resultsComparisonLine(100, 105.1).find(L"faster") != std::wstring::npos);
    BOO_CHECK(resultsComparisonLine(100, 94.9).find(L"slower") != std::wstring::npos);
    BOO_CHECK(resultsComparisonLine(100, 106) == L"6% faster than the RTX 5080 reference");
    BOO_CHECK(resultsComparisonLine(100, 94) == L"6% slower than the RTX 5080 reference");
    BOO_CHECK(resultsComparisonLine(0, 1).empty());
    BOO_CHECK(resultsComparisonLine(1, std::numeric_limits<double>::infinity()).empty());
    return true;
}

// The string catalogs: every language has every key, protected tokens survive translation, every
// caption the film can show has a catalog entry, and every HUD label fits its box in every language.
bool testUiStringCatalogs() {
    using namespace boo;
    const std::filesystem::path dir = "assets/strings";
    const std::vector<std::string> languages = uiAvailableLanguages(dir);
    BOO_CHECK(languages.size() == 25);

    UiStrings catalog;
    BOO_CHECK(catalog.load(dir, "en-US"));
    BOO_CHECK(!catalog.active()); // English never uses the text atlas

    // Every caption line the film or the NPU solo can show resolves to a catalog key.
    size_t captionLines = 0;
    for (const ShowVisualMode mode : {ShowVisualMode::FullFilm360s, ShowVisualMode::SoloNPU}) {
        for (const Edition edition : {Edition::Family, Edition::Midnight}) {
            std::string last;
            for (int half = 0; half <= 720; ++half) {
                const CaptionLine cap = evaluateFilmCaption(mode, static_cast<int64_t>(half) * 24000, 48000, edition, true);
                if (!cap.active || std::string(cap.text) == last) continue;
                last = std::string(cap.text);
                ++captionLines;
                if (catalog.captionKey(last).empty()) std::cout << "  caption not in catalog: " << last << "\n";
                BOO_CHECK(!catalog.captionKey(last).empty());
            }
        }
    }
    BOO_CHECK(captionLines >= 24);

    std::vector<std::string> keys;
    {
        const JsonParseResult source = parseJsonFile(dir / "en-US.json");
        BOO_CHECK(source.ok);
        for (const auto& [key, entry] : source.value.find("strings")->asObject()) keys.push_back(key);
    }
    // 107 interface strings plus 114 results strings.
    static_assert(static_cast<size_t>(ResultText::Count) == 114);
    BOO_CHECK(keys.size() == 221);
    BOO_CHECK(std::find(keys.begin(), keys.end(), "win.preset_lite") != keys.end());
    BOO_CHECK(std::find(keys.begin(), keys.end(), "hud.wipe_dxr_on") != keys.end());
    BOO_CHECK(std::find(keys.begin(), keys.end(), "hud.state_idle") != keys.end());
    BOO_CHECK(std::find(keys.begin(), keys.end(), "hud.play_again") != keys.end());
    BOO_CHECK(std::find(keys.begin(), keys.end(), "notice.quality_lowered") != keys.end());
    BOO_CHECK(std::find(keys.begin(), keys.end(), "notice.lite_low_memory") != keys.end());

    UiTextLayer layer;
    size_t problems = 0;
    for (const std::string& tag : languages) {
        BOO_CHECK(catalog.load(dir, tag));
        const auto& signs = cityBlimpSigns(catalog.languageTag());
        BOO_CHECK(signs.languageTag == tag);
        const auto checkFace = [&](const BlimpSignFace& face, const char* key) {
            const auto* text = catalog.active() ? catalog.find(key) : catalog.findEnglish(key);
            return text && face.text == *text && face.width > 0 && face.height > 0 &&
                   face.rows.size() == ((face.width+3)/4)*face.height &&
                   face.rows.find_first_not_of('0') != std::string_view::npos;
        };
        BOO_CHECK(checkFace(signs.front,"blimp.bloomLate"));
        BOO_CHECK(checkFace(signs.back,"blimp.stayWild"));
        if (tag == "en-US") continue;
        BOO_CHECK(catalog.active() && catalog.languageTag() == tag);
        BOO_CHECK(catalog.rightToLeft() == (tag == "ar-SA"));
        for (const std::string& key : keys) {
            const std::wstring* text = catalog.find(key);
            if (!text || text->empty()) { std::cout << "  " << tag << " is missing " << key << "\n"; ++problems; continue; }
            const auto keeps = [&](const wchar_t* token) { return text->find(token) != std::wstring::npos; };
            bool ok = true;
            if (key == "hud.act") ok = keeps(L"{n}");
            if (key == "hud.mode_film" || key == "hud.mode_free") ok = keeps(L"F:");
            if (key == "hud.bench") ok = keeps(L"[B]");
            if (key == "hud.all") ok = keeps(L"[") && keeps(L"]");
            if (key == "hud.ost.synth") ok = keeps(L"RTX");
            if (key == "hud.ost.custom") ok = keeps(L"MP3+");
            if (key == "notice.lite_low_memory") ok = keeps(L"Lite");
            if (!ok) { std::cout << "  " << tag << " " << key << " lost a protected token\n"; ++problems; }
        }
        if (layer.ready()) {
            for (uint32_t uiScale = 1; uiScale <= 3; ++uiScale) {
                for (uint32_t i = 0; i < static_cast<uint32_t>(UiLabel::Count); ++i) {
                    const float fit = layer.labelFit(catalog, static_cast<UiLabel>(i), uiScale);
                    if (fit < UiTextLayer::kMinLabelFit - 0.01f) {
                        std::cout << "  " << tag << " " << uiLabelSpec(static_cast<UiLabel>(i)).key << " does not fit at HUD scale " << uiScale << "\n";
                        ++problems;
                    }
                }
            }
        }
    }
    BOO_CHECK(problems == 0);

    // The pseudo-language exercises the same path with accented, longer text.
    BOO_CHECK(catalog.load(dir, "qps-ploc") && catalog.active() && catalog.size() == keys.size());
    // A language without a catalog, and English, both leave the glyph tables in charge.
    BOO_CHECK(catalog.load(dir, "el-GR") && !catalog.active());
    BOO_CHECK(catalog.load(dir, "en-US") && !catalog.active());
    BOO_CHECK(catalog.textOr("notice.quality_lowered", L"fallback") ==
              L"Lowered detail to keep the film smooth on this PC");
    {
        UiTextLayer englishLayer;
        if (englishLayer.ready()) {
            const std::wstring notice = catalog.textOr("notice.lite_low_memory", L"");
            const auto frame = englishLayer.prepare(catalog, 1, &notice, 18.0f, 800.0f);
            BOO_CHECK(frame.captionValid && frame.captionDirty && !frame.labelsDirty);
        }
    }

    BOO_CHECK(uiMatchLanguage({"pt-PT"}, languages) == "pt-BR");
    BOO_CHECK(uiMatchLanguage({"zh-Hant-HK"}, languages) == "zh-TW");
    BOO_CHECK(uiMatchLanguage({"zh-Hans-SG"}, languages) == "zh-CN");
    BOO_CHECK(uiMatchLanguage({"nn-NO"}, languages) == "nb-NO");
    BOO_CHECK(uiMatchLanguage({"el-GR", "fr-CA"}, languages) == "fr-FR");
    BOO_CHECK(uiMatchLanguage({"en-GB", "de-DE"}, languages) == "en-US");
    BOO_CHECK(uiMatchLanguage({"el-GR"}, languages) == "en-US");
    return true;
}

bool testLiveCodecSeparationAndIdempotency() {
    using namespace boo;
    static_assert(LiveAcceleratorOrchestra::kCodecInitWaitMs == 120000u);
    static_assert(LiveAcceleratorOrchestra::kCodecExactFrameWaitMs == 120000u);
    static_assert(LiveAcceleratorOrchestra::kCodecLiveEncodeMs == 80u);
    static_assert(LiveAcceleratorOrchestra::kCodecStallMs == 400u);

    // 1. WARP adapter must never start or report hardware codec readiness.
    {
        LiveAcceleratorOrchestra warp;
        warp.initialize(0, 0, true, true, true, true);
        BOO_CHECK(!warp.cudaHardwareAvailable());
        BOO_CHECK(!warp.tensorHardwareAvailable());
        BOO_CHECK(!warp.codecReadyNoWait());
        BOO_CHECK(!warp.waitForCodecReady(200u));
        warp.startCodec(0, 0, true);
        BOO_CHECK(!warp.codecReadyNoWait());
        warp.shutdown();
    }

    // 2. Invalid/non-existent adapter LUID fails init cleanly without hanging and keeps codecReadyNoWait false.
    {
        LiveAcceleratorOrchestra bad;
        bad.startCodec(0x7FFFFFFF, 0x7FFFFFFF, false);
        BOO_CHECK(!bad.waitForCodecReady(LiveAcceleratorOrchestra::kCodecInitWaitMs));
        BOO_CHECK(!bad.codecReadyNoWait());
        bad.shutdown();
    }

    // 3. Core + codec together, and calling startCodec() twice leaves CUDA/Tensor core handles unchanged.
    // A call that waits for the encoder is slow every time. One that a busy PC interrupted is quick when repeated.
    double callMs = 200.0;
    for (int attempt = 0; attempt < 3 && callMs >= 200.0; ++attempt) {
        LiveAcceleratorOrchestra both;
        both.initializeCore(0, 0, false, true, true);
        const uintptr_t coreBefore = both.coreHandleIdentityForTest();
        const auto t0 = std::chrono::steady_clock::now();
        both.startCodec();
        both.startCodec(); // Idempotent second call must not touch core or restart worker.
        const bool nonBlockingProbe = both.codecReadyNoWait();
        (void)nonBlockingProbe;
        callMs = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
        BOO_CHECK(both.coreHandleIdentityForTest() == coreBefore);
        (void)both.waitForCodecReady(LiveAcceleratorOrchestra::kCodecInitWaitMs);
        BOO_CHECK(both.coreHandleIdentityForTest() == coreBefore);
        both.shutdown();
    }
    BOO_CHECK(callMs < 200.0);

    // 4. Cold codec-first start (zero LUID resolved automatically), then initializeCore() does not stop codec.
    {
        LiveAcceleratorOrchestra codecFirst;
        codecFirst.startCodec();
        const bool hadCodec = codecFirst.waitForCodecReady(LiveAcceleratorOrchestra::kCodecInitWaitMs);
        codecFirst.initializeCore(0, 0, false, true, true);
        BOO_CHECK(codecFirst.codecReadyNoWait() == hadCodec);
        const uintptr_t coreAfter = codecFirst.coreHandleIdentityForTest();
        codecFirst.startCodec();
        BOO_CHECK(codecFirst.coreHandleIdentityForTest() == coreAfter);
        BOO_CHECK(codecFirst.codecReadyNoWait() == hadCodec);
        codecFirst.shutdown();
    }
    return true;
}

// Waits for another thread. The wait ends with its answer; the limit only ends a hang, so it can be long: a busy PC
// can leave a thread without a core for half a minute.
constexpr std::chrono::seconds kAnswerLimit{60};
constexpr uint32_t kAnswerLimitMs = 60000u;

template <typename Done>
bool waitUntil(const Done& done) {
    const auto deadline = std::chrono::steady_clock::now() + kAnswerLimit;
    while (!done()) {
        if (std::chrono::steady_clock::now() > deadline) return false;
        std::this_thread::sleep_for(std::chrono::milliseconds(2));
    }
    return true;
}

struct FakeMediaConfig {
    std::mutex mtx;
    std::condition_variable cv;
    bool blockActivation = false;
    bool blockFirstRead = false;
    bool blockSteadyRead = false;
    bool ignoreCancel = false;
    bool releaseAll = false;
    bool latePublishAfterCancel = false;
    std::atomic<uint32_t> blockedCalls{0}; // Times a worker had to wait, not counting sessions already stopped.
    std::atomic<uint32_t> returnedAfterStop{0};
    std::atomic<uint32_t> cancelCalls{0};
    std::atomic<uint32_t> cancelOnUiThread{0};
    std::thread::id uiThreadId{};
};

std::shared_ptr<FakeMediaConfig> gFakeMediaCfg;

struct FakeMediaScope {
    std::shared_ptr<FakeMediaConfig> cfg;
    explicit FakeMediaScope(std::shared_ptr<FakeMediaConfig> c) : cfg(std::move(c)) {
        cfg->uiThreadId = std::this_thread::get_id();
        gFakeMediaCfg = cfg;
    }
    ~FakeMediaScope() {
        if (gFakeMediaCfg == cfg) gFakeMediaCfg.reset();
        if (cfg) {
            {
                std::lock_guard<std::mutex> lk(cfg->mtx);
                cfg->releaseAll = true;
            }
            cfg->cv.notify_all();
        }
    }
    FakeMediaScope(const FakeMediaScope&) = delete;
    FakeMediaScope& operator=(const FakeMediaScope&) = delete;
};

class FakeBlockingMediaBackend final : public boo::MediaIngestSource::TestSessionBackend {
public:
    explicit FakeBlockingMediaBackend(std::shared_ptr<FakeMediaConfig> cfg) : cfg_(std::move(cfg)) {}

    bool activate(boo::MediaSourceMode, const std::filesystem::path&, const std::atomic<bool>& stopRequested) override {
        if (!cfg_) return false;
        return !cfg_->blockActivation || block(stopRequested);
    }

    bool readFrame(uint32_t frameIndex, std::vector<uint8_t>& outNv12, const std::atomic<bool>& stopRequested) override {
        if (!cfg_) return false;
        const bool shouldBlock = (frameIndex == 0u && cfg_->blockFirstRead) || (frameIndex > 0u && cfg_->blockSteadyRead);
        if (shouldBlock && !block(stopRequested)) return false;
        outNv12.assign(boo::MediaIngestSource::kNv12ByteSize, static_cast<uint8_t>(64u + (frameIndex & 0x3Fu)));
        return true;
    }

    void cancel() noexcept override {
        // Under the lock: between a worker's check and its wait, the wake-up would be lost and the worker stuck.
        std::unique_lock<std::mutex> lk;
        if (cfg_) lk = std::unique_lock<std::mutex>(cfg_->mtx);
        cancelled_.store(true, std::memory_order_release);
        if (cfg_) {
            cfg_->cancelCalls.fetch_add(1u, std::memory_order_relaxed);
            if (std::this_thread::get_id() == cfg_->uiThreadId) {
                cfg_->cancelOnUiThread.fetch_add(1u, std::memory_order_relaxed);
            }
            cfg_->cv.notify_all();
        }
    }

private:
    // False once the session was stopped, unless this fake is told to deliver late.
    bool block(const std::atomic<bool>& stopRequested) {
        const auto stopped = [&] { return cancelled_.load() || stopRequested.load(); };
        const auto released = [&] { return cfg_->releaseAll || (!cfg_->ignoreCancel && stopped()); };
        std::unique_lock<std::mutex> lk(cfg_->mtx);
        if (!released()) cfg_->blockedCalls.fetch_add(1u);
        cfg_->cv.wait(lk, released);
        const bool afterStop = stopped();
        if (afterStop && cfg_->latePublishAfterCancel) cfg_->returnedAfterStop.fetch_add(1u);
        return cfg_->latePublishAfterCancel || !afterStop;
    }

    std::shared_ptr<FakeMediaConfig> cfg_;
    std::atomic<bool> cancelled_{false};
};

std::shared_ptr<boo::MediaIngestSource::TestSessionBackend> makeFakeBlockingMediaBackend() {
    return std::make_shared<FakeBlockingMediaBackend>(gFakeMediaCfg);
}

bool testMediaFoundationBlockingReaperAndCapacity() {
    using namespace boo;
    const auto waitZeroLive = [](MediaIngestSource& src) {
        return waitUntil([&] { return src.liveSessionCountForTest() == 0u; });
    };

    // On a busy PC the worker thread may not have started within a short open timeout, and the timeout would then
    // prove nothing. Wait longer until the worker really was blocked when the time ran out.
    const auto timesOutWhileBlocked = [](MediaIngestSource& src, FakeMediaConfig& cfg, const auto& open) {
        for (const uint32_t openMs : {60u, 600u, 6000u, kAnswerLimitMs}) {
            src.setTimeoutsForTest(openMs, 200u);
            if (open()) return false;
            if (cfg.blockedCalls.load() > 0u) return true;
        }
        return false;
    };

    // A file may take long to open. A camera that says nothing for a few seconds is not coming.
    static_assert(MediaIngestSource::kCameraOpenTimeoutMs == 3500u && MediaIngestSource::kFileOpenTimeoutMs == 30000u);
    BOO_CHECK(MediaIngestSource{}.openTimeoutForTest(MediaSourceMode::LocalVideoFile) == MediaIngestSource::kFileOpenTimeoutMs);
    BOO_CHECK(MediaIngestSource{}.openTimeoutForTest(MediaSourceMode::LiveCamera) == MediaIngestSource::kCameraOpenTimeoutMs);

    // 1. Blocked activation: open times out, cancels off UI thread, and reaps cleanly once unblocked.
    {
        auto cfg = std::make_shared<FakeMediaConfig>();
        cfg->blockActivation = true;

        MediaIngestSource src;
        FakeMediaScope fakeScope(cfg);
        src.setTestBackendFactoryForTest(&makeFakeBlockingMediaBackend);
        BOO_CHECK(timesOutWhileBlocked(src, *cfg, [&] { return src.openLiveCamera(false); }));
        BOO_CHECK(src.diagnosticCode() == "MEDIA_OPEN_TIMEOUT");
        BOO_CHECK(!src.isActive() && !src.isLiveCameraActive());
        BOO_CHECK(waitZeroLive(src));
        BOO_CHECK(cfg->cancelCalls.load() >= 1u);
        BOO_CHECK(cfg->cancelOnUiThread.load() == 0u);
    }

    // 2. Blocked first read: open times out and cleans up off UI thread.
    {
        auto cfg = std::make_shared<FakeMediaConfig>();
        cfg->blockFirstRead = true;

        MediaIngestSource src;
        FakeMediaScope fakeScope(cfg);
        src.setTestBackendFactoryForTest(&makeFakeBlockingMediaBackend);
        BOO_CHECK(timesOutWhileBlocked(src, *cfg, [&] { return src.openLocalFile("fake_first_read.mp4", false); }));
        BOO_CHECK(src.diagnosticCode() == "MEDIA_OPEN_TIMEOUT");
        BOO_CHECK(!src.isActive());
        BOO_CHECK(waitZeroLive(src));
        BOO_CHECK(cfg->cancelOnUiThread.load() == 0u);
    }

    // 3. Blocked steady read + late completion after off + shutdown past timeout (process-lifetime registry keeps thread alive safely).
    double shutdownMs = 400.0;
    for (int attempt = 0; attempt < 3 && shutdownMs >= 400.0; ++attempt) {
        auto cfg = std::make_shared<FakeMediaConfig>();
        cfg->blockSteadyRead = true;
        cfg->ignoreCancel = true;
        cfg->latePublishAfterCancel = true;

        {
            MediaIngestSource src;
            FakeMediaScope fakeScope(cfg);
            src.setTestBackendFactoryForTest(&makeFakeBlockingMediaBackend);
            src.setTimeoutsForTest(kAnswerLimitMs, 60u); // The open must succeed; only the later read is meant to block.
            BOO_CHECK(src.openLiveCamera(false));
            BOO_CHECK(src.isActive() && src.isLiveCameraActive());

            BOO_CHECK(waitUntil([&] { return cfg->blockedCalls.load() > 0u; }));

            // Shutdown revokes immediately and returns after bounded wait without std::terminate.
            const auto t0 = std::chrono::steady_clock::now();
            src.shutdown();
            shutdownMs = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
            BOO_CHECK(!src.isActive() && !src.isLiveCameraActive());
            std::vector<uint8_t> nv12;
            uint64_t seq = 0;
            BOO_CHECK(!src.copyLatestNv12Frame(nv12, seq));

            // Now let the blocked steady read finish late: must NOT resurrect status or frames.
            {
                std::lock_guard<std::mutex> lk(cfg->mtx);
                cfg->releaseAll = true;
            }
            cfg->cv.notify_all();
            BOO_CHECK(waitZeroLive(src));
            BOO_CHECK(cfg->returnedAfterStop.load() >= 1u);
            BOO_CHECK(!src.isActive() && !src.isLiveCameraActive());
            BOO_CHECK(!src.copyLatestNv12Frame(nv12, seq));
            BOO_CHECK(cfg->cancelOnUiThread.load() == 0u);
        }
    }
    BOO_CHECK(shutdownMs < 400.0);

    // 4. Capacity cap (max 4 live sessions): 5th open fails fast as MEDIA_SESSION_BUSY without blocking.
    {
        auto cfg = std::make_shared<FakeMediaConfig>();
        cfg->blockActivation = true;
        cfg->ignoreCancel = true;

        MediaIngestSource src;
        FakeMediaScope fakeScope(cfg);
        src.setTestBackendFactoryForTest(&makeFakeBlockingMediaBackend);
        src.setTimeoutsForTest(25u, 40u);
        for (size_t i = 0; i < MediaIngestSource::kMaxLiveSessions; ++i) {
            BOO_CHECK(!src.openLocalFile("stuck.mp4", false));
            BOO_CHECK(src.diagnosticCode() == "MEDIA_OPEN_TIMEOUT");
        }
        BOO_CHECK(src.liveSessionCountForTest() == MediaIngestSource::kMaxLiveSessions);

        double busyMs = 50.0;
        for (int attempt = 0; attempt < 3 && busyMs >= 50.0; ++attempt) {
            const auto tBusy0 = std::chrono::steady_clock::now();
            BOO_CHECK(!src.openLocalFile("fifth_should_fail_fast.mp4", false));
            busyMs = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - tBusy0).count();
            BOO_CHECK(src.diagnosticCode() == "MEDIA_SESSION_BUSY");
        }
        BOO_CHECK(busyMs < 50.0);

        {
            std::lock_guard<std::mutex> lk(cfg->mtx);
            cfg->releaseAll = true;
        }
        cfg->cv.notify_all();
        BOO_CHECK(waitZeroLive(src));
    }

    // 5. 20 rapid replacements: each revokes the one before and the number of sessions stays bounded. A camera that
    // replaces a file and a file that replaces a camera each have to be quick. The median leaves out single tries
    // that a busy PC interrupted.
    {
        auto cfg = std::make_shared<FakeMediaConfig>();
        cfg->blockSteadyRead = true;

        MediaIngestSource src;
        FakeMediaScope fakeScope(cfg);
        src.setTestBackendFactoryForTest(&makeFakeBlockingMediaBackend);
        src.setTimeoutsForTest(kAnswerLimitMs, kAnswerLimitMs);
        std::array<std::vector<double>, 2> openTimesMs; // Files, cameras
        for (int i = 0; i < 20; ++i) {
            const bool asCamera = (i & 1) != 0;
            // Replaced sessions end on their own threads. On a busy PC they may need a moment before the next fits.
            BOO_CHECK(waitUntil([&] { return src.liveSessionCountForTest() < MediaIngestSource::kMaxLiveSessions; }));
            const auto t0 = std::chrono::steady_clock::now();
            const bool opened = asCamera ? src.openLiveCamera(false) : src.openLocalFile("rapid.mp4", false);
            const double openMs = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
            BOO_CHECK(opened);
            openTimesMs[asCamera].push_back(openMs);
            BOO_CHECK(src.isActive());
            BOO_CHECK(src.isLiveCameraActive() == asCamera);
            BOO_CHECK(src.liveSessionCountForTest() <= MediaIngestSource::kMaxLiveSessions);
        }
        for (std::vector<double>& times : openTimesMs) {
            std::sort(times.begin(), times.end());
            BOO_CHECK(times.size() == 10u && 0.5 * (times[4] + times[5]) < 200.0);
        }
        // This reader answers a stop, so the wait for it ends with its answer and leaves no session behind.
        src.shutdown();
        BOO_CHECK(src.liveSessionCountForTest() == 0u);
        BOO_CHECK(!src.isActive() && !src.isLiveCameraActive());
        BOO_CHECK(cfg->cancelOnUiThread.load() == 0u);
    }

    return true;
}

// A dialog blocks the player's loop, and with it the camera's stop key and stall check. The player stops the
// session before it opens one; from then on nothing but a new request may bring the camera back.
bool testDialogsWaitForACleanFrame() {
    using namespace boo;
    using C = TransportCommand;
    using Queue = std::vector<C>;
    DialogsAfterCleanFrame dialogs;
    // Asked for while loading: both wait for the first frame, once each and in order.
    BOO_CHECK(!dialogs.cleanFrameShown());
    BOO_CHECK(dialogs.hold(C::OpenWorldPortal) && dialogs.hold(C::ShowMapAttribution) && dialogs.hold(C::OpenWorldPortal));
    BOO_CHECK((dialogs.presented(false) == Queue{C::OpenWorldPortal, C::ShowMapAttribution}));
    BOO_CHECK(!dialogs.hold(C::OpenWorldPortal)); // The window shows a clean frame: open at once.
    BOO_CHECK(dialogs.presented(false).empty());

    // A camera frame is on screen. A menu has already stopped the camera, so its own stop() finds nothing to stop.
    // Its last picture is still there, and every dialog waits, however many frames that takes.
    BOO_CHECK(dialogs.presented(true).empty() && !dialogs.cleanFrameShown());
    BOO_CHECK(dialogs.hold(C::RunFilmBenchmark) && dialogs.hold(C::OpenAudioFileDialog));
    BOO_CHECK(dialogs.presented(true).empty());
    BOO_CHECK((dialogs.presented(false) == Queue{C::RunFilmBenchmark, C::OpenAudioFileDialog}));
    BOO_CHECK(dialogs.cleanFrameShown() && dialogs.presented(false).empty());

    // After a visible camera frame, an occluded clean present leaves the window dirty until a visible clean frame.
    BOO_CHECK(dialogs.presented(true, true).empty() && !dialogs.cleanFrameShown());
    BOO_CHECK(dialogs.hold(C::OpenWorldPortal));
    BOO_CHECK(dialogs.presented(false, false).empty() && !dialogs.cleanFrameShown());
    BOO_CHECK((dialogs.presented(false, true) == Queue{C::OpenWorldPortal}) && dialogs.cleanFrameShown());

    // On an invisible desktop where no camera frame was visibly shown, occluded clean presents still release dialogs.
    DialogsAfterCleanFrame invisible;
    BOO_CHECK(invisible.hold(C::OpenWorldPortal));
    BOO_CHECK((invisible.presented(false, false) == Queue{C::OpenWorldPortal}) && invisible.cleanFrameShown());
    BOO_CHECK(invisible.presented(true, false).empty() && !invisible.cleanFrameShown());
    BOO_CHECK(invisible.hold(C::ShowMapAttribution));
    BOO_CHECK((invisible.presented(false, false) == Queue{C::ShowMapAttribution}) && invisible.cleanFrameShown());

    // Window command queue keeps first-asked dialog order and never duplicates held or repeated dialog requests.
    AppWindow win;
    win.showLoading();
    win.pushCommandFromWndProc(C::OpenWorldPortal);
    win.pushCommandFromWndProc(C::ShowMapAttribution);
    win.pushCommandFromWndProc(C::OpenWorldPortal);
    DialogsAfterCleanFrame loadingDialogs;
    C cmd = C::None;
    while (win.popCommand(cmd)) BOO_CHECK(loadingDialogs.hold(cmd));
    win.pushCommandFromWndProc(C::ShowMapAttribution);
    win.pushCommandFromWndProc(C::OpenWorldPortal);
    win.hideLoading();
    win.replayHeldDialogs(loadingDialogs.presented(false));
    BOO_CHECK(win.popCommand(cmd) && cmd == C::OpenWorldPortal);
    BOO_CHECK(win.popCommand(cmd) && cmd == C::ShowMapAttribution);
    BOO_CHECK(!win.popCommand(cmd));
    win.pushCommandFromWndProc(C::OpenWorldPortal);
    win.pushCommandFromWndProc(C::OpenWorldPortal);
    BOO_CHECK(win.popCommand(cmd) && cmd == C::OpenWorldPortal);
    BOO_CHECK(!win.popCommand(cmd));

    // The controller and the keyboard asked for the benchmark while it waited: it opens once.
    DialogsAfterCleanFrame benchmark;
    BOO_CHECK(benchmark.hold(C::RunFilmBenchmarkFromController));
    win.pushCommandFromWndProc(C::RunFilmBenchmark);
    win.pushCommandFromWndProc(C::OpenWorldPortal);
    win.replayHeldDialogs(benchmark.presented(false));
    BOO_CHECK(win.popCommand(cmd) && cmd == C::RunFilmBenchmarkFromController);
    win.forgetBenchmarkRequests();
    BOO_CHECK(win.popCommand(cmd) && cmd == C::OpenWorldPortal);
    BOO_CHECK(!win.popCommand(cmd));

    // A dropped file waits in line with the keys pressed before and after it.
    AppWindow drops;
    std::wstring path;
    drops.pushCommandFromWndProc(C::ToggleCodecRuntime);
    drops.onDroppedFileFromWndProc(L"first.mp4");
    drops.pushCommandFromWndProc(C::ToggleExploreMode);
    drops.onDroppedFileFromWndProc(L"second.mp3");
    BOO_CHECK(drops.popCommand(cmd) && cmd == C::ToggleCodecRuntime);
    BOO_CHECK(drops.popCommand(cmd) && cmd == C::OpenDroppedFile && drops.popDroppedFile(path) && path == L"first.mp4");
    BOO_CHECK(drops.popCommand(cmd) && cmd == C::ToggleExploreMode);
    BOO_CHECK(drops.popCommand(cmd) && cmd == C::OpenDroppedFile && drops.popDroppedFile(path) && path == L"second.mp3");
    BOO_CHECK(!drops.popCommand(cmd) && !drops.popDroppedFile(path));
    // One dropped on the loading screen waits for the film, unlike a key pressed there. An empty path is no file, and
    // of a whole folder of files at once the first eight are taken, each with its own place in the line.
    drops.showLoading();
    drops.pushCommandFromWndProc(C::ToggleExploreMode);
    drops.onDroppedFileFromWndProc(L"");
    for (int i = 0; i < 12; ++i) drops.onDroppedFileFromWndProc(L"loading.mp4");
    drops.hideLoading();
    int opened = 0;
    while (drops.popCommand(cmd)) {
        BOO_CHECK(cmd == C::OpenDroppedFile && drops.popDroppedFile(path) && path == L"loading.mp4");
        ++opened;
    }
    BOO_CHECK(opened == 8 && !drops.popDroppedFile(path));
    return true;
}

bool testCameraSessionStopsForDialogs() {
    using namespace boo;
    using OpenResult = MediaIngestSource::OpenResult;
    enum class Phase { Requested, Opening, Live };
    for (const Phase phase : {Phase::Requested, Phase::Opening, Phase::Live}) {
        auto cfg = std::make_shared<FakeMediaConfig>();
        cfg->blockActivation = phase == Phase::Opening;
        cfg->blockSteadyRead = true;
        cfg->ignoreCancel = true;           // A driver that answers only after the dialog has opened.
        cfg->latePublishAfterCancel = true; // And then delivers its picture anyway.
        {
            MediaIngestSource source;
            FakeMediaScope fakeScope(cfg);
            source.setTestBackendFactoryForTest(&makeFakeBlockingMediaBackend);
            source.setTimeoutsForTest(kAnswerLimitMs, 60u);
            CameraSession camera(source);
            std::vector<uint8_t> picture;
            uint64_t sequence = 0;
            BOO_CHECK(!camera.stop() && camera.startAllowed()); // Nothing to stop: a later W still works.

            const auto asked = std::chrono::steady_clock::now();
            camera.request();
            BOO_CHECK(camera.requested() && camera.engaged() && source.liveSessionCountForTest() == 0u);
            if (phase != Phase::Requested) {
                BOO_CHECK(camera.openCamera(false));
                BOO_CHECK(!camera.requested() && camera.enabled() && camera.opening());
            }
            if (phase == Phase::Live) {
                BOO_CHECK(waitUntil([&] { return camera.pollOpen() == OpenResult::Active; }));
                BOO_CHECK(source.isLiveCameraActive() && source.copyLatestNv12Frame(picture, sequence));
                // As of the request: this thread may have been without a core for longer than a picture may stand still.
                BOO_CHECK(!camera.lostStream(asked));
            }
            if (phase != Phase::Requested) {
                BOO_CHECK(waitUntil([&] { return cfg->blockedCalls.load() > 0u; }));
            }

            // The dialog opens, and a second one from inside it.
            BOO_CHECK(camera.stop()); // Never waits for the driver, which answers only further down.
            BOO_CHECK(cfg->returnedAfterStop.load() == 0u);
            BOO_CHECK(!camera.stop());
            const auto off = [&] {
                return !camera.engaged() && !camera.enabled() && !camera.opening() && !source.isActive() &&
                       !source.copyLatestNv12Frame(picture, sequence);
            };
            BOO_CHECK(off());

            // The device answers late, while the dialog is still open and after it has closed.
            {
                std::lock_guard<std::mutex> lk(cfg->mtx);
                cfg->releaseAll = true;
            }
            cfg->cv.notify_all();
            BOO_CHECK(waitUntil([&] { return source.liveSessionCountForTest() == 0u; }));
            BOO_CHECK(cfg->returnedAfterStop.load() == (phase == Phase::Requested ? 0u : 1u));
            BOO_CHECK(camera.pollOpen() == OpenResult::Idle && off());

            // A W that was already waiting meant "stop".
            camera.request();
            BOO_CHECK(!camera.requested() && !camera.startAllowed());
            BOO_CHECK(!camera.openCamera(false) && off() && source.liveSessionCountForTest() == 0u);
            // One pressed after the return starts it again.
            camera.endFrame();
            camera.request();
            BOO_CHECK(camera.requested());
            BOO_CHECK(camera.openCamera(false));
            BOO_CHECK(waitUntil([&] { return camera.pollOpen() == OpenResult::Active; }));
            BOO_CHECK(source.isLiveCameraActive());
            BOO_CHECK(camera.stop() && off());
            BOO_CHECK(waitUntil([&] { return source.liveSessionCountForTest() == 0u; }));
            BOO_CHECK(cfg->cancelOnUiThread.load() == 0u);
        }
    }

    // A camera whose picture has stood still for two seconds is lost, and not earlier.
    {
        auto cfg = std::make_shared<FakeMediaConfig>();
        cfg->blockSteadyRead = true;
        MediaIngestSource source;
        FakeMediaScope fakeScope(cfg);
        source.setTestBackendFactoryForTest(&makeFakeBlockingMediaBackend);
        source.setTimeoutsForTest(kAnswerLimitMs, 200u);
        CameraSession camera(source);
        const auto asked = std::chrono::steady_clock::now(); // The only picture arrives between this and "live".
        camera.request();
        BOO_CHECK(camera.openCamera(false));
        BOO_CHECK(waitUntil([&] { return camera.pollOpen() == OpenResult::Active; }));
        const auto live = std::chrono::steady_clock::now();
        BOO_CHECK(!camera.lostStream(asked + std::chrono::milliseconds(1999)) && source.isLiveCameraActive());
        BOO_CHECK(camera.lostStream(live + std::chrono::seconds(2)) && !source.isLiveCameraActive());
        BOO_CHECK(source.diagnosticCode() == "CAMERA_STALLED");
        BOO_CHECK(camera.stop() && !camera.engaged());
    }

    // The window's X takes the LIVE CAMERA label off the screen, so it stops the camera first, whatever the player is
    // doing. While another thread works on the window it only hides.
    for (const bool busy : {false, true}) {
        AppWindow closing;
        int stops = 0;
        closing.setCameraStopCallback([](void* context, const char*) noexcept { ++*static_cast<int*>(context); }, &stops);
        closing.setBusy(busy);
        BOO_CHECK(closing.closeWhileLoadingFromWndProc() == busy);
        BOO_CHECK(stops == 1 && closing.closeRequested() == busy);
    }

    // A video file is not a camera: a dialog leaves it playing, and it replaces a camera that was asked for.
    {
        auto cfg = std::make_shared<FakeMediaConfig>();
        cfg->blockSteadyRead = true;
        MediaIngestSource source;
        FakeMediaScope fakeScope(cfg);
        source.setTestBackendFactoryForTest(&makeFakeBlockingMediaBackend);
        source.setTimeoutsForTest(kAnswerLimitMs, 200u);
        CameraSession camera(source);
        camera.request();
        BOO_CHECK(camera.openFile("clip.mp4", false));
        BOO_CHECK(!camera.engaged() && !camera.startAllowed());
        BOO_CHECK(!camera.stop() && camera.opening());
        BOO_CHECK(waitUntil([&] { return camera.pollOpen() == OpenResult::Active; }));
        BOO_CHECK(!camera.stop() && source.isActive() && !source.isLiveCameraActive());
        camera.endFrame();
        camera.request(); // Only asked for: the file plays on until the camera opens.
        BOO_CHECK(camera.stop() && source.isActive());
        source.shutdown();
    }

    // A slow file may take half a minute to open. If the viewer has left the codec view meanwhile, it stays away.
    {
        AppSettings view{};
        view.enableSignalHijack = view.openingMediaTakesView = true;
        view.leaveCodecView();
        BOO_CHECK(!view.enableSignalHijack && !view.openingMediaTakesView);
        std::ifstream file(resolveResourcePath("src/app/main.cpp"), std::ios::binary);
        const std::string player((std::istreambuf_iterator<char>(file)), {});
        BOO_CHECK(player.find("if (settings.openingMediaTakesView)") != std::string::npos);
        BOO_CHECK(player.find("enableSignalHijack = false") == std::string::npos); // Every way out uses leaveCodecView().
    }

    // A start refused at once refuses a second W waiting in the same frame, just as a later open failure does.
    {
        MediaIngestSource source;
        CameraSession camera(source);
        camera.request();
        BOO_CHECK(!camera.openCamera(true));
        BOO_CHECK(!camera.enabled() && !camera.opening() && !camera.startAllowed());
        camera.request();
        BOO_CHECK(!camera.requested() && !camera.openCamera(false));
        camera.endFrame();
        BOO_CHECK(camera.startAllowed());
    }
    return true;
}

struct FakeAudioDecodeCtrl {
    std::mutex mtx;
    std::condition_variable cv;
    bool blockFirst = false;
    bool releaseFirst = false;
    bool blockSecond = false;
    bool releaseSecond = false;
    bool failDecode = false;
    bool firstEntered = false;
    bool secondEntered = false;
    std::atomic<uint32_t> calls{0};
    std::atomic<uint32_t> cancelledCount{0};
};

FakeAudioDecodeCtrl* gFakeAudioCtrl = nullptr;

bool fakeExternalAudioDecode(
    const std::filesystem::path& path,
    boo::CustomAudioTrack48k& outTrack,
    std::string* outError,
    bool injectFault,
    const std::atomic<bool>* cancelRequested) {
    auto* ctrl = gFakeAudioCtrl;
    const uint32_t callIdx = ctrl ? ctrl->calls.fetch_add(1u, std::memory_order_relaxed) : 0u;
    if (ctrl && ctrl->blockFirst && callIdx == 0u) {
        std::unique_lock<std::mutex> lk(ctrl->mtx);
        ctrl->firstEntered = true;
        ctrl->cv.notify_all();
        ctrl->cv.wait(lk, [&]() { return ctrl->releaseFirst; });
        if (cancelRequested && cancelRequested->load(std::memory_order_acquire)) {
            ctrl->cancelledCount.fetch_add(1u, std::memory_order_relaxed);
            // Simulate a late completion ignoring cancel: caller must still drop stale requestId.
        }
    } else if (ctrl && ctrl->blockSecond && callIdx == 1u) {
        std::unique_lock<std::mutex> lk(ctrl->mtx);
        ctrl->secondEntered = true;
        ctrl->cv.notify_all();
        ctrl->cv.wait(lk, [&]() { return ctrl->releaseSecond; });
    }
    if (injectFault || (ctrl && ctrl->failDecode)) {
        if (outError) *outError = "Simulated decode failure";
        return false;
    }
    // Synthesize a short valid 48 kHz stereo PCM16 track tagged with filename.
    outTrack.frameCount = 9600u; // 200 ms @ 48 kHz
    outTrack.interleavedPcm16.assign(static_cast<size_t>(outTrack.frameCount) * 2u, 1024);
    outTrack.label = path.filename().string();
    return true;
}

bool testAudioAsyncDecodeAndBoundedReclamation() {
    using namespace boo;

    // 1. UI non-blocking gate (<= 5 ms) on a real bundled soundtrack file via loadExternalAudioFileAsync.
    {
        const auto flacPath = resolveResourcePath("assets/audio/01_neon_orchid.flac");
        if (std::filesystem::exists(flacPath)) {
            // Decoding on this thread would slow every try. One that a busy PC interrupted is quick when repeated.
            // Every try has its own engine: the first import also starts the worker, which later ones find running.
            double uiBlockMs = 6.0;
            for (int attempt = 0; attempt < 5 && uiBlockMs > 5.0; ++attempt) {
                AudioEngine audio;
                const auto t0 = std::chrono::steady_clock::now();
                const uint64_t reqId = audio.loadExternalAudioFileAsync(flacPath);
                uiBlockMs = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
                BOO_CHECK(reqId > 0u);
                // Immediately cancel/clear before slow decode finishes -> stale completion must be dropped!
                audio.clearExternalAudioFile();
                std::this_thread::sleep_for(std::chrono::milliseconds(40));
                audio.pollTrackMaintenance();
                BOO_CHECK(!audio.hasExternalAudioFile());
                BOO_CHECK(audio.ownedExternalTrackCountForTest() == 0u);
                audio.shutdown();
            }
            BOO_CHECK(uiBlockMs <= 5.0);
        } else {
            std::cout << "  [SKIP] AudioAsyncDecodeAndBoundedReclamation: bundled FLAC missing\n";
        }
    }

    // 2. Stale completion dropped & decode failure leaves engine healthy.
    {
        FakeAudioDecodeCtrl ctrl{};
        ctrl.blockFirst = true;
        ctrl.blockSecond = true;
        struct ClearHookGuard {
            ~ClearHookGuard() { gFakeAudioCtrl = nullptr; }
        } clearHook;
        gFakeAudioCtrl = &ctrl;

        AudioEngine audio;
        struct ReleaseAudioFakeGuard {
            FakeAudioDecodeCtrl& ctrl;
            ~ReleaseAudioFakeGuard() {
                {
                    std::lock_guard<std::mutex> lk(ctrl.mtx);
                    ctrl.releaseFirst = true;
                    ctrl.releaseSecond = true;
                }
                ctrl.cv.notify_all();
            }
        } releaseFake{ctrl};
        audio.setExternalDecodeHookForTest(&fakeExternalAudioDecode);
        const uint64_t r1 = audio.loadExternalAudioFileAsync("stale_first.mp3");
        bool enteredFirst = false;
        {
            std::unique_lock<std::mutex> lk(ctrl.mtx);
            enteredFirst = ctrl.cv.wait_for(lk, kAnswerLimit, [&]() { return ctrl.firstEntered; });
        }
        BOO_CHECK(enteredFirst);

        // Enqueue a newer request while r1 is blocked -> r1's cancel flag is raised and r2 supersedes it.
        const uint64_t r2 = audio.loadExternalAudioFileAsync("latest_second.mp3");
        BOO_CHECK(r2 > r1);
        {
            std::lock_guard<std::mutex> lk(ctrl.mtx);
            ctrl.releaseFirst = true;
        }
        ctrl.cv.notify_all();

        bool enteredSecond = false;
        {
            std::unique_lock<std::mutex> lk(ctrl.mtx);
            enteredSecond = ctrl.cv.wait_for(lk, kAnswerLimit, [&]() { return ctrl.secondEntered; });
        }
        BOO_CHECK(enteredSecond);
        audio.pollTrackMaintenance();
        BOO_CHECK(ctrl.cancelledCount.load(std::memory_order_relaxed) == 1u);
        BOO_CHECK(!audio.hasExternalAudioFile());
        BOO_CHECK(audio.externalAudioLabel().empty());
        BOO_CHECK(audio.ownedExternalTrackCountForTest() == 0u);

        {
            std::lock_guard<std::mutex> lk(ctrl.mtx);
            ctrl.releaseSecond = true;
        }
        ctrl.cv.notify_all();

        BOO_CHECK(waitUntil([&] {
            audio.pollTrackMaintenance();
            return audio.externalAudioLabel() == "latest_second.mp3";
        }));
        BOO_CHECK(audio.hasExternalAudioFile());
        BOO_CHECK(audio.externalAudioLabel() == "latest_second.mp3");
        BOO_CHECK(audio.ownedExternalTrackCountForTest() == 1u);

        // Decode failure must not corrupt active track or leak storage.
        ctrl.failDecode = true;
        std::string err;
        BOO_CHECK(!audio.loadExternalAudioFile("broken.mp3", &err, false));
        BOO_CHECK(audio.ownedExternalTrackCountForTest() == 1u);

        audio.clearExternalAudioFile();
        BOO_CHECK(!audio.hasExternalAudioFile());
        BOO_CHECK(audio.ownedExternalTrackCountForTest() == 0u);
        audio.shutdown();
    }

    // 3. Rapid import/clear x20, pause->import->resume, and live block-boundary individual reclamation.
    {
        FakeAudioDecodeCtrl ctrl{};
        struct ClearHookGuard {
            ~ClearHookGuard() { gFakeAudioCtrl = nullptr; }
        } clearHook;
        gFakeAudioCtrl = &ctrl;

        AudioEngine audio;
        audio.setExternalDecodeHookForTest(&fakeExternalAudioDecode);
        audio.setMuted(true);
        const bool hasLiveEndpoint = audio.initialize(false);

        const size_t maxAllowed = AudioSynthesizer48k::kMaxVoices + 2u; // active + voice-referenced + 1 pending
        for (int i = 0; i < 20; ++i) {
            const std::string name = "rapid_" + std::to_string(i) + ".mp3";
            BOO_CHECK(audio.loadExternalAudioFile(name, nullptr, false));
            BOO_CHECK(audio.ownedExternalTrackCountForTest() <= maxAllowed);
            if ((i % 4) == 3) {
                audio.clearExternalAudioFile();
                BOO_CHECK(audio.ownedExternalTrackCountForTest() <= maxAllowed);
            }
        }

        // Pause -> import -> resume sequence while fading voices exist.
        audio.setPaused(true);
        std::this_thread::sleep_for(std::chrono::milliseconds(25));
        BOO_CHECK(audio.loadExternalAudioFile("during_pause_a.mp3", nullptr, false));
        BOO_CHECK(audio.loadExternalAudioFile("during_pause_b.mp3", nullptr, false));
        audio.setPaused(false);

        // Wait for quiescence (768-sample fade = 16 ms + a few 20 ms WASAPI blocks) and verify reclamation!
        BOO_CHECK(waitUntil([&] {
            audio.pollTrackMaintenance();
            return audio.ownedExternalTrackCountForTest() <= 1u;
        }));
        BOO_CHECK(audio.hasExternalAudioFile());

        // Clear and verify all retired tracks collect down to 0 after quiescence.
        audio.clearExternalAudioFile();
        BOO_CHECK(waitUntil([&] {
            audio.pollTrackMaintenance();
            return audio.ownedExternalTrackCountForTest() == 0u;
        }));

        // Endpoint migration / teardown drain check.
        if (hasLiveEndpoint) {
            BOO_CHECK(audio.loadExternalAudioFile("pre_migrate.mp3", nullptr, false));
            audio.notifyDefaultEndpointChangedFromCallback(L"simulated_migration");
            (void)audio.pollEndpointMigration(0u);
            BOO_CHECK(audio.ownedExternalTrackCountForTest() <= 2u);
        } else {
            std::cout << "  [SKIP] AudioAsyncDecodeAndBoundedReclamation: no live audio endpoint\n";
        }
        audio.shutdown();
        BOO_CHECK(audio.ownedExternalTrackCountForTest() == 0u);
    }

    return true;
}

bool testSynthGoldenPcmHash() {
    // Deterministic FNV-1a over IEEE-754 float32 sample bytes across fixed block size (480 frames = 10 ms),
    // all authored durations, both Family and Midnight editions, mid-stream edition blend, cue boundaries,
    // and overlapping seek crossfades.
    auto fnv1aFloat = [](uint64_t h, float v) noexcept {
        uint32_t bits = 0;
        std::memcpy(&bits, &v, sizeof(bits));
        for (int b = 0; b < 4; ++b) {
            h ^= static_cast<uint64_t>((bits >> (b * 8)) & 0xFFu);
            h *= 1099511628211ULL;
        }
        return h;
    };

    constexpr uint32_t kBlock = 480u;
    std::vector<float> buf(kBlock * 2u, 0.0f);
    uint64_t hash = 14695981039346656037ULL;

    const auto hashScenario = [&](int64_t durationSamples, boo::Edition edition, uint64_t seedSample,
                                  const std::vector<uint64_t>& seeks, bool flipEditionMidway) {
        boo::AudioSynthesizer48k synth;
        synth.setDurationSamples(durationSamples);
        synth.setEdition(edition);
        synth.reset(seedSample, 1.0f);
        for (uint32_t blk = 0; blk < 4u; ++blk) {
            synth.renderFrames(buf.data(), kBlock, false, false, 0.85f);
            for (float s : buf) hash = fnv1aFloat(hash, s);
        }
        for (size_t idx = 0; idx < seeks.size(); ++idx) {
            if (flipEditionMidway && idx == 1u) {
                synth.setEdition(edition == boo::Edition::Family ? boo::Edition::Midnight : boo::Edition::Family);
            }
            synth.seekTo(seeks[idx]);
            for (uint32_t blk = 0; blk < 3u; ++blk) {
                synth.renderFrames(buf.data(), kBlock, false, false, 0.85f);
                for (float s : buf) hash = fnv1aFloat(hash, s);
            }
        }
    };

    // Full 360s film across cue boundaries, seek crossfades, and Family <-> Midnight blend
    hashScenario(17280000, boo::Edition::Family, 0ULL,
                 {43ULL * 48000ULL, 175ULL * 48000ULL - 128ULL, 342ULL * 48000ULL, 17280000ULL - 300ULL}, true);
    hashScenario(17280000, boo::Edition::Midnight, 45ULL * 48000ULL,
                 {98ULL * 48000ULL, 245ULL * 48000ULL, 275ULL * 48000ULL}, false);
    // Remaining duration modes: 180s Trilogy, 60s M1, SoloRT, SoloCUDA, SoloNPU
    hashScenario(8640000, boo::Edition::Family, 58ULL * 48000ULL, {118ULL * 48000ULL}, false);
    hashScenario(2880000, boo::Edition::Family, 18ULL * 48000ULL, {38ULL * 48000ULL}, false);
    hashScenario(2640000, boo::Edition::Midnight, 10ULL * 48000ULL, {24ULL * 48000ULL}, false);
    hashScenario(2400000, boo::Edition::Family, 24ULL * 48000ULL, {}, false);
    hashScenario(2160000, boo::Edition::Family, 25ULL * 48000ULL, {}, false);

    // Measure audio-thread CPU time per 480-frame (10 ms) block across 200 steady blocks (2.0 s of audio).
    boo::AudioSynthesizer48k bench;
    bench.setDurationSamples(17280000);
    bench.setEdition(boo::Edition::Family);
    bench.reset(8ULL * 48000ULL, 1.0f);
    constexpr uint32_t kBenchBlocks = 200u;
    const auto t0 = std::chrono::steady_clock::now();
    for (uint32_t b = 0; b < kBenchBlocks; ++b) {
        bench.renderFrames(buf.data(), kBlock, false, false, 0.85f);
    }
    const auto t1 = std::chrono::steady_clock::now();
    const double usPerBlock = std::chrono::duration<double, std::micro>(t1 - t0).count() / double(kBenchBlocks);
    uint64_t benchHash = 14695981039346656037ULL;
    for (float s : buf) benchHash = fnv1aFloat(benchHash, s);

    boo::AudioSynthesizer48k bench2;
    bench2.setDurationSamples(17280000);
    bench2.setEdition(boo::Edition::Family);
    bench2.reset(8ULL * 48000ULL, 1.0f);
    for (uint32_t b = 0; b < kBenchBlocks; ++b) {
        bench2.renderFrames(buf.data(), kBlock, false, false, 0.85f);
    }
    uint64_t benchHash2 = 14695981039346656037ULL;
    for (float s : buf) benchHash2 = fnv1aFloat(benchHash2, s);
    BOO_CHECK(benchHash == benchHash2);

    constexpr uint64_t kExpectedGoldenHash = 0xebdb23c54552ddd3ULL;
    constexpr uint64_t kExpectedTailHash   = 0xe89116f8bac5524dULL;
    const char* checkGoldenEnv = std::getenv("BOO_CHECK_SYNTH_GOLDEN");
    const bool enforcePinnedGolden = checkGoldenEnv && checkGoldenEnv[0] != '\0' && checkGoldenEnv[0] != '0';
    std::cout << "  SynthGoldenPcmHash: hash=0x" << std::hex << hash
              << " tail=0x" << benchHash << std::dec
              << " cpu_us_per_480f=" << usPerBlock
              << (enforcePinnedGolden ? " [pinned-golden=ON]\n" : " [pinned-golden=OPT-IN]\n");
    if (enforcePinnedGolden) {
        BOO_CHECK(hash == kExpectedGoldenHash);
        BOO_CHECK(benchHash == kExpectedTailHash);
    }
    return true;
}

} // namespace

#include "city_module_tests.hpp"
#include "flock_formation_tests.hpp"
#include "workout_governor_tests.hpp"
#include "startup_progress_tests.hpp"
#include "physx_suite_tests.hpp"
#include "film_flight_tests.hpp"
#include "last_light_tests.hpp"
#include "gamepad_tests.hpp"

bool testCityPracticalLightTable() {
    using namespace boo;
    Bmesh shanghai, shenzhen, taipei;
    BOO_CHECK(loadBmesh(resolveResourcePath("assets/meshes/shanghai_trestle.bmesh"), shanghai));
    BOO_CHECK(loadBmesh(resolveResourcePath("assets/meshes/shenzhen_evtol.bmesh"), shenzhen));
    BOO_CHECK(loadBmesh(resolveResourcePath("assets/meshes/taipei_101_hero.bmesh"), taipei));
    CityModuleLayout layout;
    Bmesh szCopy = shenzhen;
    Bmesh tpCopy = taipei;
    appendCityModules(layout, 1u, szCopy);
    appendCityModules(layout, 2u, tpCopy);
    BOO_CHECK(!layout.streetLamps.empty());

    const auto a = buildCityPracticalLights(layout, &shanghai, &szCopy, &tpCopy);
    const auto b = buildCityPracticalLights(layout, &shanghai, &szCopy, &tpCopy);
    BOO_CHECK(a.lights.size() >= 1u && a.lights.size() <= kCityLightMaxCount);
    BOO_CHECK(a.cells.size() == kCityLightCellBufferUints);
    BOO_CHECK(a.setCounts[0] > 0u && a.setCounts[1] > 0u && a.setCounts[2] > 0u);
    BOO_CHECK(a.setCounts[0] + a.setCounts[1] + a.setCounts[2] == a.lights.size());
    // Exact determinism across repeated builds
    BOO_CHECK(a.lights.size() == b.lights.size());
    BOO_CHECK(std::memcmp(a.lights.data(), b.lights.data(), a.lights.size() * sizeof(CityPracticalLight)) == 0);
    BOO_CHECK(a.cells == b.cells);

    // Every set header must have positive invPitch and valid [first, first+count) bounds,
    // and every non-empty packed cell slot must reference a light in its own set.
    for (uint32_t s = 0; s < kCityLightSetCount; ++s) {
        const uint32_t fc = a.cells[s * 4u + 0u];
        const uint32_t first = fc & 0xFFFFu;
        const uint32_t count = fc >> 16u;
        const float invPitch = std::bit_cast<float>(a.cells[s * 4u + 3u]);
        BOO_CHECK(count == a.setCounts[s]);
        BOO_CHECK(first + count <= a.lights.size());
        BOO_CHECK(std::isfinite(invPitch) && invPitch > 0.0f);
        uint32_t nonEmptyCells = 0u;
        for (uint32_t c = 0; c < kCityLightGridDim * kCityLightGridDim; ++c) {
            const uint32_t packed = a.cells[kCityLightHeaderUints + s * (kCityLightGridDim * kCityLightGridDim) + c];
            if (packed != 0xFFFFFFFFu) ++nonEmptyCells;
            bool sawEmpty = false;
            for (uint32_t k = 0; k < 4u; ++k) {
                const uint32_t idx = (packed >> (k * 8u)) & 0xFFu;
                if (idx == 255u) {
                    sawEmpty = true;
                } else {
                    BOO_CHECK(!sawEmpty);
                    BOO_CHECK(idx >= first && idx < first + count);
                }
            }
        }
        BOO_CHECK(nonEmptyCells > 0u);
    }

    // Empty / fallback kit produces a valid 1-element dummy light buffer and all-empty cell grid
    CityModuleLayout emptyLayout;
    const auto emptyTbl = buildCityPracticalLights(emptyLayout, nullptr, nullptr, nullptr);
    BOO_CHECK(emptyTbl.lights.size() == 1u);
    BOO_CHECK(emptyTbl.setCounts[0] == 0u && emptyTbl.setCounts[1] == 0u && emptyTbl.setCounts[2] == 0u);
    BOO_CHECK(emptyTbl.cells.size() == kCityLightCellBufferUints);
    return true;
}

constexpr bool checkProceduralPartIdRegistry() noexcept {
    using namespace boo;
    constexpr std::array<uint32_t, 43> all{
        kSkyPlane, kSkyDrone,
        kShenzhenRelay, kShenzhenRelayReceiver, kShenzhenRelayHose,
        kHorizonSilhouette, kHorizonApron, kMediaFacadeBand,
        kHuangpuVessel, kHuangpuWake, kShenzhenBuoy, kRooftopStrobe, kTrafficCapsule, kAirspacePod,
        kKiteBody, kKiteBody + 1u, kKiteBody + 2u, kKiteBody + 3u, kKiteBody + 4u,
        kEgretBody, kEgretBody + 1u, kEgretBody + 2u, kEgretBody + 3u, kEgretBody + 4u,
        kSkyBlimp,
        kParcelCase, kParcelLine, kParcelDock,
        kTaipeiDamperPart,
        kObservatoryLiftShaft, kObservatoryLiftCab, kWaterfrontLiftRails, kWaterfrontLiftCab,
        kShanghaiPoliceCabin, kShanghaiPoliceRotor, kShanghaiPoliceFan,
        kBannerMast, kBannerCloth,
        kNightHeronBody, kNightHeronBody + 1u, kNightHeronBody + 2u, kNightHeronBody + 3u, kNightHeronBody + 4u
    };
    static_assert(kAllProceduralPartIds.size() + 2u == all.size());
    for (size_t i = 0; i < all.size(); ++i) {
        const uint32_t p = all[i];
        if (p <= 16u || (p >= 60u && p <= 65u) || (p >= 100u && p <= 125u) ||
            (p >= 200u && p <= 249u) || (p >= 900u && p <= 919u))
            return false;
        for (size_t j = i + 1u; j < all.size(); ++j) {
            if (p == all[j]) return false;
        }
    }
    return true;
}
static_assert(checkProceduralPartIdRegistry(), "Procedural part IDs must be pairwise unique and non-colliding");

bool testTaipeiHorizonBeltAndPartRegistry() {
    using namespace boo;
    GraphicsFeatureSwitches sw{};
    // Pure visibility gate truth table: FullFilm crown flight [301, 338.5) only.
    BOO_CHECK(!isHorizonBeltActive(ShowVisualMode::FullFilm360s, 2u, 8.0f, false, false, sw));
    BOO_CHECK(!isHorizonBeltActive(ShowVisualMode::FullFilm360s, 2u, 45.0f, false, false, sw));
    BOO_CHECK(!isHorizonBeltActive(ShowVisualMode::FullFilm360s, 0u, 86.0f, false, false, sw));
    BOO_CHECK(!isHorizonBeltActive(ShowVisualMode::FullFilm360s, 2u, 103.0f, false, false, sw));
    BOO_CHECK(!isHorizonBeltActive(ShowVisualMode::FullFilm360s, 2u, 134.0f, false, false, sw));
    BOO_CHECK(!isHorizonBeltActive(ShowVisualMode::FullFilm360s, 2u, 168.0f, false, false, sw));
    BOO_CHECK(!isHorizonBeltActive(ShowVisualMode::FullFilm360s, 2u, 176.0f, false, false, sw));
    BOO_CHECK(!isHorizonBeltActive(ShowVisualMode::FullFilm360s, 2u, 195.0f, false, false, sw));
    BOO_CHECK(!isHorizonBeltActive(ShowVisualMode::FullFilm360s, 1u, 258.0f, false, false, sw));
    BOO_CHECK(!isHorizonBeltActive(ShowVisualMode::FullFilm360s, 2u, 298.0f, true, false, sw));
    BOO_CHECK(!isHorizonBeltActive(ShowVisualMode::FullFilm360s, 2u, 300.99f, false, false, sw));
    BOO_CHECK(isHorizonBeltActive(ShowVisualMode::FullFilm360s, 2u, 301.0f, false, false, sw));
    BOO_CHECK(isHorizonBeltActive(ShowVisualMode::FullFilm360s, 2u, 318.0f, false, false, sw));
    BOO_CHECK(isHorizonBeltActive(ShowVisualMode::FullFilm360s, 2u, 338.49f, false, false, sw));
    BOO_CHECK(!isHorizonBeltActive(ShowVisualMode::FullFilm360s, 2u, 338.5f, false, false, sw));
    BOO_CHECK(!isHorizonBeltActive(ShowVisualMode::FullFilm360s, 2u, 352.0f, false, false, sw));
    // Benchmark, orbital, other acts, Trilogy, Solo modes, and --no-horizon-belt stay off.
    BOO_CHECK(!isHorizonBeltActive(ShowVisualMode::FullFilm360s, 2u, 318.0f, false, true, sw));
    BOO_CHECK(!isHorizonBeltActive(ShowVisualMode::FullFilm360s, 2u, 318.0f, true, false, sw));
    BOO_CHECK(!isHorizonBeltActive(ShowVisualMode::FullFilm360s, 0u, 318.0f, false, false, sw));
    BOO_CHECK(!isHorizonBeltActive(ShowVisualMode::FullFilm360s, 1u, 318.0f, false, false, sw));
    BOO_CHECK(!isHorizonBeltActive(ShowVisualMode::M2Trilogy180s, 2u, 318.0f, false, false, sw));
    BOO_CHECK(!isHorizonBeltActive(ShowVisualMode::SoloRT, 2u, 318.0f, false, false, sw));
    BOO_CHECK(!isHorizonBeltActive(ShowVisualMode::SoloTensor, 2u, 318.0f, false, false, sw));
    BOO_CHECK(!isHorizonBeltActive(ShowVisualMode::SoloNPU, 2u, 318.0f, false, false, sw));
    BOO_CHECK(!isHorizonBeltActive(ShowVisualMode::SoloCUDA, 2u, 318.0f, false, false, sw));
    sw.noHorizonBelt = true;
    BOO_CHECK(!isHorizonBeltActive(ShowVisualMode::FullFilm360s, 2u, 318.0f, false, false, sw));

    // Real Taipei assets determinism, validation, distance floor, and winding check.
    Bmesh taipei{}, relief{};
    std::string err;
    BOO_CHECK(loadBmesh(resolveResourcePath("assets/meshes/taipei_101_hero.bmesh"), taipei, &err));
    BOO_CHECK(loadBmesh(resolveResourcePath("assets/meshes/taipei_basin_relief.bmesh"), relief, &err));
    BOO_CHECK(taipei.sourcePayloadCrc == 0x252bd557u);
    BOO_CHECK(relief.sourcePayloadCrc == 0x1edae9cau);

    CityModuleLayout layout{};
    appendCityModules(layout, 2u, taipei);
    const auto sectors = buildTaipeiHorizonSectors(relief, layout, taipei);
    BOO_CHECK(!sectors.empty());

    uint32_t totalBlocks = 0u;
    uint32_t totalTris = 0u;
    uint64_t posHash = 14695981039346656037ULL;
    auto fnvU32 = [&](uint32_t v) noexcept {
        for (int b = 0; b < 4; ++b) {
            posHash ^= static_cast<uint64_t>((v >> (b * 8)) & 0xFFu);
            posHash *= 1099511628211ULL;
        }
    };
    bool hasInner = false, hasOuter = false;
    for (const auto& sec : sectors) {
        BOO_CHECK(sec.kit == 2u && sec.blockCount > 0u && sec.radius > 0.0f);
        if (sec.tier == 0u) hasInner = true;
        if (sec.tier == 1u) hasOuter = true;
        BOO_CHECK(validateBmesh(sec.mesh, &err, BmeshValidationOptions{true}));
        totalBlocks += sec.blockCount;
        totalTris += static_cast<uint32_t>(sec.mesh.indices.size() / 3u);
        for (const auto& sub : sec.mesh.submeshes) {
            BOO_CHECK(sub.part == kHorizonSilhouette);
            BOO_CHECK(sub.material == 2u || sub.material == 5u || sub.material == 13u || sub.material == 14u);
        }
        for (const auto& v : sec.mesh.vertices) {
            const float x = v.positionMaterial[0];
            const float y = v.positionMaterial[1];
            const float z = v.positionMaterial[2];
            BOO_CHECK(std::hypot(x, z) >= 1249.5f);
            BOO_CHECK(std::hypot(x + 231.25f, z + 681.25f) >= 1599.5f);
            fnvU32(std::bit_cast<uint32_t>(x));
            fnvU32(std::bit_cast<uint32_t>(y));
            fnvU32(std::bit_cast<uint32_t>(z));
        }
    }
    BOO_CHECK(hasInner && hasOuter);
    // Exact deterministic geometry & raw IEEE-754 float bit-pattern checksum pinned against
    // taipei_101_hero.bmesh (0x252bd557) + taipei_basin_relief.bmesh (0x1edae9ca).
    constexpr size_t kExpectedTaipeiHorizonSectors = 14u;
    constexpr uint32_t kExpectedTaipeiHorizonBlocks = 544u;
    constexpr uint32_t kExpectedTaipeiHorizonTriangles = 6752u;
    constexpr uint64_t kExpectedTaipeiHorizonChecksum = 0x62e53dcc089b9fb5ULL;
    BOO_CHECK(sectors.size() == kExpectedTaipeiHorizonSectors);
    BOO_CHECK(totalBlocks == kExpectedTaipeiHorizonBlocks);
    BOO_CHECK(totalTris == kExpectedTaipeiHorizonTriangles);
    BOO_CHECK(posHash == kExpectedTaipeiHorizonChecksum);
    // Flip one triangle's winding and confirm checkWinding catches it while default validateBmesh accepts it.
    {
        Bmesh flipped = sectors.front().mesh;
        std::swap(flipped.indices[1], flipped.indices[2]);
        BOO_CHECK(validateBmesh(flipped, &err, BmeshValidationOptions{false}));
        BOO_CHECK(!validateBmesh(flipped, &err, BmeshValidationOptions{true}));
    }
    return true;
}

bool testCityMediaFacadesAndGate() {
    using namespace boo;
    GraphicsFeatureSwitches sw{};
    constexpr auto kFull = ShowVisualMode::FullFilm360s;
    constexpr auto kShow = QualityPresetId::Showcase;
    constexpr auto kLite = QualityPresetId::Lite;

    // 1. Unified visibility & story-state truth table (including Explore/blend continuity at 300.9 / 301.1 s).
    const auto sh86 = evaluateMediaFacadeState(kFull, 0u, 86.0f, false, true, false, false, 0u, kShow, sw);
    BOO_CHECK(sh86.active && sh86.mode == 0u && sh86.fade01 == 255u);
    BOO_CHECK(!evaluateMediaFacadeState(kFull, 2u, 86.0f, false, false, false, false, 0u, kShow, sw).active); // Explore act==2 at 86s
    const auto sz258 = evaluateMediaFacadeState(kFull, 1u, 258.0f, false, true, false, false, 0u, kShow, sw);
    BOO_CHECK(sz258.active && sz258.mode == 1u && sz258.fade01 == 255u);
    const auto tp282 = evaluateMediaFacadeState(kFull, 2u, 282.0f, false, true, false, false, 0u, kShow, sw);
    BOO_CHECK(tp282.active && tp282.mode == 2u && tp282.fade01 == 255u);
    // Film orbital cut at 298s -> off; Film crown orbit 301..308s -> gentle 48, 318s -> full 255.
    BOO_CHECK(!evaluateMediaFacadeState(kFull, 2u, 298.0f, true, true, false, false, 0u, kShow, sw).active);
    const auto tp304Film = evaluateMediaFacadeState(kFull, 2u, 304.0f, false, true, false, false, 0u, kShow, sw);
    BOO_CHECK(tp304Film.active && tp304Film.mode == 2u && tp304Film.fade01 == 48u);
    const auto tp318Film = evaluateMediaFacadeState(kFull, 2u, 318.0f, false, true, false, false, 0u, kShow, sw);
    BOO_CHECK(tp318Film.active && tp318Film.mode == 2u && tp318Film.fade01 == 255u);
    // Explore & film-to-Explore blend continuity across 295s and 300.9s -> 301.1s (B1: zero 255->48 step!).
    const auto tp298Explore = evaluateMediaFacadeState(kFull, 2u, 298.0f, false, false, false, false, 0u, kShow, sw);
    const auto tp3009Explore = evaluateMediaFacadeState(kFull, 2u, 300.9f, false, false, false, false, 0u, kShow, sw);
    const auto tp3011Explore = evaluateMediaFacadeState(kFull, 2u, 301.1f, false, false, false, false, 0u, kShow, sw);
    BOO_CHECK(tp298Explore.active && tp298Explore.mode == 2u && tp298Explore.fade01 == 255u);
    BOO_CHECK(tp3009Explore.active && tp3009Explore.mode == 2u && tp3009Explore.fade01 == 255u);
    BOO_CHECK(tp3011Explore.active && tp3011Explore.mode == 2u && tp3011Explore.fade01 == 255u);
    // All protected beats, Dawn, non-facade shots, Trilogy, Solo, Lite, LampsOff, AOV, Benchmark, and switch -> off.
    for (float tOff : {8.0f, 44.9f, 63.0f, 95.0f, 103.0f, 134.0f, 145.0f, 168.0f, 176.0f, 225.0f, 235.0f, 338.5f, 352.0f}) {
        BOO_CHECK(!evaluateMediaFacadeState(kFull, 2u, tOff, false, true, false, false, 0u, kShow, sw).active);
    }
    BOO_CHECK(!evaluateMediaFacadeState(kFull, 1u, 258.0f, false, true, true,  false, 0u, kShow, sw).active); // benchmark
    BOO_CHECK(!evaluateMediaFacadeState(kFull, 1u, 258.0f, false, true, false, true,  0u, kShow, sw).active); // lampsOff
    BOO_CHECK(!evaluateMediaFacadeState(kFull, 1u, 258.0f, false, true, false, false, 1u, kShow, sw).active); // AOV
    BOO_CHECK(!evaluateMediaFacadeState(kFull, 1u, 258.0f, false, true, false, false, 0u, kLite, sw).active); // Lite
    BOO_CHECK(!evaluateMediaFacadeState(ShowVisualMode::M2Trilogy180s, 1u, 258.0f, false, true, false, false, 0u, kShow, sw).active);
    BOO_CHECK(!evaluateMediaFacadeState(ShowVisualMode::SoloRT, 2u, 318.0f, false, true, false, false, 0u, kShow, sw).active);
    sw.noMediaFacades = true;
    BOO_CHECK(!evaluateMediaFacadeState(kFull, 1u, 258.0f, false, true, false, false, 0u, kShow, sw).active);

    // 2. Real-asset conformal mount validation (must produce exact 2/3/2 mounts on real CRCs, validated with checkWinding=true).
    const char* files[3] = {"assets/meshes/shanghai_trestle.bmesh", "assets/meshes/shenzhen_evtol.bmesh", "assets/meshes/taipei_101_hero.bmesh"};
    const uint32_t expectedCrcs[3] = {0xfe02db70u, 0x300082cdu, 0x252bd557u};
    const size_t expectedCounts[3] = {2u, 3u, 2u};
    uint32_t totalTris = 0u;
    uint64_t posHash = 14695981039346656037ULL;
    auto fnvU32 = [&](uint32_t v) noexcept {
        for (int b = 0; b < 4; ++b) {
            posHash ^= static_cast<uint64_t>((v >> (b * 8)) & 0xFFu);
            posHash *= 1099511628211ULL;
        }
    };
    for (uint32_t k = 0; k < 3u; ++k) {
        Bmesh mesh{};
        std::string err;
        BOO_CHECK(loadBmesh(resolveResourcePath(files[k]), mesh, &err));
        BOO_CHECK(mesh.sourcePayloadCrc == expectedCrcs[k]);
        if (k == 1u || k == 2u) {
            CityModuleLayout layout{};
            appendCityModules(layout, k, mesh);
        }
        const auto mounts = buildCityMediaFacades(k, mesh);
        BOO_CHECK(mounts.size() == expectedCounts[k]);
        for (const auto& m : mounts) {
            BOO_CHECK(m.kit == k && m.radius > 0.0f && m.aspectByte >= 32u);
            BOO_CHECK(validateBmesh(m.mesh, &err, BmeshValidationOptions{true}));
            BOO_CHECK(m.mesh.submeshes.size() == 2u); // mat 2 display face + mat 11 bezel
            totalTris += static_cast<uint32_t>(m.mesh.indices.size() / 3u);
            for (const auto& sub : m.mesh.submeshes) {
                BOO_CHECK(sub.part == kMediaFacadeBand);
                BOO_CHECK(sub.material == 2u || sub.material == 11u);
            }
            for (const auto& v : m.mesh.vertices) {
                fnvU32(std::bit_cast<uint32_t>(v.positionMaterial[0]));
                fnvU32(std::bit_cast<uint32_t>(v.positionMaterial[1]));
                fnvU32(std::bit_cast<uint32_t>(v.positionMaterial[2]));
            }
        }
        // Swapped/legacy CRC must cleanly return 0 mounts.
        mesh.sourcePayloadCrc = 0x0019c664u;
        BOO_CHECK(buildCityMediaFacades(k, mesh).empty());
    }
    // Pin exact closed-bezel triangle count (7 mounts * 12 tris) & raw IEEE-754 vertex checksum.
    BOO_CHECK(totalTris == 84u);
    BOO_CHECK(posHash == 0x50f734d8400493b1ULL);
    return true;
}

bool testPhase3RiverCraftAndTraffic() {
    using namespace boo;
    GraphicsFeatureSwitches sw{};
    constexpr auto kFull = ShowVisualMode::FullFilm360s;
    constexpr auto kTril = ShowVisualMode::M2Trilogy180s;

    // 1. Gating matrix: protected beats, M2Trilogy (including Explore), benchmark, and CLI switches.
    BOO_CHECK(isRiverCraftActive(kFull, 0u, 82.5f, false, true,  false, false, sw));
    BOO_CHECK(!isRiverCraftActive(kFull, 0u, 82.5f, false, false, true,  false, sw)); // Explore cannot activate Shanghai river beat
    BOO_CHECK(isRiverCraftActive(kFull, 1u, 258.0f, false, false, false, false, sw));
    BOO_CHECK(isFarTrafficActive(kFull, 1u, 258.0f, false, false, false, sw));
    BOO_CHECK(!isFarTrafficActive(kFull, 0u, 82.5f, false, false, false, sw));
    BOO_CHECK(!isRiverCraftActive(kFull, 2u, 318.0f, false, false, false, false, sw));
    BOO_CHECK(!isFarTrafficActive(kFull, 2u, 318.0f, false, false, false, sw));
    // M2Trilogy180s (including Explore!) must never activate Phase 3 actors.
    BOO_CHECK(!isRiverCraftActive(kTril, 0u, 15.0f, false, true,  false, false, sw));
    BOO_CHECK(!isRiverCraftActive(kTril, 1u, 75.0f, false, false, true,  false, sw));
    BOO_CHECK(!isFarTrafficActive(kTril, 1u, 75.0f, false, true,  false, sw));
    // Protected beats, Orbital cutaway, and Benchmark mode -> strictly false.
    for (float tOff : {8.0f, 44.9f, 103.0f, 134.0f, 168.0f, 176.0f, 298.0f, 331.0f, 352.0f}) {
        BOO_CHECK(!isRiverCraftActive(kFull, 2u, tOff, tOff == 298.0f, false, false, false, sw));
        BOO_CHECK(!isFarTrafficActive(kFull, 2u, tOff, tOff == 298.0f, false, false, sw));
    }
    BOO_CHECK(!isRiverCraftActive(kFull, 1u, 258.0f, true,  false, false, false, sw)); // orbital
    BOO_CHECK(!isRiverCraftActive(kFull, 1u, 258.0f, false, false, false, true,  sw)); // benchmark
    BOO_CHECK(!isFarTrafficActive(kFull, 1u, 258.0f, false, false, true,  sw));        // benchmark
    sw.noRiverCraft = true;
    BOO_CHECK(!isRiverCraftActive(kFull, 0u, 82.5f, false, true, false, false, sw));
    BOO_CHECK(!isRiverCraftActive(kFull, 1u, 258.0f, false, false, false, false, sw));
    sw.noFarTraffic = true;
    BOO_CHECK(!isFarTrafficActive(kFull, 1u, 258.0f, false, false, false, sw));

    // 2. Mesh integrity, outward winding, exact submesh/part counts, strict UV islands, and IEEE-754 hash.
    struct Spec { Bmesh mesh; uint32_t part; size_t submeshes; };
    std::vector<Spec> specs;
    specs.push_back({buildHuangpuVessel(),       kHuangpuVessel,  7u});
    specs.push_back({buildShenzhenPatrolCraft(), kHuangpuVessel,  7u});
    specs.push_back({buildVesselWake(),          kHuangpuWake,    1u});
    specs.push_back({buildShenzhenBuoy(false),   kShenzhenBuoy,   4u});
    specs.push_back({buildShenzhenBuoy(true),    kShenzhenBuoy,   4u});
    specs.push_back({buildTrafficCapsule(),      kTrafficCapsule, 3u});

    uint64_t posHash = 14695981039346656037ULL;
    auto fnvU32 = [&](uint32_t v) noexcept {
        for (int b = 0; b < 4; ++b) {
            posHash ^= static_cast<uint64_t>((v >> (b * 8)) & 0xFFu);
            posHash *= 1099511628211ULL;
        }
    };
    for (const auto& sp : specs) {
        std::string err;
        BOO_CHECK(validateBmesh(sp.mesh, &err, BmeshValidationOptions{true}));
        BOO_CHECK(sp.mesh.submeshes.size() == sp.submeshes);
        for (const auto& sub : sp.mesh.submeshes) {
            BOO_CHECK(sub.part == sp.part);
            BOO_CHECK(sub.material != 10u && sub.material != 33u && sub.material != 37u);
        }
        for (const auto& v : sp.mesh.vertices) {
            const uint32_t mat = static_cast<uint32_t>(std::lround(v.positionMaterial[3]));
            BOO_CHECK(mat != 10u && mat != 33u && mat != 37u);
            const float u = v.uvThicknessRoughness[0], vt = v.uvThicknessRoughness[1];
            if (mat == 9u) {
                BOO_CHECK(u >= 0.02f - 1e-5f && u <= 0.07f + 1e-5f);
                BOO_CHECK(vt >= 0.80f - 1e-5f && vt <= 0.92f + 1e-5f);
            } else if (mat == 12u) {
                BOO_CHECK(u >= 0.15f - 1e-5f && u <= 0.85f + 1e-5f);
                BOO_CHECK(vt >= 0.15f - 1e-5f && vt <= 0.85f + 1e-5f);
            }
            fnvU32(std::bit_cast<uint32_t>(v.positionMaterial[0]));
            fnvU32(std::bit_cast<uint32_t>(v.positionMaterial[1]));
            fnvU32(std::bit_cast<uint32_t>(v.positionMaterial[2]));
        }
    }
    BOO_CHECK(posHash == 0xbb84cf5e839c6c39ULL);

    // 3. Real Shanghai river camera + cityFlightMotion + composed AABB frustum test at (false,1), (true,1), (false,0).
    const Bmesh& cruiser = specs[0].mesh;
    constexpr float kAspect = 2560.0f / 1440.0f;
    auto cruiserInFrustum = [&](float filmSeconds, bool reducedFlash, float motionScale) -> bool {
        const int64_t riverSample = static_cast<int64_t>(std::llround((filmSeconds - 36.0) * 48000.0));
        const M1CameraState cam = evaluateShanghaiRiverCamera(riverSample, 48000, reducedFlash, motionScale);
        const float motion = cityFlightMotion(reducedFlash, motionScale);
        const VesselPose pose = huangpuVesselPose(filmSeconds - 36.0f, motion);
        float rows[12]{};
        writeModelTransform(rows, pose.center.data(), pose.yaw, pose.pitch, pose.roll, 1.0f);
        float minW[3]{std::numeric_limits<float>::max(), std::numeric_limits<float>::max(), std::numeric_limits<float>::max()};
        float maxW[3]{std::numeric_limits<float>::lowest(), std::numeric_limits<float>::lowest(), std::numeric_limits<float>::lowest()};
        for (unsigned c = 0u; c < 8u; ++c) {
            const float lp[3]{
                (c & 1u) ? cruiser.bounds[3] : cruiser.bounds[0],
                (c & 2u) ? cruiser.bounds[4] : cruiser.bounds[1],
                (c & 4u) ? cruiser.bounds[5] : cruiser.bounds[2]};
            for (int a = 0; a < 3; ++a) {
                const float w = rows[a * 4] * lp[0] + rows[a * 4 + 1] * lp[1] + rows[a * 4 + 2] * lp[2] + rows[a * 4 + 3];
                minW[a] = std::min(minW[a], w);
                maxW[a] = std::max(maxW[a], w);
            }
        }
        return isWorldAabbInCameraFrustum(minW, maxW, cam, kAspect);
    };
    // Full motion (false, 1.0): cleanly inside at 82..84s, strictly culled by 86..89s (0 px at film_shanghai_river_86s).
    BOO_CHECK(cruiserInFrustum(82.0f, false, 1.0f));
    BOO_CHECK(cruiserInFrustum(83.0f, false, 1.0f));
    BOO_CHECK(cruiserInFrustum(84.0f, false, 1.0f));
    BOO_CHECK(!cruiserInFrustum(86.0f, false, 1.0f));
    BOO_CHECK(!cruiserInFrustum(88.0f, false, 1.0f));
    // Reduced flash (true, 1.0 -> motion 0.45): cleanly visible at 82..83s, strictly culled by 86..89s.
    BOO_CHECK(cruiserInFrustum(82.0f, true, 1.0f));
    BOO_CHECK(cruiserInFrustum(83.0f, true, 1.0f));
    BOO_CHECK(!cruiserInFrustum(86.0f, true, 1.0f));
    BOO_CHECK(!cruiserInFrustum(88.0f, true, 1.0f));
    // Zero motion (false, 0.0): strictly culled across the entire [82, 90) s beat (zero edge sliver).
    for (float ft : {82.0f, 83.5f, 85.0f, 86.0f, 88.0f, 89.5f}) {
        BOO_CHECK(!cruiserInFrustum(ft, false, 0.0f));
    }

    // 4. Obstacle clearances across all Phase 3 corridors & smooth Explore patrol loop.
    for (float rt = 46.0f; rt <= 54.0f; rt += 0.5f) {
        const auto p = huangpuVesselPose(rt, 1.0f);
        BOO_CHECK(p.center[0] >= -15.0f && p.center[0] <= -7.5f); // strictly inside West-North channel [-16.8, -6.2]
        BOO_CHECK(p.center[2] - 3.20f - 3.60f >= 49.5f);          // wake tail strictly north of West barge (48.91)
        BOO_CHECK(p.center[2] + 3.20f <= 64.5f);                  // bow strictly south of Bund seawall (65.40)
    }
    float prevExploreYaw = 0.0f;
    for (int step = 0; step <= 60; ++step) {
        const float ft = 245.0f + float(step) * 0.5f;
        const auto pf = shenzhenPatrolPose(ft, 1.0f, false);
        BOO_CHECK(pf.center[0] >= -19.0f && pf.center[0] <= 10.0f && pf.center[2] == 25.0f);
        const auto pe = shenzhenPatrolPose(258.0f + float(step) * 1.5f, 1.0f, true);
        BOO_CHECK(pe.center[0] >= -16.5f && pe.center[0] <= 11.5f);
        BOO_CHECK(pe.center[2] >= 22.0f && pe.center[2] <= 28.0f);
        if (step > 0) {
            float dYaw = std::abs(pe.yaw - prevExploreYaw);
            if (dYaw > 3.14159265f) dYaw = 6.2831853f - dYaw;
            BOO_CHECK(dYaw < 0.8f); // smooth turning, never a 180-deg flip
        }
        prevExploreYaw = pe.yaw;
    }
    for (uint32_t b = 0u; b < kShenzhenBuoyCount; ++b) {
        const auto bp = shenzhenBuoyPose(b, 258.0f, 1.0f);
        BOO_CHECK(bp.center[0] >= -18.0f && bp.center[0] <= -1.0f); // strictly clear of helipad & bridges
        BOO_CHECK(bp.center[2] >= 19.0f && bp.center[2] <= 31.0f);
        BOO_CHECK(std::abs(bp.center[2] - 25.0f) >= 5.0f);          // flanks Z=25 patrol channel
    }
    for (uint32_t i = 0u; i < kShenzhenTrafficCapsuleCount; ++i) {
        const auto t0 = shenzhenTrafficPose(i, 258.0f, 1.0f);
        const auto tLater = shenzhenTrafficPose(i, 258.0f + 40.0f, 1.0f);
        BOO_CHECK(t0.wrapIndex != tLater.wrapIndex); // wraps cleanly over 40s
        if (i < 10u) {
            BOO_CHECK(std::abs(t0.center[1] - 1.87f) < 1e-4f);
            BOO_CHECK(t0.center[0] >= 21.5f && t0.center[0] <= 23.5f);
            BOO_CHECK(t0.center[2] >= -4.51f && t0.center[2] <= 38.81f);
        } else {
            BOO_CHECK(std::abs(t0.center[1] - 0.30f) < 1e-4f);
            BOO_CHECK(std::abs(t0.center[2] - 37.75f) < 1e-4f);
            BOO_CHECK(t0.center[0] >= -25.11f && t0.center[0] <= 62.01f);
        }
        // Stationary at motion == 0.
        const auto tm0a = shenzhenTrafficPose(i, 250.0f, 0.0f);
        const auto tm0b = shenzhenTrafficPose(i, 270.0f, 0.0f);
        BOO_CHECK(tm0a.center == tm0b.center && tm0a.wrapIndex == tm0b.wrapIndex);
    }
    return true;
}

bool testPhase4AirspaceAndRooftopStrobes() {
    using namespace boo;
    GraphicsFeatureSwitches sw{};

    // 1. Gating truth tables: strictly OFF across all 4 protected intervals, 63s/95s/235s, Trilogy, Solo, benchmark, lampsOff, AOV!=0, and rollback switches.
    for (float t : {8.0f, 44.9f, 63.0f, 95.0f, 103.0f, 134.0f, 168.0f, 176.0f, 195.0f, 235.0f, 298.0f, 300.9f, 338.5f, 352.0f}) {
        const bool orb = (t >= 295.0f && t < 301.0f);
        BOO_CHECK(!isAirspaceCorridorsActive(ShowVisualMode::FullFilm360s, 2u, t, orb, false, false, false, sw));
        BOO_CHECK(!isRooftopStrobesActive(ShowVisualMode::FullFilm360s, 2u, t, orb, false, false, false, false, 0u, sw));
    }
    // Active beats in FullFilm360s: Shanghai river beat, Shenzhen [245,275), Taipei crown [301,338.5).
    BOO_CHECK(isAirspaceCorridorsActive(ShowVisualMode::FullFilm360s, 0u, 86.0f, false, true, false, false, sw));
    BOO_CHECK(!isAirspaceCorridorsActive(ShowVisualMode::FullFilm360s, 0u, 86.0f, false, false, false, false, sw));
    BOO_CHECK(isAirspaceCorridorsActive(ShowVisualMode::FullFilm360s, 1u, 258.0f, false, false, false, false, sw));
    BOO_CHECK(isAirspaceCorridorsActive(ShowVisualMode::FullFilm360s, 2u, 318.0f, false, false, false, false, sw));
    BOO_CHECK(isRooftopStrobesActive(ShowVisualMode::FullFilm360s, 0u, 86.0f, false, true, false, false, false, 0u, sw));
    BOO_CHECK(isRooftopStrobesActive(ShowVisualMode::FullFilm360s, 1u, 258.0f, false, false, false, false, false, 0u, sw));
    BOO_CHECK(isRooftopStrobesActive(ShowVisualMode::FullFilm360s, 2u, 318.0f, false, false, false, false, false, 0u, sw));
    // Non-FullFilm, benchmark, lampsOff, aovMode!=0, and rollback switches turn features strictly OFF.
    BOO_CHECK(!isAirspaceCorridorsActive(ShowVisualMode::M2Trilogy180s, 1u, 258.0f, false, false, false, false, sw));
    BOO_CHECK(!isAirspaceCorridorsActive(ShowVisualMode::SoloRT, 2u, 318.0f, false, false, false, false, sw));
    BOO_CHECK(!isAirspaceCorridorsActive(ShowVisualMode::FullFilm360s, 2u, 318.0f, false, false, false, true, sw));
    BOO_CHECK(!isRooftopStrobesActive(ShowVisualMode::M2Trilogy180s, 1u, 258.0f, false, false, false, false, false, 0u, sw));
    BOO_CHECK(!isRooftopStrobesActive(ShowVisualMode::FullFilm360s, 2u, 318.0f, false, false, false, true, false, 0u, sw));
    BOO_CHECK(!isRooftopStrobesActive(ShowVisualMode::FullFilm360s, 2u, 318.0f, false, false, false, false, true, 0u, sw));
    BOO_CHECK(!isRooftopStrobesActive(ShowVisualMode::FullFilm360s, 2u, 318.0f, false, false, false, false, false, 1u, sw));
    GraphicsFeatureSwitches swOff = sw;
    swOff.noAirspaceCorridors = true;
    swOff.noRooftopStrobes = true;
    BOO_CHECK(!isAirspaceCorridorsActive(ShowVisualMode::FullFilm360s, 1u, 258.0f, false, false, false, false, swOff));
    BOO_CHECK(!isRooftopStrobesActive(ShowVisualMode::FullFilm360s, 1u, 258.0f, false, false, false, false, false, 0u, swOff));

    // 2. Closed-manifold builders, material sets, strict mat 9 UV-island clamping, and FNV-1a-64 determinism.
    const Bmesh pod = buildAirspacePod();
    const Bmesh strobe = buildRooftopStrobe();
    std::string err;
    BOO_CHECK(validateBmesh(pod, &err, BmeshValidationOptions{true}));
    BOO_CHECK(validateBmesh(strobe, &err, BmeshValidationOptions{true}));
    BOO_CHECK(pod.submeshes.size() == 4u);
    BOO_CHECK(strobe.submeshes.size() == 2u);
    for (const auto& sub : pod.submeshes) {
        BOO_CHECK(sub.part == kAirspacePod);
        BOO_CHECK(sub.material == 6u || sub.material == 11u || sub.material == 15u || sub.material == 16u);
    }
    for (const auto& sub : strobe.submeshes) {
        BOO_CHECK(sub.part == kRooftopStrobe);
        BOO_CHECK(sub.material == 9u || sub.material == 16u);
    }
    uint32_t mat9Verts = 0u;
    for (const auto& v : strobe.vertices) {
        const uint32_t m = static_cast<uint32_t>(std::lround(v.positionMaterial[3]));
        if (m == 9u) {
            ++mat9Verts;
            BOO_CHECK(v.uvThicknessRoughness[0] >= 0.02f - 1e-6f && v.uvThicknessRoughness[0] <= 0.07f + 1e-6f);
            BOO_CHECK(v.uvThicknessRoughness[1] >= 0.80f - 1e-6f && v.uvThicknessRoughness[1] <= 0.92f + 1e-6f);
        }
    }
    BOO_CHECK(mat9Verts > 0u);
    auto meshHash = [](const Bmesh& m) noexcept -> uint64_t {
        uint64_t h = 14695981039346656037ULL;
        auto mixU32 = [&](uint32_t v) noexcept { h ^= v; h *= 1099511628211ULL; };
        for (const auto& v : m.vertices) {
            for (float f : v.positionMaterial) mixU32(std::bit_cast<uint32_t>(f));
            for (float f : v.uvThicknessRoughness) mixU32(std::bit_cast<uint32_t>(f));
        }
        for (uint32_t idx : m.indices) mixU32(idx);
        return h;
    };
    const uint64_t podHash = meshHash(pod);
    const uint64_t strobeHash = meshHash(strobe);
    BOO_CHECK(podHash == 0x91d222c54d747e01ULL);
    BOO_CHECK(strobeHash == 0xd15a99d587e60ee1ULL);
    BOO_CHECK(podHash == meshHash(buildAirspacePod()));
    BOO_CHECK(strobeHash == meshHash(buildRooftopStrobe()));

    // 3. Synchronized warm-amber beacon pulse truth table (reducedFlash, motion==0, even peaks, odd troughs).
    for (float t : {82.0f, 85.0f, 86.0f, 257.5f, 258.0f, 317.0f, 318.0f}) {
        BOO_CHECK(std::abs(rooftopStrobeCrownScale(t, true, 1.0f) - 0.65f) < 1e-6f);
        BOO_CHECK(std::abs(rooftopStrobeCrownScale(t, false, 0.0f) - 0.85f) < 1e-6f);
    }
    for (float tPeak : {86.0f, 258.0f, 318.0f}) {
        BOO_CHECK(std::abs(rooftopStrobeCrownScale(tPeak, false, 1.0f) - 1.22f) < 1e-4f);
    }
    for (float tTrough : {85.0f, 87.0f, 257.0f, 259.0f, 317.0f, 319.0f}) {
        const float s = rooftopStrobeCrownScale(tTrough, false, 1.0f);
        BOO_CHECK(s >= 0.65f && s < 0.66f);
    }

    // 4. Real-camera framing & separation tests using evaluateShanghaiRiverCamera & evaluateShowCamera.
    auto project2560 = [](const float p[3], const M1CameraState& cam, float outPx[2]) noexcept -> bool {
        float fwd[3]{cam.target[0] - cam.eye[0], cam.target[1] - cam.eye[1], cam.target[2] - cam.eye[2]};
        const float fl = std::sqrt(fwd[0]*fwd[0] + fwd[1]*fwd[1] + fwd[2]*fwd[2]);
        if (fl < 1e-6f) return false;
        for (float& c : fwd) c /= fl;
        float right[3]{cam.up[1]*fwd[2] - cam.up[2]*fwd[1], cam.up[2]*fwd[0] - cam.up[0]*fwd[2], cam.up[0]*fwd[1] - cam.up[1]*fwd[0]};
        const float rl = std::sqrt(right[0]*right[0] + right[1]*right[1] + right[2]*right[2]);
        if (rl < 1e-6f) return false;
        for (float& c : right) c /= rl;
        const float up2[3]{fwd[1]*right[2] - fwd[2]*right[1], fwd[2]*right[0] - fwd[0]*right[2], fwd[0]*right[1] - fwd[1]*right[0]};
        const float rel[3]{p[0] - cam.eye[0], p[1] - cam.eye[1], p[2] - cam.eye[2]};
        const float z = rel[0]*fwd[0] + rel[1]*fwd[1] + rel[2]*fwd[2];
        if (z <= 0.1f) return false;
        const float x = rel[0]*right[0] + rel[1]*right[1] + rel[2]*right[2];
        const float y = rel[0]*up2[0] + rel[1]*up2[1] + rel[2]*up2[2];
        const float ty = std::tan(cam.fovYRadians * 0.5f), tx = ty * (2560.0f / 1440.0f);
        outPx[0] = (x / (z * tx) * 0.5f + 0.5f) * 2560.0f;
        outPx[1] = (0.5f - y / (z * ty) * 0.5f) * 1440.0f;
        return outPx[0] >= 0.0f && outPx[0] <= 2560.0f && outPx[1] >= 0.0f && outPx[1] <= 1440.0f;
    };
    // 4a. Shanghai PVG/SHA high jet vs police helicopter across [82, 90) s for m in {1.0, 0.45, 0.0}.
    for (std::pair<bool, float> cfg : std::array<std::pair<bool, float>, 3>{{{false, 1.0f}, {true, 1.0f}, {false, 0.0f}}}) {
        const float m = cityFlightMotion(cfg.first, cfg.second);
        float minSep = 1e9f;
        bool vis86 = false;
        for (int step = 0; step <= 16; ++step) {
            const float ft = 82.0f + float(step) * 0.5f;
            const float rt = ft - 36.0f;
            const int64_t rSample = static_cast<int64_t>(std::llround(double(rt) * 48000.0));
            const M1CameraState cam = evaluateShanghaiRiverCamera(rSample, 48000, cfg.first, cfg.second);
            const auto jp = shanghaiCorridorJetPose(rt, m);
            const auto hp = shanghaiPolicePose(rt, m);
            float jpx[2]{}, hpx[2]{};
            if (project2560(jp.center.data(), cam, jpx) && project2560(hp.center.data(), cam, hpx)) {
                minSep = std::min(minSep, std::hypot(jpx[0] - hpx[0], jpx[1] - hpx[1]));
                if (std::abs(ft - 86.0f) < 1e-4f) vis86 = true;
            }
        }
        BOO_CHECK(vis86 && minSep >= 180.0f);
    }
    // 4b. Shenzhen commuter pods vs hero eVTOL & relayFlyby across [245, 275) s.
    for (std::pair<bool, float> cfg : std::array<std::pair<bool, float>, 3>{{{false, 1.0f}, {true, 1.0f}, {false, 0.0f}}}) {
        const float m = cityFlightMotion(cfg.first, cfg.second);
        for (uint32_t pi = 0u; pi < kShenzhenAirspacePodCount; ++pi) {
            float minEv = 1e9f, minRel = 1e9f;
            bool vis258 = false;
            for (int step = 0; step <= 60; ++step) {
                const float ft = 245.0f + float(step) * 0.5f;
                const int64_t sample = static_cast<int64_t>(std::llround(double(ft) * 48000.0));
                const M1CameraState cam = evaluateShowCamera(ShowVisualMode::FullFilm360s, sample, 48000, 0.5f, cfg.first, cfg.second);
                const auto podPose = shenzhenAirspacePodPose(pi, ft, m);
                const auto evPose = evaluateEvtolPose(ShowVisualMode::FullFilm360s, ft);
                const auto relPose = relayFlyby((ft - 245.0f) * 2.0f, m);
                float ppx[2]{}, epx[2]{}, rpx[2]{};
                if (project2560(podPose.center.data(), cam, ppx)) {
                    if (std::abs(ft - 258.0f) < 1e-4f) vis258 = true;
                    if (project2560(evPose.position, cam, epx))
                        minEv = std::min(minEv, std::hypot(ppx[0] - epx[0], ppx[1] - epx[1]));
                    if (project2560(relPose.center.data(), cam, rpx))
                        minRel = std::min(minRel, std::hypot(ppx[0] - rpx[0], ppx[1] - rpx[1]));
                }
            }
            BOO_CHECK(vis258 && minEv >= 450.0f && minRel >= 500.0f);
        }
    }
    // 4c. Taipei Songshan jet: exact anchor at 318s for all m; at m=1.0 the tower flight sees it at 310s, >= 170 px clear of 101's spire tip across [301, 331).
    for (float m : {1.0f, 0.45f, 0.0f}) {
        const auto p318 = taipeiSongshanJetPose(318.0f, m);
        BOO_CHECK(p318.center[0] == 108.0f && p318.center[1] == 68.0f && p318.center[2] == -125.0f);
    }
    {
        constexpr float kSpireTip[3]{18.5f, 40.64f, 60.0f};
        float minSpireSep = 1e9f;
        bool vis310 = false;
        for (int step = 0; step <= 60; ++step) {
            const float ft = 301.0f + float(step) * 0.5f;
            const int64_t sample = static_cast<int64_t>(std::llround(double(ft) * 48000.0));
            const M1CameraState cam = evaluateShowCamera(ShowVisualMode::FullFilm360s, sample, 48000, 0.5f, false, 1.0f);
            const auto jp = taipeiSongshanJetPose(ft, 1.0f);
            float jpx[2]{}, spx[2]{};
            if (!project2560(jp.center.data(), cam, jpx)) continue;
            if (std::abs(ft - 310.0f) < 1e-4f) vis310 = true;
            if (project2560(kSpireTip, cam, spx))
                minSpireSep = std::min(minSpireSep, std::hypot(jpx[0] - spx[0], jpx[1] - spx[1]));
        }
        BOO_CHECK(vis310 && minSpireSep >= 170.0f);
    }

    // 5. Real-asset rooftop warning beacon test across all 3 .bmesh kits (after appendCityModules):
    //    Independently verifies 1..6 anchors/city, >= 12w spacing, 4-corner pedestal base support on
    //    real upward-facing roof triangles (<= 0.02w), zero overhead obstructions, and fallback empty return.
    {
        Bmesh fallback{};
        fallback.proceduralFallback = true;
        CityModuleLayout emptyLayout{};
        BOO_CHECK(buildCityRooftopStrobeAnchors(0u, fallback, emptyLayout).empty());

        const char* kitFiles[3]{"assets/meshes/shanghai_trestle.bmesh", "assets/meshes/shenzhen_evtol.bmesh", "assets/meshes/taipei_101_hero.bmesh"};
        CityModuleLayout layout{};
        std::array<Bmesh, 3> kits{};
        for (uint32_t k = 0u; k < 3u; ++k) {
            std::string why;
            BOO_CHECK(loadBmesh(resolveResourcePath(kitFiles[k]), kits[k], &why));
            if (k == 1u || k == 2u) appendCityModules(layout, k, kits[k]);
        }

        auto triContainsXZ = [](float px, float pz, const std::array<float, 3>& a, const std::array<float, 3>& b, const std::array<float, 3>& c) noexcept -> bool {
            const float v0x = c[0] - a[0], v0z = c[2] - a[2];
            const float v1x = b[0] - a[0], v1z = b[2] - a[2];
            const float v2x = px - a[0],   v2z = pz - a[2];
            const float d00 = v0x*v0x + v0z*v0z, d01 = v0x*v1x + v0z*v1z, d02 = v0x*v2x + v0z*v2z;
            const float d11 = v1x*v1x + v1z*v1z, d12 = v1x*v2x + v1z*v2z;
            const float denom = d00*d11 - d01*d01;
            if (std::abs(denom) < 1e-10f) return false;
            const float u = (d11*d02 - d01*d12) / denom;
            const float v = (d00*d12 - d01*d02) / denom;
            return u >= -1e-4f && v >= -1e-4f && (u + v) <= 1.0f + 1e-4f;
        };

        size_t totalAnchors = 0u;
        for (uint32_t k = 0u; k < 3u; ++k) {
            const auto anchors = buildCityRooftopStrobeAnchors(k, kits[k], layout);
            std::cout << "  Phase4Anchors[kit=" << k << "]: count=" << anchors.size() << "\n";
            BOO_CHECK(!anchors.empty() && anchors.size() <= kMaxRooftopStrobesPerCity);
            totalAnchors += anchors.size();

            const float scale = (k == 2u) ? 0.08f : 1.0f;
            const float ox = (k == 2u) ? 18.5f : 0.0f;
            const float oz = (k == 2u) ? 60.0f : 0.0f;
            auto toW = [&](const float* p) noexcept -> std::array<float, 3> {
                return {ox + p[0]*scale, p[1]*scale, oz + p[2]*scale};
            };

            for (size_t i = 0u; i < anchors.size(); ++i) {
                const auto wi = toW(anchors[i].kitPos.data());
                BOO_CHECK(anchors[i].kit == k);
                // Minimum 12 w horizontal separation across all anchors in the city.
                for (size_t j = i + 1u; j < anchors.size(); ++j) {
                    const auto wj = toW(anchors[j].kitPos.data());
                    BOO_CHECK(std::hypot(wi[0] - wj[0], wi[2] - wj[2]) >= 12.0f - 1e-4f);
                }
                if (k == 2u) {
                    BOO_CHECK(std::hypot(wi[0] - 18.5f, wi[2] - 60.0f) >= 14.0f - 1e-4f); // clear of Taipei 101
                    BOO_CHECK(std::hypot(wi[0], wi[2]) >= 18.0f - 1e-4f);                 // clear of Sanctuary
                }
                // Verify center + all 4 pedestal base corners (+-0.22 w) sit on real upward-facing roof triangles (<= 0.02 w).
                const float corners[5][2]{
                    {wi[0], wi[2]},
                    {wi[0] - 0.22f, wi[2] - 0.22f}, {wi[0] + 0.22f, wi[2] - 0.22f},
                    {wi[0] + 0.22f, wi[2] + 0.22f}, {wi[0] - 0.22f, wi[2] + 0.22f}};
                std::array<bool, 5> cornerSupported{};
                for (const auto& sub : kits[k].submeshes) {
                    if (sub.material == 6u || sub.material == 15u || sub.material == 16u) continue;
                    for (uint32_t t = 0u; t + 2u < sub.indexCount; t += 3u) {
                        const auto a = toW(kits[k].vertices[kits[k].indices[sub.firstIndex + t]].positionMaterial);
                        const auto b = toW(kits[k].vertices[kits[k].indices[sub.firstIndex + t + 1u]].positionMaterial);
                        const auto c = toW(kits[k].vertices[kits[k].indices[sub.firstIndex + t + 2u]].positionMaterial);
                        if (std::abs(a[1] - wi[1]) > 0.03f || std::abs(b[1] - wi[1]) > 0.03f || std::abs(c[1] - wi[1]) > 0.03f) continue;
                        const float nx = (b[1]-a[1])*(c[2]-a[2]) - (b[2]-a[2])*(c[1]-a[1]);
                        const float ny = (b[2]-a[2])*(c[0]-a[0]) - (b[0]-a[0])*(c[2]-a[2]);
                        const float nz = (b[0]-a[0])*(c[1]-a[1]) - (b[1]-a[1])*(c[0]-a[0]);
                        const float ln = std::sqrt(nx*nx + ny*ny + nz*nz);
                        if (ln <= 1e-6f || ny / ln < 0.95f) continue;
                        for (size_t ci = 0u; ci < 5u; ++ci) {
                            if (!cornerSupported[ci] && triContainsXZ(corners[ci][0], corners[ci][1], a, b, c))
                                cornerSupported[ci] = true;
                        }
                    }
                }
                if (k == 1u || k == 2u) {
                    for (const auto& p : layout.placements) {
                        if (p.kit != k || p.part == 63u || p.part == 65u || p.modules[2] >= layout.modules.size()) continue;
                        const Bmesh& lod2 = layout.modules[p.modules[2]];
                        auto pToW = [&](const float* lp) noexcept -> std::array<float, 3> {
                            const float kx = p.rows[0]*lp[0] + p.rows[1]*lp[1] + p.rows[2]*lp[2] + p.rows[3];
                            const float ky = p.rows[4]*lp[0] + p.rows[5]*lp[1] + p.rows[6]*lp[2] + p.rows[7];
                            const float kz = p.rows[8]*lp[0] + p.rows[9]*lp[1] + p.rows[10]*lp[2] + p.rows[11];
                            return {ox + kx*scale, ky*scale, oz + kz*scale};
                        };
                        for (const auto& sub : lod2.submeshes) {
                            if ((sub.part >> 16) != 0u || sub.material == 10u) continue;
                            for (uint32_t t = 0u; t + 2u < sub.indexCount; t += 3u) {
                                const auto a = pToW(lod2.vertices[lod2.indices[sub.firstIndex + t]].positionMaterial);
                                const auto b = pToW(lod2.vertices[lod2.indices[sub.firstIndex + t + 1u]].positionMaterial);
                                const auto c = pToW(lod2.vertices[lod2.indices[sub.firstIndex + t + 2u]].positionMaterial);
                                if (std::abs(a[1] - wi[1]) > 0.03f || std::abs(b[1] - wi[1]) > 0.03f || std::abs(c[1] - wi[1]) > 0.03f) continue;
                                const float nx = (b[1]-a[1])*(c[2]-a[2]) - (b[2]-a[2])*(c[1]-a[1]);
                                const float ny = (b[2]-a[2])*(c[0]-a[0]) - (b[0]-a[0])*(c[2]-a[2]);
                                const float nz = (b[0]-a[0])*(c[1]-a[1]) - (b[1]-a[1])*(c[0]-a[0]);
                                const float ln = std::sqrt(nx*nx + ny*ny + nz*nz);
                                if (ln <= 1e-6f || ny / ln < 0.95f) continue;
                                for (size_t ci = 0u; ci < 5u; ++ci) {
                                    if (!cornerSupported[ci] && triContainsXZ(corners[ci][0], corners[ci][1], a, b, c))
                                        cornerSupported[ci] = true;
                                }
                            }
                        }
                    }
                }
                for (size_t ci = 0u; ci < 5u; ++ci) BOO_CHECK(cornerSupported[ci]);

                // Independently verify no placement AABB rises above wi[1] + 0.15 w directly over (wi[0], wi[2]).
                if (k == 1u || k == 2u) {
                    for (const auto& p : layout.placements) {
                        if (p.kit != k || p.part == 63u || p.part == 65u || p.modules[0] >= layout.modules.size()) continue;
                        const auto& b = layout.modules[p.modules[0]].bounds;
                        float x0 = 1e20f, x1 = -1e20f, y1 = -1e20f, z0 = 1e20f, z1 = -1e20f;
                        for (unsigned c = 0u; c < 8u; ++c) {
                            const float lp[3]{(c & 1u) ? b[3] : b[0], (c & 2u) ? b[4] : b[1], (c & 4u) ? b[5] : b[2]};
                            const float kx = p.rows[0]*lp[0] + p.rows[1]*lp[1] + p.rows[2]*lp[2] + p.rows[3];
                            const float ky = p.rows[4]*lp[0] + p.rows[5]*lp[1] + p.rows[6]*lp[2] + p.rows[7];
                            const float kz = p.rows[8]*lp[0] + p.rows[9]*lp[1] + p.rows[10]*lp[2] + p.rows[11];
                            x0 = std::min(x0, ox + kx*scale); x1 = std::max(x1, ox + kx*scale);
                            y1 = std::max(y1, ky*scale);
                            z0 = std::min(z0, oz + kz*scale); z1 = std::max(z1, oz + kz*scale);
                        }
                        if (wi[0] >= x0 - 0.30f && wi[0] <= x1 + 0.30f && wi[2] >= z0 - 0.30f && wi[2] <= z1 + 0.30f) {
                            // Allow only the host placement itself (its top equals wi[1] within 0.15 w).
                            BOO_CHECK(y1 <= wi[1] + 0.16f);
                        }
                    }
                }
            }
        }
        BOO_CHECK(totalAnchors <= kMaxTotalRooftopStrobes);
    }
    return true;
}

int main(int argc, char** argv) {
    boo::Logger::instance().setConsoleEnabled(false);
    if (argc > 1) {
        const auto parsePart = [&]() {
            if (argc != 3 || std::string_view(argv[1]) != "--part") return false;
            const std::string_view spec(argv[2]);
            const char* const begin = spec.data();
            const char* const end = begin + spec.size();
            const auto first = std::from_chars(begin, end, gPart);
            if (first.ec != std::errc{} || first.ptr == end || *first.ptr != '/') return false;
            const auto second = std::from_chars(first.ptr + 1, end, gParts);
            return second.ec == std::errc{} && second.ptr == end && gPart >= 1 && gPart <= gParts;
        };
        if (!parsePart()) {
            std::cerr << "Usage: boo_unit_tests [--part N/COUNT]\n";
            return 2;
        }
    }

    runTest("CityPracticalLightTable", testCityPracticalLightTable);
    runTest("TaipeiHorizonBeltAndPartRegistry", testTaipeiHorizonBeltAndPartRegistry);
    runTest("CityMediaFacadesAndGate", testCityMediaFacadesAndGate);
    runTest("Phase3RiverCraftAndTraffic", testPhase3RiverCraftAndTraffic);
    runTest("Phase4AirspaceAndRooftopStrobes", testPhase4AirspaceAndRooftopStrobes);

    runTest("GamepadSlotSelectionAndArbitration", testGamepadSlotSelectionAndArbitration);
    runTest("GamepadAnalogNormalization", testGamepadAnalogNormalization);
    runTest("GamepadFocusAndModalGenerations", testGamepadFocusAndModalGenerations);
    runTest("GamepadMenuHoldAndChords", testGamepadMenuHoldAndChords);
    runTest("GamepadViewerMapping", testGamepadViewerMapping);
    runTest("GamepadDialogNavigationAndCloseSafety", testGamepadDialogNavigationAndCloseSafety);
    runTest("GamepadAtomicNonOverwritingExport", testGamepadAtomicNonOverwritingExport);
    runTest("GamepadPlaybackSuspendAndLoopPauseSafety", testGamepadPlaybackSuspendAndLoopPauseSafety);
    runTest("GamepadHandheldLayoutAndConfirmClamping", testGamepadHandheldLayoutAndConfirmClamping);
    runTest("SynthGoldenPcmHash", testSynthGoldenPcmHash);
    runTest("AudioAsyncDecodeAndBoundedReclamation", testAudioAsyncDecodeAndBoundedReclamation);
    runTest("MediaFoundationBlockingReaperAndCapacity", testMediaFoundationBlockingReaperAndCapacity);
    runTest("CameraSessionStopsForDialogs", testCameraSessionStopsForDialogs);
    runTest("DialogsWaitForACleanFrame", testDialogsWaitForACleanFrame);
    runTest("LiveCodecSeparationAndIdempotency", testLiveCodecSeparationAndIdempotency);
    runTest("PsdbForcedStreamRejectionLegacyFallback", testPsdbForcedStreamRejectionLegacyFallback);
    runTest("PresetBannerTimer", testPresetBannerTimer);
    runTest("Crc32Ieee", testCrc32Ieee);
    runTest("QualityPresetShaderContract", testQualityPresetShaderContract);
    runTest("UnicodeDropExtensionCheck", testUnicodeDropExtensionCheck);
    runTest("SanctuaryParcelHandoff", testSanctuaryParcelHandoff);
    runTest("CityModuleLodTransitions", testCityModuleLodTransitions);
    runTest("CityModulesPreserveAuthoredKits", testCityModulesPreserveAuthoredKits);
    runTest("FlockFormations", testFlockFormations);
    runTest("WorkoutGovernor", testWorkoutGovernor);
    runTest("StartupProgress", testStartupProgress);
    runTest("PipelineCompilerInlineFallbackWhenThreadFails", testPipelineCompilerInlineFallbackWhenThreadFails);
    runTest("ShadersRunOnEveryGpu", testShadersRunOnEveryGpu);
    runTest("AppIdentityPrecedesEveryDevice", testAppIdentityPrecedesEveryDevice);
    runTest("PhysxSuite", testPhysxSuite);
    runTest("LastLight", testLastLight);
    runTest("TrilogyMeshAudioAndCamera",testTrilogyMeshAudioAndCamera);
    runTest("FilmOrbits", testFilmOrbits);
    runTest("MirrorWitnessFrustum", testMirrorWitnessFrustum);
    runTest("DawnEgretFramingAndClearance", testDawnEgretFramingAndClearance);
    runTest("AuthoredFocusCues",testAuthoredFocusCues);
    runTest("BenchmarkMomentsKeepTheirCamera", testBenchmarkMomentsKeepTheirCamera);
    runTest("FilmFlightsAreSmooth", testFilmFlightsAreSmooth);
    runTest("MirrorWitnessMatchesItsReflection", testMirrorWitnessMatchesItsReflection);
    runTest("SceneShadersTestDepthFirst", testSceneShadersTestDepthFirst);
    runTest("KeepsakeLightSwitch", testKeepsakeLightSwitch);
    runTest("KeepsakeRoomMatchesMesh", testKeepsakeRoomMatchesMesh);
    runTest("KeepsakeLightReachesTracedHits", testKeepsakeLightReachesTracedHits);
    runTest("GlassSnapshotCoversRefractionReach", testGlassSnapshotCoversRefractionReach);
    runTest("FilmFlightsClearTheSet", testFilmFlightsClearTheSet);
    runTest("CityBitangentsKeepRoomsUpright", testCityBitangentsKeepRoomsUpright);
    runTest("DawnFocusSightline",testDawnFocusSightline);
    runTest("AircraftHeroFraming",testAircraftHeroFraming);
    runTest("ShowVisualModeRoutingAndEnamelMicrocosmKit", testShowVisualModeRoutingAndEnamelMicrocosmKit);
    runTest("MadameNModelManifestAndAsyncFallback", testMadameNModelManifestAndAsyncFallback);
    runTest("FullFilm360sScoreCaptionsAndEditions", testFullFilm360sScoreCaptionsAndEditions);
    runTest("LateFilmEditionSeekAudioContinuity", testLateFilmEditionSeekAudioContinuity);
    runTest("MediaPrivacyRedactionAndFaultFallback", testMediaPrivacyRedactionAndFaultFallback);
    runTest("CustomAudioTrackDecoderAndCrossfade", testCustomAudioTrackDecoderAndCrossfade);
    runTest("RecordedSoundtrackFidelity", testRecordedSoundtrackFidelity);
    runTest("JsonParserAndSerializer", testJsonParserAndSerializer);
    runTest("PublicWorldLocators", testPublicWorldLocators);
    runTest("ProductionCueSheetsAndManifest", testProductionCueSheetsAndManifest);
    runTest("ManifestProvenanceAndByteIntegrity", testManifestProvenanceAndByteIntegrity);
    runTest("InvalidCueFixturesRejected", testInvalidCueFixturesRejected);
    runTest("TimelineClockArithmeticAndFailover", testTimelineClockArithmeticAndFailover);
    runTest("PrecisionTransport", testPrecisionTransport);
    runTest("SoloTransportStaysInItsRange", testSoloTransportStaysInItsRange);
    runTest("QualityLadderHysteresisAndVramPressure", testQualityLadderHysteresisAndVramPressure);
    runTest("LiteStartupAndLadder", testLiteStartupAndLadder);
    runTest("FallbackOrchestratorFaultIsolation", testFallbackOrchestratorFaultIsolation);
    runTest("ScriptedDirectorDeterminismAndBounds", testScriptedDirectorDeterminismAndBounds);
    runTest("BenchmarkFileExports", testBenchmarkFileExports);
    runTest("SettingsAndPathRedaction", testSettingsAndPathRedaction);
    runTest("OptionalReflex", testOptionalReflex);
    runTest("M1CameraLetterboxAndFlashSafety", testM1CameraLetterboxAndFlashSafety);
    runTest("AudioClicklessCrossfadeAndGainRamps", testAudioClicklessCrossfadeAndGainRamps);
    runTest("AudioReactiveFollowerBeatAndFlashSafety", testAudioReactiveFollowerBeatAndFlashSafety);
    runTest("TimelineClockSwitchAndTaipei101FinaleFraming", testTimelineClockSwitchAndTaipei101FinaleFraming);
    runTest("UiTextLanguages", testUiTextLanguages);
    runTest("ResultsStartupAndComparison", testResultsStartupAndComparison);
    runTest("UiStringCatalogs", testUiStringCatalogs);

    if (gTestsRun == 0) {
        std::cerr << "No unit tests ran.\n";
        return 2;
    }
    std::cout << "\nUnit Test Summary: " << (gTestsRun - gTestsFailed) << "/" << gTestsRun << " passed.\n";
    return gTestsFailed == 0 ? 0 : 1;
}
