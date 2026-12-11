#pragma once

#include "boo/api.hpp"

#include <array>
#include <cstdint>

namespace boo {

enum class ReflexWarpBackend : uint8_t {
    Off = 0,          // Frame Warp disabled or idle (e.g. scripted Cinema)
    Substituted = 1,  // Native D3D12 Late-Latch rotational homography + temporal edge inpaint
    Accelerated = 2,  // Official NVIDIA Streamline Latewarp (sl.latewarp.dll)
    Unavailable = 3
};

struct FrameWarpCameraPose {
    float yaw = 0.0f;
    float pitch = 0.0f;
    float fovYRadians = 0.76f;
    float aspect = 16.0f / 9.0f;
    bool valid = false;
};

// Row-major 3x3 homography mapping output warped NDC (x, y, 1) -> rendered source NDC (x', y', w').
// Pure rotation around the eye produces zero internal parallax disocclusions; only newly-exposed
// edges fall outside [0, 1]^2 and are reconstructed from previous-frame history + bilateral fill.
struct FrameWarpHomography {
    std::array<float, 9> m{
        1.0f, 0.0f, 0.0f,
        0.0f, 1.0f, 0.0f,
        0.0f, 0.0f, 1.0f
    };
    float shiftPx = 0.0f;            // Center-screen pixel shift magnitude induced by this warp
    float outOfBoundsFraction = 0.0f;// Estimated edge area outside source frame [0..1]
    bool isIdentity = true;
};

// Live per-frame Reflex / Frame Warp latency measurements (all honest, zero synthetic offsets).
struct ReflexLatencyMetrics {
    bool hardwareReportValid = false; // True when backed by NVIDIA slReflexGetState() frameReport
    float totalPcLatencyMs = 0.0f;    // Base input/sim-to-GPU-complete latency (ms)
    float effectiveLatencyMs = 0.0f;  // Camera-rotation latency after Frame Warp (equals total when off)
    float savedLatencyMs = 0.0f;      // max(0, totalPcLatencyMs - effectiveLatencyMs)
    float savedPercent = 0.0f;        // 0..100
    float simMs = 0.0f;               // CPU simulation time (ms)
    float renderSubmitMs = 0.0f;      // CPU command-list recording & submit time (ms)
    float gpuRenderMs = 0.0f;         // Active GPU render time (ms)
    float queueWaitMs = 0.0f;         // OS/driver render queue wait time (ms)
    float warpPassMs = 0.0f;          // Late-latch warp + present pass duration (ms)
    float warpShiftPx = 0.0f;         // Smoothed center-pixel warp displacement (px)
    float warpEdgeFillPct = 0.0f;     // Estimated % of pixels filled via history/inpaint
    ReflexWarpBackend warpBackend = ReflexWarpBackend::Off;
    bool warpActive = false;
    bool fgSuspendedForWarp = false;  // True when DLSS-G was paused for Explore Frame Warp handoff
    bool vsyncCapping = false;        // True when VSync limits uncapped Frame Warp latency gains
    bool lowFpsWarning = false;       // True when FPS < 70 (NVIDIA recommends >70 FPS for Frame Warp)
    bool exploreActive = false;
};

// Pure deterministic math for rotational Frame Warp homography (left-handed Y-up D3D12 camera).
// Positive yaw rotates right; positive pitch looks up; +X NDC is right, +Y NDC is up.
FrameWarpHomography computeRotationalHomography(
    const FrameWarpCameraPose& rendered,
    const FrameWarpCameraPose& latest,
    uint32_t displayWidth,
    uint32_t displayHeight) noexcept;

// Maps the latest camera back into the previous rendered frame for temporal edge reconstruction.
FrameWarpHomography computePrevFrameHomography(
    const FrameWarpCameraPose& prevRendered,
    const FrameWarpCameraPose& latest) noexcept;

// Smooth sinusoidal yaw trajectory for hands-free Reflex 2 A/B pan demonstration.
// Evaluated directly at wall-clock time t (seconds) so late-latching genuinely samples a later angle.
float evaluateReflexPanDemoYawOffset(double wallSeconds) noexcept;

// Policy helper: decides whether DLSS Frame Generation should yield to Reflex 2 Frame Warp.
// Reflex 2 Frame Warp is mutually exclusive with DLSS-G and only accelerates interactive cameras.
struct ReflexPresentationPolicy {
    FrameGenerationMode effectiveFg = FrameGenerationMode::Off;
    bool enableFrameWarp = false;
    bool fgSuspendedForWarp = false;
};

ReflexPresentationPolicy resolveReflexPresentationPolicy(
    FrameGenerationMode requestedFg,
    ReflexMode requestedReflex,
    bool exploreActive,
    bool reflexAbActive,
    bool pausedAccumulating) noexcept;

// Exponential moving average tracker that cleanly combines hardware NVIDIA Reflex reports
// with honest QPC + fence-retirement pipeline measurements (for Reflex Off / non-NVIDIA GPUs).
class ReflexLatencyTracker {
public:
    void reset() noexcept;

    void pushSample(
        bool hardwareReportValid,
        float basePcLatencyMs,
        float simMs,
        float renderSubmitMs,
        float gpuRenderMs,
        float queueWaitMs,
        bool warpActive,
        float lateSampleAgeMs,
        float warpPassMs,
        float warpShiftPx,
        float warpEdgeFillPct,
        ReflexWarpBackend backend,
        bool fgSuspendedForWarp,
        bool vsyncCapping,
        float currentFps,
        bool exploreActive) noexcept;

    const ReflexLatencyMetrics& metrics() const noexcept { return metrics_; }

private:
    ReflexLatencyMetrics metrics_{};
    bool hasBaseSample_ = false;
    bool hasEffSample_ = false;
    bool hasShiftSample_ = false;
};

} // namespace boo
