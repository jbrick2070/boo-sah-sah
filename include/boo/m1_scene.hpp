#pragma once

#include "boo/api.hpp"
#include <cstdint>

namespace boo {

struct Bmesh;
struct M1CameraState;
M1CameraState evaluateTrilogyCamera(int64_t samplePosition, int32_t sampleRate = 48000, bool reducedFlash = false, float motionScale = 1.0f) noexcept;

struct EvtolPose {
    float position[3]{};
    float yaw = 0.0f, pitch = 0.0f, roll = 0.0f;
    float hover = 0.0f, touchdown = 0.0f;
    float rotorTilt() const noexcept { return 0.86f - 0.82f * hover; }
};

inline constexpr float kEvtolRotorPivots[6][3] = {
    {-3.05f, 0.36f, -1.65f}, {3.05f, 0.36f, -1.65f},
    {-4.10f, 0.40f,  0.15f}, {4.10f, 0.40f,  0.15f},
    {-2.60f, 0.46f,  1.95f}, {2.60f, 0.46f,  1.95f}
};

EvtolPose evaluateEvtolPose(ShowVisualMode mode, float filmSeconds) noexcept;
bool isOrbitalCutaway(ShowVisualMode mode, const FrameContext& frame) noexcept;
inline constexpr double kCrownOrbitStartSeconds = 301.0;
inline constexpr double kCrownOrbitEndSeconds = 331.0;     // where the gentle camera cuts back to the terrace
inline constexpr double kCrownExteriorEndSeconds = 338.5;  // kKeepsakeDoorway: the flight home has no cut before it
inline bool isCrownOrbitWindow(ShowVisualMode mode, float filmTime) noexcept {
    return mode == ShowVisualMode::FullFilm360s &&
           filmTime >= kCrownOrbitStartSeconds && filmTime < kCrownExteriorEndSeconds;
}
inline bool isHorizonBeltActive(ShowVisualMode mode, uint32_t act, float filmTime,
                                bool orbital, bool isBenchmark,
                                const GraphicsFeatureSwitches& switches) noexcept {
    return !switches.noHorizonBelt && !isBenchmark && !orbital && act == 2u &&
           isCrownOrbitWindow(mode, filmTime);
}
struct MediaFacadeState {
    bool active = false;
    uint8_t mode = 0u;   // 0 = Calm Contour (Shanghai), 1 = Signal Hijack (Shenzhen), 2 = Orchid Resonance (Taipei)
    uint8_t fade01 = 0u; // [0..255] packed into InstanceData.buildingSeed bits [16..23]
};
inline MediaFacadeState evaluateMediaFacadeState(
    ShowVisualMode visualMode, uint32_t act, float filmTime,
    bool orbital, bool filmCameraLive, bool isBenchmark, bool lampsOff, uint32_t aovMode,
    QualityPresetId qualityPreset, const GraphicsFeatureSwitches& switches) noexcept {
    if (switches.noMediaFacades || isBenchmark || orbital || lampsOff || aovMode != 0u ||
        qualityPreset == QualityPresetId::Lite || visualMode != ShowVisualMode::FullFilm360s) {
        return {};
    }
    if (act == 0u && filmTime >= 82.0f && filmTime < 90.0f) {
        return {true, 0u, 255u};
    }
    if (act == 1u && filmTime >= 245.0f && filmTime < 275.0f) {
        return {true, 1u, 255u};
    }
    if (act == 2u) {
        if (filmTime >= 275.0f && filmTime < 301.0f) {
            return {true, 2u, 255u};
        }
        if (isCrownOrbitWindow(visualMode, filmTime)) {
            if (!filmCameraLive) return {true, 2u, 255u};
            const float u = (filmTime <= 308.0f) ? 0.0f : ((filmTime >= 312.0f) ? 1.0f : (filmTime - 308.0f) * 0.25f);
            const float s = u * u * (3.0f - 2.0f * u);
            const int f = static_cast<int>(48.0f + (255.0f - 48.0f) * s + 0.5f);
            return {true, 2u, static_cast<uint8_t>(f < 0 ? 0 : (f > 255 ? 255 : f))};
        }
    }
    return {};
}
// The full film borrows the river camera from the trilogy. A negative sample keeps its usual view.
int64_t shanghaiRiverSample(ShowVisualMode mode, const FrameContext& frame) noexcept;
inline float cityFlightMotion(bool reducedFlash, float motionScale) noexcept {
    const float hi = reducedFlash ? 0.45f : 1.0f;
    return motionScale < 0.0f ? 0.0f : (motionScale > hi ? hi : motionScale);
}
inline bool isRiverCraftActive(
    ShowVisualMode mode, uint32_t act, float filmTime,
    bool orbital, bool riverBeatActive, bool exploreActive,
    bool isBenchmark, const GraphicsFeatureSwitches& switches) noexcept {
    if (switches.noRiverCraft || orbital || isBenchmark) return false;
    if (mode != ShowVisualMode::FullFilm360s) return false;
    if (act == 0u) return riverBeatActive;
    if (act == 1u) return exploreActive || (filmTime >= 245.0f && filmTime < 275.0f);
    return false;
}
inline bool isFarTrafficActive(
    ShowVisualMode mode, uint32_t act, float filmTime,
    bool orbital, bool exploreActive, bool isBenchmark,
    const GraphicsFeatureSwitches& switches) noexcept {
    if (switches.noFarTraffic || orbital || isBenchmark) return false;
    if (mode != ShowVisualMode::FullFilm360s || act != 1u) return false;
    return exploreActive || (filmTime >= 245.0f && filmTime < 275.0f);
}
inline bool isAirspaceCorridorsActive(
    ShowVisualMode mode, uint32_t act, float filmTime,
    bool orbital, bool riverBeatActive, bool exploreActive,
    bool isBenchmark, const GraphicsFeatureSwitches& switches) noexcept {
    if (switches.noAirspaceCorridors || orbital || isBenchmark) return false;
    if (mode != ShowVisualMode::FullFilm360s) return false;
    if (act == 0u) return riverBeatActive;
    if (act == 1u) return exploreActive || (filmTime >= 245.0f && filmTime < 275.0f);
    if (act == 2u) return isCrownOrbitWindow(mode, filmTime);
    return false;
}
inline bool isRooftopStrobesActive(
    ShowVisualMode mode, uint32_t act, float filmTime,
    bool orbital, bool riverBeatActive, bool exploreActive,
    bool isBenchmark, bool lampsOff, uint32_t aovMode,
    const GraphicsFeatureSwitches& switches) noexcept {
    if (switches.noRooftopStrobes || orbital || isBenchmark || lampsOff || aovMode != 0u) return false;
    if (mode != ShowVisualMode::FullFilm360s) return false;
    if (act == 0u) return riverBeatActive;
    if (act == 1u) return exploreActive || (filmTime >= 245.0f && filmTime < 275.0f);
    if (act == 2u) return isCrownOrbitWindow(mode, filmTime);
    return false;
}
M1CameraState evaluateShanghaiRiverCamera(
    int64_t riverSample, int32_t sampleRate,
    bool reducedFlash, float motionScale) noexcept;
bool isWorldAabbInCameraFrustum(
    const float minW[3], const float maxW[3],
    const M1CameraState& camera, float aspect) noexcept;
void writeModelTransform(float rows[12], const float position[3], float yaw, float pitch, float roll, float scale = 1.0f) noexcept;

// Procedural smooth-curved stage & enamel microcosm geometry kit (kit 4) for M3-M6 Solos & 360s Full Film.
Bmesh buildEnamelMicrocosmKit();

enum class FilmCameraInsert : uint8_t { None, CanopyRibbon, ParcelDock, BlackKites };

struct M1CameraState {
    float eye[3]{0.0f, 1.35f, -14.0f};
    float target[3]{0.0f, 1.60f, 4.0f};
    float up[3]{0.0f, 1.0f, 0.0f};
    float fovYRadians = 0.92f;
    float revealOpen01 = 0.0f;  // [0..1] enamel monolith / microcosm opening factor
    float emissivePulse = 0.0f; // Bounded flash-safe musical accent in [0.0, 0.06] (0.0 under --reduced-flash)
    uint32_t shotIndex = 0;     // Act / shot index
    float focusDistance = 0.0f; // Authored focal distance in scene units
    float focusWeight = 0.0f;   // 0 selects the normal scene autofocus
    float rasterFocusDistance = 0.0f; // Optional surface focus for a raster mirror substitute
    float anamorphicWeight = 0.0f; // Authored cue pupil shape; zero keeps circular bokeh
    FilmCameraInsert insert = FilmCameraInsert::None;
};

struct LetterboxViewport {
    float x = 0.0f;
    float y = 0.0f;
    float width = 1920.0f;
    float height = 1080.0f;
};

// Closed-form flash-safe (< 2 Hz) musical emissive envelope; returns 0.0f identically when reducedFlash is true.
float evaluateM1MusicalEnvelope(int64_t samplePosition, int32_t sampleRate = 48000, bool reducedFlash = false) noexcept;

// Stateless, seek-deterministic M1 camera rig over the 60-second (2,880,000-sample @ 48 kHz) Taipei slice.
M1CameraState evaluateM1Camera(
    int64_t samplePosition,
    int32_t sampleRate = 48000,
    float moodIrisAngle = 0.5f,
    bool reducedFlash = false) noexcept;

// Unified stateless, seek-deterministic camera choreography across M1, M2, M3-M5 Solos, and M6 360s Full Film.
M1CameraState evaluateShowCamera(
    ShowVisualMode mode,
    int64_t samplePosition,
    int32_t sampleRate = 48000,
    float moodIrisAngle = 0.5f,
    bool reducedFlash = false,
    float motionScale = 1.0f) noexcept;

// Computes centered 16:9 aspect-preserving destination rectangle inside any swapchain client size.
LetterboxViewport computeLetterboxViewport16x9(uint32_t swapchainWidth, uint32_t swapchainHeight) noexcept;

} // namespace boo
