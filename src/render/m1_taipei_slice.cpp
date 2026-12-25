#include "boo/render.hpp"
#include "boo/startup_progress.hpp"
#include "boo/pipeline_compiler.hpp"
#include "boo/dlss_bridge.hpp"
#include "boo/city_modules.hpp"
#include "boo/cues.hpp"
#include "boo/logging.hpp"
#include "boo/mapped_write.hpp"
#include "boo/m1_scene.hpp"
#include "m1_post.hpp"
#include "boo/neural_rendering.hpp"
#include "boo/flow_smoke.hpp"
#include "froxel_fog.hpp"
#include "motion_blur.hpp"
#include "boo/wind_field.hpp"
#include "bird_flight.hpp"
#include "boo/trilogy_renderer.hpp"
#include "boo/ui_text.hpp"
#include "../../assets/shaders/m1_hud_layout.h"

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <d3d12.h>
#include "boo/d3d12_psdb_helpers.hpp"
#include <dxgi1_6.h>
#include <wrl/client.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <future>
#include <limits>
#include <memory>
#include <optional>
#include <stdexcept>
#include <vector>

namespace boo {

using Microsoft::WRL::ComPtr;

namespace {

constexpr uint32_t kNumTlasInstances = 112;
constexpr uint32_t kNumBlasMeshes    = 5;

constexpr uint32_t bloomLevelsFor(QualityPresetId preset) noexcept {
    switch (preset) {
        case QualityPresetId::Lite:           return 1u;
        case QualityPresetId::Safe:           return 3u;
        case QualityPresetId::Balanced:       return 4u;
        case QualityPresetId::Showcase:       return 6u;
        case QualityPresetId::Experimental4K: return 6u;
    }
    return 4u;
}

constexpr uint32_t bloomRtvIndex(uint32_t mip) noexcept {
    return (mip < 3u) ? (2u + mip) : (5u + mip);
}

struct AbComparisonPlan {
    bool matchedResolve = false;
    bool compareDirector = false;
    bool secondPass = false;
    bool abDxr = false;
    bool abCuda = false;
    bool abTensor = false;
    bool skipParticleSim = true;
    bool skipTensorUpdate = true;
    bool secondPairedCapture = false;
    bool soloNeuralComparison = false;
};

constexpr AbComparisonPlan planAbComparison(
    bool abSplitActive,
    AbCompareEngine abEngine,
    bool canonDxr,
    bool canonCuda,
    bool canonTensor,
    bool soloVerified,
    bool sameProducers,
    bool headless,
    bool rtAccelerated = false,
    bool cudaVerified = false,
    bool tensorVerified = false) noexcept {
    AbComparisonPlan p{};
    p.matchedResolve = abSplitActive && (abEngine == AbCompareEngine::CUDA || abEngine == AbCompareEngine::Tensor);
    p.compareDirector = abSplitActive && abEngine == AbCompareEngine::NPU;
    if (!abSplitActive || abEngine == AbCompareEngine::Codec) return p;
    if (!headless) {
        if (abEngine == AbCompareEngine::RT && !rtAccelerated) return p;
        if (abEngine == AbCompareEngine::CUDA && !cudaVerified) return p;
        if (abEngine == AbCompareEngine::Tensor && !(soloVerified || tensorVerified)) return p;
    }
    p.secondPass = true;
    p.abDxr = (abEngine == AbCompareEngine::RT) ? false : canonDxr;
    p.abCuda = (abEngine == AbCompareEngine::CUDA && !sameProducers) ? false : canonCuda;
    p.abTensor = (abEngine == AbCompareEngine::Tensor && !soloVerified && !sameProducers) ? false : canonTensor;
    p.skipParticleSim = headless ? (p.abCuda == canonCuda) : (abEngine != AbCompareEngine::CUDA || sameProducers);
    p.skipTensorUpdate = headless ? (p.abTensor == canonTensor) : (abEngine != AbCompareEngine::Tensor || soloVerified || sameProducers);
    p.secondPairedCapture = headless ? soloVerified : (abEngine == AbCompareEngine::Tensor && soloVerified);
    p.soloNeuralComparison = soloVerified && abEngine == AbCompareEngine::Tensor;
    return p;
}

static_assert(bloomPrefilterGainM(1u) == 1.000000f);
static_assert(bloomPrefilterGainM(3u) > 1.014506f && bloomPrefilterGainM(3u) < 1.014508f);
static_assert(bloomPrefilterGainM(4u) > 0.847411f && bloomPrefilterGainM(4u) < 0.847413f);
static_assert(bloomPrefilterGainM(6u) > 0.720299f && bloomPrefilterGainM(6u) < 0.720301f);

constexpr float bloomConstantFieldMipEnergy(uint32_t levels, uint32_t targetMip) noexcept {
    const uint32_t n = (levels < 1u) ? 1u : (levels > kNumBloomMips ? kNumBloomMips : levels);
    const uint32_t m = targetMip < n ? targetMip : (n - 1u);
    float val = bloomPrefilterGainM(n);
    for (int i = static_cast<int>(n) - 2; i >= static_cast<int>(m); --i) {
        val = bloomPrefilterGainM(n) + val * (kBloomUpsampleWeights[static_cast<size_t>(i + 1)] /
                                              kBloomUpsampleWeights[static_cast<size_t>(i)]);
    }
    return val;
}
constexpr bool bloomNear(float a, float b, float eps = 1e-3f) noexcept {
    return (a > b ? a - b : b - a) <= eps;
}
static_assert(bloomNear(bloomConstantFieldMipEnergy(1u, 0u), 1.0000f));
static_assert(bloomNear(bloomConstantFieldMipEnergy(3u, 0u), 2.5725f));
static_assert(bloomNear(bloomConstantFieldMipEnergy(4u, 0u), 2.5725f));
static_assert(bloomNear(bloomConstantFieldMipEnergy(6u, 0u), 2.5725f));
static_assert(bloomNear(0.5f * (bloomConstantFieldMipEnergy(1u, 0u) + bloomConstantFieldMipEnergy(1u, 0u)) * 1.000000f, 1.0000f));
static_assert(bloomNear(0.5f * (bloomConstantFieldMipEnergy(3u, 2u) + bloomConstantFieldMipEnergy(3u, 2u)) * 2.535714f, 2.5725f));
static_assert(bloomNear(0.5f * (bloomConstantFieldMipEnergy(4u, 2u) + bloomConstantFieldMipEnergy(4u, 3u)) * 2.218407f, 2.5725f));
static_assert(bloomNear(0.5f * (bloomConstantFieldMipEnergy(6u, 2u) + bloomConstantFieldMipEnergy(6u, 3u)) * 1.553557f, 2.5725f));
constexpr uint32_t kFrameSlots       = D3D12Context::kFrameCount;
constexpr uint32_t kHeadlessSlot     = kFrameSlots;
constexpr uint32_t kTotalUploadSlots = kFrameSlots + 1u;
constexpr float    kPi               = 3.14159265358979323846f;
constexpr float    kTwoPi            = 6.28318530717958647692f;

struct alignas(16) GpuM1Vertex {
    float posAndU[4]{};  // xyz = object position, w = surface u in [0,1]
    float normAndV[4]{}; // xyz = object smooth normal, w = surface v in [0,1]
};
static_assert(sizeof(GpuM1Vertex) == 32, "GpuM1Vertex must be 32 bytes");

struct MeshSlice {
    uint32_t baseIndex = 0;
    uint32_t indexCount = 0;
};

struct alignas(16) GpuM1SceneConstants {
    float camEye[3]{};
    float fovY = 0.92f;
    float camRight[3]{};
    float aspect = 16.0f / 9.0f;
    float camUp[3]{};
    float filmTime = 0.0f;
    float camForward[3]{};
    float revealOpen01 = 0.0f;
    uint32_t canvasWidth = 1920;
    uint32_t canvasHeight = 1080;
    uint32_t expectSeq = 0;
    uint32_t sceneFlags = 0;
    float emissivePulse = 0.0f;
    float moodIntensity = 0.5f;
    uint32_t shotIndex = 0;
    uint32_t deterministicSeed = 0;
    uint32_t meshBaseIndices[4]{0, 0, 0, 0};
};
static_assert(sizeof(GpuM1SceneConstants) == 112, "GpuM1SceneConstants must be 28 DWORDs (112 bytes)");

struct GpuRotorWashConstants {
    float hubs[6][4]{};  // World-space rotor centers and vortex radius
    float axisAndMotion[4]{};  // Downwash direction, motion scale (zero outside Shenzhen)
};
static_assert(sizeof(GpuRotorWashConstants) == 28 * sizeof(float));

GpuRotorWashConstants rotorWashConstants(ShowVisualMode mode, const FrameContext& ctx, float seconds) {
    GpuRotorWashConstants wash{};
    const bool inShenzhen = (mode == ShowVisualMode::M2Trilogy180s && seconds >= 60.0f && seconds < 120.0f) ||
                            (mode == ShowVisualMode::FullFilm360s && seconds >= 245.0f && seconds < 275.0f);
    if (!inShenzhen) return wash;

    const EvtolPose pose = evaluateEvtolPose(mode, seconds);
    float model[12]{};
    writeModelTransform(model, pose.position, pose.yaw, pose.pitch, pose.roll);
    const float tilt = pose.rotorTilt();
    const float ct = std::cos(tilt), st = std::sin(tilt);
    for (uint32_t row = 0; row < 3; ++row) {
        const float* m = model + 4 * row;
        // The articulated mast rises along local (0,cos(tilt),-sin(tilt)).
        wash.axisAndMotion[row] = -m[1] * ct + m[2] * st;
        for (uint32_t i = 0; i < 6; ++i) {
            const auto& p = kEvtolRotorPivots[i];
            wash.hubs[i][row] = m[0] * p[0] + m[1] * p[1] + m[2] * p[2] + m[3] -
                                0.32f * wash.axisAndMotion[row];
        }
    }
    const float bass = (ctx.reducedFlash || ctx.interactive.accumulate) ? 0.0f : std::clamp(ctx.audioReactive.low, 0.f, 1.f);
    for (auto& hub : wash.hubs) hub[3] = 0.64f + 0.10f * bass;
    wash.axisAndMotion[3] = std::clamp(ctx.motionScale, 0.15f, 1.0f);
    return wash;
}

static_assert(sizeof(GpuM1PostConstants) <= sizeof(GpuM1SceneConstants), "Post constants exceed the root signature");

// Packed as slope.xyz/saturation, offset.xyz/power.x, power.yz/shadow.xy,
// shadow.z/highlight.xyz. The only grade table lives on the CPU.
constexpr ActGrade kGradeNeutral{1.f,1.f,1.f,1.f, 0.f,0.f,0.f,1.f, 1.f,1.f,1.f,1.f, 1.f,1.f,1.f,1.f};
constexpr ActGrade kGradeDusk{1.10f,0.99f,0.85f,1.14f, 0.f,0.0002f,0.0012f,0.97f, 0.99f,1.03f,0.89f,0.95f, 1.09f,1.09f,1.01f,0.85f};
constexpr ActGrade kGradeShanghai{0.86f,0.90f,0.94f,1.06f, 0.f,0.f,0.0002f,1.03f, 1.02f,1.01f,0.90f,1.03f, 1.06f,1.12f,0.99f,0.80f};
constexpr ActGrade kGradeEcology{0.90f,0.93f,0.98f,1.09f, 0.0010f,0.0012f,0.0016f,1.f, 1.f,0.98f,0.92f,0.99f, 1.06f,0.99f,1.01f,1.03f};
constexpr ActGrade kGradeFlock{0.88f,0.92f,0.97f,1.08f, 0.f,0.0002f,0.0006f,1.02f, 1.02f,1.01f,0.93f,0.99f, 1.08f,1.02f,1.01f,0.98f};
constexpr ActGrade kGradeSignal{0.86f,0.88f,0.90f,1.04f, -0.0003f,-0.0002f,0.f,1.04f, 1.03f,1.02f,0.92f,0.98f, 1.07f,1.06f,1.01f,0.93f};
constexpr ActGrade kGradeTerrace{0.89f,0.92f,0.97f,1.08f, 0.0008f,0.0010f,0.0014f,1.02f, 1.02f,1.f,0.92f,0.99f, 1.06f,0.99f,1.01f,1.03f};
constexpr ActGrade kGradeCrown{0.88f,0.91f,0.96f,1.08f, 0.f,0.0002f,0.0006f,1.03f, 1.02f,1.01f,0.93f,0.99f, 1.07f,1.06f,1.01f,0.92f};
constexpr ActGrade kGradeDawn{0.97f,0.94f,0.88f,1.07f, 0.0016f,0.0013f,0.0008f,0.85f, 0.86f,0.89f,1.03f,1.01f, 0.96f,1.05f,1.01f,0.94f};
struct ActGradeKey { float time; const ActGrade* grade; };
constexpr ActGradeKey kActGrades[] = {
    {0.f,&kGradeDusk}, {20.f,&kGradeDusk}, {34.f,&kGradeSanctuary},
    {82.f,&kGradeSanctuary}, {82.f,&kGradeShanghai},
    {90.f,&kGradeShanghai}, {90.f,&kGradeEcology},
    {190.f,&kGradeEcology}, {202.f,&kGradeFlock},
    {245.f,&kGradeFlock}, {245.f,&kGradeSignal},
    {275.f,&kGradeSignal}, {275.f,&kGradeTerrace},
    {295.f,&kGradeTerrace}, {295.f,&kGradeNeutral},
    {301.f,&kGradeNeutral}, {301.f,&kGradeCrown},
    {331.f,&kGradeCrown},
    {335.5f,&kGradeTerrace}, {341.5f,&kGradeDawn}
};

ActGrade blendActGrades(const ActGrade& a, const ActGrade& b, float w) noexcept {
    ActGrade result{};
    for (size_t i = 0; i < result.size(); ++i) result[i] = a[i] + (b[i] - a[i]) * w;
    return result;
}

ActGrade evalActGrade(float time) noexcept {
    // Duplicate-time keys implement cuts: the last key at the cut is selected.
    size_t i = 0;
    while (i + 1 < std::size(kActGrades) && time >= kActGrades[i + 1].time) ++i;
    if (i + 1 == std::size(kActGrades)) return *kActGrades[i].grade;
    const auto& a = kActGrades[i];
    const auto& b = kActGrades[i + 1];
    const float u = std::clamp((time - a.time) / (b.time - a.time), 0.f, 1.f);
    const float w = u * u * u * (u * (u * 6.f - 15.f) + 10.f);
    return blendActGrades(*a.grade, *b.grade, w);
}

// In-film solos use the transport loop; standalone solo cues start at zero.
bool soloWipeTimeline(ShowVisualMode mode, const FrameContext& frame,
                      AbCompareEngine& engine, float& ratio) noexcept {
    if (frame.qualityPreset == QualityPresetId::Lite || frame.qualityPreset == QualityPresetId::Safe ||
        frame.interactive.exploreActive || frame.interactive.aovMode != 0u ||
        frame.neural.solo != NeuralSolo::None ||
        (frame.showOverlay && frame.hudMode == 2u)) return false;
    int64_t localSample = frame.samplePosition;
    if (frame.playbackMode != PlaybackMode::FullFilm) {
        if (frame.playbackLoopEndSample <= frame.playbackLoopStartSample ||
            frame.samplePosition < frame.playbackLoopStartSample || frame.samplePosition >= frame.playbackLoopEndSample) return false;
        localSample -= frame.playbackLoopStartSample;
        switch (frame.playbackMode) {
        case PlaybackMode::SoloRT: mode = ShowVisualMode::SoloRT; break;
        case PlaybackMode::SoloTensor: mode = ShowVisualMode::SoloTensor; break;
        case PlaybackMode::SoloNPU: mode = ShowVisualMode::SoloNPU; break;
        case PlaybackMode::SoloCUDA: mode = ShowVisualMode::SoloCUDA; break;
        default: return false;
        }
    }
    float start = 0.f, settled = 0.f, exit = 0.f, end = 0.f, excursionStart = 0.f, excursionEnd = 0.f;
    switch (mode) {
    case ShowVisualMode::SoloRT: engine = AbCompareEngine::RT; start = 8.f; settled = 12.f; exit = 45.f; end = 48.f; excursionStart = 24.f; excursionEnd = 32.f; break;
    case ShowVisualMode::SoloCUDA: engine = AbCompareEngine::CUDA; start = 6.f; settled = 10.f; exit = 42.f; end = 46.f; excursionStart = 26.f; excursionEnd = 30.f; break;
    case ShowVisualMode::SoloTensor: engine = AbCompareEngine::Tensor; start = 6.f; settled = 10.f; exit = 42.f; end = 45.f; break;
    case ShowVisualMode::SoloNPU: engine = AbCompareEngine::NPU; start = 5.f; settled = 8.f; exit = 38.f; end = 41.f; break;
    default: return false;
    }
    const float t = static_cast<float>(static_cast<double>(localSample) / std::max(1, frame.sampleRate));
    if (t < start || t >= end) return false;
    if (frame.motionScale < 0.99f) { ratio = 0.5f; return true; }
    const auto ease = [](float u) { u = std::clamp(u, 0.f, 1.f); return u * u * u * (u * (u * 6.f - 15.f) + 10.f); };
    ratio = 0.5f;
    if (t < settled) ratio = 1.f - 0.5f * ease((t - start) / (settled - start));
    else if (t >= exit) ratio = 0.5f + 0.5f * ease((t - exit) / (end - exit));
    else if (excursionEnd > excursionStart && t >= excursionStart && t < excursionEnd) {
        const float mid = (excursionStart + excursionEnd) * 0.5f;
        const float depth = mode == ShowVisualMode::SoloRT ? 0.35f : 0.40f;
        ratio = t < mid ? 0.5f - depth * ease((t - excursionStart) / (mid - excursionStart))
                        : 0.5f - depth * (1.f - ease((t - mid) / (excursionEnd - mid)));
    }
    return true;
}

ActGrade evalFrameGrade(ShowVisualMode visualMode, const FrameContext& ctx) noexcept {
    const float exactTimeSec = static_cast<float>(
        static_cast<double>(ctx.samplePosition) / static_cast<double>(std::max<int32_t>(1, ctx.sampleRate)));
    ActGrade grade = evalActGrade(exactTimeSec);
    if (visualMode == ShowVisualMode::SoloRT || visualMode == ShowVisualMode::M1Slice60s || visualMode == ShowVisualMode::LegacyM0) {
        grade = evalActGrade(60.0f);
    } else if (visualMode == ShowVisualMode::SoloTensor) {
        grade = evalActGrade(120.0f);
    } else if (visualMode == ShowVisualMode::SoloNPU) {
        grade = evalActGrade(175.0f);
    } else if (visualMode == ShowVisualMode::SoloCUDA) {
        grade = evalActGrade(220.0f);
    } else if (visualMode == ShowVisualMode::M2Trilogy180s) {
        if (exactTimeSec < 60.0f) grade = kGradeShanghai;
        else if (exactTimeSec < 120.0f) {
            // Shenzhen starts in daylight, then the renderer's day falls linearly from 72 to 104 s.
            const float night = std::clamp((exactTimeSec - 72.0f) / 32.0f, 0.0f, 1.0f);
            grade = blendActGrades(kGradeNeutral, kGradeSignal, night);
        } else grade = kGradeSanctuary;
    }
    // Only Explore fades the print: the bird camera also drives blendWeight, but the film's grade carries on under it.
    const float exploreWeight = ctx.interactive.sunOverride ? 1.0f : std::clamp(ctx.interactive.exploreGradeWeight, 0.0f, 1.0f);
    grade = blendActGrades(grade, kGradeNeutral, exploreWeight);
    return grade;
}

struct alignas(16) GpuM1TensorSubConstants {
    float filmTime = 0.0f;
    float revealOpen01 = 0.0f;
    uint32_t midnight = 0;
    uint32_t seed = 0;
};
static_assert(sizeof(GpuM1TensorSubConstants) == 16, "GpuM1TensorSubConstants must be 4 DWORDs (16 bytes)");

struct alignas(16) GpuM1PresentConstants {
    float swapchainAndCanvas[4]{};
    float letterboxRect[4]{};
    float filmTime = 0.0f;
    float duration = 60.0f;
    float actProgress = 0.0f;
    float fps = 60.0f;

    float gpuMs = 0.5f;
    float p95Ms = 1.0f;
    float vramUsedMb = 128.0f;
    float vramBudgetMb = 12288.0f;

    uint32_t hudFlags = 1u;
    uint32_t enginePacked = 0u;
    uint32_t swapchainBits = 8u;
    float benchProgress = 0.0f;

    float audioBands[4]{};
    float benchPrimary[4]{};
    float benchFill[4]{};
    float recentGpuMs[16]{};
    float volumeAndPadding[4]{-1.0f, 0, 0, 0};

    float livePillarMetrics[4][4]{};
    uint32_t livePillarMeta[4]{0, 0, 0, 0};

    uint32_t captionPacked[16]{};
    float captionStyle[4]{};

    float interactiveState[4]{0.5f, 0.52f, 0.42f, 1.0f}; // x=abSplitRatio, y=sunElev01, z=sunAzim01, w=accumSpp
    uint32_t interactiveMeta[4]{0, 0, 0, 0};             // x: bit0=explore, bit1=sunOvr, bit2=lampsOff, bit3=nrd, bits4..7=preset

    // Neural rendering rows: per feature (shading, textures, cache)
    float neuralMs[4]{};       // xyz = GPU ms, w = texture compression ratio
    float neuralQuality[4]{};  // xyz = PSNR dB per feature, w = summed TFLOPS
    uint32_t neuralMeta[4]{};  // x: 2-bit state per feature, bits 8..9 solo, bit 10 master; y: cache steps

    // GPU sensors (NVML): x temp C, y power W, z power limit W, w graphics clock MHz
    float gpuSensorA[4]{};
    // x load %, y memory clock MHz, z fan % (< 0 none), w flags: 1 available, 2 power-limited, 4 thermal-limited
    float gpuSensorB[4]{};
    // x CPU system % (< 0 unavailable), y CPU app %, z workout level 0..10, w birds drawn
    float cpuWorkout[4]{-1.0f, 0, 0, 0};
    float physx[4]{};    // x genre | state << 4, y simulation GPU ms, z render GPU ms, w thousands of active voxels
};
static_assert(sizeof(GpuM1PresentConstants) == 512, "GpuM1PresentConstants must be 128 DWORDs (512 bytes), one upload slot");

struct Vec3 {
    float x = 0.0f;
    float y = 0.0f;
    float z = 0.0f;
};

Vec3 operator+(const Vec3& a, const Vec3& b) noexcept { return {a.x + b.x, a.y + b.y, a.z + b.z}; }
Vec3 operator-(const Vec3& a, const Vec3& b) noexcept { return {a.x - b.x, a.y - b.y, a.z - b.z}; }
Vec3 operator*(const Vec3& a, float s) noexcept { return {a.x * s, a.y * s, a.z * s}; }

float dotV(const Vec3& a, const Vec3& b) noexcept { return a.x * b.x + a.y * b.y + a.z * b.z; }

Vec3 crossV(const Vec3& a, const Vec3& b) noexcept {
    return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x};
}

Vec3 normV(const Vec3& v) noexcept {
    const float lenSq = dotV(v, v);
    if (lenSq <= 1e-12f) return {0.0f, 1.0f, 0.0f};
    const float inv = 1.0f / std::sqrt(lenSq);
    return {v.x * inv, v.y * inv, v.z * inv};
}

float smoothstepF(float e0, float e1, float x) noexcept {
    const float t = std::clamp((x - e0) / std::max(e1 - e0, 1e-6f), 0.0f, 1.0f);
    return t * t * (3.0f - 2.0f * t);
}

bool readShaderCso(const char* relPath, std::vector<uint8_t>& outBytes) {
    const auto resolved = resolveResourcePath(relPath);
    startupReading(resolved);
    std::ifstream ifs(resolved, std::ios::binary | std::ios::ate);
    if (!ifs) return false;
    const auto sz = ifs.tellg();
    if (sz <= 0) return false;
    outBytes.resize(static_cast<size_t>(sz));
    ifs.seekg(0, std::ios::beg);
    if (!ifs.read(reinterpret_cast<char*>(outBytes.data()), sz)) return false;
    startupAssetLoaded(resolved);
    return true;
}

void normalize3(float v[3]) noexcept {
    const float len = std::sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
    if (len > 1e-6f) {
        v[0] /= len;
        v[1] /= len;
        v[2] /= len;
    }
}

void cross3(const float a[3], const float b[3], float out[3]) noexcept {
    out[0] = a[1] * b[2] - a[2] * b[1];
    out[1] = a[2] * b[0] - a[0] * b[2];
    out[2] = a[0] * b[1] - a[1] * b[0];
}

void buildCameraBasis(const M1CameraState& cam, float outFwd[3], float outRight[3], float outUp[3]) noexcept {
    outFwd[0] = cam.target[0] - cam.eye[0];
    outFwd[1] = cam.target[1] - cam.eye[1];
    outFwd[2] = cam.target[2] - cam.eye[2];
    normalize3(outFwd);

    // Left-handed camera basis matching M0 benchmark & HLSL conventions: right = up x forward
    cross3(cam.up, outFwd, outRight);
    normalize3(outRight);
    cross3(outFwd, outRight, outUp);
    normalize3(outUp);
}

constexpr uint32_t packInstanceMetadata(uint32_t meshId, uint32_t matKind, uint32_t subIdx = 0u) noexcept {
    return (meshId & 7u) | ((matKind & 15u) << 3u) | ((subIdx & 255u) << 7u);
}

GpuM1Vertex makeVert(const Vec3& p, const Vec3& n, float u, float v) noexcept {
    GpuM1Vertex out{};
    out.posAndU[0] = p.x;
    out.posAndU[1] = p.y;
    out.posAndU[2] = p.z;
    out.posAndU[3] = u;
    out.normAndV[0] = n.x;
    out.normAndV[1] = n.y;
    out.normAndV[2] = n.z;
    out.normAndV[3] = v;
    return out;
}

// Mesh 0: Watertight chamfered/beveled architectural prism in [-1, 1]^3 (smooth bevel edge speculars + face UVs)
void appendBeveledBoxMesh(std::vector<GpuM1Vertex>& verts, std::vector<uint32_t>& indices, MeshSlice& outSlice) {
    outSlice.baseIndex = static_cast<uint32_t>(indices.size());
    constexpr float kGrid[4] = {-1.0f, -0.92f, 0.92f, 1.0f};
    constexpr float kBevelR  = 0.08f;
    constexpr float kInner   = 1.0f - kBevelR;

    struct FaceBasis {
        Vec3 normal;
        Vec3 uAxis;
        Vec3 vAxis;
    };
    const FaceBasis faces[6] = {
        {{ 0.0f,  0.0f, -1.0f}, { 1.0f, 0.0f,  0.0f}, {0.0f, 1.0f,  0.0f}}, // -Z front
        {{ 0.0f,  0.0f,  1.0f}, {-1.0f, 0.0f,  0.0f}, {0.0f, 1.0f,  0.0f}}, // +Z back
        {{-1.0f,  0.0f,  0.0f}, { 0.0f, 0.0f, -1.0f}, {0.0f, 1.0f,  0.0f}}, // -X left
        {{ 1.0f,  0.0f,  0.0f}, { 0.0f, 0.0f,  1.0f}, {0.0f, 1.0f,  0.0f}}, // +X right
        {{ 0.0f,  1.0f,  0.0f}, { 1.0f, 0.0f,  0.0f}, {0.0f, 0.0f, -1.0f}}, // +Y top
        {{ 0.0f, -1.0f,  0.0f}, { 1.0f, 0.0f,  0.0f}, {0.0f, 0.0f,  1.0f}}, // -Y bottom
    };

    for (const auto& f : faces) {
        const uint32_t baseV = static_cast<uint32_t>(verts.size());
        for (uint32_t iy = 0; iy < 4; ++iy) {
            for (uint32_t ix = 0; ix < 4; ++ix) {
                const float su = kGrid[ix];
                const float sv = kGrid[iy];
                const Vec3 q = f.normal + f.uAxis * su + f.vAxis * sv;
                const Vec3 clamped{
                    std::clamp(q.x, -kInner, kInner),
                    std::clamp(q.y, -kInner, kInner),
                    std::clamp(q.z, -kInner, kInner)};
                const Vec3 diff = q - clamped;
                const float dLen = std::sqrt(dotV(diff, diff));
                const Vec3 n = (dLen > 1e-5f) ? (diff * (1.0f / dLen)) : f.normal;
                const Vec3 p = (dLen > 1e-5f) ? (clamped + n * kBevelR) : q;
                verts.push_back(makeVert(p, n, 0.5f * (su + 1.0f), 0.5f * (sv + 1.0f)));
            }
        }
        for (uint32_t iy = 0; iy < 3; ++iy) {
            for (uint32_t ix = 0; ix < 3; ++ix) {
                const uint32_t i0 = baseV + iy * 4u + ix;
                const uint32_t i1 = i0 + 1u;
                const uint32_t i2 = i0 + 4u;
                const uint32_t i3 = i2 + 1u;
                indices.push_back(i0); indices.push_back(i2); indices.push_back(i1);
                indices.push_back(i1); indices.push_back(i2); indices.push_back(i3);
            }
        }
    }
    outSlice.indexCount = static_cast<uint32_t>(indices.size()) - outSlice.baseIndex;
}

Vec3 evalOrchidPetalMidSurface(float u, float v, bool isLabellum, float& outHalfThick) noexcept {
    const float sinPiV = std::sin(v * kPi);
    if (!isLabellum) {
        // Sculpted clawed elliptic-ovate Phalaenopsis petal/sepal blade:
        // Slender clawed base (v < 0.24) creates crisp negative-space notches between individual petals!
        const float clawPinch = smoothstepF(0.0f, 0.24f, v);
        const float env = std::pow(std::max(std::sin(kPi * std::pow(std::max(v, 1e-4f), 0.92f)), 0.0f), 0.88f);
        const float tipTaper = 1.0f - 0.95f * smoothstepF(0.86f, 1.0f, v);
        const float halfW = (0.022f + 0.295f * env * (0.28f + 0.72f * clawPinch)) * tipTaper;
        const float x = u * halfW;
        const float y = v;
        const float zArch = 0.135f * std::sin(v * kPi * 0.92f) - 0.105f * v * v * v;
        const float zCup  = 0.088f * (u * u) * sinPiV;
        const float zKeel = -0.022f * std::exp(-18.0f * u * u) * (1.0f - 0.40f * v);
        const float zWave = 0.018f * std::pow(std::abs(u), 2.2f) * std::sin(v * 4.5f * kPi) * sinPiV;
        outHalfThick = (0.028f * (1.0f - 0.58f * v) + 0.007f) *
                       (1.0f - 0.72f * u * u) *
                       (1.0f - 0.62f * v * v * v);
        return {x, y, zArch + zCup + zKeel + zWave};
    }

    // Sculpted 3-lobed cupped Orchid Labellum (upcurved lateral throat lobes + flared bilobed lip)
    const float throatFactor = 1.0f - smoothstepF(0.36f, 0.72f, v);
    const float lipFactor    = smoothstepF(0.36f, 0.80f, v);
    const float span = (0.25f + 0.35f * sinPiV) * throatFactor +
                       (0.52f * (1.0f - 0.52f * smoothstepF(0.88f, 1.0f, v))) * lipFactor;
    const float thetaMax = 1.18f * throatFactor + 0.36f * lipFactor;
    const float sinMax   = std::max(std::sin(thetaMax), 0.25f);
    const float theta    = u * thetaMax;

    const float x = span * std::sin(theta) / sinMax;
    const float cleftNotch = 0.068f * smoothstepF(0.76f, 1.0f, v) * std::exp(-14.0f * u * u);
    const float y = v - cleftNotch;

    const float zThroatCup = span * (1.0f - std::cos(theta)) / sinMax * (0.92f * throatFactor + 0.32f * lipFactor);
    const float zLipDrop   = -0.185f * smoothstepF(0.48f, 1.0f, v) + 0.075f * sinPiV;
    const float callusDist = std::abs(u) - 0.20f;
    const float zCallus    = 0.024f * std::exp(-28.0f * callusDist * callusDist) * throatFactor;
    const float zRuffle    = 0.022f * std::pow(std::abs(u), 2.4f) * std::sin(v * 5.5f * kPi) * lipFactor;

    outHalfThick = (0.032f * (1.0f - 0.52f * v) + 0.008f) *
                   (1.0f - 0.68f * u * u) *
                   (1.0f - 0.55f * v * v * v);
    return {x, y, zThroatCup + zLipDrop + zCallus + zRuffle};
}

Vec3 evalMidNormal(float u, float v, bool isLabellum) noexcept {
    constexpr float eps = 0.008f;
    float dummy = 0.0f;
    const Vec3 pu0 = evalOrchidPetalMidSurface(std::max(-1.0f, u - eps), v, isLabellum, dummy);
    const Vec3 pu1 = evalOrchidPetalMidSurface(std::min( 1.0f, u + eps), v, isLabellum, dummy);
    const Vec3 pv0 = evalOrchidPetalMidSurface(u, std::max(0.0f, v - eps), isLabellum, dummy);
    const Vec3 pv1 = evalOrchidPetalMidSurface(u, std::min(1.0f, v + eps), isLabellum, dummy);
    Vec3 n = normV(crossV(pu1 - pu0, pv1 - pv0));
    if (n.z < 0.0f && v < 0.85f && std::abs(u) < 0.3f) {
        n = n * -1.0f;
    }
    return n;
}

Vec3 evalDisplacedShellPos(float u, float v, bool isLabellum, float signSide) noexcept {
    float halfT = 0.0f;
    const Vec3 mid = evalOrchidPetalMidSurface(u, v, isLabellum, halfT);
    const Vec3 nMid = evalMidNormal(u, v, isLabellum);
    return mid + nMid * (halfT * signSide);
}

// Mesh 1 & Mesh 2: Closed thin-shell botanical crystal petal / 3-lobed labellum with smooth shell & rim bevel normals
void appendThinShellPetalMesh(
    std::vector<GpuM1Vertex>& verts,
    std::vector<uint32_t>& indices,
    uint32_t nu,
    uint32_t nv,
    bool isLabellum,
    MeshSlice& outSlice) {
    outSlice.baseIndex = static_cast<uint32_t>(indices.size());

    auto buildSide = [&](float signSide) {
        const uint32_t base = static_cast<uint32_t>(verts.size());
        for (uint32_t iv = 0; iv < nv; ++iv) {
            const float v = static_cast<float>(iv) / static_cast<float>(nv - 1u);
            for (uint32_t iu = 0; iu < nu; ++iu) {
                const float u01 = static_cast<float>(iu) / static_cast<float>(nu - 1u);
                const float u = u01 * 2.0f - 1.0f;
                const Vec3 pos = evalDisplacedShellPos(u, v, isLabellum, signSide);

                constexpr float eps = 0.012f;
                const Vec3 du = evalDisplacedShellPos(std::min(1.0f, u + eps), v, isLabellum, signSide) -
                                evalDisplacedShellPos(std::max(-1.0f, u - eps), v, isLabellum, signSide);
                const Vec3 dv = evalDisplacedShellPos(u, std::min(1.0f, v + eps), isLabellum, signSide) -
                                evalDisplacedShellPos(u, std::max(0.0f, v - eps), isLabellum, signSide);
                Vec3 n = normV(crossV(du, dv) * signSide);
                // Blend subtle lateral edge roundness along perimeter so grazing Fresnel thin-film catches the rim
                if (iu == 0u || iu == nu - 1u) {
                    const Vec3 lat = normV(Vec3{u, 0.0f, 0.0f});
                    n = normV(n * 0.72f + lat * 0.68f);
                }
                verts.push_back(makeVert(pos, n, u01, v));
            }
        }
        for (uint32_t iv = 0; iv + 1u < nv; ++iv) {
            for (uint32_t iu = 0; iu + 1u < nu; ++iu) {
                const uint32_t i0 = base + iv * nu + iu;
                const uint32_t i1 = i0 + 1u;
                const uint32_t i2 = i0 + nu;
                const uint32_t i3 = i2 + 1u;
                if (signSide > 0.0f) {
                    indices.push_back(i0); indices.push_back(i2); indices.push_back(i1);
                    indices.push_back(i1); indices.push_back(i2); indices.push_back(i3);
                } else {
                    indices.push_back(i0); indices.push_back(i1); indices.push_back(i2);
                    indices.push_back(i1); indices.push_back(i3); indices.push_back(i2);
                }
            }
        }
        return base;
    };

    const uint32_t frontBase = buildSide(+1.0f);
    const uint32_t backBase  = buildSide(-1.0f);

    // Stitch closed watertight perimeter loop around (iv=0 -> iu=nu-1 -> iv=nv-1 -> iu=0)
    std::vector<uint32_t> loopGridIdx;
    loopGridIdx.reserve((nu + nv) * 2u);
    for (uint32_t iu = 0; iu < nu; ++iu) loopGridIdx.push_back(0u * nu + iu);
    for (uint32_t iv = 1; iv < nv; ++iv) loopGridIdx.push_back(iv * nu + (nu - 1u));
    for (uint32_t iu = 1; iu < nu; ++iu) loopGridIdx.push_back((nv - 1u) * nu + (nu - 1u - iu));
    for (uint32_t iv = 1; iv + 1u < nv; ++iv) loopGridIdx.push_back((nv - 1u - iv) * nu + 0u);

    const size_t loopLen = loopGridIdx.size();
    for (size_t k = 0; k < loopLen; ++k) {
        const uint32_t g0 = loopGridIdx[k];
        const uint32_t g1 = loopGridIdx[(k + 1u) % loopLen];
        const uint32_t f0 = frontBase + g0;
        const uint32_t f1 = frontBase + g1;
        const uint32_t b0 = backBase + g0;
        const uint32_t b1 = backBase + g1;
        indices.push_back(f0); indices.push_back(f1); indices.push_back(b0);
        indices.push_back(f1); indices.push_back(b1); indices.push_back(b0);
    }

    outSlice.indexCount = static_cast<uint32_t>(indices.size()) - outSlice.baseIndex;
}

// Mesh 3: Tapered fluted botanical/crystal spire along local +Y in [0, 1] (for pedicel, column, core & gold stamens)
void appendBotanicalSpireMesh(std::vector<GpuM1Vertex>& verts, std::vector<uint32_t>& indices, MeshSlice& outSlice) {
    outSlice.baseIndex = static_cast<uint32_t>(indices.size());
    constexpr uint32_t kRadial = 12;
    constexpr uint32_t kRings  = 9;

    auto evalRadius = [](float v, float ang) noexcept {
        const float baseRound = smoothstepF(0.0f, 0.07f, v + 0.03f);
        const float tipTaper  = 1.0f - 0.84f * smoothstepF(0.82f, 1.0f, v);
        const float flute     = 1.0f + 0.065f * std::cos(6.0f * ang);
        return (0.94f * (1.0f - 0.36f * v * v) * baseRound * tipTaper) * flute;
    };

    const uint32_t ringBase = static_cast<uint32_t>(verts.size());
    for (uint32_t ir = 0; ir < kRings; ++ir) {
        const float v = static_cast<float>(ir) / static_cast<float>(kRings - 1u);
        for (uint32_t it = 0; it <= kRadial; ++it) {
            const float u01 = static_cast<float>(it) / static_cast<float>(kRadial);
            const float ang = u01 * kTwoPi;
            const float r   = evalRadius(v, ang);
            const float rNext = evalRadius(std::min(1.0f, v + 0.02f), ang);
            const float drdv  = (rNext - r) / 0.02f;
            const Vec3 pos{std::cos(ang) * r, v, std::sin(ang) * r};
            const Vec3 n = normV(Vec3{std::cos(ang), -drdv, std::sin(ang)});
            verts.push_back(makeVert(pos, n, u01, v));
        }
    }

    const uint32_t stride = kRadial + 1u;
    for (uint32_t ir = 0; ir + 1u < kRings; ++ir) {
        for (uint32_t it = 0; it < kRadial; ++it) {
            const uint32_t i0 = ringBase + ir * stride + it;
            const uint32_t i1 = i0 + 1u;
            const uint32_t i2 = i0 + stride;
            const uint32_t i3 = i2 + 1u;
            indices.push_back(i0); indices.push_back(i2); indices.push_back(i1);
            indices.push_back(i1); indices.push_back(i2); indices.push_back(i3);
        }
    }

    // Bottom & apex caps
    const uint32_t botCenter = static_cast<uint32_t>(verts.size());
    verts.push_back(makeVert({0.0f, 0.0f, 0.0f}, {0.0f, -1.0f, 0.0f}, 0.5f, 0.0f));
    const uint32_t topCenter = static_cast<uint32_t>(verts.size());
    verts.push_back(makeVert({0.0f, 1.015f, 0.0f}, {0.0f, 1.0f, 0.0f}, 0.5f, 1.0f));

    for (uint32_t it = 0; it < kRadial; ++it) {
        indices.push_back(botCenter);
        indices.push_back(ringBase + it);
        indices.push_back(ringBase + it + 1u);

        const uint32_t topRing = ringBase + (kRings - 1u) * stride;
        indices.push_back(topRing + it);
        indices.push_back(topCenter);
        indices.push_back(topRing + it + 1u);
    }

    outSlice.indexCount = static_cast<uint32_t>(indices.size()) - outSlice.baseIndex;
}

// Mesh 4: Watertight Taipei 101 Double-Notched 7-deg Outward-Canted Ruyi / Bamboo Tier in y in [0, 1]
void appendTaipei101BambooModuleMesh(std::vector<GpuM1Vertex>& verts, std::vector<uint32_t>& indices, MeshSlice& outSlice) {
    outSlice.baseIndex = static_cast<uint32_t>(indices.size());

    // 16-vertex symmetric W-notched Taipei 101 octagram perimeter in [-1, 1]^2 (CCW around +Y)
    constexpr float kN = 0.76f; // Corner setback begins at 76% of half-width
    const float perim[16][2] = {
        {-kN, -1.0f}, { kN, -1.0f}, { kN,  -kN}, { 1.0f,  -kN}, // South (-Z) face + SE notch
        { 1.0f,  kN}, { kN,   kN}, { kN,  1.0f}, {-kN,  1.0f}, // East (+X) face + NE notch + North (+Z)
        {-kN,   kN}, {-1.0f,  kN}, {-1.0f, -kN}, {-kN,  -kN}, // NW notch + West (-X) face + SW notch
        {-kN, -1.0f}, { kN, -1.0f}, { kN,  -kN}, { 1.0f,  -kN}  // Unused pad; we iterate 12 clean segments!
    };
    (void)perim;
    const float pts[12][2] = {
        {-kN, -1.0f}, { kN, -1.0f}, // 0->1: South main curtain wall
        { kN,  -kN},  { 1.0f, -kN}, // 1->2->3: SE ruyi corner notch
        { 1.0f,  kN}, { kN,   kN},  // 3->4->5: East main wall + NE notch
        { kN,  1.0f}, {-kN,  1.0f}, // 5->6->7: North main wall
        {-kN,   kN},  {-1.0f,  kN}, // 7->8->9: NW notch
        {-1.0f, -kN}, {-kN,  -kN}   // 9->10->11->0: West main wall + SW notch
    };

    constexpr float kBotScale = 0.848f; // ~7-deg outward cant over 2.0m module height
    constexpr float kSlopeY   = -(1.0f - kBotScale);

    // 12 crisp faceted curtain-wall / notch panels so reflections & mullions read with architectural precision
    for (uint32_t seg = 0; seg < 12u; ++seg) {
        const uint32_t next = (seg + 1u) % 12u;
        const float x0 = pts[seg][0],  z0 = pts[seg][1];
        const float x1 = pts[next][0], z1 = pts[next][1];
        const Vec3 edge{x1 - x0, 0.0f, z1 - z0};
        const Vec3 out2d = normV(Vec3{edge.z, 0.0f, -edge.x}); // Outward 2D normal for (-Z -> +X -> +Z -> -X) loop
        const Vec3 faceN = normV(Vec3{out2d.x, kSlopeY, out2d.z});

        const float u0 = (seg % 3u == 0u) ? 0.08f : 0.0f;
        const float u1 = (seg % 3u == 0u) ? 0.92f : 0.48f;
        const uint32_t b = static_cast<uint32_t>(verts.size());
        verts.push_back(makeVert({x0 * kBotScale, 0.0f, z0 * kBotScale}, faceN, u0, 0.0f));
        verts.push_back(makeVert({x1 * kBotScale, 0.0f, z1 * kBotScale}, faceN, u1, 0.0f));
        verts.push_back(makeVert({x1,             1.0f, z1            }, faceN, u1, 1.0f));
        verts.push_back(makeVert({x0,             1.0f, z0            }, faceN, u0, 1.0f));
        indices.push_back(b + 0); indices.push_back(b + 1); indices.push_back(b + 2);
        indices.push_back(b + 0); indices.push_back(b + 2); indices.push_back(b + 3);
    }

    // Watertight top & bottom terrace caps (triangle fan around center)
    for (int cap = 0; cap < 2; ++cap) {
        const float y = (cap == 0) ? 0.0f : 1.0f;
        const float sc = (cap == 0) ? kBotScale : 1.0f;
        const Vec3 n{0.0f, (cap == 0) ? -1.0f : 1.0f, 0.0f};
        const uint32_t cIdx = static_cast<uint32_t>(verts.size());
        verts.push_back(makeVert({0.0f, y, 0.0f}, n, 0.5f, (cap == 0) ? 0.0f : 1.0f));
        for (uint32_t i = 0; i < 12u; ++i) {
            verts.push_back(makeVert({pts[i][0] * sc, y, pts[i][1] * sc}, n, 0.5f, (cap == 0) ? 0.0f : 1.0f));
        }
        for (uint32_t i = 0; i < 12u; ++i) {
            const uint32_t iNext = (i + 1u) % 12u;
            indices.push_back(cIdx);
            indices.push_back(cIdx + 1u + ((cap == 0) ? iNext : i));
            indices.push_back(cIdx + 1u + ((cap == 0) ? i : iNext));
        }
    }

    outSlice.indexCount = static_cast<uint32_t>(indices.size()) - outSlice.baseIndex;
}

void buildProceduralM1Meshes(
    std::vector<GpuM1Vertex>& outVerts,
    std::vector<uint32_t>& outIndices,
    std::array<MeshSlice, kNumBlasMeshes>& outSlices) {
    outVerts.clear();
    outIndices.clear();
    outVerts.reserve(1800);
    outIndices.reserve(8400);

    appendBeveledBoxMesh(outVerts, outIndices, outSlices[0]);
    appendThinShellPetalMesh(outVerts, outIndices, 13u, 17u, false, outSlices[1]);
    appendThinShellPetalMesh(outVerts, outIndices, 17u, 17u, true,  outSlices[2]);
    appendBotanicalSpireMesh(outVerts, outIndices, outSlices[3]);
    appendTaipei101BambooModuleMesh(outVerts, outIndices, outSlices[4]);
}

void fillInstanceTransformAxisAligned(
    D3D12_RAYTRACING_INSTANCE_DESC& d,
    D3D12_GPU_VIRTUAL_ADDRESS blasVa,
    float cx, float cy, float cz,
    float sx, float sy, float sz,
    uint32_t packedId) noexcept {
    std::memset(&d, 0, sizeof(d));
    d.Transform[0][0] = sx; d.Transform[0][3] = cx;
    d.Transform[1][1] = sy; d.Transform[1][3] = cy;
    d.Transform[2][2] = sz; d.Transform[2][3] = cz;
    d.InstanceID = packedId;
    d.InstanceMask = 0xFFu;
    d.Flags = D3D12_RAYTRACING_INSTANCE_FLAG_TRIANGLE_CULL_DISABLE;
    d.AccelerationStructure = blasVa;
}

void fillInstanceBasisAndOrigin(
    D3D12_RAYTRACING_INSTANCE_DESC& d,
    D3D12_GPU_VIRTUAL_ADDRESS blasVa,
    const Vec3& colX,
    const Vec3& colY,
    const Vec3& colZ,
    const Vec3& origin,
    uint32_t packedId) noexcept {
    std::memset(&d, 0, sizeof(d));
    d.Transform[0][0] = colX.x; d.Transform[0][1] = colY.x; d.Transform[0][2] = colZ.x; d.Transform[0][3] = origin.x;
    d.Transform[1][0] = colX.y; d.Transform[1][1] = colY.y; d.Transform[1][2] = colZ.y; d.Transform[1][3] = origin.y;
    d.Transform[2][0] = colX.z; d.Transform[2][1] = colY.z; d.Transform[2][2] = colZ.z; d.Transform[2][3] = origin.z;
    d.InstanceID = packedId;
    d.InstanceMask = 0xFFu;
    d.Flags = D3D12_RAYTRACING_INSTANCE_FLAG_TRIANGLE_CULL_DISABLE;
    d.AccelerationStructure = blasVa;
}

void fillInstanceSegmentAB(
    D3D12_RAYTRACING_INSTANCE_DESC& d,
    D3D12_GPU_VIRTUAL_ADDRESS blasVa,
    const Vec3& a,
    const Vec3& b,
    float radX,
    float radZ,
    uint32_t packedId) noexcept {
    const Vec3 axisY = b - a;
    const Vec3 dirY  = normV(axisY);
    const Vec3 refUp = (std::abs(dirY.y) < 0.92f) ? Vec3{0.0f, 1.0f, 0.0f} : Vec3{1.0f, 0.0f, 0.0f};
    const Vec3 dirX  = normV(crossV(refUp, dirY));
    const Vec3 dirZ  = normV(crossV(dirX, dirY));
    fillInstanceBasisAndOrigin(d, blasVa, dirX * radX, axisY, dirZ * radZ, a, packedId);
}

// Places a botanical petal/sepal/labellum pivoting cleanly from claw `pivot`:
// rollRad rotates radial opening direction around flower -Z forward axis;
// openRad unfurls petal from closed forward bud (0.2 rad) to full open corolla (~1.3 rad).
void fillInstanceBotanicalPetal(
    D3D12_RAYTRACING_INSTANCE_DESC& d,
    D3D12_GPU_VIRTUAL_ADDRESS blasVa,
    const Vec3& pivot,
    float rollRad,
    float openRad,
    float twistRad,
    float length,
    float widthScale,
    float cupScale,
    uint32_t packedId) noexcept {
    const float cr = std::cos(rollRad);
    const float sr = std::sin(rollRad);
    const Vec3 latBase{-sr, cr, 0.0f};
    const Vec3 radXY{cr, sr, 0.0f};
    const Vec3 fwdAxis{0.0f, 0.0f, -1.0f};

    const float co = std::cos(openRad);
    const float so = std::sin(openRad);
    const Vec3 dirY = normV(fwdAxis * co + radXY * so);
    const Vec3 baseZ = normV(fwdAxis * so - radXY * co);

    const float ct = std::cos(twistRad);
    const float st = std::sin(twistRad);
    const Vec3 dirX = latBase * ct + baseZ * st;
    const Vec3 dirZ = baseZ * ct - latBase * st;

    fillInstanceBasisAndOrigin(
        d,
        blasVa,
        dirX * (length * widthScale),
        dirY * length,
        dirZ * (length * cupScale),
        pivot,
        packedId);
}

void populateTaipei96Instances(
    D3D12_RAYTRACING_INSTANCE_DESC* outDescs,
    const std::array<D3D12_GPU_VIRTUAL_ADDRESS, kNumBlasMeshes>& blasVas,
    float filmTime,
    float revealOpen01) noexcept {
    uint32_t idx = 0;

    // [0]: Wet Taipei asphalt boulevard slab (top face at y = 0.0)
    fillInstanceTransformAxisAligned(
        outDescs[idx++], blasVas[0], 0.0f, -0.25f, 4.0f, 28.0f, 0.25f, 36.0f,
        packInstanceMetadata(0u, 0u, 0u));

    // [1..18]: 18 chamfered black-enamel boulevard colonnade pillars (subIdx = 0)
    for (int i = 0; i < 9; ++i) {
        const float z = -12.0f + static_cast<float>(i) * 4.0f;
        fillInstanceTransformAxisAligned(
            outDescs[idx++], blasVas[0], -4.5f, 3.2f, z, 0.48f, 3.2f, 0.48f,
            packInstanceMetadata(0u, 1u, 0u));
        fillInstanceTransformAxisAligned(
            outDescs[idx++], blasVas[0],  4.5f, 3.2f, z, 0.48f, 3.2f, 0.48f,
            packInstanceMetadata(0u, 1u, 0u));
    }

    // [19..36]: 18 framed Taipei boulevard vertical light-boxes (matKind = 2)
    for (int i = 0; i < 9; ++i) {
        const float z = -12.0f + static_cast<float>(i) * 4.0f;
        fillInstanceTransformAxisAligned(
            outDescs[idx++], blasVas[0], -3.92f, 2.6f, z, 0.08f, 1.35f, 0.28f,
            packInstanceMetadata(0u, 2u, 0u));
        fillInstanceTransformAxisAligned(
            outDescs[idx++], blasVas[0],  3.92f, 2.6f, z, 0.08f, 1.35f, 0.28f,
            packInstanceMetadata(0u, 2u, 0u));
    }

    // [37..38]: Twin colossal chamfered black-enamel monoliths parting on revealOpen01 (subIdx = 1)
    const float monolithX = 2.35f + revealOpen01 * 1.45f;
    fillInstanceTransformAxisAligned(
        outDescs[idx++], blasVas[0], -monolithX, 7.5f, 5.5f, 1.15f, 7.5f, 2.2f,
        packInstanceMetadata(0u, 1u, 1u));
    fillInstanceTransformAxisAligned(
        outDescs[idx++], blasVas[0],  monolithX, 7.5f, 5.5f, 1.15f, 7.5f, 2.2f,
        packInstanceMetadata(0u, 1u, 1u));

    // [39..50]: 12 sleek dark-titanium vault louvers retracting cleanly inside monolith flanks before t=43s
    const float smoothOpen = revealOpen01 * revealOpen01 * (3.0f - 2.0f * revealOpen01);
    const float louverRetract = smoothstepF(0.0f, 0.72f, revealOpen01);
    const float louverX = 0.62f + louverRetract * 2.95f;
    for (int r = 0; r < 6; ++r) {
        const float y = 5.0f + static_cast<float>(r) * 1.1f;
        fillInstanceTransformAxisAligned(
            outDescs[idx++], blasVas[0], -louverX, y, 3.8f, 0.64f, 0.13f, 0.20f,
            packInstanceMetadata(0u, 6u, 1u));
        fillInstanceTransformAxisAligned(
            outDescs[idx++], blasVas[0],  louverX, y, 3.8f, 0.64f, 0.13f, 0.20f,
            packInstanceMetadata(0u, 6u, 1u));
    }

    // [51..54]: Sinuous S-curved spy-optical brushed-brass Inflorescence Pedicel Stem & Receptacle Collar
    fillInstanceSegmentAB(
        outDescs[idx++], blasVas[3],
        {0.0f, 2.18f, 6.28f}, {-0.12f, 4.25f, 6.18f}, 0.100f, 0.100f,
        packInstanceMetadata(3u, 6u, 0u));
    fillInstanceSegmentAB(
        outDescs[idx++], blasVas[3],
        {-0.11f, 4.18f, 6.18f}, {0.08f, 6.18f, 5.92f}, 0.086f, 0.086f,
        packInstanceMetadata(3u, 6u, 0u));
    fillInstanceSegmentAB(
        outDescs[idx++], blasVas[3],
        {0.07f, 6.12f, 5.93f}, {0.0f, 7.68f, 5.58f}, 0.080f, 0.080f,
        packInstanceMetadata(3u, 6u, 0u));
    fillInstanceSegmentAB(
        outDescs[idx++], blasVas[3],
        {0.0f, 7.56f, 5.64f}, {0.0f, 7.82f, 5.48f}, 0.165f, 0.155f,
        packInstanceMetadata(3u, 6u, 0u));

    const Vec3 hub{0.0f, 7.80f, 5.50f};
    const float breath = 0.025f * std::sin(filmTime * 0.85f);

    // [55]: Central Warm Porcelain-Ivory Enamel Gynostemium Column (matKind = 5)
    fillInstanceSegmentAB(
        outDescs[idx++], blasVas[3],
        hub + Vec3{0.0f, 0.02f, 0.06f},
        hub + Vec3{0.0f, 0.11f, -0.58f},
        0.130f, 0.112f,
        packInstanceMetadata(3u, 5u, 0u));

    // [56]: Jewel-sized Molten Amber-Ruby Pollinia Nectar Core nestled beneath column tip (matKind = 4)
    fillInstanceSegmentAB(
        outDescs[idx++], blasVas[3],
        hub + Vec3{0.0f, -0.05f, -0.28f},
        hub + Vec3{0.0f, -0.02f, -0.53f},
        0.125f, 0.118f,
        packInstanceMetadata(3u, 4u, 0u));

    // [57..62]: Separated Posterior Sepal Whorl (celadon-jade) + Anterior Wing Petals (orchid-amethyst) + 3-Lobed Labellum
    // [57] Dorsal Sepal (12h, posterior z + 0.14)
    const float lenDorsal = 1.05f + 0.97f * smoothOpen;
    fillInstanceBotanicalPetal(
        outDescs[idx++], blasVas[1],
        hub + Vec3{0.0f, 0.04f, 0.14f},
        1.5707963f, 0.24f + 1.10f * smoothOpen + breath, 0.0f,
        lenDorsal, 0.92f, 0.92f,
        packInstanceMetadata(1u, 3u, 0u));

    // [58..59] Anterior Lateral Butterfly Wing Petals (9:45 & 2:15, anterior z - 0.06, crisp notches above & below!)
    const float lenWing = 1.10f + 0.96f * smoothOpen;
    const float openWing = 0.26f + 0.90f * smoothOpen - breath;
    fillInstanceBotanicalPetal(
        outDescs[idx++], blasVas[1],
        hub + Vec3{0.05f, 0.02f, -0.06f},
        0.2792527f, openWing, -0.08f * smoothOpen,
        lenWing, 1.28f, 1.00f,
        packInstanceMetadata(1u, 3u, 1u));
    fillInstanceBotanicalPetal(
        outDescs[idx++], blasVas[1],
        hub + Vec3{-0.05f, 0.02f, -0.06f},
        kPi - 0.2792527f, openWing, 0.08f * smoothOpen,
        lenWing, 1.28f, 1.00f,
        packInstanceMetadata(1u, 3u, 2u));

    // [60..61] Posterior Swept Lower Lateral Sepals (7:30 & 4:30, posterior z + 0.14)
    const float lenLower = 1.00f + 0.92f * smoothOpen;
    const float openLower = 0.25f + 1.11f * smoothOpen + breath * 0.7f;
    fillInstanceBotanicalPetal(
        outDescs[idx++], blasVas[1],
        hub + Vec3{0.04f, -0.04f, 0.14f},
        -0.9075712f, openLower, 0.06f * smoothOpen,
        lenLower, 0.86f, 0.90f,
        packInstanceMetadata(1u, 3u, 3u));
    fillInstanceBotanicalPetal(
        outDescs[idx++], blasVas[1],
        hub + Vec3{-0.04f, -0.04f, 0.14f},
        -kPi + 0.9075712f, openLower, -0.06f * smoothOpen,
        lenLower, 0.86f, 0.90f,
        packInstanceMetadata(1u, 3u, 4u));

    // [62]: Central Sculpted 3-Lobed Cupped Labellum Lip (Mesh 2, subIdx = 5 -> crimson-ruby & nectar-gold throat)
    const float lenLip = 0.86f + 0.62f * smoothOpen;
    fillInstanceBotanicalPetal(
        outDescs[idx++], blasVas[2],
        hub + Vec3{0.0f, -0.07f, -0.14f},
        -1.5707963f, 0.20f + 0.72f * smoothOpen - breath * 0.5f, 0.0f,
        lenLip, 1.12f, 1.04f,
        packInstanceMetadata(2u, 3u, 5u));

    // [63..68]: 6 Compact Inner Throat Cristae Petals cupping the column without blocking outer petal clefts
    const float innerAngles[6] = {1.01f, 2.13f, 0.04f, 3.10f, -0.48f, -2.66f};
    for (uint32_t p = 0; p < 6u; ++p) {
        const float wob = 0.02f * std::sin(filmTime * 0.95f + static_cast<float>(p) * 1.1f);
        const float lenIn = 0.52f + 0.30f * smoothOpen;
        const float openIn = 0.18f + 0.54f * smoothOpen + wob;
        const float twistIn = ((p % 2u) == 0u) ? 0.14f : -0.14f;
        fillInstanceBotanicalPetal(
            outDescs[idx++], blasVas[1],
            hub + Vec3{0.0f, 0.0f, -0.06f},
            innerAngles[p], openIn, twistIn * smoothOpen,
            lenIn, 0.76f, 1.08f,
            packInstanceMetadata(1u, 3u, 6u + p));
    }

    // [69..78]: 10 Slender Recessed Emerald-Jade Calyx Lancets aligned behind sepal ribs (preserving crisp notches!)
    const float calyxAngles[10] = {
        1.5707963f, 1.33f, 1.81f,
        0.28f, kPi - 0.28f,
        -0.91f, -1.12f, -kPi + 0.91f, -kPi + 1.12f,
        -1.5707963f
    };
    for (uint32_t c = 0; c < 10u; ++c) {
        const float ang = calyxAngles[c];
        const float lenCal = 0.76f + 0.64f * smoothOpen;
        const float openCal = 0.28f + 1.12f * smoothOpen + 0.015f * std::cos(filmTime * 0.7f + ang * 2.0f);
        fillInstanceBotanicalPetal(
            outDescs[idx++], blasVas[1],
            hub + Vec3{0.0f, 0.0f, 0.24f},
            ang, openCal, 0.0f,
            lenCal, 0.34f, 0.78f,
            packInstanceMetadata(1u, 3u, 12u + c));
    }

    // [79..80]: Grounded Sanctuary Obsidian-Enamel Altar Plinth + Brushed-Brass Pedestal Collar (grounds stem to y = 0!)
    fillInstanceTransformAxisAligned(
        outDescs[idx++], blasVas[0], 0.0f, 1.05f, 6.28f, 0.56f, 1.05f, 0.56f,
        packInstanceMetadata(0u, 1u, 1u));
    fillInstanceTransformAxisAligned(
        outDescs[idx++], blasVas[0], 0.0f, 2.16f, 6.28f, 0.38f, 0.09f, 0.38f,
        packInstanceMetadata(0u, 6u, 0u));

    // [81..88]: 6 Delicate 24k Gold Stamen Filaments + 2 Labellum Throat Cirri Whiskers (Mesh 3, matKind = 6, subIdx = 2)
    Vec3 stamenTips[6]{};
    const float stamRolls[6] = {0.35f, 0.95f, 2.19f, 2.79f, -0.52f, -2.62f};
    for (uint32_t s = 0; s < 6u; ++s) {
        const float r = stamRolls[s];
        const float spread = 0.07f + 0.32f * smoothOpen;
        const Vec3 base = hub + Vec3{std::cos(r) * 0.05f, std::sin(r) * 0.05f - 0.03f, -0.14f};
        const Vec3 tip  = hub + Vec3{
            std::cos(r) * spread,
            std::sin(r) * spread * 0.78f - 0.04f,
            -0.26f - 0.44f * smoothOpen};
        stamenTips[s] = tip;
        fillInstanceSegmentAB(
            outDescs[idx++], blasVas[3], base, tip, 0.020f, 0.020f,
            packInstanceMetadata(3u, 6u, 2u));
    }

    // 2 Curved lip cirri whiskers sweeping forward from the labellum throat
    for (int w = 0; w < 2; ++w) {
        const float sgn = (w == 0) ? -1.0f : 1.0f;
        const Vec3 base = hub + Vec3{sgn * 0.08f, -0.12f, -0.22f};
        const Vec3 tip  = hub + Vec3{sgn * (0.14f + 0.24f * smoothOpen), -0.22f - 0.26f * smoothOpen, -0.34f - 0.52f * smoothOpen};
        fillInstanceSegmentAB(
            outDescs[idx++], blasVas[3], base, tip, 0.017f, 0.017f,
            packInstanceMetadata(3u, 6u, 2u));
    }

    // [89..95]: 6 Golden-Amber Anther Tip Jewels + 1 Dorsal Column Crest Prism (total = 96 instances!)
    for (uint32_t s = 0; s < 6u; ++s) {
        const Vec3 dir = normV(stamenTips[s] - hub);
        fillInstanceSegmentAB(
            outDescs[idx++], blasVas[3],
            stamenTips[s] - dir * 0.03f,
            stamenTips[s] + dir * 0.065f,
            0.042f, 0.042f,
            packInstanceMetadata(3u, (s % 2u == 0u) ? 4u : 3u, 0u));
    }
    fillInstanceSegmentAB(
        outDescs[idx++], blasVas[3],
        hub + Vec3{0.0f, 0.14f, -0.52f},
        hub + Vec3{0.0f, 0.24f, -0.64f},
        0.055f, 0.045f,
        packInstanceMetadata(3u, 3u, 0u));

    // [96..111]: Architecturally Accurate Taipei 101 at (0, 0..28.6, 37.5) — 16 instances!
    // [96..97]: 2-stage inward-sloped notched Podium Base (1F-25F, y = 0..5.2) via upside-down Mesh 4!
    fillInstanceBasisAndOrigin(
        outDescs[idx++], blasVas[4],
        Vec3{-2.48f, 0.0f, 0.0f}, Vec3{0.0f, -2.60f, 0.0f}, Vec3{0.0f, 0.0f, 2.48f},
        Vec3{0.0f, 2.60f, 37.5f},
        packInstanceMetadata(4u, 7u, 0u));
    fillInstanceBasisAndOrigin(
        outDescs[idx++], blasVas[4],
        Vec3{-2.14f, 0.0f, 0.0f}, Vec3{0.0f, -2.60f, 0.0f}, Vec3{0.0f, 0.0f, 2.14f},
        Vec3{0.0f, 5.20f, 37.5f},
        packInstanceMetadata(4u, 7u, 0u));

    // [98..105]: 8 Iconic 7-deg Outward-Canted Double-Notched Ruyi / Bamboo Modules (26F-89F, y = 5.2..21.2)
    for (uint32_t tier = 0; tier < 8u; ++tier) {
        const float yBase = 5.20f + static_cast<float>(tier) * 2.0f;
        const float taper = 1.0f - 0.018f * static_cast<float>(tier);
        const float wTop  = 1.98f * taper;
        // Slightly set back top module (tier 7) in +Z so the 660-ton Golden TMD Sphere gleams in front of its south sanctuary arch!
        const float zCenter = (tier == 7u) ? 38.05f : 37.5f;
        const float zScale  = (tier == 7u) ? (wTop * 0.78f) : wTop;
        fillInstanceBasisAndOrigin(
            outDescs[idx++], blasVas[4],
            Vec3{wTop, 0.0f, 0.0f}, Vec3{0.0f, 2.0f, 0.0f}, Vec3{0.0f, 0.0f, zScale},
            Vec3{0.0f, yBase, zCenter},
            packInstanceMetadata(4u, 7u, (tier == 7u) ? 1u : 0u));
    }

    // [106]: 660-Metric-Ton Polished 24k-Gold Tuned Mass Damper (TMD) Sphere at (0, 20.25, 36.15)
    fillInstanceSegmentAB(
        outDescs[idx++], blasVas[3],
        Vec3{0.0f, 19.67f, 36.15f},
        Vec3{0.0f, 20.83f, 36.15f},
        0.58f, 0.58f,
        packInstanceMetadata(3u, 6u, 3u));

    // [107..111]: Observatory Sanctuary Lantern (90F-91F) + Stepped Communications Spire + 508m Pinnacle Beacon
    fillInstanceBasisAndOrigin(
        outDescs[idx++], blasVas[4],
        Vec3{1.18f, 0.0f, 0.0f}, Vec3{0.0f, 1.60f, 0.0f}, Vec3{0.0f, 0.0f, 1.18f},
        Vec3{0.0f, 21.20f, 37.5f},
        packInstanceMetadata(4u, 7u, 1u));
    fillInstanceTransformAxisAligned(
        outDescs[idx++], blasVas[0], 0.0f, 23.60f, 37.5f, 0.58f, 0.82f, 0.58f,
        packInstanceMetadata(0u, 6u, 0u));
    fillInstanceTransformAxisAligned(
        outDescs[idx++], blasVas[0], 0.0f, 24.75f, 37.5f, 0.34f, 0.42f, 0.34f,
        packInstanceMetadata(0u, 6u, 2u));
    fillInstanceSegmentAB(
        outDescs[idx++], blasVas[3],
        Vec3{0.0f, 25.10f, 37.5f},
        Vec3{0.0f, 28.25f, 37.5f},
        0.14f, 0.14f,
        packInstanceMetadata(3u, 6u, 2u));
    fillInstanceSegmentAB(
        outDescs[idx++], blasVas[3],
        Vec3{0.0f, 28.15f, 37.5f},
        Vec3{0.0f, 28.75f, 37.5f},
        0.09f, 0.09f,
        packInstanceMetadata(3u, 4u, 0u));
}

void transitionResource(
    ID3D12GraphicsCommandList* cmd,
    ID3D12Resource* res,
    D3D12_RESOURCE_STATES before,
    D3D12_RESOURCE_STATES after) noexcept {
    if (!res || before == after) return;
    D3D12_RESOURCE_BARRIER b{};
    b.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
    b.Transition.pResource = res;
    b.Transition.StateBefore = before;
    b.Transition.StateAfter = after;
    b.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
    cmd->ResourceBarrier(1, &b);
}

uint64_t singleResourceAllocBytes(ID3D12Device* dev, const D3D12_RESOURCE_DESC& desc) noexcept {
    const D3D12_RESOURCE_ALLOCATION_INFO info = dev->GetResourceAllocationInfo(0, 1, &desc);
    return (info.SizeInBytes != UINT64_MAX) ? info.SizeInBytes : 0ULL;
}

D3D12_RESOURCE_DESC makeBufferDesc(uint64_t bytes, D3D12_RESOURCE_FLAGS flags = D3D12_RESOURCE_FLAG_NONE) noexcept {
    D3D12_RESOURCE_DESC rd{};
    rd.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
    rd.Width = std::max<uint64_t>(256ULL, bytes);
    rd.Height = 1;
    rd.DepthOrArraySize = 1;
    rd.MipLevels = 1;
    rd.SampleDesc.Count = 1;
    rd.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
    rd.Flags = flags;
    return rd;
}

D3D12_RESOURCE_DESC makeTex2dDesc(uint32_t w, uint32_t h, DXGI_FORMAT fmt, D3D12_RESOURCE_FLAGS flags) noexcept {
    D3D12_RESOURCE_DESC td{};
    td.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D;
    td.Width = std::max<uint32_t>(1u, w);
    td.Height = std::max<uint32_t>(1u, h);
    td.DepthOrArraySize = 1;
    td.MipLevels = 1;
    td.Format = fmt;
    td.SampleDesc.Count = 1;
    td.Layout = D3D12_TEXTURE_LAYOUT_UNKNOWN;
    td.Flags = flags;
    return td;
}

bool unpackRgb10ReadbackBuffer(
    ID3D12Resource* readbackBuf,
    const D3D12_PLACED_SUBRESOURCE_FOOTPRINT& footprint,
    uint64_t totalBytes,
    uint32_t width,
    uint32_t height,
    std::vector<uint8_t>& outRgba,
    std::vector<uint32_t>* outRgb10,
    std::string* outError) {
    if (outRgb10) outRgb10->resize(static_cast<size_t>(width) * height);
    outRgba.resize(static_cast<size_t>(width) * static_cast<size_t>(height) * 4u);

    D3D12_RANGE rr{0, static_cast<SIZE_T>(totalBytes)};
    const uint8_t* mapped = nullptr;
    if (FAILED(readbackBuf->Map(0, &rr, reinterpret_cast<void**>(const_cast<uint8_t**>(&mapped)))) || !mapped) {
        if (outError) *outError = "Failed to map RGB10 readback buffer";
        return false;
    }
    for (uint32_t y = 0; y < height; ++y) {
        const auto* row = reinterpret_cast<const uint32_t*>(
            mapped + footprint.Offset + static_cast<size_t>(y) * footprint.Footprint.RowPitch);
        if (outRgb10) {
            std::copy_n(row, width, outRgb10->data() + static_cast<size_t>(y) * width);
        }
        for (uint32_t x = 0; x < width; ++x) {
            const size_t dst = (static_cast<size_t>(y) * width + x) * 4u;
            for (uint32_t c = 0; c < 3; ++c) {
                outRgba[dst + c] = static_cast<uint8_t>((((row[x] >> (c * 10u)) & 1023u) * 255u + 511u) / 1023u);
            }
            outRgba[dst + 3] = 255;
        }
    }
    D3D12_RANGE wr{0, 0};
    readbackBuf->Unmap(0, &wr);
    return true;
}

bool unpackRgba8ReadbackBuffer(
    ID3D12Resource* readbackBuf,
    const D3D12_PLACED_SUBRESOURCE_FOOTPRINT& footprint,
    uint64_t totalBytes,
    uint32_t width,
    uint32_t height,
    std::vector<uint8_t>& outRgba,
    std::string* outError) {
    outRgba.resize(static_cast<size_t>(width) * static_cast<size_t>(height) * 4u);
    D3D12_RANGE rr{0, static_cast<SIZE_T>(totalBytes)};
    const uint8_t* mapped = nullptr;
    if (FAILED(readbackBuf->Map(0, &rr, reinterpret_cast<void**>(const_cast<uint8_t**>(&mapped)))) || !mapped) {
        if (outError) *outError = "Failed to map RGBA8 readback buffer";
        return false;
    }
    const size_t rowBytes = static_cast<size_t>(width) * 4u;
    for (uint32_t y = 0; y < height; ++y) {
        const uint8_t* srcRow = mapped + footprint.Offset + static_cast<size_t>(y) * footprint.Footprint.RowPitch;
        std::memcpy(outRgba.data() + static_cast<size_t>(y) * rowBytes, srcRow, rowBytes);
    }
    D3D12_RANGE wr{0, 0};
    readbackBuf->Unmap(0, &wr);
    return true;
}

constexpr D3D12_RESOURCE_STATES kCanvasReadState =
    D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE | D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE;
constexpr D3D12_RESOURCE_STATES kTensorReadState =
    D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE | D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE;

} // namespace

// The cached dashboard key holds 16-byte-aligned GPU constants; the padding that adds is intended.
#pragma warning(push)
#pragma warning(disable : 4324)
struct M1TaipeiSliceEffect::Impl {
    bool trilogy = false, injectMeshFailure = false;
    ShowVisualMode visualMode = ShowVisualMode::M1Slice60s;
    QualityPresetSpec activeSpecForParticles{};
    bool hardwareUploadUnavailable = false;
    std::unique_ptr<TrilogyMeshRenderer> trilogyMesh;
    std::unique_ptr<FroxelFogPass> froxelFog;
    std::unique_ptr<MotionBlurPass> motionBlur;
    bool lastFroxelFogActive = false;
    std::unique_ptr<NeuralRenderingSuite> neural;
    std::unique_ptr<FlowSmoke> smoke; // PhysX suite: NVIDIA Flow smoke
    bool smokeAttempted = false;
    uint32_t smokeAct = ~0u;          // the act its air belongs to
    DlssBridge dlss;
    bool soloDlssPrepared = false; // Reuse the canonical input size for the paired pass.

    void resolveCudaSimParams(
        int64_t samplePosition,
        int32_t sampleRate,
        const QualityPresetSpec& spec,
        uint32_t& outCount,
        uint32_t& outSimMode) const noexcept {
        const double tSec = static_cast<double>(samplePosition) / static_cast<double>(std::max<int32_t>(1, sampleRate));
        const bool isMutiny = (visualMode == ShowVisualMode::SoloCUDA) ||
                              (visualMode == ShowVisualMode::FullFilm360s && tSec >= 195.0 && tSec < 245.0);
        if (isMutiny) {
            outCount = std::clamp<uint32_t>(
                spec.particleBudget,
                LiveAcceleratorOrchestra::kSoloCudaParticleCount,
                LiveAcceleratorOrchestra::kMaxCudaParticleCount);
            outSimMode = 1u;
        } else {
            outCount = LiveAcceleratorOrchestra::kCudaParticleCount;
            outSimMode = 0u;
        }
    }

    bool isCueSignalHijackAt(double filmTimeSeconds) const noexcept {
        return visualMode == ShowVisualMode::FullFilm360s &&
               filmTimeSeconds >= 245.0 && filmTimeSeconds < 275.0;
    }
    // Compiled DXIL shader bytecodes
    std::vector<uint8_t> vsFullscreenBytes;
    std::vector<uint8_t> csDxrSceneBytes;
    std::vector<uint8_t> psRasterSceneBytes;
    std::vector<uint8_t> psBloomDownBytes;
    std::vector<uint8_t> psBloomUpBytes;
    std::vector<uint8_t> vsCompositeBytes;
    std::vector<uint8_t> psCompositeBytes;
    std::vector<uint8_t> psPresentHudBytes;
    std::vector<uint8_t> psHudCacheBytes, psHudCacheCleanBytes, psPresentCachedBytes, psPresentCachedFgBytes;
    std::vector<uint8_t> psFrameGenerationBytes;
    std::vector<uint8_t> psPresentCleanBytes;          // without the overlay-only HUD layers
    std::vector<uint8_t> psCleanFrameGenerationBytes;
    std::vector<uint8_t> csParticlesSubBytes;
    std::vector<uint8_t> vsParticlesBytes;
    std::vector<uint8_t> psParticlesBytes;
    std::vector<uint8_t> csTensorSubBytes;
    std::vector<uint8_t> csNv12PackBytes;

    // Root signatures & PSOs
    ComPtr<ID3D12RootSignature> gfxRootSig;
    ComPtr<ID3D12RootSignature> compositeRootSig;
    ComPtr<ID3D12RootSignature> presentRootSig;
    std::vector<uint8_t> presentRootSigBytes;
    ComPtr<ID3D12RootSignature> particlesGfxRootSig;
    ComPtr<ID3D12RootSignature> auxComputeRootSig;
    ComPtr<ID3D12RootSignature> dxrRootSig;

    ComPtr<ID3D12PipelineState> psoDxrScene;
    ComPtr<ID3D12PipelineState> psoRasterScene;
    ComPtr<ID3D12PipelineState> psoParticles3D;
    ComPtr<ID3D12PipelineState> psoParticlesSubCs;
    ComPtr<ID3D12PipelineState> psoTensorSubCs;
    ComPtr<ID3D12PipelineState> psoNv12PackCs;
    ComPtr<ID3D12PipelineState> psoBloomDown;
    ComPtr<ID3D12PipelineState> psoBloomUpAdditive;
    ComPtr<ID3D12PipelineState> psoCompositeCanvas;
    ComPtr<ID3D12PipelineState> psoPresentHud;
    ComPtr<ID3D12PipelineState> psoHudCache, psoHudCacheClean, psoPresentCached, psoPresentCachedFg;
    ComPtr<ID3D12PipelineState> psoCapture, psoCaptureClean;
    ComPtr<ID3D12Resource> hudCache;
    uint32_t hudCacheW = 0, hudCacheH = 0;
    uint64_t hudCacheUpdatedMs = 0;
    uint32_t hudRefreshGroup = 0;
    uint32_t hudLastPillAlpha = 0;
    uint32_t hudLastPresetBannerAlpha = 0;
    uint32_t hudLastStabilizePulse = 0;
    uint64_t hudLastFrameMs = 0;
    uint64_t hudInteractionSerial = 0;
    float hudLastFilmTime = 0.0f;
    float hudLastCaptionAlpha = 0.0f;
    GpuM1PresentConstants hudCacheKey{};
    bool hudCacheValid = false;
    ComPtr<ID3D12PipelineState> psoPresentWithMotionInputs;
    // For frames without the overlay or in hudMode 3 (optional: the two above draw them the same, slower).
    ComPtr<ID3D12PipelineState> psoPresentClean;
    ComPtr<ID3D12PipelineState> psoPresentCleanWithMotionInputs;
    DXGI_FORMAT presentPsoFormat = DXGI_FORMAT_UNKNOWN;
    bool presentFgAttempted = false;

    // Owned descriptor heaps:
    // rtvHeap (11 entries):
    //   [0]=sceneHdr, [1]=sceneDepth, [2..4]=bloomMips[0..2], [5]=canvasClean, [6]=canvasAbCompare,
    //   [7]=hudCache, [8..10]=bloomMips[3..5]
    // srvUavHeap (32 entries):
    //   [0]=UAV sceneHdr (u1), [1]=UAV sceneDepth (u2),
    //   [2]=SRV sceneDepth, [3]=SRV sceneHdr, [4..6]=legacy bloomMips[0..2] aliases, [7]=SRV tensorFieldTex,
    //   [8]=SRV canvasClean, [9]=SRV canvasAbCompare, [10]=SRV codecDecodedTex,
    //   [11]=UAV tensorFieldTex, [12]=RAW UAV nv12PackBuf, [13]=Structured UAV particleGpuBuf,
    //   [14..18]=present-pass table: SRV canvasClean, canvasAbCompare, codecDecodedTex, uiTextTex, hudCache
    //   [19..24]=composite table: physical distance, HDR, bloom0, DoF distance, bloom[min(2,N-1)], bloom[min(3,N-1)]
    //   [25..31]=bloom-pass table: [25]=sceneHdr, [26..31]=bloomMips[0..5]
    ComPtr<ID3D12DescriptorHeap> rtvHeap;
    ComPtr<ID3D12DescriptorHeap> srvUavHeap;
    uint32_t rtvDescSize = 0;
    uint32_t srvUavDescSize = 0;

    // Resolution-dependent offscreen 16:9 canvas bundle
    struct CanvasRequest {
        QualityPresetId preset;
        uint32_t width;
        uint32_t height;
        bool operator==(const CanvasRequest&) const noexcept = default;
    };
    struct RejectedCanvas {
        CanvasRequest request;
        uint64_t minimumBudgetBytes;
    };
    std::optional<RejectedCanvas> rejectedCanvas;
    uint32_t canvasW = 0;
    uint32_t canvasH = 0;
    uint32_t canvasBloomCount = kNumBloomMips;
    QualityPresetId canvasPreset = QualityPresetId::Balanced;
    uint64_t canvasGeneration = 0;
    uint64_t currentCanvasBundleBytes = 0;
    ComPtr<ID3D12Resource> sceneHdr;
    ComPtr<ID3D12Resource> sceneDepth;
    ComPtr<ID3D12Resource> sceneDofDepth;
    std::array<ComPtr<ID3D12Resource>, kNumBloomMips> bloomMips;
    std::array<uint32_t, kNumBloomMips> bloomW{};
    std::array<uint32_t, kNumBloomMips> bloomH{};
    ComPtr<ID3D12Resource> canvasClean;
    ComPtr<ID3D12Resource> canvasAbCompare;

    // Static 4-pillar GPU buffers & textures
    ComPtr<ID3D12Resource> tensorFieldTex;
    bool tensorFieldIsSubstitute = false;
    struct SimulationKey {
        int64_t sample;
        int32_t rate;
        uint32_t seed;
        Edition edition;
        float reveal, seconds;
        bool hardware;
        uint32_t count = 0, mode = 0;
        bool operator==(const SimulationKey&) const = default;
    };
    SimulationKey tensorKey{}, particleKey{};
    bool particleDrawIdle = false;
    D3D12_PLACED_SUBRESOURCE_FOOTPRINT tensorFootprint{};
    uint64_t tensorUploadBytes = 0;
    std::array<ComPtr<ID3D12Resource>, kTotalUploadSlots> tensorUploadBuf;

    ComPtr<ID3D12Resource> particleGpuBuf;
    uint32_t particleCapacity = 0;
    uint32_t substituteParticleCount() const noexcept {
        // The fallback shader uses whole groups of 64, up to 8192 entries.
        return (std::min)(particleCapacity & ~63u,
            canvasPreset == QualityPresetId::Lite ? 2048u : LiveAcceleratorOrchestra::kSubParticleCount);
    }
    uint32_t particleBufferCount = LiveAcceleratorOrchestra::kSubParticleCount;
    bool particleBufferIsSubstitute = true;
    std::array<ComPtr<ID3D12Resource>, kTotalUploadSlots> particleUploadBuf;

    ComPtr<ID3D12Resource> nv12PackBuf;
    std::array<ComPtr<ID3D12Resource>, kTotalUploadSlots> nv12ReadbackBuf;
    std::array<bool, kFrameSlots> nv12SlotReady{false, false, false};

    ComPtr<ID3D12Resource> codecDecodedTex;
    D3D12_PLACED_SUBRESOURCE_FOOTPRINT codecFootprint{};
    uint64_t codecUploadBytes = 0;
    std::array<ComPtr<ID3D12Resource>, kTotalUploadSlots> codecRgbaUploadBuf;
    std::vector<uint8_t> codecStagingRgba;
    bool codecHwTexValid = false;

    ComPtr<ID3D12Resource> presentCbUpload; // 512 bytes * kTotalUploadSlots

    // Localized text atlas (R8, include/boo/ui_text.hpp). Created only when a non-English catalog is loaded.
    ComPtr<ID3D12Resource> uiTextTex;
    std::array<ComPtr<ID3D12Resource>, kTotalUploadSlots> uiTextUploadBuf;
    std::unique_ptr<UiTextLayer> uiTextLayer;
    bool ensureUiTextResources(ID3D12Device* dev);
    void uploadUiText(ID3D12Device* dev, ID3D12GraphicsCommandList* cmd, uint32_t cbSlot, bool labels, bool caption);
    ComPtr<ID3D12Resource> abVerifyUav;

    // Dedicated GPU hardware timestamp query heap for exact Pass 1 RT/Raster execution ms (works in headless & swapchain!)
    ComPtr<ID3D12QueryHeap> checkTimestamps;
    ComPtr<ID3D12QueryHeap> checkVisibility;
    bool particleQueryRecorded = false;
    ComPtr<ID3D12Resource> checkReadback;
    ComPtr<ID3D12QueryHeap> rtTsHeap;
    ComPtr<ID3D12Resource> rtTsReadback;
    std::array<bool, kTotalUploadSlots> rtTsSlotValid{};
    uint64_t gpuTimestampFreq = 0;
    float lastRtSceneMs = 0.45f;

    // Live zero-SDK dynamic hardware orchestra (CUDA 65K vortex, Tensor MMA caustics, Media Foundation HW H.264 round-trip)
    LiveAcceleratorOrchestra liveAccel;
    bool accelCoreInited = false;
    bool accelCodecInited = false;

    // Hardware DXR 1.1 multi-mesh acceleration structures & 3-slot verification ring
    bool dxrHardwareCapable = false;
    bool dxrDisabledUntilRestart = false;
    bool dxrTier12 = false;
    bool dxrPipelineReady = false;
    bool dxrQuarantined = false;
    bool orbitalViewActive = false;
    bool tensorFieldIdle = false; // The last canonical frame drew nothing that samples the caustic field.
    uint64_t tensorFieldUpdates = 0;
    bool dxrVerified = false;
    uint64_t dxrStaticBytes = 0;

    std::array<MeshSlice, kNumBlasMeshes> meshSlices{};
    ComPtr<ID3D12Resource> blasVbUpload;
    ComPtr<ID3D12Resource> blasIbUpload;
    ComPtr<ID3D12Resource> blasScratch;
    std::array<ComPtr<ID3D12Resource>, kNumBlasMeshes> blasResults;
    ComPtr<ID3D12Resource> tlasInstanceUpload;
    ComPtr<ID3D12Resource> tlasScratch;
    ComPtr<ID3D12Resource> tlasResult;
    ComPtr<ID3D12Resource> zeroUploadBuf;
    std::array<ComPtr<ID3D12Resource>, kFrameSlots> dxrVerifyUav;
    std::array<ComPtr<ID3D12Resource>, kFrameSlots> dxrVerifyReadback;

    struct PendingVerifySlot {
        bool active = false;
        uint64_t generation = 0;
        uint32_t expectedSeq = 0;
    };
    std::array<PendingVerifySlot, kFrameSlots> slotPending{};
    uint64_t dxrGeneration = 1;
    uint32_t nextDxrSeq = 1;
    uint32_t lastVerifiedHits = 0;

    HardwareResult liveRtStatus{};
    HardwareResult liveCudaStatus{};
    HardwareResult liveTensorStatus{};
    HardwareResult liveCodecStatus{};
    std::array<LivePillarTelemetry, 4> livePillars{};

    bool externalNv12Active = false;
    bool externalTexUploaded = false;
    uint64_t externalNv12Seq = 0;
    uint64_t uploadedExternalSeq = 0;
    std::vector<uint8_t> externalNv12Buf;
    bool codecViewWasActive = false;
    Edition codecEdition = Edition::Family;
    uint64_t codecCanvasGeneration = 0;

    void invalidateCodecFrames() noexcept {
        liveAccel.invalidateCodecFrames();
        nv12SlotReady.fill(false);
        codecHwTexValid = false;
        externalTexUploaded = false;
        uploadedExternalSeq = 0;
        livePillars[3] = {};
        liveCodecStatus = {};
        liveCodecStatus.engine = EngineKind::Codec;
        codecViewWasActive = false;
    }

    void prepareCodecFrame(bool active, Edition edition) noexcept {
        if (codecViewWasActive && (!active || edition != codecEdition || codecCanvasGeneration != canvasGeneration))
            invalidateCodecFrames();
        codecViewWasActive = active;
        codecEdition = edition;
        codecCanvasGeneration = canvasGeneration;
    }

    void convertExternalNv12ToRgba8(std::vector<uint8_t>& outRgba) const noexcept;

    D3D12_CPU_DESCRIPTOR_HANDLE rtvAt(uint32_t idx) const noexcept {
        D3D12_CPU_DESCRIPTOR_HANDLE h = rtvHeap->GetCPUDescriptorHandleForHeapStart();
        h.ptr += static_cast<SIZE_T>(idx) * rtvDescSize;
        return h;
    }
    D3D12_CPU_DESCRIPTOR_HANDLE srvCpuAt(uint32_t idx) const noexcept {
        D3D12_CPU_DESCRIPTOR_HANDLE h = srvUavHeap->GetCPUDescriptorHandleForHeapStart();
        h.ptr += static_cast<SIZE_T>(idx) * srvUavDescSize;
        return h;
    }
    D3D12_GPU_DESCRIPTOR_HANDLE srvGpuAt(uint32_t idx) const noexcept {
        D3D12_GPU_DESCRIPTOR_HANDLE h = srvUavHeap->GetGPUDescriptorHandleForHeapStart();
        h.ptr += static_cast<UINT64>(idx) * srvUavDescSize;
        return h;
    }

    bool allocateStaticPillarResources(D3D12Context& d3d, const QualityPresetSpec& spec);
    bool ensureHardwareUploadResources(D3D12Context& d3d, bool cuda, bool tensor);
    bool ensureCodecReadbackResources(D3D12Context& d3d);
    bool ensureCodecTextureResources(D3D12Context& d3d);
    void ensureLiveAccelerators(const D3D12Context& d3d, bool needCuda, bool needTensor, bool needCodec);

    static CanvasRequest canvasRequest(const QualityPresetSpec& spec) noexcept {
        return {spec.id, std::clamp(spec.renderWidth, 320u, 3840u), std::clamp(spec.renderHeight, 180u, 2160u)};
    }
    bool canvasMatches(const CanvasRequest& request) const noexcept {
        const uint32_t bloomCount = bloomLevelsFor(request.preset);
        const bool useDof = trilogy && request.preset != QualityPresetId::Lite && request.preset != QualityPresetId::Safe;
        return canvasW == request.width && canvasH == request.height &&
               canvasBloomCount == bloomCount && bool(sceneDofDepth) == useDof;
    }
    bool buildRequestedCanvas(D3D12Context& d3d, const QualityPresetSpec& spec,
                              QualityPresetSpec& activeSpec, bool allowFallback);
    bool buildCanvasBundle(
        D3D12Context& d3d,
        uint32_t reqW,
        uint32_t reqH,
        uint64_t softVramLimitBytes,
        QualityPresetId preset,
        uint64_t* minimumBudgetBytes = nullptr);

    bool buildDxrResourcesAndWarmUp(D3D12Context& d3d, uint64_t softVramLimitBytes);
    // The present pass's pipelines: plain, and with frame-generation inputs. Their shader is the whole HUD and
    // dashboard, so a driver with an empty shader cache spends most of a minute on each. Given a compiler, the
    // two compile side by side on its threads and are ready once its waitAll() returns.
    bool ensurePresentPso(ID3D12Device* dev, DXGI_FORMAT swapchainFmt, PipelineCompiler* compiler = nullptr,
                          bool includeFrameGeneration = false);
    bool retryMissingPresentPsos(ID3D12Device* dev, DXGI_FORMAT swapchainFmt, bool includeFrameGeneration);
    void updateLiveRtStatus(bool disableRT, bool presetAllowsDxr) noexcept;
    void updateLiveAuxiliaryStatuses(
        bool isWarp,
        bool disableCUDA,
        bool presetAllowsCuda,
        bool disableTensor,
        bool presetAllowsTensor,
        bool disableCodec,
        bool codecViewActive) noexcept;
    void retireVerifySlot(uint32_t slot) noexcept;
    void readRtTimestampSlot(uint32_t slot) noexcept;
    GpuM1SceneConstants buildSceneConstants(const FrameContext& ctx, M1CameraState& outCam) const noexcept;

    void recordBloomAndCompositeToTarget(
        ID3D12GraphicsCommandList* cmd,
        const FrameContext& ctx,
        const M1CameraState& cam,
        const ActGrade& grade,
        ID3D12Resource* targetCanvas,
        uint32_t targetRtvIndex,
        D3D12Context* timestampCtx,
        bool allowCaDefocusFade);

    void recordScenePipelineToCanvas(
        D3D12Context& d3d,
        ID3D12GraphicsCommandList* cmd,
        const FrameContext& ctx,
        const ActGrade& grade,
        bool useDxr,
        bool useCuda,
        bool useTensor,
        bool skipSharedCudaUpdate,
        bool skipSharedTensorUpdate,
        ID3D12Resource* targetCanvas,
        uint32_t targetRtvIndex,
        uint32_t slot,
        bool isCanonicalPass,
        bool recordTimestamps,
        bool compareDirectorLighting = false,
        bool pairedCapture = false,
        bool soloNeuralComparison = false,
        bool matchedResolve = false);

    void recordNv12PackAndReadback(
        ID3D12GraphicsCommandList* cmd,
        uint32_t readbackSlot);

    bool uploadCodecRgbaToGpu(
        ID3D12GraphicsCommandList* cmd,
        uint32_t uploadSlot,
        const std::vector<uint8_t>& rgbaBytes,
        bool markHwVerified = true);

    void recordSwapchainPresentPass(
        ID3D12Device* dev,
        ID3D12GraphicsCommandList* cmd,
        uint32_t targetWidth,
        uint32_t targetHeight,
        DXGI_FORMAT targetFormat,
        uint32_t targetBits,
        uint32_t cbSlot,
        const FrameContext& ctx,
        const HudTelemetrySnapshot& hud,
        AbCompareEngine abEngine,
        bool codecHijackActive,
        RendererFeatureState pathState,
        RendererFeatureState upscaleState, RendererFeatureState reconstructionState, bool writeFrameInputs=false,
        D3D12Context* onscreen=nullptr, const D3D12_CPU_DESCRIPTOR_HANDLE* captureTarget=nullptr);
};
#pragma warning(pop)

M1TaipeiSliceEffect::M1TaipeiSliceEffect(
    D3D12Context& d3d,
    const QualityPresetSpec& initialSpec,
    bool disableRT,
    bool simulateInitFailure,
    bool disableCUDA,
    bool disableTensor,
    bool disableCodec,
    bool enableCodecHijack,
    bool trilogy,
    bool injectMeshFailure,
    ShowVisualMode visualMode)
    : d3d_(d3d),
      activeSpec_(initialSpec),
      disableRT_(disableRT),
      disableCUDA_(disableCUDA),
      disableTensor_(disableTensor),
      disableCodec_(disableCodec),
      codecHijackActive_(enableCodecHijack),
      graphicsSwitches_(d3d.graphicsFeatureSwitches()),
      simulateInitFailure_(simulateInitFailure),
      impl_(std::make_unique<Impl>()) {
    if (trilogy && visualMode == ShowVisualMode::M1Slice60s) {
        visualMode = ShowVisualMode::M2Trilogy180s;
    }
    impl_->visualMode = visualMode;
    impl_->activeSpecForParticles = initialSpec;
    impl_->trilogy = (visualMode != ShowVisualMode::M1Slice60s && visualMode != ShowVisualMode::LegacyM0);
    impl_->injectMeshFailure = injectMeshFailure;
}

ShowVisualMode M1TaipeiSliceEffect::visualMode() const noexcept {
    return impl_ ? impl_->visualMode : ShowVisualMode::LegacyM0;
}

M1TaipeiSliceEffect::~M1TaipeiSliceEffect() {
    shutdown();
}

bool M1TaipeiSliceEffect::Impl::ensurePresentPso(ID3D12Device* dev, DXGI_FORMAT swapchainFmt, PipelineCompiler* compiler,
                                                 bool includeFrameGeneration) {
    const bool havePlain = psoPresentHud && presentPsoFormat == swapchainFmt;
    if (havePlain && (!includeFrameGeneration || presentFgAttempted)) {
        return true;
    }
    D3D12_GRAPHICS_PIPELINE_STATE_DESC pd{};
    pd.pRootSignature = presentRootSig.Get();
    pd.VS = {vsFullscreenBytes.data(), vsFullscreenBytes.size()};
    pd.PS = {psPresentHudBytes.data(), psPresentHudBytes.size()};
    pd.BlendState.RenderTarget[0].RenderTargetWriteMask = D3D12_COLOR_WRITE_ENABLE_ALL;
    pd.SampleMask = UINT_MAX;
    pd.RasterizerState.FillMode = D3D12_FILL_MODE_SOLID;
    pd.RasterizerState.CullMode = D3D12_CULL_MODE_NONE;
    pd.RasterizerState.DepthClipEnable = TRUE;
    pd.PrimitiveTopologyType = D3D12_PRIMITIVE_TOPOLOGY_TYPE_TRIANGLE;
    pd.NumRenderTargets = 1;
    pd.RTVFormats[0] = swapchainFmt;
    pd.SampleDesc.Count = 1;

    if (!havePlain) {
    psoPresentHud.Reset();
    psoHudCache.Reset(); psoHudCacheClean.Reset(); psoPresentCached.Reset(); psoPresentCachedFg.Reset();
    psoPresentWithMotionInputs.Reset();
    psoPresentClean.Reset();
    psoPresentCleanWithMotionInputs.Reset();
    presentPsoFormat = swapchainFmt;
    presentFgAttempted = false;
    // Each compile writes only its own pipeline; nothing reads one before they are all done.
    auto createPresentPso = [this, dev](const D3D12_GRAPHICS_PIPELINE_STATE_DESC& desc, ComPtr<ID3D12PipelineState>& out) {
        return createGraphicsPipelineStateWithSerializedRootSig(
            dev, &desc,
            presentRootSigBytes.empty() ? nullptr : presentRootSigBytes.data(),
            presentRootSigBytes.size(),
            IID_PPV_ARGS(&out));
    };
    auto plain = [this, createPresentPso, pd] {
        ComPtr<ID3D12PipelineState> built;
        if (FAILED(createPresentPso(pd, built)) || !built) return false;
        psoPresentHud = std::move(built);
        return true;
    };
    const uint64_t plainBytes = vsFullscreenBytes.size() + psPresentHudBytes.size();
    if (compiler) compiler->start("M1 present and HUD", plainBytes, plain);
    else if (!plain()) return false;

    // Build the cache producer and cheap composite at startup, before any frame is recorded.
    if (!psHudCacheBytes.empty() && !psPresentCachedBytes.empty()) {
        D3D12_GRAPHICS_PIPELINE_STATE_DESC cache = pd;
        cache.RTVFormats[0] = DXGI_FORMAT_R8G8B8A8_UNORM;
        cache.PS = {psHudCacheBytes.data(), psHudCacheBytes.size()};
        auto buildCache = [this, createPresentPso, cache] {
            return SUCCEEDED(createPresentPso(cache, psoHudCache));
        };
        if (compiler) compiler->start("M1 dashboard cache", vsFullscreenBytes.size() + psHudCacheBytes.size(), buildCache);
        else if (!buildCache()) return false;
        if (!psHudCacheCleanBytes.empty()) {
            auto cleanCache = cache;
            cleanCache.PS = {psHudCacheCleanBytes.data(), psHudCacheCleanBytes.size()};
            auto buildCleanCache = [this, createPresentPso, cleanCache] {
                return SUCCEEDED(createPresentPso(cleanCache, psoHudCacheClean));
            };
            if (compiler) compiler->start("M1 clean dashboard cache", vsFullscreenBytes.size() + psHudCacheCleanBytes.size(), buildCleanCache);
            else if (!buildCleanCache()) return false;
        }
        D3D12_GRAPHICS_PIPELINE_STATE_DESC cached = pd;
        cached.PS = {psPresentCachedBytes.data(), psPresentCachedBytes.size()};
        auto buildCached = [this, createPresentPso, cached] {
            return SUCCEEDED(createPresentPso(cached, psoPresentCached));
        };
        if (compiler) compiler->start("M1 cached present", vsFullscreenBytes.size() + psPresentCachedBytes.size(), buildCached);
        else if (!buildCached()) return false;
    }

    // Capture has a fixed RGBA8 target, independently of the live swapchain format.
    // Keeping its PSOs separate prevents a 10-bit live pipeline being replaced by a capture.
    if (!psoCapture) {
        D3D12_GRAPHICS_PIPELINE_STATE_DESC capture = pd;
        capture.RTVFormats[0] = DXGI_FORMAT_R8G8B8A8_UNORM;
        auto buildCapture = [this, createPresentPso, capture] {
            return SUCCEEDED(createPresentPso(capture, psoCapture));
        };
        if (compiler) compiler->start("M1 capture present", vsFullscreenBytes.size() + psPresentHudBytes.size(), buildCapture);
        else if (!buildCapture()) return false;
    }
    // The clean pipelines leave out the overlay-only HUD layers; they draw frames without the overlay or
    // in hudMode 3 faster. Optional: the full pipelines draw those frames the same.
    if (psPresentCleanBytes.empty()) readShaderCso("assets/shaders/m1_present_clean.cso", psPresentCleanBytes);
    if (!psPresentCleanBytes.empty()) {
        D3D12_GRAPHICS_PIPELINE_STATE_DESC clean = pd;
        clean.PS = {psPresentCleanBytes.data(), psPresentCleanBytes.size()};
        auto cleanPlain = [this, createPresentPso, clean] {
            createPresentPso(clean, psoPresentClean);
            return true;
        };
        if (!psoCaptureClean) {
            auto captureClean = clean;
            captureClean.RTVFormats[0] = DXGI_FORMAT_R8G8B8A8_UNORM;
            auto buildCaptureClean = [this, createPresentPso, captureClean] {
                createPresentPso(captureClean, psoCaptureClean);
                return true;
            };
            if (compiler) compiler->start("M1 clean capture present", vsFullscreenBytes.size() + psPresentCleanBytes.size(), buildCaptureClean);
            else buildCaptureClean();
        }
        const uint64_t cleanBytes = vsFullscreenBytes.size() + psPresentCleanBytes.size();
        if (compiler) compiler->start("M1 present without the overlay", cleanBytes, cleanPlain);
        else cleanPlain();
    }

    }
    if (!includeFrameGeneration) return true;
    presentFgAttempted = true;
    auto createFgPresentPso = [this, dev](const D3D12_GRAPHICS_PIPELINE_STATE_DESC& desc, ComPtr<ID3D12PipelineState>& out) {
        return createGraphicsPipelineStateWithSerializedRootSig(
            dev, &desc,
            presentRootSigBytes.empty() ? nullptr : presentRootSigBytes.data(),
            presentRootSigBytes.size(),
            IID_PPV_ARGS(&out));
    };
    if (!psPresentCachedFgBytes.empty()) {
        D3D12_GRAPHICS_PIPELINE_STATE_DESC fg = pd;
        fg.PS = {psPresentCachedFgBytes.data(), psPresentCachedFgBytes.size()};
        fg.NumRenderTargets = 3;
        fg.RTVFormats[1] = swapchainFmt; fg.RTVFormats[2] = DXGI_FORMAT_R8_UNORM;
        auto buildCachedFg = [this, createFgPresentPso, fg] {
            createFgPresentPso(fg, psoPresentCachedFg);
            return true;
        };
        if (compiler) compiler->start("M1 cached present with frame generation", vsFullscreenBytes.size() + psPresentCachedFgBytes.size(), buildCachedFg);
        else buildCachedFg();
    }
    if (psFrameGenerationBytes.empty()) readShaderCso("assets/shaders/m1_present_frame_generation.cso",psFrameGenerationBytes);
    if (!psFrameGenerationBytes.empty()) {
        D3D12_GRAPHICS_PIPELINE_STATE_DESC fg = pd;
        fg.PS={psFrameGenerationBytes.data(),psFrameGenerationBytes.size()};fg.NumRenderTargets=3;
        fg.RTVFormats[1]=swapchainFmt;fg.RTVFormats[2]=DXGI_FORMAT_R8_UNORM;
        // Optional: without it, frames present without frame-generation inputs.
        auto withMotionInputs = [this, createFgPresentPso, fg] {
            createFgPresentPso(fg, psoPresentWithMotionInputs);
            return true;
        };
        const uint64_t fgBytes = vsFullscreenBytes.size() + psFrameGenerationBytes.size();
        if (compiler) compiler->start("M1 present with frame-generation inputs", fgBytes, withMotionInputs);
        else withMotionInputs();

        if (psCleanFrameGenerationBytes.empty())
            readShaderCso("assets/shaders/m1_present_clean_frame_generation.cso", psCleanFrameGenerationBytes);
        if (!psCleanFrameGenerationBytes.empty()) {
            D3D12_GRAPHICS_PIPELINE_STATE_DESC cleanFg = fg;
            cleanFg.PS = {psCleanFrameGenerationBytes.data(), psCleanFrameGenerationBytes.size()};
            auto cleanWithMotionInputs = [this, createFgPresentPso, cleanFg] {
                createFgPresentPso(cleanFg, psoPresentCleanWithMotionInputs);
                return true;
            };
            const uint64_t cleanFgBytes = vsFullscreenBytes.size() + psCleanFrameGenerationBytes.size();
            if (compiler) compiler->start("M1 present without the overlay, frame-generation inputs", cleanFgBytes, cleanWithMotionInputs);
            else cleanWithMotionInputs();
        }
    }
    return true;
}

bool M1TaipeiSliceEffect::Impl::retryMissingPresentPsos(ID3D12Device* dev, DXGI_FORMAT swapchainFmt,
                                                        bool includeFrameGeneration) {
    if (!dev || !presentRootSig) return false;
    D3D12_GRAPHICS_PIPELINE_STATE_DESC pd{};
    pd.pRootSignature = presentRootSig.Get();
    pd.VS = {vsFullscreenBytes.data(), vsFullscreenBytes.size()};
    pd.PS = {psPresentHudBytes.data(), psPresentHudBytes.size()};
    pd.BlendState.RenderTarget[0].RenderTargetWriteMask = D3D12_COLOR_WRITE_ENABLE_ALL;
    pd.SampleMask = UINT_MAX;
    pd.RasterizerState.FillMode = D3D12_FILL_MODE_SOLID;
    pd.RasterizerState.CullMode = D3D12_CULL_MODE_NONE;
    pd.RasterizerState.DepthClipEnable = TRUE;
    pd.PrimitiveTopologyType = D3D12_PRIMITIVE_TOPOLOGY_TYPE_TRIANGLE;
    pd.NumRenderTargets = 1;
    pd.RTVFormats[0] = swapchainFmt;
    pd.SampleDesc.Count = 1;

    auto retryIfMissing = [dev](const D3D12_GRAPHICS_PIPELINE_STATE_DESC& desc, ComPtr<ID3D12PipelineState>& out) -> bool {
        if (out) return true;
        return SUCCEEDED(dev->CreateGraphicsPipelineState(&desc, IID_PPV_ARGS(&out))) && out != nullptr;
    };

    // Required base present & capture pipelines (retried independently without resetting existing PSDB hits).
    if (!retryIfMissing(pd, psoPresentHud)) return false;
    if (!psHudCacheBytes.empty() && !psPresentCachedBytes.empty()) {
        D3D12_GRAPHICS_PIPELINE_STATE_DESC cache = pd;
        cache.RTVFormats[0] = DXGI_FORMAT_R8G8B8A8_UNORM;
        cache.PS = {psHudCacheBytes.data(), psHudCacheBytes.size()};
        if (!retryIfMissing(cache, psoHudCache)) return false;
        if (!psHudCacheCleanBytes.empty()) {
            auto cleanCache = cache;
            cleanCache.PS = {psHudCacheCleanBytes.data(), psHudCacheCleanBytes.size()};
            if (!retryIfMissing(cleanCache, psoHudCacheClean)) return false;
        }
        D3D12_GRAPHICS_PIPELINE_STATE_DESC cached = pd;
        cached.PS = {psPresentCachedBytes.data(), psPresentCachedBytes.size()};
        if (!retryIfMissing(cached, psoPresentCached)) return false;
    }
    {
        D3D12_GRAPHICS_PIPELINE_STATE_DESC capture = pd;
        capture.RTVFormats[0] = DXGI_FORMAT_R8G8B8A8_UNORM;
        if (!retryIfMissing(capture, psoCapture)) return false;
    }

    // Optional clean and Frame Generation present variants: retry each missing eligible variant independently.
    if (!psPresentCleanBytes.empty()) {
        D3D12_GRAPHICS_PIPELINE_STATE_DESC clean = pd;
        clean.PS = {psPresentCleanBytes.data(), psPresentCleanBytes.size()};
        (void)retryIfMissing(clean, psoPresentClean);
        auto captureClean = clean;
        captureClean.RTVFormats[0] = DXGI_FORMAT_R8G8B8A8_UNORM;
        (void)retryIfMissing(captureClean, psoCaptureClean);
    }
    if (includeFrameGeneration) {
        if (!psPresentCachedFgBytes.empty()) {
            D3D12_GRAPHICS_PIPELINE_STATE_DESC fg = pd;
            fg.PS = {psPresentCachedFgBytes.data(), psPresentCachedFgBytes.size()};
            fg.NumRenderTargets = 3;
            fg.RTVFormats[1] = swapchainFmt; fg.RTVFormats[2] = DXGI_FORMAT_R8_UNORM;
            (void)retryIfMissing(fg, psoPresentCachedFg);
        }
        if (!psFrameGenerationBytes.empty()) {
            D3D12_GRAPHICS_PIPELINE_STATE_DESC fg = pd;
            fg.PS = {psFrameGenerationBytes.data(), psFrameGenerationBytes.size()};
            fg.NumRenderTargets = 3;
            fg.RTVFormats[1] = swapchainFmt; fg.RTVFormats[2] = DXGI_FORMAT_R8_UNORM;
            (void)retryIfMissing(fg, psoPresentWithMotionInputs);
            if (!psCleanFrameGenerationBytes.empty()) {
                D3D12_GRAPHICS_PIPELINE_STATE_DESC cleanFg = fg;
                cleanFg.PS = {psCleanFrameGenerationBytes.data(), psCleanFrameGenerationBytes.size()};
                (void)retryIfMissing(cleanFg, psoPresentCleanWithMotionInputs);
            }
        }
    }
    presentPsoFormat = swapchainFmt;
    return psoPresentHud != nullptr && psoCapture != nullptr;
}

bool M1TaipeiSliceEffect::Impl::allocateStaticPillarResources(D3D12Context& d3d, const QualityPresetSpec& spec) {
    auto* dev = static_cast<ID3D12Device*>(d3d.deviceRaw());
    if (!dev) return false;

    if (auto* q = static_cast<ID3D12CommandQueue*>(d3d.commandQueueRaw())) {
        q->GetTimestampFrequency(&gpuTimestampFreq);
    }

    D3D12_HEAP_PROPERTIES defaultHeap{};
    defaultHeap.Type = D3D12_HEAP_TYPE_DEFAULT;
    D3D12_HEAP_PROPERTIES uploadHeap{};
    uploadHeap.Type = D3D12_HEAP_TYPE_UPLOAD;
    D3D12_HEAP_PROPERTIES rbHeap{};
    rbHeap.Type = D3D12_HEAP_TYPE_READBACK;

    // 1. Tensor Core 320x180 RGBA16F field texture + upload ring
    const D3D12_RESOURCE_DESC tensorDesc = makeTex2dDesc(
        LiveAcceleratorOrchestra::kTensorWidth,
        LiveAcceleratorOrchestra::kTensorHeight,
        DXGI_FORMAT_R16G16B16A16_FLOAT,
        D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS);
    if (FAILED(dev->CreateCommittedResource(
            &defaultHeap, D3D12_HEAP_FLAG_NONE, &tensorDesc,
            kTensorReadState, nullptr, IID_PPV_ARGS(&tensorFieldTex)))) {
        return false;
    }
    UINT numRows = 0;
    UINT64 rowBytes = 0;
    dev->GetCopyableFootprints(&tensorDesc, 0, 1, 0, &tensorFootprint, &numRows, &rowBytes, &tensorUploadBytes);

    // 2. Up-to-262,144-particle GPU StructuredBuffer + upload ring (65,536 M1/M2 default; 102,400..262,144 SoloCUDA/Act 4)
    particleCapacity = (!d3d.isWarp() && d3d.adapterVendorId() == 0x10DEu && spec.allowCuda)
        ? LiveAcceleratorOrchestra::kMaxCudaParticleCount : LiveAcceleratorOrchestra::kSubParticleCount;
    const uint64_t kParticleBufBytes = static_cast<uint64_t>(particleCapacity) * sizeof(LiveParticleState);
    const D3D12_RESOURCE_DESC partGpuDesc = makeBufferDesc(kParticleBufBytes, D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS);
    if (FAILED(dev->CreateCommittedResource(
            &defaultHeap, D3D12_HEAP_FLAG_NONE, &partGpuDesc,
            D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE, nullptr, IID_PPV_ARGS(&particleGpuBuf)))) {
        return false;
    }

    // 3. 1280x720 NV12 pack UAV + 1280x720 RGBA8 decoded texture (pre-allocated statically so
    //    shader-visible descriptors [10], [12], [16] are written once before any frame is submitted;
    //    the CPU-visible readback/upload rings remain lazily allocated with zero descriptor writes).
    constexpr uint64_t kNv12Bytes = 1280ULL * 720ULL * 3ULL / 2ULL; // 1,382,400 bytes
    const D3D12_RESOURCE_DESC nv12GpuDesc = makeBufferDesc(kNv12Bytes, D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS);
    const D3D12_RESOURCE_DESC codecTexDesc = makeTex2dDesc(
        LiveAcceleratorOrchestra::kCodecWidth,
        LiveAcceleratorOrchestra::kCodecHeight,
        DXGI_FORMAT_R8G8B8A8_UNORM,
        D3D12_RESOURCE_FLAG_NONE);
    if (FAILED(dev->CreateCommittedResource(
            &defaultHeap, D3D12_HEAP_FLAG_NONE, &nv12GpuDesc,
            D3D12_RESOURCE_STATE_UNORDERED_ACCESS, nullptr, IID_PPV_ARGS(&nv12PackBuf))) ||
        FAILED(dev->CreateCommittedResource(
            &defaultHeap, D3D12_HEAP_FLAG_NONE, &codecTexDesc,
            D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE, nullptr, IID_PPV_ARGS(&codecDecodedTex)))) {
        return false;
    }
    dev->GetCopyableFootprints(&codecTexDesc, 0, 1, 0, &codecFootprint, &numRows, &rowBytes, &codecUploadBytes);

    const D3D12_RESOURCE_DESC presentCbDesc = makeBufferDesc(512ULL * kTotalUploadSlots);
    const D3D12_RESOURCE_DESC abVerDesc     = makeBufferDesc(256ULL, D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS);
    const D3D12_RESOURCE_DESC tsRbDesc      = makeBufferDesc(16ULL * kTotalUploadSlots);
    if (FAILED(dev->CreateCommittedResource(&uploadHeap,  D3D12_HEAP_FLAG_NONE, &presentCbDesc, D3D12_RESOURCE_STATE_GENERIC_READ, nullptr, IID_PPV_ARGS(&presentCbUpload))) ||
        FAILED(dev->CreateCommittedResource(&defaultHeap, D3D12_HEAP_FLAG_NONE, &abVerDesc,     D3D12_RESOURCE_STATE_UNORDERED_ACCESS, nullptr, IID_PPV_ARGS(&abVerifyUav))) ||
        FAILED(dev->CreateCommittedResource(&rbHeap,      D3D12_HEAP_FLAG_NONE, &tsRbDesc,      D3D12_RESOURCE_STATE_COPY_DEST, nullptr, IID_PPV_ARGS(&rtTsReadback)))) {
        return false;
    }

    D3D12_QUERY_HEAP_DESC qhd{};
    qhd.Type = D3D12_QUERY_HEAP_TYPE_TIMESTAMP;
    qhd.Count = 2u * kTotalUploadSlots;
    if (FAILED(dev->CreateQueryHeap(&qhd, IID_PPV_ARGS(&rtTsHeap)))) {
        return false;
    }

    // Write static SRV/UAV descriptors [7], [10], [11], [12], [13]
    D3D12_SHADER_RESOURCE_VIEW_DESC srvTensor{};
    srvTensor.Shader4ComponentMapping = D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;
    srvTensor.Format = DXGI_FORMAT_R16G16B16A16_FLOAT;
    srvTensor.ViewDimension = D3D12_SRV_DIMENSION_TEXTURE2D;
    srvTensor.Texture2D.MipLevels = 1;
    dev->CreateShaderResourceView(tensorFieldTex.Get(), &srvTensor, srvCpuAt(7u));

    D3D12_SHADER_RESOURCE_VIEW_DESC srvCodec = srvTensor;
    srvCodec.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    dev->CreateShaderResourceView(codecDecodedTex.Get(), &srvCodec, srvCpuAt(10u));
    dev->CreateShaderResourceView(codecDecodedTex.Get(), &srvCodec, srvCpuAt(16u));

    D3D12_UNORDERED_ACCESS_VIEW_DESC uavTensor{};
    uavTensor.Format = DXGI_FORMAT_R16G16B16A16_FLOAT;
    uavTensor.ViewDimension = D3D12_UAV_DIMENSION_TEXTURE2D;
    dev->CreateUnorderedAccessView(tensorFieldTex.Get(), nullptr, &uavTensor, srvCpuAt(11u));

    D3D12_UNORDERED_ACCESS_VIEW_DESC uavNv12{};
    uavNv12.Format = DXGI_FORMAT_R32_TYPELESS;
    uavNv12.ViewDimension = D3D12_UAV_DIMENSION_BUFFER;
    uavNv12.Buffer.NumElements = static_cast<UINT>(kNv12Bytes / 4ULL);
    uavNv12.Buffer.Flags = D3D12_BUFFER_UAV_FLAG_RAW;
    dev->CreateUnorderedAccessView(nv12PackBuf.Get(), nullptr, &uavNv12, srvCpuAt(12u));

    D3D12_UNORDERED_ACCESS_VIEW_DESC uavParticles{};
    uavParticles.Format = DXGI_FORMAT_UNKNOWN;
    uavParticles.ViewDimension = D3D12_UAV_DIMENSION_BUFFER;
    uavParticles.Buffer.NumElements = particleCapacity;
    uavParticles.Buffer.StructureByteStride = sizeof(LiveParticleState);
    dev->CreateUnorderedAccessView(particleGpuBuf.Get(), nullptr, &uavParticles, srvCpuAt(13u));

    return ensureHardwareUploadResources(d3d, spec.allowCuda, spec.allowTensor);
}

bool M1TaipeiSliceEffect::Impl::ensureHardwareUploadResources(D3D12Context& d3d, bool cuda, bool tensor) {
    if (d3d.isWarp() || d3d.adapterVendorId() != 0x10DEu) return true;
    auto* dev = static_cast<ID3D12Device*>(d3d.deviceRaw());
    if (!dev) return false;
    if (cuda && particleCapacity < LiveAcceleratorOrchestra::kMaxCudaParticleCount) {
        D3D12_HEAP_PROPERTIES gpu{}; gpu.Type = D3D12_HEAP_TYPE_DEFAULT;
        const auto desc = makeBufferDesc(static_cast<uint64_t>(LiveAcceleratorOrchestra::kMaxCudaParticleCount) * sizeof(LiveParticleState), D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS);
        ComPtr<ID3D12Resource> larger;
        if (FAILED(dev->CreateCommittedResource(&gpu, D3D12_HEAP_FLAG_NONE, &desc, D3D12_RESOURCE_STATE_COPY_DEST, nullptr, IID_PPV_ARGS(&larger)))) return false;
        if (!d3d.waitForGpu("waitForGpu: particle buffer growth") || !d3d.executeSingleCommandListAndWait([&](void* raw) {
            auto* cmd = static_cast<ID3D12GraphicsCommandList*>(raw);
            transitionResource(cmd, particleGpuBuf.Get(), D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE, D3D12_RESOURCE_STATE_COPY_SOURCE);
            cmd->CopyBufferRegion(larger.Get(), 0, particleGpuBuf.Get(), 0, static_cast<uint64_t>(particleCapacity) * sizeof(LiveParticleState));
            transitionResource(cmd, larger.Get(), D3D12_RESOURCE_STATE_COPY_DEST, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE);
        })) return false;
        particleGpuBuf = std::move(larger);
        particleCapacity = LiveAcceleratorOrchestra::kMaxCudaParticleCount;
        D3D12_UNORDERED_ACCESS_VIEW_DESC uav{}; uav.Format = DXGI_FORMAT_UNKNOWN;
        uav.ViewDimension = D3D12_UAV_DIMENSION_BUFFER; uav.Buffer.NumElements = particleCapacity;
        uav.Buffer.StructureByteStride = sizeof(LiveParticleState);
        dev->CreateUnorderedAccessView(particleGpuBuf.Get(), nullptr, &uav, srvCpuAt(13u));
    }
    D3D12_HEAP_PROPERTIES heap{}; heap.Type = D3D12_HEAP_TYPE_UPLOAD;
    const auto tensorDesc = makeBufferDesc(tensorUploadBytes);
    const auto particleDesc = makeBufferDesc(static_cast<uint64_t>(LiveAcceleratorOrchestra::kMaxCudaParticleCount) * sizeof(LiveParticleState));
    for (uint32_t slot = 0; slot < kTotalUploadSlots; ++slot) {
        if (tensor && !tensorUploadBuf[slot] && FAILED(dev->CreateCommittedResource(&heap, D3D12_HEAP_FLAG_NONE, &tensorDesc, D3D12_RESOURCE_STATE_GENERIC_READ, nullptr, IID_PPV_ARGS(&tensorUploadBuf[slot])))) return false;
        if (cuda && !particleUploadBuf[slot] && FAILED(dev->CreateCommittedResource(&heap, D3D12_HEAP_FLAG_NONE, &particleDesc, D3D12_RESOURCE_STATE_GENERIC_READ, nullptr, IID_PPV_ARGS(&particleUploadBuf[slot])))) return false;
    }
    return true;
}

bool M1TaipeiSliceEffect::Impl::ensureCodecReadbackResources(D3D12Context& d3d) {
    if (nv12PackBuf && nv12ReadbackBuf[kTotalUploadSlots - 1u]) return true;
    auto* dev = static_cast<ID3D12Device*>(d3d.deviceRaw());
    if (!dev || !nv12PackBuf) return false;
    constexpr uint64_t bytes = 1280ULL * 720ULL * 3ULL / 2ULL;
    D3D12_HEAP_PROPERTIES readback{}; readback.Type = D3D12_HEAP_TYPE_READBACK;
    const auto rbDesc = makeBufferDesc(bytes);
    for (auto& buf : nv12ReadbackBuf) {
        if (!buf && FAILED(dev->CreateCommittedResource(&readback, D3D12_HEAP_FLAG_NONE, &rbDesc, D3D12_RESOURCE_STATE_COPY_DEST, nullptr, IID_PPV_ARGS(&buf)))) return false;
    }
    return true;
}

bool M1TaipeiSliceEffect::Impl::ensureCodecTextureResources(D3D12Context& d3d) {
    if (codecDecodedTex && codecRgbaUploadBuf[kTotalUploadSlots - 1u]) return true;
    auto* dev = static_cast<ID3D12Device*>(d3d.deviceRaw());
    if (!dev || !codecDecodedTex) return false;
    D3D12_HEAP_PROPERTIES upload{}; upload.Type = D3D12_HEAP_TYPE_UPLOAD;
    const auto upDesc = makeBufferDesc(codecUploadBytes);
    for (auto& buf : codecRgbaUploadBuf) {
        if (!buf && FAILED(dev->CreateCommittedResource(&upload, D3D12_HEAP_FLAG_NONE, &upDesc,
            D3D12_RESOURCE_STATE_GENERIC_READ, nullptr, IID_PPV_ARGS(&buf)))) return false;
    }
    return true;
}

void M1TaipeiSliceEffect::Impl::ensureLiveAccelerators(
    const D3D12Context& d3d,
    bool needCuda,
    bool needTensor,
    bool needCodec) {
    if (d3d.isWarp()) return;
    if ((needCuda || needTensor) && !accelCoreInited) {
        liveAccel.initializeCore(d3d.adapterLuidLow(), d3d.adapterLuidHigh(), false, true, true);
        accelCoreInited = true;
    }
    if (needCodec && !accelCodecInited) {
        liveAccel.startCodec(d3d.adapterLuidLow(), d3d.adapterLuidHigh(), false);
        accelCodecInited = true;
    }
}

bool M1TaipeiSliceEffect::Impl::buildRequestedCanvas(
    D3D12Context& d3d,
    const QualityPresetSpec& spec,
    QualityPresetSpec& activeSpec,
    bool allowFallback) {
    const CanvasRequest request = canvasRequest(spec);
    const uint64_t cap = request.preset == QualityPresetId::Lite && allowFallback ? 0ULL : spec.softVramLimitBytes;
    uint64_t minimumBudgetBytes = 0;
    if (buildCanvasBundle(d3d, request.width, request.height, cap, request.preset, &minimumBudgetBytes)) {
        rejectedCanvas.reset();
        activeSpec = spec;
        return true;
    }
    if (!allowFallback) return false;

    const CanvasRequest fallback{QualityPresetId::Lite, std::min(request.width, 960u), std::min(request.height, 540u)};
    if (!canvasMatches(fallback) &&
        (fallback == request || !buildCanvasBundle(d3d, fallback.width, fallback.height, 0ULL, fallback.preset))) {
        return false;
    }
    rejectedCanvas = RejectedCanvas{request, minimumBudgetBytes};
    activeSpec = QualityPresetSpec{QualityPresetId::Lite, "Lite", fallback.width, fallback.height,
                                  false, false, false, false, 2048, 1536ULL * 1024ULL * 1024ULL};
    return true;
}

bool M1TaipeiSliceEffect::Impl::buildCanvasBundle(
    D3D12Context& d3d,
    uint32_t reqW,
    uint32_t reqH,
    uint64_t softVramLimitBytes,
    QualityPresetId preset,
    uint64_t* minimumBudgetBytes) {
    auto* dev = static_cast<ID3D12Device*>(d3d.deviceRaw());
    if (!dev) return false;

    const D3D12_RESOURCE_DESC hdrDesc = makeTex2dDesc(
        reqW, reqH, DXGI_FORMAT_R16G16B16A16_FLOAT,
        D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET | D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS);
    const D3D12_RESOURCE_DESC depthDesc = makeTex2dDesc(
        reqW, reqH, DXGI_FORMAT_R32_FLOAT,
        D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET | D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS);

    const bool useDof = trilogy && preset != QualityPresetId::Lite && preset != QualityPresetId::Safe;
    const uint32_t bloomCount = bloomLevelsFor(preset);
    std::array<uint32_t, kNumBloomMips> mw{};
    std::array<uint32_t, kNumBloomMips> mh{};
    std::array<D3D12_RESOURCE_DESC, kNumBloomMips> mipDescs{};
    for (uint32_t m = 0; m < kNumBloomMips; ++m) {
        mw[m] = std::max<uint32_t>(1u, reqW >> (m + 1u));
        mh[m] = std::max<uint32_t>(1u, reqH >> (m + 1u));
        mipDescs[m] = makeTex2dDesc(mw[m], mh[m], DXGI_FORMAT_R16G16B16A16_FLOAT, D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET);
    }

    const D3D12_RESOURCE_DESC cleanDesc = makeTex2dDesc(
        reqW, reqH, DXGI_FORMAT_R10G10B10A2_UNORM, D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET);

    // Keep the comparison canvas in the bundle: its shader-visible descriptors can be
    // referenced by frames already in flight, so replacing the placeholder on demand
    // would require a GPU drain. Cost: one R10G10B10A2 canvas (roughly 4 bytes per
    // pixel, plus allocation alignment), including on Lite and Safe presets.
    uint64_t newBundleBytes =
        singleResourceAllocBytes(dev, hdrDesc) +
        singleResourceAllocBytes(dev, depthDesc) +
        2ULL * singleResourceAllocBytes(dev, cleanDesc);
    if (useDof) newBundleBytes += singleResourceAllocBytes(dev, depthDesc);
    for (uint32_t m = 0; m < bloomCount; ++m) {
        newBundleBytes += singleResourceAllocBytes(dev, mipDescs[m]);
    }

    if (softVramLimitBytes > 0) {
        const uint64_t curVram = d3d.queryEstimatedAppVramBytes();
        const uint64_t baseVram = (curVram > currentCanvasBundleBytes) ? (curVram - currentCanvasBundleBytes) : 0ULL;
        const bool fitsBudget =
            (newBundleBytes <= softVramLimitBytes) &&
            (baseVram <= (softVramLimitBytes - newBundleBytes));
        if (!fitsBudget) {
            if (minimumBudgetBytes) {
                *minimumBudgetBytes = newBundleBytes +
                    std::min(baseVram, std::numeric_limits<uint64_t>::max() - newBundleBytes);
            }
            BOO_LOG_WARN("Render", "Canvas bundle (" + std::to_string(reqW) + "x" + std::to_string(reqH) +
                                   ") exceeds soft VRAM cap; shedding resolution.");
            return false;
        }
    }

    D3D12_HEAP_PROPERTIES defaultHeap{};
    defaultHeap.Type = D3D12_HEAP_TYPE_DEFAULT;

    ComPtr<ID3D12Resource> newHdr;
    ComPtr<ID3D12Resource> newDepth;
    ComPtr<ID3D12Resource> newDofDepth;
    std::array<ComPtr<ID3D12Resource>, kNumBloomMips> newMips;
    ComPtr<ID3D12Resource> newClean;
    ComPtr<ID3D12Resource> newAbCompare;

    if (FAILED(dev->CreateCommittedResource(
            &defaultHeap, D3D12_HEAP_FLAG_NONE, &hdrDesc,
            D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE, nullptr, IID_PPV_ARGS(&newHdr))) ||
        FAILED(dev->CreateCommittedResource(
            &defaultHeap, D3D12_HEAP_FLAG_NONE, &depthDesc,
            D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE, nullptr, IID_PPV_ARGS(&newDepth)))) {
        return false;
    }
    if (useDof && FAILED(dev->CreateCommittedResource(
            &defaultHeap, D3D12_HEAP_FLAG_NONE, &depthDesc,
            D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE, nullptr, IID_PPV_ARGS(&newDofDepth)))) return false;
    for (uint32_t m = 0; m < bloomCount; ++m) {
        if (FAILED(dev->CreateCommittedResource(
                &defaultHeap, D3D12_HEAP_FLAG_NONE, &mipDescs[m],
                D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE, nullptr, IID_PPV_ARGS(&newMips[m])))) {
            return false;
        }
    }
    if (FAILED(dev->CreateCommittedResource(
            &defaultHeap, D3D12_HEAP_FLAG_NONE, &cleanDesc,
            kCanvasReadState, nullptr, IID_PPV_ARGS(&newClean))) ||
        FAILED(dev->CreateCommittedResource(
            &defaultHeap, D3D12_HEAP_FLAG_NONE, &cleanDesc,
            kCanvasReadState, nullptr, IID_PPV_ARGS(&newAbCompare)))) {
        return false;
    }

    sceneHdr = std::move(newHdr);
    sceneDepth = std::move(newDepth);
    sceneDofDepth = std::move(newDofDepth);
    bloomMips = std::move(newMips);
    canvasClean = std::move(newClean);
    canvasAbCompare = std::move(newAbCompare);
    canvasW = reqW;
    canvasH = reqH;
    canvasBloomCount = bloomCount;
    canvasPreset = preset;
    bloomW = mw;
    bloomH = mh;
    currentCanvasBundleBytes = newBundleBytes;

    // RTVs: [0]=sceneHdr, [1]=sceneDepth, [2..4]=bloomMips[0..2], [5]=canvasClean, [6]=canvasAbCompare,
    //       [7]=hudCache (preserved), [8..10]=bloomMips[3..5]
    dev->CreateRenderTargetView(sceneHdr.Get(), nullptr, rtvAt(0u));
    dev->CreateRenderTargetView(sceneDepth.Get(), nullptr, rtvAt(1u));
    D3D12_RENDER_TARGET_VIEW_DESC nullBloomRtv{};
    nullBloomRtv.Format = DXGI_FORMAT_R16G16B16A16_FLOAT;
    nullBloomRtv.ViewDimension = D3D12_RTV_DIMENSION_TEXTURE2D;
    for (uint32_t m = 0; m < kNumBloomMips; ++m) {
        dev->CreateRenderTargetView(bloomMips[m].Get(), bloomMips[m] ? nullptr : &nullBloomRtv, rtvAt(bloomRtvIndex(m)));
    }
    dev->CreateRenderTargetView(canvasClean.Get(), nullptr, rtvAt(5u));
    dev->CreateRenderTargetView(canvasAbCompare.Get(), nullptr, rtvAt(6u));

    // Dynamic SRV/UAVs: [0]=UAV sceneHdr, [1]=UAV sceneDepth, [2]=SRV sceneDepth, [3]=SRV sceneHdr,
    //                   [4..6]=legacy SRV bloomMips[0..2] aliases (slot 7 = tensorFieldTex preserved),
    //                   [8]=SRV canvasClean, [9]=SRV canvasAbCompare,
    //                   [19..24]=composite table, [25..31]=bloom table
    D3D12_UNORDERED_ACCESS_VIEW_DESC uavHdr{};
    uavHdr.Format = DXGI_FORMAT_R16G16B16A16_FLOAT;
    uavHdr.ViewDimension = D3D12_UAV_DIMENSION_TEXTURE2D;
    dev->CreateUnorderedAccessView(sceneHdr.Get(), nullptr, &uavHdr, srvCpuAt(0u));

    D3D12_UNORDERED_ACCESS_VIEW_DESC uavDepth{};
    uavDepth.Format = DXGI_FORMAT_R32_FLOAT;
    uavDepth.ViewDimension = D3D12_UAV_DIMENSION_TEXTURE2D;
    dev->CreateUnorderedAccessView(sceneDepth.Get(), nullptr, &uavDepth, srvCpuAt(1u));

    D3D12_SHADER_RESOURCE_VIEW_DESC srvDepth{};
    srvDepth.Shader4ComponentMapping = D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;
    srvDepth.Format = DXGI_FORMAT_R32_FLOAT;
    srvDepth.ViewDimension = D3D12_SRV_DIMENSION_TEXTURE2D;
    srvDepth.Texture2D.MipLevels = 1;
    dev->CreateShaderResourceView(sceneDepth.Get(), &srvDepth, srvCpuAt(2u));
    // Dedicated contiguous composite table: physical distance, HDR, bloom0, optical distance, haloA, haloB.
    dev->CreateShaderResourceView(sceneDepth.Get(), &srvDepth, srvCpuAt(19u));
    dev->CreateShaderResourceView(sceneDofDepth ? sceneDofDepth.Get() : sceneDepth.Get(), &srvDepth, srvCpuAt(22u));

    D3D12_SHADER_RESOURCE_VIEW_DESC srvHdr = srvDepth;
    srvHdr.Format = DXGI_FORMAT_R16G16B16A16_FLOAT;
    dev->CreateShaderResourceView(sceneHdr.Get(), &srvHdr, srvCpuAt(3u));
    dev->CreateShaderResourceView(sceneHdr.Get(), &srvHdr, srvCpuAt(20u));
    dev->CreateShaderResourceView(sceneHdr.Get(), &srvHdr, srvCpuAt(25u));
    // Legacy aliases [4..6] capped at 3 so slot 7 (tensorFieldTex SRV) is never overwritten.
    for (uint32_t m = 0; m < 3u; ++m) {
        dev->CreateShaderResourceView(bloomMips[m].Get(), &srvHdr, srvCpuAt(4u + m));
    }
    // Dedicated bloom table [26..31] = bloomMips[0..5] (unallocated mips receive typed null views).
    for (uint32_t m = 0; m < kNumBloomMips; ++m) {
        dev->CreateShaderResourceView(bloomMips[m].Get(), &srvHdr, srvCpuAt(26u + m));
    }

    const uint32_t haloAIdx = std::min<uint32_t>(2u, bloomCount - 1u);
    const uint32_t haloBIdx = std::min<uint32_t>(3u, bloomCount - 1u);
    dev->CreateShaderResourceView(bloomMips[0].Get(), &srvHdr, srvCpuAt(21u));
    dev->CreateShaderResourceView(bloomMips[haloAIdx].Get(), &srvHdr, srvCpuAt(23u));
    dev->CreateShaderResourceView(bloomMips[haloBIdx].Get(), &srvHdr, srvCpuAt(24u));

    D3D12_SHADER_RESOURCE_VIEW_DESC srvClean = srvHdr;
    srvClean.Format = DXGI_FORMAT_R10G10B10A2_UNORM;
    dev->CreateShaderResourceView(canvasClean.Get(), &srvClean, srvCpuAt(8u));
    dev->CreateShaderResourceView(canvasAbCompare.Get(), &srvClean, srvCpuAt(9u));
    dev->CreateShaderResourceView(canvasClean.Get(), &srvClean, srvCpuAt(14u));
    dev->CreateShaderResourceView(canvasAbCompare.Get(), &srvClean, srvCpuAt(15u));

    ++canvasGeneration;
    return true;
}

bool M1TaipeiSliceEffect::Impl::buildDxrResourcesAndWarmUp(D3D12Context& d3d, uint64_t softVramLimitBytes) {
    dxrPipelineReady = false;
    dxrVerified = false;
    dxrHardwareCapable = false;

    if (d3d.isWarp()) {
        return false;
    }

    auto* dev = static_cast<ID3D12Device*>(d3d.deviceRaw());
    if (!dev) return false;

    D3D12_FEATURE_DATA_D3D12_OPTIONS5 opt5{};
    if (FAILED(dev->CheckFeatureSupport(D3D12_FEATURE_D3D12_OPTIONS5, &opt5, sizeof(opt5))) ||
        opt5.RaytracingTier < D3D12_RAYTRACING_TIER_1_1) {
        return false;
    }
    dxrHardwareCapable = true;
    dxrTier12 = (static_cast<uint32_t>(opt5.RaytracingTier) >= 12u);

    ComPtr<ID3D12Device5> dev5;
    if (FAILED(dev->QueryInterface(IID_PPV_ARGS(&dev5))) || !dev5) {
        return false;
    }

    // DXR compute root signature:
    // [0]=28 root constants (b0), [1..3]=Root SRVs (t0..t2), [4]=Verify UAV (u0),
    // [5]=1-SRV table (t3 = tensorFieldTex), [6]=2-UAV table (u1..u2 = sceneHdr, sceneDepth)
    D3D12_DESCRIPTOR_RANGE srvRange{};
    srvRange.RangeType = D3D12_DESCRIPTOR_RANGE_TYPE_SRV;
    srvRange.NumDescriptors = 1;
    srvRange.BaseShaderRegister = 3; // register(t3)

    D3D12_DESCRIPTOR_RANGE uavRange{};
    uavRange.RangeType = D3D12_DESCRIPTOR_RANGE_TYPE_UAV;
    uavRange.NumDescriptors = 2;
    uavRange.BaseShaderRegister = 1; // register(u1..u2)

    D3D12_ROOT_PARAMETER dxrParams[7]{};
    dxrParams[0].ParameterType = D3D12_ROOT_PARAMETER_TYPE_32BIT_CONSTANTS;
    dxrParams[0].Constants.ShaderRegister = 0;
    dxrParams[0].Constants.Num32BitValues = sizeof(GpuM1SceneConstants) / 4;
    dxrParams[0].ShaderVisibility = D3D12_SHADER_VISIBILITY_ALL;

    for (uint32_t reg = 0; reg < 3u; ++reg) {
        dxrParams[1u + reg].ParameterType = D3D12_ROOT_PARAMETER_TYPE_SRV;
        dxrParams[1u + reg].Descriptor.ShaderRegister = reg;
        dxrParams[1u + reg].ShaderVisibility = D3D12_SHADER_VISIBILITY_ALL;
    }

    dxrParams[4].ParameterType = D3D12_ROOT_PARAMETER_TYPE_UAV;
    dxrParams[4].Descriptor.ShaderRegister = 0;
    dxrParams[4].ShaderVisibility = D3D12_SHADER_VISIBILITY_ALL;

    dxrParams[5].ParameterType = D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;
    dxrParams[5].DescriptorTable.NumDescriptorRanges = 1;
    dxrParams[5].DescriptorTable.pDescriptorRanges = &srvRange;
    dxrParams[5].ShaderVisibility = D3D12_SHADER_VISIBILITY_ALL;

    dxrParams[6].ParameterType = D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;
    dxrParams[6].DescriptorTable.NumDescriptorRanges = 1;
    dxrParams[6].DescriptorTable.pDescriptorRanges = &uavRange;
    dxrParams[6].ShaderVisibility = D3D12_SHADER_VISIBILITY_ALL;

    D3D12_ROOT_SIGNATURE_DESC rsDesc{};
    rsDesc.NumParameters = 7;
    rsDesc.pParameters = dxrParams;
    ComPtr<ID3DBlob> sigBlob, errBlob;
    if (FAILED(D3D12SerializeRootSignature(&rsDesc, D3D_ROOT_SIGNATURE_VERSION_1, &sigBlob, &errBlob)) || !sigBlob) {
        return false;
    }
    const bool deferRs = hasActiveExplicitPsdb(dev);
    if (!deferRs &&
        FAILED(createRootSignatureForPsdb(dev, 0, sigBlob->GetBufferPointer(), sigBlob->GetBufferSize(), IID_PPV_ARGS(&dxrRootSig)))) {
        return false;
    }

    D3D12_COMPUTE_PIPELINE_STATE_DESC cpso{};
    cpso.pRootSignature = dxrRootSig.Get();
    cpso.CS = {csDxrSceneBytes.data(), csDxrSceneBytes.size()};
    HRESULT dxrPsoHr = compileWhilePainting("m1_dxr_scene.cso", csDxrSceneBytes.size(), [&] {
        return createComputePipelineStateWithSerializedRootSig(
            dev, &cpso, sigBlob->GetBufferPointer(), sigBlob->GetBufferSize(), IID_PPV_ARGS(&psoDxrScene));
    });
    if (!dxrRootSig &&
        FAILED(createRootSignatureForPsdb(dev, 0, sigBlob->GetBufferPointer(), sigBlob->GetBufferSize(), IID_PPV_ARGS(&dxrRootSig)))) {
        return false;
    }
    if ((FAILED(dxrPsoHr) || !psoDxrScene) && deferRs && dxrRootSig) {
        cpso.pRootSignature = dxrRootSig.Get();
        dxrPsoHr = compileWhilePainting("m1_dxr_scene.cso", csDxrSceneBytes.size(), [&] {
            return dev->CreateComputePipelineState(&cpso, IID_PPV_ARGS(&psoDxrScene));
        });
    }
    if (FAILED(dxrPsoHr) || !psoDxrScene) {
        return false;
    }
    startupStep("M1 DXR compute pipeline");
    startupStage(StartupWork::Scene);

    std::vector<GpuM1Vertex> allVerts;
    std::vector<uint32_t> allIndices;
    buildProceduralM1Meshes(allVerts, allIndices, meshSlices);
    const uint32_t totalVertexCount = static_cast<uint32_t>(allVerts.size());

    std::array<D3D12_RAYTRACING_GEOMETRY_DESC, kNumBlasMeshes> geomDescs{};
    std::array<D3D12_BUILD_RAYTRACING_ACCELERATION_STRUCTURE_INPUTS, kNumBlasMeshes> blasInputs{};
    std::array<D3D12_RAYTRACING_ACCELERATION_STRUCTURE_PREBUILD_INFO, kNumBlasMeshes> blasPre{};
    uint64_t maxBlasScratchBytes = 256ULL;

    for (uint32_t m = 0; m < kNumBlasMeshes; ++m) {
        geomDescs[m].Type = D3D12_RAYTRACING_GEOMETRY_TYPE_TRIANGLES;
        geomDescs[m].Flags = D3D12_RAYTRACING_GEOMETRY_FLAG_OPAQUE;
        geomDescs[m].Triangles.VertexBuffer.StrideInBytes = sizeof(GpuM1Vertex);
        geomDescs[m].Triangles.VertexCount = totalVertexCount;
        geomDescs[m].Triangles.VertexFormat = DXGI_FORMAT_R32G32B32_FLOAT;
        geomDescs[m].Triangles.IndexCount = meshSlices[m].indexCount;
        geomDescs[m].Triangles.IndexFormat = DXGI_FORMAT_R32_UINT;

        blasInputs[m].Type = D3D12_RAYTRACING_ACCELERATION_STRUCTURE_TYPE_BOTTOM_LEVEL;
        blasInputs[m].Flags = D3D12_RAYTRACING_ACCELERATION_STRUCTURE_BUILD_FLAG_PREFER_FAST_TRACE;
        blasInputs[m].NumDescs = 1;
        blasInputs[m].DescsLayout = D3D12_ELEMENTS_LAYOUT_ARRAY;
        blasInputs[m].pGeometryDescs = &geomDescs[m];

        dev5->GetRaytracingAccelerationStructurePrebuildInfo(&blasInputs[m], &blasPre[m]);
        maxBlasScratchBytes = std::max<uint64_t>(maxBlasScratchBytes, blasPre[m].ScratchDataSizeInBytes);
    }

    D3D12_BUILD_RAYTRACING_ACCELERATION_STRUCTURE_INPUTS tlasIn{};
    tlasIn.Type = D3D12_RAYTRACING_ACCELERATION_STRUCTURE_TYPE_TOP_LEVEL;
    tlasIn.Flags = D3D12_RAYTRACING_ACCELERATION_STRUCTURE_BUILD_FLAG_PREFER_FAST_BUILD;
    tlasIn.NumDescs = kNumTlasInstances;
    tlasIn.DescsLayout = D3D12_ELEMENTS_LAYOUT_ARRAY;

    D3D12_RAYTRACING_ACCELERATION_STRUCTURE_PREBUILD_INFO tlasPre{};
    dev5->GetRaytracingAccelerationStructurePrebuildInfo(&tlasIn, &tlasPre);

    const auto vbDesc = makeBufferDesc(allVerts.size() * sizeof(GpuM1Vertex));
    const auto ibDesc = makeBufferDesc(allIndices.size() * sizeof(uint32_t));
    const auto blasScratchDesc = makeBufferDesc(maxBlasScratchBytes, D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS);
    std::array<D3D12_RESOURCE_DESC, kNumBlasMeshes> blasResDescs{};
    for (uint32_t m = 0; m < kNumBlasMeshes; ++m) {
        blasResDescs[m] = makeBufferDesc(blasPre[m].ResultDataMaxSizeInBytes, D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS);
    }
    const auto instUpDesc = makeBufferDesc(sizeof(D3D12_RAYTRACING_INSTANCE_DESC) * kNumTlasInstances * kTotalUploadSlots);
    const auto tlasScratchDesc = makeBufferDesc(tlasPre.ScratchDataSizeInBytes, D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS);
    const auto tlasResDesc = makeBufferDesc(tlasPre.ResultDataMaxSizeInBytes, D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS);
    const auto zeroDesc = makeBufferDesc(256);
    const auto verUavDesc = makeBufferDesc(256, D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS);
    const auto verRbDesc = makeBufferDesc(256);

    dxrStaticBytes =
        singleResourceAllocBytes(dev, vbDesc) +
        singleResourceAllocBytes(dev, ibDesc) +
        singleResourceAllocBytes(dev, blasScratchDesc) +
        singleResourceAllocBytes(dev, instUpDesc) +
        singleResourceAllocBytes(dev, tlasScratchDesc) +
        singleResourceAllocBytes(dev, tlasResDesc) +
        singleResourceAllocBytes(dev, zeroDesc) +
        3ULL * singleResourceAllocBytes(dev, verUavDesc) +
        3ULL * singleResourceAllocBytes(dev, verRbDesc);
    for (uint32_t m = 0; m < kNumBlasMeshes; ++m) {
        dxrStaticBytes += singleResourceAllocBytes(dev, blasResDescs[m]);
    }

    if (softVramLimitBytes > 0) {
        const uint64_t curVram = d3d.queryEstimatedAppVramBytes();
        if (dxrStaticBytes > softVramLimitBytes || curVram > (softVramLimitBytes - dxrStaticBytes)) {
            BOO_LOG_WARN("Render", "DXR acceleration buffers exceed soft VRAM limit; substituting raster.");
            return false;
        }
    }

    auto allocBuf = [&](const D3D12_RESOURCE_DESC& rd, D3D12_HEAP_TYPE ht, D3D12_RESOURCE_STATES st, ComPtr<ID3D12Resource>& out) {
        D3D12_HEAP_PROPERTIES hp{};
        hp.Type = ht;
        return SUCCEEDED(dev->CreateCommittedResource(&hp, D3D12_HEAP_FLAG_NONE, &rd, st, nullptr, IID_PPV_ARGS(&out))) && out;
    };

    if (!allocBuf(vbDesc, D3D12_HEAP_TYPE_UPLOAD, D3D12_RESOURCE_STATE_GENERIC_READ, blasVbUpload) ||
        !allocBuf(ibDesc, D3D12_HEAP_TYPE_UPLOAD, D3D12_RESOURCE_STATE_GENERIC_READ, blasIbUpload) ||
        !allocBuf(blasScratchDesc, D3D12_HEAP_TYPE_DEFAULT, D3D12_RESOURCE_STATE_UNORDERED_ACCESS, blasScratch) ||
        !allocBuf(instUpDesc, D3D12_HEAP_TYPE_UPLOAD, D3D12_RESOURCE_STATE_GENERIC_READ, tlasInstanceUpload) ||
        !allocBuf(tlasScratchDesc, D3D12_HEAP_TYPE_DEFAULT, D3D12_RESOURCE_STATE_UNORDERED_ACCESS, tlasScratch) ||
        !allocBuf(tlasResDesc, D3D12_HEAP_TYPE_DEFAULT, D3D12_RESOURCE_STATE_RAYTRACING_ACCELERATION_STRUCTURE, tlasResult) ||
        !allocBuf(zeroDesc, D3D12_HEAP_TYPE_UPLOAD, D3D12_RESOURCE_STATE_GENERIC_READ, zeroUploadBuf)) {
        return false;
    }

    for (uint32_t m = 0; m < kNumBlasMeshes; ++m) {
        if (!allocBuf(blasResDescs[m], D3D12_HEAP_TYPE_DEFAULT, D3D12_RESOURCE_STATE_RAYTRACING_ACCELERATION_STRUCTURE, blasResults[m])) {
            return false;
        }
    }

    for (uint32_t s = 0; s < kFrameSlots; ++s) {
        if (!allocBuf(verUavDesc, D3D12_HEAP_TYPE_DEFAULT, D3D12_RESOURCE_STATE_COPY_DEST, dxrVerifyUav[s]) ||
            !allocBuf(verRbDesc, D3D12_HEAP_TYPE_READBACK, D3D12_RESOURCE_STATE_COPY_DEST, dxrVerifyReadback[s])) {
            return false;
        }
    }

    void* ptr = nullptr;
    const size_t vbBytes = allVerts.size() * sizeof(GpuM1Vertex);
    if (!BOO_MAPPED_WRITE_OK(blasVbUpload.Get(), "M1 BLAS vertices", 0, vbBytes) ||
        FAILED(blasVbUpload->Map(0, nullptr, &ptr)) || !ptr) return false;
    std::memcpy(ptr, allVerts.data(), vbBytes);
    blasVbUpload->Unmap(0, nullptr);

    ptr = nullptr;
    const size_t ibBytes = allIndices.size() * sizeof(uint32_t);
    if (!BOO_MAPPED_WRITE_OK(blasIbUpload.Get(), "M1 BLAS indices", 0, ibBytes) ||
        FAILED(blasIbUpload->Map(0, nullptr, &ptr)) || !ptr) return false;
    std::memcpy(ptr, allIndices.data(), ibBytes);
    blasIbUpload->Unmap(0, nullptr);

    ptr = nullptr;
    if (!BOO_MAPPED_WRITE_OK(zeroUploadBuf.Get(), "M1 zero upload", 0, 256) ||
        FAILED(zeroUploadBuf->Map(0, nullptr, &ptr)) || !ptr) return false;
    std::memset(ptr, 0, 256);
    zeroUploadBuf->Unmap(0, nullptr);

    std::array<D3D12_GPU_VIRTUAL_ADDRESS, kNumBlasMeshes> blasVas{};
    for (uint32_t m = 0; m < kNumBlasMeshes; ++m) {
        geomDescs[m].Triangles.VertexBuffer.StartAddress = blasVbUpload->GetGPUVirtualAddress();
        geomDescs[m].Triangles.IndexBuffer =
            blasIbUpload->GetGPUVirtualAddress() + static_cast<uint64_t>(meshSlices[m].baseIndex) * sizeof(uint32_t);
        blasVas[m] = blasResults[m]->GetGPUVirtualAddress();
    }

    uint8_t* instMapped = nullptr;
    if (!BOO_MAPPED_WRITE_OK(tlasInstanceUpload.Get(), "M1 TLAS instances", 0,
                             kNumTlasInstances * sizeof(D3D12_RAYTRACING_INSTANCE_DESC)) ||
        FAILED(tlasInstanceUpload->Map(0, nullptr, reinterpret_cast<void**>(&instMapped))) || !instMapped) {
        return false;
    }
    populateTaipei96Instances(
        reinterpret_cast<D3D12_RAYTRACING_INSTANCE_DESC*>(instMapped),
        blasVas,
        48.0f,
        1.0f);
    tlasInstanceUpload->Unmap(0, nullptr);

    bool recordedOk = false;
    const bool submitted = d3d.executeSingleCommandListAndWait([&](void* rawCmd) {
        auto* baseCmd = static_cast<ID3D12GraphicsCommandList*>(rawCmd);
        ComPtr<ID3D12GraphicsCommandList4> cmd4;
        if (FAILED(baseCmd->QueryInterface(IID_PPV_ARGS(&cmd4))) || !cmd4) return;

        for (uint32_t m = 0; m < kNumBlasMeshes; ++m) {
            D3D12_BUILD_RAYTRACING_ACCELERATION_STRUCTURE_DESC buildBlas{};
            buildBlas.Inputs = blasInputs[m];
            buildBlas.ScratchAccelerationStructureData = blasScratch->GetGPUVirtualAddress();
            buildBlas.DestAccelerationStructureData = blasResults[m]->GetGPUVirtualAddress();
            cmd4->BuildRaytracingAccelerationStructure(&buildBlas, 0, nullptr);

            D3D12_RESOURCE_BARRIER blasBarriers[2]{};
            blasBarriers[0].Type = D3D12_RESOURCE_BARRIER_TYPE_UAV;
            blasBarriers[0].UAV.pResource = blasResults[m].Get();
            blasBarriers[1].Type = D3D12_RESOURCE_BARRIER_TYPE_UAV;
            blasBarriers[1].UAV.pResource = blasScratch.Get();
            cmd4->ResourceBarrier(2, blasBarriers);
        }

        D3D12_BUILD_RAYTRACING_ACCELERATION_STRUCTURE_DESC buildTlas{};
        buildTlas.Inputs = tlasIn;
        buildTlas.Inputs.InstanceDescs = tlasInstanceUpload->GetGPUVirtualAddress();
        buildTlas.ScratchAccelerationStructureData = tlasScratch->GetGPUVirtualAddress();
        buildTlas.DestAccelerationStructureData = tlasResult->GetGPUVirtualAddress();
        cmd4->BuildRaytracingAccelerationStructure(&buildTlas, 0, nullptr);

        D3D12_RESOURCE_BARRIER uavB{};
        uavB.Type = D3D12_RESOURCE_BARRIER_TYPE_UAV;
        uavB.UAV.pResource = tlasResult.Get();
        cmd4->ResourceBarrier(1, &uavB);

        cmd4->CopyBufferRegion(dxrVerifyUav[0].Get(), 0, zeroUploadBuf.Get(), 0, 8);
        transitionResource(cmd4.Get(), dxrVerifyUav[0].Get(), D3D12_RESOURCE_STATE_COPY_DEST, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
        transitionResource(cmd4.Get(), sceneHdr.Get(), D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
        transitionResource(cmd4.Get(), sceneDepth.Get(), D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);

        const M1CameraState warmCam = evaluateM1Camera(48LL * 48000LL, 48000, 0.5f, false);
        GpuM1SceneConstants sc{};
        std::memcpy(sc.camEye, warmCam.eye, sizeof(sc.camEye));
        sc.fovY = warmCam.fovYRadians;
        sc.aspect = 16.0f / 9.0f;
        buildCameraBasis(warmCam, sc.camForward, sc.camRight, sc.camUp);
        sc.filmTime = 48.0f;
        sc.revealOpen01 = warmCam.revealOpen01;
        sc.canvasWidth = canvasW;
        sc.canvasHeight = canvasH;
        sc.expectSeq = 1u;
        sc.emissivePulse = warmCam.emissivePulse;
        sc.shotIndex = (warmCam.shotIndex & 0xFFu) | (meshSlices[4].baseIndex << 8u);
        for (uint32_t m = 0; m < 4u; ++m) {
            sc.meshBaseIndices[m] = meshSlices[m].baseIndex;
        }

        ID3D12DescriptorHeap* heaps[] = {srvUavHeap.Get()};
        cmd4->SetDescriptorHeaps(1, heaps);
        cmd4->SetComputeRootSignature(dxrRootSig.Get());
        cmd4->SetComputeRoot32BitConstants(0, sizeof(GpuM1SceneConstants) / 4, &sc, 0);
        cmd4->SetComputeRootShaderResourceView(1, tlasResult->GetGPUVirtualAddress());
        cmd4->SetComputeRootShaderResourceView(2, blasVbUpload->GetGPUVirtualAddress());
        cmd4->SetComputeRootShaderResourceView(3, blasIbUpload->GetGPUVirtualAddress());
        cmd4->SetComputeRootUnorderedAccessView(4, dxrVerifyUav[0]->GetGPUVirtualAddress());
        cmd4->SetComputeRootDescriptorTable(5, srvGpuAt(7u)); // t3 = tensorFieldTex
        cmd4->SetComputeRootDescriptorTable(6, srvGpuAt(0u)); // u1..u2 = sceneHdr, sceneDepth
        cmd4->SetPipelineState(psoDxrScene.Get());
        cmd4->Dispatch((canvasW + 7u) / 8u, (canvasH + 7u) / 8u, 1u);

        transitionResource(cmd4.Get(), sceneHdr.Get(), D3D12_RESOURCE_STATE_UNORDERED_ACCESS, D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE);
        transitionResource(cmd4.Get(), sceneDepth.Get(), D3D12_RESOURCE_STATE_UNORDERED_ACCESS, D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE);
        transitionResource(cmd4.Get(), dxrVerifyUav[0].Get(), D3D12_RESOURCE_STATE_UNORDERED_ACCESS, D3D12_RESOURCE_STATE_COPY_SOURCE);
        cmd4->CopyBufferRegion(dxrVerifyReadback[0].Get(), 0, dxrVerifyUav[0].Get(), 0, 8);
        transitionResource(cmd4.Get(), dxrVerifyUav[0].Get(), D3D12_RESOURCE_STATE_COPY_SOURCE, D3D12_RESOURCE_STATE_COPY_DEST);
        recordedOk = true;
    });

    if (!submitted || !recordedOk) {
        return false;
    }

    uint32_t readWords[2]{0, 0};
    D3D12_RANGE rr{0, 8};
    void* rbPtr = nullptr;
    if (SUCCEEDED(dxrVerifyReadback[0]->Map(0, &rr, &rbPtr)) && rbPtr) {
        std::memcpy(readWords, rbPtr, sizeof(readWords));
        D3D12_RANGE wr{0, 0};
        dxrVerifyReadback[0]->Unmap(0, &wr);
    }

    if (readWords[0] != 1u || readWords[1] == 0u) {
        BOO_LOG_WARN("Render", "DXR warm-up dispatch did not produce verified ray hits; substituting raster.");
        return false;
    }

    dxrPipelineReady = true;
    dxrVerified = true;
    lastVerifiedHits = readWords[1];
    nextDxrSeq = 2u;
    BOO_LOG_INFO("Render", "DXR 1.1 112-instance Taipei 101 + Glass Orchid warm-up verified (" +
                           std::to_string(lastVerifiedHits) + " sampled ray hits).");
    startupCheckpoint();
    return true;
}

void M1TaipeiSliceEffect::Impl::updateLiveRtStatus(bool disableRT, bool presetAllowsDxr) noexcept {
    if(trilogyMesh) { dxrVerified=trilogyMesh->hardwareVerified(); lastVerifiedHits=trilogyMesh->verifiedHits(); }
    HardwareResult r{};
    r.engine = EngineKind::RT;
    r.requestedBackend = dxrTier12 ? "D3D12_DXR_1_2_RayQuery" : "D3D12_DXR_1_1_RayQuery";
    r.capabilityDetected = dxrHardwareCapable;

    const bool activeDxr = dxrPipelineReady && !dxrQuarantined && !disableRT && presetAllowsDxr && dxrVerified;
    const float rtMs = std::max(0.05f, lastRtSceneMs);
    if (orbitalViewActive) {
        r.status = BackendStatus::Substituted;
        r.health = dxrPipelineReady && !disableRT && presetAllowsDxr ? HealthState::Ready : HealthState::ActiveSubstitute;
        r.activeBackend = "D3D12_Orbital_Sky";
        r.diagnosticCode = "ORBITAL_SKY_NO_DXR_WORK";
        r.humanReadableReason = "The orbital cutaway uses the sky shader. City ray queries resume on return.";
        livePillars[0] = LivePillarTelemetry{};
        livePillars[0].status = r.status;
    } else if (activeDxr) {
        r.status = BackendStatus::Accelerated;
        r.health = HealthState::ActiveAccelerated;
        r.activeBackend = dxrTier12 ? "D3D12_DXR_1_2_RayQuery" : "D3D12_DXR_1_1_RayQuery";
        r.successfullyExecutedTestWork = true;
        r.diagnosticCode = "DXR_LIVE_VERIFIED";
        char msg[224]{};
        std::snprintf(msg, sizeof(msg),
                      trilogy ? "Live M2 Blender triangle TLAS inline RayQuery verified (%u sampled hits)." : "Live 112-instance Taipei 101 + Glass Orchid TLAS + inline RayQuery verified (%u sampled hits).",
                      lastVerifiedHits);
        r.humanReadableReason = msg;

        const uint32_t approxRays = trilogyMesh ? trilogyMesh->queriedRays() : std::max<uint32_t>(canvasW * canvasH, lastVerifiedHits * 256u);
        livePillars[0].status = BackendStatus::Accelerated;
        livePillars[0].activeInScene = true;
        livePillars[0].hardwareVerified = true;
        livePillars[0].workloadItems = approxRays;
        livePillars[0].workloadSteps = trilogyMesh ? 3u : kNumTlasInstances;
        livePillars[0].executionMs = rtMs;
        livePillars[0].throughput = static_cast<float>(static_cast<double>(approxRays) / (static_cast<double>(rtMs) * 1000.0));
        livePillars[0].auxMetric = static_cast<float>(approxRays) * 1.0e-6f;
    } else {
        r.status = BackendStatus::Substituted;
        r.health = HealthState::ActiveSubstitute;
        r.activeBackend = "D3D12_Raster_Safe_M1";
        r.successfullyExecutedTestWork = false;
        if (disableRT) {
            r.diagnosticCode = "DISABLED_BY_FLAG";
            r.humanReadableReason = "DXR disabled via CLI/runtime toggle; rendering matching M1 SM 6.0 raster substitute.";
        } else if (!presetAllowsDxr) {
            r.diagnosticCode = "PRESET_RASTER_MODE";
            r.humanReadableReason = "Active preset uses M1 SM 6.0 raster substitute.";
        } else if (dxrDisabledUntilRestart) {
            r.diagnosticCode = "DXR_DISABLED_UNTIL_GRAPHICS_RESTART";
            r.humanReadableReason = "DXR disabled until graphics restart after device recovery; using raster.";
        } else if (dxrQuarantined) {
            r.diagnosticCode = "DXR_RUNTIME_QUARANTINED";
            r.humanReadableReason = "DXR verification missed expected ray count; quarantined to M1 raster until scene cut.";
        } else {
            r.diagnosticCode = "DXR_UNAVAILABLE_RASTER_ACTIVE";
            r.humanReadableReason = "Hardware DXR unavailable (or WARP active); rendering M1 SM 6.0 raster substitute.";
        }

        const uint32_t pixCount = std::max<uint32_t>(1u, canvasW * canvasH);
        livePillars[0].status = BackendStatus::Substituted;
        livePillars[0].activeInScene = true;
        livePillars[0].hardwareVerified = false;
        livePillars[0].workloadItems = pixCount;
        livePillars[0].workloadSteps = 1u;
        livePillars[0].executionMs = rtMs;
        livePillars[0].throughput = static_cast<float>(static_cast<double>(pixCount) / (static_cast<double>(rtMs) * 1000.0));
        livePillars[0].auxMetric = static_cast<float>(pixCount) * 1.0e-6f;
    }
    liveRtStatus = std::move(r);
}

void M1TaipeiSliceEffect::Impl::updateLiveAuxiliaryStatuses(
    bool isWarp,
    bool disableCUDA,
    bool presetAllowsCuda,
    bool disableTensor,
    bool presetAllowsTensor,
    bool disableCodec,
    bool codecViewActive) noexcept {
    // Pillar 1: CUDA 65,536..262,144-particle 16-substep 3D curl-vortex simulation vs 8,192 HLSL linear substitute
    {
        HardwareResult c{};
        c.engine = EngineKind::CUDA;
        c.requestedBackend = "CUDA_Driver_PTX_Particles";
        c.capabilityDetected = !isWarp && liveAccel.cudaHardwareAvailable();
        if (particleDrawIdle) {
            c.status = c.capabilityDetected ? BackendStatus::Substituted : BackendStatus::Unavailable;
            c.health = c.capabilityDetected ? HealthState::Ready : HealthState::Unavailable;
            c.activeBackend = "None";
            c.diagnosticCode = "PARTICLES_IDLE";
            c.humanReadableReason = "The current shot does not use the particle buffer.";
            livePillars[1] = {};
        } else if (!isWarp && !disableCUDA && presetAllowsCuda && livePillars[1].hardwareVerified) {
            c.status = BackendStatus::Accelerated;
            c.health = HealthState::ActiveAccelerated;
            c.activeBackend = liveAccel.cudaBackendName();
            c.successfullyExecutedTestWork = true;
            c.diagnosticCode = "CUDA_LIVE_PARTICLES_VERIFIED";
            char msg[160]{};
            std::snprintf(msg, sizeof(msg),
                          "Live %u-particle 16-substep CUDA PTX 3D curl-vortex simulation verified on screen.",
                          livePillars[1].workloadItems);
            c.humanReadableReason = msg;
        } else {
            c.status = BackendStatus::Substituted;
            c.health = HealthState::ActiveSubstitute;
            const uint32_t count = substituteParticleCount();
            c.activeBackend = count == 2048u ? "D3D12_HLSL_LinearParticles_2K" : "D3D12_HLSL_LinearParticles_8K";
            c.diagnosticCode = disableCUDA ? "DISABLED_BY_FLAG" : (!presetAllowsCuda ? "PRESET_SUBSTITUTE" : "CUDA_SUBSTITUTE_ACTIVE");
            c.humanReadableReason = "Rendering " + std::to_string(count) + "-particle 2-step linear HLSL compute substitute.";
            livePillars[1] = {};
            livePillars[1].status = BackendStatus::Substituted;
            livePillars[1].activeInScene = true;
            livePillars[1].workloadItems = count;
            livePillars[1].workloadSteps = LiveAcceleratorOrchestra::kSubSubsteps;
        }
        liveCudaStatus = std::move(c);
    }

    // Pillar 2: Tensor Core FP16->FP32 mma.sync 64-layer SIREN caustic field vs scalar HLSL field substitute
    {
        HardwareResult t{};
        t.engine = EngineKind::Tensor;
        t.requestedBackend = "PTX_MMA_Sync_m16n8k16_SIREN64";
        t.capabilityDetected = !isWarp && liveAccel.tensorHardwareAvailable();
        if (tensorFieldIdle) {
            t.status = BackendStatus::Substituted;
            t.health = t.capabilityDetected && !disableTensor && presetAllowsTensor ? HealthState::Ready
                                                                                  : HealthState::ActiveSubstitute;
            t.activeBackend = "Idle";
            t.diagnosticCode = "TENSOR_FIELD_NOT_SAMPLED";
            t.humanReadableReason = "The orbital cutaway samples no caustic field. It resumes with the city.";
            livePillars[2] = {};
            livePillars[2].status = t.status;
        } else if (!isWarp && !disableTensor && presetAllowsTensor && livePillars[2].hardwareVerified) {
            t.status = BackendStatus::Accelerated;
            t.health = HealthState::ActiveAccelerated;
            t.activeBackend = liveAccel.tensorBackendName();
            t.successfullyExecutedTestWork = true;
            t.diagnosticCode = "TENSOR_LIVE_MMA_VERIFIED";
            t.humanReadableReason = "Live 320x180 64-layer Tensor Core mma.sync.m16n8k16 neural caustic field verified on screen.";
        } else {
            t.status = BackendStatus::Substituted;
            t.health = HealthState::ActiveSubstitute;
            t.activeBackend = "D3D12_HLSL_ScalarField_Sub";
            t.successfullyExecutedTestWork = false;
            t.diagnosticCode = disableTensor ? "DISABLED_BY_FLAG" : (!presetAllowsTensor ? "PRESET_SUBSTITUTE" : "TENSOR_SUBSTITUTE_ACTIVE");
            t.humanReadableReason = "Rendering scalar HLSL baseline caustic field substitute.";
            livePillars[2] = {};
            livePillars[2].status = BackendStatus::Substituted;
            livePillars[2].activeInScene = true;
            livePillars[2].workloadItems = LiveAcceleratorOrchestra::kTensorWidth * LiveAcceleratorOrchestra::kTensorHeight;
            livePillars[2].workloadSteps = 1u;
        }
        liveTensorStatus = std::move(t);
    }

    // Pillar 3: Hardware Media Foundation H.264 Encode+Decode round-trip (`V` Signal Hijack or Codec A/B)
    {
        HardwareResult v{};
        v.engine = EngineKind::Codec;
        v.requestedBackend = "MF_Hardware_H264_RoundTrip_720p";
        v.capabilityDetected = !isWarp && liveAccel.codecReadyNoWait();
        if (!codecViewActive) {
            v.status = v.capabilityDetected ? BackendStatus::Substituted : BackendStatus::Unavailable;
            v.health = v.capabilityDetected ? HealthState::ActiveSubstitute : HealthState::Unavailable;
            v.activeBackend = "Direct_10Bit_CanvasClean_Bypass";
            v.successfullyExecutedTestWork = false;
            v.diagnosticCode = "CODEC_BYPASS_CLEAN_ACTIVE";
            v.humanReadableReason = "Codec round-trip on standby (press V or cycle A/B to CODEC to inspect live H.264 encode+decode).";
            livePillars[3] = {};
            livePillars[3].status = v.status;
        } else if (!isWarp && !disableCodec && livePillars[3].hardwareVerified && codecHwTexValid) {
            v.status = BackendStatus::Accelerated;
            v.health = HealthState::ActiveAccelerated;
            v.activeBackend = liveAccel.codecBackendName();
            v.successfullyExecutedTestWork = true;
            v.diagnosticCode = "CODEC_LIVE_ROUNDTRIP_VERIFIED";
            v.humanReadableReason = "Live 1280x720 Hardware H.264 MFT encode -> bitstream -> H.264 decode round-trip verified on screen.";
        } else {
            v.status = BackendStatus::Substituted;
            v.health = HealthState::ActiveSubstitute;
            v.activeBackend = "D3D12_HLSL_BlockQuant_Substitute";
            v.successfullyExecutedTestWork = false;
            v.diagnosticCode = disableCodec ? "DISABLED_BY_FLAG" : "CODEC_SHADER_QUANT_SUBSTITUTE";
            v.humanReadableReason = "Displaying shader 8x8 macroblock quantization substitute.";
            livePillars[3] = {};
            livePillars[3].status = BackendStatus::Substituted;
            livePillars[3].activeInScene = true;
        }
        liveCodecStatus = std::move(v);
    }
}

void M1TaipeiSliceEffect::Impl::retireVerifySlot(uint32_t slot) noexcept {
    if(trilogyMesh) { trilogyMesh->retire(slot); trilogyMesh->retire(kHeadlessSlot); return; }
    if (slot >= kFrameSlots) return;
    auto& pend = slotPending[slot];
    if (!pend.active) return;

    const bool matchingGen = (pend.generation == dxrGeneration);
    const uint32_t expSeq = pend.expectedSeq;
    pend.active = false;
    if (!matchingGen) return;

    uint32_t words[2]{0, 0};
    D3D12_RANGE rr{0, 8};
    void* mapped = nullptr;
    if (dxrVerifyReadback[slot] && SUCCEEDED(dxrVerifyReadback[slot]->Map(0, &rr, &mapped)) && mapped) {
        std::memcpy(words, mapped, sizeof(words));
        D3D12_RANGE wr{0, 0};
        dxrVerifyReadback[slot]->Unmap(0, &wr);
    }

    if (words[0] == expSeq && words[1] > 0u) {
        dxrVerified = true;
        lastVerifiedHits = words[1];
    } else {
        dxrVerified = false;
        dxrQuarantined = true;
        ++dxrGeneration;
        BOO_LOG_WARN("Render", "Live DXR verification slot missed expected ray hits; quarantining to M1 raster until next scene cut.");
    }
}

void M1TaipeiSliceEffect::Impl::readRtTimestampSlot(uint32_t slot) noexcept {
    if (slot >= kTotalUploadSlots || !rtTsSlotValid[slot] || !rtTsReadback || gpuTimestampFreq == 0) {
        return;
    }
    rtTsSlotValid[slot] = false;
    const size_t byteOff = static_cast<size_t>(slot) * 16u;
    D3D12_RANGE rr{byteOff, byteOff + 16u};
    const uint8_t* mapped = nullptr;
    if (SUCCEEDED(rtTsReadback->Map(0, &rr, reinterpret_cast<void**>(const_cast<uint8_t**>(&mapped)))) && mapped) {
        uint64_t ticks[2]{0, 0};
        std::memcpy(ticks, mapped + byteOff, 16u);
        D3D12_RANGE wr{0, 0};
        rtTsReadback->Unmap(0, &wr);
        if (ticks[1] > ticks[0]) {
            const double ms = static_cast<double>(ticks[1] - ticks[0]) * 1000.0 / static_cast<double>(gpuTimestampFreq);
            if (ms > 0.01 && ms < 250.0) {
                lastRtSceneMs = static_cast<float>(ms);
            }
        }
    }
}

HardwareResult M1TaipeiSliceEffect::probeAndInitialize() {
    impl_->dxrDisabledUntilRestart = !d3d_.rayTracingAllowed() && !d3d_.integratedAdapter() && !d3d_.isWarp();
    if (impl_->dxrDisabledUntilRestart) BOO_LOG_WARN("Render", "DXR disabled until graphics restart after device recovery.");

    HardwareResult res{};
    res.engine = EngineKind::RT;
    res.requestedBackend = "D3D12_M1_TaipeiSlice";

    if (simulateInitFailure_) {
        res.status = BackendStatus::Faulted;
        res.health = HealthState::Faulted;
        res.diagnosticCode = "INJECTED_SHADER_FAILURE";
        res.humanReadableReason = "Simulated primary M1 shader failure (--inject-shader-fail).";
        return res;
    }

    auto* dev = static_cast<ID3D12Device*>(d3d_.deviceRaw());
    if (!dev) {
        res.status = BackendStatus::Unavailable;
        res.health = HealthState::Unavailable;
        res.diagnosticCode = "NO_D3D12_DEVICE";
        res.humanReadableReason = "D3D12 device is null.";
        return res;
    }

    // A first NGX initialization can take several seconds. In the private DLSS worker its
    // device and pipeline are independent of the bundled mesh/texture loading below.
    std::future<void> ngxPreparation;
    if (!d3d_.isWarp() && d3d_.benchmark() && d3d_.benchmark()->mode == BenchmarkMode::DlssQuality) {
        ngxPreparation = std::async(std::launch::async, [this] { impl_->dlss.warmUp(d3d_); });
    }
    startupStage(StartupWork::Files);
    if (!readShaderCso("assets/shaders/m0_test_vs.cso", impl_->vsFullscreenBytes) ||
        (d3d_.rayTracingAllowed() && !readShaderCso("assets/shaders/m1_dxr_scene.cso", impl_->csDxrSceneBytes)) ||
        !readShaderCso("assets/shaders/m1_raster_scene.cso", impl_->psRasterSceneBytes) ||
        !readShaderCso("assets/shaders/m1_bloom_down.cso", impl_->psBloomDownBytes) ||
        !readShaderCso("assets/shaders/m1_bloom_up.cso", impl_->psBloomUpBytes) ||
        !readShaderCso("assets/shaders/m1_composite_vs.cso", impl_->vsCompositeBytes) ||
        !readShaderCso("assets/shaders/m1_composite.cso", impl_->psCompositeBytes) ||
        !readShaderCso("assets/shaders/m1_present_hud.cso", impl_->psPresentHudBytes) ||
        !readShaderCso("assets/shaders/m1_hud_cache.cso", impl_->psHudCacheBytes) ||
        !readShaderCso("assets/shaders/m1_hud_cache_clean.cso", impl_->psHudCacheCleanBytes) ||
        !readShaderCso("assets/shaders/m1_present_cached.cso", impl_->psPresentCachedBytes) ||
        !readShaderCso("assets/shaders/m1_particles_sub_cs.cso", impl_->csParticlesSubBytes) ||
        !readShaderCso("assets/shaders/m1_particles_vs.cso", impl_->vsParticlesBytes) ||
        !readShaderCso("assets/shaders/m1_particles_ps.cso", impl_->psParticlesBytes) ||
        !readShaderCso("assets/shaders/m1_tensor_sub_cs.cso", impl_->csTensorSubBytes) ||
        !readShaderCso("assets/shaders/m1_nv12_pack_cs.cso", impl_->csNv12PackBytes)) {
        res.status = BackendStatus::Faulted;
        res.health = HealthState::Faulted;
        res.diagnosticCode = "M1_SHADER_CSO_MISSING";
        res.humanReadableReason = "One or more compiled M1 .cso shader binaries could not be loaded.";
        return res;
    }
    readShaderCso("assets/shaders/m1_present_cached_frame_generation.cso", impl_->psPresentCachedFgBytes);
    startupStep("M1 shader files read");

    D3D12_STATIC_SAMPLER_DESC linClampPs{};
    linClampPs.Filter = D3D12_FILTER_MIN_MAG_MIP_LINEAR;
    linClampPs.AddressU = D3D12_TEXTURE_ADDRESS_MODE_CLAMP;
    linClampPs.AddressV = D3D12_TEXTURE_ADDRESS_MODE_CLAMP;
    linClampPs.AddressW = D3D12_TEXTURE_ADDRESS_MODE_CLAMP;
    linClampPs.MaxLOD = D3D12_FLOAT32_MAX;
    linClampPs.ShaderRegister = 0;
    linClampPs.ShaderVisibility = D3D12_SHADER_VISIBILITY_PIXEL;

    const bool deferRs = hasActiveExplicitPsdb(dev);
    ComPtr<ID3DBlob> gfxSigBlob;
    ComPtr<ID3DBlob> compositeSigBlob;
    ComPtr<ID3DBlob> particlesSigBlob;
    ComPtr<ID3DBlob> auxSigBlob;

    // 1. Graphics root signature (Raster Scene, Bloom Down/Up): [0]=28 root constants (b0), [1]=1-SRV table (t0)
    //    Composite gets its own 4-SRV root signature (1b) with VISIBILITY_ALL so VSCompositeCanvas can evaluate
    //    autofocus from sceneDepth (t0) once per vertex while Bloom Down/Up stays pixel-only and disjoint from RTVs.
    auto buildPostRootSig = [&](uint32_t srvCount, D3D12_SHADER_VISIBILITY visibility,
                                ComPtr<ID3DBlob>& outBlob, ComPtr<ID3D12RootSignature>& outSig) -> bool {
        D3D12_DESCRIPTOR_RANGE srvRange{};
        srvRange.RangeType = D3D12_DESCRIPTOR_RANGE_TYPE_SRV;
        srvRange.NumDescriptors = srvCount;
        srvRange.BaseShaderRegister = 0;

        D3D12_ROOT_PARAMETER gfxParams[2]{};
        gfxParams[0].ParameterType = D3D12_ROOT_PARAMETER_TYPE_32BIT_CONSTANTS;
        gfxParams[0].Constants.ShaderRegister = 0;
        gfxParams[0].Constants.Num32BitValues = sizeof(GpuM1SceneConstants) / 4;
        gfxParams[0].ShaderVisibility = visibility;

        gfxParams[1].ParameterType = D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;
        gfxParams[1].DescriptorTable.NumDescriptorRanges = 1;
        gfxParams[1].DescriptorTable.pDescriptorRanges = &srvRange;
        gfxParams[1].ShaderVisibility = visibility;

        D3D12_ROOT_SIGNATURE_DESC rsDesc{};
        rsDesc.NumParameters = 2;
        rsDesc.pParameters = gfxParams;
        rsDesc.NumStaticSamplers = 1;
        rsDesc.pStaticSamplers = &linClampPs;

        ComPtr<ID3DBlob> errBlob;
        if (FAILED(D3D12SerializeRootSignature(&rsDesc, D3D_ROOT_SIGNATURE_VERSION_1, &outBlob, &errBlob)) || !outBlob) {
            return false;
        }
        if (deferRs) return true;
        return SUCCEEDED(createRootSignatureForPsdb(dev, 0, outBlob->GetBufferPointer(), outBlob->GetBufferSize(), IID_PPV_ARGS(&outSig))) && outSig;
    };
    if (!buildPostRootSig(1u, D3D12_SHADER_VISIBILITY_PIXEL, gfxSigBlob, impl_->gfxRootSig) ||
        !buildPostRootSig(6u, D3D12_SHADER_VISIBILITY_ALL, compositeSigBlob, impl_->compositeRootSig)) {
        res.status = BackendStatus::Faulted;
        res.health = HealthState::Faulted;
        res.diagnosticCode = "M1_GFX_ROOTSIG_FAILED";
        res.humanReadableReason = "Failed to create M1 graphics root signature.";
        return res;
    }

    // 2. Present root signature (288-byte Root CBV + 3-SRV table t0..t2 for CanvasClean, CanvasAbCompare, CodecDecoded)
    {
        D3D12_DESCRIPTOR_RANGE presentSrvRange{};
        presentSrvRange.RangeType = D3D12_DESCRIPTOR_RANGE_TYPE_SRV;
        presentSrvRange.NumDescriptors = 5; // t3 = localized text atlas
        presentSrvRange.BaseShaderRegister = 0;

        D3D12_ROOT_PARAMETER presParams[2]{};
        presParams[0].ParameterType = D3D12_ROOT_PARAMETER_TYPE_CBV;
        presParams[0].Descriptor.ShaderRegister = 0;
        presParams[0].ShaderVisibility = D3D12_SHADER_VISIBILITY_PIXEL;

        presParams[1].ParameterType = D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;
        presParams[1].DescriptorTable.NumDescriptorRanges = 1;
        presParams[1].DescriptorTable.pDescriptorRanges = &presentSrvRange;
        presParams[1].ShaderVisibility = D3D12_SHADER_VISIBILITY_PIXEL;

        D3D12_ROOT_SIGNATURE_DESC rsDesc{};
        rsDesc.NumParameters = 2;
        rsDesc.pParameters = presParams;
        rsDesc.NumStaticSamplers = 1;
        rsDesc.pStaticSamplers = &linClampPs;

        ComPtr<ID3DBlob> sigBlob, errBlob;
        if (FAILED(D3D12SerializeRootSignature(&rsDesc, D3D_ROOT_SIGNATURE_VERSION_1, &sigBlob, &errBlob)) || !sigBlob) {
            res.status = BackendStatus::Faulted;
            res.health = HealthState::Faulted;
            res.diagnosticCode = "M1_PRESENT_ROOTSIG_FAILED";
            res.humanReadableReason = "Failed to create M1 present root signature.";
            return res;
        }
        const auto* p = static_cast<const uint8_t*>(sigBlob->GetBufferPointer());
        impl_->presentRootSigBytes.assign(p, p + sigBlob->GetBufferSize());
        if (!deferRs &&
            FAILED(createRootSignatureForPsdb(dev, 0, sigBlob->GetBufferPointer(), sigBlob->GetBufferSize(), IID_PPV_ARGS(&impl_->presentRootSig)))) {
            res.status = BackendStatus::Faulted;
            res.health = HealthState::Faulted;
            res.diagnosticCode = "M1_PRESENT_ROOTSIG_FAILED";
            res.humanReadableReason = "Failed to create M1 present root signature.";
            return res;
        }
    }

    // Particle graphics: shared camera, simulation SRV, scene depth, and optional rotor wake pose.
    {
        D3D12_DESCRIPTOR_RANGE depthSrvRange{};
        depthSrvRange.RangeType = D3D12_DESCRIPTOR_RANGE_TYPE_SRV;
        depthSrvRange.NumDescriptors = 1;
        depthSrvRange.BaseShaderRegister = 0;

        D3D12_ROOT_PARAMETER partParams[4]{};
        partParams[0].ParameterType = D3D12_ROOT_PARAMETER_TYPE_32BIT_CONSTANTS;
        partParams[0].Constants.ShaderRegister = 0;
        partParams[0].Constants.Num32BitValues = sizeof(GpuM1SceneConstants) / 4;
        partParams[0].ShaderVisibility = D3D12_SHADER_VISIBILITY_ALL;

        partParams[1].ParameterType = D3D12_ROOT_PARAMETER_TYPE_SRV;
        partParams[1].Descriptor.ShaderRegister = 0;
        partParams[1].ShaderVisibility = D3D12_SHADER_VISIBILITY_VERTEX;

        partParams[2].ParameterType = D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;
        partParams[2].DescriptorTable.NumDescriptorRanges = 1;
        partParams[2].DescriptorTable.pDescriptorRanges = &depthSrvRange;
        partParams[2].ShaderVisibility = D3D12_SHADER_VISIBILITY_PIXEL;

        partParams[3].ParameterType = D3D12_ROOT_PARAMETER_TYPE_32BIT_CONSTANTS;
        partParams[3].Constants.ShaderRegister = 1;
        partParams[3].Constants.Num32BitValues = sizeof(GpuRotorWashConstants) / 4;
        partParams[3].ShaderVisibility = D3D12_SHADER_VISIBILITY_VERTEX;

        D3D12_ROOT_SIGNATURE_DESC rsDesc{};
        rsDesc.NumParameters = 4;
        rsDesc.pParameters = partParams;

        ComPtr<ID3DBlob> errBlob;
        if (FAILED(D3D12SerializeRootSignature(&rsDesc, D3D_ROOT_SIGNATURE_VERSION_1, &particlesSigBlob, &errBlob)) || !particlesSigBlob ||
            (!deferRs && FAILED(createRootSignatureForPsdb(dev, 0, particlesSigBlob->GetBufferPointer(), particlesSigBlob->GetBufferSize(), IID_PPV_ARGS(&impl_->particlesGfxRootSig))))) {
            res.status = BackendStatus::Faulted;
            res.health = HealthState::Faulted;
            res.diagnosticCode = "M1_PARTICLES_ROOTSIG_FAILED";
            res.humanReadableReason = "Failed to create M1 3D particle root signature.";
            return res;
        }
    }

    // 4. Auxiliary compute root signature (Particles Sub CS, Tensor Sub CS, NV12 Pack CS): [0]=28 DWORDs, [1]=t0 SRV, [2]=u0 UAV
    {
        D3D12_DESCRIPTOR_RANGE csSrvRange{};
        csSrvRange.RangeType = D3D12_DESCRIPTOR_RANGE_TYPE_SRV;
        csSrvRange.NumDescriptors = 1;
        csSrvRange.BaseShaderRegister = 0;

        D3D12_DESCRIPTOR_RANGE csUavRange{};
        csUavRange.RangeType = D3D12_DESCRIPTOR_RANGE_TYPE_UAV;
        csUavRange.NumDescriptors = 1;
        csUavRange.BaseShaderRegister = 0;

        D3D12_ROOT_PARAMETER auxParams[3]{};
        auxParams[0].ParameterType = D3D12_ROOT_PARAMETER_TYPE_32BIT_CONSTANTS;
        auxParams[0].Constants.ShaderRegister = 0;
        auxParams[0].Constants.Num32BitValues = sizeof(GpuM1SceneConstants) / 4;
        auxParams[0].ShaderVisibility = D3D12_SHADER_VISIBILITY_ALL;

        auxParams[1].ParameterType = D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;
        auxParams[1].DescriptorTable.NumDescriptorRanges = 1;
        auxParams[1].DescriptorTable.pDescriptorRanges = &csSrvRange;
        auxParams[1].ShaderVisibility = D3D12_SHADER_VISIBILITY_ALL;

        auxParams[2].ParameterType = D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;
        auxParams[2].DescriptorTable.NumDescriptorRanges = 1;
        auxParams[2].DescriptorTable.pDescriptorRanges = &csUavRange;
        auxParams[2].ShaderVisibility = D3D12_SHADER_VISIBILITY_ALL;

        D3D12_STATIC_SAMPLER_DESC linClampAll = linClampPs;
        linClampAll.ShaderVisibility = D3D12_SHADER_VISIBILITY_ALL;

        D3D12_ROOT_SIGNATURE_DESC rsDesc{};
        rsDesc.NumParameters = 3;
        rsDesc.pParameters = auxParams;
        rsDesc.NumStaticSamplers = 1;
        rsDesc.pStaticSamplers = &linClampAll;

        ComPtr<ID3DBlob> errBlob;
        if (FAILED(D3D12SerializeRootSignature(&rsDesc, D3D_ROOT_SIGNATURE_VERSION_1, &auxSigBlob, &errBlob)) || !auxSigBlob ||
            (!deferRs && FAILED(createRootSignatureForPsdb(dev, 0, auxSigBlob->GetBufferPointer(), auxSigBlob->GetBufferSize(), IID_PPV_ARGS(&impl_->auxComputeRootSig))))) {
            res.status = BackendStatus::Faulted;
            res.health = HealthState::Faulted;
            res.diagnosticCode = "M1_AUX_CS_ROOTSIG_FAILED";
            res.humanReadableReason = "Failed to create M1 auxiliary compute root signature.";
            return res;
        }
    }
    startupStep("M1 root signatures");

    // Every compile below runs off the window's thread, so the loading screen names it, keeps painting and
    // answers the window however long the driver takes (compileWhilePainting).
    auto makeGfxPso = [&](const char* name,
                          ID3D12RootSignature* rs,
                          ID3DBlob* rsBlob,
                          const std::vector<uint8_t>& vsBytes,
                          const std::vector<uint8_t>& psBytes,
                          DXGI_FORMAT rtvFmt0,
                          DXGI_FORMAT rtvFmt1,
                          bool additive,
                          ComPtr<ID3D12PipelineState>& outPso) {
        D3D12_GRAPHICS_PIPELINE_STATE_DESC pd{};
        pd.pRootSignature = rs;
        pd.VS = {vsBytes.data(), vsBytes.size()};
        pd.PS = {psBytes.data(), psBytes.size()};
        const uint32_t numRts = (rtvFmt1 != DXGI_FORMAT_UNKNOWN) ? 2u : 1u;
        for (uint32_t i = 0; i < numRts; ++i) {
            auto& b = pd.BlendState.RenderTarget[i];
            b.BlendEnable = (additive && i == 0u) ? TRUE : FALSE;
            b.SrcBlend = D3D12_BLEND_ONE;
            b.DestBlend = D3D12_BLEND_ONE;
            b.BlendOp = D3D12_BLEND_OP_ADD;
            b.SrcBlendAlpha = D3D12_BLEND_ONE;
            b.DestBlendAlpha = D3D12_BLEND_ZERO;
            b.BlendOpAlpha = D3D12_BLEND_OP_ADD;
            b.RenderTargetWriteMask = D3D12_COLOR_WRITE_ENABLE_ALL;
        }
        pd.SampleMask = UINT_MAX;
        pd.RasterizerState.FillMode = D3D12_FILL_MODE_SOLID;
        pd.RasterizerState.CullMode = D3D12_CULL_MODE_NONE;
        pd.RasterizerState.DepthClipEnable = TRUE;
        pd.PrimitiveTopologyType = D3D12_PRIMITIVE_TOPOLOGY_TYPE_TRIANGLE;
        pd.NumRenderTargets = numRts;
        pd.RTVFormats[0] = rtvFmt0;
        pd.RTVFormats[1] = rtvFmt1;
        pd.SampleDesc.Count = 1;
        return SUCCEEDED(compileWhilePainting(name, vsBytes.size() + psBytes.size(), [&] {
                   return createGraphicsPipelineStateWithSerializedRootSig(
                       dev, &pd,
                       rsBlob ? rsBlob->GetBufferPointer() : nullptr,
                       rsBlob ? rsBlob->GetBufferSize() : 0,
                       IID_PPV_ARGS(&outPso));
               })) && outPso;
    };

    auto makeCsPso = [&](const char* name, ID3D12RootSignature* rs, ID3DBlob* rsBlob,
                         const std::vector<uint8_t>& csBytes,
                         ComPtr<ID3D12PipelineState>& outPso) {
        D3D12_COMPUTE_PIPELINE_STATE_DESC cp{};
        cp.pRootSignature = rs;
        cp.CS = {csBytes.data(), csBytes.size()};
        return SUCCEEDED(compileWhilePainting(name, csBytes.size(), [&] {
                   return createComputePipelineStateWithSerializedRootSig(
                       dev, &cp,
                       rsBlob ? rsBlob->GetBufferPointer() : nullptr,
                       rsBlob ? rsBlob->GetBufferSize() : 0,
                       IID_PPV_ARGS(&outPso));
               })) && outPso;
    };

    // The present pipelines compile on threads of their own through the rest of start-up, and are waited for
    // at the end of it. (Until 1.1.12.0 they took 44 s each on a cold shader cache; text runs made that ~2 s.)
    PipelineCompiler presentCompiler;
    // Dedicated compiler for optional froxel fog PSOs, declared after presentCompiler so it unwinds first.
    PipelineCompiler fogCompiler;
    auto runGfxGroup = [&] {
        bool ok = true;
        if (!impl_->psoRasterScene)
            ok &= makeGfxPso("m1_raster_scene.cso", impl_->gfxRootSig.Get(), gfxSigBlob.Get(), impl_->vsFullscreenBytes, impl_->psRasterSceneBytes,
                             DXGI_FORMAT_R16G16B16A16_FLOAT, DXGI_FORMAT_R32_FLOAT, false, impl_->psoRasterScene);
        if (!impl_->psoBloomDown)
            ok &= makeGfxPso("m1_bloom_down.cso", impl_->gfxRootSig.Get(), gfxSigBlob.Get(), impl_->vsFullscreenBytes, impl_->psBloomDownBytes,
                             DXGI_FORMAT_R16G16B16A16_FLOAT, DXGI_FORMAT_UNKNOWN, false, impl_->psoBloomDown);
        if (!impl_->psoBloomUpAdditive)
            ok &= makeGfxPso("m1_bloom_up.cso", impl_->gfxRootSig.Get(), gfxSigBlob.Get(), impl_->vsFullscreenBytes, impl_->psBloomUpBytes,
                             DXGI_FORMAT_R16G16B16A16_FLOAT, DXGI_FORMAT_UNKNOWN, true, impl_->psoBloomUpAdditive);
        if (!impl_->psoCompositeCanvas)
            ok &= makeGfxPso("m1_composite.cso", impl_->compositeRootSig.Get(), compositeSigBlob.Get(), impl_->vsCompositeBytes, impl_->psCompositeBytes,
                             DXGI_FORMAT_R10G10B10A2_UNORM, DXGI_FORMAT_UNKNOWN, false, impl_->psoCompositeCanvas);
        if (!impl_->psoParticles3D)
            ok &= makeGfxPso("m1_particles_ps.cso", impl_->particlesGfxRootSig.Get(), particlesSigBlob.Get(), impl_->vsParticlesBytes, impl_->psParticlesBytes,
                             DXGI_FORMAT_R16G16B16A16_FLOAT, DXGI_FORMAT_UNKNOWN, true, impl_->psoParticles3D);
        if (!impl_->psoParticlesSubCs)
            ok &= makeCsPso("m1_particles_sub_cs.cso", impl_->auxComputeRootSig.Get(), auxSigBlob.Get(), impl_->csParticlesSubBytes, impl_->psoParticlesSubCs);
        if (!impl_->psoTensorSubCs)
            ok &= makeCsPso("m1_tensor_sub_cs.cso", impl_->auxComputeRootSig.Get(), auxSigBlob.Get(), impl_->csTensorSubBytes, impl_->psoTensorSubCs);
        if (!impl_->psoNv12PackCs)
            ok &= makeCsPso("m1_nv12_pack_cs.cso", impl_->auxComputeRootSig.Get(), auxSigBlob.Get(), impl_->csNv12PackBytes, impl_->psoNv12PackCs);
        return ok;
    };
    bool corePsosOk = runGfxGroup();
    if ((!impl_->gfxRootSig && FAILED(createRootSignatureForPsdb(dev, 0, gfxSigBlob->GetBufferPointer(), gfxSigBlob->GetBufferSize(), IID_PPV_ARGS(&impl_->gfxRootSig)))) ||
        (!impl_->compositeRootSig && FAILED(createRootSignatureForPsdb(dev, 0, compositeSigBlob->GetBufferPointer(), compositeSigBlob->GetBufferSize(), IID_PPV_ARGS(&impl_->compositeRootSig)))) ||
        (!impl_->particlesGfxRootSig && FAILED(createRootSignatureForPsdb(dev, 0, particlesSigBlob->GetBufferPointer(), particlesSigBlob->GetBufferSize(), IID_PPV_ARGS(&impl_->particlesGfxRootSig)))) ||
        (!impl_->auxComputeRootSig && FAILED(createRootSignatureForPsdb(dev, 0, auxSigBlob->GetBufferPointer(), auxSigBlob->GetBufferSize(), IID_PPV_ARGS(&impl_->auxComputeRootSig))))) {
        res.status = BackendStatus::Faulted;
        res.health = HealthState::Faulted;
        res.diagnosticCode = "M1_GFX_ROOTSIG_FAILED";
        res.humanReadableReason = "Failed to create deferred M1 root signatures.";
        return res;
    }
    if (!corePsosOk && deferRs) {
        // All serialized-root stream attempts for these root signatures have finished; retry any rejected
        // PSO once with the newly materialized bindable root signatures.
        corePsosOk = runGfxGroup();
    }
    const bool presentStarted = d3d_.benchmark() ||
        impl_->ensurePresentPso(dev, static_cast<DXGI_FORMAT>(d3d_.backBufferDxgiFormat()),
                                (d3d_.isWarp() && !deferRs) ? nullptr : &presentCompiler,
                                !d3d_.isWarp() && d3d_.frameGenerationStats().state != RendererFeatureState::Unavailable);
    if (!corePsosOk || !presentStarted) {
        res.status = BackendStatus::Faulted;
        res.health = HealthState::Faulted;
        res.diagnosticCode = "M1_GFX_PSO_FAILED";
        res.humanReadableReason = "Failed to create M1 graphics or compute pipeline states.";
        return res;
    }
    const bool isPtBenchmark = d3d_.benchmark() && d3d_.benchmark()->mode == BenchmarkMode::PathTracing;
    const bool prewarmFroxelFog = !disableRT_ && !d3d_.isWarp() && !isPtBenchmark &&
        !graphicsSwitches_.noFroxelFog && impl_->trilogy &&
        impl_->visualMode == ShowVisualMode::FullFilm360s &&
        FroxelFogPass::adapterAdmitted(d3d_, activeSpec_.id, graphicsSwitches_.forceFroxelFog);
    if (prewarmFroxelFog) {
        if (!impl_->froxelFog) impl_->froxelFog = std::make_unique<FroxelFogPass>(d3d_);
        impl_->froxelFog->beginPipelinePrewarm(&fogCompiler);
    }
    if (!d3d_.benchmark() && !d3d_.isWarp() && !graphicsSwitches_.noMotionBlur && !impl_->motionBlur && impl_->trilogy &&
        activeSpec_.id != QualityPresetId::Lite && activeSpec_.id != QualityPresetId::Safe) {
        impl_->motionBlur = std::make_unique<MotionBlurPass>(d3d_);
        // The film plays without it when it fails, so a failure is no reason to stop start-up.
        std::error_code noSize;
        const auto blurBytes = std::filesystem::file_size(resolveResourcePath("assets/shaders/motion_blur_cs.cso"), noSize);
        presentCompiler.start("motion_blur_cs.cso", noSize ? 0u : static_cast<uint64_t>(blurBytes),
                              [blur = impl_->motionBlur.get()] { try { blur->prepare(); } catch (...) {} return true; });
    }
    startupStep(prewarmFroxelFog
        ? "M1 graphics and compute pipelines (7; present and 4 froxel fog pipelines carry on compiling)"
        : "M1 graphics and compute pipelines (7; the 4 present pipelines carry on compiling)");
    startupStage(StartupWork::Scene);

    D3D12_DESCRIPTOR_HEAP_DESC rtvHd{};
    rtvHd.NumDescriptors = 11;
    rtvHd.Type = D3D12_DESCRIPTOR_HEAP_TYPE_RTV;
    D3D12_DESCRIPTOR_HEAP_DESC suHd{};
    suHd.NumDescriptors = 32;
    suHd.Type = D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV;
    suHd.Flags = D3D12_DESCRIPTOR_HEAP_FLAG_SHADER_VISIBLE;
    if (FAILED(dev->CreateDescriptorHeap(&rtvHd, IID_PPV_ARGS(&impl_->rtvHeap))) ||
        FAILED(dev->CreateDescriptorHeap(&suHd, IID_PPV_ARGS(&impl_->srvUavHeap)))) {
        res.status = BackendStatus::Faulted;
        res.health = HealthState::Faulted;
        res.diagnosticCode = "M1_HEAP_CREATE_FAILED";
        res.humanReadableReason = "Failed to allocate M1 RTV/SRV/UAV descriptor heaps.";
        return res;
    }
    impl_->rtvDescSize = dev->GetDescriptorHandleIncrementSize(D3D12_DESCRIPTOR_HEAP_TYPE_RTV);
    impl_->srvUavDescSize = dev->GetDescriptorHandleIncrementSize(D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV);

    // t3 of the present pass is a null view until a translated catalog needs the text atlas.
    {
        D3D12_SHADER_RESOURCE_VIEW_DESC nullText{};
        nullText.Format = DXGI_FORMAT_R8_UNORM;
        nullText.ViewDimension = D3D12_SRV_DIMENSION_TEXTURE2D;
        nullText.Shader4ComponentMapping = D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;
        nullText.Texture2D.MipLevels = 1;
        dev->CreateShaderResourceView(nullptr, &nullText, impl_->srvCpuAt(17u));
        nullText.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
        dev->CreateShaderResourceView(nullptr, &nullText, impl_->srvCpuAt(18u));
    }

    if (!impl_->allocateStaticPillarResources(d3d_, activeSpec_)) {
        res.status = BackendStatus::Faulted;
        res.health = HealthState::Faulted;
        res.diagnosticCode = "M1_PILLAR_ALLOC_FAILED";
        res.humanReadableReason = "Failed to allocate M1 4-pillar static GPU buffers and textures.";
        return res;
    }

    if (!impl_->buildRequestedCanvas(d3d_, activeSpec_, activeSpec_, !d3d_.benchmark())) {
        res.status = BackendStatus::Faulted;
        res.health = HealthState::Faulted;
        res.diagnosticCode = "M1_CANVAS_ALLOC_FAILED";
        res.humanReadableReason = "Failed to allocate the M1 offscreen canvas bundle.";
        return res;
    }
    impl_->activeSpecForParticles = activeSpec_;
    startupStep("M1 heaps, pillar resources and canvas");

    // Deterministically initialize the Tensor field and particle buffer before any warm-up/render.
    if (!d3d_.executeSingleCommandListAndWait([&](void* rawCmd) {
        auto* cmd = static_cast<ID3D12GraphicsCommandList*>(rawCmd);
        ID3D12DescriptorHeap* heaps[] = {impl_->srvUavHeap.Get()};
        cmd->SetDescriptorHeaps(1, heaps);

        transitionResource(cmd, impl_->tensorFieldTex.Get(), kTensorReadState, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
        GpuM1TensorSubConstants tsc{0.0f, 0.0f, 0u, 0u};
        cmd->SetComputeRootSignature(impl_->auxComputeRootSig.Get());
        cmd->SetPipelineState(impl_->psoTensorSubCs.Get());
        cmd->SetComputeRoot32BitConstants(0, sizeof(GpuM1TensorSubConstants) / 4, &tsc, 0);
        cmd->SetComputeRootDescriptorTable(2, impl_->srvGpuAt(11u));
        cmd->Dispatch(40u, 23u, 1u);
        transitionResource(cmd, impl_->tensorFieldTex.Get(), D3D12_RESOURCE_STATE_UNORDERED_ACCESS, kTensorReadState);

        transitionResource(cmd, impl_->particleGpuBuf.Get(), D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
        GpuM1SceneConstants initSc{};
        cmd->SetPipelineState(impl_->psoParticlesSubCs.Get());
        cmd->SetComputeRoot32BitConstants(0, sizeof(GpuM1SceneConstants) / 4, &initSc, 0);
        cmd->SetComputeRootDescriptorTable(2, impl_->srvGpuAt(13u));
        cmd->Dispatch(128u, 1u, 1u);
        transitionResource(cmd, impl_->particleGpuBuf.Get(), D3D12_RESOURCE_STATE_UNORDERED_ACCESS, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE);
    }, &res.humanReadableReason)) {
        res.status = BackendStatus::Faulted;
        res.health = HealthState::Faulted;
        res.diagnosticCode = "M1_PILLAR_INIT_FAILED";
        return res;
    }
    impl_->tensorFieldIsSubstitute = true;
    startupStep("M1 first GPU work");

    impl_->ensureLiveAccelerators(
        d3d_,
        !disableCUDA_ && activeSpec_.allowCuda,
        !disableTensor_ && activeSpec_.allowTensor,
        !disableCodec_ && (codecHijackActive_ || abCompareEngine_ == AbCompareEngine::Codec));
    startupStep("CUDA, tensor and codec runtimes loaded");

    // Warm up live CUDA & Tensor once at t=48s if enabled so initial queryLiveEngineStatus reflects verified live hardware
    impl_->activeSpecForParticles = activeSpec_;
    if (!d3d_.isWarp()) {
        if (!disableCUDA_ && activeSpec_.allowCuda && impl_->liveAccel.cudaHardwareAvailable()) {
            LivePillarTelemetry cudaTel{};
            uint32_t warmCount = LiveAcceleratorOrchestra::kCudaParticleCount;
            uint32_t warmMode = 0u;
            impl_->resolveCudaSimParams(0, 48000, activeSpec_, warmCount, warmMode);
            impl_->liveAccel.simulateCudaParticles(48LL * 48000LL, 48000, 0xB005A5A4u, Edition::Family, 1.0f, cudaTel, warmCount, warmMode);
            impl_->livePillars[1] = cudaTel;
            startupStep("CUDA warm-up");
        }
        if (!disableTensor_ && activeSpec_.allowTensor && impl_->liveAccel.tensorHardwareAvailable()) {
            LivePillarTelemetry tensorTel{};
            impl_->liveAccel.evaluateTensorCausticField(48LL * 48000LL, 48000, 0xB005A5A4u, Edition::Family, 1.0f, tensorTel);
            impl_->livePillars[2] = tensorTel;
            startupStep("tensor warm-up");
        }
    }

    if (!disableRT_ && !d3d_.isWarp() && d3d_.rayTracingAllowed() && !d3d_.benchmark()) {
        impl_->buildDxrResourcesAndWarmUp(d3d_, activeSpec_.softVramLimitBytes);
        if (!activeSpec_.allowDxr) {
            impl_->dxrVerified = false;
        }
        startupStep("M1 DXR scene and warm-up");
    }

    if (impl_->trilogy && !impl_->trilogyMesh) {
        impl_->trilogyMesh=std::make_unique<TrilogyMeshRenderer>(d3d_);
        impl_->trilogyMesh->setGraphicsFeatureSwitches(graphicsSwitches_);
        std::string error;
        if(!impl_->trilogyMesh->initialize(impl_->injectMeshFailure,&error,impl_->visualMode,impl_->tensorFieldTex.Get())) {
            // A graphics chip that cannot build the full city still gets this renderer's built-in scene, with its
            // controls, never the test picture of the emergency fallback.
            BOO_LOG_WARN("Render", "Full city unavailable on this graphics chip; drawing the built-in scene. " + error);
            impl_->trilogyMesh.reset();
            impl_->trilogy = false;
            // The fallback scene has no depth-of-field pass.
            if (impl_->sceneDofDepth) {
                impl_->currentCanvasBundleBytes -= singleResourceAllocBytes(dev, impl_->sceneDofDepth->GetDesc());
                impl_->sceneDofDepth.Reset();
            }
            dev->CreateShaderResourceView(impl_->sceneDepth.Get(), nullptr, impl_->srvCpuAt(22u));
        }
    }
    if(impl_->trilogyMesh && !impl_->trilogyMesh->resize(impl_->canvasW,impl_->canvasH)) throw std::runtime_error("M2 depth allocation failed");
    startupStep("trilogy renderer resize");
    startupCheckpoint();
    if (impl_->trilogyMesh && !disableRT_ && activeSpec_.allowDxr && !d3d_.isWarp() && !d3d_.benchmark()) {
        FrameContext warmCtx{};
        warmCtx.samplePosition = 720000;
        warmCtx.sampleRate = 48000;
        warmCtx.filmTimeSeconds = 15.0;
        M1CameraState warmCam{};
        (void)impl_->buildSceneConstants(warmCtx, warmCam);
        if (!d3d_.executeSingleCommandListAndWait([&](void* rawCmd) {
            auto* cmd = static_cast<ID3D12GraphicsCommandList*>(rawCmd);
            ID3D12DescriptorHeap* heaps[] = {impl_->srvUavHeap.Get()};
            cmd->SetDescriptorHeaps(1, heaps);
            impl_->trilogyMesh->record(
                cmd, warmCtx, warmCam,
                impl_->sceneHdr.Get(), impl_->sceneDepth.Get(), nullptr,
                impl_->srvGpuAt(7u).ptr, impl_->canvasW, impl_->canvasH,
                kHeadlessSlot, true, true);
            cmd->SetDescriptorHeaps(1, heaps);
        }, &res.humanReadableReason)) {
            res.status = BackendStatus::Faulted;
            res.health = HealthState::Faulted;
            res.diagnosticCode = "M2_WARMUP_FAILED";
            return res;
        }
        impl_->trilogyMesh->retire(kHeadlessSlot);
        startupStep("trilogy warm-up frame");
    }
    if (impl_->trilogyMesh && (!d3d_.benchmark() || d3d_.benchmark()->mode == BenchmarkMode::DlssQuality)) {
        if (ngxPreparation.valid()) ngxPreparation.get();
        else impl_->dlss.warmUp(d3d_);
        startupStep("DLSS support");
    }
    if (!impl_->neural && !d3d_.benchmark()) {
        // Unavailable is shown on the dashboard with its reason; it never stops the film.
        impl_->neural = std::make_unique<NeuralRenderingSuite>(d3d_);
        std::string neuralError;
        // The networks are off until asked for, and integrated graphics can take most of a minute to compile
        // them on a first start (51 s on Intel Iris Xe): a light start leaves them out.
        if (d3d_.rayTracingAllowed()) impl_->neural->initialize(&neuralError);
        else impl_->neural->skip("Left out when ray tracing is unavailable for this graphics session.");
        startupStep("neural rendering suite");
        startupCheckpoint();
    }
    StartupProgress::instance().stageDone();
    const bool presentStreamOk = presentCompiler.waitAll();
    fogCompiler.waitAll();
    if (impl_->froxelFog) {
        if (!impl_->trilogy) {
            impl_->froxelFog.reset();
        } else {
            impl_->froxelFog->finishPipelinePrewarm(&fogCompiler);
        }
    }
    if (!impl_->presentRootSig && !impl_->presentRootSigBytes.empty() &&
        FAILED(createRootSignatureForPsdb(dev, 0, impl_->presentRootSigBytes.data(), impl_->presentRootSigBytes.size(),
                                          IID_PPV_ARGS(&impl_->presentRootSig)))) {
        res.status = BackendStatus::Faulted;
        res.health = HealthState::Faulted;
        res.diagnosticCode = "M1_PRESENT_ROOTSIG_FAILED";
        res.humanReadableReason = "Failed to create deferred M1 present root signature.";
        return res;
    }
    bool presentReady = true;
    if (!d3d_.benchmark()) {
        const bool includeFg = !d3d_.isWarp() && d3d_.frameGenerationStats().state != RendererFeatureState::Unavailable;
        if (deferRs && impl_->presentRootSig) {
            // Retry every missing eligible present variant (required + clean + FG) independently via
            // legacy CreateGraphicsPipelineState without discarding any PSDB hits that already succeeded.
            presentReady = impl_->retryMissingPresentPsos(
                dev, static_cast<DXGI_FORMAT>(d3d_.backBufferDxgiFormat()), includeFg);
        } else {
            presentReady = presentStreamOk && impl_->psoPresentHud != nullptr && impl_->psoCapture != nullptr;
        }
    }
    if (!d3d_.benchmark() && (!presentReady || !impl_->psoPresentHud || !impl_->psoCapture)) {
        res.status = BackendStatus::Faulted;
        res.health = HealthState::Faulted;
        res.diagnosticCode = "M1_GFX_PSO_FAILED";
        res.humanReadableReason = "Failed to create the M1 present or capture pipeline.";
        return res;
    }
    startupStep("M1 present pipelines");
    impl_->updateLiveRtStatus(disableRT_, activeSpec_.allowDxr);
    impl_->updateLiveAuxiliaryStatuses(
        d3d_.isWarp(),
        disableCUDA_, activeSpec_.allowCuda,
        disableTensor_, activeSpec_.allowTensor,
        disableCodec_, codecHijackActive_);
    return impl_->liveRtStatus;
}

void M1TaipeiSliceEffect::preload(double /*atFilmTime*/) {}

void M1TaipeiSliceEffect::onSceneBoundary(uint32_t /*actIndex*/, double /*filmTimeSeconds*/) noexcept {
    if (!impl_) return;
    impl_->dxrQuarantined = false;
    impl_->slotPending = {};
    ++impl_->dxrGeneration;
}

void M1TaipeiSliceEffect::resetTo(double /*filmTime*/) {
    if (!impl_) return;
    impl_->dlss.reset();
    if (impl_->trilogyMesh) impl_->trilogyMesh->resetTemporalHistory();
    impl_->dxrQuarantined = false;
    impl_->slotPending = {};
    impl_->invalidateCodecFrames();
    impl_->lastFroxelFogActive = false;
    ++impl_->dxrGeneration;
}

bool M1TaipeiSliceEffect::needsCanvasResize(const QualityPresetSpec& spec) const noexcept {
    if (!impl_ || !impl_->sceneHdr) return false;
    const auto request = Impl::canvasRequest(spec);
    if (impl_->canvasMatches(request)) return false;
    const auto& rejected = impl_->rejectedCanvas;
    if (!rejected || rejected->request != request) return true;
    // Keep the working Lite canvas until a different size is requested or the soft cap can fit this one.
    return rejected->minimumBudgetBytes > 0 &&
           (spec.softVramLimitBytes == 0 || spec.softVramLimitBytes >= rejected->minimumBudgetBytes);
}

bool M1TaipeiSliceEffect::syncPresetBeforeFrame(const QualityPresetSpec& spec, bool allowImmediateResize) {
    if (!impl_ || !impl_->sceneHdr) return false;

    const bool previouslyAllowedDxr = activeSpec_.allowDxr;
    if (allowImmediateResize && needsCanvasResize(spec)) {
        if (!d3d_.waitForGpu("waitForGpu: M1 canvas rebuild")) return false;
        impl_->dlss.releaseTargets(); // or the old canvas stays allocated while DLSS is off
        if (!impl_->buildRequestedCanvas(d3d_, spec, activeSpec_, true)) return false;
        if (impl_->trilogyMesh && (d3d_.integratedAdapter() || d3d_.isWarp()) &&
            !impl_->trilogyMesh->resize(impl_->canvasW, impl_->canvasH)) {
            return false;
        }
    } else if (impl_->canvasMatches(Impl::canvasRequest(spec))) {
        impl_->canvasPreset = spec.id;
        impl_->rejectedCanvas.reset();
        activeSpec_ = spec;
    } else if (!impl_->rejectedCanvas) {
        activeSpec_ = spec;
    }

    if (!impl_->hardwareUploadUnavailable &&
        !impl_->ensureHardwareUploadResources(d3d_, activeSpec_.allowCuda, activeSpec_.allowTensor)) {
        impl_->hardwareUploadUnavailable = true;
        BOO_LOG_WARN("Render", "CUDA/tensor upload allocation failed; disabling both until graphics restart.");
    }
    if (impl_->hardwareUploadUnavailable) {
        activeSpec_.allowCuda = false;
        activeSpec_.allowTensor = false;
    }
    impl_->activeSpecForParticles = activeSpec_;

    impl_->ensureLiveAccelerators(
        d3d_,
        !disableCUDA_ && activeSpec_.allowCuda,
        !disableTensor_ && activeSpec_.allowTensor,
        !disableCodec_ && (codecHijackActive_ || abCompareEngine_ == AbCompareEngine::Codec));

    if (previouslyAllowedDxr != activeSpec_.allowDxr) {
        impl_->slotPending = {};
        ++impl_->dxrGeneration;
        if (!activeSpec_.allowDxr) {
            impl_->dxrVerified = false;
        } else if (!disableRT_ && !impl_->dxrPipelineReady && !d3d_.isWarp() && d3d_.rayTracingAllowed()) {
            impl_->buildDxrResourcesAndWarmUp(d3d_, activeSpec_.softVramLimitBytes);
        }
    }
    if (impl_->trilogy && !impl_->trilogyMesh) {
        impl_->trilogyMesh=std::make_unique<TrilogyMeshRenderer>(d3d_);
        impl_->trilogyMesh->setGraphicsFeatureSwitches(graphicsSwitches_);
        std::string error;
        if(!impl_->trilogyMesh->initialize(impl_->injectMeshFailure,&error,impl_->visualMode,impl_->tensorFieldTex.Get())) throw std::runtime_error(error);
    }
    // The scene allocates its mesh buffers at the actual native or NGX input resolution on draw.
    impl_->updateLiveRtStatus(disableRT_, activeSpec_.allowDxr);
    impl_->updateLiveAuxiliaryStatuses(
        d3d_.isWarp(),
        disableCUDA_, activeSpec_.allowCuda,
        disableTensor_, activeSpec_.allowTensor,
        disableCodec_, codecHijackActive_);
    return true;
}

void M1TaipeiSliceEffect::setGraphicsFeatureSwitches(const GraphicsFeatureSwitches& switches) noexcept {
    graphicsSwitches_ = switches;
    if (impl_ && impl_->trilogyMesh) {
        impl_->trilogyMesh->setGraphicsFeatureSwitches(switches);
    }
}

void M1TaipeiSliceEffect::setDisableRt(bool disable) noexcept {
    if (disableRT_ == disable) return;
    disableRT_ = disable;
    if (!impl_) return;
    impl_->slotPending = {};
    ++impl_->dxrGeneration;
    if (disableRT_) {
        impl_->dxrVerified = false;
    } else if (!impl_->dxrPipelineReady && !d3d_.isWarp() && d3d_.rayTracingAllowed()) {
        impl_->buildDxrResourcesAndWarmUp(d3d_, activeSpec_.softVramLimitBytes);
    }
    impl_->updateLiveRtStatus(disableRT_, activeSpec_.allowDxr);
}

void M1TaipeiSliceEffect::setDisableCuda(bool disable) noexcept {
    if (disableCUDA_ == disable) return;
    disableCUDA_ = disable;
    if (!impl_) return;
    if (disableCUDA_) {
        impl_->livePillars[1].hardwareVerified = false;
    } else {
        impl_->ensureLiveAccelerators(d3d_, activeSpec_.allowCuda, false, false);
    }
    impl_->updateLiveAuxiliaryStatuses(
        d3d_.isWarp(),
        disableCUDA_, activeSpec_.allowCuda,
        disableTensor_, activeSpec_.allowTensor,
        disableCodec_, codecHijackActive_);
}

void M1TaipeiSliceEffect::setDisableTensor(bool disable) noexcept {
    if (disableTensor_ == disable) return;
    disableTensor_ = disable;
    if (!impl_) return;
    if (disableTensor_) {
        impl_->livePillars[2].hardwareVerified = false;
    } else {
        impl_->ensureLiveAccelerators(d3d_, false, activeSpec_.allowTensor, false);
    }
    impl_->updateLiveAuxiliaryStatuses(
        d3d_.isWarp(),
        disableCUDA_, activeSpec_.allowCuda,
        disableTensor_, activeSpec_.allowTensor,
        disableCodec_, codecHijackActive_);
}

void M1TaipeiSliceEffect::setDisableCodec(bool disable) noexcept {
    if (disableCodec_ == disable) return;
    disableCodec_ = disable;
    if (!impl_) return;
    impl_->invalidateCodecFrames();
    if (!disableCodec_) {
        impl_->ensureLiveAccelerators(d3d_, false, false, true);
    }
    impl_->updateLiveAuxiliaryStatuses(
        d3d_.isWarp(),
        disableCUDA_, activeSpec_.allowCuda,
        disableTensor_, activeSpec_.allowTensor,
        disableCodec_, codecHijackActive_);
}

void M1TaipeiSliceEffect::setCodecSignalHijackActive(bool active) noexcept {
    if (codecHijackActive_ == active) return;
    codecHijackActive_ = active;
    if (!impl_) return;
    impl_->invalidateCodecFrames();
    if (active && !disableCodec_) {
        impl_->ensureLiveAccelerators(d3d_, false, false, true);
    }
    impl_->updateLiveAuxiliaryStatuses(
        d3d_.isWarp(),
        disableCUDA_, activeSpec_.allowCuda,
        disableTensor_, activeSpec_.allowTensor,
        disableCodec_, codecHijackActive_);
}

void M1TaipeiSliceEffect::setAbCompareEngine(AbCompareEngine engine) noexcept {
    abCompareEngine_ = engine;
    if (!impl_) return;
    if (engine == AbCompareEngine::Codec && !disableCodec_) {
        impl_->ensureLiveAccelerators(d3d_, false, false, true);
    }
}

LivePillarTelemetry M1TaipeiSliceEffect::livePillarTelemetry(size_t pillarIndex) const noexcept {
    if (!impl_ || pillarIndex >= impl_->livePillars.size()) {
        return LivePillarTelemetry{};
    }
    return impl_->livePillars[pillarIndex];
}

bool M1TaipeiSliceEffect::queryLiveEngineStatus(EngineKind kind, HardwareResult& outStatus) const noexcept {
    if (!impl_) return false;
    switch (kind) {
    case EngineKind::RT:     outStatus = impl_->liveRtStatus; return true;
    case EngineKind::CUDA:   outStatus = impl_->liveCudaStatus; return true;
    case EngineKind::Tensor: outStatus = impl_->liveTensorStatus; return true;
    case EngineKind::Codec:  outStatus = impl_->liveCodecStatus; return true;
    default:                 return false;
    }
}

void M1TaipeiSliceEffect::setExternalNv12Frame(const uint8_t* nv12Bytes, size_t byteCount, uint64_t frameSeq) noexcept {
    constexpr size_t kNv12Bytes = 1280u * 720u * 3u / 2u;
    if (!impl_ || !nv12Bytes || byteCount != kNv12Bytes) {
        clearExternalNv12Frame();
        return;
    }
    if (!impl_->externalNv12Active || (frameSeq != 0 && frameSeq < impl_->externalNv12Seq))
        impl_->invalidateCodecFrames();
    if (!impl_->externalNv12Active || impl_->externalNv12Seq != frameSeq || impl_->externalNv12Buf.size() != kNv12Bytes) {
        impl_->externalNv12Buf.assign(nv12Bytes, nv12Bytes + kNv12Bytes);
        impl_->externalNv12Seq = (frameSeq == 0ULL) ? (impl_->externalNv12Seq + 1ULL) : frameSeq;
    }
    impl_->externalNv12Active = true;
}

void M1TaipeiSliceEffect::clearExternalNv12Frame() noexcept {
    if (!impl_) return;
    if (impl_->externalNv12Active) impl_->invalidateCodecFrames();
    impl_->externalNv12Active = false;
    impl_->externalNv12Seq = 0;
    impl_->externalNv12Buf.clear();
}

bool M1TaipeiSliceEffect::hasExternalMediaFrame() const noexcept {
    return impl_ && impl_->externalNv12Active;
}

void M1TaipeiSliceEffect::Impl::convertExternalNv12ToRgba8(std::vector<uint8_t>& outRgba) const noexcept {
    constexpr uint32_t W = 1280u;
    constexpr uint32_t H = 720u;
    constexpr size_t kNv12Bytes = static_cast<size_t>(W) * H * 3u / 2u;
    outRgba.resize(static_cast<size_t>(W) * H * 4u, 0u);
    if (externalNv12Buf.size() != kNv12Bytes) {
        return;
    }
    const uint8_t* yPlane  = externalNv12Buf.data();
    const uint8_t* uvPlane = externalNv12Buf.data() + static_cast<size_t>(W) * H;
    for (uint32_t y = 0; y < H; ++y) {
        const uint8_t* yRow  = yPlane  + static_cast<size_t>(y) * W;
        const uint8_t* uvRow = uvPlane + static_cast<size_t>(y / 2u) * W;
        uint8_t* dstRow = outRgba.data() + static_cast<size_t>(y) * W * 4u;
        for (uint32_t x = 0; x < W; ++x) {
            const int c = std::max(0, static_cast<int>(yRow[x]) - 16) * 298;
            const int d = static_cast<int>(uvRow[(x & ~1u) + 0u]) - 128;
            const int e = static_cast<int>(uvRow[(x & ~1u) + 1u]) - 128;
            const int r = (c + 459 * e + 128) >> 8;
            const int g = (c - 55 * d - 136 * e + 128) >> 8;
            const int b = (c + 541 * d + 128) >> 8;
            dstRow[x * 4u + 0u] = static_cast<uint8_t>(std::clamp(r, 0, 255));
            dstRow[x * 4u + 1u] = static_cast<uint8_t>(std::clamp(g, 0, 255));
            dstRow[x * 4u + 2u] = static_cast<uint8_t>(std::clamp(b, 0, 255));
            dstRow[x * 4u + 3u] = 255u;
        }
    }
}

void* M1TaipeiSliceEffect::canvasCleanResourceRaw() const noexcept {
    return (impl_ && impl_->canvasClean) ? impl_->canvasClean.Get() : nullptr;
}

uint32_t M1TaipeiSliceEffect::canvasWidth() const noexcept {
    return impl_ ? impl_->canvasW : 0u;
}

uint32_t M1TaipeiSliceEffect::canvasHeight() const noexcept {
    return impl_ ? impl_->canvasH : 0u;
}

uint32_t M1TaipeiSliceEffect::lastVerifiedRayHits() const noexcept {
    return impl_ ? impl_->lastVerifiedHits : 0u;
}

NeuralRenderingStats M1TaipeiSliceEffect::neuralRenderingStats() const {
    return impl_ && impl_->neural ? impl_->neural->stats() : NeuralRenderingStats{};
}

FlowSmokeStats M1TaipeiSliceEffect::physxSmokeStats() const {
    return impl_ && impl_->smoke ? impl_->smoke->stats() : FlowSmokeStats{};
}

bool M1TaipeiSliceEffect::canAccumulateExplore() const noexcept {
    return !disableRT_ && activeSpec_.allowDxr && impl_ && impl_->trilogyMesh &&
           impl_->trilogyMesh->rayTracingAvailable();
}

RendererFeatureState M1TaipeiSliceEffect::pathTracingState() const noexcept {
    return impl_ && impl_->trilogyMesh ? impl_->trilogyMesh->pathTracingState() : RendererFeatureState::Unavailable;
}

RendererFeatureState M1TaipeiSliceEffect::dlssState() const noexcept {
    if (!impl_) return RendererFeatureState::Unavailable;
    const auto state = impl_->dlss.state();
    // DLSS is evaluated to keep its history warm, but the solo presents the
    // shared spatial resolve, so do not claim reconstructed output is shown.
    return impl_->soloDlssPrepared && state == RendererFeatureState::Active ? RendererFeatureState::Idle : state;
}
RendererFeatureState M1TaipeiSliceEffect::rayReconstructionState() const noexcept {
    return impl_ ? impl_->dlss.rayReconstructionState() : RendererFeatureState::Unavailable;
}
BenchmarkReason M1TaipeiSliceEffect::dlssBenchmarkAvailability() const noexcept {
    return impl_ ? impl_->dlss.benchmarkAvailability() : BenchmarkReason::DlssInitFailed;
}
uint32_t M1TaipeiSliceEffect::dlssInputWidth() const noexcept {
    return dlssState() == RendererFeatureState::Active ? impl_->dlss.width() : 0;
}
uint32_t M1TaipeiSliceEffect::dlssInputHeight() const noexcept {
    return dlssState() == RendererFeatureState::Active ? impl_->dlss.height() : 0;
}
FlockFocus M1TaipeiSliceEffect::flockFocus() const noexcept {
    return impl_ && impl_->trilogyMesh ? impl_->trilogyMesh->flockFocus() : FlockFocus{};
}

uint32_t M1TaipeiSliceEffect::birdCount() const noexcept {
    return impl_ && impl_->trilogyMesh ? impl_->trilogyMesh->birdCount() : 0u;
}
BakedClothInfo M1TaipeiSliceEffect::bakedCloth() const noexcept {
    return impl_ && impl_->trilogyMesh ? impl_->trilogyMesh->bakedCloth() : BakedClothInfo{};
}
const std::vector<CityCollisionBox>& M1TaipeiSliceEffect::cityCollision(uint32_t* act) const noexcept {
    static const std::vector<CityCollisionBox> none;
    if (impl_ && impl_->trilogyMesh) return impl_->trilogyMesh->cityCollision(act);
    if (act) *act = UINT32_MAX;
    return none;
}
std::vector<CityCollisionBox> M1TaipeiSliceEffect::buildCityCollision(uint32_t act) {
    return impl_ && impl_->trilogyMesh ? impl_->trilogyMesh->buildCityCollision(act) : std::vector<CityCollisionBox>{};
}
uint32_t M1TaipeiSliceEffect::workoutBirdCapacity() const noexcept {
    return impl_ && impl_->trilogyMesh ? impl_->trilogyMesh->workoutBirdCapacity() : 0u;
}
bool M1TaipeiSliceEffect::reserveWorkoutBirds(uint32_t birds) {
    return impl_ && impl_->trilogyMesh && impl_->trilogyMesh->reserveWorkoutBirds(birds);
}

uint32_t M1TaipeiSliceEffect::activeDenoiseMode() const noexcept {
    return (impl_ && impl_->trilogyMesh) ? impl_->trilogyMesh->activeDenoiseMode() : 0u;
}

bool M1TaipeiSliceEffect::hasAllAuthoredSceneAssets() const noexcept {
    return impl_ && impl_->trilogyMesh && impl_->trilogyMesh->hasAllAuthoredSceneAssets();
}

CityDrawStats M1TaipeiSliceEffect::lastCityDrawStats() const noexcept {
    return impl_ && impl_->trilogyMesh ? impl_->trilogyMesh->lastCityDrawStats() : CityDrawStats{};
}

GpuM1SceneConstants M1TaipeiSliceEffect::Impl::buildSceneConstants(
    const FrameContext& ctx,
    M1CameraState& outCam) const noexcept {
    const int64_t riverSample = trilogyMesh ? shanghaiRiverSample(visualMode, ctx) : -1;
    outCam = riverSample >= 0
        ? evaluateShanghaiRiverCamera(riverSample, ctx.sampleRate, ctx.reducedFlash, ctx.motionScale)
        : evaluateShowCamera(visualMode, ctx.samplePosition, ctx.sampleRate, ctx.moodIrisAngle, ctx.reducedFlash, ctx.motionScale);
    const float wCam = std::clamp(ctx.interactive.blendWeight, 0.0f, 1.0f);
    outCam.focusWeight *= 1.0f - wCam;
    outCam.anamorphicWeight *= 1.0f - wCam;
    if (wCam > 1e-4f) {
        if (wCam >= 0.9999f) {
            std::memcpy(outCam.eye, ctx.interactive.eye, sizeof(outCam.eye));
            std::memcpy(outCam.target, ctx.interactive.target, sizeof(outCam.target));
            std::memcpy(outCam.up, ctx.interactive.up, sizeof(outCam.up));
            normalize3(outCam.up);
            outCam.fovYRadians = ctx.interactive.fovYRadians;
        } else {
            float filmFwd[3] = {
                outCam.target[0] - outCam.eye[0],
                outCam.target[1] - outCam.eye[1],
                outCam.target[2] - outCam.eye[2]};
            const float filmDist = std::max(0.25f, std::sqrt(
                filmFwd[0] * filmFwd[0] + filmFwd[1] * filmFwd[1] + filmFwd[2] * filmFwd[2]));
            normalize3(filmFwd);

            float expFwd[3] = {
                ctx.interactive.target[0] - ctx.interactive.eye[0],
                ctx.interactive.target[1] - ctx.interactive.eye[1],
                ctx.interactive.target[2] - ctx.interactive.eye[2]};
            const float expDist = std::max(0.25f, std::sqrt(
                expFwd[0] * expFwd[0] + expFwd[1] * expFwd[1] + expFwd[2] * expFwd[2]));
            normalize3(expFwd);

            float blendFwd[3] = {
                filmFwd[0] + (expFwd[0] - filmFwd[0]) * wCam,
                filmFwd[1] + (expFwd[1] - filmFwd[1]) * wCam,
                filmFwd[2] + (expFwd[2] - filmFwd[2]) * wCam};
            if (blendFwd[0] * blendFwd[0] + blendFwd[1] * blendFwd[1] + blendFwd[2] * blendFwd[2] < 1e-4f) {
                float side[3]{};
                cross3(outCam.up, filmFwd, side);
                normalize3(side);
                blendFwd[0] += side[0] * 0.25f;
                blendFwd[1] += side[1] * 0.25f;
                blendFwd[2] += side[2] * 0.25f;
            }
            normalize3(blendFwd);
            const float blendDist = filmDist + (expDist - filmDist) * wCam;
            for (int c = 0; c < 3; ++c) {
                outCam.eye[c] = outCam.eye[c] + (ctx.interactive.eye[c] - outCam.eye[c]) * wCam;
                outCam.target[c] = outCam.eye[c] + blendFwd[c] * blendDist;
                outCam.up[c] = outCam.up[c] + (ctx.interactive.up[c] - outCam.up[c]) * wCam;
            }
            normalize3(outCam.up);
            outCam.fovYRadians = outCam.fovYRadians + (ctx.interactive.fovYRadians - outCam.fovYRadians) * wCam;
        }
    }
    const float exactTimeSec = static_cast<float>(
        static_cast<double>(ctx.samplePosition) / static_cast<double>(std::max<int32_t>(1, ctx.sampleRate)));

    uint32_t flags = (ctx.edition == Edition::Midnight) ? 1u : 0u;
    if (visualMode == ShowVisualMode::M2Trilogy180s) {
        flags |= 2u | (std::min(2u, static_cast<uint32_t>(ctx.samplePosition / 2880000)) << 2u);
    } else if (visualMode == ShowVisualMode::SoloCUDA ||
               (visualMode == ShowVisualMode::FullFilm360s && exactTimeSec >= 195.0f && exactTimeSec < 245.0f)) {
        flags |= 16u;
    } else if (visualMode != ShowVisualMode::M1Slice60s && visualMode != ShowVisualMode::LegacyM0) {
        flags |= 32u;
    }

    GpuM1SceneConstants sc{};
    std::memcpy(sc.camEye, outCam.eye, sizeof(sc.camEye));
    sc.fovY = outCam.fovYRadians;
    sc.aspect = 16.0f / 9.0f;
    buildCameraBasis(outCam, sc.camForward, sc.camRight, sc.camUp);
    sc.filmTime = exactTimeSec;
    sc.revealOpen01 = outCam.revealOpen01;
    sc.canvasWidth = canvasW;
    sc.canvasHeight = canvasH;
    sc.sceneFlags = flags | (effectiveEffectsDetail(ctx) << 8u);
    sc.emissivePulse = outCam.emissivePulse;
    sc.moodIntensity = ctx.moodIntensity;
    sc.shotIndex = (outCam.shotIndex & 0xFFu) | (meshSlices[4].baseIndex << 8u);
    sc.deterministicSeed = static_cast<uint32_t>(ctx.randomSeed & 0xFFFFFFFFULL);
    for (uint32_t m = 0; m < 4u; ++m) {
        sc.meshBaseIndices[m] = meshSlices[m].baseIndex;
    }
    return sc;
}

void M1TaipeiSliceEffect::Impl::recordBloomAndCompositeToTarget(
    ID3D12GraphicsCommandList* cmd,
    const FrameContext& ctx,
    const M1CameraState& cam,
    const ActGrade& grade,
    ID3D12Resource* targetCanvas,
    uint32_t targetRtvIndex,
    D3D12Context* timestampCtx,
    bool allowCaDefocusFade) {
    cmd->SetGraphicsRootSignature(gfxRootSig.Get());
    cmd->IASetPrimitiveTopology(D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST);

    // Pass 2: Six-Level Karis 13-Tap Downsample + Weighted 9-Tap Tent HDR Bloom
    cmd->SetPipelineState(psoBloomDown.Get());
    const uint32_t bloomCount = std::clamp(canvasBloomCount, 1u, kNumBloomMips);
    const float prefilterGain = bloomPrefilterGainM(bloomCount);
    for (uint32_t m = 0; m < bloomCount; ++m) {
        const uint32_t srcW = (m == 0) ? canvasW : bloomW[m - 1];
        const uint32_t srcH = (m == 0) ? canvasH : bloomH[m - 1];
        transitionResource(cmd, bloomMips[m].Get(), D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE, D3D12_RESOURCE_STATE_RENDER_TARGET);

        const D3D12_CPU_DESCRIPTOR_HANDLE rtv = rtvAt(bloomRtvIndex(m));
        D3D12_VIEWPORT vp{0.0f, 0.0f, static_cast<float>(bloomW[m]), static_cast<float>(bloomH[m]), 0.0f, 1.0f};
        D3D12_RECT scis{0, 0, static_cast<LONG>(bloomW[m]), static_cast<LONG>(bloomH[m])};
        cmd->RSSetViewports(1, &vp);
        cmd->RSSetScissorRects(1, &scis);
        cmd->OMSetRenderTargets(1, &rtv, FALSE, nullptr);

        const auto pc = makeM1BloomDownConstants(srcW, srcH, m, prefilterGain);
        cmd->SetGraphicsRoot32BitConstants(0, sizeof(GpuM1PostConstants) / 4, &pc, 0);
        cmd->SetGraphicsRootDescriptorTable(1, srvGpuAt(25u + m)); // [25]=sceneHdr, [26..30]=bloom[0..4]
        cmd->DrawInstanced(3, 1, 0, 0);

        transitionResource(cmd, bloomMips[m].Get(), D3D12_RESOURCE_STATE_RENDER_TARGET, D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE);
    }

    cmd->SetPipelineState(psoBloomUpAdditive.Get());
    for (int m = static_cast<int>(bloomCount) - 2; m >= 0; --m) {
        const uint32_t dstIdx = static_cast<uint32_t>(m);
        const uint32_t srcIdx = dstIdx + 1u;
        transitionResource(cmd, bloomMips[dstIdx].Get(), D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE, D3D12_RESOURCE_STATE_RENDER_TARGET);

        const D3D12_CPU_DESCRIPTOR_HANDLE rtv = rtvAt(bloomRtvIndex(dstIdx));
        D3D12_VIEWPORT vp{0.0f, 0.0f, static_cast<float>(bloomW[dstIdx]), static_cast<float>(bloomH[dstIdx]), 0.0f, 1.0f};
        D3D12_RECT scis{0, 0, static_cast<LONG>(bloomW[dstIdx]), static_cast<LONG>(bloomH[dstIdx])};
        cmd->RSSetViewports(1, &vp);
        cmd->RSSetScissorRects(1, &scis);
        cmd->OMSetRenderTargets(1, &rtv, FALSE, nullptr);

        const auto pc = makeM1BloomUpConstants(bloomW[srcIdx], bloomH[srcIdx], srcIdx);
        cmd->SetGraphicsRoot32BitConstants(0, sizeof(GpuM1PostConstants) / 4, &pc, 0);
        cmd->SetGraphicsRootDescriptorTable(1, srvGpuAt(26u + srcIdx)); // [27..31]=bloom[1..5]
        cmd->DrawInstanced(3, 1, 0, 0);

        transitionResource(cmd, bloomMips[dstIdx].Get(), D3D12_RESOURCE_STATE_RENDER_TARGET, D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE);
    }

    if (timestampCtx) {
        timestampCtx->writePassTimestamp(2);
    }

    // Pass 3: Clean 16:9 Canvas Composite (Chroma-Preserving Filmic + IEC sRGB + Sample-Deterministic IGN Dither)
    transitionResource(cmd, targetCanvas, kCanvasReadState, D3D12_RESOURCE_STATE_RENDER_TARGET);
    {
        const D3D12_CPU_DESCRIPTOR_HANDLE rtvDst = rtvAt(targetRtvIndex);
        D3D12_VIEWPORT vp{0.0f, 0.0f, static_cast<float>(canvasW), static_cast<float>(canvasH), 0.0f, 1.0f};
        D3D12_RECT scis{0, 0, static_cast<LONG>(canvasW), static_cast<LONG>(canvasH)};
        cmd->RSSetViewports(1, &vp);
        cmd->RSSetScissorRects(1, &scis);
        cmd->OMSetRenderTargets(1, &rtvDst, FALSE, nullptr);

        const uint64_t sampleBucket = static_cast<uint64_t>(std::max<int64_t>(0, ctx.samplePosition) / 800LL);
        const uint32_t curAov = std::min<uint32_t>(ctx.interactive.aovMode, 7u);
        const auto ditherSeed = static_cast<uint32_t>((sampleBucket ^ ctx.randomSeed) & 0xFFFFFFFFULL);
        auto pc = makeM1CompositeConstants(canvasW, canvasH, curAov, bloomCount, ditherSeed, cam.revealOpen01, grade);
        // Bits 0..7 = AOV mode; bit8 = autofocus bokeh DoF (M2 linear scene distance), bit9 = lens ghosts + halo.
        pc.isFirstDownsample |= (ctx.qualityPreset == QualityPresetId::Lite ? 0x400u :
            (((trilogy && curAov == 0u && ctx.qualityPreset != QualityPresetId::Safe) ? 0x100u : 0u) |
             ((ctx.reducedFlash || curAov != 0u) ? 0u : 0x200u)));
        // Cross-pixel optical effects would change completed tiles as adjacent
        // tiles are rendered. Keep the pointwise film grade for this test.
        if (ctx.interactive.renderTileEnabled) pc.isFirstDownsample = ((bloomCount & 0xFu) << 12u) | 0xC00u;
        // Bit 17: fade sharp-sampled lateral CA on defocused pixels (strictly Act 0/1 exterior allowlist).
        if (allowCaDefocusFade && !ctx.interactive.renderTileEnabled && (pc.isFirstDownsample & 0x100u) != 0u) {
            pc.isFirstDownsample |= 0x20000u;
        }
        pc.focusDistance = cam.focusDistance;
        pc.focusWeight = cam.focusWeight;
        pc.anamorphicWeight = cam.anamorphicWeight;
        if (curAov == 0u &&
            (visualMode == ShowVisualMode::SoloNPU ||
             (visualMode == ShowVisualMode::FullFilm360s && ctx.filmTimeSeconds >= 150.0 && ctx.filmTimeSeconds < 195.0))) {
            pc.bloomIntensity *= 0.85f + 0.30f * std::clamp(ctx.moodBloomStrength, 0.f, 1.f);
        }

        // Lens breathes with the music: the beat envelope pumps bloom slightly and feeds the composite's
        // streak / chromatic-fringe gain. Zero in AOV modes, progressive accumulation, reduced flash and deterministic contexts.
        const bool allowAudioDrive = (curAov == 0u) && !ctx.interactive.accumulate;
        const float audioKick = (allowAudioDrive && !ctx.reducedFlash) ? std::clamp(ctx.audioReactive.beat, 0.0f, 1.0f) : 0.0f;
        pc.bloomThreshold = audioKick; // Composite reads this slot as gAudioKick (bloom passes use their own constants)
        pc.bloomIntensity *= 1.0f + 0.12f * audioKick + 0.06f * (allowAudioDrive ? std::clamp(ctx.audioReactive.low, 0.0f, 1.0f) : 0.0f);

        constexpr D3D12_RESOURCE_STATES kAllShaderRead =
            D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE | D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE;
        transitionResource(cmd, sceneDepth.Get(), D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE, kAllShaderRead);
        cmd->SetGraphicsRootSignature(compositeRootSig.Get());
        cmd->SetPipelineState(psoCompositeCanvas.Get());
        cmd->SetGraphicsRoot32BitConstants(0, sizeof(GpuM1PostConstants) / 4, &pc, 0);
        cmd->SetGraphicsRootDescriptorTable(1, srvGpuAt(19u)); // physical distance, HDR, bloom, DoF distance
        cmd->DrawInstanced(3, 1, 0, 0);
        transitionResource(cmd, sceneDepth.Get(), kAllShaderRead, D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE);
    }
    transitionResource(cmd, targetCanvas, D3D12_RESOURCE_STATE_RENDER_TARGET, kCanvasReadState);

    if (timestampCtx) {
        timestampCtx->writePassTimestamp(3);
    }
}

void M1TaipeiSliceEffect::Impl::recordScenePipelineToCanvas(
    D3D12Context& d3d,
    ID3D12GraphicsCommandList* cmd,
    const FrameContext& frame,
    const ActGrade& grade,
    bool useDxr,
    bool useCuda,
    bool useTensor,
    bool skipSharedCudaUpdate,
    bool skipSharedTensorUpdate,
    ID3D12Resource* targetCanvas,
    uint32_t targetRtvIndex,
    uint32_t slot,
    bool isCanonicalPass,
    bool recordTimestamps,
    bool compareDirectorLighting,
    bool pairedCapture,
    bool soloNeuralComparison,
    bool matchedResolve) {
    // This is before the first scene draw in the command list; the old instance
    // buffer can be retired before reserving the optional rigid-body slots.
    if (isCanonicalPass && frame.physxBodies && frame.physxBodies->count && trilogyMesh && !trilogyMesh->reservePhysxBodies())
        throw std::runtime_error("Could not reserve PhysX body instances");
    FrameContext ctx = frame;
    ctx.qualityPreset = canvasPreset;
    if (compareDirectorLighting && !isCanonicalPass) {
        // Keep the live camera (including its iris offset), geometry, audio and time registered.
        const auto& scripted = frame.scriptedDirectorComparison;
        ctx.moodIntensity = scripted.lightTension;
        ctx.moodPaletteAccent = scripted.spectralShift;
        ctx.moodBloomStrength = scripted.bloomStrength;
        ctx.moodCutAccent = scripted.cutAccent;
    }
    if (soloNeuralComparison && !isCanonicalPass) {
        // Preserve all other neural features while showing the scene without shading.
        ctx.neural.shading = false;
        if (ctx.neural.solo == NeuralSolo::Shading) ctx.neural.solo = NeuralSolo::None;
    }
    if (isCanonicalPass) {
        if (slot < kFrameSlots) {
            retireVerifySlot(slot);
        }
        readRtTimestampSlot(slot);
    }

    M1CameraState cam{};
    GpuM1SceneConstants sc = buildSceneConstants(ctx, cam);

    ID3D12DescriptorHeap* heaps[] = {srvUavHeap.Get()};
    cmd->SetDescriptorHeaps(1, heaps);

    // The A/B draw can overwrite either shared resource after canonical rendering.
    // A held sample is reusable only when its inputs and actual producer still match.
    const bool held = isCanonicalPass && ctx.interactive.accumulate && ctx.interactive.accumFrame > 0u;
    const SimulationKey tensorInput{ctx.samplePosition, ctx.sampleRate, sc.deterministicSeed, ctx.edition,
        cam.revealOpen01, sc.filmTime, useTensor && !d3d.isWarp() && liveAccel.tensorHardwareAvailable()};
    if (held)
        skipSharedTensorUpdate = tensorKey == tensorInput && livePillars[2].activeInScene &&
            livePillars[2].hardwareVerified == tensorInput.hardware;

    const bool orbital = trilogyMesh && isOrbitalCutaway(visualMode, ctx);
    const bool orbitalOnly = orbital && ctx.interactive.aovMode == 0 && !ctx.interactive.accumulate;
    // Only the city's surfaces, glass and sky sample the caustic field, and the orbital view draws none of them.
    // A benchmark keeps its fixed workload.
    const bool fieldUnused = orbital && !d3d.benchmark();
    if (isCanonicalPass) {
        tensorFieldIdle = fieldUnused;
        if (fieldUnused) livePillars[2] = {};
    }

    // 1. Update 320x180 RGBA16F Tensor Core neural caustic / spectral field (or scalar HLSL substitute)
    if (!fieldUnused && !skipSharedTensorUpdate) {
        bool uploadedHwTensor = false;
        if (tensorInput.hardware) {
            LivePillarTelemetry tTel{};
            const uint16_t* tPixels = liveAccel.evaluateTensorCausticField(
                ctx.samplePosition, ctx.sampleRate, sc.deterministicSeed, ctx.edition, cam.revealOpen01, tTel);
            if (tPixels != nullptr) {
                uint8_t* dstMapped = nullptr;
                D3D12_RANGE emptyRead{0, 0};
                const size_t srcRowBytes = static_cast<size_t>(LiveAcceleratorOrchestra::kTensorWidth) * 8u;
                const size_t tensorLastRow = static_cast<size_t>(tensorFootprint.Offset) +
                    static_cast<size_t>(LiveAcceleratorOrchestra::kTensorHeight - 1u) * tensorFootprint.Footprint.RowPitch;
                if (BOO_MAPPED_WRITE_OK(tensorUploadBuf[slot].Get(), "M1 tensor upload", tensorLastRow, srcRowBytes) &&
                    SUCCEEDED(tensorUploadBuf[slot]->Map(0, &emptyRead, reinterpret_cast<void**>(&dstMapped))) && dstMapped) {
                    const auto* srcBytes = reinterpret_cast<const uint8_t*>(tPixels);
                    for (uint32_t y = 0; y < LiveAcceleratorOrchestra::kTensorHeight; ++y) {
                        std::memcpy(
                            dstMapped + tensorFootprint.Offset + static_cast<size_t>(y) * tensorFootprint.Footprint.RowPitch,
                            srcBytes + static_cast<size_t>(y) * srcRowBytes,
                            srcRowBytes);
                    }
                    D3D12_RANGE written{0, static_cast<SIZE_T>(tensorUploadBytes)};
                    tensorUploadBuf[slot]->Unmap(0, &written);

                    transitionResource(cmd, tensorFieldTex.Get(), kTensorReadState, D3D12_RESOURCE_STATE_COPY_DEST);
                    D3D12_TEXTURE_COPY_LOCATION dstLoc{};
                    dstLoc.pResource = tensorFieldTex.Get();
                    dstLoc.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
                    dstLoc.SubresourceIndex = 0;

                    D3D12_TEXTURE_COPY_LOCATION srcLoc{};
                    srcLoc.pResource = tensorUploadBuf[slot].Get();
                    srcLoc.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;
                    srcLoc.PlacedFootprint = tensorFootprint;

                    cmd->CopyTextureRegion(&dstLoc, 0, 0, 0, &srcLoc, nullptr);
                    transitionResource(cmd, tensorFieldTex.Get(), D3D12_RESOURCE_STATE_COPY_DEST, kTensorReadState);
                    uploadedHwTensor = true;
                    if (isCanonicalPass) {
                        livePillars[2] = tTel;
                    }
                }
            }
        }
        if (!uploadedHwTensor) {
            transitionResource(cmd, tensorFieldTex.Get(), kTensorReadState, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
            GpuM1TensorSubConstants tsc{
                sc.filmTime,
                cam.revealOpen01,
                (ctx.edition == Edition::Midnight) ? 1u : 0u,
                sc.deterministicSeed};
            cmd->SetComputeRootSignature(auxComputeRootSig.Get());
            cmd->SetPipelineState(psoTensorSubCs.Get());
            cmd->SetComputeRoot32BitConstants(0, sizeof(GpuM1TensorSubConstants) / 4, &tsc, 0);
            cmd->SetComputeRootDescriptorTable(2, srvGpuAt(11u));
            cmd->Dispatch(40u, 23u, 1u);
            transitionResource(cmd, tensorFieldTex.Get(), D3D12_RESOURCE_STATE_UNORDERED_ACCESS, kTensorReadState);
            if (isCanonicalPass) {
                livePillars[2] = LivePillarTelemetry{};
                livePillars[2].status = BackendStatus::Substituted;
                livePillars[2].activeInScene = true;
                livePillars[2].hardwareVerified = false;
                livePillars[2].workloadItems = LiveAcceleratorOrchestra::kTensorWidth * LiveAcceleratorOrchestra::kTensorHeight;
                livePillars[2].workloadSteps = 1u;
            }
        }
        tensorFieldIsSubstitute = !uploadedHwTensor;
        tensorKey = tensorInput;
        tensorKey.hardware = uploadedHwTensor;
        ++tensorFieldUpdates;
    }

    // 2. Pass 1: Primary 112-instance DXR 1.1 RayQuery scene OR SM 6.0 SDF/Analytic Raster substitute
    if (isCanonicalPass && rtTsHeap) {
        cmd->EndQuery(rtTsHeap.Get(), D3D12_QUERY_TYPE_TIMESTAMP, slot * 2u);
    }

    if (isCanonicalPass) {
        orbitalViewActive = orbital;
        lastFroxelFogActive = false;
    }
    bool meshUsedRt = false;
    const bool dofActive = sceneDofDepth && ctx.interactive.aovMode == 0u &&
        ctx.qualityPreset != QualityPresetId::Lite && ctx.qualityPreset != QualityPresetId::Safe;
    bool renderedOrbital = false;
    bool motionBlurWanted = false;
    if(trilogyMesh) {
        const bool solo = ctx.playbackMode == PlaybackMode::SoloRT || ctx.playbackMode == PlaybackMode::SoloTensor ||
                          ctx.playbackMode == PlaybackMode::SoloNPU || ctx.playbackMode == PlaybackMode::SoloCUDA ||
                          visualMode == ShowVisualMode::SoloRT || visualMode == ShowVisualMode::SoloTensor ||
                          visualMode == ShowVisualMode::SoloNPU || visualMode == ShowVisualMode::SoloCUDA;
        const bool eligible = (solo || (!pairedCapture && !(ctx.showOverlay && ctx.hudMode == 2))) &&
                              ctx.interactive.aovMode == 0 && !ctx.interactive.accumulate && !orbital;
        const bool allowDlss = !d3d.benchmark() || d3d.benchmark()->mode == BenchmarkMode::DlssQuality;
        bool sr = false;
        if (isCanonicalPass) {
            const uint64_t sample = static_cast<uint64_t>(std::max<int64_t>(ctx.samplePosition, 0));
            const uint32_t rate = static_cast<uint32_t>(std::max(1, ctx.sampleRate));
            const uint32_t spatialSample = solo ? 1u + static_cast<uint32_t>(((sample / rate) * 60u +
                ((sample % rate) * 60u) / rate) % 1024u) : 0u;
            sr = dlss.prepare(d3d, cmd, ctx.dlssMode, eligible && allowDlss, ctx.rayReconstruction && !solo,
                useDxr && trilogyMesh->rrGuidesReady(), sceneHdr.Get(), sceneDepth.Get(),
                dofActive ? sceneDofDepth.Get() : nullptr, spatialSample);
            soloDlssPrepared = solo && sr;
        } else if (solo) {
            sr = soloDlssPrepared;
        }
        if (orbitalOnly) {
            trilogyMesh->recordOrbital(cmd,ctx,sceneHdr.Get(),sceneDepth.Get(),canvasW,canvasH,slot,isCanonicalPass);
            renderedOrbital = true;
        } else {
            if (sr && !trilogyMesh->resize(dlss.width(), dlss.height())) {
                dlss.rejectInputSize();
                soloDlssPrepared = false;
                sr = false;
            }
            const uint32_t width = sr ? dlss.width() : canvasW;
            const uint32_t height = sr ? dlss.height() : canvasH;
            if (!sr && !trilogyMesh->resize(width,height)) throw std::runtime_error("Mesh render target resize failed");
            const bool frameGeneration = isCanonicalPass && slot != kHeadlessSlot && eligible && !ctx.paused && !ctx.seeking &&
                d3d.frameGenerationInputsNeeded();
            const float zeroJitter[2]{};
            const auto& gsw = trilogyMesh->graphicsFeatureSwitches();
            // The film camera only: not a walk around the city, a comparison view, or Reduced Motion.
            motionBlurWanted = !gsw.noMotionBlur && isCanonicalPass && eligible && !solo && !d3d.benchmark() &&
                !ctx.interactive.exploreActive && !ctx.interactive.renderTileEnabled &&
                !ctx.reducedFlash && ctx.motionScale > 0.99f &&
                ctx.qualityPreset != QualityPresetId::Lite && ctx.qualityPreset != QualityPresetId::Safe;
            // Zero jitter asks for motion vectors without moving the picture.
            const float* jitter = sr ? dlss.jitter() : (frameGeneration || motionBlurWanted ? zeroJitter : nullptr);
            const bool isPtBenchmark = d3d.benchmark() && d3d.benchmark()->mode == BenchmarkMode::PathTracing;
            const float filmTimeSec = static_cast<float>(double(ctx.samplePosition) / std::max(ctx.sampleRate, 1));
            const bool inFogWindow = (visualMode == ShowVisualMode::FullFilm360s) && !orbital &&
                (filmTimeSec < 45.0f || shanghaiRiverSample(visualMode, ctx) >= 0 ||
                 (filmTimeSec >= 245.0f && filmTimeSec < 275.0f) ||
                 isCrownOrbitWindow(visualMode, filmTimeSec));
            bool allowFroxelFog = false;
            if (useDxr && inFogWindow && !gsw.noFroxelFog && !isPtBenchmark &&
                ctx.interactive.aovMode == 0u && !ctx.interactive.renderTileEnabled && !ctx.interactive.accumulate &&
                FroxelFogPass::adapterAdmitted(d3d, ctx.qualityPreset, gsw.forceFroxelFog)) {
                if (!froxelFog) froxelFog = std::make_unique<FroxelFogPass>(d3d);
                allowFroxelFog = froxelFog->prepare(
                    activeSpecForParticles.softVramLimitBytes, sceneHdr.Get(), sceneDepth.Get(), canvasGeneration);
            }
            bool froxelFogActive = false;
            FroxelFogFrameParams fogParams{};
            meshUsedRt = trilogyMesh->record(cmd,ctx,cam,sr ? dlss.color() : sceneHdr.Get(),sr ? dlss.distance() : sceneDepth.Get(),
                dofActive ? (sr ? dlss.dofDistance() : sceneDofDepth.Get()) : nullptr, srvGpuAt(7u).ptr,width,height,slot,useDxr,isCanonicalPass,compareDirectorLighting || matchedResolve || solo,jitter,sr && dlss.renderNoisyRays(),sr,
                d3d.integratedAdapter() && tensorFieldIsSubstitute, allowFroxelFog, &froxelFogActive, &fogParams);
            // Both views use the same spatial resolve throughout a solo. Keep evaluating
            // DLSS on canonical frames so its feature and temporal history stay warm.
            if (sr) dlss.resolve(cmd,*trilogyMesh,static_cast<float>(ctx.dtSeconds), solo, isCanonicalPass);
            if (froxelFogActive && froxelFog && trilogyMesh->tlasGpuVa() != 0ull) {
                fogParams.canvasW = canvasW;
                fogParams.canvasH = canvasH;
                if (recordTimestamps) d3d.writePassTimestamp(5u);
                const bool ran = froxelFog->record(
                    cmd, fogParams, slot, !isCanonicalPass,
                    trilogyMesh->tlasGpuVa(), trilogyMesh->cityLightsGpuVa(), trilogyMesh->cityLightCellsGpuVa());
                if (recordTimestamps) d3d.writePassTimestamp(6u);
                if (isCanonicalPass) lastFroxelFogActive = ran;
            } else if (isCanonicalPass) {
                lastFroxelFogActive = false;
            }
            if (frameGeneration) d3d.setFrameGenerationScene(cam,trilogyMesh->dlssDepthResource(),trilogyMesh->dlssMotionResource(),
                width,height,jitter,trilogyMesh->dlssHistoryReset());
        }
        ID3D12DescriptorHeap* m1Heaps[] = {srvUavHeap.Get()};
        cmd->SetDescriptorHeaps(1, m1Heaps);
    } else {
    const bool canAttemptDxr = dxrPipelineReady && !dxrQuarantined && !d3d.isWarp() && useDxr;
    ComPtr<ID3D12GraphicsCommandList4> cmd4;
    bool dispatchedDxr = false;
    if (canAttemptDxr && SUCCEEDED(cmd->QueryInterface(IID_PPV_ARGS(&cmd4))) && cmd4) {
        bool tlasReadyForPass = !isCanonicalPass;
        if (isCanonicalPass) {
            const size_t sliceOffset = static_cast<size_t>(slot) * kNumTlasInstances * sizeof(D3D12_RAYTRACING_INSTANCE_DESC);
            uint8_t* mappedInst = nullptr;
            D3D12_RANGE emptyRead{0, 0};
            if (BOO_MAPPED_WRITE_OK(tlasInstanceUpload.Get(), "M1 TLAS instances", sliceOffset,
                                    kNumTlasInstances * sizeof(D3D12_RAYTRACING_INSTANCE_DESC)) &&
                SUCCEEDED(tlasInstanceUpload->Map(0, &emptyRead, reinterpret_cast<void**>(&mappedInst))) && mappedInst) {
                std::array<D3D12_GPU_VIRTUAL_ADDRESS, kNumBlasMeshes> blasVas{};
                for (uint32_t m = 0; m < kNumBlasMeshes; ++m) {
                    blasVas[m] = blasResults[m]->GetGPUVirtualAddress();
                }
                populateTaipei96Instances(
                    reinterpret_cast<D3D12_RAYTRACING_INSTANCE_DESC*>(mappedInst + sliceOffset),
                    blasVas,
                    sc.filmTime,
                    cam.revealOpen01);
                D3D12_RANGE written{sliceOffset, sliceOffset + kNumTlasInstances * sizeof(D3D12_RAYTRACING_INSTANCE_DESC)};
                tlasInstanceUpload->Unmap(0, &written);

                D3D12_BUILD_RAYTRACING_ACCELERATION_STRUCTURE_DESC buildTlas{};
                buildTlas.Inputs.Type = D3D12_RAYTRACING_ACCELERATION_STRUCTURE_TYPE_TOP_LEVEL;
                buildTlas.Inputs.Flags = D3D12_RAYTRACING_ACCELERATION_STRUCTURE_BUILD_FLAG_PREFER_FAST_BUILD;
                buildTlas.Inputs.NumDescs = kNumTlasInstances;
                buildTlas.Inputs.DescsLayout = D3D12_ELEMENTS_LAYOUT_ARRAY;
                buildTlas.Inputs.InstanceDescs = tlasInstanceUpload->GetGPUVirtualAddress() + sliceOffset;
                buildTlas.ScratchAccelerationStructureData = tlasScratch->GetGPUVirtualAddress();
                buildTlas.DestAccelerationStructureData = tlasResult->GetGPUVirtualAddress();

                D3D12_RESOURCE_BARRIER beforeBuild[2]{};
                beforeBuild[0].Type = D3D12_RESOURCE_BARRIER_TYPE_UAV;
                beforeBuild[0].UAV.pResource = tlasResult.Get();
                beforeBuild[1].Type = D3D12_RESOURCE_BARRIER_TYPE_UAV;
                beforeBuild[1].UAV.pResource = tlasScratch.Get();
                cmd4->ResourceBarrier(2, beforeBuild);
                cmd4->BuildRaytracingAccelerationStructure(&buildTlas, 0, nullptr);

                D3D12_RESOURCE_BARRIER tlasUav{};
                tlasUav.Type = D3D12_RESOURCE_BARRIER_TYPE_UAV;
                tlasUav.UAV.pResource = tlasResult.Get();
                cmd4->ResourceBarrier(1, &tlasUav);
                tlasReadyForPass = true;
            }
        }

        if (tlasReadyForPass) {
            const uint32_t verSlot = (slot < kFrameSlots) ? slot : 0u;
            const uint32_t seq = isCanonicalPass ? (++nextDxrSeq) : 0u;
            sc.expectSeq = seq;

            if (isCanonicalPass) {
                cmd4->CopyBufferRegion(dxrVerifyUav[verSlot].Get(), 0, zeroUploadBuf.Get(), 0, 8);
                transitionResource(cmd4.Get(), dxrVerifyUav[verSlot].Get(), D3D12_RESOURCE_STATE_COPY_DEST, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
            }
            transitionResource(cmd4.Get(), sceneHdr.Get(), D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
            transitionResource(cmd4.Get(), sceneDepth.Get(), D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);

            cmd4->SetComputeRootSignature(dxrRootSig.Get());
            cmd4->SetComputeRoot32BitConstants(0, sizeof(GpuM1SceneConstants) / 4, &sc, 0);
            cmd4->SetComputeRootShaderResourceView(1, tlasResult->GetGPUVirtualAddress());
            cmd4->SetComputeRootShaderResourceView(2, blasVbUpload->GetGPUVirtualAddress());
            cmd4->SetComputeRootShaderResourceView(3, blasIbUpload->GetGPUVirtualAddress());
            cmd4->SetComputeRootUnorderedAccessView(
                4, isCanonicalPass ? dxrVerifyUav[verSlot]->GetGPUVirtualAddress() : abVerifyUav->GetGPUVirtualAddress());
            cmd4->SetComputeRootDescriptorTable(5, srvGpuAt(7u)); // t3 = tensorFieldTex
            cmd4->SetComputeRootDescriptorTable(6, srvGpuAt(0u)); // u1..u2 = sceneHdr, sceneDepth
            cmd4->SetPipelineState(psoDxrScene.Get());
            cmd4->Dispatch((canvasW + 7u) / 8u, (canvasH + 7u) / 8u, 1u);

            transitionResource(cmd4.Get(), sceneHdr.Get(), D3D12_RESOURCE_STATE_UNORDERED_ACCESS, D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE);
            transitionResource(cmd4.Get(), sceneDepth.Get(), D3D12_RESOURCE_STATE_UNORDERED_ACCESS, D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE);

            if (isCanonicalPass) {
                transitionResource(cmd4.Get(), dxrVerifyUav[verSlot].Get(), D3D12_RESOURCE_STATE_UNORDERED_ACCESS, D3D12_RESOURCE_STATE_COPY_SOURCE);
                cmd4->CopyBufferRegion(dxrVerifyReadback[verSlot].Get(), 0, dxrVerifyUav[verSlot].Get(), 0, 8);
                transitionResource(cmd4.Get(), dxrVerifyUav[verSlot].Get(), D3D12_RESOURCE_STATE_COPY_SOURCE, D3D12_RESOURCE_STATE_COPY_DEST);
                slotPending[verSlot] = PendingVerifySlot{true, dxrGeneration, seq};
            }
            dispatchedDxr = true;
        }
    }

    if (!dispatchedDxr) {
        if (isCanonicalPass) {
            ++dxrGeneration;
            dxrVerified = false;
        }

        transitionResource(cmd, sceneHdr.Get(), D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE, D3D12_RESOURCE_STATE_RENDER_TARGET);
        transitionResource(cmd, sceneDepth.Get(), D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE, D3D12_RESOURCE_STATE_RENDER_TARGET);
        D3D12_CPU_DESCRIPTOR_HANDLE rtv0 = rtvAt(0u);
        D3D12_VIEWPORT vp{0.0f, 0.0f, static_cast<float>(canvasW), static_cast<float>(canvasH), 0.0f, 1.0f};
        D3D12_RECT scis{0, 0, static_cast<LONG>(canvasW), static_cast<LONG>(canvasH)};
        cmd->RSSetViewports(1, &vp);
        cmd->RSSetScissorRects(1, &scis);
        cmd->OMSetRenderTargets(2, &rtv0, TRUE, nullptr);
        cmd->SetGraphicsRootSignature(gfxRootSig.Get());
        cmd->SetGraphicsRoot32BitConstants(0, sizeof(GpuM1SceneConstants) / 4, &sc, 0);
        cmd->SetGraphicsRootDescriptorTable(1, srvGpuAt(7u)); // t0 = tensorFieldTex
        cmd->SetPipelineState(psoRasterScene.Get());
        cmd->IASetPrimitiveTopology(D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
        cmd->DrawInstanced(3, 1, 0, 0);
        transitionResource(cmd, sceneHdr.Get(), D3D12_RESOURCE_STATE_RENDER_TARGET, D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE);
        transitionResource(cmd, sceneDepth.Get(), D3D12_RESOURCE_STATE_RENDER_TARGET, D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE);
    }

    } // legacy M1 primary scene
    // Screen-space orbital and legacy scenes have no optical surfaces: copy physical distance.
    if (dofActive && (renderedOrbital || !trilogyMesh)) {
        transitionResource(cmd, sceneDepth.Get(), D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE, D3D12_RESOURCE_STATE_COPY_SOURCE);
        transitionResource(cmd, sceneDofDepth.Get(), D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE, D3D12_RESOURCE_STATE_COPY_DEST);
        cmd->CopyResource(sceneDofDepth.Get(), sceneDepth.Get());
        transitionResource(cmd, sceneDofDepth.Get(), D3D12_RESOURCE_STATE_COPY_DEST, D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE);
        transitionResource(cmd, sceneDepth.Get(), D3D12_RESOURCE_STATE_COPY_SOURCE, D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE);
    }
    if (isCanonicalPass && rtTsHeap && rtTsReadback) {
        cmd->EndQuery(rtTsHeap.Get(), D3D12_QUERY_TYPE_TIMESTAMP, slot * 2u + 1u);
        cmd->ResolveQueryData(
            rtTsHeap.Get(), D3D12_QUERY_TYPE_TIMESTAMP,
            slot * 2u, 2u, rtTsReadback.Get(), static_cast<UINT64>(slot) * 16ULL);
        rtTsSlotValid[slot] = true;
    }

    // 3. Pass 1.5: Live 3D Particle Simulation (65.5K..262.1K x 16-substep CUDA PTX vs 8.2K x 2-step HLSL) + Soft-Depth HDR Shading
    uint32_t reqCudaParticles = LiveAcceleratorOrchestra::kCudaParticleCount;
    uint32_t reqCudaMode = 0u;
    resolveCudaSimParams(ctx.samplePosition, ctx.sampleRate, activeSpecForParticles, reqCudaParticles, reqCudaMode);
    if (effectiveEffectsDetail(ctx) == 2u && reqCudaMode == 0u) {
        reqCudaParticles = std::clamp(activeSpecForParticles.particleBudget,
                                      LiveAcceleratorOrchestra::kCudaParticleCount,
                                      LiveAcceleratorOrchestra::kMaxCudaParticleCount);
    }

    reqCudaParticles = (std::min)(reqCudaParticles, particleCapacity);
    const uint32_t subParticleCount = substituteParticleCount();
    const bool drawParticles = !ctx.interactive.renderTileEnabled && ctx.interactive.aovMode == 0u &&
        !orbital && shanghaiRiverSample(visualMode, ctx) < 0;
    // Rotor wash reads a particle velocity per strand. Keep its simulation, and
    // preserve the fixed benchmark workload even on frames without a draw.
    const bool simulateParticles = drawParticles || d3d.benchmark();
    if (isCanonicalPass) {
        particleDrawIdle = !simulateParticles;
        if (particleDrawIdle) livePillars[1] = {};
    }
    const bool hardwareParticles = useCuda && !d3d.isWarp() && liveAccel.cudaHardwareAvailable();
    const SimulationKey particleInput{ctx.samplePosition, ctx.sampleRate, sc.deterministicSeed, ctx.edition,
        cam.revealOpen01, sc.filmTime, hardwareParticles, hardwareParticles ? reqCudaParticles : subParticleCount, reqCudaMode};
    if (held)
        skipSharedCudaUpdate = particleKey == particleInput && livePillars[1].activeInScene &&
            livePillars[1].hardwareVerified == particleInput.hardware;
    uint32_t activeParticleCount = subParticleCount;
    if (simulateParticles && !skipSharedCudaUpdate) {
        bool uploadedHwParticles = false;
        if (hardwareParticles) {
            LivePillarTelemetry cTel{};
            const LiveParticleState* pStates = liveAccel.simulateCudaParticles(
                ctx.samplePosition, ctx.sampleRate, sc.deterministicSeed, ctx.edition, cam.revealOpen01, cTel,
                reqCudaParticles, reqCudaMode);
            if (pStates != nullptr) {
                void* dstMapped = nullptr;
                D3D12_RANGE emptyRead{0, 0};
                const size_t byteCount = static_cast<size_t>(reqCudaParticles) * sizeof(LiveParticleState);
                if (BOO_MAPPED_WRITE_OK(particleUploadBuf[slot].Get(), "M1 particle upload", 0, byteCount) &&
                    SUCCEEDED(particleUploadBuf[slot]->Map(0, &emptyRead, &dstMapped)) && dstMapped) {
                    std::memcpy(dstMapped, pStates, byteCount);
                    D3D12_RANGE written{0, byteCount};
                    particleUploadBuf[slot]->Unmap(0, &written);

                    transitionResource(cmd, particleGpuBuf.Get(), D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE, D3D12_RESOURCE_STATE_COPY_DEST);
                    cmd->CopyBufferRegion(particleGpuBuf.Get(), 0, particleUploadBuf[slot].Get(), 0, byteCount);
                    transitionResource(cmd, particleGpuBuf.Get(), D3D12_RESOURCE_STATE_COPY_DEST, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE);

                    activeParticleCount = reqCudaParticles;
                    particleBufferIsSubstitute = false;
                    uploadedHwParticles = true;
                    if (isCanonicalPass) {
                        livePillars[1] = cTel;
                    }
                }
            }
        }
        if (!uploadedHwParticles) {
            transitionResource(cmd, particleGpuBuf.Get(), D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
            cmd->SetComputeRootSignature(auxComputeRootSig.Get());
            cmd->SetPipelineState(psoParticlesSubCs.Get());
            cmd->SetComputeRoot32BitConstants(0, sizeof(GpuM1SceneConstants) / 4, &sc, 0);
            cmd->SetComputeRootDescriptorTable(2, srvGpuAt(13u));
            cmd->Dispatch((subParticleCount + 63u) / 64u, 1u, 1u);
            transitionResource(cmd, particleGpuBuf.Get(), D3D12_RESOURCE_STATE_UNORDERED_ACCESS, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE);
            activeParticleCount = subParticleCount;
            particleBufferIsSubstitute = true;
            if (isCanonicalPass) {
                livePillars[1] = LivePillarTelemetry{};
                livePillars[1].status = BackendStatus::Substituted;
                livePillars[1].activeInScene = true;
                livePillars[1].hardwareVerified = false;
                livePillars[1].workloadItems = subParticleCount;
                livePillars[1].workloadSteps = LiveAcceleratorOrchestra::kSubSubsteps;
            }
        }
        particleBufferCount = activeParticleCount;
        particleKey = particleInput;
        particleKey.hardware = uploadedHwParticles;
        particleKey.count = activeParticleCount;
    } else {
        activeParticleCount = particleBufferCount;
    }
    // This describes the buffer actually drawn, including a reused buffer and
    // the non-canonical CUDA comparison pass (whose telemetry stays canonical).
    if (particleBufferIsSubstitute) sc.sceneFlags |= 1024u;

    if (drawParticles) {
        transitionResource(cmd, sceneHdr.Get(), D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE, D3D12_RESOURCE_STATE_RENDER_TARGET);
        D3D12_CPU_DESCRIPTOR_HANDLE rtvHdr = rtvAt(0u);
        D3D12_VIEWPORT vp{0.0f, 0.0f, static_cast<float>(canvasW), static_cast<float>(canvasH), 0.0f, 1.0f};
        D3D12_RECT scis{0, 0, static_cast<LONG>(canvasW), static_cast<LONG>(canvasH)};
        cmd->RSSetViewports(1, &vp);
        cmd->RSSetScissorRects(1, &scis);
        cmd->OMSetRenderTargets(1, &rtvHdr, FALSE, nullptr);
        cmd->SetGraphicsRootSignature(particlesGfxRootSig.Get());
        const auto wash = rotorWashConstants(visualMode, ctx, sc.filmTime);
        cmd->SetGraphicsRoot32BitConstants(3, sizeof(wash) / 4, &wash, 0);
        cmd->SetPipelineState(psoParticles3D.Get());
        cmd->SetGraphicsRoot32BitConstants(0, sizeof(GpuM1SceneConstants) / 4, &sc, 0);
        cmd->SetGraphicsRootShaderResourceView(1, particleGpuBuf->GetGPUVirtualAddress());
        cmd->SetGraphicsRootDescriptorTable(2, srvGpuAt(2u)); // t0 = sceneDepth
        cmd->IASetPrimitiveTopology(D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
        // Two wake layers, six rotors, at most three 40-segment strands per rotor.
        const uint32_t instances = wash.axisAndMotion[3] > 0.0f ? 2u * 6u * 3u * 40u : activeParticleCount;
        const bool checkParticles = checkVisibility && isCanonicalPass && wash.axisAndMotion[3] == 0.0f && instances;
        if (checkParticles) cmd->BeginQuery(checkVisibility.Get(), D3D12_QUERY_TYPE_BINARY_OCCLUSION, 0);
        cmd->DrawInstanced(6u, instances, 0u, 0u);
        if (checkParticles) {
            cmd->EndQuery(checkVisibility.Get(), D3D12_QUERY_TYPE_BINARY_OCCLUSION, 0);
            particleQueryRecorded = true;
        }
        transitionResource(cmd, sceneHdr.Get(), D3D12_RESOURCE_STATE_RENDER_TARGET, D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE);
    }

    // PhysX suite: NVIDIA Flow smoke. Simulated live on the GPU, then marched over SceneHDR against the
    // scene's distance buffer. It marks the thermals the kites circle in, or one plume over the birds' ground.
    if (!smokeAttempted && ctx.physxGenre == 1u) {
        smokeAttempted = true;
        // Initialization publishes its own unavailable reason on unsupported adapters.
        smoke = std::make_unique<FlowSmoke>(d3d);
        std::string error;
        if (!smoke->initialize(&error)) BOO_LOG_WARN("PhysX", "Flow smoke unavailable: " + error);
    }
    if (smoke && ctx.interactive.aovMode == 0u && !orbital) {
        if (isCanonicalPass) {
            std::array<FlowSmokeSource, 6> sources{};
            uint32_t sourceCount = 0;
            const FlockFocus focus = trilogyMesh ? trilogyMesh->flockFocus() : FlockFocus{};
            if (focus.valid) {
                WorkoutFlockFrame air{};
                air.centre = {focus.air[0], focus.air[1], focus.air[2]};
                const uint32_t thermals = std::clamp<uint32_t>(focus.kettles, 1u, static_cast<uint32_t>(sources.size()));
                for (uint32_t j = 0; j < thermals; ++j) {
                    const auto base = bird_detail::thermalBase(j, air);
                    FlowSmokeSource& source = sources[sourceCount++];
                    source.position[0] = base[0];
                    source.position[1] = base[1]; // the foot of the thermal, where the kettle begins
                    source.position[2] = base[2];
                    source.radius = 5.0f;
                    source.rise = 5.0f;
                    source.warmth = 3.0f;
                    source.smoke = 0.8f;
                    // The column leans downwind: the shared terrace wind at the thermal's foot.
                    const auto wind = windAt(source.position, static_cast<float>(ctx.filmTimeSeconds));
                    source.drift[0] = wind[0];
                    source.drift[1] = wind[2];
                }
            }
            const bool newPlace = smokeAct != ctx.actIndex;
            smokeAct = ctx.actIndex;
            smoke->simulate(ctx.physxGenre == 1u, ctx.paused ? 0.0f : static_cast<float>(ctx.dtSeconds),
                            sources.data(), sourceCount, newPlace);
        }
        // Night-city vapour: a cool key from above and a little of the sky.
        const float lightDir[3] = {0.40f, 0.78f, 0.48f};
        // In the scene's own HDR units: the night city is dim, and the vapour must not outshine it.
        const float lightColor[3] = {0.075f, 0.084f, 0.105f};
        const float ambientLight[3] = {0.010f, 0.012f, 0.017f};
        smoke->record(cmd, sceneHdr.Get(), sceneDepth.Get(), canvasW, canvasH, canvasGeneration, cam, lightDir, lightColor, ambientLight,
                      ctx.presentationFrame, slot, isCanonicalPass);
        cmd->SetDescriptorHeaps(1, heaps);
    }

    // Neural rendering suite: cache training, texture decode, neural shading and solo views, in place on SceneHDR.
    if (neural && ctx.interactive.aovMode == 0u && !orbital) {
        neural->record(cmd, sceneHdr.Get(), sceneDepth.Get(), canvasW, canvasH, canvasGeneration, ctx.neural,
                       ctx.presentationFrame, slot, isCanonicalPass);
        cmd->SetDescriptorHeaps(1, heaps);
    } else if (neural && isCanonicalPass) {
        neural->clearActiveForSkippedFrame();
    }

    // Before bloom, focus and grading, so highlights streak like light on film. HUD, captions and text are
    // drawn later, in the present pass. A cut or seek has no usable motion, and keeps the sharp picture.
    if (motionBlurWanted && !trilogyMesh->dlssHistoryReset()) {
        if (!motionBlur) motionBlur = std::make_unique<MotionBlurPass>(d3d);
        motionBlur->record(cmd, sceneHdr.Get(), sceneDepth.Get(), trilogyMesh->dlssMotionResource(), slot,
                           trilogyMesh->motionFrameSeconds());
        cmd->SetDescriptorHeaps(1, heaps);
    }

    if (recordTimestamps) {
        d3d.writePassTimestamp(1);
    }

    M1CameraState compositeCam = cam;
    if (!meshUsedRt && compositeCam.rasterFocusDistance > 0.0f)
        compositeCam.focusDistance = compositeCam.rasterFocusDistance;
    const float postFilmSec = static_cast<float>(double(ctx.samplePosition) / std::max(ctx.sampleRate, 1));
    const bool exteriorAct0Or1 = !orbital && (
        (visualMode == ShowVisualMode::FullFilm360s &&
         (shanghaiRiverSample(visualMode, ctx) >= 0 || (postFilmSec >= 245.0f && postFilmSec < 275.0f))) ||
        (visualMode == ShowVisualMode::M2Trilogy180s &&
         std::clamp<int64_t>(ctx.samplePosition / 2880000LL, 0LL, 2LL) < 2LL));
    const bool allowCaDefocusFade = trilogyMesh && exteriorAct0Or1 && !d3d.benchmark() &&
        !trilogyMesh->graphicsFeatureSwitches().noCaDefocusFix;
    recordBloomAndCompositeToTarget(
        cmd,
        ctx,
        compositeCam,
        grade,
        targetCanvas,
        targetRtvIndex,
        recordTimestamps ? &d3d : nullptr,
        allowCaDefocusFade);
}

void M1TaipeiSliceEffect::Impl::recordNv12PackAndReadback(
    ID3D12GraphicsCommandList* cmd,
    uint32_t readbackSlot) {
    constexpr uint64_t kNv12Bytes = 1280ULL * 720ULL * 3ULL / 2ULL;
    ID3D12DescriptorHeap* heaps[] = {srvUavHeap.Get()};
    cmd->SetDescriptorHeaps(1, heaps);

    cmd->SetComputeRootSignature(auxComputeRootSig.Get());
    cmd->SetPipelineState(psoNv12PackCs.Get());
    cmd->SetComputeRootDescriptorTable(1, srvGpuAt(8u));  // t0 = canvasClean
    cmd->SetComputeRootDescriptorTable(2, srvGpuAt(12u)); // u0 = nv12PackBuf
    cmd->Dispatch(40u, 45u, 1u);

    transitionResource(cmd, nv12PackBuf.Get(), D3D12_RESOURCE_STATE_UNORDERED_ACCESS, D3D12_RESOURCE_STATE_COPY_SOURCE);
    cmd->CopyBufferRegion(nv12ReadbackBuf[readbackSlot].Get(), 0, nv12PackBuf.Get(), 0, kNv12Bytes);
    transitionResource(cmd, nv12PackBuf.Get(), D3D12_RESOURCE_STATE_COPY_SOURCE, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
}

bool M1TaipeiSliceEffect::Impl::uploadCodecRgbaToGpu(
    ID3D12GraphicsCommandList* cmd,
    uint32_t uploadSlot,
    const std::vector<uint8_t>& rgbaBytes,
    bool markHwVerified) {
    const size_t expected = static_cast<size_t>(LiveAcceleratorOrchestra::kCodecWidth) *
                            static_cast<size_t>(LiveAcceleratorOrchestra::kCodecHeight) * 4u;
    if (rgbaBytes.size() < expected) return false;

    uint8_t* dstMapped = nullptr;
    D3D12_RANGE emptyRead{0, 0};
    const size_t srcRowBytes = static_cast<size_t>(LiveAcceleratorOrchestra::kCodecWidth) * 4u;
    const size_t codecLastRow = static_cast<size_t>(codecFootprint.Offset) +
        static_cast<size_t>(LiveAcceleratorOrchestra::kCodecHeight - 1u) * codecFootprint.Footprint.RowPitch;
    if (!BOO_MAPPED_WRITE_OK(codecRgbaUploadBuf[uploadSlot].Get(), "M1 codec upload", codecLastRow, srcRowBytes) ||
        FAILED(codecRgbaUploadBuf[uploadSlot]->Map(0, &emptyRead, reinterpret_cast<void**>(&dstMapped))) || !dstMapped) {
        return false;
    }
    for (uint32_t y = 0; y < LiveAcceleratorOrchestra::kCodecHeight; ++y) {
        std::memcpy(
            dstMapped + codecFootprint.Offset + static_cast<size_t>(y) * codecFootprint.Footprint.RowPitch,
            rgbaBytes.data() + static_cast<size_t>(y) * srcRowBytes,
            srcRowBytes);
    }
    D3D12_RANGE written{0, static_cast<SIZE_T>(codecUploadBytes)};
    codecRgbaUploadBuf[uploadSlot]->Unmap(0, &written);

    transitionResource(cmd, codecDecodedTex.Get(), D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE, D3D12_RESOURCE_STATE_COPY_DEST);
    D3D12_TEXTURE_COPY_LOCATION dstLoc{};
    dstLoc.pResource = codecDecodedTex.Get();
    dstLoc.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
    dstLoc.SubresourceIndex = 0;

    D3D12_TEXTURE_COPY_LOCATION srcLoc{};
    srcLoc.pResource = codecRgbaUploadBuf[uploadSlot].Get();
    srcLoc.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;
    srcLoc.PlacedFootprint = codecFootprint;

    cmd->CopyTextureRegion(&dstLoc, 0, 0, 0, &srcLoc, nullptr);
    transitionResource(cmd, codecDecodedTex.Get(), D3D12_RESOURCE_STATE_COPY_DEST, D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE);
    codecHwTexValid = markHwVerified;
    return true;
}

bool M1TaipeiSliceEffect::Impl::ensureUiTextResources(ID3D12Device* dev) {
    if (uiTextTex && uiTextLayer) return uiTextLayer->ready();
    if (!dev) return false;
    if (!uiTextLayer) uiTextLayer = std::make_unique<UiTextLayer>();
    if (!uiTextLayer->ready()) return false;

    D3D12_HEAP_PROPERTIES defaultHeap{};
    defaultHeap.Type = D3D12_HEAP_TYPE_DEFAULT;
    const D3D12_RESOURCE_DESC desc = makeTex2dDesc(
        UiTextAtlasLayout::kWidth, UiTextAtlasLayout::kHeight, DXGI_FORMAT_R8_UNORM, D3D12_RESOURCE_FLAG_NONE);
    if (FAILED(dev->CreateCommittedResource(&defaultHeap, D3D12_HEAP_FLAG_NONE, &desc,
            D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE, nullptr, IID_PPV_ARGS(&uiTextTex)))) {
        uiTextTex.Reset();
        return false;
    }
    D3D12_SHADER_RESOURCE_VIEW_DESC srv{};
    srv.Format = DXGI_FORMAT_R8_UNORM;
    srv.ViewDimension = D3D12_SRV_DIMENSION_TEXTURE2D;
    srv.Shader4ComponentMapping = D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;
    srv.Texture2D.MipLevels = 1;
    dev->CreateShaderResourceView(uiTextTex.Get(), &srv, srvCpuAt(17u));
    return true;
}

// Copies the changed band(s) of the CPU atlas to the texture. Each frame slot has its own upload
// buffer, so a copy still queued on the GPU never has its source rewritten.
void M1TaipeiSliceEffect::Impl::uploadUiText(ID3D12Device* dev, ID3D12GraphicsCommandList* cmd, uint32_t cbSlot, bool labels, bool caption) {
    if (!uiTextTex || !uiTextLayer || cbSlot >= kTotalUploadSlots || (!labels && !caption)) return;
    constexpr uint64_t kPitch = UiTextAtlasLayout::kWidth; // 3072: a multiple of the 256-byte row and 512-byte placement alignments
    ComPtr<ID3D12Resource>& buf = uiTextUploadBuf[cbSlot];
    if (!buf) {
        D3D12_HEAP_PROPERTIES uploadHeap{};
        uploadHeap.Type = D3D12_HEAP_TYPE_UPLOAD;
        const D3D12_RESOURCE_DESC bufDesc = makeBufferDesc(kPitch * UiTextAtlasLayout::kHeight);
        if (FAILED(dev->CreateCommittedResource(&uploadHeap, D3D12_HEAP_FLAG_NONE, &bufDesc,
                D3D12_RESOURCE_STATE_GENERIC_READ, nullptr, IID_PPV_ARGS(&buf)))) {
            buf.Reset();
            return;
        }
    }
    struct Band { uint32_t top; uint32_t rows; };
    Band bands[2]; uint32_t bandCount = 0;
    if (labels)  bands[bandCount++] = {0u, UiTextAtlasLayout::kCaptionTop};
    if (caption) bands[bandCount++] = {UiTextAtlasLayout::kCaptionTop, UiTextAtlasLayout::kCaptionMaxH};

    for (uint32_t b = 0; b < bandCount; ++b) {
        if (!BOO_MAPPED_WRITE_OK(buf.Get(), "M1 UI text upload", kPitch * bands[b].top, kPitch * bands[b].rows)) return;
    }
    uint8_t* mapped = nullptr;
    D3D12_RANGE noRead{0, 0};
    if (FAILED(buf->Map(0, &noRead, reinterpret_cast<void**>(&mapped))) || !mapped) return;
    for (uint32_t b = 0; b < bandCount; ++b) {
        std::memcpy(mapped + kPitch * bands[b].top, uiTextLayer->pixels() + kPitch * bands[b].top, kPitch * bands[b].rows);
    }
    buf->Unmap(0, nullptr);

    transitionResource(cmd, uiTextTex.Get(), D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE, D3D12_RESOURCE_STATE_COPY_DEST);
    for (uint32_t b = 0; b < bandCount; ++b) {
        D3D12_TEXTURE_COPY_LOCATION dst{};
        dst.pResource = uiTextTex.Get();
        dst.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
        dst.SubresourceIndex = 0;
        D3D12_TEXTURE_COPY_LOCATION src{};
        src.pResource = buf.Get();
        src.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;
        src.PlacedFootprint.Offset = kPitch * bands[b].top;
        src.PlacedFootprint.Footprint.Format = DXGI_FORMAT_R8_UNORM;
        src.PlacedFootprint.Footprint.Width = UiTextAtlasLayout::kWidth;
        src.PlacedFootprint.Footprint.Height = bands[b].rows;
        src.PlacedFootprint.Footprint.Depth = 1;
        src.PlacedFootprint.Footprint.RowPitch = static_cast<UINT>(kPitch);
        cmd->CopyTextureRegion(&dst, 0, bands[b].top, 0, &src, nullptr);
    }
    transitionResource(cmd, uiTextTex.Get(), D3D12_RESOURCE_STATE_COPY_DEST, D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE);
}

void M1TaipeiSliceEffect::Impl::recordSwapchainPresentPass(
    ID3D12Device* dev,
    ID3D12GraphicsCommandList* cmd,
    uint32_t targetWidth,
    uint32_t targetHeight,
    DXGI_FORMAT targetFormat,
    uint32_t targetBits,
    uint32_t cbSlot,
    const FrameContext& frame,
    const HudTelemetrySnapshot& hud,
    AbCompareEngine abEngine,
    bool codecHijackActive,
    RendererFeatureState pathState,
    RendererFeatureState upscaleState, RendererFeatureState reconstructionState, bool writeFrameInputs, D3D12Context* onscreen, const D3D12_CPU_DESCRIPTOR_HANDLE* captureTarget) {
    FrameContext ctx = frame;
    ctx.qualityPreset = canvasPreset;
    if (!dev || (captureTarget ? !psoCapture : (!psoPresentHud || presentPsoFormat != targetFormat))) {
        return;
    }

    const LetterboxViewport lb = computeLetterboxViewport16x9(targetWidth, targetHeight);
    const uint32_t abIdx = static_cast<uint32_t>(abEngine) & 3u;
    const bool codecSplitActive = ctx.showOverlay && ctx.hudMode == 2u && (abEngine == AbCompareEngine::Codec);
    const bool cueCodec = isCueSignalHijackAt(ctx.filmTimeSeconds);
    const bool codecViewActive = codecHijackActive || codecSplitActive || cueCodec;

    bool abLeftHwVerified = false;
    switch (abEngine) {
    case AbCompareEngine::RT:     abLeftHwVerified = (liveRtStatus.status == BackendStatus::Accelerated); break;
    case AbCompareEngine::CUDA:   abLeftHwVerified = livePillars[1].hardwareVerified; break;
    case AbCompareEngine::Tensor: abLeftHwVerified = ctx.interactive.soloWipeActive
        ? (neural && neural->stats().tensorCoresActive && ctx.neural.runs(NeuralFeature::Shading))
        : livePillars[2].hardwareVerified; break;
    case AbCompareEngine::Codec:  abLeftHwVerified = livePillars[3].hardwareVerified && codecHwTexValid &&
                                                       !(codecSplitActive && externalNv12Active && externalTexUploaded); break;
    case AbCompareEngine::NPU:    abLeftHwVerified = hud.directorBackend == DirectorHudBackend::Npu &&
                                                      !hud.mood.isScriptedFallback && hud.npuCompletedInferences > 0; break;
    default: break;
    }

    GpuM1PresentConstants pc{};
    pc.swapchainAndCanvas[0] = static_cast<float>(targetWidth);
    pc.swapchainAndCanvas[1] = static_cast<float>(targetHeight);
    pc.swapchainAndCanvas[2] = static_cast<float>(canvasW);
    pc.swapchainAndCanvas[3] = static_cast<float>(canvasH);
    pc.letterboxRect[0] = lb.x;
    pc.letterboxRect[1] = lb.y;
    pc.letterboxRect[2] = lb.width;
    pc.letterboxRect[3] = lb.height;
    pc.filmTime = static_cast<float>(ctx.filmTimeSeconds);
    pc.duration = static_cast<float>(std::max(1.0, hud.durationSeconds));
    pc.actProgress = ctx.actProgress;
    pc.fps = hud.fps;
    pc.gpuMs = hud.gpuFrameMs;
    pc.p95Ms = hud.p95FrameMs;
    pc.vramUsedMb = hud.vramUsedMb;
    pc.vramBudgetMb = hud.vramBudgetMb;

    uint32_t flags = 0u;
    if (ctx.showOverlay)                  flags |= (1u << 0u);
    if (hud.audioClockActive)             flags |= (1u << 1u);
    if (hud.muted)                        flags |= (1u << 2u);
    if (hud.paused)                       flags |= (1u << 3u);
    if (hud.loopEnabled)                  flags |= (1u << 4u);
    if (ctx.edition == Edition::Midnight) flags |= (1u << 5u);
    if (hud.benchRunning)                 flags |= (1u << 6u);
    if (hud.benchHasResults)              flags |= (1u << 7u);
    flags |= ((ctx.hudMode & 3u) << 8u);
    flags |= (abIdx << 10u);
    if (abEngine == AbCompareEngine::NPU) flags |= (1u << 19u);
    if (!hud.mood.isScriptedFallback)     flags |= (1u << 25u);
    if (codecHijackActive)                flags |= (1u << 12u);
    if (codecHwTexValid && livePillars[3].hardwareVerified) flags |= (1u << 13u);
    if (abLeftHwVerified)                 flags |= (1u << 14u);
    if (externalNv12Active && externalTexUploaded) flags |= (1u << 15u);
    if (cueCodec && !codecHijackActive && ctx.showOverlay && ctx.hudMode < 2u)
        flags |= (1u << 18u);
    if (hud.filmEnded)                    flags |= (1u << 21u); // PLAY AGAIN in place of PLAY and NEXT
#if defined(BOO_HAS_DLSS)
    flags |= (1u << 20u);
#endif
    if (ctx.qualityPreset == QualityPresetId::Lite) flags |= (1u << 22u);
    if (ctx.interactive.soloWipeActive) flags |= (1u << 23u);
    pc.hudFlags = flags;

    std::copy(hud.recentGpuMs.begin(), hud.recentGpuMs.end(), pc.recentGpuMs);
    pc.volumeAndPadding[0] = hud.volumePercent;
    pc.volumeAndPadding[1] = hud.npuInferMs;
    pc.volumeAndPadding[2] = hud.directorRateHz;

    const std::array<BackendStatus, kEngineKindCount> liveEngineStatuses = {
        liveRtStatus.status,
        liveTensorStatus.status,
        hud.engineStatus[static_cast<size_t>(EngineKind::NPU)],
        liveCudaStatus.status,
        liveCodecStatus.status,
    };
    uint32_t packed = 0u;
    for (size_t i = 0; i < kEngineKindCount; ++i) {
        packed |= ((static_cast<uint32_t>(liveEngineStatuses[i]) & 0xFu) << (i * 4u));
    }
    pc.enginePacked = packed;
    pc.swapchainBits = targetBits;
    pc.benchProgress = hud.benchOverallProgress01;

    pc.audioBands[0] = hud.audioBands.rms;
    pc.audioBands[1] = hud.audioBands.low;
    pc.audioBands[2] = hud.audioBands.mid;
    pc.audioBands[3] = hud.audioBands.high;
    for (size_t i = 0; i < 4; ++i) {
        pc.benchPrimary[i] = hud.benchPrimaryValues[i];
        pc.benchFill[i]    = hud.benchBarFill01[i];
    }

    // Live 4-pillar attribution table (scaled cleanly to [0.0, 9999.9] for fixed-point HUD glyphs):
    //   p=0 (RT):     .z = MRays/MPix,  .x = GPU ms, .y = MRays/s
    //   p=1 (CUDA):   .z = K particles, .x = GPU ms, .y = MSteps/s
    //   p=2 (Tensor): .z = GFLOP/frame, .x = GPU ms, .y = TFLOPS
    //   p=3 (Codec):  .z = Mbps,        .x = RT ms,  .y = FPS,      .w = PSNR (dB)
    pc.livePillarMetrics[0][0] = livePillars[0].executionMs;
    pc.livePillarMetrics[0][1] = livePillars[0].throughput;
    pc.livePillarMetrics[0][2] = livePillars[0].auxMetric;
    pc.livePillarMetrics[0][3] = static_cast<float>(livePillars[0].workloadSteps);

    pc.livePillarMetrics[1][0] = livePillars[1].executionMs;
    pc.livePillarMetrics[1][1] = livePillars[1].throughput;
    pc.livePillarMetrics[1][2] = static_cast<float>(livePillars[1].workloadItems) * 1.0e-3f;
    pc.livePillarMetrics[1][3] = static_cast<float>(livePillars[1].workloadSteps);

    pc.livePillarMetrics[2][0] = livePillars[2].executionMs;
    pc.livePillarMetrics[2][1] = livePillars[2].throughput;
    pc.livePillarMetrics[2][2] = livePillars[2].hardwareVerified ? 7.55f : 0.0f;
    pc.livePillarMetrics[2][3] = static_cast<float>(livePillars[2].workloadSteps);

    pc.livePillarMetrics[3][0] = codecViewActive ? livePillars[3].executionMs : 0.0f;
    pc.livePillarMetrics[3][1] = codecViewActive ? livePillars[3].throughput : 0.0f;
    pc.livePillarMetrics[3][2] = codecViewActive ? livePillars[3].auxMetric : 0.0f;
    pc.livePillarMetrics[3][3] = codecViewActive ? livePillars[3].qualityOrBitrate : 0.0f;

    uint32_t modePacked = 0u;
    for (uint32_t p = 0; p < 4u; ++p) {
        uint32_t nib = 2u; // OFF / STANDBY
        if ((p == 1u && particleDrawIdle) || (p == 2u && tensorFieldIdle) || (p == 3u && !codecViewActive)) {
            nib = 4u; // IDLE: this frame asked for none of its work.
        } else if (livePillars[p].status == BackendStatus::Faulted) {
            nib = 3u;
        } else if (livePillars[p].hardwareVerified) {
            nib = 0u; // LIVE HW
        } else if (livePillars[p].activeInScene) {
            nib = 1u; // SUB
        }
        modePacked |= ((nib & 0xFu) << (p * 4u));
    }
    pc.livePillarMeta[0] = modePacked;
    pc.livePillarMeta[1] = static_cast<uint32_t>(hud.directorBackend);
    pc.livePillarMeta[2] = static_cast<uint32_t>(std::min<uint64_t>(hud.npuCompletedInferences, UINT32_MAX));
    pc.livePillarMeta[3] = static_cast<uint32_t>(pathState) | (static_cast<uint32_t>(ctx.pathTracing) << 2u)
                         | (static_cast<uint32_t>(upscaleState) << 4u) | (static_cast<uint32_t>(ctx.dlssMode) << 6u)
                         | (static_cast<uint32_t>(reconstructionState) << 8u) | (uint32_t(ctx.rayReconstruction) << 10u)
                         | (static_cast<uint32_t>(hud.frameGenerationState) << 12u) | (static_cast<uint32_t>(ctx.frameGeneration) << 14u)
                         | (static_cast<uint32_t>(hud.reflexState) << 17u) | (static_cast<uint32_t>(hud.reflexMode) << 19u)
                         | (static_cast<uint32_t>(availableFrameGenerationMode(ctx.frameGeneration,hud.maxGeneratedFrames)) << 21u)
                         | (std::min(hud.framesActuallyPresented,7u) << 24u);
    pc.volumeAndPadding[3] = hud.renderedFps;
    pc.interactiveMeta[3] = static_cast<uint32_t>(std::clamp(hud.displayedFps, 0.f, 9999.f) + .5f);

    const CaptionLine cap = evaluateFilmCaption(
        visualMode, ctx.samplePosition, ctx.sampleRate, ctx.edition, ctx.showCaptions);
    // Keep the closing non-medical end card strictly above transient UI/controller hints.
    const bool endCardActive = cap.active && cap.alpha > 0.005f && !cap.text.empty() && cap.isEndCard;
    const bool transientNotice = !endCardActive && ctx.transientNoticeText && !ctx.transientNoticeText->empty() &&
                                 ctx.transientNoticeAlpha > 0.005f;
    // Translated text: labels and the current caption are drawn into the text atlas; English skips this
    // entirely and keeps the shader glyph tables.
    const UiStrings& uiStrings = UiStrings::instance();
    bool captionLocalized = false;
    bool textChanged = false;
    if ((uiStrings.active() || transientNotice) && ensureUiTextResources(dev)) {
        const bool capShown = cap.active && cap.alpha > 0.005f && !cap.text.empty();
        const std::wstring* capText = transientNotice
            ? ctx.transientNoticeText
            : (capShown ? uiStrings.findCaption(cap.text) : nullptr);
        const float textAlpha = transientNotice ? ctx.transientNoticeAlpha : cap.alpha;
        const bool textIsEndCard = !transientNotice && cap.isEndCard;
        const uint32_t uiScale = std::clamp<uint32_t>(targetHeight / 540u, 1u, UiTextAtlasLayout::kMaxUiScale);
        const float capBaseScale = std::clamp(lb.height / 285.0f, 1.0f, 6.0f) * (textIsEndCard ? 0.90f : 1.0f);
        const UiTextLayer::Frame uiFrame = uiTextLayer->prepare(uiStrings, uiScale, capText, 7.6f * capBaseScale, lb.width * 0.86f);
        textChanged = uiFrame.labelsDirty || uiFrame.captionDirty;
        uploadUiText(dev, cmd, cbSlot, uiFrame.labelsDirty, uiFrame.captionDirty);
        if (uiStrings.active()) pc.hudFlags |= (1u << 16u);
        if (capText && uiFrame.captionValid) {
            captionLocalized = true;
            pc.hudFlags |= (1u << 17u);
            if (transientNotice) pc.hudFlags |= (1u << 24u);
            pc.captionPacked[0] = uiFrame.captionWidth;
            pc.captionPacked[1] = uiFrame.captionHeight;
            pc.captionStyle[0] = textAlpha;
            pc.captionStyle[1] = 1.0f;
            pc.captionStyle[2] = textIsEndCard ? 1.0f : 0.0f;
        }
    }
    if (!captionLocalized && !transientNotice && cap.active && cap.alpha > 0.005f && !cap.text.empty()) {
        const size_t nChars = std::min<size_t>(cap.text.size(), 64u);
        for (size_t i = 0; i < nChars; ++i) {
            const uint32_t b = static_cast<uint8_t>(cap.text[i]);
            pc.captionPacked[i >> 2u] |= (b << ((i & 3u) * 8u));
        }
        pc.captionStyle[0] = cap.alpha;
        pc.captionStyle[1] = static_cast<float>(nChars);
        pc.captionStyle[2] = cap.isEndCard ? 1.0f : 0.0f;
    }
    pc.captionStyle[3] = hud.liveCameraActive ? 1.0f : 0.0f;

    pc.interactiveState[0] = ctx.interactive.soloWipeActive
        ? std::clamp(ctx.interactive.abSplitRatio, 0.0f, 1.0f)
        : std::clamp(ctx.interactive.abSplitRatio, 0.05f, 0.95f);
    pc.interactiveState[1] = std::clamp(ctx.interactive.sunElevation01, 0.0f, 1.0f);
    pc.interactiveState[2] = std::clamp(ctx.interactive.sunAzimuth01, 0.0f, 1.0f);
    const uint32_t accumSpp = ctx.interactive.accumulate ? (ctx.interactive.accumFrame + 1u) : 1u;
    pc.interactiveState[3] = static_cast<float>(std::min<uint32_t>(accumSpp, 9999u));

    const uint32_t curAov = std::min<uint32_t>(ctx.interactive.aovMode, 7u);
    const uint32_t denMode = trilogyMesh ? (trilogyMesh->activeDenoiseMode() & 0x3u) : 0u;
    const uint32_t mrblCnt = std::min<uint32_t>(ctx.interactive.marbleCount, InteractiveView::kMaxMarbles);

    uint32_t interFlags = 0u;
    if (ctx.interactive.exploreActive)           interFlags |= (1u << 0u);
    if (ctx.interactive.sunOverride)             interFlags |= (1u << 1u);
    if (ctx.interactive.lampsOff)                interFlags |= (1u << 2u);
    if (trilogyMesh && trilogyMesh->nrdActive()) interFlags |= (1u << 3u);
    interFlags |= ((ctx.interactive.activePreset & 0xFu) << 4u);
    if (ctx.interactive.accumulate)              interFlags |= (1u << 8u);
    interFlags |= (curAov << 9u);
    interFlags |= (denMode << 12u);
    interFlags |= ((mrblCnt & 0xFFu) << 16u);
    interFlags |= ((ctx.interactive.soloEngine & 0x7u) << 24u);
    if (ctx.interactive.studioDrawerOpen)        interFlags |= (1u << 27u);
    if (ctx.interactive.customAudioActive)       interFlags |= (1u << 28u);
    if (ctx.interactive.audioMuted)              interFlags |= (1u << 29u);
    pc.interactiveMeta[0] = interFlags;
    const uint32_t qualPulse8 = static_cast<uint32_t>(std::clamp(hud.qualityStabilizePulse, 0.0f, 1.0f) * 255.0f + 0.5f);
    pc.interactiveMeta[1] = (hud.qualityStabilized ? 1u : 0u) |
                            (hud.qualityLocked ? 2u : 0u) |
                            ((qualPulse8 & 0xFFu) << 8u);
    if (hud.reflexLatencyMs > 0.0 && hud.reflexLatencyMs <= 655.35)
        pc.interactiveMeta[1] |= static_cast<uint32_t>(hud.reflexLatencyMs * 100.0 + 0.5) << 16u;
    const uint32_t trkSlot = std::min<uint32_t>(ctx.interactive.audioTrackSlot, 5u);
    const uint32_t toastA8 = static_cast<uint32_t>(std::clamp(ctx.interactive.audioToastAlpha, 0.0f, 1.0f) * 255.0f + 0.5f);
    const uint32_t presetBits = static_cast<uint32_t>(hud.preset) & 0x7u;
    const uint32_t presetBannerA8 = static_cast<uint32_t>(std::clamp(hud.presetBannerAlpha, 0.0f, 1.0f) * 255.0f + 0.5f);
    pc.interactiveMeta[2] = (trkSlot & 0xFFu) | ((toastA8 & 0xFFu) << 8u) |
                            (presetBits << 16u) | ((presetBannerA8 & 0xFFu) << 24u);

    uint32_t neuralMeta = 0u;
    float neuralGflop = 0.0f, neuralMsTotal = 0.0f;
    for (uint32_t f = 0; f < kNeuralFeatureCount; ++f) {
        const NeuralFeatureStats& nf = hud.neural.features[f];
        const bool ran = nf.state == RendererFeatureState::Active;
        neuralMeta |= (static_cast<uint32_t>(nf.state) & 3u) << (f * 2u);
        pc.neuralMs[f] = ran ? nf.gpuMs : 0.0f;
        pc.neuralQuality[f] = ran ? nf.quality : 0.0f;
        if (ran) { neuralGflop += nf.gflopPerFrame; neuralMsTotal += nf.gpuMs; }
    }
    neuralMeta |= (static_cast<uint32_t>(ctx.neural.solo) & 3u) << 8u;
    if (ctx.neural.enabled) neuralMeta |= 1u << 10u;
    if (hud.neural.tensorCoresActive) neuralMeta |= 1u << 11u;
    if (hud.neural.tensorCoresAvailable) neuralMeta |= 1u << 12u;
    pc.neuralMs[3] = hud.neural.textureCompressionRatio;
    pc.neuralQuality[3] = neuralMsTotal > 0.0f ? neuralGflop / neuralMsTotal : 0.0f; // GFLOP per ms == TFLOPS
    pc.neuralMeta[0] = neuralMeta;
    pc.neuralMeta[1] = hud.neural.cacheTrainingSteps;
    pc.neuralMeta[2] = std::min(hud.dashboardPanel, 2u);
    // Full-screen pill: bit 0 full screen, bits 8..15 its opacity.
    pc.neuralMeta[3] = (hud.fullscreen ? 1u : 0u) |
                       (static_cast<uint32_t>(std::clamp(hud.fullscreenPill, 0.0f, 1.0f) * 255.0f + 0.5f) << 8u);
    const GpuSensorReading& gs = hud.gpuSensors;
    pc.gpuSensorA[0] = gs.temperatureC;
    pc.gpuSensorA[1] = gs.powerW;
    pc.gpuSensorA[2] = gs.powerLimitW;
    pc.gpuSensorA[3] = gs.graphicsClockMHz;
    pc.gpuSensorB[0] = gs.utilizationPct;
    pc.gpuSensorB[1] = gs.memoryClockMHz;
    pc.gpuSensorB[2] = gs.fanPct;
    pc.gpuSensorB[3] = static_cast<float>((gs.available ? 1u : 0u) | (gs.powerLimited ? 2u : 0u) | (gs.thermalLimited ? 4u : 0u));
    pc.cpuWorkout[0] = gs.cpuAvailable ? gs.cpuSystemPct : -1.0f;
    pc.cpuWorkout[1] = gs.cpuAppPct;
    // level | formation << 4 | bird cam << 8 | species << 9 | workout state << 10 | floor fps << 12
    // (integers below 2^24 are exact in a float)
    pc.cpuWorkout[2] = static_cast<float>(std::min(hud.gpuWorkout, 10u) | (std::min(hud.flockFormation, 7u) << 4u) |
                                          (hud.birdCam ? 256u : 0u) | ((hud.flockSpecies & 1u) << 9u) |
                                          (std::min(hud.workoutState, 3u) << 10u) | (std::min(hud.workoutFloorFps, 255u) << 12u));
    pc.cpuWorkout[3] = static_cast<float>(hud.birdCount);
    pc.physx[0] = static_cast<float>(std::min(hud.physxGenre, 15u) | (std::min(hud.physx.state, 3u) << 4u));
    pc.physx[1] = hud.physx.stepGpuMs > 0.0f ? hud.physx.stepGpuMs : hud.physx.stepWallMs;
    pc.physx[2] = hud.physx.renderGpuMs;
    pc.physx[3] = hud.physx.counters[0];
    if (hud.physxGenre == 0u && hud.bakedCloth.active) {
        // Bit 6: baked PhysX cloth on screen with the dial off. y: its widest offset now, w: its nodes.
        pc.physx[0] = static_cast<float>(64u);
        pc.physx[1] = hud.bakedCloth.widestOffset;
        pc.physx[3] = static_cast<float>(hud.bakedCloth.nodes);
    }

    const size_t cbOffset = static_cast<size_t>(cbSlot) * 512u;
    uint8_t* mappedCb = nullptr;
    D3D12_RANGE emptyRead{0, 0};
    if (BOO_MAPPED_WRITE_OK(presentCbUpload.Get(), "M1 present constants", cbOffset, sizeof(pc)) &&
        SUCCEEDED(presentCbUpload->Map(0, &emptyRead, reinterpret_cast<void**>(&mappedCb))) && mappedCb) {
        std::memcpy(mappedCb + cbOffset, &pc, sizeof(pc));
        D3D12_RANGE written{cbOffset, cbOffset + sizeof(pc)};
        presentCbUpload->Unmap(0, &written);
    }

    ID3D12DescriptorHeap* heaps[] = {srvUavHeap.Get()};
    cmd->SetDescriptorHeaps(1, heaps);

    D3D12_VIEWPORT vp{0.0f, 0.0f, static_cast<float>(targetWidth), static_cast<float>(targetHeight), 0.0f, 1.0f};
    D3D12_RECT scis{0, 0, static_cast<LONG>(targetWidth), static_cast<LONG>(targetHeight)};
    cmd->RSSetViewports(1, &vp);
    cmd->RSSetScissorRects(1, &scis);
    cmd->SetGraphicsRootSignature(presentRootSig.Get());
    // The shader reads the overlay flag and hudMode from bits 0 and 8..9 of the flags above.
    const bool clean = !ctx.showOverlay || (ctx.hudMode & 3u) == 3u;
    ID3D12PipelineState* pso = captureTarget
        ? (clean && psoCaptureClean ? psoCaptureClean.Get() : psoCapture.Get())
        : writeFrameInputs
        ? (clean && psoPresentCleanWithMotionInputs ? psoPresentCleanWithMotionInputs.Get() : psoPresentWithMotionInputs.Get())
        : (clean && psoPresentClean ? psoPresentClean.Get() : psoPresentHud.Get());
    // Only the onscreen path composites the HUD cache. Offscreen capture always draws the direct full pass for
    // pixel-exact golden frames, so it must not redraw (and pay for) a cache texture nothing reads.
    bool cached = !ctx.interactive.soloWipeActive && !captureTarget && onscreen && psoHudCache && (!clean || psoHudCacheClean) && psoPresentCached &&
                  (!writeFrameInputs || psoPresentCachedFg);
    if (cached && (!hudCache || hudCacheW != targetWidth || hudCacheH != targetHeight)) {
        // Swapchain resize and synchronous capture both drain the queue before replacing this texture.
        hudCache.Reset(); hudCacheValid = false;
        D3D12_HEAP_PROPERTIES heap{}; heap.Type = D3D12_HEAP_TYPE_DEFAULT;
        const auto desc = makeTex2dDesc(targetWidth, targetHeight, DXGI_FORMAT_R8G8B8A8_UNORM,
                                        D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET);
        if (FAILED(dev->CreateCommittedResource(&heap, D3D12_HEAP_FLAG_NONE, &desc,
                D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE, nullptr, IID_PPV_ARGS(&hudCache)))) {
            cached = false;
        } else {
            hudCacheW = targetWidth; hudCacheH = targetHeight;
            dev->CreateRenderTargetView(hudCache.Get(), nullptr, rtvAt(7));
            D3D12_SHADER_RESOURCE_VIEW_DESC srv{};
            srv.Shader4ComponentMapping = D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;
            srv.Format = DXGI_FORMAT_R8G8B8A8_UNORM; srv.ViewDimension = D3D12_SRV_DIMENSION_TEXTURE2D;
            srv.Texture2D.MipLevels = 1;
            dev->CreateShaderResourceView(hudCache.Get(), &srv, srvCpuAt(18));
        }
    }
    if (cached) {
        const auto& old = hudCacheKey;
        // These fields represent controls, layout, captions and language, rather than live readings.
        const uint64_t now = GetTickCount64();
        const float filmDelta = pc.filmTime - hudLastFilmTime;
        const float wallDelta = static_cast<float>(now - hudLastFrameMs) * 0.001f;
        const bool seek = hudCacheValid && (filmDelta < -0.01f || filmDelta > wallDelta + 0.10f);
        hudLastFilmTime = pc.filmTime; hudLastFrameMs = now;
        auto actIndex = [](float t) {
            return t < 45.0f ? 0 : t < 100.0f ? 1 : t < 150.0f ? 2 :
                   t < 195.0f ? 3 : t < 245.0f ? 4 : t < 275.0f ? 5 : t < 351.0f ? 6 : 7;
        };
        const bool changed = captureTarget || !hudCacheValid || textChanged || ctx.seeking || seek ||
            ctx.hudInteractionSerial != hudInteractionSerial || pc.hudFlags != old.hudFlags ||
            pc.swapchainBits != old.swapchainBits || pc.enginePacked != old.enginePacked ||
            pc.livePillarMeta[0] != old.livePillarMeta[0] || pc.livePillarMeta[1] != old.livePillarMeta[1] ||
            (pc.livePillarMeta[3] & 0x00ffffffu) != (old.livePillarMeta[3] & 0x00ffffffu) ||
            (pc.livePillarMeta[2] == 0u) != (old.livePillarMeta[2] == 0u) ||
            (pc.volumeAndPadding[3] > 0.0f) != (old.volumeAndPadding[3] > 0.0f) ||
            (pc.interactiveMeta[3] > 0u) != (old.interactiveMeta[3] > 0u) ||
            actIndex(pc.filmTime) != actIndex(old.filmTime) ||
            std::memcmp(pc.letterboxRect, old.letterboxRect, sizeof(pc.letterboxRect)) != 0 ||
            std::memcmp(pc.interactiveState, old.interactiveState, 3 * sizeof(float)) != 0 ||
            pc.interactiveMeta[0] != old.interactiveMeta[0] ||
            (pc.interactiveMeta[1] & 0x3u) != (old.interactiveMeta[1] & 0x3u) ||
            ((pc.interactiveMeta[1] >> 16u) == 0u) != ((old.interactiveMeta[1] >> 16u) == 0u) ||
            pc.swapchainAndCanvas[2] != old.swapchainAndCanvas[2] || pc.swapchainAndCanvas[3] != old.swapchainAndCanvas[3] ||
            (pc.interactiveMeta[2] & 255u) != (old.interactiveMeta[2] & 255u) ||
            (((pc.interactiveMeta[2] >> 8u) & 255u) == 0u) != (((old.interactiveMeta[2] >> 8u) & 255u) == 0u) ||
            ((pc.interactiveMeta[2] >> 16u) & 0x7u) != ((old.interactiveMeta[2] >> 16u) & 0x7u) ||
            pc.neuralMeta[0] != old.neuralMeta[0] || pc.neuralMeta[2] != old.neuralMeta[2] ||
            (pc.neuralMeta[3] & 1u) != (old.neuralMeta[3] & 1u) ||
            pc.cpuWorkout[2] != old.cpuWorkout[2] || pc.physx[0] != old.physx[0] ||
            pc.captionStyle[1] != old.captionStyle[1] || pc.captionStyle[2] != old.captionStyle[2] ||
            pc.captionStyle[3] != old.captionStyle[3] ||
            pc.volumeAndPadding[0] != old.volumeAndPadding[0] ||
            std::memcmp(pc.captionPacked, old.captionPacked, sizeof(pc.captionPacked)) != 0;
        // Four groups, one per eligible frame: each is revisited no more than
        // once every 128 ms (up to 7.8 Hz). The narrow animated timeline and meters are refreshed each frame.
        const bool periodic = !changed && now - hudCacheUpdatedMs >= 32u;
        std::vector<D3D12_RECT> rects;
        const float w = static_cast<float>(hudCacheW), h = static_cast<float>(hudCacheH);
        const float u = BOO_HUD_SCALE(h);
        const uint32_t mode = (pc.hudFlags >> 8u) & 3u;
        const bool overlay = (pc.hudFlags & 1u) != 0u;
        auto addRect = [&](float x0, float y0, float x1, float y1) {
            D3D12_RECT r{static_cast<LONG>(std::clamp(std::floor(x0), 0.0f, w)),
                         static_cast<LONG>(std::clamp(std::floor(y0), 0.0f, h)),
                         static_cast<LONG>(std::clamp(std::ceil(x1), 0.0f, w)),
                         static_cast<LONG>(std::clamp(std::ceil(y1), 0.0f, h))};
            if (r.left < r.right && r.top < r.bottom) rects.push_back(r);
        };
        const float timelineX = BOO_HUD_TIMELINE_X(u);
        const float timelineWidth = BOO_HUD_TIMELINE_WIDTH(w);
        const float eqX = timelineX + timelineWidth + 12.0f * u;
        const float panelX = BOO_HUD_PANEL_X(u);
        const float panelY = BOO_HUD_PANEL_Y(u, pc.volumeAndPadding[0] >= 0.0f);
        const bool bench = mode == 0u && (pc.hudFlags & 0xC0u) != 0u;
        const bool compact = BOO_HUD_PANEL_COMPACT(mode, w, u, bench);
        const float row = BOO_HUD_FEATURE_ROW_HEIGHT(compact);
        const float neuralTop = BOO_HUD_NEURAL_TOP(row);
        const float neuralRows = BOO_HUD_NEURAL_ROWS_TOP(neuralTop);
        const float footer = BOO_HUD_FOOTER_TOP(neuralRows, row);
        const float sensor = BOO_HUD_SENSOR_TOP(footer);
        const float cpu = BOO_HUD_CPU_TOP(sensor);
        const float workout = BOO_HUD_WORKOUT_TOP(cpu);
        const float flock = BOO_HUD_FLOCK_TOP(workout);
        const float physx = BOO_HUD_PHYSX_TOP(flock);
        const uint32_t panel = (std::min)(pc.neuralMeta[2], 2u);
        auto panelRect = [&](float x0, float y0, float x1, float y1) {
            addRect(panelX + x0 * u, panelY + y0 * u, panelX + x1 * u, panelY + y1 * u);
        };
        // Caption fades also run in clean mode. Repaint their complete layered
        // bounds whenever the opacity changes, including the last fade frame.
        const float previousCaptionAlpha = hudLastCaptionAlpha;
        const bool captionAlphaChanged = pc.captionStyle[0] != previousCaptionAlpha;
        hudLastCaptionAlpha = pc.captionStyle[0];
        if (!changed && captionAlphaChanged && (mode != 2u || (pc.hudFlags & (1u << 24u)) != 0u)) {
            const float* liveLb = pc.letterboxRect;
            const float lx = liveLb[0], ly = liveLb[1], lw = (std::max)(liveLb[2], 1.0f), lh = (std::max)(liveLb[3], 1.0f);
            const bool endCard = pc.captionStyle[2] > 0.5f;
            const float alpha = (std::max)(pc.captionStyle[0], previousCaptionAlpha);
            if (alpha > 0.0f && endCard && lw >= 400.0f) {
                float titleScale = std::clamp(lh / 115.0f, 2.0f, 18.0f);
                if (overlay && mode == 0u) {
                    titleScale = (std::min)(titleScale * 0.70f, lw * 0.36f / 55.0f);
                    const float tx = lx + lw * 0.94f - 58.5f * titleScale;
                    const float ty = (std::max)(ly + lh * 0.35f, 148.0f * u) + 24.0f * titleScale;
                    addRect(tx - 5.5f * titleScale, ty - 26.5f * titleScale,
                            tx + 59.5f * titleScale, ty + 19.0f * titleScale);
                } else {
                    // The shader's soft scrim spans the target, including letterbox bars.
                    addRect(0.0f, 0.0f, (std::max)(lx + lw * 0.62f, lx + lw * 0.075f + 60.0f * titleScale), h);
                }
            }
            if (alpha > 0.0f && pc.duration > 359.0f && pc.filmTime < 351.0f) {
                const float s = (std::max)(1.0f, lh / 500.0f);
                const float nx = overlay && mode == 0u ? lx + lw * 0.94f - 60.0f * s : lx + lw * 0.075f;
                const float ny = overlay && mode == 0u ? (std::max)(ly + lh * 0.35f, 148.0f * u) : ly + lh * 0.105f;
                addRect(nx, ny, nx + 65.0f * s, ny + 12.0f * s);
            }
            if (alpha > 0.0f && pc.captionStyle[1] > 0.5f && w >= 400.0f && h >= 240.0f) {
                const uint32_t chars = (std::min)(static_cast<uint32_t>(pc.captionStyle[1] + 0.5f), 64u);
                const float base = std::clamp(lh / 285.0f, 1.0f, 6.0f) * (endCard ? 0.90f : 1.0f);
                float scale = (std::max)(1.0f, (std::min)(base, lw * 0.86f / (std::max)(1.0f, static_cast<float>(chars) * 5.0f)));
                float tw = (std::max)(4.0f, (static_cast<float>(chars) * 5.0f - 1.0f) * scale);
                float th = 6.0f * scale;
                if ((pc.hudFlags & 0x20000u) != 0u) { scale = base; tw = static_cast<float>(pc.captionPacked[0]); th = static_cast<float>(pc.captionPacked[1]); }
                const float padX = 12.0f * scale, padY = 6.0f * scale;
                float bw = tw + 2.0f * padX, bh = th + 2.0f * padY;
                if (endCard && (pc.hudFlags & (1u << 20u)) != 0u) {
                    const float credit = (std::max)(1.0f, 0.76f * scale);
                    bw = (std::max)(bw, 110.0f * credit + 2.0f * padX); bh += 10.0f * credit;
                }
                const uint32_t metaFlags = pc.interactiveMeta[0];
                const bool studioActive = (metaFlags & ((1u << 27u) | 7u)) != 0u || ((metaFlags >> 9u) & 7u) != 0u ||
                                          ((metaFlags >> 16u) & 255u) != 0u || ((metaFlags >> 24u) & 7u) != 0u;
                const bool studioShown = overlay && mode != 3u && studioActive && w >= 640.0f && h >= 300.0f;
                const float reserve = overlay && (mode == 0u || mode == 2u) ? (studioShown ? 112.0f * u : 52.0f * u)
                                                                            : (studioShown ? 68.0f * u : 16.0f * scale);
                const float targetY = endCard ? ly + lh * 0.78f - 0.5f * bh : ly + lh - bh - 18.0f * scale;
                const float x = lx + 0.5f * (lw - bw), y = (std::max)(ly + 8.0f, (std::min)(targetY, h - reserve - bh));
                addRect(x - 1.0f, y - 1.0f, x + bw + 1.0f, y + bh + 1.0f);
            }
        }
        // The full-screen control fades even with the overlay hidden. Redraw its
        // complete backing when opacity changes, including the final zero frame.
        const uint32_t pillAlpha = (pc.neuralMeta[3] >> 8u) & 255u;
        if (!changed && pillAlpha != hudLastPillAlpha && w >= 480.0f && h >= 300.0f) {
            const float pillWidth = BOO_HUD_FULLSCREEN_PILL_WIDTH((pc.neuralMeta[3] & 1u) != 0u, u);
            const float pillX = BOO_HUD_FULLSCREEN_PILL_X(w, pillWidth, u);
            const float pillY = BOO_HUD_FULLSCREEN_PILL_Y(u);
            addRect(pillX, pillY, pillX + pillWidth, pillY + 18.0f * u);
        }
        hudLastPillAlpha = pillAlpha;
        const uint32_t presetBannerAlpha = (pc.interactiveMeta[2] >> 24u) & 255u;
        if (!changed && presetBannerAlpha != hudLastPresetBannerAlpha && w >= 480.0f && h >= 300.0f) {
            const float bu = BOO_HUD_PRESET_BANNER_SCALE(mode, w, h, (std::max)(pc.letterboxRect[2], 1.0f));
            const float bw = BOO_HUD_PRESET_BANNER_W(bu);
            const float bh = BOO_HUD_PRESET_BANNER_H(bu);
            const float bx = BOO_HUD_PRESET_BANNER_X(w, bu);
            const float by = BOO_HUD_PRESET_BANNER_Y(mode, pc.captionStyle[3] > 0.5f, pc.letterboxRect[1], bu);
            addRect(bx - 2.0f, by - 2.0f, bx + bw + 2.0f, by + bh + 2.0f);
            // If Q banner visibility transitioned on/off in a narrow window where it overlaps the top-right
            // resolution badge, invalidate the badge rect too so it hides/reappears without ghosting.
            if (overlay && mode < 2u && ((presetBannerAlpha == 0u) != (hudLastPresetBannerAlpha == 0u))) {
                const float rw = BOO_HUD_RES_BADGE_W(u);
                const float rh = BOO_HUD_RES_BADGE_H(u);
                const float rx = BOO_HUD_RES_BADGE_X(w, u);
                const float ry = BOO_HUD_RES_BADGE_Y(u);
                if (bx + bw >= rx - 4.0f && by < ry + rh + 2.0f && by + bh > ry - 2.0f) {
                    addRect(rx - 2.0f, ry - 2.0f, rx + rw + 2.0f, ry + rh + 2.0f);
                }
            }
        }
        hudLastPresetBannerAlpha = presetBannerAlpha;
        const uint32_t stabilizePulse = (pc.interactiveMeta[1] >> 8u) & 255u;
        if (!changed && stabilizePulse != hudLastStabilizePulse && overlay && mode < 2u && w >= 480.0f && h >= 300.0f) {
            const float rw = BOO_HUD_RES_BADGE_W(u);
            const float rh = BOO_HUD_RES_BADGE_H(u);
            const float rx = BOO_HUD_RES_BADGE_X(w, u);
            const float ry = BOO_HUD_RES_BADGE_Y(u);
            addRect(rx - 2.0f, ry - 2.0f, rx + rw + 2.0f, ry + rh + 2.0f);
            if (panel == 0u) {
                panelRect(78.0f, footer, 114.0f, footer + 19.0f);
            } else if (panel == 1u) {
                panelRect(90.0f, 19.0f, 196.0f, 32.0f);
            }
        }
        hudLastStabilizePulse = stabilizePulse;
        if (!changed && overlay && w >= 480.0f && h >= 300.0f) {
            if (mode == 0u || mode == 2u) {
                // Thumb can extend beyond both ends of the timeline.
                addRect(timelineX - 3.0f*u, h - 35.0f*u, eqX + 28.0f*u, h - 9.0f*u);
            } else if (mode == 1u) {
                // Recent GPU history graph is a moving meter.
                addRect(254.0f, h - 35.0f, 320.0f, h - 9.0f);
            }
            if (periodic) {
                switch (hudRefreshGroup) {
                case 0: // Clock, FPS and GPU time, including both render-FPS displays.
                    if (mode == 0u || mode == 2u) {
                        addRect(13.0f*u, h - 35.0f*u, 78.0f*u, h - 19.0f*u);
                        addRect(eqX + 68.0f*u, h - 35.0f*u, eqX + 130.0f*u, h - 5.0f*u);
                    } else if (mode == 1u) {
                        addRect(10.0f, h - 32.0f, 77.0f, h - 15.0f);
                        addRect(188.0f, h - 32.0f, 253.0f, h - 15.0f);
                    }
                    if (mode < 2u && panel == 0u) {
                        panelRect(78.0f, footer, 114.0f, footer + 19.0f);
                        panelRect(compact ? 190.0f : 220.0f, footer, compact ? 220.0f : 260.0f, footer + 19.0f);
                    } else if (mode < 2u && panel == 1u) panelRect(90.0f, 19.0f, 196.0f, 32.0f);
                    break;
                case 1: // Hardware SIZE / MS / RATE and director counters.
                    if (mode < 2u && panel == 0u && !compact) {
                        panelRect(116.0f, 21.0f, 305.0f, 119.0f);
                        if (pc.interactiveMeta[1] >> 16u)
                            panelRect(56.0f, 139.0f + 4.0f * row, 119.0f, neuralTop);
                    }
                    break;
                case 2: // Sensors, CPU, bird count and PhysX timings.
                    if (mode < 2u && panel == 0u) {
                        panelRect(6.0f, sensor, compact ? 219.0f : 305.0f, cpu + 18.0f);
                        panelRect(80.0f, workout, compact ? 219.0f : 240.0f, flock);
                        panelRect(6.0f, physx, compact ? 219.0f : 305.0f, physx + 20.0f);
                    } else if (mode < 2u && panel == 1u) panelRect(6.0f, 33.0f, 225.0f, 60.0f);
                    break;
                default: // Neural values, benchmark readings and A/B comparison.
                    // Studio SPP convergence and the current film act are live text.
                    {
                        const uint32_t m = pc.interactiveMeta[0];
                        const bool studio = (m & (1u << 27u)) || (m & 7u) ||
                            ((m >> 9u) & 7u) || ((m >> 16u) & 255u) || ((m >> 24u) & 7u);
                        if (studio && mode != 3u && w >= 640.0f) {
                            const float sx = BOO_HUD_STUDIO_X(w, u);
                            const float sy = BOO_HUD_STUDIO_Y(h, mode, u);
                            addRect(sx + 90.0f*u, sy + 9.0f*u, sx + 119.0f*u, sy + 19.0f*u);
                            addRect(sx + 469.0f*u, sy + 9.0f*u, sx + 535.0f*u, sy + 19.0f*u);
                        }
                    }
                    if (mode < 2u && panel == 0u) {
                        // The frame-generation row can show the live presented multiplier.
                        if (!compact) panelRect(129.0f, 139.0f + 3.0f*row, 235.0f, 139.0f + 4.0f*row);
                        if (!compact) panelRect(165.0f, neuralTop, 225.0f, neuralRows);
                        panelRect(compact ? 59.0f : 105.0f, neuralRows, compact ? 110.0f : 235.0f, footer);
                    }
                    if (bench) {
                        const float panelHeight = panel == 1u ? 62.0f : panel == 2u ? 16.0f : BOO_HUD_BENCHMARK_TOP(physx) + 22.0f;
                        const float bx = BOO_HUD_BENCH_X(w, u);
                        const float by = BOO_HUD_BENCH_Y(BOO_HUD_BENCH_STACK(w, u), panelY, panelHeight*u, u);
                        addRect(bx + 53.0f*u, by + 6.0f*u, bx + 254.0f*u, by + 112.0f*u);
                    }
                    if (mode == 2u) {
                        const float* capLb = pc.letterboxRect;
                        const float au = BOO_HUD_AB_SCALE(h, capLb[2]);
                        const float ax = BOO_HUD_AB_LEFT_COORD(capLb[0], au);
                        const float ay = BOO_HUD_AB_LEFT_COORD(capLb[1], au);
                        addRect(ax + 95.0f*au, ay + 7.0f*au, ax + 256.0f*au, ay + 26.0f*au);
                    }
                    // Neural texture solo comparison has live quality and compression text.
                    if (mode < 2u && ((pc.neuralMeta[0] >> 8u) & 3u) == 2u) {
                        const float* fadeLb = pc.letterboxRect;
                        const float side = (std::min)(pc.swapchainAndCanvas[3] * 0.72f, pc.swapchainAndCanvas[2] * 0.30f);
                        const float gap = (pc.swapchainAndCanvas[2] - 3.0f * side) / 4.0f;
                        const float k = fadeLb[2] / (std::max)(pc.swapchainAndCanvas[2], 1.0f);
                        const float x = fadeLb[0] + (2.0f * gap + side) * k;
                        const float y = fadeLb[1] + (pc.swapchainAndCanvas[3] + side) * 0.5f * k + 12.0f*u;
                        addRect(x, y, x + 130.0f*u, y + 33.0f*u);
                    }
                    break;
                }
                hudRefreshGroup = (hudRefreshGroup + 1u) % 4u;
                hudCacheUpdatedMs = now;
            }
        }
        if (changed || !rects.empty()) {
            transitionResource(cmd, hudCache.Get(), D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE, D3D12_RESOURCE_STATE_RENDER_TARGET);
            const auto rtv = rtvAt(7);
            cmd->OMSetRenderTargets(1, &rtv, FALSE, nullptr);
            const D3D12_VIEWPORT cacheVp{0.0f, 0.0f, w, h, 0.0f, 1.0f};
            const D3D12_RECT cacheScissor{0, 0, static_cast<LONG>(hudCacheW), static_cast<LONG>(hudCacheH)};
            cmd->RSSetViewports(1, &cacheVp);
            cmd->SetPipelineState(clean ? psoHudCacheClean.Get() : psoHudCache.Get());
            cmd->SetGraphicsRootConstantBufferView(0, presentCbUpload->GetGPUVirtualAddress() + cbOffset);
            cmd->SetGraphicsRootDescriptorTable(1, srvGpuAt(14u));
            cmd->IASetPrimitiveTopology(D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
            if (changed) {
                cmd->RSSetScissorRects(1, &cacheScissor);
                cmd->DrawInstanced(3, 1, 0, 0);
                hudCacheKey = pc; hudInteractionSerial = ctx.hudInteractionSerial;
                hudCacheUpdatedMs = now; hudRefreshGroup = 0; hudCacheValid = true;
            } else {
                for (const auto& r : rects) {
                    cmd->RSSetScissorRects(1, &r);
                    cmd->DrawInstanced(3, 1, 0, 0);
                }
            }
            transitionResource(cmd, hudCache.Get(), D3D12_RESOURCE_STATE_RENDER_TARGET, D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE);
        }
        if (onscreen) pso = writeFrameInputs ? psoPresentCachedFg.Get() : psoPresentCached.Get();
    }
    if (captureTarget) cmd->OMSetRenderTargets(1, captureTarget, FALSE, nullptr);
    if (onscreen) {
        onscreen->bindSwapchainRenderTarget();
        if (writeFrameInputs && !onscreen->bindFrameGenerationTargets()) {
            writeFrameInputs = false;
            pso = cached ? psoPresentCached.Get() : (clean && psoPresentClean ? psoPresentClean.Get() : psoPresentHud.Get());
        }
    }
    // Partial cache draws leave a narrow scissor bound; present always covers the target.
    cmd->RSSetViewports(1, &vp);
    cmd->RSSetScissorRects(1, &scis);
    cmd->SetPipelineState(pso);
    cmd->SetGraphicsRootConstantBufferView(0, presentCbUpload->GetGPUVirtualAddress() + cbOffset);
    cmd->SetGraphicsRootDescriptorTable(1, srvGpuAt(14u)); // t0=canvasClean, t1=canvasAbCompare, t2=codecDecodedTex, t3=uiTextTex
    cmd->IASetPrimitiveTopology(D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    cmd->DrawInstanced(3, 1, 0, 0);
}

void M1TaipeiSliceEffect::render(const FrameContext& frame) {
    lastRenderHadSecondPass_ = false;
    if (!impl_ || !impl_->canvasClean || !impl_->canvasAbCompare) {
        throw std::runtime_error("M1TaipeiSliceEffect::render called without initialized canvas");
    }
    auto* cmd = static_cast<ID3D12GraphicsCommandList*>(d3d_.commandListRaw());
    auto* dev = static_cast<ID3D12Device*>(d3d_.deviceRaw());
    if (!cmd || !dev) {
        throw std::runtime_error("D3D12 command list or device is null");
    }

    const uint32_t slot = d3d_.currentBackBufferIndex();
    const bool canonDxr    = !disableRT_ && activeSpec_.allowDxr;
    const bool canonCuda   = !disableCUDA_ && activeSpec_.allowCuda;
    const bool canonTensor = !disableTensor_ && activeSpec_.allowTensor;
    FrameContext ctx = frame;
    ctx.qualityPreset = activeSpec_.id;
    AbCompareEngine abEngine = abCompareEngine_;
    float soloRatio = 0.5f;
    const bool soloTime = soloWipeTimeline(impl_->visualMode, ctx, abEngine, soloRatio);
    const bool soloVerified = soloTime && ((abEngine == AbCompareEngine::RT && canonDxr && impl_->liveRtStatus.status == BackendStatus::Accelerated) ||
        (abEngine == AbCompareEngine::CUDA && canonCuda && impl_->livePillars[1].hardwareVerified) ||
        (abEngine == AbCompareEngine::Tensor && impl_->neural && impl_->neural->stats().tensorCoresAvailable && ctx.neural.tensorCores && ctx.neural.runs(NeuralFeature::Shading) && !isOrbitalCutaway(impl_->visualMode, ctx)) ||
        (abEngine == AbCompareEngine::NPU && activeSpec_.allowNpu && hud_.directorBackend == DirectorHudBackend::Npu && !hud_.mood.isScriptedFallback && hud_.npuCompletedInferences > 0));
    if (soloVerified) {
        ctx.interactive.soloWipeActive = true;
        ctx.interactive.abSplitRatio = soloRatio;
    } else abEngine = abCompareEngine_;
    const bool abSplitActive = ctx.interactive.soloWipeActive || (ctx.showOverlay && ctx.hudMode == 2u);
    const bool effectiveCodecHijack = codecHijackActive_ || impl_->isCueSignalHijackAt(ctx.filmTimeSeconds);
    const bool codecViewActive = effectiveCodecHijack || (abSplitActive && abEngine == AbCompareEngine::Codec);
    impl_->prepareCodecFrame(codecViewActive, ctx.edition);

    if (codecViewActive && !disableCodec_) {
        impl_->ensureLiveAccelerators(d3d_, false, false, true);
    }
    const bool liveCodecReady = codecViewActive && !disableCodec_ && !d3d_.isWarp() && impl_->liveAccel.codecReadyNoWait();
    if (liveCodecReady && !impl_->externalNv12Active &&
        !impl_->ensureCodecReadbackResources(d3d_)) throw std::runtime_error("Could not allocate codec readback resources");
    if (codecViewActive && (impl_->externalNv12Active || liveCodecReady) &&
        !impl_->ensureCodecTextureResources(d3d_)) throw std::runtime_error("Could not allocate codec texture resources");

    const ActGrade frameGrade = evalFrameGrade(impl_->visualMode, ctx);
    // These comparisons change one producer. The lighting has to be resolved alike on both sides, or the wipe
    // would show a second difference that belongs to neither. The RT comparison differs in lighting by intent.
    const auto preAb = planAbComparison(
        abSplitActive, abEngine, canonDxr, canonCuda, canonTensor, soloVerified, sameProducersInComparisonForTest_, true);
    // 1. Render canonical CanvasClean once (timestamps 1..3 measure canonical live scene + particles + bloom + composite)
    impl_->recordScenePipelineToCanvas(
        d3d_, cmd, ctx, frameGrade,
        canonDxr, canonCuda, canonTensor,
        false, false,
        impl_->canvasClean.Get(), 5u,
        slot, true, true, preAb.compareDirector, soloVerified, false, preAb.matchedResolve);

    impl_->updateLiveRtStatus(disableRT_, activeSpec_.allowDxr);

    // 2. Live Codec Round-Trip (`V` Signal Hijack or `A` Codec A/B):
    //    Uses opt-in external 1280x720 NV12 media/camera frame when active, otherwise CanvasClean NV12 readback.
    if (codecViewActive) {
        constexpr size_t kNv12Bytes = 1280u * 720u * 3u / 2u;
        const bool wasHardware = impl_->codecHwTexValid;
        impl_->codecHwTexValid = false;
        impl_->livePillars[3] = {};
        if (impl_->externalNv12Active && impl_->externalNv12Buf.size() == kNv12Bytes) {
            LivePillarTelemetry vTel{};
            if (liveCodecReady && impl_->liveAccel.processCodecRoundTrip(
                    impl_->externalNv12Buf.data(), kNv12Bytes, false, impl_->codecStagingRgba, vTel) &&
                impl_->uploadCodecRgbaToGpu(cmd, slot, impl_->codecStagingRgba, true)) {
                impl_->livePillars[3] = vTel;
                impl_->externalTexUploaded = true;
            } else if (wasHardware || !impl_->externalTexUploaded || impl_->uploadedExternalSeq != impl_->externalNv12Seq) {
                // A delayed decode cannot serve as the current uncompressed substitute.
                impl_->convertExternalNv12ToRgba8(impl_->codecStagingRgba);
                impl_->externalTexUploaded = impl_->uploadCodecRgbaToGpu(cmd, slot, impl_->codecStagingRgba, false);
                impl_->uploadedExternalSeq = impl_->externalNv12Seq;
            }
        } else {
            impl_->externalTexUploaded = false;
            if (liveCodecReady) {
                if (impl_->nv12SlotReady[slot]) {
                    D3D12_RANGE rr{0, kNv12Bytes};
                    const uint8_t* nv12Ptr = nullptr;
                    if (SUCCEEDED(impl_->nv12ReadbackBuf[slot]->Map(
                            0, &rr, reinterpret_cast<void**>(const_cast<uint8_t**>(&nv12Ptr)))) && nv12Ptr) {
                        LivePillarTelemetry vTel{};
                        const bool ok = impl_->liveAccel.processCodecRoundTrip(
                            nv12Ptr, kNv12Bytes, false, impl_->codecStagingRgba, vTel);
                        D3D12_RANGE wr{0, 0};
                        impl_->nv12ReadbackBuf[slot]->Unmap(0, &wr);
                        if (ok && impl_->uploadCodecRgbaToGpu(cmd, slot, impl_->codecStagingRgba, true)) {
                            impl_->livePillars[3] = vTel;
                        }
                    }
                }
                impl_->recordNv12PackAndReadback(cmd, slot);
                impl_->nv12SlotReady[slot] = true;
            }
        }
    }

    impl_->updateLiveAuxiliaryStatuses(
        d3d_.isWarp(),
        disableCUDA_, activeSpec_.allowCuda,
        disableTensor_, activeSpec_.allowTensor,
        disableCodec_, codecViewActive);

    bool postSoloVerified = soloVerified;
    if (soloVerified && ((abEngine == AbCompareEngine::RT && impl_->liveRtStatus.status != BackendStatus::Accelerated) ||
                         (abEngine == AbCompareEngine::CUDA && !impl_->livePillars[1].hardwareVerified) ||
                         (abEngine == AbCompareEngine::Tensor && (!impl_->neural || !impl_->neural->stats().tensorCoresActive)))) {
        ctx = frame;
        abEngine = abCompareEngine_;
        postSoloVerified = false;
    }

    // 3. Single-variable A/B Split-Screen comparison pass into isolated canvasAbCompare (never touches CanvasClean!)
    const bool postAbSplitActive = ctx.interactive.soloWipeActive || (ctx.showOverlay && ctx.hudMode == 2u);
    const auto liveAb = planAbComparison(
        postAbSplitActive, abEngine, canonDxr, canonCuda, canonTensor,
        postSoloVerified, sameProducersInComparisonForTest_, false,
        impl_->liveRtStatus.status == BackendStatus::Accelerated,
        impl_->livePillars[1].hardwareVerified,
        impl_->livePillars[2].hardwareVerified);
    if (liveAb.secondPass) {
        lastRenderHadSecondPass_ = true;
        impl_->recordScenePipelineToCanvas(
            d3d_, cmd, ctx, frameGrade,
            liveAb.abDxr, liveAb.abCuda, liveAb.abTensor,
            liveAb.skipParticleSim, liveAb.skipTensorUpdate,
            impl_->canvasAbCompare.Get(), 6u,
            slot, false, false, liveAb.compareDirector,
            liveAb.secondPairedCapture, liveAb.soloNeuralComparison,
            preAb.matchedResolve && liveAb.matchedResolve); // The first side is drawn already; light this one alike.
    }

    // 4. Composite letterboxed swapchain output + Live Attribution HUD / 4-Pillar A-B Split
    const auto presentFormat=static_cast<DXGI_FORMAT>(d3d_.backBufferDxgiFormat());
    const bool fgInputs=impl_->presentPsoFormat == presentFormat && impl_->psoPresentWithMotionInputs &&
        d3d_.frameGenerationInputsNeeded();
    impl_->recordSwapchainPresentPass(
        dev, cmd,
        d3d_.width(), d3d_.height(),
        static_cast<DXGI_FORMAT>(d3d_.backBufferDxgiFormat()),
        d3d_.swapchainChannelBits(),
        slot, ctx, hud_, abEngine, codecHijackActive_, pathTracingState(), dlssState(), rayReconstructionState(), fgInputs, &d3d_);
    if (fgInputs) d3d_.finishFrameGenerationInputs();
}

BenchmarkReason M1TaipeiSliceEffect::drawBenchmarkFrame(
    const FrameContext& frame, const ResultsSample& sample, BenchmarkSnapshot& snapshot, double& milliseconds) {
    if (!d3d_.benchmark() || !impl_ || !impl_->trilogyMesh || !hasAllAuthoredSceneAssets())
        return BenchmarkReason::WorkloadChanged;
    const bool tour = d3d_.benchmark()->mode == BenchmarkMode::FilmTour;
    const uint32_t tourIndex = sample.kind == ResultsSampleKind::Warmup ? sample.tag :
        sample.tag - static_cast<uint32_t>(kResultsWarmupCount) + kFilmTourWarmupCount;
    const auto expected = tour ? filmTourSampleAt(snapshot.tourScene, tourIndex) : resultsSampleAt(sample.tag);
    const uint32_t expectedW = d3d_.benchmark()->targetWidth ? d3d_.benchmark()->targetWidth : 1280u;
    const uint32_t expectedH = d3d_.benchmark()->targetHeight ? d3d_.benchmark()->targetHeight : 720u;
    if (!expected || expected->sample48k != sample.sample48k || expected->kind != sample.kind ||
        frame.samplePosition != sample.sample48k ||
        impl_->canvasW != expectedW || impl_->canvasH != expectedH) return BenchmarkReason::WorkloadChanged;

    auto& scene = *impl_;
    const bool measured = sample.kind == ResultsSampleKind::Measured;
    if (measured && !scene.checkTimestamps) {
        // A distinct pair and readback offset for every measured tag. Warmup has no timing slots.
        auto* device = static_cast<ID3D12Device*>(d3d_.deviceRaw());
        D3D12_QUERY_HEAP_DESC heap{D3D12_QUERY_HEAP_TYPE_TIMESTAMP, 2u * kResultsMeasuredCount, 0};
        D3D12_HEAP_PROPERTIES properties{};
        properties.Type = D3D12_HEAP_TYPE_READBACK;
        D3D12_QUERY_HEAP_DESC visibility{D3D12_QUERY_HEAP_TYPE_OCCLUSION, 1, 0};
        const auto desc = makeBufferDesc((kResultsMeasuredCount * 2 + 1) * sizeof(uint64_t));
        if (!scene.gpuTimestampFreq || FAILED(device->CreateQueryHeap(&heap, IID_PPV_ARGS(&scene.checkTimestamps))) ||
            FAILED(device->CreateQueryHeap(&visibility, IID_PPV_ARGS(&scene.checkVisibility))) ||
            FAILED(device->CreateCommittedResource(&properties, D3D12_HEAP_FLAG_NONE, &desc,
                D3D12_RESOURCE_STATE_COPY_DEST, nullptr, IID_PPV_ARGS(&scene.checkReadback))))
            return BenchmarkReason::TimingUnavailable;
    }
    const auto query = measured ? 2u * (sample.tag - static_cast<uint32_t>(kResultsWarmupCount)) : 0u;
    const auto offset = static_cast<size_t>(query) * sizeof(uint64_t);
    constexpr auto visibilityOffset = kResultsMeasuredCount * 2 * sizeof(uint64_t);
    scene.particleQueryRecorded = false;
    const bool trace = frame.pathTracing != PathTracingLevel::Off;
    const ActGrade frameGrade = evalFrameGrade(scene.visualMode, frame);
    if (!d3d_.executeSingleCommandListAndWait([&](void* raw) {
        auto* cmd = static_cast<ID3D12GraphicsCommandList*>(raw);
        if (measured) cmd->EndQuery(scene.checkTimestamps.Get(), D3D12_QUERY_TYPE_TIMESTAMP, query);
        scene.recordScenePipelineToCanvas(d3d_, cmd, frame, frameGrade, trace, false, false, false, false,
            scene.canvasClean.Get(), 5u, kHeadlessSlot, true, false, false);
        if (measured) {
            cmd->EndQuery(scene.checkTimestamps.Get(), D3D12_QUERY_TYPE_TIMESTAMP, query + 1);
            cmd->ResolveQueryData(scene.checkTimestamps.Get(), D3D12_QUERY_TYPE_TIMESTAMP, query, 2,
                scene.checkReadback.Get(), offset);
            if (scene.particleQueryRecorded) cmd->ResolveQueryData(scene.checkVisibility.Get(),
                D3D12_QUERY_TYPE_BINARY_OCCLUSION, 0, 1, scene.checkReadback.Get(), visibilityOffset);
        }
    })) return d3d_.checkDeviceHealthy() ? BenchmarkReason::RendererFailed : BenchmarkReason::GraphicsReset;

    scene.trilogyMesh->retire(kHeadlessSlot);
    const auto stats = scene.trilogyMesh->lastCityDrawStats();
    if (!tour && (!stats.rasterBatches || !stats.activeInstances || scene.orbitalViewActive))
        return BenchmarkReason::WorkloadChanged;
    if (!measured) return BenchmarkReason::None;

    auto& evidence = snapshot.evidence;
    evidence[static_cast<size_t>(BenchmarkFeature::Film)] = BenchmarkEvidence::FilmGpu;
    // These dispatches supplied inputs to this retired mesh pass and particle draw.
    const auto shaderOutput = [&](size_t pillar) {
        const auto& work = scene.livePillars[pillar];
        return work.activeInScene && work.status == BackendStatus::Substituted && work.workloadItems > 0 ?
            BenchmarkEvidence::HlslGpu : BenchmarkEvidence::Unknown;
    };
    // Preserve a contribution observed on any retired, measured frame.
    if (scene.trilogyMesh->neuralMaterialDrawn())
        evidence[static_cast<size_t>(BenchmarkFeature::NeuralMaterial)] = shaderOutput(2);
    evidence[static_cast<size_t>(BenchmarkFeature::Director)] = BenchmarkEvidence::ScriptedCpu;
    evidence[static_cast<size_t>(BenchmarkFeature::Codec)] = BenchmarkEvidence::Off;
    const bool pathRan = scene.trilogyMesh->highPathExecuted() && scene.trilogyMesh->queriedRays() > 0 &&
                         pathTracingState() == RendererFeatureState::Active;
    evidence[static_cast<size_t>(BenchmarkFeature::Lighting)] = pathRan ? BenchmarkEvidence::PathTracingGpu :
        ((scene.orbitalViewActive || stats.rayInstances == 0) ? BenchmarkEvidence::RasterGpu : BenchmarkEvidence::Unknown);
    const bool dlss = frame.dlssMode == DlssMode::Quality;
    const bool dlssRan = dlssState() == RendererFeatureState::Active && dlssInputWidth() && dlssInputHeight() &&
                         dlssInputWidth() < scene.canvasW && dlssInputHeight() < scene.canvasH;
    const bool expectRr = d3d_.benchmark()->rayReconstruction;
    const bool rrRan = rayReconstructionState() == RendererFeatureState::Active;
    evidence[static_cast<size_t>(BenchmarkFeature::Upscaling)] = dlssRan ? BenchmarkEvidence::DlssGpu :
        (dlss ? BenchmarkEvidence::Failed : BenchmarkEvidence::Off);
    if (dlss && !dlssRan) return BenchmarkReason::DlssInitFailed;
    if (expectRr && !rrRan) return BenchmarkReason::DlssInitFailed;
    if (trace != pathRan || (!trace && !scene.orbitalViewActive && stats.rayInstances) || dlss != dlssRan ||
        (!expectRr && rrRan))
        return BenchmarkReason::WorkloadChanged;
    const uint32_t inputW = dlss ? dlssInputWidth() : scene.canvasW;
    const uint32_t inputH = dlss ? dlssInputHeight() : scene.canvasH;
    if (snapshot.measuredCount && (snapshot.inputWidth != inputW || snapshot.inputHeight != inputH))
        return BenchmarkReason::WorkloadChanged;
    snapshot.inputWidth = inputW;
    snapshot.inputHeight = inputH;

    const D3D12_RANGE read{offset, visibilityOffset + sizeof(uint64_t)};
    void* mapped = nullptr;
    if (FAILED(scene.checkReadback->Map(0, &read, &mapped)) || !mapped)
        return BenchmarkReason::TimingUnavailable;
    uint64_t ticks[2]{};
    const auto* bytes = static_cast<const uint8_t*>(mapped);
    std::memcpy(ticks, bytes + offset, sizeof(ticks));
    uint64_t visible = 0;
    if (scene.particleQueryRecorded) std::memcpy(&visible, bytes + visibilityOffset, sizeof(visible));
    auto& particles = evidence[static_cast<size_t>(BenchmarkFeature::Particles)];
    if (visible) particles = shaderOutput(1);
    else if (particles == BenchmarkEvidence::Unknown) particles = BenchmarkEvidence::NotExercised;
    const D3D12_RANGE written{0, 0};
    scene.checkReadback->Unmap(0, &written);
    if (ticks[1] < ticks[0] || (ticks[0] == 0 && ticks[1] == 0)) return BenchmarkReason::TimingUnavailable;
    milliseconds = static_cast<double>(ticks[1] - ticks[0]) * 1000.0 / static_cast<double>(scene.gpuTimestampFreq);
    return BenchmarkReason::None;
}

BenchmarkReason M1TaipeiSliceEffect::drawRenderTestFrame(const FrameContext& frame, double& milliseconds) {
    milliseconds = 0.0;
    if (!d3d_.benchmark() || d3d_.benchmark()->mode != BenchmarkMode::RenderTest || !impl_ ||
        !impl_->trilogyMesh || !hasAllAuthoredSceneAssets() || !frame.interactive.accumulate ||
        !frame.interactive.renderTileEnabled || !frame.interactive.renderTileWidth ||
        !frame.interactive.renderTileHeight || frame.interactive.renderTileX >= impl_->canvasW ||
        frame.interactive.renderTileY >= impl_->canvasH ||
        frame.interactive.renderTileWidth > impl_->canvasW - frame.interactive.renderTileX ||
        frame.interactive.renderTileHeight > impl_->canvasH - frame.interactive.renderTileY)
        return BenchmarkReason::WorkloadChanged;
    auto& scene = *impl_;
    if (!scene.checkTimestamps) {
        auto* device = static_cast<ID3D12Device*>(d3d_.deviceRaw());
        D3D12_QUERY_HEAP_DESC heap{D3D12_QUERY_HEAP_TYPE_TIMESTAMP, 2u, 0};
        D3D12_HEAP_PROPERTIES properties{};
        properties.Type = D3D12_HEAP_TYPE_READBACK;
        const auto desc = makeBufferDesc(2u * sizeof(uint64_t));
        if (!scene.gpuTimestampFreq || FAILED(device->CreateQueryHeap(&heap, IID_PPV_ARGS(&scene.checkTimestamps))) ||
            FAILED(device->CreateCommittedResource(&properties, D3D12_HEAP_FLAG_NONE, &desc,
                D3D12_RESOURCE_STATE_COPY_DEST, nullptr, IID_PPV_ARGS(&scene.checkReadback))))
            return BenchmarkReason::TimingUnavailable;
    }
    const ActGrade frameGrade = evalFrameGrade(scene.visualMode, frame);
    if (!d3d_.executeSingleCommandListAndWait([&](void* raw) {
        auto* cmd = static_cast<ID3D12GraphicsCommandList*>(raw);
        cmd->EndQuery(scene.checkTimestamps.Get(), D3D12_QUERY_TYPE_TIMESTAMP, 0);
        scene.recordScenePipelineToCanvas(d3d_, cmd, frame, frameGrade,
            frame.pathTracing != PathTracingLevel::Off, false, false, false, false,
            scene.canvasClean.Get(), 5u, kHeadlessSlot, true, false, false);
        cmd->EndQuery(scene.checkTimestamps.Get(), D3D12_QUERY_TYPE_TIMESTAMP, 1);
        cmd->ResolveQueryData(scene.checkTimestamps.Get(), D3D12_QUERY_TYPE_TIMESTAMP, 0, 2,
            scene.checkReadback.Get(), 0);
    })) return d3d_.checkDeviceHealthy() ? BenchmarkReason::RendererFailed : BenchmarkReason::GraphicsReset;
    scene.trilogyMesh->retire(kHeadlessSlot);
    const auto stats = scene.trilogyMesh->lastCityDrawStats();
    if (!stats.rasterBatches || !stats.activeInstances || scene.orbitalViewActive)
        return BenchmarkReason::WorkloadChanged;
    const bool trace = frame.pathTracing != PathTracingLevel::Off;
    if (trace && pathTracingState() != RendererFeatureState::Active)
        return BenchmarkReason::WorkloadChanged;
    D3D12_RANGE read{0, 2u * sizeof(uint64_t)};
    void* mapped = nullptr;
    if (FAILED(scene.checkReadback->Map(0, &read, &mapped)) || !mapped) return BenchmarkReason::TimingUnavailable;
    uint64_t ticks[2]{};
    std::memcpy(ticks, mapped, sizeof(ticks));
    const D3D12_RANGE written{0, 0};
    scene.checkReadback->Unmap(0, &written);
    if (ticks[1] < ticks[0] || (!ticks[0] && !ticks[1])) return BenchmarkReason::TimingUnavailable;
    milliseconds = static_cast<double>(ticks[1] - ticks[0]) * 1000.0 / static_cast<double>(scene.gpuTimestampFreq);
    return BenchmarkReason::None;
}

bool M1TaipeiSliceEffect::renderHeadlessCanvasForTest(
    const FrameContext& ctx,
    std::vector<uint8_t>& outRgba,
    uint32_t& outWidth,
    uint32_t& outHeight,
    std::string* outError,
    std::vector<uint32_t>* outRgb10) {
    if (!impl_ || !impl_->canvasClean || !impl_->canvasAbCompare) {
        if (outError) *outError = "M1TaipeiSliceEffect canvas is not initialized";
        return false;
    }

    auto* dev = static_cast<ID3D12Device*>(d3d_.deviceRaw());
    if (!dev) {
        if (outError) *outError = "D3D12 device is null";
        return false;
    }

    const D3D12_RESOURCE_DESC cleanDesc = impl_->canvasClean->GetDesc();
    D3D12_PLACED_SUBRESOURCE_FOOTPRINT footprint{};
    UINT numRows = 0;
    UINT64 rowSizeBytes = 0;
    UINT64 totalBytes = 0;
    dev->GetCopyableFootprints(&cleanDesc, 0, 1, 0, &footprint, &numRows, &rowSizeBytes, &totalBytes);

    D3D12_HEAP_PROPERTIES rbHeap{};
    rbHeap.Type = D3D12_HEAP_TYPE_READBACK;
    const D3D12_RESOURCE_DESC rbDesc = makeBufferDesc(totalBytes);
    ComPtr<ID3D12Resource> readbackTexBuf;
    ComPtr<ID3D12Resource> readbackAbBuf;
    if (FAILED(dev->CreateCommittedResource(
            &rbHeap, D3D12_HEAP_FLAG_NONE, &rbDesc,
            D3D12_RESOURCE_STATE_COPY_DEST, nullptr, IID_PPV_ARGS(&readbackTexBuf))) || !readbackTexBuf) {
        if (outError) *outError = "Failed to allocate headless CanvasClean readback buffer";
        return false;
    }

    const bool canonDxr    = !disableRT_ && activeSpec_.allowDxr;
    const bool canonCuda   = !disableCUDA_ && activeSpec_.allowCuda;
    const bool canonTensor = !disableTensor_ && activeSpec_.allowTensor;
    const bool wantAbSplice = ctx.showOverlay && (ctx.hudMode == 2u) && (abCompareEngine_ != AbCompareEngine::Codec);
    const auto ab = planAbComparison(
        wantAbSplice, abCompareEngine_, canonDxr, canonCuda, canonTensor, false, sameProducersInComparisonForTest_, true);
    if (wantAbSplice) {
        if (FAILED(dev->CreateCommittedResource(
                &rbHeap, D3D12_HEAP_FLAG_NONE, &rbDesc,
                D3D12_RESOURCE_STATE_COPY_DEST, nullptr, IID_PPV_ARGS(&readbackAbBuf))) || !readbackAbBuf) {
            if (outError) *outError = "Failed to allocate headless CanvasAbCompare readback buffer";
            return false;
        }
    }

    impl_->slotPending = {};
    ++impl_->dxrGeneration;

    const ActGrade frameGrade = evalFrameGrade(impl_->visualMode, ctx);
    const bool execOk = d3d_.executeSingleCommandListAndWait([&](void* rawCmd) {
        auto* cmd = static_cast<ID3D12GraphicsCommandList*>(rawCmd);
        impl_->recordScenePipelineToCanvas(
            d3d_, cmd, ctx, frameGrade,
            canonDxr, canonCuda, canonTensor,
            false, false,
            impl_->canvasClean.Get(), 5u,
            kHeadlessSlot, true, false, ab.compareDirector, false, false, ab.matchedResolve);

        if (ab.secondPass) {
            impl_->recordScenePipelineToCanvas(
                d3d_, cmd, ctx, frameGrade,
                ab.abDxr, ab.abCuda, ab.abTensor,
                ab.skipParticleSim, ab.skipTensorUpdate,
                impl_->canvasAbCompare.Get(), 6u,
                kHeadlessSlot, false, false, ab.compareDirector, false, false, ab.matchedResolve);
        }

        transitionResource(cmd, impl_->canvasClean.Get(), kCanvasReadState, D3D12_RESOURCE_STATE_COPY_SOURCE);
        D3D12_TEXTURE_COPY_LOCATION srcLoc{};
        srcLoc.pResource = impl_->canvasClean.Get();
        srcLoc.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
        srcLoc.SubresourceIndex = 0;

        D3D12_TEXTURE_COPY_LOCATION dstLoc{};
        dstLoc.pResource = readbackTexBuf.Get();
        dstLoc.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;
        dstLoc.PlacedFootprint = footprint;
        cmd->CopyTextureRegion(&dstLoc, 0, 0, 0, &srcLoc, nullptr);
        transitionResource(cmd, impl_->canvasClean.Get(), D3D12_RESOURCE_STATE_COPY_SOURCE, kCanvasReadState);

        if (wantAbSplice && readbackAbBuf) {
            transitionResource(cmd, impl_->canvasAbCompare.Get(), kCanvasReadState, D3D12_RESOURCE_STATE_COPY_SOURCE);
            D3D12_TEXTURE_COPY_LOCATION srcAb{};
            srcAb.pResource = impl_->canvasAbCompare.Get();
            srcAb.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
            srcAb.SubresourceIndex = 0;
            D3D12_TEXTURE_COPY_LOCATION dstAb{};
            dstAb.pResource = readbackAbBuf.Get();
            dstAb.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;
            dstAb.PlacedFootprint = footprint;
            cmd->CopyTextureRegion(&dstAb, 0, 0, 0, &srcAb, nullptr);
            transitionResource(cmd, impl_->canvasAbCompare.Get(), D3D12_RESOURCE_STATE_COPY_SOURCE, kCanvasReadState);
        }
    }, outError);

    if (!execOk) return false;

    impl_->retireVerifySlot(0u);
    impl_->readRtTimestampSlot(kHeadlessSlot);
    impl_->updateLiveRtStatus(disableRT_, activeSpec_.allowDxr);
    impl_->updateLiveAuxiliaryStatuses(
        d3d_.isWarp(),
        disableCUDA_, activeSpec_.allowCuda,
        disableTensor_, activeSpec_.allowTensor,
        disableCodec_, codecHijackActive_);

    outWidth = impl_->canvasW;
    outHeight = impl_->canvasH;
    if (!unpackRgb10ReadbackBuffer(readbackTexBuf.Get(), footprint, totalBytes, outWidth, outHeight, outRgba, outRgb10, outError)) {
        return false;
    }

    if (wantAbSplice && readbackAbBuf) {
        bool hwLeftVerified = false;
        if (abCompareEngine_ == AbCompareEngine::RT)          hwLeftVerified = (impl_->liveRtStatus.status == BackendStatus::Accelerated);
        else if (abCompareEngine_ == AbCompareEngine::CUDA)   hwLeftVerified = impl_->livePillars[1].hardwareVerified;
        else if (abCompareEngine_ == AbCompareEngine::Tensor) hwLeftVerified = impl_->livePillars[2].hardwareVerified;

        if (hwLeftVerified || abCompareEngine_ == AbCompareEngine::NPU) {
            std::vector<uint8_t> abRgba;
            std::vector<uint32_t> abRgb10;
            if (!unpackRgb10ReadbackBuffer(
                    readbackAbBuf.Get(), footprint, totalBytes, outWidth, outHeight,
                    abRgba, outRgb10 ? &abRgb10 : nullptr, outError)) {
                return false;
            }
            const float split = std::clamp(ctx.interactive.abSplitRatio, 0.05f, 0.95f);
            const uint32_t splitX = static_cast<uint32_t>(std::ceil(static_cast<float>(outWidth) * split - 0.5f));
            for (uint32_t y = 0; y < outHeight; ++y) {
                const size_t rowStart = (static_cast<size_t>(y) * outWidth + splitX) * 4u;
                const size_t copyBytes = static_cast<size_t>(outWidth - splitX) * 4u;
                std::memcpy(outRgba.data() + rowStart, abRgba.data() + rowStart, copyBytes);
                if (outRgb10 && abRgb10.size() == outRgb10->size()) {
                    const size_t pStart = static_cast<size_t>(y) * outWidth + splitX;
                    std::copy_n(abRgb10.data() + pStart, outWidth - splitX, outRgb10->data() + pStart);
                }
            }
        }
    }
    return true;
}

bool M1TaipeiSliceEffect::readSceneHdrFiniteForTest(uint64_t& nonFiniteComponents, std::string* error) {
    nonFiniteComponents = 0;
    if (!impl_ || !impl_->sceneHdr || !d3d_.deviceRaw()) {
        if (error) *error = "SceneHDR is not initialized";
        return false;
    }
    auto* dev = static_cast<ID3D12Device*>(d3d_.deviceRaw());
    const auto desc = impl_->sceneHdr->GetDesc();
    if (desc.Format != DXGI_FORMAT_R16G16B16A16_FLOAT) {
        if (error) *error = "SceneHDR finite gate requires FP16 RGBA";
        return false;
    }
    D3D12_PLACED_SUBRESOURCE_FOOTPRINT footprint{};
    UINT64 bytes = 0;
    dev->GetCopyableFootprints(&desc, 0, 1, 0, &footprint, nullptr, nullptr, &bytes);
    D3D12_HEAP_PROPERTIES hp{};
    hp.Type = D3D12_HEAP_TYPE_READBACK;
    const auto rd = makeBufferDesc(bytes);
    ComPtr<ID3D12Resource> readback;
    if (FAILED(dev->CreateCommittedResource(&hp, D3D12_HEAP_FLAG_NONE, &rd,
            D3D12_RESOURCE_STATE_COPY_DEST, nullptr, IID_PPV_ARGS(&readback)))) {
        if (error) *error = "Unable to allocate FP16 readback";
        return false;
    }
    if (!d3d_.executeSingleCommandListAndWait([&](void* raw) {
        auto* cmd = static_cast<ID3D12GraphicsCommandList*>(raw);
        transitionResource(cmd, impl_->sceneHdr.Get(), D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE,
                           D3D12_RESOURCE_STATE_COPY_SOURCE);
        D3D12_TEXTURE_COPY_LOCATION src{};
        src.pResource = impl_->sceneHdr.Get();
        src.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
        D3D12_TEXTURE_COPY_LOCATION dst{};
        dst.pResource = readback.Get();
        dst.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;
        dst.PlacedFootprint = footprint;
        cmd->CopyTextureRegion(&dst, 0, 0, 0, &src, nullptr);
        transitionResource(cmd, impl_->sceneHdr.Get(), D3D12_RESOURCE_STATE_COPY_SOURCE,
                           D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE);
    }, error)) return false;
    void* mapped = nullptr;
    D3D12_RANGE range{0, static_cast<SIZE_T>(bytes)};
    if (FAILED(readback->Map(0, &range, &mapped)) || !mapped) {
        if (error) *error = "Unable to map FP16 readback";
        return false;
    }
    for (UINT y = 0; y < desc.Height; ++y) {
        const auto* row = reinterpret_cast<const uint16_t*>(static_cast<const uint8_t*>(mapped)
            + footprint.Offset + static_cast<size_t>(y) * footprint.Footprint.RowPitch);
        for (UINT64 x = 0; x < desc.Width * 4; ++x) {
            // IEEE binary16 exponent all-ones is Infinity or NaN, independent of sign/mantissa.
            if ((row[x] & 0x7c00u) == 0x7c00u) ++nonFiniteComponents;
        }
    }
    D3D12_RANGE written{0, 0};
    readback->Unmap(0, &written);
    return true;
}

bool M1TaipeiSliceEffect::readLastRenderedCanvasForTest(
    std::vector<uint8_t>& outRgba,
    uint32_t& outWidth,
    uint32_t& outHeight,
    std::string* outError,
    std::vector<uint32_t>* outRgb10,
    bool comparisonCanvas) {
    auto* canvas = impl_ ? (comparisonCanvas ? impl_->canvasAbCompare.Get() : impl_->canvasClean.Get()) : nullptr;
    if (!canvas) {
        if (outError) *outError = "M1TaipeiSliceEffect canvas is not initialized";
        return false;
    }

    const bool ready = d3d_.waitForGpu("waitForGpu: canvas readback");
    if (!d3d_.checkDeviceHealthy(outError)) return false;
    if (!ready) {
        if (outError) *outError = "Canvas readback fence unavailable";
        return false;
    }

    auto* dev = static_cast<ID3D12Device*>(d3d_.deviceRaw());
    if (!dev) {
        if (outError) *outError = "D3D12 device is null";
        return false;
    }

    const D3D12_RESOURCE_DESC cleanDesc = canvas->GetDesc();
    D3D12_PLACED_SUBRESOURCE_FOOTPRINT footprint{};
    UINT numRows = 0;
    UINT64 rowSizeBytes = 0;
    UINT64 totalBytes = 0;
    dev->GetCopyableFootprints(&cleanDesc, 0, 1, 0, &footprint, &numRows, &rowSizeBytes, &totalBytes);

    D3D12_HEAP_PROPERTIES rbHeap{};
    rbHeap.Type = D3D12_HEAP_TYPE_READBACK;
    const D3D12_RESOURCE_DESC rbDesc = makeBufferDesc(totalBytes);
    ComPtr<ID3D12Resource> readbackTexBuf;
    if (FAILED(dev->CreateCommittedResource(
            &rbHeap, D3D12_HEAP_FLAG_NONE, &rbDesc,
            D3D12_RESOURCE_STATE_COPY_DEST, nullptr, IID_PPV_ARGS(&readbackTexBuf))) || !readbackTexBuf) {
        if (outError) *outError = "Failed to allocate live CanvasClean readback buffer";
        return false;
    }

    const bool execOk = d3d_.executeSingleCommandListAndWait([&](void* rawCmd) {
        auto* cmd = static_cast<ID3D12GraphicsCommandList*>(rawCmd);
        transitionResource(cmd, canvas, kCanvasReadState, D3D12_RESOURCE_STATE_COPY_SOURCE);
        D3D12_TEXTURE_COPY_LOCATION srcLoc{};
        srcLoc.pResource = canvas;
        srcLoc.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
        srcLoc.SubresourceIndex = 0;

        D3D12_TEXTURE_COPY_LOCATION dstLoc{};
        dstLoc.pResource = readbackTexBuf.Get();
        dstLoc.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;
        dstLoc.PlacedFootprint = footprint;

        cmd->CopyTextureRegion(&dstLoc, 0, 0, 0, &srcLoc, nullptr);
        transitionResource(cmd, canvas, D3D12_RESOURCE_STATE_COPY_SOURCE, kCanvasReadState);
    }, outError);

    if (!execOk) return false;

    outWidth = impl_->canvasW;
    outHeight = impl_->canvasH;
    return unpackRgb10ReadbackBuffer(
        readbackTexBuf.Get(), footprint, totalBytes, outWidth, outHeight, outRgba, outRgb10, outError);
}

bool M1TaipeiSliceEffect::renderHeadlessAbCompareForTest(
    const FrameContext& ctx,
    std::vector<uint8_t>& outCleanRgba,
    std::vector<uint8_t>& outAbCompareRgba,
    uint32_t& outWidth,
    uint32_t& outHeight,
    std::string* outError,
    std::vector<uint32_t>* outCleanRgb10,
    std::vector<uint32_t>* outAbCompareRgb10) {
    if (!impl_ || !impl_->canvasClean || !impl_->canvasAbCompare) {
        if (outError) *outError = "M1TaipeiSliceEffect canvas bundle is not initialized";
        return false;
    }

    auto* dev = static_cast<ID3D12Device*>(d3d_.deviceRaw());
    if (!dev) {
        if (outError) *outError = "D3D12 device is null";
        return false;
    }

    const D3D12_RESOURCE_DESC cleanDesc = impl_->canvasClean->GetDesc();
    D3D12_PLACED_SUBRESOURCE_FOOTPRINT footprint{};
    UINT numRows = 0;
    UINT64 rowSizeBytes = 0;
    UINT64 totalBytes = 0;
    dev->GetCopyableFootprints(&cleanDesc, 0, 1, 0, &footprint, &numRows, &rowSizeBytes, &totalBytes);

    D3D12_HEAP_PROPERTIES rbHeap{};
    rbHeap.Type = D3D12_HEAP_TYPE_READBACK;
    const D3D12_RESOURCE_DESC rbDesc = makeBufferDesc(totalBytes);
    ComPtr<ID3D12Resource> rbClean;
    ComPtr<ID3D12Resource> rbAb;
    if (FAILED(dev->CreateCommittedResource(&rbHeap, D3D12_HEAP_FLAG_NONE, &rbDesc, D3D12_RESOURCE_STATE_COPY_DEST, nullptr, IID_PPV_ARGS(&rbClean))) ||
        FAILED(dev->CreateCommittedResource(&rbHeap, D3D12_HEAP_FLAG_NONE, &rbDesc, D3D12_RESOURCE_STATE_COPY_DEST, nullptr, IID_PPV_ARGS(&rbAb)))) {
        if (outError) *outError = "Failed to allocate A/B readback buffers";
        return false;
    }

    const bool canonDxr    = !disableRT_ && activeSpec_.allowDxr;
    const bool canonCuda   = !disableCUDA_ && activeSpec_.allowCuda;
    const bool canonTensor = !disableTensor_ && activeSpec_.allowTensor;
    const bool sameProducers = sameProducersInComparisonForTest_;
    const bool abDxr       = (abCompareEngine_ == AbCompareEngine::RT)     ? false : canonDxr;
    const bool abCuda      = (abCompareEngine_ == AbCompareEngine::CUDA && !sameProducers)   ? false : canonCuda;
    const bool abTensor    = (abCompareEngine_ == AbCompareEngine::Tensor && !sameProducers) ? false : canonTensor;
    const bool matchedResolve =
        abCompareEngine_ == AbCompareEngine::CUDA || abCompareEngine_ == AbCompareEngine::Tensor;

    impl_->slotPending = {};
    ++impl_->dxrGeneration;

    const ActGrade frameGrade = evalFrameGrade(impl_->visualMode, ctx);
    const bool execOk = d3d_.executeSingleCommandListAndWait([&](void* rawCmd) {
        auto* cmd = static_cast<ID3D12GraphicsCommandList*>(rawCmd);
        impl_->recordScenePipelineToCanvas(
            d3d_, cmd, ctx, frameGrade,
            canonDxr, canonCuda, canonTensor,
            false, false,
            impl_->canvasClean.Get(), 5u,
            kHeadlessSlot, true, false, abCompareEngine_ == AbCompareEngine::NPU, true, false, matchedResolve);

        impl_->recordScenePipelineToCanvas(
            d3d_, cmd, ctx, frameGrade,
            abDxr, abCuda, abTensor,
            abCuda == canonCuda, abTensor == canonTensor,
            impl_->canvasAbCompare.Get(), 6u,
            kHeadlessSlot, false, false, abCompareEngine_ == AbCompareEngine::NPU, false, false, matchedResolve);

        transitionResource(cmd, impl_->canvasClean.Get(), kCanvasReadState, D3D12_RESOURCE_STATE_COPY_SOURCE);
        transitionResource(cmd, impl_->canvasAbCompare.Get(), kCanvasReadState, D3D12_RESOURCE_STATE_COPY_SOURCE);

        D3D12_TEXTURE_COPY_LOCATION srcClean{};
        srcClean.pResource = impl_->canvasClean.Get();
        srcClean.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
        srcClean.SubresourceIndex = 0;
        D3D12_TEXTURE_COPY_LOCATION dstClean{};
        dstClean.pResource = rbClean.Get();
        dstClean.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;
        dstClean.PlacedFootprint = footprint;
        cmd->CopyTextureRegion(&dstClean, 0, 0, 0, &srcClean, nullptr);

        D3D12_TEXTURE_COPY_LOCATION srcAb{};
        srcAb.pResource = impl_->canvasAbCompare.Get();
        srcAb.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
        srcAb.SubresourceIndex = 0;
        D3D12_TEXTURE_COPY_LOCATION dstAb{};
        dstAb.pResource = rbAb.Get();
        dstAb.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;
        dstAb.PlacedFootprint = footprint;
        cmd->CopyTextureRegion(&dstAb, 0, 0, 0, &srcAb, nullptr);

        transitionResource(cmd, impl_->canvasClean.Get(), D3D12_RESOURCE_STATE_COPY_SOURCE, kCanvasReadState);
        transitionResource(cmd, impl_->canvasAbCompare.Get(), D3D12_RESOURCE_STATE_COPY_SOURCE, kCanvasReadState);
    }, outError);

    if (!execOk) return false;

    impl_->retireVerifySlot(0u);
    impl_->readRtTimestampSlot(kHeadlessSlot);
    impl_->updateLiveRtStatus(disableRT_, activeSpec_.allowDxr);
    impl_->updateLiveAuxiliaryStatuses(
        d3d_.isWarp(),
        disableCUDA_, activeSpec_.allowCuda,
        disableTensor_, activeSpec_.allowTensor,
        disableCodec_, codecHijackActive_);

    outWidth = impl_->canvasW;
    outHeight = impl_->canvasH;
    return unpackRgb10ReadbackBuffer(rbClean.Get(), footprint, totalBytes, outWidth, outHeight, outCleanRgba, outCleanRgb10, outError) &&
           unpackRgb10ReadbackBuffer(rbAb.Get(), footprint, totalBytes, outWidth, outHeight, outAbCompareRgba, outAbCompareRgb10, outError);
}

bool M1TaipeiSliceEffect::renderHeadlessPresentedFrameForTest(
    const FrameContext& frame,
    const HudTelemetrySnapshot& hud,
    uint32_t presentWidth,
    uint32_t presentHeight,
    std::vector<uint8_t>& outPresentedRgba,
    std::string* outError,
    SoloWipeCaptureStatus* wipeStatus) {
    if (wipeStatus) *wipeStatus = {};
    if (!impl_ || !impl_->canvasClean || !impl_->canvasAbCompare) {
        if (outError) *outError = "M1TaipeiSliceEffect canvas bundle is not initialized";
        return false;
    }
    auto* dev = static_cast<ID3D12Device*>(d3d_.deviceRaw());
    if (!dev) {
        if (outError) *outError = "D3D12 device is null";
        return false;
    }

    presentWidth  = std::clamp<uint32_t>(presentWidth, 320u, 3840u);
    presentHeight = std::clamp<uint32_t>(presentHeight, 180u, 2160u);

    const bool canonDxr    = !disableRT_ && activeSpec_.allowDxr;
    const bool canonCuda   = !disableCUDA_ && activeSpec_.allowCuda;
    const bool canonTensor = !disableTensor_ && activeSpec_.allowTensor;
    FrameContext ctx = frame;
    ctx.qualityPreset = activeSpec_.id;
    AbCompareEngine abEngine = abCompareEngine_;
    float soloRatio = 0.5f;
    const bool soloTime = soloWipeTimeline(impl_->visualMode, ctx, abEngine, soloRatio);
    const bool soloVerified = soloTime && ((abEngine == AbCompareEngine::RT && canonDxr && impl_->liveRtStatus.status == BackendStatus::Accelerated) ||
        (abEngine == AbCompareEngine::CUDA && canonCuda && impl_->livePillars[1].hardwareVerified) ||
        (abEngine == AbCompareEngine::Tensor && impl_->neural && impl_->neural->stats().tensorCoresAvailable && ctx.neural.tensorCores && ctx.neural.runs(NeuralFeature::Shading) && !isOrbitalCutaway(impl_->visualMode, ctx)) ||
        (abEngine == AbCompareEngine::NPU && activeSpec_.allowNpu && hud.directorBackend == DirectorHudBackend::Npu && !hud.mood.isScriptedFallback && hud.npuCompletedInferences > 0));
    if (soloVerified) {
        ctx.interactive.soloWipeActive = true;
        ctx.interactive.abSplitRatio = soloRatio;
    } else abEngine = abCompareEngine_;
    const bool abSplitActive = ctx.interactive.soloWipeActive || (ctx.showOverlay && ctx.hudMode == 2u);
    const bool effectiveCodecHijack = codecHijackActive_ || impl_->isCueSignalHijackAt(ctx.filmTimeSeconds);
    const bool codecViewActive = effectiveCodecHijack || (abSplitActive && abEngine == AbCompareEngine::Codec);
    impl_->prepareCodecFrame(codecViewActive, ctx.edition);

    // Headless exact-frame path: wait once for hardware codec init before deciding allocation, pack, and submit.
    if (codecViewActive && !disableCodec_) {
        impl_->ensureLiveAccelerators(d3d_, false, false, true);
    }
    const bool useHwCodec = codecViewActive && !disableCodec_ && !d3d_.isWarp() &&
                            impl_->liveAccel.waitForCodecReady(LiveAcceleratorOrchestra::kCodecInitWaitMs);
    if (useHwCodec && !impl_->externalNv12Active &&
        !impl_->ensureCodecReadbackResources(d3d_)) {
        if (outError) *outError = "Could not allocate codec readback resources";
        return false;
    }
    if (codecViewActive && (impl_->externalNv12Active || useHwCodec) &&
        !impl_->ensureCodecTextureResources(d3d_)) {
        if (outError) *outError = "Could not allocate codec texture resources";
        return false;
    }

    impl_->slotPending = {};
    ++impl_->dxrGeneration;

    const ActGrade frameGrade = evalFrameGrade(impl_->visualMode, ctx);
    const auto ab = planAbComparison(
        abSplitActive, abEngine, canonDxr, canonCuda, canonTensor, soloVerified, sameProducersInComparisonForTest_, true);
    // Phase A: Render canonical CanvasClean (+ single-variable A/B or NV12 pack) and resolve exact GPU timestamps
    const bool phaseAOk = d3d_.executeSingleCommandListAndWait([&](void* rawCmd) {
        auto* cmd = static_cast<ID3D12GraphicsCommandList*>(rawCmd);
        impl_->recordScenePipelineToCanvas(
            d3d_, cmd, ctx, frameGrade,
            canonDxr, canonCuda, canonTensor,
            false, false,
            impl_->canvasClean.Get(), 5u,
            kHeadlessSlot, true, false, ab.compareDirector, soloVerified, false, ab.matchedResolve);

        if (ab.secondPass) {
            impl_->recordScenePipelineToCanvas(
                d3d_, cmd, ctx, frameGrade,
                ab.abDxr, ab.abCuda, ab.abTensor,
                ab.skipParticleSim, ab.skipTensorUpdate,
                impl_->canvasAbCompare.Get(), 6u,
                kHeadlessSlot, false, false, ab.compareDirector,
                ab.secondPairedCapture, ab.soloNeuralComparison, ab.matchedResolve);
        }

        if (useHwCodec && !impl_->externalNv12Active) {
            impl_->recordNv12PackAndReadback(cmd, kHeadlessSlot);
        }
    }, outError);

    if (!phaseAOk) {
        return false;
    }

    impl_->retireVerifySlot(0u);
    impl_->readRtTimestampSlot(kHeadlessSlot);
    impl_->updateLiveRtStatus(disableRT_, activeSpec_.allowDxr);

    // Synchronous exact-frame Hardware H.264 encode+decode round-trip (or external SHADER SIGNAL upload) when Codec view is active!
    bool needCodecUpload = false;
    bool uploadMarksHwVerified = false;
    if (codecViewActive) {
        impl_->codecHwTexValid = false;
        impl_->externalTexUploaded = false;
        impl_->livePillars[3] = {};
        constexpr size_t kNv12Bytes = 1280u * 720u * 3u / 2u;
        if (impl_->externalNv12Active && impl_->externalNv12Buf.size() == kNv12Bytes) {
            if (useHwCodec) {
                LivePillarTelemetry vTel{};
                if (!impl_->liveAccel.processCodecRoundTrip(
                        impl_->externalNv12Buf.data(), kNv12Bytes, true, impl_->codecStagingRgba, vTel)) {
                    if (outError) *outError = "Exact-frame hardware codec round-trip failed on external NV12 input";
                    return false;
                }
                impl_->livePillars[3] = vTel;
                impl_->codecHwTexValid = true;
                impl_->externalTexUploaded = true;
                needCodecUpload = true;
                uploadMarksHwVerified = true;
            } else {
                impl_->convertExternalNv12ToRgba8(impl_->codecStagingRgba);
                impl_->codecHwTexValid = false;
                impl_->externalTexUploaded = true;
                needCodecUpload = true;
                uploadMarksHwVerified = false;
            }
        } else {
            impl_->externalTexUploaded = false;
            if (useHwCodec) {
                D3D12_RANGE rr{0, kNv12Bytes};
                const uint8_t* nv12Ptr = nullptr;
                bool ok = false;
                if (SUCCEEDED(impl_->nv12ReadbackBuf[kHeadlessSlot]->Map(
                        0, &rr, reinterpret_cast<void**>(const_cast<uint8_t**>(&nv12Ptr)))) && nv12Ptr) {
                    LivePillarTelemetry vTel{};
                    ok = impl_->liveAccel.processCodecRoundTrip(
                        nv12Ptr, kNv12Bytes, true, impl_->codecStagingRgba, vTel);
                    D3D12_RANGE wr{0, 0};
                    impl_->nv12ReadbackBuf[kHeadlessSlot]->Unmap(0, &wr);
                    if (ok) {
                        impl_->livePillars[3] = vTel;
                        impl_->codecHwTexValid = true;
                        needCodecUpload = true;
                        uploadMarksHwVerified = true;
                    }
                }
                if (!ok) {
                    if (outError) *outError = "Exact-frame hardware codec round-trip failed on CanvasClean NV12 readback";
                    return false;
                }
            }
        }
    }

    impl_->updateLiveAuxiliaryStatuses(
        d3d_.isWarp(),
        disableCUDA_, activeSpec_.allowCuda,
        disableTensor_, activeSpec_.allowTensor,
        disableCodec_, codecViewActive);

    if (soloVerified && ((abEngine == AbCompareEngine::RT && impl_->liveRtStatus.status != BackendStatus::Accelerated) ||
                         (abEngine == AbCompareEngine::CUDA && !impl_->livePillars[1].hardwareVerified) ||
                         (abEngine == AbCompareEngine::Tensor && (!impl_->neural || !impl_->neural->stats().tensorCoresActive)))) {
        ctx = frame;
        abEngine = abCompareEngine_;
    }
    if (wipeStatus && ctx.interactive.soloWipeActive) {
        wipeStatus->engaged = true;
        wipeStatus->engine = abEngine;
        wipeStatus->splitRatio = ctx.interactive.abSplitRatio;
    }

    // Phase B: Allocate offscreen RGBA8 presentation target + RTV, upload decoded H.264 if needed, execute Pass 4 HUD/A-B Present
    const D3D12_RESOURCE_DESC presDesc = makeTex2dDesc(
        presentWidth, presentHeight, DXGI_FORMAT_R8G8B8A8_UNORM, D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET);
    D3D12_PLACED_SUBRESOURCE_FOOTPRINT presFootprint{};
    UINT numRows = 0;
    UINT64 rowBytes = 0;
    UINT64 totalBytes = 0;
    dev->GetCopyableFootprints(&presDesc, 0, 1, 0, &presFootprint, &numRows, &rowBytes, &totalBytes);

    D3D12_HEAP_PROPERTIES defaultHeap{D3D12_HEAP_TYPE_DEFAULT};
    D3D12_HEAP_PROPERTIES rbHeap{D3D12_HEAP_TYPE_READBACK};
    const D3D12_RESOURCE_DESC rbDesc = makeBufferDesc(totalBytes);

    ComPtr<ID3D12Resource> presTex;
    ComPtr<ID3D12Resource> presRb;
    ComPtr<ID3D12DescriptorHeap> tempRtvHeap;
    D3D12_DESCRIPTOR_HEAP_DESC thd{};
    thd.NumDescriptors = 1;
    thd.Type = D3D12_DESCRIPTOR_HEAP_TYPE_RTV;

    if (FAILED(dev->CreateCommittedResource(&defaultHeap, D3D12_HEAP_FLAG_NONE, &presDesc, D3D12_RESOURCE_STATE_RENDER_TARGET, nullptr, IID_PPV_ARGS(&presTex))) ||
        FAILED(dev->CreateCommittedResource(&rbHeap, D3D12_HEAP_FLAG_NONE, &rbDesc, D3D12_RESOURCE_STATE_COPY_DEST, nullptr, IID_PPV_ARGS(&presRb))) ||
        FAILED(dev->CreateDescriptorHeap(&thd, IID_PPV_ARGS(&tempRtvHeap)))) {
        if (outError) *outError = "Failed to allocate headless presentation target";
        return false;
    }
    const D3D12_CPU_DESCRIPTOR_HANDLE presRtv = tempRtvHeap->GetCPUDescriptorHandleForHeapStart();
    dev->CreateRenderTargetView(presTex.Get(), nullptr, presRtv);

    HudTelemetrySnapshot effHud = hud;
    if (effHud.gpuFrameMs <= 0.05f) {
        effHud.gpuFrameMs = impl_->livePillars[0].executionMs +
                            impl_->livePillars[1].executionMs +
                            impl_->livePillars[2].executionMs + 0.35f;
    }

    bool codecUploadOk = true;
    const bool phaseBOk = d3d_.executeSingleCommandListAndWait([&](void* rawCmd) {
        auto* cmd = static_cast<ID3D12GraphicsCommandList*>(rawCmd);
        if (needCodecUpload) {
            codecUploadOk = impl_->uploadCodecRgbaToGpu(cmd, kHeadlessSlot, impl_->codecStagingRgba, uploadMarksHwVerified);
            if (!codecUploadOk) return;
            if (impl_->externalNv12Active && !uploadMarksHwVerified)
                impl_->uploadedExternalSeq = impl_->externalNv12Seq;
        }
        cmd->OMSetRenderTargets(1, &presRtv, FALSE, nullptr);
        impl_->recordSwapchainPresentPass(
            dev, cmd,
            presentWidth, presentHeight,
            DXGI_FORMAT_R8G8B8A8_UNORM, 8u,
            kHeadlessSlot, ctx, effHud, abEngine, codecHijackActive_, pathTracingState(), dlssState(), rayReconstructionState(), false, nullptr, &presRtv);

        transitionResource(cmd, presTex.Get(), D3D12_RESOURCE_STATE_RENDER_TARGET, D3D12_RESOURCE_STATE_COPY_SOURCE);
        D3D12_TEXTURE_COPY_LOCATION srcLoc{};
        srcLoc.pResource = presTex.Get();
        srcLoc.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
        srcLoc.SubresourceIndex = 0;
        D3D12_TEXTURE_COPY_LOCATION dstLoc{};
        dstLoc.pResource = presRb.Get();
        dstLoc.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;
        dstLoc.PlacedFootprint = presFootprint;
        cmd->CopyTextureRegion(&dstLoc, 0, 0, 0, &srcLoc, nullptr);
    }, outError);

    if (!phaseBOk || !codecUploadOk) {
        if (needCodecUpload) impl_->invalidateCodecFrames();
        if (!codecUploadOk && outError) *outError = "Codec texture upload failed";
        return false;
    }

    return unpackRgba8ReadbackBuffer(presRb.Get(), presFootprint, totalBytes, presentWidth, presentHeight, outPresentedRgba, outError);
}

bool M1TaipeiSliceEffect::hasCleanCapturePipelineForTest() const noexcept {
    return impl_ && impl_->psoCaptureClean != nullptr;
}

uint32_t M1TaipeiSliceEffect::canvasBloomCountForTest() const noexcept {
    return impl_ ? impl_->canvasBloomCount : 0u;
}

uint64_t M1TaipeiSliceEffect::canvasBundleBytesForTest() const noexcept {
    return impl_ ? impl_->currentCanvasBundleBytes : 0ULL;
}

bool M1TaipeiSliceEffect::froxelFogPipelinesReadyForTest() const noexcept {
    return impl_ && impl_->froxelFog && impl_->froxelFog->pipelinesReady();
}

bool M1TaipeiSliceEffect::froxelFogVolumesAllocatedForTest() const noexcept {
    return impl_ && impl_->froxelFog && impl_->froxelFog->volumesAllocated();
}

uint64_t M1TaipeiSliceEffect::froxelFogDispatchCountForTest() const noexcept {
    return (impl_ && impl_->froxelFog) ? impl_->froxelFog->dispatchCount() : 0ULL;
}

bool M1TaipeiSliceEffect::froxelFogLastActiveForTest() const noexcept {
    return impl_ && impl_->lastFroxelFogActive;
}

uint64_t M1TaipeiSliceEffect::tensorFieldUpdateCountForTest() const noexcept {
    return impl_ ? impl_->tensorFieldUpdates : 0ULL;
}

bool M1TaipeiSliceEffect::captureClean(const FrameContext& ctx, const std::filesystem::path& directory, std::string* error) {
    try {
        FrameContext clean = ctx;
        clean.hudMode = 3;
        clean.showOverlay = false;
        clean.audioReactive = {};
        std::vector<uint8_t> rgba;
        uint32_t w = 0, h = 0;
        if (!renderHeadlessCanvasForTest(clean, rgba, w, h, error)) return false;
        std::filesystem::create_directories(directory);
        const auto stem = directory / ("frame_" + std::to_string(ctx.samplePosition) + "_" + std::to_string(GetTickCount64()));
        const auto withSuffix = [&stem](const char* suffix) {
            auto path = stem;
            path += suffix;
            return path;
        };
        const auto bmpTmpPath = withSuffix(".bmp.tmp");
        const auto bmpFinalPath = withSuffix(".bmp");
        const auto jsonTmpPath = withSuffix(".json.tmp");
        const auto jsonFinalPath = withSuffix(".json");

        BITMAPFILEHEADER file{};
        BITMAPINFOHEADER info{};
        file.bfType = 0x4D42;
        file.bfOffBits = sizeof(file) + sizeof(info);
        file.bfSize = file.bfOffBits + w * h * 4u;
        info.biSize = sizeof(info);
        info.biWidth = static_cast<LONG>(w);
        info.biHeight = -static_cast<LONG>(h);
        info.biPlanes = 1;
        info.biBitCount = 32;
        info.biCompression = BI_RGB;
        for (size_t i = 0; i < rgba.size(); i += 4) std::swap(rgba[i], rgba[i + 2]);
        {
            std::ofstream bmp(bmpTmpPath, std::ios::binary | std::ios::trunc);
            bmp.write(reinterpret_cast<const char*>(&file), sizeof(file));
            bmp.write(reinterpret_cast<const char*>(&info), sizeof(info));
            bmp.write(reinterpret_cast<const char*>(rgba.data()), static_cast<std::streamsize>(rgba.size()));
            bmp.flush();
            if (!bmp.good()) {
                if (error) *error = "Capture BMP temp write failed.";
                return false;
            }
        }
        const auto timings = d3d_.lastPassTimings();
        {
            std::ofstream json(jsonTmpPath, std::ios::binary | std::ios::trunc);
            json << "{\n  \"samplePosition\": " << ctx.samplePosition
                 << ",\n  \"preset\": \"" << toString(activeSpec_.id)
                 << "\",\n  \"width\": " << w << ", \"height\": " << h
                 << ",\n  \"swapchainBits\": " << d3d_.swapchainChannelBits()
                 << ",\n  \"cleanBits\": 10, \"exportBits\": 8,"
                 << "\n  \"rtBackend\": \"" << impl_->liveRtStatus.activeBackend
                 << "\",\n  \"cudaBackend\": \"" << impl_->liveCudaStatus.activeBackend
                 << "\",\n  \"tensorBackend\": \"" << impl_->liveTensorStatus.activeBackend
                 << "\",\n  \"codecBackend\": \"" << impl_->liveCodecStatus.activeBackend
                 << "\",\n  \"livePillarsMs\": {\"rt\": " << impl_->livePillars[0].executionMs
                 << ", \"cuda\": " << impl_->livePillars[1].executionMs
                 << ", \"tensor\": " << impl_->livePillars[2].executionMs
                 << ", \"codec\": " << impl_->livePillars[3].executionMs << "},"
                 << "\n  \"gpuPassMs\": {\"scene\": " << timings.sceneMs
                 << ", \"fog\": " << timings.fogMs
                 << ", \"bloom\": " << timings.bloomMs << ", \"composite\": " << timings.compositeMs
                 << ", \"present\": " << timings.presentPassMs << "},"
                 << "\n  \"timingSource\": \"lastCompletedPresentation\"\n}\n";
            json.flush();
            if (!json.good()) {
                if (error) *error = "Capture JSON temp write failed.";
                return false;
            }
        }
        std::filesystem::rename(bmpTmpPath, bmpFinalPath);
        std::filesystem::rename(jsonTmpPath, jsonFinalPath);
        BOO_LOG_INFO("Capture", "Saved a clean frame and its JSON metadata.");
        return true;
    } catch (const std::filesystem::filesystem_error& e) {
        if (error) *error = "Capture file operation failed: " + e.code().message();
        return false;
    } catch (const std::exception&) {
        if (error) *error = "Capture failed while preparing the frame or writing its files.";
        return false;
    }
}

void M1TaipeiSliceEffect::shutdown() noexcept {
    if (!impl_) return;
    if (!d3d_.waitForGpu("waitForGpu: M1 effect shutdown")) {
        (void)d3d_.retireGpuForShutdown();
    }
    impl_->liveAccel.shutdown();
    impl_.reset();
}

} // namespace boo
