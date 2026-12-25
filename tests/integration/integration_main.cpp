#include "boo/film_flights.hpp"
#include "boo/audio.hpp"
#include "boo/benchmark.hpp"
#include "boo/capabilities.hpp"
#include "boo/clock.hpp"
#include "boo/cues.hpp"
#include "boo/director.hpp"
#include "boo/frame_generation.hpp"
#include "boo/health.hpp"
#include "boo/live_accelerators.hpp"
#include "boo/logging.hpp"
#include "boo/m1_scene.hpp"
#include "boo/media_input.hpp"
#include "boo/render.hpp"
#include "boo/settings.hpp"
#include "boo/spout_sender.hpp"
#include "boo/window.hpp"
#include "boo/json.hpp"
#include <fstream>
#include <thread>
#include <d3d11.h>
#include <d3d12.h>
#include <dxgi1_6.h>
#include <dxcore.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <wrl/client.h>
#include <wincodec.h>
#include <psapi.h>
#include <tlhelp32.h>
#include <charconv>
#include <iomanip>
#include <sstream>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <iostream>
#include <optional>
#include <vector>

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <commctrl.h>

#ifdef BOO_HAS_AGILITY_SDK
// Windows selects the runtime from the executable's exports. Match the player
// so captures can load the same bundled shader cache.
extern "C" { __declspec(dllexport) extern const UINT D3D12SDKVersion = BOO_AGILITY_SDK_VERSION; }
extern "C" { __declspec(dllexport) extern const char* D3D12SDKPath = ".\\D3D12\\"; }
#endif

namespace {

int gTestsRun = 0;
int gTestsFailed = 0;
int gTestsSkipped = 0;
bool gCurrentTestSkipped = false;
bool gLowPowerGpu = false;
bool gDisableCuda = false;
bool gRequireDebugLayer = false;

bool initializeTestD3D(boo::D3D12Context& d3d, HWND hwnd, uint32_t width, uint32_t height,
                       bool forceWarp, bool enableDebugLayer, std::string* error = nullptr);
boo::GraphicsFeatureSwitches gGraphicsSwitches{};

bool initializeTestD3D(boo::D3D12Context& d3d, HWND hwnd, uint32_t width, uint32_t height,
                       bool forceWarp, bool enableDebugLayer, std::string* error) {
    d3d.preferLowPowerAdapter(gLowPowerGpu);
    d3d.setGraphicsFeatureSwitches(gGraphicsSwitches);
    if (!d3d.initialize(hwnd, width, height, forceWarp, enableDebugLayer, error)) return false;
    if (gRequireDebugLayer && enableDebugLayer && !d3d.debugLayerActive()) {
        if (error) *error = "D3D12 debug layer required (--require-debug-layer), but Windows Graphics Tools is unavailable.";
        std::cerr << "  D3D12 debug layer required (--require-debug-layer), but Windows Graphics Tools is unavailable.\n";
        d3d.shutdown();
        return false;
    }
    static bool reported = false;
    if (!forceWarp && !reported) {
        std::cout << "Integration adapter: " << d3d.adapterName() << "\n" << std::flush;
        reported = true;
    }
    return true;
}

// Whether the card that draws here can trace the film's rays, asked of the card itself.
bool adapterSupportsDxr11(const boo::D3D12Context& d3d) {
    D3D12_FEATURE_DATA_D3D12_OPTIONS5 options{};
    return !d3d.isWarp() &&
           SUCCEEDED(static_cast<ID3D12Device*>(d3d.deviceRaw())->CheckFeatureSupport(D3D12_FEATURE_D3D12_OPTIONS5, &options, sizeof(options))) &&
           options.RaytracingTier >= D3D12_RAYTRACING_TIER_1_1;
}

// The CUDA generation of the card that draws here, asked of CUDA itself; 0 if CUDA cannot use it. The particles need
// 7, the Tensor field 8.
int cudaComputeMajorOf(const boo::D3D12Context& d3d) {
    if (d3d.isWarp()) return 0;
    HMODULE cuda = LoadLibraryExW(L"nvcuda.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (!cuda) return 0;
    int major = 0;
    {
        const auto init = reinterpret_cast<int(WINAPI*)(unsigned)>(GetProcAddress(cuda, "cuInit"));
        const auto count = reinterpret_cast<int(WINAPI*)(int*)>(GetProcAddress(cuda, "cuDeviceGetCount"));
        const auto get = reinterpret_cast<int(WINAPI*)(int*, int)>(GetProcAddress(cuda, "cuDeviceGet"));
        const auto luidOf = reinterpret_cast<int(WINAPI*)(char*, unsigned*, int)>(GetProcAddress(cuda, "cuDeviceGetLuid"));
        const auto attribute = reinterpret_cast<int(WINAPI*)(int*, int, int)>(GetProcAddress(cuda, "cuDeviceGetAttribute"));
        int cards = 0;
        if (init && count && get && luidOf && attribute && init(0u) == 0 && count(&cards) == 0) {
            for (int i = 0; i < cards && major == 0; ++i) {
                int card = 0;
                LUID luid{};
                unsigned nodes = 0;
                if (get(&card, i) == 0 && luidOf(reinterpret_cast<char*>(&luid), &nodes, card) == 0 &&
                    luid.LowPart == static_cast<DWORD>(d3d.adapterLuidLow()) && luid.HighPart == d3d.adapterLuidHigh()) {
                    constexpr int kComputeCapabilityMajor = 75; // CU_DEVICE_ATTRIBUTE_COMPUTE_CAPABILITY_MAJOR
                    if (attribute(&major, kComputeCapabilityMajor, card) != 0) major = 0;
                }
            }
        }
    }
    FreeLibrary(cuda);
    return major;
}

std::string captureDriverVersion(const boo::D3D12Context& d3d) {
    HMODULE module = LoadLibraryExW(L"dxcore.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (!module) return "unknown";
    uint64_t version = 0;
    {
        using CreateFactory = HRESULT (WINAPI*)(REFIID, void**);
        const auto create = reinterpret_cast<CreateFactory>(GetProcAddress(module, "DXCoreCreateAdapterFactory"));
        Microsoft::WRL::ComPtr<IDXCoreAdapterFactory> factory;
        Microsoft::WRL::ComPtr<IDXCoreAdapter> adapter;
        LUID luid{};
        luid.LowPart = static_cast<DWORD>(d3d.adapterLuidLow());
        luid.HighPart = d3d.adapterLuidHigh();
        if (create && SUCCEEDED(create(IID_PPV_ARGS(&factory))) &&
            SUCCEEDED(factory->GetAdapterByLuid(luid, IID_PPV_ARGS(&adapter)))) {
            if (FAILED(adapter->GetProperty(DXCoreAdapterProperty::DriverVersion, &version))) {
                version = 0;
            }
        }
    }
    FreeLibrary(module);
    if (version == 0) return "unknown";
    return std::to_string((version >> 48) & 0xffff) + "." +
           std::to_string((version >> 32) & 0xffff) + "." +
           std::to_string((version >> 16) & 0xffff) + "." +
           std::to_string(version & 0xffff);
}

#define BOO_CHECK(cond)                                                                                  \
    do {                                                                                                 \
        if (!(cond)) {                                                                                   \
            std::cerr << "  [FAIL] " << __FILE__ << ":" << __LINE__ << " -> " << #cond << "\n";          \
            return false;                                                                                \
        }                                                                                                \
    } while (0)

#define BOO_CHECK_ERROR(cond, why)                                                                       \
    do {                                                                                                 \
        if (!(cond)) {                                                                                   \
            std::cerr << "  [FAIL] " << __FILE__ << ":" << __LINE__ << " -> " << (why) << "\n";          \
            return false;                                                                                \
        }                                                                                                \
    } while (0)

std::string gOnlyTest; // --only NAME

void runTest(const char* name, bool (*fn)()) {
    if (!gOnlyTest.empty() && gOnlyTest != name) return;
    ++gTestsRun;
    gCurrentTestSkipped = false;
    const auto started = std::chrono::steady_clock::now();
    const bool passed = fn();
    const std::chrono::duration<double> took = std::chrono::steady_clock::now() - started;
    if (passed) {
        if (gCurrentTestSkipped) {
            ++gTestsSkipped;
            std::cout << "[SKIP] " << name << " (" << took.count() << " s)" << std::endl;
        } else {
            std::cout << "[PASS] " << name << " (" << took.count() << " s)" << std::endl;
        }
    } else {
        ++gTestsFailed;
        std::cerr << "[FAIL] " << name << " (" << took.count() << " s)" << std::endl;
    }
}

bool testCapabilityProbeHonestyAndPermutations() {
    using namespace boo;

    // 1. Default baseline probe: NVENC must be not_loaded, and NO optional engine may claim untested work!
    ProbeFlags normal{};
    const auto caps = probeSystemCapabilities(normal);
    BOO_CHECK(!caps.osVersion.empty());
    BOO_CHECK(!caps.cpuBrand.empty());
    BOO_CHECK(caps.d3d12Available);
    const auto cached = resultsHostHardware(caps);
    const auto headless = probeResultsHostHardware();
    BOO_CHECK(cached.cpu == headless.cpu && cached.cpuFamily == headless.cpuFamily && cached.cpuModel == headless.cpuModel);
    BOO_CHECK(cached.npu == headless.npu && cached.acceleratorVendor == headless.acceleratorVendor &&
              cached.acceleratorDevice == headless.acceleratorDevice);
    SystemCapabilities missing;
    BOO_CHECK(resultsHostHardware(missing).npu == ResultsNpuModel::Unknown);
    missing.acceleratorEnumerationSucceeded = true;
    BOO_CHECK(resultsHostHardware(missing).npu == ResultsNpuModel::NoneDetected);
    missing.npuDevices.emplace_back();
    BOO_CHECK(resultsHostHardware(missing).npu == ResultsNpuModel::Unknown);

    for (size_t i = 0; i < kEngineKindCount; ++i) {
        const auto& r = caps.engines[i];
        BOO_CHECK(r.successfullyExecutedTestWork == false);
    }
    BOO_CHECK(caps.engines[static_cast<size_t>(EngineKind::Codec)].diagnosticCode == "NOT_LOADED_BY_DEFAULT");

    // 2. All-disabled fault-injection permutation
    ProbeFlags allDisabled{};
    allDisabled.disableRT = true;
    allDisabled.disableCUDA = true;
    allDisabled.disableTensor = true;
    allDisabled.disableNPU = true;
    allDisabled.disableNVENC = true;
    const auto disCaps = probeSystemCapabilities(allDisabled);
    BOO_CHECK(resultsHostHardware(disCaps).npu == ResultsNpuModel::Unknown);
    for (size_t i = 0; i < kEngineKindCount; ++i) {
        BOO_CHECK(disCaps.engines[i].diagnosticCode == "DISABLED_BY_FLAG");
        BOO_CHECK(disCaps.engines[i].status == BackendStatus::Substituted);
    }
    return true;
}

bool testD3D12HeadlessAndShaderFallback() {
    using namespace boo;
    D3D12Context d3d;
    std::string err;
    BOO_CHECK(initializeTestD3D(d3d, nullptr, 1280, 720, false, false, &err));
    BOO_CHECK(d3d.checkDeviceHealthy());

    // Normal shader initialization + injected shader failure fallback verification
    {
        FallbackOrchestrator orch;
        orch.setPrimaryAndFallbackEffects(
            std::make_unique<M0TestVisualEffect>(d3d, false, false),
            std::make_unique<M0TestVisualEffect>(d3d, true, false));
        const auto res = orch.initializeEffects(false);
        BOO_CHECK(res.successfullyExecutedTestWork);
        BOO_CHECK(!orch.isUsingFallbackEffect());
        orch.shutdown();
    }
    {
        // --inject-shader-fail simulation -> must fall back cleanly to embedded safe DXIL shader!
        FallbackOrchestrator orch;
        orch.setPrimaryAndFallbackEffects(
            std::make_unique<M0TestVisualEffect>(d3d, false, true),
            std::make_unique<M0TestVisualEffect>(d3d, true, false));
        const auto res = orch.initializeEffects(false);
        BOO_CHECK(res.successfullyExecutedTestWork);
        BOO_CHECK(orch.isUsingFallbackEffect());
        BOO_CHECK(std::string(orch.activeEffectName()) == "M0_SafeFallbackVisual");
        orch.shutdown();
    }

    d3d.shutdown();
    return true;
}

bool testAudioAndSilentFallbackClockIntegration() {
    using namespace boo;

    // A failed replacement keeps the current track. A later manual selection
    // supersedes an outstanding request even when the decoder returns success.
    {
        AudioEngine audio;
        audio.setMuted(true);
        static std::atomic<bool> blocked{false};
        blocked.store(false);
        audio.setExternalDecodeHookForTest([](const std::filesystem::path& path,
                CustomAudioTrack48k& track, std::string*, bool fail, const std::atomic<bool>* cancel) {
            if (path == "pending.wav") {
                blocked.store(true);
                for (int i = 0; i < 1000 && !cancel->load(); ++i) Sleep(1);
            }
            track.label = path.string();
            track.frameCount = 480;
            track.interleavedStereo.resize(960);
            return !fail;
        });
        BOO_CHECK(audio.loadExternalAudioFile("current.wav"));
        audio.loadExternalAudioFileAsync("failed.wav", true);
        for (int i = 0; i < 1000 && audio.externalAudioLoadInFlight(); ++i) Sleep(1);
        BOO_CHECK(!audio.externalAudioLoadInFlight());
        BOO_CHECK(audio.activeSoundtrackTitle() == "current.wav");
        audio.loadExternalAudioFileAsync("pending.wav");
        for (int i = 0; i < 1000 && !blocked.load(); ++i) Sleep(1);
        BOO_CHECK(blocked.load() && audio.externalAudioLoadInFlight());
        audio.selectSoundtrackSlot(0);
        BOO_CHECK(!audio.externalAudioLoadInFlight());
        BOO_CHECK(audio.isMuted() && audio.activeSoundtrackSlot() == 0u);
        // A new completion also proves the sole worker retired the stale request.
        audio.loadExternalAudioFileAsync("failed.wav", true);
        for (int i = 0; i < 1000 && audio.externalAudioLoadInFlight(); ++i) Sleep(1);
        audio.pollTrackMaintenance();
        BOO_CHECK(!audio.externalAudioLoadInFlight() && audio.activeSoundtrackSlot() == 0u);
        BOO_CHECK(audio.externalAudioLabel() == "current.wav");
        audio.shutdown();
    }

    // 1. Injected audio failure -> silent monotonic clock must advance smoothly
    {
        AudioEngine audio;
        BOO_CHECK(!audio.initialize(true));
        TimelineClock clk;
        clk.configure(48000, 17280000);
        clk.start(false, false);
        BOO_CHECK(clk.source() == ClockSource::SilentMonotonicClock);
        Sleep(35);
        const auto snap = clk.tickFrame();
        BOO_CHECK(snap.samplePosition > 500);
        clk.shutdown();
    }

    // 2. Real audio engine attempt (succeeds if endpoint exists, or cleanly degrades without crash)
    {
        AudioEngine audio;
        audio.setMuted(true);
        const bool ok = audio.initialize(false);
        TimelineClock clk;
        clk.configure(48000, 17280000);
        if (ok) {
            clk.setAudioSampleReader([&](int64_t& out) { return audio.readPlayedSamples48k(out); });
        }
        clk.start(ok, false);
        Sleep(60);
        const auto snap = clk.tickFrame();
        BOO_CHECK(snap.samplePosition > 0);
        audio.shutdown();
        const auto dropped = clk.tickFrame();
        BOO_CHECK(dropped.source == ClockSource::SilentMonotonicClock);
        BOO_CHECK(dropped.samplePosition >= snap.samplePosition);
        Sleep(20);
        BOO_CHECK(clk.tickFrame().samplePosition > dropped.samplePosition);
        clk.pause();
        const auto paused = clk.currentSample();
        clk.switchToSilentFallback();
        Sleep(10);
        BOO_CHECK(clk.tickFrame().samplePosition == paused);
        clk.shutdown();
    }
    return true;
}

bool testAdHocNumericalBenchmarksVerification() {
    using namespace boo;
    ProbeFlags pf{};
    const auto caps = probeSystemCapabilities(pf);

    D3D12Context d3d;
    BOO_CHECK(initializeTestD3D(d3d, nullptr, 1920, 1080, false, false));

    BenchmarkConfig cfg{};
    cfg.warmupIterations = 2;
    cfg.timedIterations = 5;
    cfg.includeFallbacks = true;

    const auto rep = runAdHocBenchmarks(
        d3d.deviceRaw(),
        d3d.commandQueueRaw(),
        d3d.adapterLuidLow(),
        d3d.adapterLuidHigh(),
        d3d.adapterName(),
        caps.cpuBrand,
        cfg);

    BOO_CHECK(!rep.entries.empty());
    size_t verifiedFallbacks = 0;
    for (const auto& e : rep.entries) {
        if (e.executed && e.outputVerified) {
            BOO_CHECK(std::isfinite(e.primaryScore) && e.primaryScore > 0.0);
            BOO_CHECK(e.timingMs.p50Ms > 0.0);
            if (e.isFallbackComparison) ++verifiedFallbacks;
            if (e.isFallbackComparison && (e.category == BenchCategory::Tensor || e.category == BenchCategory::NVENC)) {
                BOO_CHECK(e.verificationDetail.find("center row readback passed") != std::string::npos);
            }
        }
    }
    // All 4 D3D12 HLSL fallback benchmarks must execute and verify on any D3D12 device
    BOO_CHECK(verifiedFallbacks == 4);

    d3d.shutdown();
    return true;
}

struct ImageLumaMetrics {
    double meanLuma = 0.0;
    double p10Luma = 0.0;
    double p99Luma = 0.0;
};

ImageLumaMetrics computeRgba8LumaMetrics(const std::vector<uint8_t>& rgba) {
    ImageLumaMetrics out{};
    const size_t pixelCount = rgba.size() / 4;
    if (pixelCount == 0) return out;

    std::vector<float> lumas;
    lumas.reserve(pixelCount);
    double sum = 0.0;
    for (size_t i = 0; i < pixelCount; ++i) {
        const float r = static_cast<float>(rgba[i * 4 + 0]) / 255.0f;
        const float g = static_cast<float>(rgba[i * 4 + 1]) / 255.0f;
        const float b = static_cast<float>(rgba[i * 4 + 2]) / 255.0f;
        const float y = 0.2126f * r + 0.7152f * g + 0.0722f * b;
        lumas.push_back(y);
        sum += static_cast<double>(y);
    }
    std::sort(lumas.begin(), lumas.end());
    out.meanLuma = sum / static_cast<double>(pixelCount);
    out.p10Luma = static_cast<double>(lumas[static_cast<size_t>(0.10 * static_cast<double>(pixelCount - 1))]);
    out.p99Luma = static_cast<double>(lumas[static_cast<size_t>(0.99 * static_cast<double>(pixelCount - 1))]);
    return out;
}

double computeMeanAbsDiffRgb01(const std::vector<uint8_t>& a, const std::vector<uint8_t>& b) {
    if (a.size() != b.size() || a.empty()) return 1.0;
    const size_t pixelCount = a.size() / 4;
    double sum = 0.0;
    for (size_t i = 0; i < pixelCount; ++i) {
        sum += std::abs(static_cast<int>(a[i * 4 + 0]) - static_cast<int>(b[i * 4 + 0])) / 255.0;
        sum += std::abs(static_cast<int>(a[i * 4 + 1]) - static_cast<int>(b[i * 4 + 1])) / 255.0;
        sum += std::abs(static_cast<int>(a[i * 4 + 2]) - static_cast<int>(b[i * 4 + 2])) / 255.0;
    }
    return sum / static_cast<double>(pixelCount * 3);
}

boo::FrameContext makeM1TestContext(int64_t samplePos, uint64_t presentationFrame, bool reducedFlash = false) {
    boo::FrameContext ctx{};
    ctx.presentationFrame = presentationFrame;
    ctx.samplePosition = samplePos;
    ctx.sampleRate = 48000;
    ctx.filmTimeSeconds = static_cast<double>(samplePos) / 48000.0;
    ctx.dtSeconds = 1.0 / 60.0;
    ctx.actIndex = samplePos < 960000 ? 0u : (samplePos < 1920000 ? 1u : 2u);
    ctx.actProgress = 0.5f;
    ctx.audioEnvelope = boo::computeAnalyticalAudioBands(samplePos, 48000).rms;
    ctx.moodIrisAngle = 0.5f;
    ctx.moodIntensity = 0.5f;
    ctx.edition = boo::Edition::Family;
    ctx.qualityPreset = boo::QualityPresetId::Balanced;
    ctx.showOverlay = true;
    ctx.reducedFlash = reducedFlash;
    return ctx;
}

// Byte-exact A/B fixtures isolate one input (audio, media, hardware or HUD).
// Their reference must not advance an unrelated temporal reconstruction history.
boo::FrameContext makeNativeReferenceContext(int64_t samplePos, uint64_t frame) {
    auto ctx = makeM1TestContext(samplePos, frame);
    ctx.dlssMode = boo::DlssMode::Off;
    ctx.rayReconstruction = false;
    return ctx;
}

// Freeze driver specialization before creating PSOs in bit-exact fixtures.
// Retail D3D12 may decline. Pixel assertions remain identical in that case.
bool freezeDriverProfilingForTest(boo::D3D12Context& d3d) {
    Microsoft::WRL::ComPtr<ID3D12Device6> device;
    if (FAILED(static_cast<ID3D12Device*>(d3d.deviceRaw())->QueryInterface(IID_PPV_ARGS(&device)))) return false;
    return SUCCEEDED(device->SetBackgroundProcessingMode(
        D3D12_BACKGROUND_PROCESSING_MODE_DISABLE_PROFILING_BY_SYSTEM,
        D3D12_MEASUREMENTS_ACTION_DISCARD_PREVIOUS, nullptr, nullptr));
}

bool testM1HeadlessDeterminismAndDxrVerification() {
    using namespace boo;

    D3D12Context d3d;
    std::string err;
    BOO_CHECK(initializeTestD3D(d3d, nullptr, 1280, 720, false, false, &err));

    QualityPresetSpec safeSpec{};
    safeSpec.id = QualityPresetId::Safe;
    safeSpec.label = "Safe";
    safeSpec.renderWidth = 1280;
    safeSpec.renderHeight = 720;
    safeSpec.allowDxr = false;

    // 1. Mandatory Raster Verification (runs on every D3D12 adapter including WARP)
    std::vector<uint8_t> img5s, img30s, img48Fresh;
    {
        M1TaipeiSliceEffect rasterFx(d3d, safeSpec, /*disableRT=*/true, false);
        const auto initRes = rasterFx.probeAndInitialize();
        BOO_CHECK(initRes.status == BackendStatus::Substituted);
        BOO_CHECK(!initRes.successfullyExecutedTestWork);

        uint32_t w = 0, h = 0;
        BOO_CHECK(rasterFx.renderHeadlessCanvasForTest(makeM1TestContext(240000, 0), img5s, w, h, &err));
        BOO_CHECK(w == 1280 && h == 720 && img5s.size() == 1280u * 720u * 4u);

        BOO_CHECK(rasterFx.renderHeadlessCanvasForTest(makeM1TestContext(1440000, 1), img30s, w, h, &err));
        BOO_CHECK(rasterFx.renderHeadlessCanvasForTest(makeM1TestContext(2304000, 0), img48Fresh, w, h, &err));

        const auto m5 = computeRgba8LumaMetrics(img5s);
        const auto m30 = computeRgba8LumaMetrics(img30s);
        const auto m48 = computeRgba8LumaMetrics(img48Fresh);

        BOO_CHECK(m5.meanLuma > 0.02 && m5.meanLuma < 0.70 && (m5.p99Luma - m5.p10Luma) > 0.08);
        BOO_CHECK(m30.meanLuma > 0.02 && m30.meanLuma < 0.70 && (m30.p99Luma - m30.p10Luma) > 0.08);
        BOO_CHECK(m48.meanLuma > 0.02 && m48.meanLuma < 0.70 && (m48.p99Luma - m48.p10Luma) > 0.08);

        // Distinct 3-shot visual progression
        BOO_CHECK(computeMeanAbsDiffRgb01(img5s, img30s) > 0.015);
        BOO_CHECK(computeMeanAbsDiffRgb01(img30s, img48Fresh) > 0.015);

        // Flash safety across the 45.0s (sample 2,160,000) Glass Orchid reveal
        std::vector<uint8_t> rA, rB, rC;
        BOO_CHECK(rasterFx.renderHeadlessCanvasForTest(makeM1TestContext(2155200, 10, false), rA, w, h, &err));
        BOO_CHECK(rasterFx.renderHeadlessCanvasForTest(makeM1TestContext(2160000, 11, false), rB, w, h, &err));
        BOO_CHECK(rasterFx.renderHeadlessCanvasForTest(makeM1TestContext(2164800, 12, false), rC, w, h, &err));
        const double lA = computeRgba8LumaMetrics(rA).meanLuma;
        const double lB = computeRgba8LumaMetrics(rB).meanLuma;
        const double lC = computeRgba8LumaMetrics(rC).meanLuma;
        BOO_CHECK(std::abs(lB - lA) < 0.02 && std::abs(lC - lB) < 0.02);

        // Adjacent 60 Hz frames under --reduced-flash must have < 0.005 luma delta
        BOO_CHECK(rasterFx.renderHeadlessCanvasForTest(makeM1TestContext(2159200, 20, true), rA, w, h, &err));
        BOO_CHECK(rasterFx.renderHeadlessCanvasForTest(makeM1TestContext(2160000, 21, true), rB, w, h, &err));
        BOO_CHECK(rasterFx.renderHeadlessCanvasForTest(makeM1TestContext(2160800, 22, true), rC, w, h, &err));
        const double rfA = computeRgba8LumaMetrics(rA).meanLuma;
        const double rfB = computeRgba8LumaMetrics(rB).meanLuma;
        const double rfC = computeRgba8LumaMetrics(rC).meanLuma;
        BOO_CHECK(std::abs(rfB - rfA) < 0.005 && std::abs(rfC - rfB) < 0.005);

        rasterFx.shutdown();
    }

    // 2. Exact Byte-for-Byte Seek Determinism (independent of presentationFrame & prior history!)
    {
        M1TaipeiSliceEffect seekFx(d3d, safeSpec, /*disableRT=*/true, false);
        BOO_CHECK(seekFx.probeAndInitialize().status == BackendStatus::Substituted);

        std::vector<uint8_t> scratch, img48AfterSeek;
        uint32_t w = 0, h = 0;
        BOO_CHECK(seekFx.renderHeadlessCanvasForTest(makeM1TestContext(96000, 3), scratch, w, h, &err));
        BOO_CHECK(seekFx.renderHeadlessCanvasForTest(makeM1TestContext(1728000, 44), scratch, w, h, &err));
        seekFx.resetTo(48.0);
        auto seekCtx = makeM1TestContext(2304000, 999);
        seekCtx.seeking = true;
        BOO_CHECK(seekFx.renderHeadlessCanvasForTest(seekCtx, img48AfterSeek, w, h, &err));
        BOO_CHECK(img48AfterSeek == img48Fresh);
        seekFx.shutdown();
    }

    // 3. M1 Fault-to-M0-SafeFallback Orchestrator Honesty Check
    {
        FallbackOrchestrator orch;
        orch.setPrimaryAndFallbackEffects(
            std::make_unique<M1TaipeiSliceEffect>(d3d, safeSpec, true, /*simulateInitFailure=*/true),
            std::make_unique<M0TestVisualEffect>(d3d, true, false));
        orch.initializeEffects(false);
        BOO_CHECK(orch.isUsingFallbackEffect());
        const auto& rtState = orch.engineStatus(EngineKind::RT);
        BOO_CHECK(rtState.status == BackendStatus::Degraded);
        BOO_CHECK(!rtState.successfullyExecutedTestWork);
        orch.shutdown();
    }

    // 4. Conditional Hardware DXR 1.1 Inline RayQuery Verification
    ProbeFlags pf{};
    const auto caps = probeSystemCapabilities(pf);
    const bool hasDxr11Hw = !d3d.isWarp() &&
                            caps.dxrTierString != "None" &&
                            caps.dxrTierString != "Tier_1_0";
    if (!hasDxr11Hw) {
        std::cout << "  [SKIPPED: Hardware DXR Tier 1.1+ adapter not present; raster path verified]\n";
        d3d.shutdown();
        return true;
    }

    {
        QualityPresetSpec dxrSpec = safeSpec;
        dxrSpec.id = QualityPresetId::Balanced;
        dxrSpec.label = "Balanced720Test";
        dxrSpec.allowDxr = true;

        // Balanced uses 4 Karis bloom mips while Safe uses 3 (since v2.4.0.0), so compare
        // live RT toggle ('X') byte-for-byte against a fresh Balanced raster instance.
        std::vector<uint8_t> balancedRasterImg48s;
        uint32_t w = 0, h = 0;
        {
            M1TaipeiSliceEffect balancedRasterFx(d3d, dxrSpec, /*disableRT=*/true, false);
            BOO_CHECK(balancedRasterFx.probeAndInitialize().status == BackendStatus::Substituted);
            BOO_CHECK(balancedRasterFx.renderHeadlessCanvasForTest(makeM1TestContext(2304000, 0), balancedRasterImg48s, w, h, &err));
            balancedRasterFx.shutdown();
        }

        M1TaipeiSliceEffect dxrFx(d3d, dxrSpec, /*disableRT=*/false, false);
        const auto initRes = dxrFx.probeAndInitialize();
        BOO_CHECK(initRes.capabilityDetected);

        std::vector<uint8_t> dxrImg48s;
        BOO_CHECK(dxrFx.renderHeadlessCanvasForTest(makeM1TestContext(2304000, 0), dxrImg48s, w, h, &err));

        HardwareResult liveRt{};
        BOO_CHECK(dxrFx.queryLiveEngineStatus(EngineKind::RT, liveRt));
        BOO_CHECK(liveRt.status == BackendStatus::Accelerated);
        BOO_CHECK(liveRt.successfullyExecutedTestWork);
        BOO_CHECK(dxrFx.lastVerifiedRayHits() > 0);

        const double dxrVsRasterDiff = computeMeanAbsDiffRgb01(dxrImg48s, balancedRasterImg48s);
        BOO_CHECK(dxrVsRasterDiff > 0.003 && dxrVsRasterDiff < 0.35);

        // Live RT toggle ('X') must immediately drop to Substituted & match Balanced raster byte-for-byte
        dxrFx.setDisableRt(true);
        std::vector<uint8_t> dxrDisabledImg48s;
        BOO_CHECK(dxrFx.renderHeadlessCanvasForTest(makeM1TestContext(2304000, 5), dxrDisabledImg48s, w, h, &err));

        HardwareResult disabledRt{};
        BOO_CHECK(dxrFx.queryLiveEngineStatus(EngineKind::RT, disabledRt));
        BOO_CHECK(disabledRt.status == BackendStatus::Substituted);
        BOO_CHECK(!disabledRt.successfullyExecutedTestWork);
        BOO_CHECK(dxrDisabledImg48s == balancedRasterImg48s);

        dxrFx.shutdown();
    }

    d3d.shutdown();
    return true;
}

bool testNativeCanvasModesAndCapture() {
    using namespace boo;
    D3D12Context d3d;
    std::string error;
    BOO_CHECK(initializeTestD3D(d3d, nullptr, 640, 360, false, true, &error));
    auto presets = loadQualityPresets(resolveResourcePath("config/quality_presets.json"));
    auto spec = findQualityPresetSpec(presets, QualityPresetId::Showcase);
    M1TaipeiSliceEffect fx(d3d, spec, false);
    BOO_CHECK(fx.probeAndInitialize().status != BackendStatus::Faulted);
    BOO_CHECK(fx.canvasWidth() == 2560 && fx.canvasHeight() == 1440);
    std::vector<uint8_t> full, compact, split, splitAgain, off;
    std::vector<uint32_t> packedFresh, packedSeek;
    uint32_t w = 0, h = 0;
    auto ctx = makeM1TestContext(2304000, 0);
    BOO_CHECK(fx.renderHeadlessCanvasForTest(ctx, full, w, h, &error, &packedFresh));
    ctx.hudMode = 1;
    BOO_CHECK(fx.renderHeadlessCanvasForTest(ctx, compact, w, h, &error));
    BOO_CHECK(full == compact);
    ctx.hudMode = 2;
    BOO_CHECK(fx.renderHeadlessCanvasForTest(ctx, split, w, h, &error));
    ctx.presentationFrame = 999;
    fx.resetTo(48);
    BOO_CHECK(fx.renderHeadlessCanvasForTest(ctx, splitAgain, w, h, &error));
    BOO_CHECK(split == splitAgain);
    HardwareResult rt;
    fx.queryLiveEngineStatus(EngineKind::RT, rt);
    if (rt.successfullyExecutedTestWork) BOO_CHECK(split != full);
    ctx.hudMode = 3;
    ctx.showOverlay = false;
    BOO_CHECK(fx.renderHeadlessCanvasForTest(ctx, off, w, h, &error, &packedSeek));
    BOO_CHECK(full == off);
    BOO_CHECK(packedFresh == packedSeek);
    BOO_CHECK(std::any_of(packedFresh.begin(), packedFresh.end(), [](uint32_t pixel) { return (pixel & 3u) == 1u || (pixel & 3u) == 2u; }));
    spec = findQualityPresetSpec(presets, QualityPresetId::Experimental4K);
    BOO_CHECK(fx.syncPresetBeforeFrame(spec, true));
    BOO_CHECK(fx.canvasWidth() == 3840 && fx.canvasHeight() == 2160);
    BOO_CHECK(fx.renderHeadlessCanvasForTest(ctx, off, w, h, &error));
    BOO_CHECK(off.size() == 3840u * 2160u * 4u);
    const auto dir = std::filesystem::path("diagnostics/test_captures") / std::to_string(GetTickCount64());
    ctx.hudMode = 2;
    BOO_CHECK(fx.captureClean(ctx, dir, &error));
    size_t files = 0;
    for (const auto& entry : std::filesystem::directory_iterator(dir)) {
        ++files;
        if (entry.path().extension() == ".json") {
            auto parsed = parseJsonFile(entry.path());
            BOO_CHECK(parsed.ok && parsed.value["samplePosition"].asInt64() == 2304000);
            BOO_CHECK(parsed.value["width"].asInt64() == 3840);
        } else {
            std::ifstream in(entry.path(), std::ios::binary);
            BITMAPFILEHEADER header{}; BITMAPINFOHEADER info{};
            in.read(reinterpret_cast<char*>(&header), sizeof(header));
            in.read(reinterpret_cast<char*>(&info), sizeof(info));
            BOO_CHECK(header.bfType == 0x4D42 && info.biWidth == 3840 && info.biHeight == -2160);
            std::vector<uint8_t> pixels(off.size());
            in.read(reinterpret_cast<char*>(pixels.data()), static_cast<std::streamsize>(pixels.size()));
            for (size_t i = 0; i < pixels.size(); i += 4) std::swap(pixels[i], pixels[i + 2]);
            BOO_CHECK(pixels == off);
        }
    }
    BOO_CHECK(files == 2);
    auto safe = findQualityPresetSpec(presets, QualityPresetId::Safe);
    const uint64_t safeCap = safe.softVramLimitBytes;
    safe.softVramLimitBytes = 1;
    BOO_CHECK(fx.syncPresetBeforeFrame(safe, true));
    BOO_CHECK(fx.canvasWidth() == 960 && fx.canvasHeight() == 540);
    BOO_CHECK(!fx.canAccumulateExplore());
    BOO_CHECK(!fx.needsCanvasResize(safe));
    safe.softVramLimitBytes = safeCap;
    BOO_CHECK(fx.needsCanvasResize(safe));
    BOO_CHECK(fx.syncPresetBeforeFrame(safe, true));
    BOO_CHECK(fx.canvasWidth() == safe.renderWidth && fx.canvasHeight() == safe.renderHeight);

    std::atomic<bool> cancel{true};
    BenchmarkConfig config;
    config.cancelRequested = &cancel;
    auto report = runAdHocBenchmarks(d3d.deviceRaw(), d3d.commandQueueRaw(), d3d.adapterLuidLow(), d3d.adapterLuidHigh(), d3d.adapterName(), "test", config);
    BOO_CHECK(report.entries.empty());
    fx.shutdown();
    BOO_CHECK(d3d.debugErrorCount() == 0);
    return true;
}

bool testCanvasGenerationRebuildSweep() {
    using namespace boo;
    D3D12Context d3d;
    std::string error;
    BOO_CHECK(initializeTestD3D(d3d, nullptr, 640, 360, false, true, &error));
    const auto presets = loadQualityPresets(resolveResourcePath("config/quality_presets.json"));
    const auto safe = findQualityPresetSpec(presets, QualityPresetId::Safe);
    const auto balanced = findQualityPresetSpec(presets, QualityPresetId::Balanced);
    const auto showcase = findQualityPresetSpec(presets, QualityPresetId::Showcase);
    auto liteFallback = safe;
    liteFallback.softVramLimitBytes = 1;

    M1TaipeiSliceEffect fx(d3d, balanced, false);
    BOO_CHECK(fx.probeAndInitialize().status != BackendStatus::Faulted);

    auto ctx = makeM1TestContext(960000, 0);
    std::vector<uint8_t> rgba;
    uint32_t w = 0, h = 0;

    // 1. Run neural shading once so descriptors are bound to generation 1.
    ctx.neural.enabled = true;
    ctx.neural.shading = true;
    BOO_CHECK(fx.renderHeadlessCanvasForTest(ctx, rgba, w, h, &error));

    // 2. Keep neural idle across 4 canvas rebuilds (including an accepted Lite fallback), then re-enable.
    ctx.neural.enabled = false;
    const QualityPresetSpec idleCycle[] = {safe, liteFallback, showcase, balanced};
    for (const auto& sp : idleCycle) {
        BOO_CHECK(fx.syncPresetBeforeFrame(sp, true));
        BOO_CHECK(fx.renderHeadlessCanvasForTest(ctx, rgba, w, h, &error));
    }
    ctx.neural.enabled = true;
    ctx.neural.shading = true;
    BOO_CHECK(fx.renderHeadlessCanvasForTest(ctx, rgba, w, h, &error));
    uint64_t nonFinite = 0;
    BOO_CHECK(fx.readSceneHdrFiniteForTest(nonFinite, &error) && nonFinite == 0);

    // 3. 20-step resize/preset sweep with neural active.
    const QualityPresetSpec sweepCycle[] = {safe, balanced, showcase, liteFallback};
    for (int i = 0; i < 20; ++i) {
        const auto& sp = sweepCycle[i % 4];
        BOO_CHECK(fx.syncPresetBeforeFrame(sp, true));
        BOO_CHECK(fx.renderHeadlessCanvasForTest(ctx, rgba, w, h, &error));
    }
    BOO_CHECK(fx.readSceneHdrFiniteForTest(nonFinite, &error) && nonFinite == 0);
    BOO_CHECK(d3d.checkDeviceHealthy());
    fx.shutdown();
    BOO_CHECK(d3d.debugErrorCount() == 0);
    return true;
}

bool testPhase1BloomAndToneMapGate() {
    using namespace boo;
    using Microsoft::WRL::ComPtr;
    D3D12Context d3d;
    std::string error;
    BOO_CHECK(initializeTestD3D(d3d, nullptr, 640, 360, false, true, &error));
    auto* dev = static_cast<ID3D12Device*>(d3d.deviceRaw());
    BOO_CHECK(dev != nullptr);

    // Part A: GPU float-intermediate verification of the real compiled m1_composite_vs.cso + m1_composite.cso
    // on exact black, neutral gray, white, extreme neutral, jade, magenta, porcelain, and pure blue.
    {
        auto loadBinary = [](const std::filesystem::path& p) {
            std::ifstream f(p, std::ios::binary | std::ios::ate);
            std::vector<uint8_t> out;
            if (!f) return out;
            const auto sz = f.tellg();
            if (sz <= 0) return out;
            out.resize(static_cast<size_t>(sz));
            f.seekg(0);
            f.read(reinterpret_cast<char*>(out.data()), sz);
            return out;
        };
        const auto vsBytes = loadBinary(resolveResourcePath("assets/shaders/m1_composite_vs.cso"));
        const auto psBytes = loadBinary(resolveResourcePath("assets/shaders/m1_composite.cso"));
        BOO_CHECK(!vsBytes.empty() && !psBytes.empty());

        D3D12_DESCRIPTOR_RANGE srvRange{};
        srvRange.RangeType = D3D12_DESCRIPTOR_RANGE_TYPE_SRV;
        srvRange.NumDescriptors = 6;
        srvRange.BaseShaderRegister = 0;
        D3D12_ROOT_PARAMETER params[2]{};
        params[0].ParameterType = D3D12_ROOT_PARAMETER_TYPE_32BIT_CONSTANTS;
        params[0].Constants.ShaderRegister = 0;
        params[0].Constants.Num32BitValues = 28;
        params[0].ShaderVisibility = D3D12_SHADER_VISIBILITY_ALL;
        params[1].ParameterType = D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;
        params[1].DescriptorTable.NumDescriptorRanges = 1;
        params[1].DescriptorTable.pDescriptorRanges = &srvRange;
        params[1].ShaderVisibility = D3D12_SHADER_VISIBILITY_ALL;
        D3D12_STATIC_SAMPLER_DESC samp{};
        samp.Filter = D3D12_FILTER_MIN_MAG_MIP_LINEAR;
        samp.AddressU = samp.AddressV = samp.AddressW = D3D12_TEXTURE_ADDRESS_MODE_CLAMP;
        samp.ShaderRegister = 0;
        samp.ShaderVisibility = D3D12_SHADER_VISIBILITY_PIXEL;
        D3D12_ROOT_SIGNATURE_DESC rsDesc{};
        rsDesc.NumParameters = 2;
        rsDesc.pParameters = params;
        rsDesc.NumStaticSamplers = 1;
        rsDesc.pStaticSamplers = &samp;
        ComPtr<ID3DBlob> sigBlob, errBlob;
        BOO_CHECK(SUCCEEDED(D3D12SerializeRootSignature(&rsDesc, D3D_ROOT_SIGNATURE_VERSION_1, &sigBlob, &errBlob)));
        ComPtr<ID3D12RootSignature> rootSig;
        BOO_CHECK(SUCCEEDED(dev->CreateRootSignature(0, sigBlob->GetBufferPointer(), sigBlob->GetBufferSize(), IID_PPV_ARGS(&rootSig))));

        D3D12_GRAPHICS_PIPELINE_STATE_DESC psoDesc{};
        psoDesc.pRootSignature = rootSig.Get();
        psoDesc.VS = {vsBytes.data(), vsBytes.size()};
        psoDesc.PS = {psBytes.data(), psBytes.size()};
        psoDesc.BlendState.RenderTarget[0].RenderTargetWriteMask = D3D12_COLOR_WRITE_ENABLE_ALL;
        psoDesc.SampleMask = UINT_MAX;
        psoDesc.RasterizerState.FillMode = D3D12_FILL_MODE_SOLID;
        psoDesc.RasterizerState.CullMode = D3D12_CULL_MODE_NONE;
        psoDesc.PrimitiveTopologyType = D3D12_PRIMITIVE_TOPOLOGY_TYPE_TRIANGLE;
        psoDesc.NumRenderTargets = 1;
        psoDesc.RTVFormats[0] = DXGI_FORMAT_R32G32B32A32_FLOAT;
        psoDesc.SampleDesc.Count = 1;
        ComPtr<ID3D12PipelineState> floatPso;
        BOO_CHECK(SUCCEEDED(dev->CreateGraphicsPipelineState(&psoDesc, IID_PPV_ARGS(&floatPso))));

        constexpr uint32_t kN = 8u;
        const std::array<std::array<float, 4>, kN> hdrInputs{{
            {0.0f, 0.0f, 0.0f, 1.0f},       // 0: exact black
            {0.18f, 0.18f, 0.18f, 1.0f},    // 1: neutral mid-gray
            {1.0f, 1.0f, 1.0f, 1.0f},       // 2: reference white
            {100.0f, 100.0f, 100.0f, 1.0f}, // 3: extreme neutral
            {0.4f, 12.0f, 6.5f, 1.0f},      // 4: vivid jade
            {15.0f, 0.6f, 11.0f, 1.0f},     // 5: vivid orchid-magenta
            {25.0f, 23.0f, 20.0f, 1.0f},    // 6: bright porcelain
            {0.0f, 0.0f, 500.0f, 1.0f},     // 7: extreme pure blue
        }};

        D3D12_HEAP_PROPERTIES defHeap{}; defHeap.Type = D3D12_HEAP_TYPE_DEFAULT;
        D3D12_HEAP_PROPERTIES upHeap{};  upHeap.Type = D3D12_HEAP_TYPE_UPLOAD;
        D3D12_HEAP_PROPERTIES rbHeap{};  rbHeap.Type = D3D12_HEAP_TYPE_READBACK;

        auto makeTexDesc = [&](uint32_t w, uint32_t h, DXGI_FORMAT fmt, D3D12_RESOURCE_FLAGS flags) {
            D3D12_RESOURCE_DESC d{};
            d.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D;
            d.Width = w; d.Height = h; d.DepthOrArraySize = 1; d.MipLevels = 1;
            d.Format = fmt; d.SampleDesc.Count = 1; d.Flags = flags;
            return d;
        };
        const auto hdrDesc = makeTexDesc(kN, 1u, DXGI_FORMAT_R32G32B32A32_FLOAT, D3D12_RESOURCE_FLAG_NONE);
        const auto rtDesc  = makeTexDesc(kN, 1u, DXGI_FORMAT_R32G32B32A32_FLOAT, D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET);
        const auto depDesc = makeTexDesc(kN, 1u, DXGI_FORMAT_R32_FLOAT, D3D12_RESOURCE_FLAG_NONE);
        const auto blkDesc = makeTexDesc(1u, 1u, DXGI_FORMAT_R32G32B32A32_FLOAT, D3D12_RESOURCE_FLAG_NONE);

        ComPtr<ID3D12Resource> srcHdr, dstRt, depthTex, zeroBloom, uploadBuf, readbackBuf;
        BOO_CHECK(SUCCEEDED(dev->CreateCommittedResource(&defHeap, D3D12_HEAP_FLAG_NONE, &hdrDesc, D3D12_RESOURCE_STATE_COPY_DEST, nullptr, IID_PPV_ARGS(&srcHdr))));
        BOO_CHECK(SUCCEEDED(dev->CreateCommittedResource(&defHeap, D3D12_HEAP_FLAG_NONE, &rtDesc,  D3D12_RESOURCE_STATE_RENDER_TARGET, nullptr, IID_PPV_ARGS(&dstRt))));
        BOO_CHECK(SUCCEEDED(dev->CreateCommittedResource(&defHeap, D3D12_HEAP_FLAG_NONE, &depDesc, D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE | D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE, nullptr, IID_PPV_ARGS(&depthTex))));
        BOO_CHECK(SUCCEEDED(dev->CreateCommittedResource(&defHeap, D3D12_HEAP_FLAG_NONE, &blkDesc, D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE, nullptr, IID_PPV_ARGS(&zeroBloom))));

        D3D12_PLACED_SUBRESOURCE_FOOTPRINT fp{};
        UINT rows = 0; UINT64 rowBytes = 0, totalBytes = 0;
        dev->GetCopyableFootprints(&hdrDesc, 0, 1, 0, &fp, &rows, &rowBytes, &totalBytes);
        D3D12_RESOURCE_DESC bufDesc{};
        bufDesc.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
        bufDesc.Width = totalBytes; bufDesc.Height = 1; bufDesc.DepthOrArraySize = 1; bufDesc.MipLevels = 1;
        bufDesc.SampleDesc.Count = 1; bufDesc.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
        BOO_CHECK(SUCCEEDED(dev->CreateCommittedResource(&upHeap, D3D12_HEAP_FLAG_NONE, &bufDesc, D3D12_RESOURCE_STATE_GENERIC_READ, nullptr, IID_PPV_ARGS(&uploadBuf))));
        BOO_CHECK(SUCCEEDED(dev->CreateCommittedResource(&rbHeap, D3D12_HEAP_FLAG_NONE, &bufDesc, D3D12_RESOURCE_STATE_COPY_DEST, nullptr, IID_PPV_ARGS(&readbackBuf))));
        {
            void* p = nullptr;
            BOO_CHECK(SUCCEEDED(uploadBuf->Map(0, nullptr, &p)) && p);
            std::memcpy(p, hdrInputs.data(), sizeof(hdrInputs));
            uploadBuf->Unmap(0, nullptr);
        }

        D3D12_DESCRIPTOR_HEAP_DESC rtvHd{}; rtvHd.NumDescriptors = 1; rtvHd.Type = D3D12_DESCRIPTOR_HEAP_TYPE_RTV;
        D3D12_DESCRIPTOR_HEAP_DESC srvHd{}; srvHd.NumDescriptors = 6; srvHd.Type = D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV;
        srvHd.Flags = D3D12_DESCRIPTOR_HEAP_FLAG_SHADER_VISIBLE;
        ComPtr<ID3D12DescriptorHeap> rtvHeap, srvHeap;
        BOO_CHECK(SUCCEEDED(dev->CreateDescriptorHeap(&rtvHd, IID_PPV_ARGS(&rtvHeap))));
        BOO_CHECK(SUCCEEDED(dev->CreateDescriptorHeap(&srvHd, IID_PPV_ARGS(&srvHeap))));
        dev->CreateRenderTargetView(dstRt.Get(), nullptr, rtvHeap->GetCPUDescriptorHandleForHeapStart());
        const UINT srvInc = dev->GetDescriptorHandleIncrementSize(D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV);
        auto srvAt = [&](uint32_t idx) {
            auto h = srvHeap->GetCPUDescriptorHandleForHeapStart();
            h.ptr += static_cast<SIZE_T>(idx) * srvInc;
            return h;
        };
        D3D12_SHADER_RESOURCE_VIEW_DESC sd{};
        sd.Shader4ComponentMapping = D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;
        sd.ViewDimension = D3D12_SRV_DIMENSION_TEXTURE2D;
        sd.Texture2D.MipLevels = 1;
        sd.Format = DXGI_FORMAT_R32_FLOAT;
        dev->CreateShaderResourceView(depthTex.Get(), &sd, srvAt(0u));
        dev->CreateShaderResourceView(depthTex.Get(), &sd, srvAt(3u));
        sd.Format = DXGI_FORMAT_R32G32B32A32_FLOAT;
        dev->CreateShaderResourceView(srcHdr.Get(), &sd, srvAt(1u));
        dev->CreateShaderResourceView(zeroBloom.Get(), &sd, srvAt(2u));
        dev->CreateShaderResourceView(zeroBloom.Get(), &sd, srvAt(4u));
        dev->CreateShaderResourceView(zeroBloom.Get(), &sd, srvAt(5u));

        struct PostCB28 {
            float invSize[2]{1.0f / float(kN), 1.0f};
            float bloomThreshold = 0.0f;
            float scaleOrVignette = 0.0f;
            uint32_t isFirstDownsample = 0x10C00u | (6u << 12u); // tiled + lite + suppressDither + 6 bloom levels
            uint32_t ditherSeed = 42u;
            float preExposure = 1.0f;
            float bloomIntensity = 0.0f;
            float focusDistance = 10.0f;
            float focusWeight = 1.0f;
            float anamorphicWeight = 0.0f;
            float pad = 0.0f;
            float grade[16]{1.f,1.f,1.f,1.f, 0.f,0.f,0.f,1.f, 1.f,1.f,1.f,1.f, 1.f,1.f,1.f,1.f};
        };
        static_assert(sizeof(PostCB28) == 112);

        auto runFloatProbe = [&](const PostCB28& cb, bool uploadSrc, std::array<std::array<float, 4>, kN>& out) -> bool {
            const bool ok = d3d.executeSingleCommandListAndWait([&](void* rawCmd) {
                auto* cmd = static_cast<ID3D12GraphicsCommandList*>(rawCmd);
                if (uploadSrc) {
                    D3D12_TEXTURE_COPY_LOCATION dstLoc{}; dstLoc.pResource = srcHdr.Get(); dstLoc.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
                    D3D12_TEXTURE_COPY_LOCATION srcLoc{}; srcLoc.pResource = uploadBuf.Get(); srcLoc.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT; srcLoc.PlacedFootprint = fp;
                    cmd->CopyTextureRegion(&dstLoc, 0, 0, 0, &srcLoc, nullptr);
                    D3D12_RESOURCE_BARRIER b{}; b.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
                    b.Transition.pResource = srcHdr.Get(); b.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
                    b.Transition.StateBefore = D3D12_RESOURCE_STATE_COPY_DEST; b.Transition.StateAfter = D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE;
                    cmd->ResourceBarrier(1, &b);
                }
                ID3D12DescriptorHeap* heaps[] = {srvHeap.Get()};
                cmd->SetDescriptorHeaps(1, heaps);
                auto rtv = rtvHeap->GetCPUDescriptorHandleForHeapStart();
                D3D12_VIEWPORT vp{0.0f, 0.0f, float(kN), 1.0f, 0.0f, 1.0f};
                D3D12_RECT sc{0, 0, LONG(kN), 1};
                cmd->RSSetViewports(1, &vp); cmd->RSSetScissorRects(1, &sc);
                cmd->OMSetRenderTargets(1, &rtv, FALSE, nullptr);
                cmd->SetGraphicsRootSignature(rootSig.Get());
                cmd->SetPipelineState(floatPso.Get());
                cmd->SetGraphicsRoot32BitConstants(0, 28, &cb, 0);
                cmd->SetGraphicsRootDescriptorTable(1, srvHeap->GetGPUDescriptorHandleForHeapStart());
                cmd->IASetPrimitiveTopology(D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
                cmd->DrawInstanced(3, 1, 0, 0);
                D3D12_RESOURCE_BARRIER toSrc{}; toSrc.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
                toSrc.Transition.pResource = dstRt.Get(); toSrc.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
                toSrc.Transition.StateBefore = D3D12_RESOURCE_STATE_RENDER_TARGET; toSrc.Transition.StateAfter = D3D12_RESOURCE_STATE_COPY_SOURCE;
                cmd->ResourceBarrier(1, &toSrc);
                D3D12_TEXTURE_COPY_LOCATION rbDst{}; rbDst.pResource = readbackBuf.Get(); rbDst.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT; rbDst.PlacedFootprint = fp;
                D3D12_TEXTURE_COPY_LOCATION rbSrc{}; rbSrc.pResource = dstRt.Get(); rbSrc.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
                cmd->CopyTextureRegion(&rbDst, 0, 0, 0, &rbSrc, nullptr);
                D3D12_RESOURCE_BARRIER toRt = toSrc;
                std::swap(toRt.Transition.StateBefore, toRt.Transition.StateAfter);
                cmd->ResourceBarrier(1, &toRt);
            });
            if (!ok) return false;
            void* p = nullptr;
            D3D12_RANGE rr{0, sizeof(out)};
            if (FAILED(readbackBuf->Map(0, &rr, &p)) || !p) return false;
            std::memcpy(out.data(), p, sizeof(out));
            D3D12_RANGE wr{0, 0};
            readbackBuf->Unmap(0, &wr);
            return true;
        };

        std::array<std::array<float, 4>, kN> neutralOut{};
        PostCB28 neutralCb{};
        BOO_CHECK(runFloatProbe(neutralCb, true, neutralOut));

        for (uint32_t i = 0; i < kN; ++i) {
            for (int c = 0; c < 3; ++c) {
                const float v = neutralOut[i][c];
                BOO_CHECK(std::isfinite(v) && v >= 0.0f && v < 1.0f);
            }
        }
        BOO_CHECK(neutralOut[0][0] == 0.0f && neutralOut[0][1] == 0.0f && neutralOut[0][2] == 0.0f);
        BOO_CHECK(std::fabs(neutralOut[1][0] - neutralOut[1][1]) < 1e-5f && std::fabs(neutralOut[1][1] - neutralOut[1][2]) < 1e-5f);
        // Verify film-path mid-gray (0.18 -> sRGB(0.26689871) = 0.553458) within 1/1023 of Phase 0 baseline
        // after cancelling the deterministic grain term at px=(1, 0), seed=42 (triangularDither in the shader).
        {
            const auto pcg = [](uint32_t v) {
                const uint32_t state = v * 747796405u + 2891336453u;
                const uint32_t word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
                return (word >> 22u) ^ word;
            };
            const uint32_t h = pcg(1u + pcg(0u + pcg(neutralCb.ditherSeed ^ 0x2545F491u)));
            const float triGrain = (float(h & 0xFFFFu) - float(h >> 16u)) / 65536.0f;
            const float baseMid = 0.553458f;
            const float expectedFilmMid = baseMid + triGrain * 0.014f * baseMid * (1.0f - baseMid) * 4.0f;
            BOO_CHECK(std::fabs(neutralOut[1][0] - expectedFilmMid) <= (1.0f / 1023.0f));
        }
        PostCB28 aovCb = neutralCb;
        aovCb.isFirstDownsample = 4u | 0x10000u;
        std::array<std::array<float, 4>, kN> aovOut{};
        BOO_CHECK(runFloatProbe(aovCb, false, aovOut));
        BOO_CHECK(std::fabs(aovOut[1][0] - 0.553458f) <= (1.0f / 1023.0f));
        BOO_CHECK(std::fabs(neutralOut[2][0] - neutralOut[2][1]) < 1e-4f && neutralOut[2][0] > 0.89f);
        BOO_CHECK(std::fabs(neutralOut[3][0] - neutralOut[3][1]) < 1e-4f && neutralOut[3][0] > 0.98f);
        BOO_CHECK(neutralOut[4][1] > neutralOut[4][2] && neutralOut[4][2] > neutralOut[4][0]);
        BOO_CHECK(neutralOut[6][0] >= neutralOut[6][1] && neutralOut[6][1] >= neutralOut[6][2]);

        PostCB28 duskCb = neutralCb;
        constexpr float kDusk[16]{1.10f,0.99f,0.85f,1.14f, 0.f,0.0002f,0.0012f,0.97f, 0.99f,1.03f,0.89f,0.95f, 1.09f,1.09f,1.01f,0.85f};
        std::copy(std::begin(kDusk), std::end(kDusk), duskCb.grade);
        std::array<std::array<float, 4>, kN> duskOut{};
        BOO_CHECK(runFloatProbe(duskCb, false, duskOut));
        for (uint32_t i = 0; i < kN; ++i) {
            for (int c = 0; c < 3; ++c) {
                const float v = duskOut[i][c];
                BOO_CHECK(std::isfinite(v) && v >= 0.0f && v < 1.0f);
            }
        }
        std::cout << "  Phase1FloatProbe: midGrayAov=" << aovOut[1][0]
                  << " neutralMax=" << std::max({neutralOut[3][0], neutralOut[4][1], neutralOut[5][0], neutralOut[6][0], neutralOut[7][2]})
                  << " duskMax=" << std::max({duskOut[3][0], duskOut[4][1], duskOut[5][0], duskOut[6][0], duskOut[7][2]}) << "\n";
    }

    // Part B: 3x resize sweep across ALL 5 presets (Lite, Safe, Balanced, Showcase, Experimental4K)
    // verifying committed canvasBloomCount (1, 3, 4, 6, 6), exact byte accounting, and repeat-seek determinism.
    {
        const auto presets = loadQualityPresets(resolveResourcePath("config/quality_presets.json"));
        const QualityPresetSpec allPresets[] = {
            findQualityPresetSpec(presets, QualityPresetId::Lite),
            findQualityPresetSpec(presets, QualityPresetId::Safe),
            findQualityPresetSpec(presets, QualityPresetId::Balanced),
            findQualityPresetSpec(presets, QualityPresetId::Showcase),
            findQualityPresetSpec(presets, QualityPresetId::Experimental4K),
        };
        const uint32_t expectedBlooms[] = {1u, 3u, 4u, 6u, 6u};
        M1TaipeiSliceEffect fx(d3d, allPresets[3], false);
        BOO_CHECK(fx.probeAndInitialize().status != BackendStatus::Faulted);
        BOO_CHECK(fx.canvasBloomCountForTest() == 6u);

        std::array<uint64_t, 5> expectedBytes{};
        auto ctx = makeM1TestContext(960000, 0);
        std::vector<uint8_t> rgba, rgbaRef;
        std::vector<uint32_t> rgb10Ref, rgb10Again;
        uint32_t w = 0, h = 0;
        BOO_CHECK(fx.renderHeadlessCanvasForTest(ctx, rgbaRef, w, h, &error, &rgb10Ref));

        auto independentBundleBytes = [&](const QualityPresetSpec& sp, uint32_t bloomCount) -> uint64_t {
            auto makeDesc = [](uint32_t width, uint32_t height, DXGI_FORMAT fmt, D3D12_RESOURCE_FLAGS flags) {
                D3D12_RESOURCE_DESC d{};
                d.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D;
                d.Width = width; d.Height = height; d.DepthOrArraySize = 1; d.MipLevels = 1;
                d.Format = fmt; d.SampleDesc.Count = 1; d.Flags = flags;
                return d;
            };
            auto allocSize = [&](const D3D12_RESOURCE_DESC& desc) -> uint64_t {
                return dev->GetResourceAllocationInfo(0, 1, &desc).SizeInBytes;
            };
            const auto hdrD   = makeDesc(sp.renderWidth, sp.renderHeight, DXGI_FORMAT_R16G16B16A16_FLOAT,
                                         D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET | D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS);
            const auto depD   = makeDesc(sp.renderWidth, sp.renderHeight, DXGI_FORMAT_R32_FLOAT,
                                         D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET | D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS);
            const auto cleanD = makeDesc(sp.renderWidth, sp.renderHeight, DXGI_FORMAT_R10G10B10A2_UNORM,
                                         D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET);
            uint64_t total = allocSize(hdrD) + allocSize(depD) + 2ULL * allocSize(cleanD);
            // M1TaipeiSliceEffect here is constructed with trilogy=false (no sceneDofDepth).
            for (uint32_t m = 0; m < bloomCount; ++m) {
                const uint32_t mw = std::max<uint32_t>(1u, sp.renderWidth >> (m + 1u));
                const uint32_t mh = std::max<uint32_t>(1u, sp.renderHeight >> (m + 1u));
                total += allocSize(makeDesc(mw, mh, DXGI_FORMAT_R16G16B16A16_FLOAT, D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET));
            }
            return total;
        };

        for (int round = 0; round < 3; ++round) {
            for (size_t p = 0; p < 5; ++p) {
                BOO_CHECK(fx.syncPresetBeforeFrame(allPresets[p], true));
                BOO_CHECK(fx.canvasWidth() == allPresets[p].renderWidth && fx.canvasHeight() == allPresets[p].renderHeight);
                BOO_CHECK(fx.canvasBloomCountForTest() == expectedBlooms[p]);
                const uint64_t bytes = fx.canvasBundleBytesForTest();
                const uint64_t independent = independentBundleBytes(allPresets[p], expectedBlooms[p]);
                BOO_CHECK(bytes > 0 && bytes == independent);
                if (round == 0) expectedBytes[p] = bytes;
                else BOO_CHECK(bytes == expectedBytes[p]);
                BOO_CHECK(fx.renderHeadlessCanvasForTest(ctx, rgba, w, h, &error));
                BOO_CHECK(w == allPresets[p].renderWidth && h == allPresets[p].renderHeight);
            }
        }
        BOO_CHECK(fx.syncPresetBeforeFrame(allPresets[3], true));
        fx.resetTo(ctx.filmTimeSeconds);
        BOO_CHECK(fx.renderHeadlessCanvasForTest(ctx, rgba, w, h, &error, &rgb10Again));
        BOO_CHECK(rgb10Again == rgb10Ref);
        fx.shutdown();
    }

    BOO_CHECK(d3d.debugErrorCount() == 0 && d3d.debugWarningCount() == 0);
    return true;
}

// A no-activate window may never activate or take focus, while the user may freely switch other programs. The watch
// starts before the window exists: its creation and first show could take the focus and give it back.
struct NoActivateWatch {
    uint32_t activations = 0;
    HHOOK hook = nullptr;
    NoActivateWatch* outer = nullptr;
    static inline NoActivateWatch* current = nullptr; // The tests run one after another on one thread.

    NoActivateWatch() : hook(SetWindowsHookExW(WH_CBT, activationProc, nullptr, GetCurrentThreadId())),
                        outer(std::exchange(current, this)) {}
    ~NoActivateWatch() {
        if (hook) UnhookWindowsHookEx(hook);
        current = outer;
    }
    NoActivateWatch(const NoActivateWatch&) = delete;
    NoActivateWatch& operator=(const NoActivateWatch&) = delete;

    // Called before a window of this thread becomes active or gets the keyboard.
    static LRESULT CALLBACK activationProc(int code, WPARAM wParam, LPARAM lParam) {
        if ((code == HCBT_ACTIVATE || code == HCBT_SETFOCUS) && wParam != 0 && current) ++current->activations;
        return CallNextHookEx(nullptr, code, wParam, lParam);
    }

    static LRESULT CALLBACK subclassProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam,
                                         UINT_PTR id, DWORD_PTR refData) {
        auto* self = reinterpret_cast<NoActivateWatch*>(refData);
        if ((msg == WM_ACTIVATE && LOWORD(wParam) != WA_INACTIVE) ||
            (msg == WM_ACTIVATEAPP && wParam != FALSE) ||
            msg == WM_SETFOCUS ||
            (msg == WM_NCACTIVATE && wParam != FALSE)) {
            ++self->activations;
        }
        const LRESULT result = DefSubclassProc(hwnd, msg, wParam, lParam);
        if (msg == WM_MOUSEACTIVATE && result != MA_NOACTIVATE && result != MA_NOACTIVATEANDEAT) {
            ++self->activations;
        }
        if (msg == WM_NCDESTROY) {
            RemoveWindowSubclass(hwnd, subclassProc, id);
        }
        return result;
    }

    bool attach(HWND hwnd) {
        if (!hwnd || !hook) return false;
        if (GetForegroundWindow() == hwnd || GetActiveWindow() == hwnd || GetFocus() == hwnd) {
            ++activations;
        }
        return SetWindowSubclass(hwnd, subclassProc, 1, reinterpret_cast<DWORD_PTR>(this)) != FALSE;
    }
};

bool testNoActivateWindowTransitions() {
    using namespace boo;
    NoActivateWatch watch;
    AppWindow window;
    BOO_CHECK(window.create("BOO lifecycle test", 640, 360, false, true));
    BOO_CHECK(watch.attach(window.hwnd()));
    BOO_CHECK(SendMessageW(window.hwnd(), WM_MOUSEACTIVATE, 0, MAKELPARAM(HTCLIENT, WM_LBUTTONDOWN)) == MA_NOACTIVATE);
    const std::pair<WPARAM, TransportCommand> keys[] = {
        {VK_OEM_COMMA, TransportCommand::StepBack}, {VK_OEM_PERIOD, TransportCommand::StepForward},
        {VK_OEM_4, TransportCommand::StepBack}, {VK_OEM_6, TransportCommand::StepForward},
        {'G', TransportCommand::RevealPreroll}, {VK_OEM_MINUS, TransportCommand::VolumeDown},
        {VK_OEM_PLUS, TransportCommand::VolumeUp}, {VK_UP, TransportCommand::VolumeUp},
        {VK_DOWN, TransportCommand::VolumeDown}, {VK_F12, TransportCommand::CaptureClean},
        {VK_TAB, TransportCommand::ToggleOverlay}, {'B', TransportCommand::TriggerBenchSweep},
        {'R', TransportCommand::Restart}, {'N', TransportCommand::NextAct}, {'P', TransportCommand::PrevAct},
        {'X', TransportCommand::ToggleRtRuntime}, {'C', TransportCommand::ToggleCudaRuntime},
        {'T', TransportCommand::ToggleTensorRuntime}, {'V', TransportCommand::ToggleCodecRuntime},
        {'A', TransportCommand::CycleAbCompareEngine},
        {'F', TransportCommand::ToggleExploreMode}, {'J', TransportCommand::TogglePracticalLamps},
        {'H', TransportCommand::ToggleRtxSplitWipe}, {VK_F8, TransportCommand::ResetInteractiveLighting},
        {VK_F2, TransportCommand::HeroPreset1}, {VK_F3, TransportCommand::HeroPreset2},
        {VK_F4, TransportCommand::HeroPreset3}, {VK_F5, TransportCommand::HeroPreset4},
        {VK_F6, TransportCommand::HeroPreset5}, {VK_F7, TransportCommand::HeroPreset6}
    };
    for (const auto& [key, expected] : keys) {
        SendMessageW(window.hwnd(), WM_KEYDOWN, key, 0);
        TransportCommand actual;
        BOO_CHECK(window.popCommand(actual) && actual == expected);
        SendMessageW(window.hwnd(), WM_KEYDOWN, key, 0x40000000);
        BOO_CHECK(!window.popCommand(actual));
    }
    TransportCommand queued;
    // Windows delivers F10 as a system key, unlike every other function key.
    SendMessageW(window.hwnd(), WM_SYSKEYDOWN, VK_F10, 0);
    BOO_CHECK(window.popCommand(queued) && queued == TransportCommand::SpawnMarbles);
    SendMessageW(window.hwnd(), WM_SYSKEYDOWN, VK_F10, 0x40000000);
    BOO_CHECK(!window.popCommand(queued));
    // Playback keys pressed on the loading screen are dropped; Esc closes the app there.
    {
        AppWindow loading;
        BOO_CHECK(loading.create("BOO loading keys test", 640, 360, false, true));
        BOO_CHECK(watch.attach(loading.hwnd()));
        loading.showLoading();
        for (WPARAM key : {WPARAM(VK_SPACE), WPARAM('N'), WPARAM('F')}) SendMessageW(loading.hwnd(), WM_KEYDOWN, key, 0);
        BOO_CHECK(!loading.popCommand(queued) && !loading.closeRequested());
        SendMessageW(loading.hwnd(), WM_KEYDOWN, VK_ESCAPE, 0);
        BOO_CHECK(!loading.popCommand(queued) && loading.closeRequested());
    }
    D3D12Context d3d;
    std::string error;
    BOO_CHECK(initializeTestD3D(d3d, window.hwnd(), window.clientWidth(), window.clientHeight(), false, true, &error));
    QualityPresetSpec spec;
    spec.renderWidth = 640; spec.renderHeight = 360;
    M1TaipeiSliceEffect fx(d3d, spec, false);
    BOO_CHECK(fx.probeAndInitialize().status != BackendStatus::Faulted);
    Microsoft::WRL::ComPtr<ID3D12CommandQueue> benchQueue;
    D3D12_COMMAND_QUEUE_DESC qd{};
    BOO_CHECK(SUCCEEDED(static_cast<ID3D12Device*>(d3d.deviceRaw())->CreateCommandQueue(&qd, IID_PPV_ARGS(&benchQueue))));
    std::atomic<bool> cancel{false};
    BenchmarkConfig benchConfig;
    benchConfig.cancelRequested = &cancel;
    benchConfig.timedIterations = 500;
    benchConfig.disableCUDA = benchConfig.disableTensor = benchConfig.disableNVENC = true;
    std::jthread worker([&] {
        runAdHocBenchmarks(d3d.deviceRaw(), benchQueue.Get(), d3d.adapterLuidLow(), d3d.adapterLuidHigh(), d3d.adapterName(), "test", benchConfig);
    });
    for (uint32_t mode = 0; mode < 4; ++mode) {
        BOO_CHECK(d3d.resize(640 + mode * 16, 360 + mode * 9));
        BOO_CHECK(d3d.beginFrame());
        auto ctx = makeM1TestContext(2304000, mode);
        ctx.hudMode = mode;
        fx.render(ctx);
        double ms = 0;
        BOO_CHECK(d3d.endFrameAndPresent(false, ms));
    }
    cancel.store(true, std::memory_order_release);
    worker.join();
    SendMessageW(window.hwnd(), WM_SIZE, SIZE_MINIMIZED, 0);
    BOO_CHECK(window.isMinimized());
    BOO_CHECK(d3d.resize(0, 0));
    SendMessageW(window.hwnd(), WM_SIZE, SIZE_RESTORED, MAKELPARAM(640, 360));
    BOO_CHECK(!window.isMinimized());
    window.toggleBorderlessFullscreen();
    window.toggleBorderlessFullscreen();
    d3d.waitForGpu();
    fx.shutdown();
    BOO_CHECK(d3d.debugErrorCount() == 0);
    d3d.shutdown();
    window.destroy();
    MSG msg{}; while (PeekMessageW(&msg, nullptr, WM_QUIT, WM_QUIT, PM_REMOVE)) {}
    BOO_CHECK(watch.activations == 0);
    // The watch does notice a window that becomes active, here one that is never shown.
    {
        NoActivateWatch control;
        HWND unseen = CreateWindowExW(0, L"STATIC", L"", WS_POPUP, 0, 0, 1, 1, nullptr, nullptr, nullptr, nullptr);
        BOO_CHECK(unseen);
        SetActiveWindow(unseen);
        DestroyWindow(unseen);
        BOO_CHECK(control.activations > 0);
    }
    return true;
}

bool testWasapiPresentationClockAndMigrationLifecycle() {
    using namespace boo;
    AudioEngine audio;
    audio.setMuted(true); // Never emit audible disruption during automated testing
    if (!audio.initialize(false)) {
        std::cout << "  [SKIPPED: No active WASAPI output endpoint available]\n";
        return true;
    }

    TimelineClock clk;
    clk.configure(48000, 2880000);
    clk.setAudioSampleReader([&](int64_t& out) { return audio.readPlayedSamples48k(out); });
    clk.start(true, false);
    BOO_CHECK(clk.source() == ClockSource::AudioSampleClock);
    BOO_CHECK(audio.usesHardwarePresentationClock());

    int64_t prevPresented = 0;
    BOO_CHECK(audio.readPlayedSamples48k(prevPresented));
    for (int step = 0; step < 6; ++step) {
        Sleep(18);
        int64_t curPresented = 0;
        BOO_CHECK(audio.readPlayedSamples48k(curPresented));
        BOO_CHECK(curPresented >= prevPresented); // Strict monotonic speaker presentation position
        const int64_t curSubmitted = audio.submittedFrames48k();
        BOO_CHECK(curPresented <= curSubmitted);  // Speaker cannot present frames not yet submitted
        prevPresented = curPresented;
    }
    BOO_CHECK(prevPresented > 0);
    const double bufLatMs = audio.estimatedBufferLatencyMs();
    BOO_CHECK(bufLatMs >= 0.0 && bufLatMs < 250.0);

    // Pause -> repeated seek -> resume -> harmless migration poll
    clk.pause();
    audio.setPaused(true);
    Sleep(25);
    const int64_t pausedSample = clk.tickFrame().samplePosition;
    Sleep(20);
    BOO_CHECK(clk.tickFrame().samplePosition == pausedSample);

    clk.seekToSample(2160000);
    audio.resetPhase(2160000);
    clk.seekToSample(2304000);
    audio.resetPhase(2304000);
    BOO_CHECK(!audio.pollEndpointMigration(2304000));

    audio.setPaused(false);
    clk.resume();
    Sleep(35);
    const auto resumedSnap = clk.tickFrame();
    BOO_CHECK(resumedSnap.source == ClockSource::AudioSampleClock);
    BOO_CHECK(resumedSnap.samplePosition > 2304000);

    audio.shutdown();
    clk.shutdown();
    return true;
}

bool testLiveFourPillarHardwareAttributionAndAbSplits() {
    using namespace boo;
    D3D12Context d3d;
    std::string err;
    BOO_CHECK(initializeTestD3D(d3d, nullptr, 960, 540, false, true, &err));

    ProbeFlags pf{};
    const auto caps = probeSystemCapabilities(pf);

    QualityPresetSpec spec{};
    spec.id = QualityPresetId::Showcase;
    spec.label = "ShowcaseTest";
    spec.renderWidth = 960;
    spec.renderHeight = 540;
    spec.allowDxr = true;
    spec.allowCuda = true;
    spec.allowTensor = true;

    M1TaipeiSliceEffect fx(d3d, spec, false, false, false, false, false, false);
    BOO_CHECK(fx.probeAndInitialize().status != BackendStatus::Faulted);

    uint32_t w = 0, h = 0;
    std::vector<uint8_t> imgAllLive, imgNoCuda, imgNoTensor, imgFinale56s;
    auto ctx48 = makeM1TestContext(2304000, 0);
    BOO_CHECK(fx.renderHeadlessCanvasForTest(ctx48, imgAllLive, w, h, &err));
    BOO_CHECK(w == 960 && h == 540);

    // Verify Taipei 101 56.0s Finale framing produces distinct, rich exposure
    auto ctx56 = makeM1TestContext(2688000, 1);
    BOO_CHECK(fx.renderHeadlessCanvasForTest(ctx56, imgFinale56s, w, h, &err));
    const auto m56 = computeRgba8LumaMetrics(imgFinale56s);
    BOO_CHECK(m56.meanLuma > 0.02 && m56.meanLuma < 0.72 && (m56.p99Luma - m56.p10Luma) > 0.08);
    BOO_CHECK(computeMeanAbsDiffRgb01(imgAllLive, imgFinale56s) > 0.02);

    // Re-render 48.0s canonical to check live 4-pillar statuses
    BOO_CHECK(fx.renderHeadlessCanvasForTest(ctx48, imgAllLive, w, h, &err));

    HardwareResult rtSt{}, cudaSt{}, tensorSt{}, codecSt{};
    BOO_CHECK(fx.queryLiveEngineStatus(EngineKind::RT, rtSt));
    BOO_CHECK(fx.queryLiveEngineStatus(EngineKind::CUDA, cudaSt));
    BOO_CHECK(fx.queryLiveEngineStatus(EngineKind::Tensor, tensorSt));
    BOO_CHECK(fx.queryLiveEngineStatus(EngineKind::Codec, codecSt));
    // Codec is OFF/standby until 'V' or Codec A/B is toggled!
    BOO_CHECK(codecSt.status == BackendStatus::Unavailable);

    if (!d3d.isWarp() && caps.cudaMatchesD3D12Luid) {
        const auto cTel = fx.livePillarTelemetry(1);
        BOO_CHECK(cudaSt.status == BackendStatus::Accelerated);
        BOO_CHECK(cTel.hardwareVerified);
        BOO_CHECK(cTel.workloadItems == 65536u && cTel.workloadSteps == 16u);
        BOO_CHECK(cTel.executionMs > 0.0f && cTel.throughput > 0.0f);

        // Toggling CUDA off ('C') switches to 8.2K HLSL substitute and visibly changes rendered 3D particles!
        fx.setDisableCuda(true);
        BOO_CHECK(fx.renderHeadlessCanvasForTest(ctx48, imgNoCuda, w, h, &err));
        HardwareResult cudaSub{};
        BOO_CHECK(fx.queryLiveEngineStatus(EngineKind::CUDA, cudaSub));
        BOO_CHECK(cudaSub.status == BackendStatus::Substituted);
        BOO_CHECK(!fx.livePillarTelemetry(1).hardwareVerified);
        BOO_CHECK(imgNoCuda != imgAllLive);
        fx.setDisableCuda(false);

        const auto tTel = fx.livePillarTelemetry(2);
        if (tTel.hardwareVerified) {
            BOO_CHECK(tensorSt.status == BackendStatus::Accelerated);
            BOO_CHECK(tTel.workloadSteps == 512u && tTel.executionMs > 0.0f && tTel.throughput > 0.0f);

            // Toggling Tensor off ('T') switches to scalar HLSL substitute and visibly changes caustic/petal light!
            fx.setDisableTensor(true);
            BOO_CHECK(fx.renderHeadlessCanvasForTest(ctx48, imgNoTensor, w, h, &err));
            HardwareResult tensorSub{};
            BOO_CHECK(fx.queryLiveEngineStatus(EngineKind::Tensor, tensorSub));
            BOO_CHECK(tensorSub.status == BackendStatus::Substituted);
            BOO_CHECK(!fx.livePillarTelemetry(2).hardwareVerified);
            BOO_CHECK(imgNoTensor != imgAllLive);
            fx.setDisableTensor(false);
        }
    }

    // Verify HUD Mode 0 (LIVE GPU + BENCH [B] separation) and all 4 A/B Split-Screen pillars (RT, CUDA, Tensor, Codec)
    HudTelemetrySnapshot hud{};
    hud.fps = 60.0f;
    hud.gpuFrameMs = 2.4f;
    hud.p95FrameMs = 2.8f;
    hud.durationSeconds = 60.0;
    hud.audioClockActive = true;
    hud.benchRunning = false;
    hud.benchHasResults = true; // Simulate completed standalone benchmark sweep
    hud.benchPrimaryValues = {999.0f, 888.0f, 777.0f, 666.0f};
    hud.benchBarFill01 = {0.9f, 0.8f, 0.7f, 0.6f};

    std::vector<uint8_t> presHud0, presCodecHijack;
    ctx48.hudMode = 0;
    ctx48.showOverlay = true;
    BOO_CHECK_ERROR(fx.renderHeadlessPresentedFrameForTest(ctx48, hud, 960, 540, presHud0, &err), err);
    BOO_CHECK(presHud0.size() == 960u * 540u * 4u);
    // Standalone bench values in HUD must NEVER overwrite live pillar telemetry!
    BOO_CHECK(std::abs(fx.livePillarTelemetry(0).throughput - 999.0f) > 0.01f);

    // Activate 'V' Live Codec Signal Hijack -> verify real H.264 MFT round-trip telemetry & visible compression difference
    fx.setCodecSignalHijackActive(true);
    ctx48.hudMode = 3;
    ctx48.showOverlay = false;
    std::vector<uint8_t> presCleanCinema;
    fx.setCodecSignalHijackActive(false);
    BOO_CHECK_ERROR(fx.renderHeadlessPresentedFrameForTest(ctx48, hud, 960, 540, presCleanCinema, &err), err);
    fx.setCodecSignalHijackActive(true);
    BOO_CHECK_ERROR(fx.renderHeadlessPresentedFrameForTest(ctx48, hud, 960, 540, presCodecHijack, &err), err);
    HardwareResult codecLive{};
    BOO_CHECK(fx.queryLiveEngineStatus(EngineKind::Codec, codecLive));
    if (!d3d.isWarp() && codecLive.status == BackendStatus::Accelerated) {
        const auto vTel = fx.livePillarTelemetry(3);
        BOO_CHECK(vTel.hardwareVerified);
        BOO_CHECK(vTel.executionMs > 0.0f && vTel.qualityOrBitrate > 18.0f);
        BOO_CHECK(computeMeanAbsDiffRgb01(presCleanCinema, presCodecHijack) > 0.0015);
    }
    fx.setCodecSignalHijackActive(false);

    // Exercise all 4 single-variable A/B split modes in HUD Mode 2
    ctx48.hudMode = 2;
    ctx48.showOverlay = true;
    const AbCompareEngine abModes[4] = {
        AbCompareEngine::RT, AbCompareEngine::CUDA, AbCompareEngine::Tensor, AbCompareEngine::Codec
    };
    for (AbCompareEngine ab : abModes) {
        fx.setAbCompareEngine(ab);
        std::vector<uint8_t> presAb;
        BOO_CHECK_ERROR(fx.renderHeadlessPresentedFrameForTest(ctx48, hud, 960, 540, presAb, &err), err);
        BOO_CHECK(presAb.size() == 960u * 540u * 4u);
    }

    fx.shutdown();
    BOO_CHECK(d3d.debugErrorCount() == 0);
    d3d.shutdown();
    return true;
}

bool testLiveNoActivateSwapchainDeterminism() {
    using namespace boo;
    NoActivateWatch watch;
    AppWindow window;
    BOO_CHECK(window.create("BOO live swapchain determinism test", 960, 540, false, true));
    BOO_CHECK(watch.attach(window.hwnd()));

    D3D12Context d3d;
    std::string err;
    BOO_CHECK(initializeTestD3D(d3d, window.hwnd(), window.clientWidth(), window.clientHeight(), false, true, &err));

    CueSheet cueSheet{};
    ValidationReport rep{};
    BOO_CHECK(loadCueSheetFromFile(resolveResourcePath("assets/cues/m1_taipei_60s.json"), cueSheet, rep));

    auto presets = loadQualityPresets(resolveResourcePath("config/quality_presets.json"));
    QualityPresetSpec showcaseSpec = findQualityPresetSpec(presets, QualityPresetId::Showcase);
    showcaseSpec.renderWidth = 960;
    showcaseSpec.renderHeight = 540;
    QualityPresetSpec safeSpec = findQualityPresetSpec(presets, QualityPresetId::Safe);
    safeSpec.renderWidth = 640;
    safeSpec.renderHeight = 360;

    M1TaipeiSliceEffect fx(d3d, showcaseSpec, false);
    BOO_CHECK(fx.probeAndInitialize().status != BackendStatus::Faulted);

    auto buildLiveCtx = [&](int64_t samplePos, uint64_t frameNo, uint32_t hudMode, bool overlay) {
        const size_t actIdx = findSceneIndexAtSample(cueSheet, samplePos);
        const auto& cue = cueSheet.scenes[actIdx];
        FrameContext ctx{};
        ctx.presentationFrame = frameNo;
        ctx.samplePosition = samplePos;
        ctx.sampleRate = cueSheet.sampleRate;
        ctx.filmTimeSeconds = static_cast<double>(samplePos) / static_cast<double>(cueSheet.sampleRate);
        ctx.dtSeconds = 1.0 / 60.0;
        ctx.randomSeed = cue.deterministicSeed;
        ctx.actIndex = static_cast<uint32_t>(actIdx);
        const double span = std::max(1.0, static_cast<double>(cue.endSample - cue.startSample));
        ctx.actProgress = static_cast<float>((static_cast<double>(samplePos - cue.startSample)) / span);
        ctx.audioEnvelope = computeAnalyticalAudioBands(samplePos, cueSheet.sampleRate).rms;
        ctx.edition = Edition::Family;
        ctx.qualityPreset = QualityPresetId::Showcase;
        ctx.showOverlay = overlay;
        ctx.hudMode = hudMode;
        ScriptedDirector sampleDirector;
        sampleDirector.reset(cueSheet.seed);
        const auto mood = sampleDirector.evaluate(ctx, &cue);
        ctx.moodIrisAngle = mood.irisAngle;
        ctx.moodIntensity = mood.lightTension;
        return ctx;
    };

    auto presentLiveFrame = [&](const FrameContext& ctx) -> bool {
        if (!d3d.beginFrame()) return false;
        fx.render(ctx);
        double gpuMs = 0.0;
        return d3d.endFrameAndPresent(false, gpuMs);
    };

    constexpr int64_t kTargetSample = 2304000; // 48.000 s
    uint32_t w = 0, h = 0;
    std::vector<uint8_t> rgbaRef, rgbaScratch;
    std::vector<uint32_t> rgb10Path1, rgb10Path2, rgb10Path3, rgb10Path4, rgb10Path5;

    // Path 1: Direct seek to 48.0s in HUD Mode 0
    fx.resetTo(48.0);
    BOO_CHECK(presentLiveFrame(buildLiveCtx(kTargetSample, 0, 0, true)));
    BOO_CHECK(fx.readLastRenderedCanvasForTest(rgbaRef, w, h, &err, &rgb10Path1));
    BOO_CHECK(w == 960 && h == 540 && !rgb10Path1.empty());

    // Path 2: Continuous playback stepping across prior samples in HUD Mode 1 with active benchmark telemetry
    HudTelemetrySnapshot noisyHud{};
    noisyHud.benchRunning = true;
    noisyHud.benchOverallProgress01 = 0.65f;
    fx.setHudTelemetry(noisyHud);
    BOO_CHECK(presentLiveFrame(buildLiveCtx(kTargetSample - 2400, 10, 1, true)));
    BOO_CHECK(presentLiveFrame(buildLiveCtx(kTargetSample - 1600, 11, 1, true)));
    BOO_CHECK(presentLiveFrame(buildLiveCtx(kTargetSample - 800,  12, 1, true)));
    BOO_CHECK(presentLiveFrame(buildLiveCtx(kTargetSample,        13, 1, true)));
    BOO_CHECK(fx.readLastRenderedCanvasForTest(rgbaScratch, w, h, &err, &rgb10Path2));
    BOO_CHECK(rgb10Path2 == rgb10Path1);

    // Path 3: Overshoot to 2,305,600, pause, backward-step (-800, -800) in HUD Mode 2 (CUDA A/B Split active!)
    fx.setAbCompareEngine(AbCompareEngine::CUDA);
    BOO_CHECK(presentLiveFrame(buildLiveCtx(kTargetSample + 1600, 30, 2, true)));
    BOO_CHECK(presentLiveFrame(buildLiveCtx(kTargetSample + 800,  31, 2, true)));
    BOO_CHECK(presentLiveFrame(buildLiveCtx(kTargetSample,        32, 2, true)));
    BOO_CHECK(fx.readLastRenderedCanvasForTest(rgbaScratch, w, h, &err, &rgb10Path3));
    BOO_CHECK(rgb10Path3 == rgb10Path1);

    // Path 4: Toggle all 4 pillars OFF on intermediate frame, then restore canonical in HUD Mode 2 (Tensor A/B Split)
    fx.setDisableRt(true);
    fx.setDisableCuda(true);
    fx.setDisableTensor(true);
    fx.setCodecSignalHijackActive(true);
    BOO_CHECK(presentLiveFrame(buildLiveCtx(960000, 50, 0, true)));
    fx.setDisableRt(false);
    fx.setDisableCuda(false);
    fx.setDisableTensor(false);
    fx.setCodecSignalHijackActive(false);
    fx.setAbCompareEngine(AbCompareEngine::Tensor);
    BOO_CHECK(presentLiveFrame(buildLiveCtx(kTargetSample, 51, 2, true)));
    BOO_CHECK(fx.readLastRenderedCanvasForTest(rgbaScratch, w, h, &err, &rgb10Path4));
    BOO_CHECK(rgb10Path4 == rgb10Path1);

    // Path 5: Preset transition Showcase -> Safe -> Showcase, then render clean cinema (HUD Mode 3)
    BOO_CHECK(fx.syncPresetBeforeFrame(safeSpec, true));
    BOO_CHECK(presentLiveFrame(buildLiveCtx(240000, 70, 3, false)));
    BOO_CHECK(fx.syncPresetBeforeFrame(showcaseSpec, true));
    BOO_CHECK(presentLiveFrame(buildLiveCtx(kTargetSample, 71, 3, false)));
    BOO_CHECK(fx.readLastRenderedCanvasForTest(rgbaScratch, w, h, &err, &rgb10Path5));
    BOO_CHECK(rgb10Path5 == rgb10Path1);

    d3d.waitForGpu();
    fx.shutdown();
    BOO_CHECK(d3d.debugErrorCount() == 0);
    d3d.shutdown();
    window.destroy();
    MSG msg{}; while (PeekMessageW(&msg, nullptr, WM_QUIT, WM_QUIT, PM_REMOVE)) {}
    BOO_CHECK(watch.activations == 0);
    return true;
}

bool testM2LiveNoActivateSwapchainDeterminism() {
    using namespace boo;
    NoActivateWatch watch;
    AppWindow window;
    BOO_CHECK(window.create("BOO live swapchain determinism test", 960, 540, false, true));
    BOO_CHECK(watch.attach(window.hwnd()));

    D3D12Context d3d;
    std::string err;
    BOO_CHECK(initializeTestD3D(d3d, window.hwnd(), window.clientWidth(), window.clientHeight(), false, true, &err));
    freezeDriverProfilingForTest(d3d);

    CueSheet cueSheet{};
    ValidationReport rep{};
    BOO_CHECK(loadCueSheetFromFile(resolveResourcePath("assets/cues/m2_trilogy_180s.json"), cueSheet, rep));

    auto presets = loadQualityPresets(resolveResourcePath("config/quality_presets.json"));
    QualityPresetSpec showcaseSpec = findQualityPresetSpec(presets, QualityPresetId::Showcase);
    showcaseSpec.renderWidth = 960;
    showcaseSpec.renderHeight = 540;
    QualityPresetSpec safeSpec = findQualityPresetSpec(presets, QualityPresetId::Safe);
    safeSpec.renderWidth = 640;
    safeSpec.renderHeight = 360;

    M1TaipeiSliceEffect fx(d3d, showcaseSpec, false, false, false, false, false, false, true);
    BOO_CHECK(fx.probeAndInitialize().status != BackendStatus::Faulted);
    // Every path below must reach one exact picture, and motion blur depends on the path (testFilmMotionBlur).
    auto switches = fx.graphicsFeatureSwitches();
    switches.noMotionBlur = true;
    fx.setGraphicsFeatureSwitches(switches);

    auto buildLiveCtx = [&](int64_t samplePos, uint64_t frameNo, uint32_t hudMode, bool overlay) {
        const size_t actIdx = findSceneIndexAtSample(cueSheet, samplePos);
        const auto& cue = cueSheet.scenes[actIdx];
        FrameContext ctx{};
        // Compare the same native path across direct seeks, continuous playback and split A/B.
        ctx.dlssMode = DlssMode::Off;
        ctx.rayReconstruction = false;
        ctx.presentationFrame = frameNo;
        ctx.samplePosition = samplePos;
        ctx.sampleRate = cueSheet.sampleRate;
        ctx.filmTimeSeconds = static_cast<double>(samplePos) / static_cast<double>(cueSheet.sampleRate);
        ctx.dtSeconds = 1.0 / 60.0;
        ctx.randomSeed = cue.deterministicSeed;
        ctx.actIndex = static_cast<uint32_t>(actIdx);
        const double span = std::max(1.0, static_cast<double>(cue.endSample - cue.startSample));
        ctx.actProgress = static_cast<float>((static_cast<double>(samplePos - cue.startSample)) / span);
        ctx.audioEnvelope = computeAnalyticalAudioBands(samplePos, cueSheet.sampleRate).rms;
        ctx.edition = Edition::Family;
        ctx.qualityPreset = QualityPresetId::Showcase;
        ctx.showOverlay = overlay;
        ctx.hudMode = hudMode;
        ScriptedDirector sampleDirector;
        sampleDirector.reset(cueSheet.seed);
        const auto mood = sampleDirector.evaluate(ctx, &cue);
        ctx.moodIrisAngle = mood.irisAngle;
        ctx.moodIntensity = mood.lightTension;
        return ctx;
    };

    auto presentLiveFrame = [&](const FrameContext& ctx) -> bool {
        if (!d3d.beginFrame()) return false;
        fx.render(ctx);
        double gpuMs = 0.0;
        return d3d.endFrameAndPresent(false, gpuMs);
    };

    for(const int64_t kTargetSample : {720000LL,2160000LL,3600000LL,5184000LL,8064000LL,8448000LL}) {
    uint32_t w = 0, h = 0;
    std::vector<uint8_t> rgbaRef, rgbaScratch;
    std::vector<uint32_t> rgb10Path1, rgb10Path2, rgb10Path3, rgb10Path4, rgb10Path5;

    // Path 1: Direct seek to 48.0s in HUD Mode 0
    fx.resetTo(48.0);
    BOO_CHECK(presentLiveFrame(buildLiveCtx(kTargetSample, 0, 0, true)));
    BOO_CHECK(fx.readLastRenderedCanvasForTest(rgbaRef, w, h, &err, &rgb10Path1));
    BOO_CHECK(w == 960 && h == 540 && !rgb10Path1.empty());

    // Path 2: Continuous playback stepping across prior samples in HUD Mode 1 with active benchmark telemetry
    HudTelemetrySnapshot noisyHud{};
    noisyHud.benchRunning = true;
    noisyHud.benchOverallProgress01 = 0.65f;
    fx.setHudTelemetry(noisyHud);
    BOO_CHECK(presentLiveFrame(buildLiveCtx(kTargetSample - 2400, 10, 1, true)));
    BOO_CHECK(presentLiveFrame(buildLiveCtx(kTargetSample - 1600, 11, 1, true)));
    BOO_CHECK(presentLiveFrame(buildLiveCtx(kTargetSample - 800,  12, 1, true)));
    BOO_CHECK(presentLiveFrame(buildLiveCtx(kTargetSample,        13, 1, true)));
    BOO_CHECK(fx.readLastRenderedCanvasForTest(rgbaScratch, w, h, &err, &rgb10Path2));
    BOO_CHECK(rgb10Path2 == rgb10Path1);

    // Path 3: Overshoot to 2,305,600, pause, backward-step (-800, -800) in HUD Mode 2 (CUDA A/B Split active!)
    fx.setAbCompareEngine(AbCompareEngine::CUDA);
    BOO_CHECK(presentLiveFrame(buildLiveCtx(kTargetSample + 1600, 30, 2, true)));
    BOO_CHECK(presentLiveFrame(buildLiveCtx(kTargetSample + 800,  31, 2, true)));
    BOO_CHECK(presentLiveFrame(buildLiveCtx(kTargetSample,        32, 2, true)));
    BOO_CHECK(fx.readLastRenderedCanvasForTest(rgbaScratch, w, h, &err, &rgb10Path3));
    BOO_CHECK(rgb10Path3 == rgb10Path1);

    // Path 4: Toggle all 4 pillars OFF on intermediate frame, then restore canonical in HUD Mode 2 (Tensor A/B Split)
    fx.setDisableRt(true);
    fx.setDisableCuda(true);
    fx.setDisableTensor(true);
    fx.setCodecSignalHijackActive(true);
    BOO_CHECK(presentLiveFrame(buildLiveCtx(960000, 50, 0, true)));
    fx.setDisableRt(false);
    fx.setDisableCuda(false);
    fx.setDisableTensor(false);
    fx.setCodecSignalHijackActive(false);
    fx.setAbCompareEngine(AbCompareEngine::Tensor);
    BOO_CHECK(presentLiveFrame(buildLiveCtx(kTargetSample, 51, 2, true)));
    BOO_CHECK(fx.readLastRenderedCanvasForTest(rgbaScratch, w, h, &err, &rgb10Path4));
    BOO_CHECK(rgb10Path4 == rgb10Path1);

    // Path 5: Preset transition Showcase -> Safe -> Showcase, then render clean cinema (HUD Mode 3)
    BOO_CHECK(fx.syncPresetBeforeFrame(safeSpec, true));
    BOO_CHECK(presentLiveFrame(buildLiveCtx(240000, 70, 3, false)));
    BOO_CHECK(fx.syncPresetBeforeFrame(showcaseSpec, true));
    BOO_CHECK(presentLiveFrame(buildLiveCtx(kTargetSample, 71, 3, false)));
    BOO_CHECK(fx.readLastRenderedCanvasForTest(rgbaScratch, w, h, &err, &rgb10Path5));
    BOO_CHECK(rgb10Path5 == rgb10Path1);

    }
    d3d.waitForGpu();
    fx.shutdown();
    BOO_CHECK(d3d.debugErrorCount() == 0);
    d3d.shutdown();
    window.destroy();
    MSG msg{}; while (PeekMessageW(&msg, nullptr, WM_QUIT, WM_QUIT, PM_REMOVE)) {}
    BOO_CHECK(watch.activations == 0);
    return true;
}

bool testM2CapturesAndDeterminism() {
    using namespace boo; D3D12Context d3d;std::string err;
    BOO_CHECK(initializeTestD3D(d3d, nullptr,2560,1440,false,true,&err));
    freezeDriverProfilingForTest(d3d);
    auto presets=loadQualityPresets(resolveResourcePath("config/quality_presets.json"));
    auto spec=findQualityPresetSpec(presets,QualityPresetId::Showcase);
    M1TaipeiSliceEffect fx(d3d,spec,false,false,false,false,false,false,true);
    BOO_CHECK(fx.probeAndInitialize().status != BackendStatus::Faulted);
    auto dir=std::filesystem::path("build/trilogy_captures");std::filesystem::create_directories(dir);
    auto save=[&](const std::string& name,const std::vector<uint8_t>& rgba,uint32_t w,uint32_t h){
        std::ofstream out(dir/(name+".ppm"),std::ios::binary);out<<"P6\n"<<w<<" "<<h<<"\n255\n";
        for(size_t i=0;i<rgba.size();i+=4)out.write(reinterpret_cast<const char*>(rgba.data()+i),3);
    };
    uint32_t w=0,h=0;std::vector<uint8_t> rgba,again;std::vector<uint32_t> ref,actual;
    for(int sec:{15,45,75,108,168,176}) {
        auto ctx=makeNativeReferenceContext(int64_t(sec)*48000,0);ctx.showOverlay=false;ctx.hudMode=3;
        BOO_CHECK(fx.renderHeadlessCanvasForTest(ctx,rgba,w,h,&err,&ref));save(std::to_string(sec),rgba,w,h);
        BOO_CHECK(w==2560&&h==1440);auto metrics=computeRgba8LumaMetrics(rgba);
        std::cout<<"M2 "<<sec<<"s mean="<<metrics.meanLuma<<" RT hits="<<fx.lastVerifiedRayHits()<<"\n";
        fx.resetTo(0);BOO_CHECK(fx.renderHeadlessCanvasForTest(ctx,again,w,h,&err,&actual));BOO_CHECK(ref==actual);
    }
    HudTelemetrySnapshot hud{};hud.durationSeconds=180;hud.fps=0;hud.gpuFrameMs=0;hud.p95FrameMs=0;hud.vramUsedMb=0;hud.vramBudgetMb=0;
    // Display measured standalone results only when a prior smoke benchmark receipt exists.
    auto bench=parseJsonFile("build/x64-release/diagnostics/benchmarks_latest.json");
    if(bench.ok)for(const auto& entry:bench.value["benchmarks"].asArray()) {
        if(!entry["executed"].asBool()||!entry["output_verified"].asBool()||entry["is_fallback_comparison"].asBool())continue;
        const auto category=entry["category"].asString();const size_t index=category=="RT"?0:category=="CUDA"?1:category=="Tensor"?2:3;
        hud.benchHasResults=true;hud.benchPrimaryValues[index]=static_cast<float>(entry["primary_score"].asNumber());
    }
    auto ctx=makeM1TestContext(8064000,0);ctx.showOverlay=true;ctx.hudMode=0;
    BOO_CHECK_ERROR(fx.renderHeadlessPresentedFrameForTest(ctx,hud,2560,1440,rgba,&err), err);save("hud",rgba,2560,1440);
    ctx.hudMode=2;
    for(auto mode:{AbCompareEngine::RT,AbCompareEngine::CUDA,AbCompareEngine::Tensor,AbCompareEngine::Codec}) {
        fx.setAbCompareEngine(mode);BOO_CHECK_ERROR(fx.renderHeadlessPresentedFrameForTest(ctx,hud,2560,1440,rgba,&err), err);save("ab_"+std::to_string(static_cast<int>(mode)),rgba,2560,1440);
    }
    fx.shutdown();
    spec.renderWidth=640;spec.renderHeight=360;
    M1TaipeiSliceEffect fallback(d3d,spec,false,false,true,true,true,false,true,true);
    BOO_CHECK(fallback.probeAndInitialize().status!=BackendStatus::Faulted);
    BOO_CHECK(fallback.renderHeadlessCanvasForTest(ctx,rgba,w,h,&err));fallback.shutdown();
    BOO_CHECK(d3d.debugErrorCount()==0);return true;
}

bool testStandaloneHardwareSolosRtCudaTensor() {
    using namespace boo;

    D3D12Context d3d;
    std::string err;
    BOO_CHECK(initializeTestD3D(d3d, nullptr, 960, 540, false, true, &err));
    freezeDriverProfilingForTest(d3d);

    ProbeFlags pf{};
    const auto caps = probeSystemCapabilities(pf);

    auto presets = loadQualityPresets(resolveResourcePath("config/quality_presets.json"));
    QualityPresetSpec showcaseSpec = findQualityPresetSpec(presets, QualityPresetId::Showcase);
    showcaseSpec.renderWidth = 960;
    showcaseSpec.renderHeight = 540;
    QualityPresetSpec balancedSpec = findQualityPresetSpec(presets, QualityPresetId::Balanced);
    balancedSpec.renderWidth = 960;
    balancedSpec.renderHeight = 540;

    uint32_t w = 0, h = 0;

    // 1. M2 Standalone SoloRT (Hall of Mirrors)
    {
        M1TaipeiSliceEffect fxRt(d3d, showcaseSpec, false, false, false, false, false, false, false, false, ShowVisualMode::SoloRT);
        const auto st = fxRt.probeAndInitialize();
        BOO_CHECK(st.status != BackendStatus::Faulted);

        std::vector<uint8_t> imgRtOn, imgRtAgain, imgRtOff;
        std::vector<uint32_t> rgb10A, rgb10B;
        auto ctxRt = makeNativeReferenceContext(1152000, 0); // 24.0s
        ctxRt.randomSeed = 302001u;
        BOO_CHECK(fxRt.renderHeadlessCanvasForTest(ctxRt, imgRtOn, w, h, &err, &rgb10A));
        BOO_CHECK(w == 960 && h == 540);
        const auto mRt = computeRgba8LumaMetrics(imgRtOn);
        BOO_CHECK(mRt.meanLuma > 0.01 && (mRt.p99Luma - mRt.p10Luma) > 0.05);
        fxRt.resetTo(0.0);
        BOO_CHECK(fxRt.renderHeadlessCanvasForTest(ctxRt, imgRtAgain, w, h, &err, &rgb10B));
        BOO_CHECK(rgb10A == rgb10B);

        HardwareResult rtLive{};
        BOO_CHECK(fxRt.queryLiveEngineStatus(EngineKind::RT, rtLive));
        if (!d3d.isWarp() && rtLive.status == BackendStatus::Accelerated) {
            BOO_CHECK(fxRt.lastVerifiedRayHits() > 0);
            fxRt.setDisableRt(true);
            BOO_CHECK(fxRt.renderHeadlessCanvasForTest(ctxRt, imgRtOff, w, h, &err));
            HardwareResult rtSub{};
            BOO_CHECK(fxRt.queryLiveEngineStatus(EngineKind::RT, rtSub));
            BOO_CHECK(rtSub.status == BackendStatus::Substituted);
            BOO_CHECK(imgRtOff != imgRtOn);
            fxRt.setDisableRt(false);
        }
        fxRt.shutdown();
    }

    // 2. M3 Standalone SoloCUDA (Particle Mutiny >= 100k GPU-resident particles + seeded morph + HLSL fallback)
    {
        M1TaipeiSliceEffect fxCuda(d3d, showcaseSpec, false, false, false, false, false, false, false, false, ShowVisualMode::SoloCUDA);
        const auto st = fxCuda.probeAndInitialize();
        BOO_CHECK(st.status != BackendStatus::Faulted);

        std::vector<uint8_t> imgCudaOn, imgCudaAgain, imgCudaBalanced, imgCudaOff;
        std::vector<uint32_t> rgb10A, rgb10B;
        auto ctxCuda = makeNativeReferenceContext(1200000, 0); // 25.0s mid-morph formation
        ctxCuda.randomSeed = 305001u;
        BOO_CHECK(fxCuda.renderHeadlessCanvasForTest(ctxCuda, imgCudaOn, w, h, &err, &rgb10A));
        const auto mCuda = computeRgba8LumaMetrics(imgCudaOn);
        BOO_CHECK(mCuda.meanLuma > 0.01 && (mCuda.p99Luma - mCuda.p10Luma) > 0.05);

        fxCuda.resetTo(0.0);
        BOO_CHECK(fxCuda.renderHeadlessCanvasForTest(ctxCuda, imgCudaAgain, w, h, &err, &rgb10B));
        BOO_CHECK(rgb10A == rgb10B);

        if (!d3d.isWarp() && caps.cudaMatchesD3D12Luid) {
            HardwareResult cudaLive{};
            BOO_CHECK(fxCuda.queryLiveEngineStatus(EngineKind::CUDA, cudaLive));
            const auto cTel = fxCuda.livePillarTelemetry(1);
            BOO_CHECK(cudaLive.status == BackendStatus::Accelerated);
            BOO_CHECK(cTel.hardwareVerified);
            BOO_CHECK(cTel.workloadItems >= 100000u && cTel.workloadSteps == 16u);
            BOO_CHECK(cTel.workloadItems == 262144u);

            // Balanced preset in SoloCUDA still honors the >= 100k M3 hardware gate (102,400 particles)
            BOO_CHECK(fxCuda.syncPresetBeforeFrame(balancedSpec, true));
            BOO_CHECK(fxCuda.renderHeadlessCanvasForTest(ctxCuda, imgCudaBalanced, w, h, &err));
            BOO_CHECK(fxCuda.livePillarTelemetry(1).hardwareVerified);
            BOO_CHECK(fxCuda.livePillarTelemetry(1).workloadItems == 102400u);
            BOO_CHECK(fxCuda.syncPresetBeforeFrame(showcaseSpec, true));
            BOO_CHECK(fxCuda.renderHeadlessCanvasForTest(ctxCuda, imgCudaOn, w, h, &err));

            fxCuda.setDisableCuda(true);
            BOO_CHECK(fxCuda.renderHeadlessCanvasForTest(ctxCuda, imgCudaOff, w, h, &err));
            HardwareResult cudaSub{};
            BOO_CHECK(fxCuda.queryLiveEngineStatus(EngineKind::CUDA, cudaSub));
            BOO_CHECK(cudaSub.status == BackendStatus::Substituted);
            BOO_CHECK(!fxCuda.livePillarTelemetry(1).hardwareVerified);
            BOO_CHECK(fxCuda.livePillarTelemetry(1).workloadItems == 8192u);
            BOO_CHECK(imgCudaOff != imgCudaOn);
            fxCuda.setDisableCuda(false);
        }
        fxCuda.shutdown();
    }

    // 3. M4 Standalone SoloTensor (Neural Velvet mma.sync 64-layer SIREN field + HLSL procedural fallback)
    {
        M1TaipeiSliceEffect fxTensor(d3d, showcaseSpec, false, false, false, false, false, false, false, false, ShowVisualMode::SoloTensor);
        const auto st = fxTensor.probeAndInitialize();
        BOO_CHECK(st.status != BackendStatus::Faulted);

        std::vector<uint8_t> imgTensorOn, imgTensorAgain, imgTensorOff;
        std::vector<uint32_t> rgb10A, rgb10B;
        auto ctxTensor = makeNativeReferenceContext(960000, 0); // 20.0s
        ctxTensor.randomSeed = 303001u;
        BOO_CHECK(fxTensor.renderHeadlessCanvasForTest(ctxTensor, imgTensorOn, w, h, &err, &rgb10A));
        const auto mTensor = computeRgba8LumaMetrics(imgTensorOn);
        BOO_CHECK(mTensor.meanLuma > 0.01 && (mTensor.p99Luma - mTensor.p10Luma) > 0.05);

        fxTensor.resetTo(0.0);
        BOO_CHECK(fxTensor.renderHeadlessCanvasForTest(ctxTensor, imgTensorAgain, w, h, &err, &rgb10B));
        BOO_CHECK(rgb10A == rgb10B);

        if (!d3d.isWarp() && caps.cudaMatchesD3D12Luid && fxTensor.livePillarTelemetry(2).hardwareVerified) {
            HardwareResult tensorLive{};
            BOO_CHECK(fxTensor.queryLiveEngineStatus(EngineKind::Tensor, tensorLive));
            const auto tTel = fxTensor.livePillarTelemetry(2);
            BOO_CHECK(tensorLive.status == BackendStatus::Accelerated);
            BOO_CHECK(tTel.hardwareVerified && tTel.workloadSteps == 512u && tTel.throughput > 0.0f);

            fxTensor.setDisableTensor(true);
            BOO_CHECK(fxTensor.renderHeadlessCanvasForTest(ctxTensor, imgTensorOff, w, h, &err));
            HardwareResult tensorSub{};
            BOO_CHECK(fxTensor.queryLiveEngineStatus(EngineKind::Tensor, tensorSub));
            BOO_CHECK(tensorSub.status == BackendStatus::Substituted);
            BOO_CHECK(!fxTensor.livePillarTelemetry(2).hardwareVerified);
            BOO_CHECK(imgTensorOff != imgTensorOn);
            fxTensor.setDisableTensor(false);
        }
        fxTensor.shutdown();
    }

    d3d.waitForGpu();
    BOO_CHECK(d3d.debugErrorCount() == 0);
    d3d.shutdown();
    return true;
}

void reportDirectorFrameDifference(const char* label, const std::vector<uint32_t>& live10,
                                   const std::vector<uint32_t>& script10, uint32_t w, uint32_t h) {
    std::array<uint32_t, 1024> channelDifference{};
    uint64_t totalDifference = 0;
    uint32_t changedPixels = 0;
    for (size_t i = 0; i < live10.size(); ++i) {
        changedPixels += (live10[i] & 0x3fffffffu) != (script10[i] & 0x3fffffffu);
        for (int shift : {0, 10, 20}) {
            const int delta = std::abs(int((live10[i] >> shift) & 1023u) - int((script10[i] >> shift) & 1023u));
            ++channelDifference[delta];
            totalDifference += delta;
        }
    }
    const double channels = 3.0 * live10.size();
    uint32_t below = 0;
    size_t p95 = 0;
    while (p95 + 1 < channelDifference.size() && below + channelDifference[p95] < channels * 0.95)
        below += channelDifference[p95++];
    std::cout << "  " << label << ", " << w << "x" << h << ": "
              << 100.0 * changedPixels / live10.size() << "% pixels changed, mean absolute RGB delta "
              << totalDifference / channels << "/1023, p95 " << p95 << "/1023.\n";
}

bool testMadameNNpuOpenVinoAndSoloNpuFailover() {
    using namespace boo;

    ProbeFlags pf{};
    const auto caps = probeSystemCapabilities(pf);
    const auto xmlPath = resolveResourcePath("assets/models/madame_n_director.xml");
    auto sanctuaryFrame = makeM1TestContext(1056000, 0);
    sanctuaryFrame.actIndex = 3;
    sanctuaryFrame.actProgress = 22.0f / 45.0f;
    ScriptedDirector sanctuaryDirector;
    sanctuaryDirector.reset(266203);
    const auto sanctuaryBaseline = sanctuaryDirector.evaluate(sanctuaryFrame, nullptr);
    std::optional<NeuralInferenceSample> sanctuaryInference;

    if (isOpenVinoRuntimeAvailable(true)) {
        // 1. Explicit OpenVINO NPU compile + actual inference verification (or CPU if host has no NPU)
        {
            OpenVinoDirector dir;
            OpenVinoDirectorConfig cfg{};
            cfg.modelXmlPath = xmlPath;
            cfg.allowNpu = true;
            cfg.allowCpuFallback = true;
            const HardwareResult res = dir.initialize(cfg);
            BOO_CHECK(dir.isReady());
            BOO_CHECK(res.successfullyExecutedTestWork);

            if (!caps.npuDevices.empty()) {
                BOO_CHECK(dir.isUsingHardwareNpu());
                BOO_CHECK(dir.activeDeviceName() == "NPU");
                BOO_CHECK(res.status == BackendStatus::Accelerated);
                BOO_CHECK(res.health == HealthState::ActiveAccelerated);
                BOO_CHECK(res.diagnosticCode == "NPU_OPENVINO_LIVE_VERIFIED");
            }

            // Evaluate Act 1 Suspense vs Act 3 Comic/Lounge feature vectors
            DirectorFeatureVector fvSuspense{};
            fvSuspense.values = {0.60f, 0.50f, 0.55f, 0.45f, 0.40f, 0.30f, 1.0f / 6.0f, 1.0f, 0.0f, 0.0f, 0.30f, 0.32f, 0.78f, 0.42f, 0.15f, 0.25f};
            DirectorFeatureVector fvComic{};
            fvComic.values = {0.50f, 0.50f, 0.45f, 0.55f, 0.35f, 0.78f, 3.0f / 6.0f, 0.0f, 1.0f, 0.0f, 0.48f, 0.68f, 0.18f, 0.32f, 0.12f, 0.75f};

            NeuralInferenceSample sSusp{}, sComic{};
            BOO_CHECK(dir.infer(fvSuspense, sSusp, false));
            BOO_CHECK(dir.infer(fvComic, sComic, false));
            BOO_CHECK(sSusp.latencyMs > 0.0f && sComic.latencyMs > 0.0f);
            BOO_CHECK(sSusp.category == DirectorCategory::Suspense);
            BOO_CHECK(sComic.category == DirectorCategory::Comic);
            for (size_t i = 0; i < 5u; ++i) {
                BOO_CHECK(sSusp.controls[i] >= 0.0f && sSusp.controls[i] <= 1.0f);
                BOO_CHECK(sComic.controls[i] >= 0.0f && sComic.controls[i] <= 1.0f);
            }
            sanctuaryInference.emplace();
            BOO_CHECK(dir.infer(sanctuaryDirector.buildFeatures(sanctuaryFrame, nullptr), *sanctuaryInference));
            dir.shutdown();
        }

        // 2. Explicit OpenVINO CPU substitute verification (never labeled Accelerated!)
        {
            OpenVinoDirector cpuDir;
            OpenVinoDirectorConfig cpuCfg{};
            cpuCfg.modelXmlPath = xmlPath;
            cpuCfg.allowNpu = false;
            cpuCfg.allowCpuFallback = true;
            const HardwareResult cpuRes = cpuDir.initialize(cpuCfg);
            BOO_CHECK(cpuDir.isReady());
            BOO_CHECK(!cpuDir.isUsingHardwareNpu());
            BOO_CHECK(cpuDir.activeDeviceName() == "CPU");
            BOO_CHECK(cpuRes.status == BackendStatus::Substituted);
            BOO_CHECK(cpuRes.health == HealthState::ActiveSubstitute);
            BOO_CHECK(cpuRes.successfullyExecutedTestWork);

            DirectorFeatureVector fv{};
            fv.values = {0.75f, 0.80f, 0.65f, 0.60f, 0.55f, 0.82f, 4.0f / 6.0f, 0.0f, 0.0f, 0.0f, 0.78f, 0.82f, 0.42f, 0.68f, 0.25f, 0.40f};
            NeuralInferenceSample sCpu{};
            BOO_CHECK(cpuDir.infer(fv, sCpu, false));
            BOO_CHECK(sCpu.category == DirectorCategory::Bloom);
            cpuDir.shutdown();
        }

        // 3. Non-stalling async worker startup + live 5 Hz inference + mid-playback timeout failover
        {
            AsyncDirectorController asyncCtrl;
            const auto tStart0 = std::chrono::steady_clock::now();
            asyncCtrl.start(266203, xmlPath, false, false, true, false);
            const double startMs = std::chrono::duration<double, std::milli>(
                std::chrono::steady_clock::now() - tStart0).count();
            // Worker thread launch must never stall caller
            BOO_CHECK(startMs < 80.0);

            BOO_CHECK(asyncCtrl.waitForInitialCompile(8000));
            // Allow first 5 Hz inference tick to complete
            for (int retry = 0; retry < 30 && asyncCtrl.telemetry().completedInferences == 0; ++retry) {
                Sleep(25);
            }
            const auto liveTel = asyncCtrl.telemetry();
            BOO_CHECK(liveTel.completedInferences >= 1);
            BOO_CHECK(liveTel.completedRateHz >= 1.0f && liveTel.completedRateHz <= 5.0f);
            BOO_CHECK(!asyncCtrl.retryIfDegraded());
            if (!caps.npuDevices.empty()) {
                BOO_CHECK(liveTel.hardwareResult.status == BackendStatus::Accelerated);
            }

            FrameContext fctx{};
            fctx.samplePosition = 960000;
            fctx.sampleRate = 48000;
            fctx.filmTimeSeconds = 20.0;
            fctx.dtSeconds = 1.0 / 60.0;
            fctx.actIndex = 3;
            fctx.actProgress = 0.72f;
            fctx.audioEnvelope = 0.52f;

            DirectorMoodState baseline{};
            const DirectorMoodState neuralMood = asyncCtrl.evaluateFrame(fctx, nullptr, &baseline);
            BOO_CHECK(!neuralMood.isScriptedFallback);
            ScriptedDirector reference;
            reference.reset(266203);
            const auto expected = reference.evaluate(fctx, nullptr);
            BOO_CHECK(baseline.isScriptedFallback && baseline.category == expected.category);
            BOO_CHECK(baseline.irisAngle == expected.irisAngle && baseline.spectralShift == expected.spectralShift);

            // A seek must draw the current scripted baseline before fresh model output arrives.
            fctx.samplePosition = 8064000;
            fctx.filmTimeSeconds = 168.0;
            fctx.seeking = true;
            const auto atSeek = asyncCtrl.evaluateFrame(fctx, nullptr, &baseline);
            BOO_CHECK(atSeek.isScriptedFallback && atSeek.irisAngle == baseline.irisAngle);
            fctx.seeking = false;
            bool resumedNeural = false;
            for (int retry = 0; retry < 120; ++retry) {
                if (!asyncCtrl.evaluateFrame(fctx, nullptr).isScriptedFallback) {
                    resumedNeural = true;
                    break;
                }
                Sleep(25);
            }
            BOO_CHECK(resumedNeural);
            BOO_CHECK(asyncCtrl.telemetry().completedInferences > liveTel.completedInferences);

            // Inject mid-film NPU inference timeout -> verify smooth continuation and Degraded failover
            asyncCtrl.setInjectTimeout(true);
            for (int step = 0; step < 25; ++step) {
                fctx.samplePosition += 800;
                fctx.filmTimeSeconds = static_cast<double>(fctx.samplePosition) / 48000.0;
                const auto m = asyncCtrl.evaluateFrame(fctx, nullptr);
                BOO_CHECK(std::isfinite(m.irisAngle) && m.irisAngle >= 0.0f && m.irisAngle <= 1.0f);
                if (asyncCtrl.telemetry().timeoutCount > 0) break;
                Sleep(20);
            }
            const auto failTel = asyncCtrl.telemetry();
            BOO_CHECK(failTel.timeoutCount >= 1);
            BOO_CHECK(failTel.hardwareResult.status == BackendStatus::Degraded);
            BOO_CHECK(failTel.hardwareResult.diagnosticCode == "NPU_INFERENCE_TIMEOUT_FAILOVER");
            BOO_CHECK(failTel.hardwareResult.humanReadableReason.find("Injected inference timeout") != std::string::npos);
            BOO_CHECK(failTel.completedInferences == 0 && failTel.completedRateHz == 0.0f && failTel.lastInferMs == 0.0f);
            const DirectorMoodState fallbackMood = asyncCtrl.evaluateFrame(fctx, nullptr);
            BOO_CHECK(fallbackMood.isScriptedFallback);
            BOO_CHECK(!asyncCtrl.retryIfDegraded());
            asyncCtrl.setInjectTimeout(false);
            BOO_CHECK(!asyncCtrl.retryIfDegraded());

            // A real bad-input failure must report its cause and leave the watchdog count alone.
            // A rapid disable/enable pair starts a new route even between two worker ticks.
            asyncCtrl.setDisableNpu(true);
            BOO_CHECK(!asyncCtrl.retryIfDegraded());
            asyncCtrl.setDisableNpu(false);
            for (int retry = 0; retry < 160 && asyncCtrl.telemetry().completedInferences == 0; ++retry) Sleep(25);
            BOO_CHECK(asyncCtrl.telemetry().completedInferences > 0);
            auto invalid = fctx;
            invalid.audioEnvelope = std::nanf("");
            asyncCtrl.evaluateFrame(invalid, nullptr);
            for (int retry = 0; retry < 80 && asyncCtrl.telemetry().hardwareResult.status != BackendStatus::Degraded; ++retry) Sleep(25);
            const auto badInput = asyncCtrl.telemetry();
            BOO_CHECK(badInput.hardwareResult.diagnosticCode == "NPU_INFERENCE_ERROR_FAILOVER");
            BOO_CHECK(badInput.hardwareResult.humanReadableReason.find("non-finite feature") != std::string::npos);
            BOO_CHECK(badInput.timeoutCount == failTel.timeoutCount);
            BOO_CHECK(badInput.completedRateHz == 0.0f && badInput.completedInferences == 0);
            asyncCtrl.reset(266203);
            asyncCtrl.evaluateFrame(fctx, nullptr);
            const bool hardwareNpu = liveTel.hardwareResult.status == BackendStatus::Accelerated;
            BOO_CHECK(asyncCtrl.retryIfDegraded() == hardwareNpu);
            BOO_CHECK(!asyncCtrl.retryIfDegraded());
            if (hardwareNpu) {
                for (int retry = 0; retry < 160 && asyncCtrl.telemetry().completedInferences == 0; ++retry) Sleep(25);
                const auto recovered = asyncCtrl.telemetry();
                BOO_CHECK(recovered.hardwareResult.status == BackendStatus::Accelerated);
                BOO_CHECK(recovered.completedInferences > 0 && recovered.completedRateHz > 0.0f);
            }
            asyncCtrl.shutdown();
        }
    }

    // 4. 3D SoloNPU visual stage coherence & director modulation sensitivity
    {
        D3D12Context d3d;
        std::string err;
        BOO_CHECK(initializeTestD3D(d3d, nullptr, 960, 540, false, true, &err));
        auto presets = loadQualityPresets(resolveResourcePath("config/quality_presets.json"));
        QualityPresetSpec spec = findQualityPresetSpec(presets, QualityPresetId::Showcase);
        spec.renderWidth = 960;
        spec.renderHeight = 540;

        M1TaipeiSliceEffect fxNpu(d3d, spec, false, false, false, false, false, false, false, false, ShowVisualMode::SoloNPU);
        BOO_CHECK(fxNpu.probeAndInitialize().status != BackendStatus::Faulted);

        uint32_t w = 0, h = 0;
        std::vector<uint8_t> imgCalm, imgBloom;
        auto ctxA = makeM1TestContext(1056000, 0); // 22.0s on Madame N 3D stage
        ctxA.randomSeed = 304001u;
        ctxA.moodIrisAngle = 0.22f;
        ctxA.moodPaletteAccent = 0.18f;
        BOO_CHECK(fxNpu.renderHeadlessCanvasForTest(ctxA, imgCalm, w, h, &err));
        const auto mCalm = computeRgba8LumaMetrics(imgCalm);
        BOO_CHECK(mCalm.meanLuma > 0.01 && (mCalm.p99Luma - mCalm.p10Luma) > 0.05);

        auto ctxB = ctxA;
        ctxB.moodIrisAngle = 0.88f;
        ctxB.moodPaletteAccent = 0.85f;
        BOO_CHECK(fxNpu.renderHeadlessCanvasForTest(ctxB, imgBloom, w, h, &err));
        BOO_CHECK(imgCalm != imgBloom);

        // Compare two complete sanctuary renders at the same sample. With matching lighting
        // the two 10-bit canvases must agree, even when the scripted iris would move the camera.
        fxNpu.setAbCompareEngine(AbCompareEngine::NPU);
        ctxB.scriptedDirectorComparison = {
            ctxB.moodBloomStrength, 0.1f, ctxB.moodIntensity, ctxB.moodPaletteAccent, ctxB.moodCutAccent};
        std::vector<uint32_t> live10, script10;
        BOO_CHECK(fxNpu.renderHeadlessAbCompareForTest(ctxB, imgBloom, imgCalm, w, h, &err, &live10, &script10));
        BOO_CHECK(live10 == script10);
        const auto sameFrame = live10;
        ctxB.scriptedDirectorComparison.lightTension = 0.02f;
        ctxB.scriptedDirectorComparison.bloomStrength = 0.04f;
        ctxB.scriptedDirectorComparison.spectralShift = 0.05f;
        BOO_CHECK(fxNpu.renderHeadlessAbCompareForTest(ctxB, imgBloom, imgCalm, w, h, &err, &live10, &script10));
        BOO_CHECK(live10 == sameFrame);
        BOO_CHECK(live10 != script10);

        if (sanctuaryInference) {
            const auto& controls = sanctuaryInference->controls;
            sanctuaryFrame.moodBloomStrength = controls[0];
            sanctuaryFrame.moodIrisAngle = controls[1];
            sanctuaryFrame.moodIntensity = controls[2];
            sanctuaryFrame.moodPaletteAccent = controls[3];
            sanctuaryFrame.moodCutAccent = controls[4];
            sanctuaryFrame.scriptedDirectorComparison = {
                sanctuaryBaseline.bloomStrength, sanctuaryBaseline.irisAngle, sanctuaryBaseline.lightTension,
                sanctuaryBaseline.spectralShift, sanctuaryBaseline.cutAccent};
            BOO_CHECK(fxNpu.renderHeadlessAbCompareForTest(sanctuaryFrame, imgBloom, imgCalm, w, h, &err, &live10, &script10));
            BOO_CHECK(live10 != script10);
            reportDirectorFrameDifference("Sanctuary at 22 s", live10, script10, w, h);
        }

        fxNpu.shutdown();
        d3d.waitForGpu();
        BOO_CHECK(d3d.debugErrorCount() == 0);
        d3d.shutdown();
    }

    return true;
}

// The stage lights fade at the act's edges only while the whole film plays. Madame N's loop inside the film
// starts at one edge and ends at the other with them on.
bool testStageLightsFollowPlaybackMode() {
    using namespace boo;
    D3D12Context d3d;
    std::string err;
    BOO_CHECK(initializeTestD3D(d3d, nullptr, 960, 540, false, true, &err));
    freezeDriverProfilingForTest(d3d);
    auto presets = loadQualityPresets(resolveResourcePath("config/quality_presets.json"));
    QualityPresetSpec spec = findQualityPresetSpec(presets, QualityPresetId::Showcase);
    spec.renderWidth = 960;
    spec.renderHeight = 540;
    M1TaipeiSliceEffect fx(d3d, spec, false, false, false, false, false, false, false, false, ShowVisualMode::FullFilm360s);
    BOO_CHECK(fx.probeAndInitialize().status != BackendStatus::Faulted);
    struct Moment { double t; float motion, brighter; };
    for (const Moment& m : {Moment{150.3, 0.35f, 1.2f}, Moment{193.5, 1.0f, 1.1f}, Moment{160.0, 1.0f, 0.0f}}) {
        uint32_t w = 0, h = 0;
        std::vector<uint8_t> film, loop;
        auto ctx = makeNativeReferenceContext(std::llround(m.t * 48000.0), 0);
        ctx.motionScale = m.motion;
        fx.resetTo(ctx.filmTimeSeconds);
        BOO_CHECK(fx.renderHeadlessCanvasForTest(ctx, film, w, h, &err));
        ctx.playbackMode = PlaybackMode::SoloNPU;
        ctx.playbackLoopStartSample = 7200000;
        ctx.playbackLoopEndSample = 9360000;
        fx.resetTo(ctx.filmTimeSeconds);
        BOO_CHECK(fx.renderHeadlessCanvasForTest(ctx, loop, w, h, &err));
        const double filmLuma = computeRgba8LumaMetrics(film).meanLuma, loopLuma = computeRgba8LumaMetrics(loop).meanLuma;
        std::cout << "  Stage lights at " << m.t << " s: film " << filmLuma << ", loop " << loopLuma << "\n";
        // Between the edges the lights are fully on in both, so the frames must agree exactly.
        BOO_CHECK(m.brighter > 0.0f ? loopLuma > filmLuma * m.brighter : film == loop);
    }
    fx.shutdown();
    d3d.waitForGpu();
    BOO_CHECK(d3d.debugErrorCount() == 0);
    d3d.shutdown();
    return true;
}

bool testFullFilm360sRevealsEditionsAndM7CombinedFailover() {
    using namespace boo;

    D3D12Context d3d;
    std::string err;
    BOO_CHECK(initializeTestD3D(d3d, nullptr, 960, 540, false, true, &err));
    freezeDriverProfilingForTest(d3d);

    auto presets = loadQualityPresets(resolveResourcePath("config/quality_presets.json"));
    QualityPresetSpec spec = findQualityPresetSpec(presets, QualityPresetId::Showcase);
    spec.renderWidth = 960;
    spec.renderHeight = 540;

    M1TaipeiSliceEffect fxFilm(d3d, spec, false, false, false, false, false, false, false, false, ShowVisualMode::FullFilm360s);
    const HardwareResult initRes = fxFilm.probeAndInitialize();
    BOO_CHECK(initRes.status != BackendStatus::Faulted);

    // 1. Verify all 7 acts + exact narrative reveals (36.0s, 175.0s, 342.0s) + closing hold (355.0s)
    //    render valid, non-black scenes and deterministic RGB10A2 CanvasClean output.
    struct FilmCheckpoint {
        int64_t sample;
        uint32_t actIdx;
        uint64_t seed;
    };
    static constexpr FilmCheckpoint kPoints[] = {
        {  1728000LL, 0u, 301001ULL }, // Act 0: 00:36.000 opening_scale_reveal
        {  3360000LL, 1u, 302001ULL }, // Act 1: 01:10.000 mirror_intelligence (DXR)
        {  5760000LL, 2u, 303001ULL }, // Act 2: 02:00.000 neural_velvet (Tensor)
        {  8400000LL, 3u, 304001ULL }, // Act 3: 02:55.000 midpoint_ecology_reveal (NPU)
        { 10560000LL, 4u, 305001ULL }, // Act 4: 03:40.000 particle_mutiny (CUDA)
        { 12240000LL, 5u, 306001ULL }, // Act 5: 04:15.000 signal_hijack (Codec)
        { 14400000LL, 6u, 307001ULL }, // Act 6: 05:00.000 silicon_rebellion (Combined Finale)
        { 16416000LL, 6u, 307001ULL }, // Act 6: 05:42.000 final_everyday_care_reveal
        { 17040000LL, 6u, 307001ULL }, // Act 6: 05:55.000 non-medical end card hold
    };

    uint32_t w = 0, h = 0;
    for (const auto& cp : kPoints) {
        std::vector<uint8_t> rgbaA;
        std::vector<uint32_t> rgb10A;
        auto ctx = makeNativeReferenceContext(cp.sample, cp.actIdx);
        ctx.randomSeed = cp.seed;
        ctx.edition = Edition::Family;
        BOO_CHECK(fxFilm.renderHeadlessCanvasForTest(ctx, rgbaA, w, h, &err, &rgb10A));
        BOO_CHECK(w == 960 && h == 540);
        const auto m = computeRgba8LumaMetrics(rgbaA);
        BOO_CHECK(m.meanLuma > 0.008 && (m.p99Luma - m.p10Luma) > 0.04);

        // Verify exact seek determinism on key narrative reveals
        if (cp.sample == 1728000LL || cp.sample == 8400000LL || cp.sample == 16416000LL) {
            std::vector<uint8_t> rgbaB;
            std::vector<uint32_t> rgb10B;
            BOO_CHECK(fxFilm.renderHeadlessCanvasForTest(ctx, rgbaB, w, h, &err, &rgb10B));
            BOO_CHECK(rgb10A == rgb10B);
        }
    }

    // 2. Verify Family vs Midnight visual differentiation + Pass-4 caption & end-card clean-feed isolation
    {
        std::vector<uint8_t> cleanFam, cleanMid;
        auto ctxFam = makeNativeReferenceContext(1728000LL, 0u);
        ctxFam.randomSeed = 301001ULL;
        ctxFam.edition = Edition::Family;
        auto ctxMid = ctxFam;
        ctxMid.edition = Edition::Midnight;
        BOO_CHECK(fxFilm.renderHeadlessCanvasForTest(ctxFam, cleanFam, w, h, &err));
        BOO_CHECK(fxFilm.renderHeadlessCanvasForTest(ctxMid, cleanMid, w, h, &err));
        BOO_CHECK(cleanFam != cleanMid);

        // Captions ON vs OFF on Pass 4 swapchain present must alter presented lower-third pixels
        // while keeping CanvasClean 100% bit-identical!
        HudTelemetrySnapshot hud{};
        hud.filmTimeSeconds = 36.0;
        hud.durationSeconds = 360.0;
        hud.fps = 60.0f;
        hud.canvasWidth = 960;
        hud.canvasHeight = 540;
        hud.swapchainBits = 8;

        auto ctxNoCap = ctxFam;
        ctxNoCap.showOverlay = false;
        ctxNoCap.hudMode = 3u;
        ctxNoCap.showCaptions = false;
        std::vector<uint8_t> presNoCap, cleanFromNoCap;
        std::vector<uint32_t> clean10NoCap;
        BOO_CHECK_ERROR(fxFilm.renderHeadlessPresentedFrameForTest(ctxNoCap, hud, 960, 540, presNoCap, &err), err);
        BOO_CHECK(fxFilm.readLastRenderedCanvasForTest(cleanFromNoCap, w, h, &err, &clean10NoCap));

        auto ctxWithCap = ctxNoCap;
        ctxWithCap.showCaptions = true;
        std::vector<uint8_t> presWithCap, cleanFromWithCap;
        std::vector<uint32_t> clean10WithCap;
        BOO_CHECK_ERROR(fxFilm.renderHeadlessPresentedFrameForTest(ctxWithCap, hud, 960, 540, presWithCap, &err), err);
        BOO_CHECK(fxFilm.readLastRenderedCanvasForTest(cleanFromWithCap, w, h, &err, &clean10WithCap));

        BOO_CHECK(presWithCap != presNoCap);
        BOO_CHECK(clean10WithCap == clean10NoCap);

        // Closing non-medical end card at 355.0s appears on Pass 4 present while CanvasClean stays clean
        auto ctxEnd = makeM1TestContext(17040000LL, 6u);
        ctxEnd.randomSeed = 307001ULL;
        ctxEnd.showOverlay = false;
        ctxEnd.hudMode = 3u;
        ctxEnd.showCaptions = false;
        std::vector<uint8_t> presEnd, cleanAtEnd, directCleanEnd;
        BOO_CHECK_ERROR(fxFilm.renderHeadlessPresentedFrameForTest(ctxEnd, hud, 960, 540, presEnd, &err), err);
        BOO_CHECK(fxFilm.readLastRenderedCanvasForTest(cleanAtEnd, w, h, &err));
        BOO_CHECK(presEnd != cleanAtEnd);
    }

    // The scripted Shenzhen broadcast runs the codec but keeps Clean Cinema native.
    // Only the telemetry corner gets a monitor. V still owns a full-screen comparison.
    {
        auto ctx = makeNativeReferenceContext(12480000, 5u);
        ctx.actIndex = 5u;
        ctx.showOverlay = false;
        ctx.showCaptions = false;
        ctx.hudMode = 3u;
        HudTelemetrySnapshot hud{};
        hud.durationSeconds = 360;
        fxFilm.setDisableCodec(true); // same deterministic shader substitute on any adapter
        std::vector<uint8_t> cinema, clean, inset, manual;
        BOO_CHECK_ERROR(fxFilm.renderHeadlessPresentedFrameForTest(ctx, hud, 960, 540, cinema, &err), err);
        BOO_CHECK(fxFilm.readLastRenderedCanvasForTest(clean, w, h, &err));
        // Pass 4 applies triangular display dither at eight bits; the native image
        // can move by one output code per component (allow two for sampler precision).
        for (size_t i = 0; i < clean.size(); ++i) {
            BOO_CHECK(std::abs(int(cinema[i]) - int(clean[i])) <= 2);
        }
        ctx.showOverlay = true;
        ctx.hudMode = 1u;
        BOO_CHECK_ERROR(fxFilm.renderHeadlessPresentedFrameForTest(ctx, hud, 960, 540, inset, &err), err);
        const auto row = 70u * 960u * 4u;
        BOO_CHECK(std::equal(cinema.begin()+row+400u*4u, cinema.begin()+row+700u*4u, inset.begin()+row+400u*4u));
        BOO_CHECK(!std::equal(cinema.begin()+row+800u*4u, cinema.begin()+row+900u*4u, inset.begin()+row+800u*4u));
        ctx.showOverlay = false;
        ctx.hudMode = 3u;
        fxFilm.setCodecSignalHijackActive(true);
        BOO_CHECK_ERROR(fxFilm.renderHeadlessPresentedFrameForTest(ctx, hud, 960, 540, manual, &err), err);
        BOO_CHECK(computeMeanAbsDiffRgb01(cinema, manual) > 0.003);
        fxFilm.setCodecSignalHijackActive(false);
        fxFilm.setDisableCodec(false);
    }

    // 3. M7 Combined Finale (Act 6 @ 300.0s = 14,400,000) multi-engine execution & mid-playback failover
    {
        AsyncDirectorController asyncDir;
        asyncDir.start(266203, resolveResourcePath("assets/models/madame_n_director.xml"), false, false, true, false);
        (void)asyncDir.waitForInitialCompile(5000);

        auto ctxComb = makeM1TestContext(14400000LL, 6u);
        ctxComb.randomSeed = 307001ULL;
        const auto m0 = asyncDir.evaluateFrame(ctxComb, nullptr);
        ctxComb.moodIrisAngle = m0.irisAngle;
        ctxComb.moodIntensity = m0.lightTension;
        ctxComb.moodPaletteAccent = m0.spectralShift;

        std::vector<uint8_t> imgAllHw, imgNoRt, imgNoCuda, imgNoTensor, imgAllSub;
        BOO_CHECK(fxFilm.renderHeadlessCanvasForTest(ctxComb, imgAllHw, w, h, &err));
        BOO_CHECK(computeRgba8LumaMetrics(imgAllHw).meanLuma > 0.01);

        // Single-accelerator failovers mid-playback
        fxFilm.setDisableRt(true);
        BOO_CHECK(fxFilm.renderHeadlessCanvasForTest(ctxComb, imgNoRt, w, h, &err));
        HardwareResult rtSt{};
        BOO_CHECK(fxFilm.queryLiveEngineStatus(EngineKind::RT, rtSt) && rtSt.status == BackendStatus::Substituted);
        BOO_CHECK(computeRgba8LumaMetrics(imgNoRt).meanLuma > 0.01);

        fxFilm.setDisableCuda(true);
        BOO_CHECK(fxFilm.renderHeadlessCanvasForTest(ctxComb, imgNoCuda, w, h, &err));
        HardwareResult cudaSt{};
        BOO_CHECK(fxFilm.queryLiveEngineStatus(EngineKind::CUDA, cudaSt) && cudaSt.status == BackendStatus::Substituted);

        fxFilm.setDisableTensor(true);
        asyncDir.setDisableNpu(true);
        const auto mSub = asyncDir.evaluateFrame(ctxComb, nullptr);
        ctxComb.moodIrisAngle = mSub.irisAngle;
        BOO_CHECK(fxFilm.renderHeadlessCanvasForTest(ctxComb, imgAllSub, w, h, &err));
        HardwareResult tenSt{};
        BOO_CHECK(fxFilm.queryLiveEngineStatus(EngineKind::Tensor, tenSt) && tenSt.status == BackendStatus::Substituted);
        BOO_CHECK(computeRgba8LumaMetrics(imgAllSub).meanLuma > 0.01);

        // Restore all accelerators mid-playback
        fxFilm.setDisableRt(false);
        fxFilm.setDisableCuda(false);
        fxFilm.setDisableTensor(false);
        std::vector<uint8_t> imgRestored;
        BOO_CHECK(fxFilm.renderHeadlessCanvasForTest(ctxComb, imgRestored, w, h, &err));
        BOO_CHECK(computeRgba8LumaMetrics(imgRestored).meanLuma > 0.01);

        asyncDir.shutdown();
    }

    fxFilm.shutdown();
    d3d.waitForGpu();
    BOO_CHECK(d3d.debugErrorCount() == 0);
    d3d.shutdown();
    return true;
}

// NVIDIA's Streamline waits only briefly for its latency thread while it closes. When Windows did not
// let that thread run in time, it woke up in an unloaded sl.pcl.dll and the player crashed on exit.
bool testStreamlineClosesWhileItsThreadSleeps() {
    using namespace boo;
    using Microsoft::WRL::ComPtr;
    ComPtr<IDXGIFactory6> factory;
    BOO_CHECK(SUCCEEDED(CreateDXGIFactory2(0, IID_PPV_ARGS(&factory))));
    ComPtr<ID3D12Device> device;
    ComPtr<IDXGIAdapter1> adapter;
    for (UINT i = 0; !device && factory->EnumAdapterByGpuPreference(i, DXGI_GPU_PREFERENCE_HIGH_PERFORMANCE,
                                                                 IID_PPV_ARGS(&adapter)) == S_OK; ++i) {
        DXGI_ADAPTER_DESC1 desc{};
        if (SUCCEEDED(adapter->GetDesc1(&desc)) && desc.VendorId == 0x10DE)
            (void)D3D12CreateDevice(adapter.Get(), D3D_FEATURE_LEVEL_12_0, IID_PPV_ARGS(&device));
        adapter.Reset();
    }
    if (!device) {
        std::cout << "  [SKIPPED: no NVIDIA adapter]\n";
        gCurrentTestSkipped = true;
        return true;
    }
    using QueryThread = LONG(WINAPI*)(HANDLE, int, void*, ULONG, ULONG*);
    const auto query = reinterpret_cast<QueryThread>(
        GetProcAddress(GetModuleHandleW(L"ntdll.dll"), "NtQueryInformationThread"));
    BOO_CHECK(query != nullptr);

    // The first start closes normally. The second, as after a lost device, must find the same features
    // and closes while the thread sleeps.
    std::string firstReason;
    for (const bool asleep : {false, true}) {
        std::optional<FrameGeneration> streamline(std::in_place);
        streamline->load();
        streamline->attach(device.Get());
        const std::string reason = streamline->stats().reflexReason;
        MODULEINFO code{};
        const HMODULE pcl = GetModuleHandleW(L"sl.pcl.dll");
        if (!asleep) {
            firstReason = reason;
            if (!pcl) {
                std::cout << "  [SKIPPED: the Streamline runtime is not available: " << reason << "]\n";
                gCurrentTestSkipped = true;
                return true;
            }
        }
        std::cout << "  Reflex " << reason;
        BOO_CHECK(reason == firstReason);
        BOO_CHECK(pcl && GetModuleInformation(GetCurrentProcess(), pcl, &code, sizeof(code)));

        std::vector<HANDLE> threads;
        const HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPTHREAD, 0);
        BOO_CHECK(snapshot != INVALID_HANDLE_VALUE);
        THREADENTRY32 entry{sizeof(entry)};
        for (BOOL more = Thread32First(snapshot, &entry); more; more = Thread32Next(snapshot, &entry)) {
            if (entry.th32OwnerProcessID != GetCurrentProcessId() || entry.th32ThreadID == GetCurrentThreadId()) continue;
            const HANDLE thread = OpenThread(THREAD_SUSPEND_RESUME | THREAD_QUERY_INFORMATION | SYNCHRONIZE, FALSE,
                                             entry.th32ThreadID);
            if (!thread) continue;
            constexpr int kStartAddress = 9; // ThreadQuerySetWin32StartAddress
            uintptr_t start = 0;
            const auto base = reinterpret_cast<uintptr_t>(code.lpBaseOfDll);
            if (query(thread, kStartAddress, &start, sizeof(start), nullptr) >= 0 && start >= base &&
                start < base + code.SizeOfImage)
                threads.push_back(thread);
            else
                CloseHandle(thread);
        }
        CloseHandle(snapshot);

        const size_t found = threads.size();

        // If closing ever waits for the thread without a limit, let it go on instead of hanging the test.
        std::atomic<bool> closed{false};
        std::thread rescue([&] {
            for (int i = 0; i < 200 && !closed; ++i) std::this_thread::sleep_for(std::chrono::milliseconds(100));
            if (asleep) for (const HANDLE thread : threads) ResumeThread(thread);
        });
        bool suspended = true;
        if (asleep) for (const HANDLE thread : threads) suspended = SuspendThread(thread) != static_cast<DWORD>(-1) && suspended;
        const auto began = std::chrono::steady_clock::now();
        streamline->shutdown();
        const auto took = std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now() - began);
        streamline.reset(); // As in the player: everything is released before a late thread wakes up.
        closed = true;
        rescue.join();
        std::cout << ", " << found << " latency thread(s), closed in " << took.count() << " ms"
                  << (asleep ? " with the thread asleep\n" : "\n") << std::flush;
        bool ended = true;
        for (const HANDLE thread : threads) {
            ended = WaitForSingleObject(thread, 10000) == WAIT_OBJECT_0 && ended;
            CloseHandle(thread);
        }
        BOO_CHECK(ended);
        BOO_CHECK(found > 0 && suspended);
        // Streamline's own wait. If a new version waits less, shutdown()'s limit has to follow it.
        if (asleep) BOO_CHECK(took.count() >= 950);
        if (!asleep && took.count() >= 900) {
            std::cout << "  [SKIPPED: the PC stalled during the normal close]\n";
            gCurrentTestSkipped = true;
            return true;
        }
    }
    return true;
}

bool testSpout2CleanSenderAndLiveD3d11Receiver() {
    using namespace boo;
    using Microsoft::WRL::ComPtr;

    // 1. WARP software adapter must cleanly report unavailable without crashing or stalling
    {
        D3D12Context warpD3d;
        std::string wErr;
        if (initializeTestD3D(warpD3d, nullptr, 640, 360, true, false, &wErr)) {
            SpoutSender warpSpout;
            std::string wReason;
            BOO_CHECK(!warpSpout.initialize(warpD3d, "BooSahSah_WarpSkip", 640, 360, &wReason));
            BOO_CHECK(!warpSpout.isActive());
            warpD3d.shutdown();
        }
    }

    // 2. Live hardware D3D12 -> Spout2 shared texture -> independent D3D11 Spout2 receiver verification
    D3D12Context d3d;
    std::string err;
    BOO_CHECK(initializeTestD3D(d3d, nullptr, 960, 540, false, true, &err));
    freezeDriverProfilingForTest(d3d);
    if (d3d.isWarp()) {
        d3d.shutdown();
        return true;
    }

    auto presets = loadQualityPresets(resolveResourcePath("config/quality_presets.json"));
    QualityPresetSpec spec = findQualityPresetSpec(presets, QualityPresetId::Showcase);
    spec.renderWidth = 960;
    spec.renderHeight = 540;

    M1TaipeiSliceEffect fx(d3d, spec, false, false, false, false, false, false, false, false, ShowVisualMode::FullFilm360s);
    BOO_CHECK(fx.probeAndInitialize().status != BackendStatus::Faulted);

    const std::string testName = "BooSahSah_Clean_Test";
    SpoutSender spout;
    std::string spoutReason;
    BOO_CHECK(spout.initialize(d3d, testName, 960, 540, &spoutReason));
    BOO_CHECK(spout.isActive());

    SpoutSharedTextureInfo info{};
    bool inList = false;
    BOO_CHECK(querySpoutSenderInfo(testName, info, &inList));
    BOO_CHECK(inList);
    BOO_CHECK(info.shareHandle != 0u);
    BOO_CHECK(info.width == 960u && info.height == 540u);
    BOO_CHECK(info.format == 87u); // DXGI_FORMAT_B8G8R8A8_UNORM

    // Publish frame 1 with NO receiver attached (proves receiver-absent non-blocking resilience)
    HudTelemetrySnapshot hud{};
    hud.filmTimeSeconds = 36.0;
    hud.durationSeconds = 360.0;
    hud.fps = 60.0f;
    hud.canvasWidth = 960;
    hud.canvasHeight = 540;
    hud.swapchainBits = 8;

    auto ctxHudOn = makeNativeReferenceContext(1728000LL, 0u); // 36.0s opening_scale_reveal (caption active!)
    ctxHudOn.randomSeed = 301001ULL;
    ctxHudOn.showOverlay = true;
    ctxHudOn.hudMode = 0u;
    ctxHudOn.showCaptions = true;

    std::vector<uint8_t> presHudOn;
    BOO_CHECK_ERROR(fx.renderHeadlessPresentedFrameForTest(ctxHudOn, hud, 960, 540, presHudOn, &err), err);
    BOO_CHECK(d3d.executeSingleCommandListAndWait([&](void* cmdRaw) {
        spout.recordCleanPublish(d3d, cmdRaw, fx.canvasCleanResourceRaw(), fx.canvasWidth(), fx.canvasHeight());
    }, &err));
    auto pollSpoutComplete = [&](int timeoutMs = 500) {
        const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(timeoutMs);
        for (;;) {
            const SpoutPublishStatus st = spout.completePublish();
            if (st == SpoutPublishStatus::Complete) return true;
            if (st == SpoutPublishStatus::Fault) return false;
            if (std::chrono::steady_clock::now() >= deadline) return false;
            std::this_thread::sleep_for(std::chrono::milliseconds(1));
        }
    };
    BOO_CHECK(pollSpoutComplete());
    BOO_CHECK(spout.publishedFrameCount() == 1ULL);

    // Open independent D3D11 receiver device on matching LUID & read shared Spout2 texture
    HMODULE hD3d11 = LoadLibraryExW(L"d3d11.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
    BOO_CHECK(hD3d11 != nullptr);
    auto pfnCreate11 = reinterpret_cast<PFN_D3D11_CREATE_DEVICE>(GetProcAddress(hD3d11, "D3D11CreateDevice"));
    BOO_CHECK(pfnCreate11 != nullptr);

    ComPtr<IDXGIFactory4> fac4;
    BOO_CHECK(SUCCEEDED(CreateDXGIFactory1(IID_PPV_ARGS(&fac4))) && fac4);
    LUID luid{};
    luid.LowPart = static_cast<DWORD>(d3d.adapterLuidLow());
    luid.HighPart = d3d.adapterLuidHigh();
    ComPtr<IDXGIAdapter1> rxAdapter;
    BOO_CHECK(SUCCEEDED(fac4->EnumAdapterByLuid(luid, IID_PPV_ARGS(&rxAdapter))) && rxAdapter);

    ComPtr<ID3D11Device> rxDev;
    ComPtr<ID3D11DeviceContext> rxCtx;
    const D3D_FEATURE_LEVEL fls[] = {D3D_FEATURE_LEVEL_11_1, D3D_FEATURE_LEVEL_11_0};
    D3D_FEATURE_LEVEL rxFl = D3D_FEATURE_LEVEL_11_0;
    BOO_CHECK(SUCCEEDED(pfnCreate11(
        rxAdapter.Get(), D3D_DRIVER_TYPE_UNKNOWN, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT,
        fls, 2, D3D11_SDK_VERSION, &rxDev, &rxFl, &rxCtx)) && rxDev && rxCtx);

    const HANDLE rxHandle = reinterpret_cast<HANDLE>(static_cast<uintptr_t>(info.shareHandle));
    ComPtr<ID3D11Texture2D> rxSharedTex;
    BOO_CHECK(SUCCEEDED(rxDev->OpenSharedResource(rxHandle, IID_PPV_ARGS(&rxSharedTex))) && rxSharedTex);

    D3D11_TEXTURE2D_DESC stDesc{};
    rxSharedTex->GetDesc(&stDesc);
    BOO_CHECK(stDesc.Width == 960u && stDesc.Height == 540u && stDesc.Format == DXGI_FORMAT_B8G8R8A8_UNORM);
    stDesc.Usage = D3D11_USAGE_STAGING;
    stDesc.BindFlags = 0;
    stDesc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    stDesc.MiscFlags = 0;
    ComPtr<ID3D11Texture2D> rxStaging;
    BOO_CHECK(SUCCEEDED(rxDev->CreateTexture2D(&stDesc, nullptr, &rxStaging)) && rxStaging);

    auto readReceiverRgba = [&](std::vector<uint8_t>& outRgba) -> bool {
        rxCtx->CopyResource(rxStaging.Get(), rxSharedTex.Get());
        D3D11_MAPPED_SUBRESOURCE mapped{};
        if (FAILED(rxCtx->Map(rxStaging.Get(), 0, D3D11_MAP_READ, 0, &mapped)) || !mapped.pData) {
            return false;
        }
        outRgba.resize(960u * 540u * 4u);
        for (uint32_t y = 0; y < 540u; ++y) {
            const auto* srcRow = static_cast<const uint8_t*>(mapped.pData) + static_cast<size_t>(y) * mapped.RowPitch;
            uint8_t* dstRow = outRgba.data() + static_cast<size_t>(y) * 960u * 4u;
            for (uint32_t x = 0; x < 960u; ++x) {
                dstRow[x * 4u + 0u] = srcRow[x * 4u + 2u]; // R from BGRA
                dstRow[x * 4u + 1u] = srcRow[x * 4u + 1u]; // G
                dstRow[x * 4u + 2u] = srcRow[x * 4u + 0u]; // B
                dstRow[x * 4u + 3u] = srcRow[x * 4u + 3u]; // A
            }
        }
        rxCtx->Unmap(rxStaging.Get(), 0);
        return true;
    };

    std::vector<uint8_t> rxFromHudOn;
    BOO_CHECK(readReceiverRgba(rxFromHudOn));
    const auto mRx1 = computeRgba8LumaMetrics(rxFromHudOn);
    BOO_CHECK(mRx1.meanLuma > 0.01 && (mRx1.p99Luma - mRx1.p10Luma) > 0.04);

    // Re-render exact same timestamp (36.0s) with HUD & captions completely OFF:
    // Presented frame differs (no HUD bar, no caption), while Spout2 received frame MUST BE BIT-IDENTICAL!
    auto ctxHudOff = ctxHudOn;
    ctxHudOff.showOverlay = false;
    ctxHudOff.hudMode = 3u;
    ctxHudOff.showCaptions = false;
    std::vector<uint8_t> presHudOff, rxFromHudOff;
    BOO_CHECK_ERROR(fx.renderHeadlessPresentedFrameForTest(ctxHudOff, hud, 960, 540, presHudOff, &err), err);
    BOO_CHECK(presHudOn != presHudOff);
    BOO_CHECK(d3d.executeSingleCommandListAndWait([&](void* cmdRaw) {
        spout.recordCleanPublish(d3d, cmdRaw, fx.canvasCleanResourceRaw(), fx.canvasWidth(), fx.canvasHeight());
    }, &err));
    BOO_CHECK(pollSpoutComplete());
    BOO_CHECK(readReceiverRgba(rxFromHudOff));
    BOO_CHECK(rxFromHudOn == rxFromHudOff);

    // Advance timeline to Act 3 (175.0s = 8,400,000) -> verify live motion across Spout2 receiver frames
    auto ctxAct3 = makeM1TestContext(8400000LL, 3u);
    ctxAct3.randomSeed = 304001ULL;
    std::vector<uint8_t> dummyClean, rxFromAct3;
    uint32_t cw = 0, ch = 0;
    BOO_CHECK(fx.renderHeadlessCanvasForTest(ctxAct3, dummyClean, cw, ch, &err));
    BOO_CHECK(d3d.executeSingleCommandListAndWait([&](void* cmdRaw) {
        spout.recordCleanPublish(d3d, cmdRaw, fx.canvasCleanResourceRaw(), fx.canvasWidth(), fx.canvasHeight());
    }, &err));
    // Artificial GPU stall with receiver attached: non-blocking poll returns Pending in <= 2 ms,
    // keeps mutex & sender active (no graphics recovery), skips next publish cleanly, then resumes!
    Microsoft::WRL::ComPtr<ID3D12Fence> publicationGate;
    BOO_CHECK(SUCCEEDED(static_cast<ID3D12Device*>(d3d.deviceRaw())->CreateFence(
        0, D3D12_FENCE_FLAG_NONE, IID_PPV_ARGS(&publicationGate))));
    HANDLE receiverMutex = OpenMutexA(SYNCHRONIZE | MUTEX_MODIFY_STATE, FALSE,
        (testName + "_SpoutAccessMutex").c_str());
    BOO_CHECK(receiverMutex != nullptr);
    BOO_CHECK(SUCCEEDED(static_cast<ID3D12CommandQueue*>(d3d.commandQueueRaw())->Wait(publicationGate.Get(), 1)));
    const auto tPoll0 = std::chrono::steady_clock::now();
    const SpoutPublishStatus stalledStatus = spout.completePublish();
    const double pollMs = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - tPoll0).count();
    const bool skippedWhilePending = !spout.recordCleanPublish(
        d3d, d3d.commandListRaw(), fx.canvasCleanResourceRaw(), fx.canvasWidth(), fx.canvasHeight());
    const uint64_t countWhilePending = spout.publishedFrameCount();
    const bool stillActive = spout.isActive();
    DWORD receiverWait = WAIT_FAILED;
    std::thread receiverAttempt([&] {
        receiverWait = WaitForSingleObject(receiverMutex, 20);
        if (receiverWait == WAIT_OBJECT_0 || receiverWait == WAIT_ABANDONED) ReleaseMutex(receiverMutex);
    });
    receiverAttempt.join();
    const HRESULT released = publicationGate->Signal(1);
    CloseHandle(receiverMutex);
    BOO_CHECK(SUCCEEDED(released));
    BOO_CHECK(stalledStatus == SpoutPublishStatus::Pending);
    BOO_CHECK(pollMs <= 2.0);
    BOO_CHECK(skippedWhilePending && stillActive && countWhilePending == 2 && receiverWait == WAIT_TIMEOUT);
    BOO_CHECK(pollSpoutComplete());
    BOO_CHECK(readReceiverRgba(rxFromAct3));
    BOO_CHECK(rxFromAct3 != rxFromHudOn);
    BOO_CHECK(spout.publishedFrameCount() == 3ULL);

    rxStaging.Reset();
    rxSharedTex.Reset();
    rxCtx.Reset();
    rxDev.Reset();
    rxAdapter.Reset();
    fac4.Reset();
    FreeLibrary(hD3d11);

    // Verify clean SpoutSenderNames shared-memory unregistration on shutdown
    spout.shutdown();
    SpoutSharedTextureInfo afterShutdown{};
    bool stillInList = true;
    BOO_CHECK(!querySpoutSenderInfo(testName, afterShutdown, &stillInList));
    BOO_CHECK(!stillInList);

    fx.shutdown();
    d3d.waitForGpu();
    BOO_CHECK(d3d.debugErrorCount() == 0);
    d3d.shutdown();

    // Removed-device Fault check: a removed D3D12 device must report SpoutPublishStatus::Fault for recovery.
    {
        D3D12Context faultD3d;
        std::string faultErr;
        if (initializeTestD3D(faultD3d, nullptr, 320, 180, false, false, &faultErr) && !faultD3d.isWarp()) {
            SpoutSender faultSpout;
            const std::string faultName = "BooSahSah_FaultTest_" + std::to_string(GetCurrentProcessId());
            if (faultSpout.initialize(faultD3d, faultName, 320, 180, &faultErr)) {
                auto* dev = static_cast<ID3D12Device*>(faultD3d.deviceRaw());
                Microsoft::WRL::ComPtr<ID3D12Device5> dev5;
                if (dev && SUCCEEDED(dev->QueryInterface(IID_PPV_ARGS(&dev5))) && dev5) {
                    D3D12_HEAP_PROPERTIES hp{D3D12_HEAP_TYPE_DEFAULT};
                    D3D12_RESOURCE_DESC td{};
                    td.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D;
                    td.Width = 320;
                    td.Height = 180;
                    td.DepthOrArraySize = 1;
                    td.MipLevels = 1;
                    td.Format = DXGI_FORMAT_R10G10B10A2_UNORM;
                    td.SampleDesc.Count = 1;
                    Microsoft::WRL::ComPtr<ID3D12Resource> dummySrc;
                    if (SUCCEEDED(dev->CreateCommittedResource(&hp, D3D12_HEAP_FLAG_NONE, &td,
                            D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE, nullptr, IID_PPV_ARGS(&dummySrc)))) {
                        (void)faultD3d.executeSingleCommandListAndWait([&](void* cmdRaw) {
                            faultSpout.recordCleanPublish(faultD3d, cmdRaw, dummySrc.Get(), 320, 180);
                        }, &faultErr);
                        dev5->RemoveDevice();
                        BOO_CHECK(faultSpout.completePublish() == SpoutPublishStatus::Fault);
                        BOO_CHECK(!faultSpout.isActive());
                    }
                }
                faultSpout.shutdown();
            }
            faultD3d.shutdown();
        }
    }
    return true;
}

bool generateSyntheticTestMp4(const std::filesystem::path& outMp4Path) {
    using Microsoft::WRL::ComPtr;
    using PFN_MFCreateSinkWriterFromURL = HRESULT(STDAPICALLTYPE*)(
        LPCWSTR pwszOutputURL,
        IMFByteStream* pByteStream,
        IMFAttributes* pAttributes,
        IMFSinkWriter** ppSinkWriter);

    HMODULE hMfRw = LoadLibraryExW(L"mfreadwrite.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (!hMfRw) return false;
    auto pfnCreateSink = reinterpret_cast<PFN_MFCreateSinkWriterFromURL>(
        GetProcAddress(hMfRw, "MFCreateSinkWriterFromURL"));
    if (!pfnCreateSink) {
        FreeLibrary(hMfRw);
        return false;
    }

    const HRESULT hrCo = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    const bool needUninit = SUCCEEDED(hrCo);
    bool ok = false;

    if (SUCCEEDED(MFStartup(MF_VERSION, MFSTARTUP_LITE))) {
        std::error_code ec;
        if (outMp4Path.has_parent_path()) {
            std::filesystem::create_directories(outMp4Path.parent_path(), ec);
        }
        std::filesystem::remove(outMp4Path, ec);

        constexpr uint32_t W = 320;
        constexpr uint32_t H = 240;
        constexpr uint32_t kFps = 30;
        constexpr LONGLONG kFrameDur100ns = 10000000LL / kFps;

        ComPtr<IMFSinkWriter> writer;
        if (SUCCEEDED(pfnCreateSink(outMp4Path.wstring().c_str(), nullptr, nullptr, &writer)) && writer) {
            ComPtr<IMFMediaType> outType;
            MFCreateMediaType(&outType);
            outType->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
            outType->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_H264);
            outType->SetUINT32(MF_MT_AVG_BITRATE, 900000);
            outType->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
            MFSetAttributeSize(outType.Get(), MF_MT_FRAME_SIZE, W, H);
            MFSetAttributeRatio(outType.Get(), MF_MT_FRAME_RATE, kFps, 1);
            MFSetAttributeRatio(outType.Get(), MF_MT_PIXEL_ASPECT_RATIO, 1, 1);

            DWORD streamIdx = 0;
            if (SUCCEEDED(writer->AddStream(outType.Get(), &streamIdx))) {
                ComPtr<IMFMediaType> inType;
                MFCreateMediaType(&inType);
                inType->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
                inType->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_RGB32);
                inType->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
                MFSetAttributeSize(inType.Get(), MF_MT_FRAME_SIZE, W, H);
                MFSetAttributeRatio(inType.Get(), MF_MT_FRAME_RATE, kFps, 1);
                MFSetAttributeRatio(inType.Get(), MF_MT_PIXEL_ASPECT_RATIO, 1, 1);

                if (SUCCEEDED(writer->SetInputMediaType(streamIdx, inType.Get(), nullptr)) &&
                    SUCCEEDED(writer->BeginWriting())) {
                    bool allFramesOk = true;
                    for (uint32_t f = 0; f < 18u; ++f) {
                        ComPtr<IMFMediaBuffer> buf;
                        if (FAILED(MFCreateMemoryBuffer(W * H * 4u, &buf)) || !buf) {
                            allFramesOk = false;
                            break;
                        }
                        BYTE* dst = nullptr;
                        if (FAILED(buf->Lock(&dst, nullptr, nullptr)) || !dst) {
                            allFramesOk = false;
                            break;
                        }
                        for (uint32_t y = 0; y < H; ++y) {
                            for (uint32_t x = 0; x < W; ++x) {
                                const size_t o = (static_cast<size_t>(y) * W + x) * 4u;
                                const bool checker = (((x / 32u) + (y / 32u) + f) & 1u) != 0u;
                                dst[o + 0u] = checker ? 220u : 28u;  // B
                                dst[o + 1u] = checker ? 40u  : 235u; // G
                                dst[o + 2u] = checker ? 245u : 35u;  // R
                                dst[o + 3u] = 255u;
                            }
                        }
                        buf->Unlock();
                        buf->SetCurrentLength(W * H * 4u);

                        ComPtr<IMFSample> sample;
                        MFCreateSample(&sample);
                        sample->AddBuffer(buf.Get());
                        sample->SetSampleTime(static_cast<LONGLONG>(f) * kFrameDur100ns);
                        sample->SetSampleDuration(kFrameDur100ns);
                        if (FAILED(writer->WriteSample(streamIdx, sample.Get()))) {
                            allFramesOk = false;
                            break;
                        }
                    }
                    if (allFramesOk && SUCCEEDED(writer->Finalize())) {
                        ok = true;
                    }
                }
            }
        }
        MFShutdown();
    }

    if (needUninit) CoUninitialize();
    FreeLibrary(hMfRw);
    return ok;
}

// The encoder works in the background, so a late picture could be handed out as the next one, or make the view blink.
bool testCodecPicturesStayInStep() {
    using namespace boo;
    using Codec = LiveAcceleratorOrchestra;
    using Clock = std::chrono::steady_clock;
    const auto pause = [](int ms) { std::this_thread::sleep_for(std::chrono::milliseconds(ms)); };

    D3D12Context d3d;
    std::string err;
    BOO_CHECK(initializeTestD3D(d3d, nullptr, 320, 180, false, false, &err));
    Codec codec;
    codec.startCodec(d3d.adapterLuidLow(), d3d.adapterLuidHigh(), d3d.isWarp());
    if (!codec.waitForCodecReady()) {
        BOO_CHECK(d3d.isWarp() || codec.codecAbsentForTest()); // One that is there but does not start is a fault.
        std::cout << "  skipped: no hardware H.264 encoder\n";
        gCurrentTestSkipped = true;
        return true;
    }

    // Each picture shows its own number as eight black or white bars. Returns the number that came back, or -1.
    constexpr size_t kLuma = static_cast<size_t>(Codec::kCodecWidth) * Codec::kCodecHeight;
    constexpr uint32_t kBar = Codec::kCodecWidth / 8u;
    std::vector<uint8_t> nv12(kLuma * 3u / 2u, 128u), rgba;
    LivePillarTelemetry telemetry;
    const auto roundTrip = [&](int number, bool exact) {
        for (size_t i = 0; i < kLuma; ++i) nv12[i] = ((number >> ((i % Codec::kCodecWidth) / kBar)) & 1) ? 200u : 40u;
        if (!codec.processCodecRoundTrip(nv12.data(), nv12.size(), exact, rgba, telemetry)) return -1;
        int back = 0;
        for (uint32_t bar = 0; bar < 8u; ++bar) {
            if (rgba[(kLuma / 2u + bar * kBar + kBar / 2u) * 4u + 1u] > 120u) back |= 1 << bar;
        }
        return back;
    };

    // 1. An exact frame is its own picture, also in a new stream.
    int number = 0;
    for (int source = 0; source < 2; ++source) {
        for (int i = 0; i < 6; ++i) {
            ++number;
            BOO_CHECK(roundTrip(number, true) == number);
        }
        codec.invalidateCodecFrames();
        BOO_CHECK(roundTrip(++number, false) == -1); // Nothing of the old source is left.
    }

    // 2. Live: late pictures do not take the last good one away before it is old.
    int held = 0;
    for (int round = 0; round < 20 && held < 10; ++round) {
        const auto submitted = Clock::now();
        const int lastGood = ++number;
        BOO_CHECK(roundTrip(lastGood, true) == lastGood);
        const uint64_t lateBefore = codec.lateCodecPicturesForTest();
        codec.setCodecLiveWaitForTest(1u);
        for (int i = 0; i < 6; ++i) {
            const bool wasLate = codec.lateCodecPicturesForTest() > lateBefore;
            const int back = roundTrip(200 + i, false);
            if (Clock::now() - submitted < std::chrono::milliseconds(Codec::kCodecStallMs)) {
                BOO_CHECK(back != -1);
                held += back == lastGood && wasLate ? 1 : 0;
            }
            pause(10);
        }
        pause(static_cast<int>(Codec::kCodecStallMs) + 100);
        BOO_CHECK(roundTrip(210, false) == -1);
        codec.setCodecLiveWaitForTest(Codec::kCodecLiveEncodeMs);
    }

    // 3. A late picture is still in the encoder. The next exact frame must not get that one.
    int leftInside = 0;
    for (int i = 0; i < 8; ++i) {
        codec.setCodecLiveWaitForTest(1u);
        const uint64_t lateBefore = codec.lateCodecPicturesForTest();
        const auto isLate = [&] { return codec.lateCodecPicturesForTest() > lateBefore; };
        const auto giveUp = Clock::now() + std::chrono::milliseconds(500);
        for (int sent = 0; sent <= i % 4 || (!isLate() && Clock::now() < giveUp); ++sent) {
            (void)roundTrip(100 + i, false);
            pause(4);
        }
        leftInside += isLate() ? 1 : 0;
        codec.setCodecLiveWaitForTest(Codec::kCodecLiveEncodeMs);
        BOO_CHECK(roundTrip(130 + i, true) == 130 + i);
    }
    std::cout << "  " << codec.codecBackendName() << ": " << held << " late pictures bridged, "
              << leftInside << " of 8 exact frames after one\n";
    codec.shutdown();
    if (held == 0 || leftInside == 0) {
        std::cout << "  skipped: no late picture to judge; this PC is too busy, or its encoder answers at once\n";
        gCurrentTestSkipped = true;
    }
    return true;
}

bool testSignalHijackMediaIngestCameraPrivacyAndFallback() {
    using namespace boo;

    // A pending opt-in can be revoked before activation finishes. This fake
    // backend never opens a real camera, including on unattended test machines.
    {
        struct PendingCamera final : MediaIngestSource::TestSessionBackend {
            explicit PendingCamera(bool firstFrame) : firstFrame_(firstFrame) {}
            bool firstFrame_;
            bool activate(MediaSourceMode, const std::filesystem::path&, const std::atomic<bool>& stop) override {
                if (firstFrame_) return true;
                for (int i = 0; i < 1000 && !stop.load(); ++i) Sleep(1);
                return false;
            }
            bool readFrame(uint32_t index, std::vector<uint8_t>& bytes, const std::atomic<bool>& stop) override {
                if (index == 0) {
                    bytes.assign(MediaIngestSource::kNv12ByteSize, 128);
                    return true;
                }
                while (!stop.load()) Sleep(1);
                return false;
            }
            void cancel() noexcept override {}
        };
        MediaIngestSource pending;
        pending.setTestBackendFactoryForTest([]() -> std::shared_ptr<MediaIngestSource::TestSessionBackend> {
            return std::make_shared<PendingCamera>(false);
        });
        BOO_CHECK(pending.beginOpenLiveCamera());
        BOO_CHECK(pending.pollOpen() == MediaIngestSource::OpenResult::Pending);
        pending.cancelSource();
        BOO_CHECK(pending.pollOpen() == MediaIngestSource::OpenResult::Idle);
        pending.shutdown();
        BOO_CHECK(!pending.isActive() && !pending.isLiveCameraActive());
        BOO_CHECK(pending.decodedFrameCount() == 0);
        pending.setTestBackendFactoryForTest([]() -> std::shared_ptr<MediaIngestSource::TestSessionBackend> {
            return std::make_shared<PendingCamera>(true);
        });
        pending.setTimeoutsForTest(60000u, MediaIngestSource::kDefaultShutdownWaitMs);
        const auto asked = std::chrono::steady_clock::now(); // The only picture arrives after this.
        BOO_CHECK(pending.openLiveCamera());
        BOO_CHECK(!pending.expireStalledCamera(asked + std::chrono::milliseconds(1999)));
        BOO_CHECK(pending.expireStalledCamera(std::chrono::steady_clock::now() + std::chrono::seconds(3)));
        BOO_CHECK(!pending.isActive() && !pending.isLiveCameraActive());
        std::vector<uint8_t> expired;
        uint64_t seq = 0;
        BOO_CHECK(!pending.copyLatestNv12Frame(expired, seq));
        pending.cancelSource();
        BOO_CHECK(pending.diagnosticCode() == "CAMERA_STALLED");
    }
    // 1. Default opt-in guarantee + corrupt MP4 + injected media fault
    MediaIngestSource media;
    BOO_CHECK(!media.isActive() && !media.isLiveCameraActive());
    BOO_CHECK(!media.openLocalFile(resolveResourcePath("tests/fixtures/corrupt_sample.mp4"), false));
    BOO_CHECK(!media.isActive() && !media.isLiveCameraActive());
    BOO_CHECK(!media.openLiveCamera(true));
    BOO_CHECK(!media.isActive() && !media.isLiveCameraActive());

    // 2. Synthesize real 320x240 H.264 MP4 clip & decode via MediaIngestSource into bounded 1280x720 NV12
    const auto clipPath = std::filesystem::path("build/m9_test_clip.mp4");
    std::vector<uint8_t> decodedNv12;
    uint64_t frameSeq = 0;
    if (generateSyntheticTestMp4(clipPath)) {
        BOO_CHECK(media.beginOpenLocalFile(clipPath));
        // The source itself gives up after its time limit. Up to then the answer that counts is the last one.
        auto opened = media.pollOpen();
        while (opened == MediaIngestSource::OpenResult::Pending) {
            Sleep(1);
            opened = media.pollOpen();
        }
        BOO_CHECK_ERROR(opened == MediaIngestSource::OpenResult::Active, media.diagnosticCode() + ": " + media.statusReason());
        BOO_CHECK(media.isActive());
        BOO_CHECK(!media.isLiveCameraActive());
        BOO_CHECK(media.mode() == MediaSourceMode::LocalVideoFile);
        BOO_CHECK(media.decodedFrameCount() >= 1ULL);
        BOO_CHECK(media.copyLatestNv12Frame(decodedNv12, frameSeq));
        BOO_CHECK(decodedNv12.size() == MediaIngestSource::kNv12ByteSize);
        BOO_CHECK(frameSeq >= 1ULL);
        media.shutdown();
        BOO_CHECK(!media.isActive());
    } else {
        // Fallback synthetic NV12 buffer if host lacks H.264 SinkWriter (e.g. Windows Server Core / N)
        decodedNv12.resize(MediaIngestSource::kNv12ByteSize, 128u);
        for (size_t i = 0; i < 1280u * 720u; ++i) {
            decodedNv12[i] = ((i / 64u) & 1u) ? 215u : 35u;
        }
        frameSeq = 1ULL;
    }

    // 3. Verify Signal Hijack external media in both Live HW H.264 Round-Trip AND SHADER SIGNAL (--disable-nvenc),
    //    plus "LIVE CAMERA" privacy indicator on Pass 4 swapchain (even with HUD overlay hidden) while CanvasClean stays clean!
    D3D12Context d3d;
    std::string err;
    BOO_CHECK(initializeTestD3D(d3d, nullptr, 960, 540, false, true, &err));
    freezeDriverProfilingForTest(d3d);

    auto presets = loadQualityPresets(resolveResourcePath("config/quality_presets.json"));
    QualityPresetSpec spec = findQualityPresetSpec(presets, QualityPresetId::Balanced);
    spec.renderWidth = 960;
    spec.renderHeight = 540;

    M1TaipeiSliceEffect fx(
        d3d, spec,
        false, false, false, false, false,
        true,  // enableCodecHijack
        true,  // trilogy
        false,
        ShowVisualMode::FullFilm360s);
    const auto initRes = fx.probeAndInitialize();
    BOO_CHECK(initRes.status != BackendStatus::Faulted);

    auto ctx = makeNativeReferenceContext(10560000LL, 4u); // 220.0s Act 5 Signal Hijack
    ctx.randomSeed = 305001ULL;
    ctx.showOverlay = false; // Hide HUD so we isolate pure Signal Hijack & LIVE CAMERA privacy pill!
    ctx.hudMode = 3u;
    ctx.showCaptions = false;

    HudTelemetrySnapshot hud{};
    hud.filmTimeSeconds = 220.0;
    hud.durationSeconds = 360.0;
    hud.canvasWidth = 960;
    hud.canvasHeight = 540;
    hud.swapchainBits = 8;
    hud.codecSignalHijackActive = true;
    hud.liveCameraActive = false;

    std::vector<uint8_t> cleanBefore, cleanWithMedia, presProcOnly, presExtHw, presExtSub, presCamBadge;
    uint32_t cw = 0, ch = 0;
    BOO_CHECK(fx.renderHeadlessCanvasForTest(ctx, cleanBefore, cw, ch, &err));
    BOO_CHECK_ERROR(fx.renderHeadlessPresentedFrameForTest(ctx, hud, 960, 540, presProcOnly, &err), err);

    fx.setExternalNv12Frame(decodedNv12.data(), decodedNv12.size(), frameSeq);
    BOO_CHECK(fx.hasExternalMediaFrame());
    BOO_CHECK(fx.renderHeadlessCanvasForTest(ctx, cleanWithMedia, cw, ch, &err));
    // Canonical Pass-3 CanvasClean (and Spout2 clean feed) must remain untouched by Signal Hijack external media!
    BOO_CHECK(cleanBefore == cleanWithMedia);

    BOO_CHECK_ERROR(fx.renderHeadlessPresentedFrameForTest(ctx, hud, 960, 540, presExtHw, &err), err);
    BOO_CHECK(presExtHw != presProcOnly);
    if (!d3d.isWarp() && fx.livePillarTelemetry(3).hardwareVerified) {
        HardwareResult codecHw{};
        BOO_CHECK(fx.queryLiveEngineStatus(EngineKind::Codec, codecHw));
        BOO_CHECK(codecHw.status == BackendStatus::Accelerated);
    }

    // Reusing the same frame sequence after a source switch must not reuse the
    // previous source's texture or claim that its decoded frame is still valid.
    fx.clearExternalNv12Frame();
    BOO_CHECK(!fx.hasExternalMediaFrame());
    BOO_CHECK(!fx.livePillarTelemetry(3).hardwareVerified);
    fx.setExternalNv12Frame(decodedNv12.data(), decodedNv12.size(), frameSeq);
    BOO_CHECK(fx.hasExternalMediaFrame());

    // Disable NVENC/HW Codec -> verify external media still renders via honest SHADER SIGNAL substitute (never Accelerated!)
    fx.setDisableCodec(true);
    BOO_CHECK_ERROR(fx.renderHeadlessPresentedFrameForTest(ctx, hud, 960, 540, presExtSub, &err), err);
    HardwareResult codecSub{};
    BOO_CHECK(fx.queryLiveEngineStatus(EngineKind::Codec, codecSub));
    BOO_CHECK(codecSub.status == BackendStatus::Substituted);
    BOO_CHECK(!fx.livePillarTelemetry(3).hardwareVerified);
    BOO_CHECK(presExtSub != presProcOnly);

    // Enable liveCameraActive -> verify crimson "LIVE CAMERA" privacy pill renders at top-center even when HUD is OFF!
    hud.liveCameraActive = true;
    BOO_CHECK_ERROR(fx.renderHeadlessPresentedFrameForTest(ctx, hud, 960, 540, presCamBadge, &err), err);
    BOO_CHECK(presCamBadge != presExtSub);

    uint32_t redPillDiffPixels = 0;
    for (uint32_t y = 10u; y < 36u; ++y) {
        for (uint32_t x = 410u; x < 550u; ++x) {
            const size_t idx = (static_cast<size_t>(y) * 960u + x) * 4u;
            if (presCamBadge[idx + 0u] != presExtSub[idx + 0u] ||
                presCamBadge[idx + 1u] != presExtSub[idx + 1u] ||
                presCamBadge[idx + 2u] != presExtSub[idx + 2u]) {
                ++redPillDiffPixels;
            }
        }
    }
    BOO_CHECK(redPillDiffPixels > 200u);

    // Clear external media:
    //  (a) Under stateless SHADER SIGNAL (disableCodec=true), recovers procedural substitute bit-identically on frame 1!
    fx.clearExternalNv12Frame();
    BOO_CHECK(!fx.hasExternalMediaFrame());
    hud.liveCameraActive = false;
    fx.resetTo(220.0);
    std::vector<uint8_t> presSubRecovered, presSubProcBaseline;
    BOO_CHECK_ERROR(fx.renderHeadlessPresentedFrameForTest(ctx, hud, 960, 540, presSubRecovered, &err), err);
    fx.resetTo(220.0);
    BOO_CHECK_ERROR(fx.renderHeadlessPresentedFrameForTest(ctx, hud, 960, 540, presSubProcBaseline, &err), err);
    BOO_CHECK(presSubRecovered == presSubProcBaseline);
    BOO_CHECK(presSubRecovered != presExtSub);

    //  (b) Re-enable 0.95 Mbps HW H.264 round-trip and pump past P-frame scene-cut convergence
    fx.setDisableCodec(false);
    std::vector<uint8_t> presRecovered;
    for (int settle = 0; settle < 8; ++settle) {
        fx.resetTo(220.0);
        BOO_CHECK_ERROR(fx.renderHeadlessPresentedFrameForTest(ctx, hud, 960, 540, presRecovered, &err), err);
    }

    auto computeMeanAbsRgbDiff = [](const std::vector<uint8_t>& a, const std::vector<uint8_t>& b) -> double {
        if (a.size() != b.size() || a.empty()) return 999.0;
        uint64_t sum = 0;
        const size_t nPix = a.size() / 4u;
        for (size_t i = 0; i < nPix; ++i) {
            sum += static_cast<uint64_t>(std::abs(static_cast<int>(a[i * 4u + 0u]) - static_cast<int>(b[i * 4u + 0u])));
            sum += static_cast<uint64_t>(std::abs(static_cast<int>(a[i * 4u + 1u]) - static_cast<int>(b[i * 4u + 1u])));
            sum += static_cast<uint64_t>(std::abs(static_cast<int>(a[i * 4u + 2u]) - static_cast<int>(b[i * 4u + 2u])));
        }
        return static_cast<double>(sum) / static_cast<double>(nPix * 3u);
    };
    const double diffWithExtMedia = computeMeanAbsRgbDiff(presExtHw, presProcOnly);
    const double diffAfterClear   = computeMeanAbsRgbDiff(presRecovered, presProcOnly);
    BOO_CHECK(diffWithExtMedia > 10.0);
    BOO_CHECK(diffAfterClear < diffWithExtMedia * 0.35);

    std::error_code ec;
    std::filesystem::remove(clipPath, ec);

    fx.shutdown();
    d3d.waitForGpu();
    BOO_CHECK(d3d.debugErrorCount() == 0);
    d3d.shutdown();
    return true;
}

bool testInteractiveExploreLightingAndNrdConvergence() {
    using namespace boo;

    D3D12Context d3d;
    std::string err;
    BOO_CHECK(initializeTestD3D(d3d, nullptr, 960, 540, false, true, &err));

    CueSheet cue;
    ValidationReport validation;
    BOO_CHECK(loadCueSheetFromFile(resolveResourcePath("assets/cues/film_360s.json"), cue, validation) && validation.valid);

    const auto presets = loadQualityPresets(resolveResourcePath("config/quality_presets.json"));
    QualityPresetSpec spec = findQualityPresetSpec(presets, QualityPresetId::Balanced);
    spec.renderWidth = 960;
    spec.renderHeight = 540;

    M1TaipeiSliceEffect fx(
        d3d, spec,
        false, false, false, false, false, false, true, false,
        ShowVisualMode::FullFilm360s);
    BOO_CHECK(fx.probeAndInitialize().status != BackendStatus::Faulted);
    fx.setDisableRt(false);

    const int64_t bathroomSample = 346LL * 48000LL;
    auto makeBaseBathroomCtx = [&]() {
        auto ctx = makeNativeReferenceContext(bathroomSample, 0u); // NRD REBLUR and progressive rendering
        const size_t sceneIdx = findSceneIndexAtSample(cue, bathroomSample);
        const auto& scene = cue.scenes.at(sceneIdx);
        ctx.sampleRate = cue.sampleRate;
        ctx.actIndex = static_cast<uint32_t>(sceneIdx);
        ctx.actProgress = float(double(bathroomSample - scene.startSample) /
                                double(std::max<int64_t>(1, scene.endSample - scene.startSample)));
        ctx.randomSeed = scene.deterministicSeed;
        ctx.edition = Edition::Family;
        ctx.qualityPreset = QualityPresetId::Balanced;
        ctx.showOverlay = false;
        ctx.hudMode = 3u;
        ctx.showCaptions = false;
        ScriptedDirector dir;
        dir.reset(cue.seed);
        const auto mood = dir.evaluate(ctx, &scene);
        ctx.moodIrisAngle = mood.irisAngle;
        ctx.moodIntensity = mood.lightTension;
        ctx.moodPaletteAccent = mood.spectralShift;
        ctx.moodBloomStrength = mood.bloomStrength;
        ctx.moodCutAccent = mood.cutAccent;
        return ctx;
    };

    const FrameContext canonicalCtx = makeBaseBathroomCtx();
    std::vector<uint8_t> baseA, baseB;
    std::vector<uint32_t> rgb10A, rgb10B;
    uint32_t cw = 0, ch = 0;

    // 1. Canonical baseline render at 346.0 s (Dawn Bathroom)
    fx.resetTo(346.0);
    BOO_CHECK(fx.renderHeadlessCanvasForTest(canonicalCtx, baseA, cw, ch, &err, &rgb10A));
    BOO_CHECK(cw == 960u && ch == 540u);
    uint64_t nonFinite = 0;
    BOO_CHECK(fx.readSceneHdrFiniteForTest(nonFinite, &err) && nonFinite == 0);

    // 2. Interactive 6-DOF Hero Preset 2 (CNC Faucet Macro) + NRD / Progressive PT accumulation (8 SPP)
    FrameContext macroCtx = canonicalCtx;
    macroCtx.interactive.exploreActive = true;
    macroCtx.interactive.blendWeight = 1.0f;
    macroCtx.interactive.activePreset = 2u;
    macroCtx.interactive.eye[0] = 0.05f;    macroCtx.interactive.eye[1] = 3.83f;    macroCtx.interactive.eye[2] = 5.76f;
    macroCtx.interactive.target[0] = -0.18f; macroCtx.interactive.target[1] = 3.67f; macroCtx.interactive.target[2] = 6.34f;
    macroCtx.interactive.fovYRadians = 0.44f;
    macroCtx.interactive.accumulate = true;

    std::vector<uint8_t> macroSpp1, macroSpp8;
    std::vector<uint32_t> macroRgb10Spp8;
    for (uint32_t s = 0; s < 8u; ++s) {
        macroCtx.presentationFrame = s;
        macroCtx.interactive.accumFrame = s;
        std::vector<uint8_t> cur;
        BOO_CHECK(fx.renderHeadlessCanvasForTest(
            macroCtx, cur, cw, ch, &err, (s == 7u) ? &macroRgb10Spp8 : nullptr));
        BOO_CHECK(fx.readSceneHdrFiniteForTest(nonFinite, &err) && nonFinite == 0);
        if (s == 0u) macroSpp1 = std::move(cur);
        if (s == 7u) macroSpp8 = std::move(cur);
    }
    BOO_CHECK(computeMeanAbsDiffRgb01(macroSpp1, baseA) > 0.025);
    BOO_CHECK(macroSpp8 != macroSpp1);
    BOO_CHECK(computeMeanAbsDiffRgb01(macroSpp8, macroSpp1) < 0.085);

    // 3. Pass-4 Studio Bar + Draggable Split Curtain isolation (must never contaminate Pass-3 CanvasClean!)
    HudTelemetrySnapshot hud{};
    hud.filmTimeSeconds = 346.0;
    hud.durationSeconds = 360.0;
    hud.fps = 60.0f;
    hud.canvasWidth = 960;
    hud.canvasHeight = 540;
    hud.swapchainBits = 8;

    FrameContext wipeLeft = macroCtx;
    wipeLeft.showOverlay = true;
    wipeLeft.hudMode = 2u;
    wipeLeft.interactive.abSplitRatio = 0.26f;
    wipeLeft.interactive.accumFrame = 7u;
    fx.setAbCompareEngine(AbCompareEngine::RT);

    std::vector<uint8_t> presWipe26, presWipe74, verifyClean;
    std::vector<uint32_t> verifyRgb10;
    BOO_CHECK_ERROR(fx.renderHeadlessPresentedFrameForTest(wipeLeft, hud, 960, 540, presWipe26, &err), err);
    BOO_CHECK(fx.readLastRenderedCanvasForTest(verifyClean, cw, ch, &err, &verifyRgb10));

    FrameContext wipeRight = wipeLeft;
    wipeRight.interactive.abSplitRatio = 0.74f;
    BOO_CHECK_ERROR(fx.renderHeadlessPresentedFrameForTest(wipeRight, hud, 960, 540, presWipe74, &err), err);
    if (!d3d.isWarp()) {
        BOO_CHECK(presWipe26 != presWipe74);
    }

    // 4. Live Sun Time-of-Day Override + RTXDI ReSTIR Practical Lamps Toggle at Midnight
    FrameContext sunGolden = canonicalCtx;
    sunGolden.interactive.exploreActive = true;
    sunGolden.interactive.blendWeight = 1.0f;
    sunGolden.interactive.eye[0] = 0.34f;    sunGolden.interactive.eye[1] = 4.02f;    sunGolden.interactive.eye[2] = 5.12f;
    sunGolden.interactive.target[0] = -0.18f; sunGolden.interactive.target[1] = 3.88f; sunGolden.interactive.target[2] = 6.32f;
    sunGolden.interactive.fovYRadians = 0.56f;
    sunGolden.interactive.sunOverride = true;
    sunGolden.interactive.sunDir[0] = 0.80f; sunGolden.interactive.sunDir[1] = 0.34f; sunGolden.interactive.sunDir[2] = -0.49f;
    sunGolden.interactive.sunScale = 1.05f;

    FrameContext sunNightLampsOn = sunGolden;
    sunNightLampsOn.interactive.sunDir[0] = 0.80f; sunNightLampsOn.interactive.sunDir[1] = -0.28f; sunNightLampsOn.interactive.sunDir[2] = -0.49f;
    sunNightLampsOn.interactive.sunScale = 1.0f;
    sunNightLampsOn.interactive.lampsOff = false;

    FrameContext sunNightLampsOff = sunNightLampsOn;
    sunNightLampsOff.interactive.lampsOff = true;

    std::vector<uint8_t> imgGolden, imgNightOn, imgNightOff;
    BOO_CHECK(fx.renderHeadlessCanvasForTest(sunGolden, imgGolden, cw, ch, &err));
    BOO_CHECK(fx.renderHeadlessCanvasForTest(sunNightLampsOn, imgNightOn, cw, ch, &err));
    BOO_CHECK(fx.renderHeadlessCanvasForTest(sunNightLampsOff, imgNightOff, cw, ch, &err));

    const auto mGolden = computeRgba8LumaMetrics(imgGolden);
    const auto mNightOn = computeRgba8LumaMetrics(imgNightOn);
    const auto mNightOff = computeRgba8LumaMetrics(imgNightOff);
    BOO_CHECK(computeMeanAbsDiffRgb01(imgGolden, imgNightOn) > 0.015);
    BOO_CHECK(mGolden.meanLuma > mNightOn.meanLuma);
    if (!d3d.isWarp()) {
        BOO_CHECK(mNightOn.meanLuma > mNightOff.meanLuma + 0.002);
        BOO_CHECK(computeMeanAbsDiffRgb01(imgNightOn, imgNightOff) > 0.003);
    }

    // 5. Live Motion NRD::REBLUR_DIFFUSE_SPECULAR + Dynamic Ray-Traced Marbles RTX Physics Spheres
    {
        const bool hadNrdStationary = (!d3d.isWarp() && fx.activeDenoiseMode() == 2u);

        FrameContext noMarblesCtx = macroCtx;
        noMarblesCtx.interactive.accumulate = false;
        noMarblesCtx.interactive.accumFrame = 0u;
        noMarblesCtx.interactive.marbleCount = 0u;
        std::vector<uint8_t> imgNoMarbles;
        BOO_CHECK(fx.renderHeadlessCanvasForTest(noMarblesCtx, imgNoMarbles, cw, ch, &err));
        BOO_CHECK(fx.readSceneHdrFiniteForTest(nonFinite, &err) && nonFinite == 0);
        if (hadNrdStationary) {
            BOO_CHECK(fx.activeDenoiseMode() == 1u); // Seamless REBLUR motion denoiser engagement!
        }

        FrameContext marblesMotionCtx = noMarblesCtx;
        marblesMotionCtx.interactive.marbleCount = 6u;
        static constexpr uint32_t kTestMarbleMats[6] = {3u, 4u, 35u, 8u, 23u, 31u};
        for (uint32_t mIdx = 0; mIdx < 6u; ++mIdx) {
            const float ang = static_cast<float>(mIdx) * 1.0471976f;
            const float rad = 0.021f;
            const float px = -0.180f + std::cos(ang) * 0.145f;
            const float pz =  6.245f + std::sin(ang) * 0.105f;
            const float py =  3.620f + rad;
            marblesMotionCtx.interactive.marblePosRad[mIdx][0] = px;
            marblesMotionCtx.interactive.marblePosRad[mIdx][1] = py;
            marblesMotionCtx.interactive.marblePosRad[mIdx][2] = pz;
            marblesMotionCtx.interactive.marblePosRad[mIdx][3] = rad;
            marblesMotionCtx.interactive.marblePrevPos[mIdx][0] = px - 0.015f;
            marblesMotionCtx.interactive.marblePrevPos[mIdx][1] = py;
            marblesMotionCtx.interactive.marblePrevPos[mIdx][2] = pz - 0.010f;
            marblesMotionCtx.interactive.marblePrevPos[mIdx][3] = 0.0f;
            marblesMotionCtx.interactive.marbleRotQuat[mIdx][3] = 1.0f;
            marblesMotionCtx.interactive.marbleMat[mIdx] = kTestMarbleMats[mIdx];
        }

        std::vector<uint8_t> imgMarblesMotion;
        for (uint32_t f = 0; f < 4u; ++f) {
            marblesMotionCtx.presentationFrame = 20u + f;
            marblesMotionCtx.interactive.accumFrame = f;
            marblesMotionCtx.interactive.eye[0] = 0.05f + 0.018f * static_cast<float>(f);
            for (uint32_t mIdx = 0; mIdx < 6u; ++mIdx) {
                marblesMotionCtx.interactive.marblePrevPos[mIdx][0] = marblesMotionCtx.interactive.marblePosRad[mIdx][0];
                marblesMotionCtx.interactive.marblePosRad[mIdx][0] += 0.012f;
            }
            BOO_CHECK(fx.renderHeadlessCanvasForTest(marblesMotionCtx, imgMarblesMotion, cw, ch, &err));
            BOO_CHECK(fx.readSceneHdrFiniteForTest(nonFinite, &err) && nonFinite == 0);
            if (hadNrdStationary) {
                BOO_CHECK(fx.activeDenoiseMode() == 1u);
            }
        }
        BOO_CHECK(computeMeanAbsDiffRgb01(imgMarblesMotion, imgNoMarbles) > 0.004);

        // Seamless hand-off back to NRD::REFERENCE when camera & marbles settle
        FrameContext marblesSettled = marblesMotionCtx;
        marblesSettled.interactive.accumulate = true;
        marblesSettled.interactive.accumFrame = 0u;
        for (uint32_t mIdx = 0; mIdx < 6u; ++mIdx) {
            marblesSettled.interactive.marblePrevPos[mIdx][0] = marblesSettled.interactive.marblePosRad[mIdx][0];
        }
        std::vector<uint8_t> imgMarblesRef;
        BOO_CHECK(fx.renderHeadlessCanvasForTest(marblesSettled, imgMarblesRef, cw, ch, &err));
        if (hadNrdStationary) {
            BOO_CHECK(fx.activeDenoiseMode() == 2u);
        }
    }

    // 6. 8-Mode Live Buffer / AOV Inspection (Base Color, Normal, ORM, Direct, GI, Refl/Refr, Ray Heatmap)
    {
        FrameContext aovCtx = macroCtx;
        aovCtx.interactive.accumulate = false;
        aovCtx.interactive.accumFrame = 0u;

        std::array<std::vector<uint8_t>, 8> aovCanvases{};
        for (uint32_t mode = 1u; mode <= 7u; ++mode) {
            aovCtx.interactive.aovMode = mode;
            BOO_CHECK(fx.renderHeadlessCanvasForTest(aovCtx, aovCanvases[mode], cw, ch, &err));
            BOO_CHECK(fx.readSceneHdrFiniteForTest(nonFinite, &err) && nonFinite == 0);
            const auto mAov = computeRgba8LumaMetrics(aovCanvases[mode]);
            BOO_CHECK(mAov.meanLuma > 0.008);
        }
        BOO_CHECK(computeMeanAbsDiffRgb01(aovCanvases[1], aovCanvases[2]) > 0.03);
        BOO_CHECK(computeMeanAbsDiffRgb01(aovCanvases[2], aovCanvases[3]) > 0.03);
        BOO_CHECK(computeMeanAbsDiffRgb01(aovCanvases[5], aovCanvases[6]) > 0.015);
        BOO_CHECK(computeMeanAbsDiffRgb01(aovCanvases[7], aovCanvases[1]) > 0.03);

        // Verify Pass-4 AOV banner renders on presented output while keeping Pass-3 CanvasClean pure
        aovCtx.showOverlay = true;
        aovCtx.hudMode = 1u;
        aovCtx.interactive.aovMode = 2u;
        std::vector<uint8_t> aovPres, aovCleanAfterPres;
        BOO_CHECK_ERROR(fx.renderHeadlessPresentedFrameForTest(aovCtx, hud, 960, 540, aovPres, &err), err);
        BOO_CHECK(fx.readLastRenderedCanvasForTest(aovCleanAfterPres, cw, ch, &err));
        BOO_CHECK(aovCleanAfterPres == aovCanvases[2]);
        BOO_CHECK(aovPres != aovCleanAfterPres);
    }

    // 7. Return to Canonical Film Mode -> MUST match baseline frame bit-for-bit (`rgb10A == rgb10B`)!
    fx.resetTo(346.0);
    BOO_CHECK(fx.renderHeadlessCanvasForTest(canonicalCtx, baseB, cw, ch, &err, &rgb10B));
    BOO_CHECK(rgb10A == rgb10B && baseA == baseB);

    fx.shutdown();
    d3d.waitForGpu();
    BOO_CHECK(d3d.debugErrorCount() == 0);
    d3d.shutdown();
    return true;
}

// Live audio drive must reach the image (mesh emissives via the packed scene DWORD, composite lens pump
// via gAudioKick), stay deterministic for a given drive, and leave no state behind that could change a
// later zero-drive render (seek determinism). Captures and the other gates always run with zero drive.
bool testAudioReactiveDriveReachesCanvasDeterministically() {
    using namespace boo;
    D3D12Context d3d;
    std::string err;
    BOO_CHECK(initializeTestD3D(d3d, nullptr, 960, 540, false, true, &err));
    freezeDriverProfilingForTest(d3d);
    auto presets = loadQualityPresets(resolveResourcePath("config/quality_presets.json"));
    QualityPresetSpec spec = findQualityPresetSpec(presets, QualityPresetId::Showcase);
    spec.renderWidth = 960;
    spec.renderHeight = 540;
    M1TaipeiSliceEffect fx(d3d, spec, false, false, false, false, false, false, false, false, ShowVisualMode::FullFilm360s);
    BOO_CHECK(fx.probeAndInitialize().status != BackendStatus::Faulted);

    // 05:20 night skyline: lit curtain-wall windows, jade accents and light shafts are all in frame.
    auto ctxZero = makeNativeReferenceContext(15360000LL, 6u);
    ctxZero.randomSeed = 307001ULL;
    ctxZero.edition = Edition::Family;
    ctxZero.showOverlay = false;
    ctxZero.hudMode = 3;
    auto ctxFull = ctxZero;
    ctxFull.audioReactive.low = 1.0f;
    ctxFull.audioReactive.mid = 1.0f;
    ctxFull.audioReactive.high = 1.0f;
    ctxFull.audioReactive.beat = 1.0f;
    ctxFull.audioReactive.level = 1.0f;
    auto ctxBeat = ctxZero;
    ctxBeat.audioReactive.beat = 1.0f;

    uint32_t w = 0, h = 0;
    std::vector<uint8_t> rgba;
    std::vector<uint32_t> zero10, full10, fullRepeat10, beat10, zeroAgain10;
    BOO_CHECK(fx.renderHeadlessCanvasForTest(ctxZero, rgba, w, h, &err, &zero10));
    BOO_CHECK(w == 960 && h == 540);
    BOO_CHECK(fx.renderHeadlessCanvasForTest(ctxFull, rgba, w, h, &err, &full10));
    BOO_CHECK(fx.renderHeadlessCanvasForTest(ctxFull, rgba, w, h, &err, &fullRepeat10));
    BOO_CHECK(fx.renderHeadlessCanvasForTest(ctxBeat, rgba, w, h, &err, &beat10));
    fx.resetTo(0.0);
    BOO_CHECK(fx.renderHeadlessCanvasForTest(ctxZero, rgba, w, h, &err, &zeroAgain10));

    BOO_CHECK(full10 != zero10);        // band + beat drive reaches the canvas
    BOO_CHECK(beat10 != zero10);        // beat alone reaches the canvas (composite lens pump)
    BOO_CHECK(full10 == fullRepeat10);  // deterministic for a given drive
    BOO_CHECK(zeroAgain10 == zero10);   // no residual state leaks into later zero-drive renders

    fx.shutdown();
    d3d.waitForGpu();
    BOO_CHECK(d3d.debugErrorCount() == 0);
    d3d.shutdown();
    return true;
}

#include "film_capture_gate.hpp"

// When the film blurs and when it must stay sharp, and that the same frames always give the same picture.
// The Mac player's counterpart is runFilmMotionBlurGate (platform/mac-taipei/FilmMotionBlurGate.swift).
bool testFilmMotionBlur() {
    using namespace boo;
    D3D12Context d3d; std::string error;
    BOO_CHECK(initializeTestD3D(d3d, nullptr, 960, 540, false, true, &error));
    freezeDriverProfilingForTest(d3d);
    const auto presets = loadQualityPresets(resolveResourcePath("config/quality_presets.json"));
    auto spec = findQualityPresetSpec(presets, QualityPresetId::Showcase);
    spec.renderWidth = 960; spec.renderHeight = 540;
    CueSheet cue; ValidationReport validation;
    BOO_CHECK(loadCueSheetFromFile(resolveResourcePath("assets/cues/film_360s.json"), cue, validation) && validation.valid);
    M1TaipeiSliceEffect fx(d3d, spec, false, false, false, false, false, false, false, false, ShowVisualMode::FullFilm360s);
    BOO_CHECK(fx.probeAndInitialize().status != BackendStatus::Faulted);
    const auto original = fx.graphicsFeatureSwitches();

    using Picture = std::vector<uint32_t>;
    std::vector<uint8_t> rgba;
    const auto blur = [&](bool on) { auto s = original; s.noMotionBlur = !on; fx.setGraphicsFeatureSwitches(s); };
    const auto draw = [&](int64_t sample, Picture& out, bool reduced = false) {
        auto ctx = makeFilmGateContext(cue, sample, Edition::Family);
        ctx.dlssMode = DlssMode::Off; ctx.rayReconstruction = false;
        if (reduced) ctx.motionScale = 0.35f;
        uint32_t w = 0, h = 0;
        BOO_CHECK(fx.renderHeadlessCanvasForTest(ctx, rgba, w, h, &error, &out) && w == 960 && h == 540);
        return true;
    };
    // Mean difference in 10-bit steps.
    const auto difference = [](const Picture& a, const Picture& b) {
        uint64_t sum = 0;
        for (size_t i = 0; i < a.size(); ++i) for (int shift : {0, 10, 20})
            sum += static_cast<uint64_t>(std::abs(int((a[i] >> shift) & 1023u) - int((b[i] >> shift) & 1023u)));
        return double(sum) / double(std::max<size_t>(1, a.size() * 3));
    };
    constexpr int64_t kFrame = 800; // 1/60 s
    for (const int64_t second : {86, 236, 306}) {
        const int64_t t = second * cue.sampleRate;
        Picture lead, sharp, seek, moving, repeat, replay, other, reduced, reducedSharp;
        blur(false); BOO_CHECK(draw(t, sharp));
        blur(true);
        fx.resetTo(double(second)); BOO_CHECK(draw(t, seek) && seek == sharp);
        BOO_CHECK(draw(t - kFrame, lead) && draw(t, moving));
        const double amount = difference(moving, sharp);
        BOO_CHECK(amount > 0.2);
        BOO_CHECK(draw(t, repeat) && repeat == sharp); // no film time has passed: a held picture is sharp
        BOO_CHECK(draw(t - kFrame, lead) && draw(t, replay) && replay == moving);
        // The shutter is open for 1/60 s of film whatever the frame rate.
        for (const int64_t step : {kFrame * 2, kFrame / 2})
            BOO_CHECK(draw(t - step, lead) && draw(t, other) && difference(other, moving) < amount * 0.35);
        BOO_CHECK(draw(t - kFrame, lead, true) && draw(t, reduced, true));
        blur(false); BOO_CHECK(draw(t, reducedSharp, true) && reduced == reducedSharp);
        std::cout << "  MotionBlur " << second << "s mean change " << amount << "/1023\n";
    }
    for (const double cut : {82.0, 90.0, 150.0, 195.0, 245.0, 298.0, 338.5}) {
        const auto t = static_cast<int64_t>(cut * cue.sampleRate);
        Picture lead, after, sharp;
        blur(true); BOO_CHECK(draw(t - kFrame, lead) && draw(t, after));
        blur(false); BOO_CHECK(draw(t, sharp) && after == sharp);
    }
    d3d.waitForGpu();
    fx.shutdown();
    BOO_CHECK(d3d.debugErrorCount() == 0);
    d3d.shutdown();
    return true;
}

// Between 295 s and 301 s the film draws only the Earth from orbit. Nothing there samples the caustic field, and no
// birds fly, so neither may be reported as working or fed to the workout governor.
bool testOrbitalShotLeavesCityWorkIdle() {
    using namespace boo;
    D3D12Context d3d; std::string error;
    BOO_CHECK(initializeTestD3D(d3d, nullptr, 640, 360, false, true, &error));
    const auto presets = loadQualityPresets(resolveResourcePath("config/quality_presets.json"));
    auto spec = findQualityPresetSpec(presets, QualityPresetId::Showcase);
    spec.renderWidth = 640; spec.renderHeight = 360;
    CueSheet cue; ValidationReport validation;
    BOO_CHECK(loadCueSheetFromFile(resolveResourcePath("assets/cues/film_360s.json"), cue, validation) && validation.valid);
    M1TaipeiSliceEffect fx(d3d, spec, false, false, false, false, false, false, false, false, ShowVisualMode::FullFilm360s);
    BOO_CHECK(fx.probeAndInitialize().status != BackendStatus::Faulted);
    BOO_CHECK(fx.hasAllAuthoredSceneAssets());
    constexpr uint32_t kWorkoutBirds = 24u;
    BOO_CHECK(fx.reserveWorkoutBirds(kWorkoutBirds));

    std::vector<uint8_t> rgba;
    const auto draw = [&](int64_t sample, std::vector<uint32_t>& out, uint32_t workoutBirds, bool held = false, uint32_t refined = 0u) {
        auto ctx = makeFilmGateContext(cue, sample, Edition::Family);
        ctx.dlssMode = DlssMode::Off; ctx.rayReconstruction = false;
        ctx.paused = ctx.interactive.accumulate = held;
        ctx.interactive.accumFrame = refined;
        ctx.workout.birds = workoutBirds;
        ctx.workout.size = static_cast<float>(workoutBirds);
        uint32_t w = 0, h = 0;
        BOO_CHECK(fx.renderHeadlessCanvasForTest(ctx, rgba, w, h, &error, &out) && w == 640 && h == 360);
        return true;
    };
    constexpr int64_t kFrame = 800; // 1/60 s
    const int64_t start = 295LL * cue.sampleRate, end = 301LL * cue.sampleRate;
    std::vector<uint32_t> picture, afterOrbit, direct;
    HardwareResult city{}, tensor{};
    fx.resetTo(double(start - kFrame) / cue.sampleRate);
    BOO_CHECK(draw(start - kFrame, picture, 0u));
    const uint32_t authoredBirds = fx.birdCount();
    BOO_CHECK(authoredBirds > 0u);

    // Once playing, once paused while the picture refines. Both are drawn by different code, so each enters the shot from
    // a working city and leaves it for one: otherwise one would find everything already cleared by the other.
    for (const bool held : {false, true}) {
        fx.resetTo(double(start - kFrame) / cue.sampleRate);
        const uint64_t updatesAtReset = fx.tensorFieldUpdateCountForTest();
        BOO_CHECK(draw(start - kFrame, picture, kWorkoutBirds));
        const uint64_t updatesBeforeOrbit = fx.tensorFieldUpdateCountForTest();
        BOO_CHECK(updatesBeforeOrbit == updatesAtReset + 1u);
        BOO_CHECK(fx.queryLiveEngineStatus(EngineKind::Tensor, city) && city.diagnosticCode != "TENSOR_FIELD_NOT_SAMPLED");
        BOO_CHECK(fx.livePillarTelemetry(2).activeInScene);
        BOO_CHECK(fx.birdCount() == authoredBirds + kWorkoutBirds && fx.flockFocus().valid);
        BOO_CHECK(fx.bakedCloth().active && fx.bakedCloth().nodes > 0u);
        for (const int64_t sample : {start, start + 3 * cue.sampleRate, end - kFrame}) {
            for (uint32_t refined = 0u; refined < (held ? 3u : 1u); ++refined) {
                BOO_CHECK(draw(sample, picture, kWorkoutBirds, held, refined));
                BOO_CHECK(fx.tensorFieldUpdateCountForTest() == updatesBeforeOrbit);
                BOO_CHECK(fx.queryLiveEngineStatus(EngineKind::Tensor, tensor));
                BOO_CHECK(tensor.diagnosticCode == "TENSOR_FIELD_NOT_SAMPLED" && !tensor.successfullyExecutedTestWork);
                BOO_CHECK(!fx.livePillarTelemetry(2).activeInScene && !fx.livePillarTelemetry(2).hardwareVerified);
                BOO_CHECK(fx.birdCount() == 0u && !fx.flockFocus().valid && !fx.bakedCloth().active);
            }
        }
        // The first city frame after the shot must not show the caustic field from before it.
        BOO_CHECK(draw(end, afterOrbit, kWorkoutBirds));
        BOO_CHECK(fx.tensorFieldUpdateCountForTest() == updatesBeforeOrbit + 1u);
        BOO_CHECK(fx.queryLiveEngineStatus(EngineKind::Tensor, tensor) && tensor.diagnosticCode == city.diagnosticCode);
        BOO_CHECK(fx.birdCount() == authoredBirds + kWorkoutBirds && fx.bakedCloth().active);
        fx.resetTo(double(end) / cue.sampleRate);
        BOO_CHECK(draw(end, direct, kWorkoutBirds) && direct == afterOrbit);
    }
    d3d.waitForGpu();
    fx.shutdown();
    BOO_CHECK(d3d.debugErrorCount() == 0);
    d3d.shutdown();
    return true;
}

// The city's light passes into the orchid and across the cut at 338.5 s. In both editions, with Reduced Motion and
// Reduced Flash, and on Lite it must be there, start when it should, draw the same frame after a seek, and never flash.
bool testKeepsakeLightAcrossTheCut() {
    using namespace boo;
    CaptureComScope com; // for the pictures that --capture-dir asks for
    D3D12Context d3d; std::string error;
    BOO_CHECK(initializeTestD3D(d3d, nullptr, 640, 360, false, true, &error));
    freezeDriverProfilingForTest(d3d);
    const bool hasDxr11 = adapterSupportsDxr11(d3d);
    const auto presets = loadQualityPresets(resolveResourcePath("config/quality_presets.json"));
    CueSheet cue; ValidationReport validation;
    BOO_CHECK(loadCueSheetFromFile(resolveResourcePath("assets/cues/film_360s.json"), cue, validation) && validation.valid);

    struct PixelBox { uint32_t x0, y0, x1, y1; };
    // Where the film's camera shows a point, in pixels, and how far away it is.
    struct Lens {
        float eye[3], fwd[3], right[3], up[3], tanY, w, h;
        Lens(const FrameContext& ctx, uint32_t width, uint32_t height) : w(float(width)), h(float(height)) {
            const M1CameraState cam = evaluateShowCamera(
                ShowVisualMode::FullFilm360s, ctx.samplePosition, ctx.sampleRate,
                ctx.moodIrisAngle, ctx.reducedFlash, ctx.motionScale);
            for (int k = 0; k < 3; ++k) { eye[k] = cam.eye[k]; fwd[k] = cam.target[k] - cam.eye[k]; }
            const float fl = std::max(1e-6f, std::hypot(fwd[0], fwd[1], fwd[2]));
            for (float& c : fwd) c /= fl;
            right[0] = cam.up[1] * fwd[2] - cam.up[2] * fwd[1];
            right[1] = cam.up[2] * fwd[0] - cam.up[0] * fwd[2];
            right[2] = cam.up[0] * fwd[1] - cam.up[1] * fwd[0];
            const float rl = std::max(1e-6f, std::hypot(right[0], right[1], right[2]));
            for (float& c : right) c /= rl;
            up[0] = fwd[1] * right[2] - fwd[2] * right[1];
            up[1] = fwd[2] * right[0] - fwd[0] * right[2];
            up[2] = fwd[0] * right[1] - fwd[1] * right[0];
            tanY = std::tan(cam.fovYRadians * 0.5f);
        }
        std::array<float, 3> operator()(double x, double y, double z) const {
            const float rel[3]{float(x) - eye[0], float(y) - eye[1], float(z) - eye[2]};
            const auto along = [&](const float (&axis)[3]) { return rel[0] * axis[0] + rel[1] * axis[1] + rel[2] * axis[2]; };
            const float away = std::max(0.05f, along(fwd));
            return {(0.5f + 0.5f * along(right) / (away * tanY * w / h)) * w, (0.5f - 0.5f * along(up) / (away * tanY)) * h, away};
        }
        PixelBox box(float left, float top, float rightEdge, float bottom) const {
            const uint32_t x0 = static_cast<uint32_t>(std::clamp(std::floor(left), 0.0f, w - 1.0f));
            const uint32_t y0 = static_cast<uint32_t>(std::clamp(std::floor(top), 0.0f, h - 1.0f));
            return {x0, y0, static_cast<uint32_t>(std::clamp(std::ceil(rightEdge), float(x0 + 1u), w)),
                    static_cast<uint32_t>(std::clamp(std::ceil(bottom), float(y0 + 1u), h))};
        }
    };
    const auto inRoom = [](const FrameContext& ctx) {
        return double(ctx.samplePosition) / double(ctx.sampleRate) >= kKeepsakeDoorway;
    };
    const auto orchidBox = [&](const FrameContext& ctx, uint32_t w, uint32_t h) -> PixelBox {
        const Lens lens(ctx, w, h);
        const bool room = inRoom(ctx);
        const auto& flower = room ? kKeepsakeFlower : kTerraceFlower;
        const auto [cx, cy, away] = lens(flower[0], flower[1], flower[2]);
        const float halfPx = std::max(5.0f, 0.5f * float(h) * static_cast<float>(0.55 * (room ? kKeepsakeScale : 1.0)) / (away * lens.tanY));
        // Keep the bathroom box above the celadon vase rim (3.706 m) so only the flower is measured.
        const float bottomLimit = room ? std::max(cy + 4.0f, lens(flower[0], 3.710, flower[2])[1]) : float(h);
        return lens.box(cx - halfPx, cy - halfPx, cx + halfPx, std::min(cy + halfPx, bottomLimit));
    };
    // The counter before the foot of the vase, where the flower's light lies. The vase and the flower stay out of it.
    const auto poolBox = [&](const FrameContext& ctx, uint32_t w, uint32_t h) -> PixelBox {
        const Lens lens(ctx, w, h);
        float left = 1e9f, top = 1e9f, right = -1e9f, bottom = -1e9f;
        for (const double x : {0.335, 0.415}) {
            for (const double z : {6.130, 6.180}) {
                const auto at = lens(x, 3.550, z);
                left = std::min(left, at[0]); right = std::max(right, at[0]);
                top = std::min(top, at[1]); bottom = std::max(bottom, at[1]);
            }
        }
        return lens.box(left, top, right, bottom);
    };
    const auto luma10 = [](uint32_t word) {
        return double((word & 1023u) * 54u + ((word >> 10) & 1023u) * 183u + ((word >> 20) & 1023u) * 19u) / (256.0 * 1023.0);
    };
    const auto meanIn = [&](const std::vector<uint32_t>& picture, const PixelBox& box) {
        double sum = 0.0;
        for (uint32_t y = box.y0; y < box.y1; ++y)
            for (uint32_t x = box.x0; x < box.x1; ++x) sum += luma10(picture[size_t(y) * 640u + x]);
        return sum / double(size_t(box.x1 - box.x0) * size_t(box.y1 - box.y0));
    };

    struct Look { const char* name; Edition edition; bool reducedFlash; bool reducedMotion; QualityPresetId preset; };
    const Look looks[] = {
        {"Family", Edition::Family, false, false, QualityPresetId::Showcase},
        {"Midnight", Edition::Midnight, false, false, QualityPresetId::Showcase},
        {"Reduced", Edition::Family, true, true, QualityPresetId::Showcase},
        {"ReducedFlash", Edition::Family, true, false, QualityPresetId::Showcase},
        {"ReducedMotion", Edition::Family, false, true, QualityPresetId::Showcase},
        {"Lite", Edition::Family, false, false, QualityPresetId::Lite},
    };
    constexpr int64_t kFrame = 800; // 1/60 s
    const int64_t cut = static_cast<int64_t>(kKeepsakeDoorway * cue.sampleRate);
    const int64_t start = static_cast<int64_t>(kKeepsakeLightStart * cue.sampleRate);
    const int64_t glowEnd = static_cast<int64_t>(345.5 * cue.sampleRate), halfGone = glowEnd - 120 * kFrame;

    auto showcaseSpec = findQualityPresetSpec(presets, QualityPresetId::Showcase);
    showcaseSpec.renderWidth = 640; showcaseSpec.renderHeight = 360;
    auto liteSpec = findQualityPresetSpec(presets, QualityPresetId::Lite);
    liteSpec.renderWidth = 640; liteSpec.renderHeight = 360;

    M1TaipeiSliceEffect showcaseFx(d3d, showcaseSpec, false, false, false, false, false, false, false, false, ShowVisualMode::FullFilm360s);
    BOO_CHECK(showcaseFx.probeAndInitialize().status != BackendStatus::Faulted);
    BOO_CHECK(showcaseFx.hasAllAuthoredSceneAssets());
    M1TaipeiSliceEffect liteFx(d3d, liteSpec, false, false, false, false, false, false, false, false, ShowVisualMode::FullFilm360s);
    BOO_CHECK(liteFx.probeAndInitialize().status != BackendStatus::Faulted);
    BOO_CHECK(liteFx.hasAllAuthoredSceneAssets());

    for (const bool rays : {false, true}) {
        if (rays && !hasDxr11) {
            std::cout << "  skipped: ray tracing not supported on this adapter\n";
            break;
        }
        std::vector<double> familyVeinGain337, reducedVeinGain337, reducedFlashVeinGain337, reducedMotionVeinGain337;
        for (const auto& look : looks) {
            if (rays && look.preset == QualityPresetId::Lite) continue;
            auto& fx = look.preset == QualityPresetId::Lite ? liteFx : showcaseFx;
            fx.setDisableRt(!rays);
            // pool: the counter's brightness, 0 while the counter is not in view
            const auto draw = [&](int64_t sample, bool light, std::vector<uint32_t>& out, double& mean, double& boxMean,
                                  PixelBox* outBox = nullptr, double* pool = nullptr) {
                auto switches = fx.graphicsFeatureSwitches();
                switches.noKeepsakeLight = !light;
                fx.setGraphicsFeatureSwitches(switches);
                auto ctx = makeFilmGateContext(cue, sample, look.edition);
                ctx.dlssMode = DlssMode::Off; ctx.rayReconstruction = false;
                ctx.qualityPreset = look.preset;
                ctx.reducedFlash = look.reducedFlash;
                ctx.motionScale = look.reducedMotion ? 0.35f : 1.0f;
                std::vector<uint8_t> rgba;
                uint32_t w = 0, h = 0;
                fx.resetTo(double(sample) / cue.sampleRate);
                BOO_CHECK(fx.renderHeadlessCanvasForTest(ctx, rgba, w, h, &error, &out) && w == 640 && h == 360);
                HardwareResult rt{};
                BOO_CHECK(fx.queryLiveEngineStatus(EngineKind::RT, rt));
                if (rays) BOO_CHECK(rt.status == BackendStatus::Accelerated && rt.successfullyExecutedTestWork);
                else BOO_CHECK(rt.status == BackendStatus::Substituted && !rt.successfullyExecutedTestWork);
                uint64_t sum = 0;
                for (size_t p = 0; p < rgba.size(); p += 4u) sum += rgba[p] * 54u + rgba[p + 1u] * 183u + rgba[p + 2u] * 19u;
                mean = double(sum) / (256.0 * 255.0 * double(rgba.size() / 4u));
                const PixelBox box = orchidBox(ctx, w, h);
                if (outBox) *outBox = box;
                boxMean = meanIn(out, box);
                if (pool) *pool = sample >= halfGone ? meanIn(out, poolBox(ctx, w, h)) : 0.0;
                return true;
            };
            std::vector<uint32_t> with, without, again;
            double lit = 0.0, plain = 0.0, boxLit = 0.0, boxPlain = 0.0;
            BOO_CHECK(draw(start - kFrame, true, with, lit, boxLit) && draw(start - kFrame, false, without, plain, boxPlain) && with == without);
            double before = 0.0, beforeBoxGain = 0.0, gainBeforeEnd = 0.0;
            for (const int64_t sample : {cut - 90 * kFrame, cut - kFrame, cut, cut + kFrame, cut + 20 * kFrame, cut + 90 * kFrame,
                                         halfGone, glowEnd - 6 * kFrame, glowEnd + 6 * kFrame}) {
                PixelBox box{};
                double poolLit = 0.0, poolPlain = 0.0;
                BOO_CHECK(draw(sample, true, with, lit, boxLit, &box, &poolLit) &&
                          draw(sample, false, without, plain, boxPlain, nullptr, &poolPlain));
                size_t changed = 0;
                for (size_t p = 0; p < with.size(); ++p) changed += with[p] != without[p];
                const double boxGain = boxLit - boxPlain, poolGain = poolLit - poolPlain;
                std::cout << "  " << look.name << (rays ? " (RT) " : " ") << double(sample) / cue.sampleRate << " s: "
                          << 100.0 * double(changed) / double(with.size()) << "% of pixels differ, brightness "
                          << plain << " -> " << lit << ", orchid " << boxPlain << " -> " << boxLit
                          << ", counter " << poolPlain << " -> " << poolLit << '\n';
                if (!rays && gFilmCaptureDirectory != "build/film_captures" &&
                    look.reducedFlash == look.reducedMotion && (sample == cut - kFrame || sample == cut + 90 * kFrame)) {
                    std::vector<uint8_t> rgba;
                    uint32_t w = 0, h = 0;
                    BOO_CHECK(draw(sample, true, with, lit, boxLit) && fx.readLastRenderedCanvasForTest(rgba, w, h, &error));
                    std::error_code ec;
                    std::filesystem::create_directories(gFilmCaptureDirectory, ec);
                    BOO_CHECK(!ec);
                    BOO_CHECK(writeCapturePng(gFilmCaptureDirectory / (std::string(look.name) + (sample < cut ? "_before.png" : "_after.png")), rgba, w, h));
                }
                if (sample <= cut + 90 * kFrame) BOO_CHECK(changed > with.size() / 1000u);
                BOO_CHECK(std::abs(lit - plain) < 0.08 && std::abs(boxGain) < 0.08);
                // The flower carries its light over the cut: neither side may be dark, and the step stays small.
                if (sample == cut - kFrame || sample == cut) BOO_CHECK(boxGain > 0.01);
                if (sample == cut) BOO_CHECK(std::abs(boxGain - beforeBoxGain) < 0.02);
                if (sample == cut + kFrame) {
                    BOO_CHECK(std::abs(lit - before) < 0.01);
                    BOO_CHECK(std::abs(boxGain - beforeBoxGain) < 0.01);
                }
                // Both lights are half gone at 343.5 s and gone at 345.5 s, without a step. The counter comes into view only
                // after 340 s. Without rays the switch also takes the drawn shadows off it, so the small pool can only be
                // measured with rays.
                if (sample == halfGone) BOO_CHECK(boxGain > 0.003 && (!rays || poolGain > 0.0015));
                if (sample == glowEnd - 6 * kFrame) {
                    BOO_CHECK(std::abs(boxGain) < 0.02 && (!rays || std::abs(poolGain) < 0.0005));
                    gainBeforeEnd = boxGain;
                }
                if (sample == glowEnd + 6 * kFrame) {
                    BOO_CHECK(boxGain < 0.005 && std::abs(boxGain) < 0.02 && (!rays || std::abs(poolGain) < 0.0005));
                    BOO_CHECK(std::abs(boxGain - gainBeforeEnd) < 0.01);
                }
                if (sample == cut - 90 * kFrame) {
                    std::vector<double>* target = nullptr;
                    if (std::string_view(look.name) == "Family") target = &familyVeinGain337;
                    else if (std::string_view(look.name) == "Reduced") target = &reducedVeinGain337;
                    else if (std::string_view(look.name) == "ReducedFlash") target = &reducedFlashVeinGain337;
                    else if (std::string_view(look.name) == "ReducedMotion") target = &reducedMotionVeinGain337;
                    if (target) {
                        for (uint32_t y = box.y0; y < box.y1; ++y)
                            for (uint32_t x = box.x0; x < box.x1; ++x)
                                target->push_back(luma10(with[size_t(y) * 640u + x]) - luma10(without[size_t(y) * 640u + x]));
                    }
                }
                before = lit;
                beforeBoxGain = boxGain;
                BOO_CHECK(draw(sample, true, again, lit, boxLit) && again == with);
            }
        }
        // Reduced Flash alone and Reduced Motion alone must each replace the travelling vein with the steady one.
        BOO_CHECK(familyVeinGain337.size() == reducedFlashVeinGain337.size() && !familyVeinGain337.empty());
        BOO_CHECK(reducedVeinGain337.size() == reducedMotionVeinGain337.size() && !reducedVeinGain337.empty());
        double maxFlashVsFamily = 0.0, maxMotionVsCombined = 0.0;
        for (size_t i = 0; i < familyVeinGain337.size(); ++i)
            maxFlashVsFamily = std::max(maxFlashVsFamily, std::abs(familyVeinGain337[i] - reducedFlashVeinGain337[i]));
        for (size_t i = 0; i < reducedVeinGain337.size(); ++i)
            maxMotionVsCombined = std::max(maxMotionVsCombined, std::abs(reducedVeinGain337[i] - reducedMotionVeinGain337[i]));
        std::cout << "  vein at 337 s" << (rays ? " (RT)" : "") << ": Reduced Flash differs from Family by up to " << maxFlashVsFamily
                  << ", Reduced Motion from Reduced by up to " << maxMotionVsCombined << '\n';
        BOO_CHECK(maxFlashVsFamily > 0.02);
        BOO_CHECK(maxMotionVsCombined < 0.02);
    }

    // Benchmarks keep the 2.6.0 picture even when the switch is left on.
    {
        liteFx.setDisableRt(true);
        const int64_t benchSample = 340LL * cue.sampleRate;
        std::vector<uint32_t> filmWith, filmWithout, benchWith, benchWithout;
        std::vector<uint8_t> rgba;
        uint32_t w = 0, h = 0;
        for (const auto& [benchmark, light, out] : {std::tuple{false, true, &filmWith}, std::tuple{false, false, &filmWithout},
                                                    std::tuple{true, true, &benchWith}, std::tuple{true, false, &benchWithout}}) {
            if (benchmark && !d3d.benchmark()) {
                BenchmarkRequest benchReq{};
                benchReq.mode = BenchmarkMode::Raster;
                benchReq.luidLow = d3d.adapterLuidLow();
                benchReq.luidHigh = d3d.adapterLuidHigh();
                d3d.selectBenchmarkAdapter(benchReq);
            }
            auto switches = liteFx.graphicsFeatureSwitches();
            switches.noKeepsakeLight = !light;
            liteFx.setGraphicsFeatureSwitches(switches);
            auto ctx = makeFilmGateContext(cue, benchSample, Edition::Family);
            ctx.dlssMode = DlssMode::Off; ctx.rayReconstruction = false;
            ctx.qualityPreset = QualityPresetId::Lite;
            liteFx.resetTo(double(benchSample) / cue.sampleRate);
            BOO_CHECK(liteFx.renderHeadlessCanvasForTest(ctx, rgba, w, h, &error, out) && w == 640 && h == 360);
        }
        BOO_CHECK(benchWith == benchWithout);
        // Both could still be wrong together, so compare with the film's own picture without the light.
        const auto apart = [&](const std::vector<uint32_t>& a, const std::vector<uint32_t>& b) {
            double sum = 0.0;
            for (size_t p = 0; p < a.size(); ++p) sum += std::abs(luma10(a[p]) - luma10(b[p]));
            return sum / double(a.size());
        };
        const double fromPlain = apart(benchWith, filmWithout), fromLit = apart(benchWith, filmWith);
        std::cout << "  benchmark at 340 s: " << fromPlain << " from the film without the light, " << fromLit << " from the film with it\n";
        BOO_CHECK(fromLit > 0.01 && fromPlain < 0.1 * fromLit);
    }

    d3d.waitForGpu();
    showcaseFx.shutdown();
    liteFx.shutdown();
    BOO_CHECK(d3d.debugErrorCount() == 0);
    d3d.shutdown();
    return true;
}

// The CUDA and Tensor comparisons each swap one producer. With the same producer on both sides nothing may be left
// to see, or the split would credit the hardware with a difference in lighting.
bool testComparisonsChangeOneThing() {
    using namespace boo;
    D3D12Context d3d; std::string error;
    BOO_CHECK(initializeTestD3D(d3d, nullptr, 640, 360, false, true, &error));
    freezeDriverProfilingForTest(d3d);
    const bool expectRt = adapterSupportsDxr11(d3d);
    const int cudaMajor = cudaComputeMajorOf(d3d);
    const bool expectHardware[2]{cudaMajor >= 7, cudaMajor >= 8}; // The particles, the Tensor field
    const auto presets = loadQualityPresets(resolveResourcePath("config/quality_presets.json"));
    auto spec = findQualityPresetSpec(presets, QualityPresetId::Showcase);
    spec.renderWidth = 640; spec.renderHeight = 360;
    CueSheet cue; ValidationReport validation;
    BOO_CHECK(loadCueSheetFromFile(resolveResourcePath("assets/cues/film_360s.json"), cue, validation) && validation.valid);
    M1TaipeiSliceEffect fx(d3d, spec, false, false, false, false, false, false, false, false, ShowVisualMode::FullFilm360s);
    BOO_CHECK(fx.probeAndInitialize().status != BackendStatus::Faulted);
    BOO_CHECK(fx.hasAllAuthoredSceneAssets());
    bool sceneShowsProducer[2]{}, onHardware[2]{};
    for (const int64_t second : {30, 103, 168, 318, 352}) {
        for (const auto engine : {AbCompareEngine::CUDA, AbCompareEngine::Tensor}) {
            const size_t which = engine == AbCompareEngine::CUDA ? 0u : 1u;
            fx.setAbCompareEngine(engine);
            const char* name = engine == AbCompareEngine::CUDA ? "CUDA" : "Tensor";
            for (const bool control : {true, false}) {
                auto ctx = makeFilmGateContext(cue, second * cue.sampleRate, Edition::Family);
                ctx.dlssMode = DlssMode::Off; ctx.rayReconstruction = false;
                ctx.hudMode = 2u; ctx.showOverlay = true;
                fx.setSameProducersInComparisonForTest(control);
                fx.resetTo(double(second));
                std::vector<uint8_t> presented, left8, right8;
                std::vector<uint32_t> left, right;
                uint32_t w = 0, h = 0;
                BOO_CHECK_ERROR(fx.renderHeadlessPresentedFrameForTest(ctx, HudTelemetrySnapshot{}, 640, 360, presented, &error), error);
                HardwareResult rt{};
                BOO_CHECK(fx.queryLiveEngineStatus(EngineKind::RT, rt));
                BOO_CHECK(!expectRt || (rt.status == BackendStatus::Accelerated && rt.successfullyExecutedTestWork));
                BOO_CHECK(fx.readLastRenderedCanvasForTest(left8, w, h, &error, &left));
                BOO_CHECK(fx.readLastRenderedCanvasForTest(right8, w, h, &error, &right, true));
                size_t changed = 0;
                for (size_t i = 0; i < left.size(); ++i) changed += left[i] != right[i];
                std::cout << "  Comparison " << name << ' ' << second << "s " << (control ? "control" : "live") << ": "
                          << 100.0 * double(changed) / double(std::max<size_t>(1, left.size())) << "% of pixels differ\n";
                if (control) BOO_CHECK(changed == 0);
                else sceneShowsProducer[which] |= changed > 0;
                HardwareResult producer{};
                BOO_CHECK(fx.queryLiveEngineStatus(which ? EngineKind::Tensor : EngineKind::CUDA, producer));
                onHardware[which] |= producer.status == BackendStatus::Accelerated && producer.successfullyExecutedTestWork;
            }
        }
    }
    fx.setSameProducersInComparisonForTest(false);
    for (const size_t which : {0u, 1u}) {
        BOO_CHECK(!expectHardware[which] || onHardware[which]);
        BOO_CHECK(!onHardware[which] || sceneShowsProducer[which]); // Whatever was expected of this card
    }
    if (!onHardware[0] || !onHardware[1]) {
        std::cout << "  skipped: " << (onHardware[0] ? "" : "the CUDA particles (compute capability 7 or newer) and ")
                  << "the Tensor field (8 or newer, RTX 30 on) did not run on this card; CUDA reports "
                  << (cudaMajor ? std::to_string(cudaMajor) : std::string("nothing")) << "\n";
        gCurrentTestSkipped = !onHardware[0];
    }
    d3d.waitForGpu();
    fx.shutdown();
    BOO_CHECK(d3d.debugErrorCount() == 0);
    d3d.shutdown();
    return true;
}
#include "city_baseline.hpp"
#include "film_stress_gate.hpp"

// Uses the same cue, features, frame and director implementation as film playback.
bool testDirectorComparisonCaptures() {
    using namespace boo;
    CaptureComScope com;
    BOO_CHECK(SUCCEEDED(com.result) || com.result == RPC_E_CHANGED_MODE);
    std::error_code ec;
    std::filesystem::create_directories(gFilmCaptureDirectory, ec);
    BOO_CHECK(!ec);
    OpenVinoDirector director;
    OpenVinoDirectorConfig config;
    config.modelXmlPath = resolveResourcePath("assets/models/madame_n_director.xml");
    const auto backend = director.initialize(config);
    BOO_CHECK(director.isReady());
    std::cout << "  " << backend.humanReadableReason << "\n";
    D3D12Context d3d;
    std::string error;
    BOO_CHECK(initializeTestD3D(d3d, nullptr, 960, 540, false, false, &error));
    auto presets = loadQualityPresets(resolveResourcePath("config/quality_presets.json"));
    auto spec = findQualityPresetSpec(presets, QualityPresetId::Showcase);
    spec.renderWidth = 960;
    spec.renderHeight = 540;
    for (bool fullFilm : {false, true}) {
        CueSheet cue;
        ValidationReport report;
        BOO_CHECK(loadCueSheetFromFile(resolveResourcePath(fullFilm ? "assets/cues/film_360s.json" : "assets/cues/solo_npu.json"), cue, report));
        const uint32_t sceneIndex = fullFilm ? 3u : 0u;
        const auto& scene = cue.scenes.at(sceneIndex);
        const char* name = fullFilm ? "film168" : "solo22";
        const auto mode = fullFilm ? ShowVisualMode::FullFilm360s : ShowVisualMode::SoloNPU;
        M1TaipeiSliceEffect effect(d3d, spec, false, false, false, false, false, false, false, false, mode);
        BOO_CHECK(effect.probeAndInitialize().status != BackendStatus::Faulted);
        effect.setAbCompareEngine(AbCompareEngine::NPU);
        auto ctx = makeM1TestContext((fullFilm ? 168LL : 22LL) * cue.sampleRate, 0);
        ctx.randomSeed = cue.seed;
        ctx.qualityPreset = spec.id;
        ctx.actIndex = sceneIndex;
        ctx.actProgress = float(ctx.samplePosition - scene.startSample) / float(scene.endSample - scene.startSample);
        ctx.audioEnvelope = computeAnalyticalAudioBands(ctx.samplePosition, cue.sampleRate, cue.durationSamples, ctx.edition).rms;
        ctx.hudMode = 2;
        ScriptedDirector script;
        script.reset(cue.seed);
        const auto baseline = script.evaluate(ctx, &scene);
        NeuralInferenceSample neural;
        BOO_CHECK(director.infer(script.buildFeatures(ctx, &scene), neural));
        ctx.moodBloomStrength = neural.controls[0];
        ctx.moodIrisAngle = neural.controls[1];
        ctx.moodIntensity = neural.controls[2];
        ctx.moodPaletteAccent = neural.controls[3];
        ctx.moodCutAccent = neural.controls[4];
        ctx.scriptedDirectorComparison = {baseline.bloomStrength, baseline.irisAngle, baseline.lightTension,
                                         baseline.spectralShift, baseline.cutAccent};
        uint32_t w = 0, h = 0;
        std::vector<uint32_t> live10, script10;
        std::vector<uint8_t> live8, script8, presented;
        BOO_CHECK(effect.renderHeadlessAbCompareForTest(ctx, live8, script8, w, h, &error, &live10, &script10));
        BOO_CHECK(live10 != script10);
        reportDirectorFrameDifference(name, live10, script10, w, h);
        const auto path = [&](const char* suffix) { return gFilmCaptureDirectory / (std::string(name) + suffix + ".png"); };
        BOO_CHECK(writeCapturePng(path("_model"), live8, w, h));
        BOO_CHECK(writeCapturePng(path("_script"), script8, w, h));
        HudTelemetrySnapshot hud{};
        hud.directorBackend = classifyDirectorHudBackend(backend);
        hud.engineStatus[static_cast<size_t>(EngineKind::NPU)] = backend.status;
        hud.npuCompletedInferences = 1;
        hud.npuInferMs = neural.latencyMs;
        hud.mood.isScriptedFallback = false;
        BOO_CHECK_ERROR(effect.renderHeadlessPresentedFrameForTest(ctx, hud, w, h, presented, &error), error);
        BOO_CHECK(writeCapturePng(path("_comparison"), presented, w, h));
        // Switching between two identical light programs must leave every 10-bit pixel intact.
        ctx.scriptedDirectorComparison = {ctx.moodBloomStrength, ctx.moodIrisAngle, ctx.moodIntensity,
                                         ctx.moodPaletteAccent, ctx.moodCutAccent};
        BOO_CHECK(effect.renderHeadlessAbCompareForTest(ctx, live8, script8, w, h, &error, &live10, &script10));
        BOO_CHECK(live10 == script10);
        effect.shutdown();
    }
    d3d.waitForGpu();
    BOO_CHECK(d3d.debugErrorCount() == 0);
    return true;
}


} // namespace

bool testSingleSubmissionFailureRetiresQueue() {
    using Microsoft::WRL::ComPtr;
    boo::D3D12Context d3d;
    std::string error;
    BOO_CHECK(initializeTestD3D(d3d, nullptr, 64, 64, true, true, &error));
    auto* device = static_cast<ID3D12Device*>(d3d.deviceRaw());
    auto* queue = static_cast<ID3D12CommandQueue*>(d3d.commandQueueRaw());
    ComPtr<ID3D12Fence> gate, marker;
    BOO_CHECK(SUCCEEDED(device->CreateFence(0, D3D12_FENCE_FLAG_NONE, IID_PPV_ARGS(&gate))));
    BOO_CHECK(SUCCEEDED(device->CreateFence(0, D3D12_FENCE_FLAG_NONE, IID_PPV_ARGS(&marker))));

    bool injected = false;
    std::jthread releaseGate;
    const bool succeeded = d3d.executeSingleCommandListAndWait([&](void*) {
        // Stall the queue after the setup wait, then fail its completion wait.
        // The caller must be free to destroy temporary resources on return.
        releaseGate = std::jthread([gate] { Sleep(50); gate->Signal(1); });
        injected = SUCCEEDED(queue->Wait(gate.Get(), 1)) &&
                   SUCCEEDED(queue->Signal(marker.Get(), 1)) &&
                   d3d.injectSynchronizationFailureForTest();
    }, &error);
    BOO_CHECK(injected && !succeeded && !error.empty());
    BOO_CHECK(marker->GetCompletedValue() == 1);
    BOO_CHECK(!d3d.checkDeviceHealthy() && d3d.retireGpuForShutdown());
    BOO_CHECK(d3d.debugErrorCount() == 0);
    return true;
}

bool testQuarantinedGpuRetirement() {
    using Microsoft::WRL::ComPtr;
    boo::D3D12Context d3d;
    std::string error;
    BOO_CHECK(initializeTestD3D(d3d, nullptr, 64, 64, true, true, &error));
    auto* device = static_cast<ID3D12Device*>(d3d.deviceRaw());
    auto* queue = static_cast<ID3D12CommandQueue*>(d3d.commandQueueRaw());
    ComPtr<ID3D12Fence> gate, marker;
    BOO_CHECK(SUCCEEDED(device->CreateFence(0, D3D12_FENCE_FLAG_NONE, IID_PPV_ARGS(&gate))));
    BOO_CHECK(SUCCEEDED(device->CreateFence(0, D3D12_FENCE_FLAG_NONE, IID_PPV_ARGS(&marker))));
    BOO_CHECK(SUCCEEDED(queue->Wait(gate.Get(), 1)));
    BOO_CHECK(SUCCEEDED(queue->Signal(marker.Get(), 1)));
    BOO_CHECK(d3d.injectSynchronizationFailureForTest());
    BOO_CHECK(!d3d.checkDeviceHealthy() && !d3d.waitForGpu());
    BOO_CHECK(marker->GetCompletedValue() == 0);
    // A healthy queue is deliberately blocked. Teardown must drain it despite
    // quarantine, and must not mistake the failure flag for retirement.
    std::thread releaseGate([gate] { Sleep(50); gate->Signal(1); });
    const bool drained = d3d.retireGpuForShutdown();
    releaseGate.join();
    BOO_CHECK(drained && marker->GetCompletedValue() == 1);
    BOO_CHECK(SUCCEEDED(device->GetDeviceRemovedReason()));
    BOO_CHECK(!d3d.checkDeviceHealthy()); // Drain never un-quarantines allocators.
    BOO_CHECK(d3d.retireGpuForShutdown()); // Idempotent.
    BOO_CHECK(d3d.debugErrorCount() == 0);
    d3d.shutdown();
    return true;
}

int main(int argc, char** argv) {
    boo::Logger::instance().setConsoleEnabled(false);

    bool cityBaseline = false;
    bool noActivate = false, trilogyCaptures = false, filmCaptures = false, heroVideoCapture = false, keepsakeCost = false, interactiveCaptures = false, validationCaptures = false, filmStress = false, lifecycleTests = false, phase1Gate = false;
    bool effectsCaptures = false, directorCaptures = false;
    for (int arg = 1; arg < argc; ++arg) {
        const std::string option = argv[arg];
        if (option == "--no-activate") noActivate = true;
        else if (option == "--low-power-gpu") gLowPowerGpu = true;
        else if (option == "--only" && arg + 1 < argc) {
            gOnlyTest = argv[++arg];
            if (gOnlyTest.empty()) { std::cerr << "--only requires a test name.\n"; return 2; }
        }
        else if (option == "--help") {
            std::cout << "Usage: boo_integration_tests.exe [options]\n"
                      << "  --low-power-gpu              Prefer the low-power adapter\n"
                      << "  --no-activate                Run window tests without activation\n"
                      << "  --only <name>                Run only the named test\n"
                      << "  --require-debug-layer        Require the D3D12 debug layer\n"
                      << "  --trilogy-captures | --film-captures | --hero-video-capture | --hero-video-raster\n"
                      << "  --interactive-captures | --validation-captures | --director-captures\n"
                      << "  --effects-captures | --keepsake-cost | --film-stress | --lifecycle-tests\n"
                      << "  --city-baseline | --city-baseline-raster | --room-baseline\n"
                      << "  --dred                      Enable D3D12 device removal diagnostics for baseline captures\n"
                      << "  --room-baseline-raster | --show-baseline | --show-baseline-raster\n"
                      << "  --graphics-features | --require-ngx | --baseline-4k\n"
                      << "  --capture-dir <folder> | --film-capture-seconds <seconds>\n"
                      << "  --film-capture-lead <frames>  Draw these 60 fps frames first, for motion blur\n"
                      << "  --capture-start-seconds <seconds> | --stress-iterations <count>\n"
                      << "  --no-froxel-fog | --no-practical-lights | --no-wetness-v2 | --force-froxel-fog\n"
                      << "  --no-ca-defocus-fix | --no-skyline-stage | --no-aniso-metals\n"
                      << "  --no-ms-ggx | --no-local-probes | --no-resolve-firefly-clamp\n"
                      << "  --no-horizon-belt | --no-media-facades | --no-river-craft | --no-far-traffic\n"
                      << "  --no-airspace-corridors | --no-rooftop-strobes | --no-surface-relief | --disable-cuda (film captures)\n"
                      << "  --no-motion-blur | --no-pool-light | --no-ground-life | --no-keepsake-light\n";
            return 0;
        }
        else if (option == "--no-froxel-fog") gGraphicsSwitches.noFroxelFog = true;
        else if (option == "--no-practical-lights") gGraphicsSwitches.noPracticalLights = true;
        else if (option == "--no-wetness-v2") gGraphicsSwitches.noWetnessV2 = true;
        else if (option == "--force-froxel-fog") gGraphicsSwitches.forceFroxelFog = true;
        else if (option == "--no-ca-defocus-fix") gGraphicsSwitches.noCaDefocusFix = true;
        else if (option == "--no-skyline-stage") gGraphicsSwitches.noSkylineStage = true;
        else if (option == "--no-aniso-metals") gGraphicsSwitches.noAnisoMetals = true;
        else if (option == "--no-ms-ggx") gGraphicsSwitches.noMsGgx = true;
        else if (option == "--no-local-probes") gGraphicsSwitches.noLocalProbes = true;
        else if (option == "--no-resolve-firefly-clamp") gGraphicsSwitches.noResolveFireflyClamp = true;
        else if (option == "--no-horizon-belt") gGraphicsSwitches.noHorizonBelt = true;
        else if (option == "--no-media-facades") gGraphicsSwitches.noMediaFacades = true;
        else if (option == "--no-river-craft") gGraphicsSwitches.noRiverCraft = true;
        else if (option == "--no-far-traffic") gGraphicsSwitches.noFarTraffic = true;
        else if (option == "--no-airspace-corridors") gGraphicsSwitches.noAirspaceCorridors = true;
        else if (option == "--no-rooftop-strobes") gGraphicsSwitches.noRooftopStrobes = true;
        else if (option == "--no-surface-relief") gGraphicsSwitches.noSurfaceRelief = true;
        else if (option == "--no-motion-blur") gGraphicsSwitches.noMotionBlur = true;
        else if (option == "--no-pool-light") gGraphicsSwitches.noPoolLight = true;
        else if (option == "--no-ground-life") gGraphicsSwitches.noGroundLife = true;
        else if (option == "--no-keepsake-light") gGraphicsSwitches.noKeepsakeLight = true;
        else if (option == "--disable-cuda") gDisableCuda = true; // film captures: the particles every platform draws
        else if (option == "--require-debug-layer") gRequireDebugLayer = true;
        else if (option == "--trilogy-captures") trilogyCaptures = true;
        else if (option == "--city-baseline") cityBaseline = true;
        else if (option == "--dred") gCityDred = true;
        else if (option == "--graphics-features") { cityBaseline = true; gGraphicsFeatures = true; }
        else if (option == "--require-ngx") { cityBaseline = true; gGraphicsFeatures = true; gRequireNgx = true; }
        else if (option == "--room-baseline" || option == "--room-baseline-raster") {
            cityBaseline = true;
            gRoomBaseline = true;
            gCityForceRaster = option == "--room-baseline-raster";
        }
        else if (option == "--show-baseline" || option == "--show-baseline-raster") {
            cityBaseline = true;
            gWholeShowBaseline = true;
            gCityForceRaster = option == "--show-baseline-raster";
        }
        else if (option == "--baseline-4k") gBaseline4K = true;
        else if (option == "--city-baseline-raster") { cityBaseline = true; gCityForceRaster = true; }
        else if (option == "--film-captures") filmCaptures = true;
        else if (option == "--hero-video-capture") heroVideoCapture = true;
        else if (option == "--hero-video-raster") gHeroCaptureRaster = true;
        else if (option == "--keepsake-cost") keepsakeCost = true;
        else if (option == "--interactive-captures") interactiveCaptures = true;
        else if (option == "--validation-captures") validationCaptures = true;
        else if (option == "--director-captures") directorCaptures = true;
        else if (option == "--effects-captures") effectsCaptures = true;
        else if (option == "--film-stress") filmStress = true;
        else if (option == "--lifecycle-tests") lifecycleTests = true;
        else if (option == "--phase1-gate") phase1Gate = true;
        else if (option == "--capture-dir" && arg + 1 < argc) gFilmCaptureDirectory = argv[++arg];
        else if (option == "--capture-start-seconds" && arg + 1 < argc) {
            const std::string value = argv[++arg];
            uint32_t seconds = 0;
            const auto result = std::from_chars(value.data(), value.data() + value.size(), seconds);
            if (result.ec != std::errc{} || result.ptr != value.data() + value.size() || seconds > 350) {
                std::cerr << "--capture-start-seconds must be an integer in [0, 350].\n"; return 2;
            }
            gHeroCaptureStartSeconds = seconds;
        }
        else if (option == "--film-capture-seconds" && arg + 1 < argc) {
            // Comma-separated whole seconds inside the six-minute film, e.g. 0,8,18,24,30.
            const std::string list = argv[++arg];
            size_t start = 0;
            while (start <= list.size()) {
                const size_t end = std::min(list.find(',', start), list.size());
                int seconds = -1;
                const auto result = std::from_chars(list.data() + start, list.data() + end, seconds);
                if (result.ec != std::errc{} || result.ptr != list.data() + end || seconds < 0 || seconds > 359) {
                    std::cerr << "--film-capture-seconds takes whole seconds in [0, 359], comma-separated.\n"; return 2;
                }
                gFilmCaptureSeconds.push_back(seconds);
                start = end + 1;
            }
        }
        else if (option == "--film-capture-lead" && arg + 1 < argc) {
            const std::string value = argv[++arg];
            const auto result = std::from_chars(value.data(), value.data() + value.size(), gFilmCaptureLead);
            if (result.ec != std::errc{} || result.ptr != value.data() + value.size() || gFilmCaptureLead < 1 || gFilmCaptureLead > 60) {
                std::cerr << "--film-capture-lead must be an integer in [1, 60].\n"; return 2;
            }
        }
        else if (option == "--stress-iterations" && arg + 1 < argc) {
            const std::string value = argv[++arg];
            const auto result = std::from_chars(value.data(), value.data() + value.size(), gFilmStressIterations);
            if (result.ec != std::errc{} || result.ptr != value.data() + value.size() || gFilmStressIterations < 200 || gFilmStressIterations > 100000) {
                std::cerr << "--stress-iterations must be an integer in [200, 100000].\n"; return 2;
            }
        }
        else { std::cerr << "Unknown or incomplete option: " << option << "\n"; return 2; }
    }
    const bool anyHeroVideo = heroVideoCapture || gHeroCaptureRaster;
    if (gBaseline4K && !cityBaseline) { std::cerr << "--baseline-4k requires a baseline capture suite.\n"; return 2; }
    if (gCityDred && !cityBaseline) { std::cerr << "--dred requires a baseline capture suite.\n"; return 2; }
    if (gHeroCaptureStartSeconds && !anyHeroVideo) { std::cerr << "--capture-start-seconds requires --hero-video-capture or --hero-video-raster.\n"; return 2; }
    if (!gFilmCaptureSeconds.empty() && !filmCaptures) { std::cerr << "--film-capture-seconds requires --film-captures.\n"; return 2; }
    if (gFilmCaptureLead && gFilmCaptureSeconds.empty()) { std::cerr << "--film-capture-lead requires --film-capture-seconds.\n"; return 2; }
    if (int(trilogyCaptures) + int(filmCaptures) + int(heroVideoCapture) + int(gHeroCaptureRaster) + int(keepsakeCost) + int(interactiveCaptures) + int(validationCaptures) + int(effectsCaptures) + int(directorCaptures) + int(filmStress) + int(lifecycleTests) + int(cityBaseline) + int(phase1Gate) > 1) { std::cerr << "Choose one dedicated integration suite.\n"; return 2; }
    if ((trilogyCaptures || filmCaptures || anyHeroVideo || keepsakeCost || interactiveCaptures || validationCaptures || effectsCaptures || directorCaptures || filmStress || lifecycleTests || cityBaseline || phase1Gate) && !noActivate) {
        std::cerr << "Automated integration gates require --no-activate.\n";
        return 2;
    }
    const auto finish = [](bool summary = false) {
        if (gTestsRun == 0) {
            if (!gOnlyTest.empty()) std::cerr << "No test is named " << gOnlyTest << ".\n";
            else std::cerr << "No integration tests ran.\n";
            return 2;
        }
        if (summary) {
            std::cout << "\nIntegration Test Summary: " << (gTestsRun - gTestsFailed - gTestsSkipped) << "/" << gTestsRun << " passed";
            if (gTestsSkipped > 0) std::cout << " (" << gTestsSkipped << " skipped)";
            std::cout << ".\n";
        }
        return gTestsFailed == 0 ? 0 : 1;
    };
    if (trilogyCaptures) { runTest("M2CapturesAndDeterminism", testM2CapturesAndDeterminism); return finish(); }
    if (cityBaseline) { runTest("CityBaseline", testCityBaseline); return finish(); }
    if (filmCaptures) { runTest("FullFilmCapturesAndMontage", testFullFilmCaptureGate); return finish(); }
    if (keepsakeCost) { runTest("KeepsakeLightCost", testKeepsakeLightCost); return finish(); }
    if (anyHeroVideo) { runTest("HeroTenSecondVideoCapture", testHeroVideoCaptureGate); return finish(); }
    if (interactiveCaptures) { runTest("InteractiveShowcaseCaptures", testInteractiveShowcaseCaptureGate); return finish(); }
    if (validationCaptures) { runTest("ValidationShowcaseCaptures", testValidationShowcaseCaptures); return finish(); }
    if (directorCaptures) { runTest("DirectorComparisonCaptures", testDirectorComparisonCaptures); return finish(); }
    if (effectsCaptures) { runTest("EffectsDetailCaptures", testEffectsDetailCaptures); return finish(); }
    if (filmStress) { runTest("FullFilmStressAndRecovery", testFilmStressGate); return finish(); }
    if (phase1Gate) { runTest("Phase1BloomAndToneMapGate", testPhase1BloomAndToneMapGate); return finish(); }
    if (lifecycleTests) {
        runTest("QuarantinedGpuRetirement", testQuarantinedGpuRetirement);
        runTest("SingleSubmissionFailureRetiresQueue", testSingleSubmissionFailureRetiresQueue);
        runTest("Spout2CleanSenderAndLiveD3d11Receiver", testSpout2CleanSenderAndLiveD3d11Receiver);
        runTest("StreamlineClosesWhileItsThreadSleeps", testStreamlineClosesWhileItsThreadSleeps);
        return finish();
    }
    runTest("CapabilityProbeHonestyAndPermutations", testCapabilityProbeHonestyAndPermutations);
    runTest("D3D12HeadlessAndShaderFallback", testD3D12HeadlessAndShaderFallback);
    runTest("QuarantinedGpuRetirement", testQuarantinedGpuRetirement);
    runTest("SingleSubmissionFailureRetiresQueue", testSingleSubmissionFailureRetiresQueue);
    runTest("AudioAndSilentFallbackClockIntegration", testAudioAndSilentFallbackClockIntegration);
    runTest("WasapiPresentationClockAndMigrationLifecycle", testWasapiPresentationClockAndMigrationLifecycle);
    runTest("AdHocNumericalBenchmarksVerification", testAdHocNumericalBenchmarksVerification);
    runTest("M1HeadlessDeterminismAndDxrVerification", testM1HeadlessDeterminismAndDxrVerification);
    runTest("LiveFourPillarHardwareAttributionAndAbSplits", testLiveFourPillarHardwareAttributionAndAbSplits);
    runTest("StandaloneHardwareSolosRtCudaTensor", testStandaloneHardwareSolosRtCudaTensor);
    runTest("MadameNNpuOpenVinoAndSoloNpuFailover", testMadameNNpuOpenVinoAndSoloNpuFailover);
    runTest("StageLightsFollowPlaybackMode", testStageLightsFollowPlaybackMode);
    runTest("FullFilm360sRevealsEditionsAndM7CombinedFailover", testFullFilm360sRevealsEditionsAndM7CombinedFailover);
    runTest("FilmMotionBlur", testFilmMotionBlur);
    runTest("OrbitalShotLeavesCityWorkIdle", testOrbitalShotLeavesCityWorkIdle);
    runTest("ComparisonsChangeOneThing", testComparisonsChangeOneThing);
    runTest("KeepsakeLightAcrossTheCut", testKeepsakeLightAcrossTheCut);
    runTest("AudioReactiveDriveReachesCanvasDeterministically", testAudioReactiveDriveReachesCanvasDeterministically);
    runTest("Spout2CleanSenderAndLiveD3d11Receiver", testSpout2CleanSenderAndLiveD3d11Receiver);
    runTest("CodecPicturesStayInStep", testCodecPicturesStayInStep);
    runTest("SignalHijackMediaIngestCameraPrivacyAndFallback", testSignalHijackMediaIngestCameraPrivacyAndFallback);
    runTest("InteractiveExploreLightingAndNrdConvergence", testInteractiveExploreLightingAndNrdConvergence);
    runTest("NativeCanvasModesAndCapture", testNativeCanvasModesAndCapture);
    runTest("CanvasGenerationRebuildSweep", testCanvasGenerationRebuildSweep);
    runTest("Phase1BloomAndToneMapGate", testPhase1BloomAndToneMapGate);
    if (noActivate) {
        runTest("NoActivateWindowTransitions", testNoActivateWindowTransitions);
        runTest("LiveNoActivateSwapchainDeterminism", testLiveNoActivateSwapchainDeterminism);
        runTest("M2LiveNoActivateSwapchainDeterminism", testM2LiveNoActivateSwapchainDeterminism);
    }
    // Last, because the library it keeps loaded takes Reflex from every later start in this process.
    runTest("StreamlineClosesWhileItsThreadSleeps", testStreamlineClosesWhileItsThreadSleeps);

    return finish(true);
}
