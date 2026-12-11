#include "boo/reflex_warp.hpp"

#include <algorithm>
#include <cmath>

namespace boo {
namespace {

struct Vec3f {
    float x = 0.0f;
    float y = 0.0f;
    float z = 0.0f;
};

Vec3f cross3(Vec3f a, Vec3f b) noexcept {
    return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x};
}

float dot3(Vec3f a, Vec3f b) noexcept {
    return a.x * b.x + a.y * b.y + a.z * b.z;
}

Vec3f normalize3(Vec3f v) noexcept {
    const float len = std::sqrt(v.x * v.x + v.y * v.y + v.z * v.z);
    if (len <= 1e-7f) return {0.0f, 0.0f, 1.0f};
    const float inv = 1.0f / len;
    return {v.x * inv, v.y * inv, v.z * inv};
}

struct CameraBasis {
    Vec3f right;
    Vec3f up;
    Vec3f fwd;
    float tanHalfFovY = 0.4f;
    float aspect = 16.0f / 9.0f;
};

CameraBasis buildCameraBasis(const FrameWarpCameraPose& pose) noexcept {
    const float pitch = std::clamp(pose.pitch, -1.52f, 1.52f);
    const float cp = std::cos(pitch);
    const Vec3f fwd = normalize3({std::sin(pose.yaw) * cp, std::sin(pitch), std::cos(pose.yaw) * cp});
    const Vec3f worldUp{0.0f, 1.0f, 0.0f};
    const Vec3f right = normalize3(cross3(worldUp, fwd));
    const Vec3f up = normalize3(cross3(fwd, right));
    const float clampedFov = std::clamp(pose.fovYRadians, 0.20f, 2.20f);
    const float aspect = std::clamp(pose.aspect, 0.25f, 4.0f);
    return {right, up, fwd, std::tan(clampedFov * 0.5f), aspect};
}

FrameWarpHomography buildHomographyCore(
    const FrameWarpCameraPose& source,
    const FrameWarpCameraPose& latest,
    uint32_t displayWidth,
    uint32_t displayHeight) noexcept {
    FrameWarpHomography out{};
    if (!source.valid || !latest.valid) return out;

    const float dYaw = std::fabs(latest.yaw - source.yaw);
    const float dPitch = std::fabs(latest.pitch - source.pitch);
    const float dFov = std::fabs(latest.fovYRadians - source.fovYRadians);
    if (dYaw < 1e-6f && dPitch < 1e-6f && dFov < 1e-6f) {
        return out;
    }

    const CameraBasis src = buildCameraBasis(source);
    const CameraBasis lat = buildCameraBasis(latest);

    // Unprojection scales for latest camera and projection inverse-scales for source camera.
    const float latSx = lat.aspect * lat.tanHalfFovY;
    const float latSy = lat.tanHalfFovY;
    const float srcInvSx = 1.0f / std::max(1e-5f, src.aspect * src.tanHalfFovY);
    const float srcInvSy = 1.0f / std::max(1e-5f, src.tanHalfFovY);

    // Rotation matrix R maps a ray in latest view space -> source view space:
    //   ray_world = x_lat * lat.right + y_lat * lat.up + z_lat * lat.fwd
    //   ray_src   = (dot(ray_world, src.right), dot(ray_world, src.up), dot(ray_world, src.fwd))
    const float r00 = dot3(lat.right, src.right);
    const float r01 = dot3(lat.up,    src.right);
    const float r02 = dot3(lat.fwd,   src.right);

    const float r10 = dot3(lat.right, src.up);
    const float r11 = dot3(lat.up,    src.up);
    const float r12 = dot3(lat.fwd,   src.up);

    const float r20 = dot3(lat.right, src.fwd);
    const float r21 = dot3(lat.up,    src.fwd);
    const float r22 = dot3(lat.fwd,   src.fwd);

    // Reject extreme >65 deg jumps where perspective homography would invert or smear wildly.
    if (r22 < 0.42f) {
        return out;
    }

    // Bake into NDC homography: p_src_clip = H * (x_ndc_lat, y_ndc_lat, 1)^T
    //   x_src_ndc = (r00*latSx*x + r01*latSy*y + r02) * srcInvSx / w
    //   y_src_ndc = (r10*latSx*x + r11*latSy*y + r12) * srcInvSy / w
    //   w         =  r20*latSx*x + r21*latSy*y + r22
    out.m = {
        r00 * latSx * srcInvSx, r01 * latSy * srcInvSx, r02 * srcInvSx,
        r10 * latSx * srcInvSy, r11 * latSy * srcInvSy, r12 * srcInvSy,
        r20 * latSx,            r21 * latSy,            r22
    };
    out.isIdentity = false;

    // Measure exact center-screen pixel shift: evaluate H * (0, 0, 1).
    const float wCenter = std::max(1e-4f, out.m[8]);
    const float srcCenterNdcX = out.m[2] / wCenter;
    const float srcCenterNdcY = out.m[5] / wCenter;
    const float dxPx = 0.5f * srcCenterNdcX * static_cast<float>(std::max(displayWidth, 1u));
    const float dyPx = 0.5f * srcCenterNdcY * static_cast<float>(std::max(displayHeight, 1u));
    out.shiftPx = std::hypot(dxPx, dyPx);

    // Estimate fraction of edge pixels pushed outside [-1, 1]^2 using the center displacement
    // plus corner overflow so the HUD reports honest edge-inpaint coverage.
    const float fracX = std::clamp(std::fabs(srcCenterNdcX) * 0.5f, 0.0f, 1.0f);
    const float fracY = std::clamp(std::fabs(srcCenterNdcY) * 0.5f, 0.0f, 1.0f);
    out.outOfBoundsFraction = std::clamp(1.0f - (1.0f - fracX) * (1.0f - fracY), 0.0f, 1.0f);
    return out;
}

float ema(float prev, float sample, float alpha, bool initialized) noexcept {
    if (!std::isfinite(sample)) return prev;
    if (!initialized) return sample;
    return prev + alpha * (sample - prev);
}

} // namespace

FrameWarpHomography computeRotationalHomography(
    const FrameWarpCameraPose& rendered,
    const FrameWarpCameraPose& latest,
    uint32_t displayWidth,
    uint32_t displayHeight) noexcept {
    return buildHomographyCore(rendered, latest, displayWidth, displayHeight);
}

FrameWarpHomography computePrevFrameHomography(
    const FrameWarpCameraPose& prevRendered,
    const FrameWarpCameraPose& latest) noexcept {
    return buildHomographyCore(prevRendered, latest, 1920u, 1080u);
}

float evaluateReflexPanDemoYawOffset(double wallSeconds) noexcept {
    // Smooth back-and-forth horizontal sweep (~22 deg amplitude, ~0.85 rad/s peak velocity).
    // Fast enough to create an unmistakable 10-35 px A/B lead during motion while remaining smooth.
    constexpr double kAmplitudeRad = 0.38;
    constexpr double kOmegaRadPerSec = 2.20;
    return static_cast<float>(kAmplitudeRad * std::sin(wallSeconds * kOmegaRadPerSec));
}

ReflexPresentationPolicy resolveReflexPresentationPolicy(
    FrameGenerationMode requestedFg,
    ReflexMode requestedReflex,
    bool exploreActive,
    bool reflexAbActive,
    bool pausedAccumulating) noexcept {
    ReflexPresentationPolicy p{};
    const bool warpRequested = (requestedReflex == ReflexMode::FrameWarp);
    const bool interactiveCamera = exploreActive || reflexAbActive;
    if (warpRequested && interactiveCamera && !pausedAccumulating) {
        // NVIDIA Reflex 2 Frame Warp is mutually exclusive with DLSS Frame Generation:
        // automatically yield DLSS-G while interactive Frame Warp is engaged.
        p.enableFrameWarp = true;
        p.effectiveFg = FrameGenerationMode::Off;
        p.fgSuspendedForWarp = (requestedFg != FrameGenerationMode::Off);
    } else {
        p.enableFrameWarp = false;
        p.effectiveFg = requestedFg;
        p.fgSuspendedForWarp = false;
    }
    return p;
}

void ReflexLatencyTracker::reset() noexcept {
    metrics_ = {};
    hasBaseSample_ = false;
    hasEffSample_ = false;
    hasShiftSample_ = false;
}

void ReflexLatencyTracker::pushSample(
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
    bool exploreActive) noexcept {
    constexpr float kAlpha = 0.14f;
    constexpr float kShiftAlpha = 0.25f;

    metrics_.hardwareReportValid = hardwareReportValid;
    metrics_.warpActive = warpActive;
    metrics_.warpBackend = backend;
    metrics_.fgSuspendedForWarp = fgSuspendedForWarp;
    metrics_.vsyncCapping = vsyncCapping;
    metrics_.lowFpsWarning = warpActive && currentFps > 1.0f && currentFps < 70.0f;
    metrics_.exploreActive = exploreActive;

    const float clampedBase = std::clamp(basePcLatencyMs, 0.0f, 500.0f);
    if (clampedBase > 0.01f) {
        metrics_.totalPcLatencyMs = ema(metrics_.totalPcLatencyMs, clampedBase, kAlpha, hasBaseSample_);
        metrics_.simMs = ema(metrics_.simMs, std::clamp(simMs, 0.0f, 200.0f), kAlpha, hasBaseSample_);
        metrics_.renderSubmitMs = ema(metrics_.renderSubmitMs, std::clamp(renderSubmitMs, 0.0f, 200.0f), kAlpha, hasBaseSample_);
        metrics_.gpuRenderMs = ema(metrics_.gpuRenderMs, std::clamp(gpuRenderMs, 0.0f, 300.0f), kAlpha, hasBaseSample_);
        metrics_.queueWaitMs = ema(metrics_.queueWaitMs, std::clamp(queueWaitMs, 0.0f, 300.0f), kAlpha, hasBaseSample_);
        hasBaseSample_ = true;
    }

    const float rawEff = warpActive
        ? std::clamp(lateSampleAgeMs, 0.05f, std::max(0.05f, clampedBase > 0.01f ? clampedBase : metrics_.totalPcLatencyMs))
        : (clampedBase > 0.01f ? clampedBase : metrics_.totalPcLatencyMs);
    if (rawEff > 0.01f) {
        metrics_.effectiveLatencyMs = ema(metrics_.effectiveLatencyMs, rawEff, kAlpha, hasEffSample_);
        hasEffSample_ = true;
    }

    if (warpActive) {
        metrics_.warpPassMs = ema(metrics_.warpPassMs, std::clamp(warpPassMs, 0.0f, 100.0f), kAlpha, hasShiftSample_);
        metrics_.warpShiftPx = ema(metrics_.warpShiftPx, std::clamp(warpShiftPx, 0.0f, 999.0f), kShiftAlpha, hasShiftSample_);
        metrics_.warpEdgeFillPct = ema(metrics_.warpEdgeFillPct, std::clamp(warpEdgeFillPct, 0.0f, 100.0f), kShiftAlpha, hasShiftSample_);
        hasShiftSample_ = true;
    } else {
        metrics_.warpPassMs = 0.0f;
        metrics_.warpShiftPx = 0.0f;
        metrics_.warpEdgeFillPct = 0.0f;
        hasShiftSample_ = false;
    }

    if (warpActive && metrics_.totalPcLatencyMs > 0.1f) {
        metrics_.savedLatencyMs = std::max(0.0f, metrics_.totalPcLatencyMs - metrics_.effectiveLatencyMs);
        metrics_.savedPercent = std::clamp((metrics_.savedLatencyMs / metrics_.totalPcLatencyMs) * 100.0f, 0.0f, 99.0f);
    } else {
        metrics_.savedLatencyMs = 0.0f;
        metrics_.savedPercent = 0.0f;
    }
}

} // namespace boo
