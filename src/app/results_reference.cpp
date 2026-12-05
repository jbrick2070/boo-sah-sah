#include "boo/results_reference.hpp"

#include <windows.h>
#include <array>
#include <cmath>
#include <string_view>

namespace boo {
namespace {
using E = BenchmarkEvidence;
using F = BenchmarkFeature;
constexpr std::string_view referenceBuildP1 = "2.1.0.0";
constexpr std::string_view referenceBuildP2 = "2.4.0.0";
constexpr std::string_view referenceBuildP3 = "2.4.1.0";
constexpr std::string_view referenceBuildP4 = "2.4.2.0";
constexpr uint32_t referenceProtocolP1 = 1u;
constexpr uint32_t referenceProtocolP2 = 2u;
constexpr uint32_t referenceProtocolP3 = 3u;
constexpr uint32_t referenceProtocolP4 = 4u;
constexpr double referenceColdStartupSeconds = 36.7; // 35.8 and 37.7 s with --cold-shader-cache, 2026-11-28
constexpr double referenceWarmStartupSeconds = 7.4;  // 7.25 and 7.52 s, 2026-11-28
constexpr uint64_t referenceDriverP1 = (32ull << 48) | (16ull << 16) | 2140ull;
constexpr uint64_t referenceDriverP2 = (32ull << 48) | (16ull << 16) | 2147ull;
constexpr uint64_t referenceDriverP3 = (32ull << 48) | (16ull << 16) | 2147ull;
constexpr uint64_t referenceDriverP4 = (32ull << 48) | (16ull << 16) | 2147ull;

// First completed mains-powered measurement per protocol, documented in
// docs/BENCHMARK_REFERENCE.md. These data are public hardware and timing fields.
constexpr ResultsReference reference(std::string_view build, uint32_t protocol, uint64_t driver,
                                     BenchmarkMode mode, unsigned inputWidth, unsigned inputHeight,
                                     double median, double maximum, std::array<E, 7> evidence) {
    BenchmarkSnapshot s{};
    s.mode = mode;
    s.stage = BenchmarkStage::Finished;
    s.outcome = ResultsOutcome::Completed;
    s.protocol = protocol;
    s.warmupCount = kResultsWarmupCount;
    s.measuredCount = kResultsMeasuredCount;
    s.width = 1280;
    s.height = 720;
    s.inputWidth = inputWidth;
    s.inputHeight = inputHeight;
    s.vendorId = 0x10de;
    s.deviceId = 0x2c59;
    s.driverVersion = driver;
    s.power = BenchmarkPower::Mains;
    s.evidence = evidence;
    s.medianMs = median;
    s.worstMs = maximum;
    return {build.data(), s, {ResultsCpuModel::IntelCoreUltra9_275HX, ResultsNpuModel::IntelAiBoost},
            referenceColdStartupSeconds, referenceWarmStartupSeconds};
}
constexpr auto references = std::to_array<ResultsReference>({
    // Protocol 1 (immutable 2.1.0.0 baseline, 2026-11-28, driver 32.0.16.2140).
    reference(referenceBuildP1, referenceProtocolP1, referenceDriverP1,
              BenchmarkMode::Raster, 1280, 720, 0.5819, 0.6006,
              {E::FilmGpu, E::RasterGpu, E::HlslGpu, E::Unknown, E::ScriptedCpu, E::Off, E::Off}),
    reference(referenceBuildP1, referenceProtocolP1, referenceDriverP1,
              BenchmarkMode::PathTracing, 1280, 720, 4.0999, 5.0287,
              {E::FilmGpu, E::PathTracingGpu, E::HlslGpu, E::Unknown, E::ScriptedCpu, E::Off, E::Off}),
    reference(referenceBuildP1, referenceProtocolP1, referenceDriverP1,
              BenchmarkMode::DlssQuality, 853, 480, 0.9440, 1.3090,
              {E::FilmGpu, E::RasterGpu, E::HlslGpu, E::Unknown, E::ScriptedCpu, E::Off, E::DlssGpu}),
    // Protocol 2 (2.4.0.0 baseline with v2.4.0.0 shading/post/atmosphere, 2026-12-04, driver 32.0.16.2147).
    reference(referenceBuildP2, referenceProtocolP2, referenceDriverP2,
              BenchmarkMode::Raster, 1280, 720, 0.8135, 1.5665,
              {E::FilmGpu, E::RasterGpu, E::HlslGpu, E::Unknown, E::ScriptedCpu, E::Off, E::Off}),
    reference(referenceBuildP2, referenceProtocolP2, referenceDriverP2,
              BenchmarkMode::PathTracing, 1280, 720, 6.9582, 9.5294,
              {E::FilmGpu, E::PathTracingGpu, E::HlslGpu, E::Unknown, E::ScriptedCpu, E::Off, E::Off}),
    reference(referenceBuildP2, referenceProtocolP2, referenceDriverP2,
              BenchmarkMode::DlssQuality, 853, 480, 1.1690, 2.1181,
              {E::FilmGpu, E::RasterGpu, E::HlslGpu, E::Unknown, E::ScriptedCpu, E::Off, E::DlssGpu}),
    // Protocol 3 (2.4.1.0 baseline with craft pack & Xe register-pressure tuning, 2026-12-05, driver 32.0.16.2147).
    reference(referenceBuildP3, referenceProtocolP3, referenceDriverP3,
              BenchmarkMode::Raster, 1280, 720, 0.7304, 1.3397,
              {E::FilmGpu, E::RasterGpu, E::HlslGpu, E::Unknown, E::ScriptedCpu, E::Off, E::Off}),
    reference(referenceBuildP3, referenceProtocolP3, referenceDriverP3,
              BenchmarkMode::PathTracing, 1280, 720, 5.4236, 9.6172,
              {E::FilmGpu, E::PathTracingGpu, E::HlslGpu, E::Unknown, E::ScriptedCpu, E::Off, E::Off}),
    reference(referenceBuildP3, referenceProtocolP3, referenceDriverP3,
              BenchmarkMode::DlssQuality, 853, 480, 1.0740, 2.0114,
              {E::FilmGpu, E::RasterGpu, E::HlslGpu, E::Unknown, E::ScriptedCpu, E::Off, E::DlssGpu}),
    // Protocol 4 (2.4.2.0 Living-City Craft & Story Pack, 2026-12-05, driver 32.0.16.2147).
    reference(referenceBuildP4, referenceProtocolP4, referenceDriverP4,
              BenchmarkMode::Raster, 1280, 720, 0.7552, 0.7848,
              {E::FilmGpu, E::RasterGpu, E::HlslGpu, E::Unknown, E::ScriptedCpu, E::Off, E::Off}),
    reference(referenceBuildP4, referenceProtocolP4, referenceDriverP4,
              BenchmarkMode::PathTracing, 1280, 720, 6.8709, 10.3137,
              {E::FilmGpu, E::PathTracingGpu, E::HlslGpu, E::Unknown, E::ScriptedCpu, E::Off, E::Off}),
    reference(referenceBuildP4, referenceProtocolP4, referenceDriverP4,
              BenchmarkMode::DlssQuality, 853, 480, 1.3811, 2.1685,
              {E::FilmGpu, E::RasterGpu, E::HlslGpu, E::Unknown, E::ScriptedCpu, E::Off, E::DlssGpu}),
});
constexpr ResultsReference renderReference(const char* build, uint32_t protocol, uint64_t driver,
                                           double renderSeconds, double megaSamplesPerSecond) {
    BenchmarkSnapshot s{};
    s.mode = BenchmarkMode::RenderTest;
    s.stage = BenchmarkStage::Finished;
    s.outcome = ResultsOutcome::Completed;
    s.protocol = protocol;
    s.width = s.inputWidth = 1920;
    s.height = s.inputHeight = 1080;
    s.vendorId = 0x10de;
    s.deviceId = 0x2c59;
    s.driverVersion = driver;
    s.power = BenchmarkPower::Mains;
    s.tilesDone = s.tilesTotal = 510;
    s.samplesPerPixel = 24;
    s.renderPathTraced = true;
    s.renderSeconds = renderSeconds;
    s.megaSamplesPerSecond = megaSamplesPerSecond;
    return {build, s, {ResultsCpuModel::IntelCoreUltra9_275HX, ResultsNpuModel::IntelAiBoost},
            referenceColdStartupSeconds, referenceWarmStartupSeconds};
}
constexpr auto renderReferences = std::to_array<ResultsReference>({
    // Protocol 1: median of three path-traced runs on 2026-11-28: 25.0, 23.3, 23.0 s.
    renderReference("2.1.1.0", referenceProtocolP1, referenceDriverP1, 23.3, 2.1),
    // Protocol 2: median of three path-traced runs on 2026-12-04: 31.3780, 31.4446, 28.5914 s.
    renderReference("2.4.0.0", referenceProtocolP2, referenceDriverP2, 31.3780, 1.5860),
    // Protocol 3: median of three path-traced runs on 2026-12-05: 31.2178, 30.3898, 31.2711 s.
    renderReference("2.4.1.0", referenceProtocolP3, referenceDriverP3, 31.2178, 1.5942),
    // Protocol 4: median of three path-traced runs on 2026-12-05: 63.7374, 31.4830, 32.5016 s.
    renderReference("2.4.2.0", referenceProtocolP4, referenceDriverP4, 32.5016, 1.5312),
});
constexpr ResultsReference tourReference(const char* build, uint32_t protocol, uint64_t driver,
                                         double medianMs,
                                         std::array<double, kFilmTourSceneCount> sceneMedians,
                                         std::array<double, kFilmTourSceneCount> sceneWorst) {
    BenchmarkSnapshot s{};
    s.mode = BenchmarkMode::FilmTour;
    s.stage = BenchmarkStage::Finished;
    s.outcome = ResultsOutcome::Completed;
    s.protocol = protocol;
    s.width = s.inputWidth = 1280;
    s.height = s.inputHeight = 720;
    s.vendorId = 0x10de;
    s.deviceId = 0x2c59;
    s.driverVersion = driver;
    s.power = BenchmarkPower::Mains;
    s.evidence = {E::FilmGpu, E::RasterGpu, E::HlslGpu, E::Unknown, E::ScriptedCpu, E::Off, E::Off};
    s.tourFramesDone = kFilmTourSceneCount * (kFilmTourWarmupCount + kFilmTourMeasuredCount);
    s.medianMs = medianMs;
    s.tourMediansMs = sceneMedians;
    s.tourWorstMs = sceneWorst;
    return {build, s, {ResultsCpuModel::IntelCoreUltra9_275HX, ResultsNpuModel::IntelAiBoost},
            referenceColdStartupSeconds, referenceWarmStartupSeconds};
}
constexpr auto tourReferences = std::to_array<ResultsReference>({
    // Protocol 1: RTX 5080 laptop, 2026-11-28, build 2.2.0.0: middle of three runs (0.5445 / 0.5461 / 0.5493 ms).
    tourReference("2.2.0.0", referenceProtocolP1, referenceDriverP1, 0.5461,
                  {0.6928, 1.1889, 0.8103, 0.5055, 0.1405, 0.5590},
                  {1.0172, 1.5664, 0.8580, 0.5749, 0.1761, 0.6084}),
    // Protocol 2: RTX 5080 laptop, 2026-12-04, build 2.4.0.0: middle of three runs (0.7599 / 0.7955 / 0.8097 ms).
    tourReference("2.4.0.0", referenceProtocolP2, referenceDriverP2, 0.7955,
                  {0.9225, 2.4312, 1.2459, 0.7098, 0.1562, 0.8177},
                  {1.8183, 3.2983, 2.2623, 1.5769, 0.1775, 1.5863}),
    // Protocol 3: RTX 5080 laptop, 2026-12-05, build 2.4.1.0: middle of three runs (0.7244 / 0.7424 / 0.7425 ms).
    tourReference("2.4.1.0", referenceProtocolP3, referenceDriverP3, 0.7424,
                  {0.8501, 1.9933, 1.1078, 0.6863, 0.1600, 0.8121},
                  {1.7697, 2.9820, 2.0452, 1.5427, 0.1820, 1.2363}),
    // Protocol 4: RTX 5080 laptop, 2026-12-05, build 2.4.2.0: middle of three runs (0.7297 / 0.7474 / 0.7598 ms).
    tourReference("2.4.2.0", referenceProtocolP4, referenceDriverP4, 0.7474,
                  {0.8697, 1.8947, 1.1687, 0.7000, 0.1662, 0.7776},
                  {1.8772, 2.7811, 2.2438, 2.0097, 0.1811, 1.7184}),
});
} // namespace

const ResultsReference* resultsReferenceFor(const BenchmarkSnapshot& s) noexcept {
    if (s.outcome != ResultsOutcome::Completed ||
        s.reason != BenchmarkReason::None || s.stage != BenchmarkStage::Finished)
        return nullptr;
    USHORT processMachine{}, nativeMachine{};
    if (!IsWow64Process2(GetCurrentProcess(), &processMachine, &nativeMachine) ||
        nativeMachine != IMAGE_FILE_MACHINE_AMD64 || processMachine != IMAGE_FILE_MACHINE_UNKNOWN)
        return nullptr;
    if (s.mode == BenchmarkMode::FilmTour) {
        if (!std::isfinite(s.medianMs) || s.medianMs <= 0 ||
            s.evidence[static_cast<size_t>(F::Film)] != E::FilmGpu ||
            s.evidence[static_cast<size_t>(F::Lighting)] != E::RasterGpu ||
            s.evidence[static_cast<size_t>(F::Upscaling)] != E::Off) return nullptr;
        for (size_t i = 0; i < kFilmTourSceneCount; ++i)
            if (!std::isfinite(s.tourMediansMs[i]) || s.tourMediansMs[i] <= 0 ||
                !std::isfinite(s.tourWorstMs[i]) || s.tourWorstMs[i] < s.tourMediansMs[i]) return nullptr;
        for (const auto& measured : tourReferences) {
            const auto& r = measured.snapshot;
            if (s.protocol == r.protocol &&
                s.width == r.width && s.height == r.height && s.inputWidth == r.inputWidth &&
                s.inputHeight == r.inputHeight && s.tourFramesDone == r.tourFramesDone)
                return &measured;
        }
        return nullptr;
    }
    if (s.mode == BenchmarkMode::RenderTest) {
        if (!s.renderPathTraced ||
            !std::isfinite(s.renderSeconds) || s.renderSeconds <= 0 ||
            !std::isfinite(s.megaSamplesPerSecond) || s.megaSamplesPerSecond <= 0)
            return nullptr;
        for (const auto& measured : renderReferences) {
            const auto& r = measured.snapshot;
            if (s.protocol == r.protocol &&
                s.width == r.width && s.height == r.height && s.inputWidth == r.inputWidth &&
                s.inputHeight == r.inputHeight && s.power == r.power && s.tilesTotal == r.tilesTotal &&
                s.tilesDone == s.tilesTotal && s.samplesPerPixel == r.samplesPerPixel)
                return &measured;
        }
        return nullptr;
    }
    if (s.warmupCount != kResultsWarmupCount || s.measuredCount != kResultsMeasuredCount ||
        !std::isfinite(s.medianMs) || !std::isfinite(s.worstMs) || s.medianMs < 0 || s.worstMs < s.medianMs)
        return nullptr;
    for (const auto& measured : references) {
        const auto& r = measured.snapshot;
        if (s.protocol == r.protocol && s.mode == r.mode && s.width == r.width && s.height == r.height &&
            s.inputWidth == r.inputWidth && s.inputHeight == r.inputHeight &&
            s.rayReconstruction == r.rayReconstruction && s.power == r.power &&
            s.evidence[static_cast<size_t>(F::Film)] == r.evidence[static_cast<size_t>(F::Film)] &&
            s.evidence[static_cast<size_t>(F::Lighting)] == r.evidence[static_cast<size_t>(F::Lighting)] &&
            s.evidence[static_cast<size_t>(F::Director)] == r.evidence[static_cast<size_t>(F::Director)] &&
            s.evidence[static_cast<size_t>(F::Upscaling)] == r.evidence[static_cast<size_t>(F::Upscaling)])
            return &measured;
    }
    return nullptr;
}
} // namespace boo
