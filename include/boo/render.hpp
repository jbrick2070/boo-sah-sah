#pragma once

#include "boo/api.hpp"
#include "boo/audio.hpp"
#include "boo/benchmark.hpp"
#include "boo/capabilities.hpp"
#include "boo/city_draw_stats.hpp"
#include "boo/director.hpp"
#include "boo/health.hpp"
#include "boo/frame_generation.hpp"
#include "boo/reflex_warp.hpp"
#include "boo/gpu_sensors.hpp"
#include "boo/live_accelerators.hpp"
#include "boo/neural_rendering.hpp"
#include "boo/flow_smoke.hpp"
#include "boo/physx_suite.hpp"
#include "boo/settings.hpp"
#include "boo/results_benchmark.hpp"

#include <array>
#include <atomic>
#include <cstdint>
#include <functional>
#include <memory>
#include <string>
#include <vector>

struct HWND__;
using HWND = HWND__*;

namespace boo {

struct GpuPassTimingsMs {
    double totalMs = 0.0;
    double sceneMs = 0.0;
    double fogMs = 0.0; // Subinterval of sceneMs when froxel volumetric fog runs
    double bloomMs = 0.0;
    double compositeMs = 0.0;
    double presentPassMs = 0.0;
};

enum class DirectorHudBackend : uint32_t { Off, Warming, Npu, Cpu, Scripted, Faulted };

inline DirectorHudBackend classifyDirectorHudBackend(const HardwareResult& result) noexcept {
    if (result.health == HealthState::Probing) return DirectorHudBackend::Warming;
    if (result.status == BackendStatus::Faulted) return DirectorHudBackend::Faulted;
    if (result.status == BackendStatus::Unavailable || result.diagnosticCode == "DISABLED_BY_FLAG")
        return DirectorHudBackend::Off;
    if (result.successfullyExecutedTestWork) {
        if (result.status == BackendStatus::Accelerated) return DirectorHudBackend::Npu;
        if (result.activeBackend.starts_with("OpenVINO_CPU")) return DirectorHudBackend::Cpu;
    }
    return DirectorHudBackend::Scripted;
}

// Telemetry packet uploaded each frame to the procedural D3D12 HUD shader
// to render crisp on-screen numbers, progress bars, engine badges, audio spectrum, and benchmark gauges.
struct HudTelemetrySnapshot {
    double filmTimeSeconds = 0.0;
    double durationSeconds = 60.0;
    uint32_t actIndex = 0;
    uint32_t totalActs = 3;
    float actProgress01 = 0.0f;
    float fps = 60.0f;
    float gpuFrameMs = 0.5f;
    float p95FrameMs = 1.0f;
    std::array<float, 16> recentGpuMs{};
    float volumePercent = -1.0f;
    RendererFeatureState frameGenerationState = RendererFeatureState::Unavailable;
    uint32_t maxGeneratedFrames = 0;
    uint32_t framesActuallyPresented = 0;
    RendererFeatureState reflexState = RendererFeatureState::Unavailable;
    float renderedFps = 0.f;
    float displayedFps = 0.f;
    float vramUsedMb = 128.0f;
    float vramBudgetMb = 12288.0f;
    bool audioClockActive = false;
    bool muted = false;
    bool paused = false;
    bool loopEnabled = false;
    bool filmEnded = false;   // the film has played to its end: the transport offers PLAY AGAIN
    QualityPresetId preset = QualityPresetId::Balanced;
    Edition edition = Edition::Family;
    PlaybackMode playbackMode = PlaybackMode::FullFilm;
    DirectorMoodState mood{};
    AudioBandSnapshot audioBands{};
    uint32_t canvasWidth = 1920;
    uint32_t canvasHeight = 1080;
    uint32_t swapchainBits = 8;

    // Engine status codes: 0=Accelerated, 1=Substituted, 2=Degraded, 3=Unavailable, 4=Faulted
    std::array<BackendStatus, kEngineKindCount> engineStatus{};

    // Live-scene hardware attribution telemetry (0=RT, 1=CUDA, 2=Tensor, 3=Codec) — strictly separate from `B` bench!
    AbCompareEngine abCompareEngine = AbCompareEngine::RT;
    bool codecSignalHijackActive = false;
    bool liveCameraActive = false;
    std::array<LivePillarTelemetry, 4> livePillars{};
    DirectorHudBackend directorBackend = DirectorHudBackend::Off;
    float directorRateHz = 0.0f;
    float npuInferMs = 0.0f;
    float npuResultAgeMs = 0.0f;
    uint64_t npuCompletedInferences = 0;

    // Standalone offscreen numerical benchmark bar readouts (`B` sweep: RT, CUDA, Tensor, NVENC)
    bool benchRunning = false;
    bool benchHasResults = false;
    float benchOverallProgress01 = 0.0f;
    uint32_t benchActiveCategory = 0;
    std::array<float, 4> benchPrimaryValues{0.0f, 0.0f, 0.0f, 0.0f};   // RT MRays/s, CUDA MPart/s, Tensor TFLOPS, NVENC FPS
    std::array<float, 4> benchFallbackValues{0.0f, 0.0f, 0.0f, 0.0f};  // HLSL substitute comparison values
    std::array<float, 4> benchBarFill01{0.0f, 0.0f, 0.0f, 0.0f};       // Normalized [0..1] progress/meter fill
    std::array<uint32_t, 4> benchVerifiedFlags{0, 0, 0, 0};

    // Neural rendering dashboard rows (top-left table, below Real-Time Graphics)
    NeuralRenderingStats neural{};
    uint32_t dashboardPanel = 0; // 0 full table, 1 mini strip, 2 hidden tab
    GpuSensorReading gpuSensors{}; // NVML temperature, power, clocks, load; CPU load
    uint32_t gpuWorkout = 0;       // workout dial level 0..10
    uint32_t flockFormation = 0;   // FlockFormation index
    uint32_t flockSpecies = 0;     // 0 black kite, 1 great egret
    bool birdCam = false;          // bird camera on
    uint32_t birdCount = 0;        // birds drawn last frame (authored + workout flock)
    uint32_t workoutState = 0;     // 0 steady, 1 releasing birds, 2 held back by the frame-rate floor
    uint32_t workoutFloorFps = 0;  // the floor, whole frames a second (0 = none)
    bool fullscreen = false;       // the window covers the whole display
    uint32_t physxGenre = 0;       // PhysX suite genre on the dial (boo/physx_genres.hpp)
    PhysxStats physx{};            // the active genre's figures
    BakedClothInfo bakedCloth{};   // baked PhysX cloth on screen: the row reads BAKED when the dial is off
    float fullscreenPill = 0.0f;   // opacity of the top-right FULL SCREEN / EXIT FULL SCREEN pill
    float presetBannerAlpha = 0.0f; // opacity of the top-center Q preset + live resolution banner
    bool qualityStabilized = false; // true when QualityLadder stepped below viewer-chosen preset or safety resolution
    bool qualityLocked = false;     // true when discrete-GPU --lock-quality is active
    float qualityStabilizePulse = 0.0f; // 4 s gentle accent pulse [1..0] after an automatic quality stabilization step
    // Reflex 2 & Frame Warp live latency telemetry + HUD section controls
    ReflexLatencyMetrics reflexMetrics{};
    bool reflexAbCompare = false;
    bool reflexPanDemo = false;
    bool reflexFreeLook = false;
    bool reflexPanelExpanded = true;
};

// Holds the Q preset/resolution banner at full opacity for 3.5 s, then fades smoothly over 0.5 s.
struct PresetBannerTimer {
    static constexpr double kHoldSeconds = 3.5;
    static constexpr double kFadeSeconds = 0.5;
    bool active = false;
    bool pendingStart = false;
    double startedAtSeconds = 0.0;

    void arm() noexcept {
        active = true;
        pendingStart = true;
    }
    void trigger(double nowSeconds) noexcept {
        active = true;
        pendingStart = false;
        startedAtSeconds = nowSeconds;
    }
    // Non-consuming read for rendering before present; keeps pendingStart armed until a visible frame presents.
    float previewAlpha(double nowSeconds) const noexcept {
        if (!active) return 0.0f;
        if (pendingStart) return 1.0f;
        const double elapsed = nowSeconds - startedAtSeconds;
        if (elapsed <= kHoldSeconds) return 1.0f;
        const double fadeElapsed = elapsed - kHoldSeconds;
        if (fadeElapsed >= kFadeSeconds) return 0.0f;
        return static_cast<float>(1.0 - (fadeElapsed / kFadeSeconds));
    }
    // Commit the hold start clock only once a frame actually presents visibly.
    void commitVisibleStart(double nowSeconds) noexcept {
        if (!active) return;
        if (pendingStart) {
            startedAtSeconds = nowSeconds;
            pendingStart = false;
        } else if ((nowSeconds - startedAtSeconds) >= (kHoldSeconds + kFadeSeconds)) {
            active = false;
        }
    }
    float alpha(double nowSeconds) noexcept {
        const float a = previewAlpha(nowSeconds);
        commitVisibleStart(nowSeconds);
        return a;
    }
};

class D3D12Context {
public:
    static constexpr uint32_t kFrameCount = 3; // Triple-buffered flip-model swap chain (Section 3.1)
    // Fatal WARP queue retirement failure; resources may still be in use.
    static constexpr uint32_t kWarpRetirementFailureExitCode = 4319;

    D3D12Context();
    ~D3D12Context();

    D3D12Context(const D3D12Context&) = delete;
    D3D12Context& operator=(const D3D12Context&) = delete;

    bool initialize(
        HWND hwnd,
        uint32_t width,
        uint32_t height,
        bool forceWarp,
        bool enableDebugLayer,
        std::string* outError = nullptr);

    void shutdown() noexcept;

    // The adapter shares the PC's memory (integrated graphics).
    bool integratedAdapter() const noexcept;

    // A benchmark child opens only the caller's adapter and initializes only its requested runtime.
    void selectBenchmarkAdapter(const BenchmarkRequest& request) noexcept { benchmark_ = request; }
    const std::optional<BenchmarkRequest>& benchmark() const noexcept { return benchmark_; }
    // Off for a light start: no ray tracing pipelines, structures or denoisers are built, and the film
    // draws with the raster substitutes. Set before the effects are created.
    void setRayTracingAllowed(bool allowed) noexcept { rayTracingAllowed_ = allowed; }
    bool rayTracingAllowed() const noexcept { return rayTracingAllowed_; }
    // Diagnostics: initialize() takes the integrated (power-saving) adapter first, to try a weaker GPU.
    void preferLowPowerAdapter(bool prefer) noexcept { lowPowerAdapter_ = prefer; }
    // Diagnostics: skip attaching any bundled .psdb explicit shader cache on this launch.
    void setDisablePsdb(bool disable) noexcept { disablePsdb_ = disable; }

    // Diagnostics: the driver ignores its shader caches for the rest of this run, so start-up compiles
    // every pipeline as it does on the first start after an update (the install folder changes with
    // each version). Windows allows it only in Developer Mode; returns false with the reason otherwise.
    bool bypassShaderCaches(std::string* reason = nullptr);

    struct ShaderCacheStats {
        bool explicitPsdbSupported = false;
        bool explicitPsdbLoaded = false;
        bool defaultPsdbRegistered = false;
        bool psdbDisabledByOption = false;
        bool statsApiSupported = false;
        uint32_t agilitySdkVersion = 0;
        std::string adapterFamily;
        std::string psdbFilename;
        std::string statusCode;
        std::string statusDetail;
        uint32_t psoCreated = 0;
        uint32_t psoPsdbHits = 0;
        uint32_t psoPsdbCacheMissed = 0;
        uint32_t psoTotalCacheMissed = 0;
        uint32_t psoCacheUnknown = 0;
        uint32_t stateObjectsCreated = 0;
    };
    std::optional<ShaderCacheStats> queryShaderCacheStats() const noexcept;

    bool resize(uint32_t width, uint32_t height);
    // Viewer callbacks dispatch window messages and may cancel before opening a frame.
    bool beginFrame(const std::function<bool()>& keepWaiting = {});
    void beginSimulation(FrameGenerationMode mode, ReflexMode reflex,
                         bool exploreActive = false, bool reflexAbActive = false,
                         bool pausedAccumulating = false);
    void recordInputSample();
    void recordCameraConstructed(const M1CameraState& camera, uint32_t width, uint32_t height);
    void endSimulation();
    // Submits primary scene work, waits on scene completion while polling fresh raw input,
    // and opens the lightweight secondary warp/present command list right before scanout.
    bool flushSceneAndWaitForLateWarp(const std::function<void()>& pollInputFn, double& outSceneWaitMs);
    bool allowTearing() const noexcept;
    bool lateWarpSubmittedThisFrame() const noexcept;
    double lastWarpSubmitToPresentMs() const noexcept;
    FrameGenerationStats frameGenerationStats() const noexcept;
    bool frameGenerationInputsNeeded() const noexcept;
    void setFrameGenerationScene(const M1CameraState& camera,void* depth,void* motion,uint32_t width,uint32_t height,const float* jitter,bool reset);
    bool bindFrameGenerationTargets();
    void finishFrameGenerationInputs();
    void bindSwapchainRenderTarget() noexcept;
    // Slots: 1=sceneEnd, 2=bloomEnd, 3=compositeEnd, 5=fogBegin, 6=fogEnd (0=start, 4=presentEnd are automatic).
    void writePassTimestamp(uint32_t passSlot) noexcept;
    void setGraphicsFeatureSwitches(const GraphicsFeatureSwitches& switches) noexcept { graphicsSwitches_ = switches; }
    GraphicsFeatureSwitches graphicsFeatureSwitches() const noexcept { return graphicsSwitches_; }
    bool endFrameAndPresent(bool vsync, double& outLastCompletedGpuMs);
    bool lastPresentationVisible() const noexcept;
    bool executeSingleCommandListAndWait(
        const std::function<void(void* cmdList)>& recordFn,
        std::string* outError = nullptr);
    // A failed/expired fence wait quarantines this context until initialize().
    bool waitForGpu(const char* callerActivity = "waitForGpu: unspecified caller") noexcept;
    // Optional main-thread activity tag observed by the stall watchdog. The
    // pointer must outlive this context; updates are lock-free atomic stores.
    void setActivityTag(std::atomic<const char*>* tag) noexcept;
    // Quarantine without reusing allocators, then drain submitted work even after
    // a synchronization failure. If draining fails, remove this D3D12 device
    // before callers release its resources. True means drained; false means removed.
    bool retireGpuForShutdown() noexcept;
    // Best-effort diagnostics export before the fatal WARP retirement exit.
    void setFatalRetirementHandler(std::function<void()> handler) { fatalRetirementHandler_ = std::move(handler); }

    // Deterministic lifecycle fault; drains submitted work and simulates removal
    // without resetting the physical GPU or affecting other applications.
    bool injectDeviceLostForTest() noexcept;
    bool injectSynchronizationFailureForTest() noexcept;

    bool checkDeviceHealthy(std::string* outReason = nullptr) const;
    struct VideoMemoryInfo {
        uint64_t usageBytes = 0;
        uint64_t budgetBytes = 0;
    };
    VideoMemoryInfo queryLocalVideoMemory() const noexcept;
    uint64_t queryEstimatedAppVramBytes() const noexcept { return queryLocalVideoMemory().usageBytes; }

    void* deviceRaw() const noexcept;
    void* commandQueueRaw() const noexcept;
    void* commandListRaw() const noexcept;
    bool ensureNgxRuntime(const std::filesystem::path& folder);

    uint32_t width() const noexcept { return width_; }
    uint32_t height() const noexcept { return height_; }
    uint32_t backBufferDxgiFormat() const noexcept;
    uint32_t swapchainChannelBits() const noexcept;
    uint32_t currentBackBufferIndex() const noexcept;
    GpuPassTimingsMs lastPassTimings() const noexcept;
    uint32_t debugErrorCount() const;
    uint32_t debugWarningCount() const;
    bool debugLayerActive() const noexcept;

    const std::string& adapterName() const noexcept { return adapterName_; }
    uint32_t adapterDeviceId() const noexcept { return deviceId_; }
    uint32_t adapterVendorId() const noexcept { return vendorId_; } // PCI vendor; 0x10DE is NVIDIA
    uint64_t dedicatedVideoMemoryBytes() const noexcept { return dedicatedVideoMemoryBytes_; }
    int32_t adapterLuidLow() const noexcept { return luidLow_; }
    int32_t adapterLuidHigh() const noexcept { return luidHigh_; }
    bool isWarp() const noexcept { return isWarp_; }
    uint64_t presentCount() const noexcept { return presentCount_; }
    uint64_t presentStallCount() const noexcept { return presentStallCount_; }

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
    uint32_t width_ = 0;
    uint32_t height_ = 0;
    GraphicsFeatureSwitches graphicsSwitches_{};
    std::string adapterName_;
    int32_t luidLow_ = 0;
    int32_t luidHigh_ = 0;
    uint32_t vendorId_ = 0;
    uint32_t deviceId_ = 0;
    uint64_t dedicatedVideoMemoryBytes_ = 0;
    bool isWarp_ = false;
    bool lowPowerAdapter_ = false;
    bool disablePsdb_ = false;
    std::optional<BenchmarkRequest> benchmark_;
    bool rayTracingAllowed_ = true;
    std::function<void()> fatalRetirementHandler_;
    std::atomic<const char*>* activityTag_ = nullptr;
    uint64_t presentCount_ = 0;
    uint64_t presentStallCount_ = 0;
};

class M0TestVisualEffect final : public IEffect {
public:
    M0TestVisualEffect(D3D12Context& d3d, bool forceEmbeddedFallbackShader, bool simulateInitFailure = false);
    ~M0TestVisualEffect() override;

    const char* name() const noexcept override {
        if (d3d_.isWarp() && !fallbackMode_) return "WARP_ProceduralDiagnostic";
        return fallbackMode_ ? "M0_SafeFallbackVisual" : "M0_GlassOrchidTestVisual";
    }
    HardwareResult probeAndInitialize() override;
    void preload(double atFilmTime) override;
    void resetTo(double filmTime) override;
    void render(const FrameContext& ctx) override;
    void shutdown() noexcept override;

    void setHudTelemetry(const HudTelemetrySnapshot& snapshot) noexcept override { hud_ = snapshot; }
    bool isUsingEmbeddedFallbackShader() const noexcept override { return usingEmbeddedBytecode_; }
    bool ownsLiveEngineStatus(EngineKind kind) const noexcept override { return kind == EngineKind::RT && d3d_.isWarp(); }
    bool queryLiveEngineStatus(EngineKind kind, HardwareResult& outStatus) const noexcept override;

private:
    struct Impl;
    D3D12Context& d3d_;
    bool fallbackMode_ = false;
    bool simulateInitFailure_ = false;
    bool usingEmbeddedBytecode_ = false;
    HudTelemetrySnapshot hud_{};
    LateInputPollCallback lateInputPollFn_;
    LateCameraSampleCallback lateCameraSampleFn_;
    LateWarpFrameOutput lastLateWarpOutput_{};
    std::unique_ptr<Impl> impl_;
};

// Milestone M1 60-Second Taipei -> Enamel Monolith -> Glass Orchid Vertical Slice Renderer:
// 4-Pass Architecture:
//   Pass 1: 96-instance Dynamic Multi-Mesh TLAS + DXR 1.1 Inline RayQuery (or SM 6.0 Analytic Substitute) -> SceneHDR (FP16)
//   Pass 2: 3-Mip Dual-Kawase HDR Bloom (Downsample + Additive Tent Upsample) -> BloomMip0 (FP16)
//   Pass 3: Chroma-Preserving Filmic Tonemap + IEC sRGB + Sample-Deterministic IGN Dither -> CanvasClean (16:9 R10G10B10A2_UNORM)
//   Pass 4: 16:9 Aspect-Preserving Catmull-Rom Blit (with isolated A/B compare buffer) + 10/8-bit Dither + Live HUD -> Swapchain RTV
class M1TaipeiSliceEffect final : public IEffect {
public:
    M1TaipeiSliceEffect(
        D3D12Context& d3d,
        const QualityPresetSpec& initialSpec,
        bool disableRT,
        bool simulateInitFailure = false,
        bool disableCUDA = false,
        bool disableTensor = false,
        bool disableCodec = false,
        bool enableCodecHijack = false,
        bool trilogy = false,
        bool injectMeshFailure = false,
        ShowVisualMode visualMode = ShowVisualMode::M1Slice60s);
    ~M1TaipeiSliceEffect() override;

    ShowVisualMode visualMode() const noexcept;

    const char* name() const noexcept override { return "M1_TaipeiGlassOrchidSlice"; }
    HardwareResult probeAndInitialize() override;
    void preload(double atFilmTime) override;
    void resetTo(double filmTime) override;
    void render(const FrameContext& ctx) override;
    void shutdown() noexcept override;

    void onSceneBoundary(uint32_t actIndex, double filmTimeSeconds) noexcept override;
    bool needsCanvasResize(const QualityPresetSpec& spec) const noexcept;
    bool syncPresetBeforeFrame(const QualityPresetSpec& spec, bool allowImmediateResize) override;
    void setHudTelemetry(const HudTelemetrySnapshot& snapshot) noexcept override { hud_ = snapshot; }
    void setDisableRt(bool disable) noexcept override;
    void setDisableCuda(bool disable) noexcept override;
    void setDisableTensor(bool disable) noexcept override;
    void setDisableCodec(bool disable) noexcept override;
    void setCodecSignalHijackActive(bool active) noexcept override;
    void setAbCompareEngine(AbCompareEngine engine) noexcept override;
    void setGraphicsFeatureSwitches(const GraphicsFeatureSwitches& switches) noexcept;
    GraphicsFeatureSwitches graphicsFeatureSwitches() const noexcept { return graphicsSwitches_; }

    bool isRtDisabled() const noexcept { return disableRT_; }
    bool isCudaDisabled() const noexcept { return disableCUDA_; }
    bool isTensorDisabled() const noexcept { return disableTensor_; }
    bool isCodecDisabled() const noexcept { return disableCodec_; }
    bool isCodecSignalHijackActive() const noexcept { return codecHijackActive_; }
    AbCompareEngine abCompareEngine() const noexcept { return abCompareEngine_; }
    bool lastRenderHadSecondPass() const noexcept { return lastRenderHadSecondPass_; }
    LivePillarTelemetry livePillarTelemetry(size_t pillarIndex) const noexcept;

    bool ownsLiveEngineStatus(EngineKind kind) const noexcept override {
        return kind == EngineKind::RT || kind == EngineKind::CUDA ||
               kind == EngineKind::Tensor || kind == EngineKind::Codec;
    }
    bool queryLiveEngineStatus(EngineKind kind, HardwareResult& outStatus) const noexcept override;

    bool captureClean(const FrameContext& ctx, const std::filesystem::path& directory, std::string* error) override;
    void setExternalNv12Frame(const uint8_t* nv12Bytes, size_t byteCount, uint64_t frameSeq) noexcept;
    void clearExternalNv12Frame() noexcept;
    bool hasExternalMediaFrame() const noexcept;
    void* canvasCleanResourceRaw() const noexcept;
    uint32_t canvasWidth() const noexcept;
    uint32_t canvasHeight() const noexcept;
    uint32_t lastVerifiedRayHits() const noexcept;
    bool canAccumulateExplore() const noexcept;
    RendererFeatureState pathTracingState() const noexcept;
    NeuralRenderingStats neuralRenderingStats() const;
    FlowSmokeStats physxSmokeStats() const; // PhysX suite: NVIDIA Flow smoke
    RendererFeatureState dlssState() const noexcept;
    RendererFeatureState rayReconstructionState() const noexcept;
    BenchmarkReason dlssBenchmarkAvailability() const noexcept;
    uint32_t dlssInputWidth() const noexcept;
    uint32_t dlssInputHeight() const noexcept;
    uint32_t activeDenoiseMode() const noexcept;
    uint32_t birdCount() const noexcept;
    uint32_t workoutBirdCapacity() const noexcept; // workout birds the buffers have room for
    const std::vector<CityCollisionBox>& cityCollision(uint32_t* act) const noexcept; // see TrilogyMeshRenderer
    BakedClothInfo bakedCloth() const noexcept;     // see TrilogyMeshRenderer
    std::vector<CityCollisionBox> buildCityCollision(uint32_t act);
    bool reserveWorkoutBirds(uint32_t birds);      // make room for more; call between frames
    FlockFocus flockFocus() const noexcept;
    bool hasAllAuthoredSceneAssets() const noexcept;
    CityDrawStats lastCityDrawStats() const noexcept;

    // Exactly one canonical offscreen draw. Query data and feature evidence are consumed only after its fence.
    BenchmarkReason drawBenchmarkFrame(const FrameContext&, const ResultsSample&, BenchmarkSnapshot&, double& milliseconds);

    // One tiled progressive sample, retired before returning its GPU duration.
    BenchmarkReason drawRenderTestFrame(const FrameContext&, double& milliseconds);

    // Late-latch Frame Warp callbacks (used only when ReflexMode::FrameWarp is active onscreen).
    struct LateWarpFrameOutput {
        bool executed = false;
        bool officialLatewarp = false;
        float shiftPx = 0.0f;
        float edgeFillPct = 0.0f;
        double sceneWaitMs = 0.0;
        int64_t lateSampleQpc = 0;
    };
    using LateInputPollCallback = std::function<void()>;
    using LateCameraSampleCallback = std::function<FrameWarpCameraPose(
        const FrameWarpCameraPose& renderedPose, int64_t& outSampleQpc)>;
    void setLateWarpCallbacks(LateInputPollCallback pollFn, LateCameraSampleCallback sampleFn) noexcept;
    LateWarpFrameOutput lastLateWarpOutput() const noexcept { return lastLateWarpOutput_; }

    // Deterministic offscreen Passes 1-3 execution + CanvasClean RGBA8/RGB10 readback for headless regression testing.
    bool renderHeadlessCanvasForTest(
        const FrameContext& ctx,
        std::vector<uint8_t>& outRgba,
        uint32_t& outWidth,
        uint32_t& outHeight,
        std::string* outError = nullptr,
        std::vector<uint32_t>* outRgb10 = nullptr);

    // Reads back the canonical CanvasClean texture produced by the most recent live swapchain render() without re-rendering.
    // Tests inspect linear FP16 output before UNORM conversion can hide NaN/Inf.
    bool readSceneHdrFiniteForTest(uint64_t& nonFiniteComponents, std::string* error = nullptr);
    bool readLastRenderedCanvasForTest(
        std::vector<uint8_t>& outRgba,
        uint32_t& outWidth,
        uint32_t& outHeight,
        std::string* outError = nullptr,
        std::vector<uint32_t>* outRgb10 = nullptr,
        bool comparisonCanvas = false);

    // Executes canonical CanvasClean + isolated A/B comparison buffer for headless A/B architecture verification.
    bool renderHeadlessAbCompareForTest(
        const FrameContext& ctx,
        std::vector<uint8_t>& outCleanRgba,
        std::vector<uint8_t>& outAbCompareRgba,
        uint32_t& outWidth,
        uint32_t& outHeight,
        std::string* outError = nullptr,
        std::vector<uint32_t>* outCleanRgb10 = nullptr,
        std::vector<uint32_t>* outAbCompareRgb10 = nullptr);

    // Executes the complete 4-pass live pipeline (Passes 1-3 + optional A/B or Codec round-trip + Pass 4 HUD/A-B Present)
    // into an offscreen RGBA8 presentation target for deterministic live-HUD and 4-pillar A/B verification & captures.
    struct SoloWipeCaptureStatus {
        bool engaged = false;
        AbCompareEngine engine = AbCompareEngine::RT;
        float splitRatio = 0.5f;
    };
    bool renderHeadlessPresentedFrameForTest(
        const FrameContext& ctx,
        const HudTelemetrySnapshot& hud,
        uint32_t presentWidth,
        uint32_t presentHeight,
        std::vector<uint8_t>& outPresentedRgba,
        std::string* outError = nullptr,
        SoloWipeCaptureStatus* wipeStatus = nullptr);
    bool hasCleanCapturePipelineForTest() const noexcept;
    uint32_t canvasBloomCountForTest() const noexcept;
    uint64_t canvasBundleBytesForTest() const noexcept;
    bool froxelFogPipelinesReadyForTest() const noexcept;
    bool froxelFogVolumesAllocatedForTest() const noexcept;
    uint64_t froxelFogDispatchCountForTest() const noexcept;
    bool froxelFogLastActiveForTest() const noexcept;

private:
    struct Impl;
    D3D12Context& d3d_;
    QualityPresetSpec activeSpec_{};
    bool disableRT_ = false;
    bool disableCUDA_ = false;
    bool disableTensor_ = false;
    bool disableCodec_ = false;
    bool codecHijackActive_ = false;
    AbCompareEngine abCompareEngine_ = AbCompareEngine::RT;
    GraphicsFeatureSwitches graphicsSwitches_{};
    bool lastRenderHadSecondPass_ = false;
    bool simulateInitFailure_ = false;
    HudTelemetrySnapshot hud_{};
    LateInputPollCallback lateInputPollFn_;
    LateCameraSampleCallback lateCameraSampleFn_;
    LateWarpFrameOutput lastLateWarpOutput_{};
    std::unique_ptr<Impl> impl_;
};

} // namespace boo
