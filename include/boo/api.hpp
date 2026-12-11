#pragma once

#include <cstdint>
#include <filesystem>
#include <string>
#include <string_view>

namespace boo {

struct HudTelemetrySnapshot;
struct QualityPresetSpec;

// Section 3.4: Core backend status contract
enum class BackendStatus : uint8_t {
    Accelerated = 0, // Featured hardware actually ran and verified this frame/segment
    Substituted = 1, // Another implementation executed successfully
    Degraded    = 2, // Reduced quality, partial effect, or scripted stand-in
    Unavailable = 3, // No viable equivalent; story-safe effect omitted
    Faulted     = 4  // Implementation errored; quarantined until safe boundary retry/restart
};

// Section 8.1: Per-engine health-state contract
enum class HealthState : uint8_t {
    Probing           = 0,
    Ready             = 1,
    ActiveAccelerated = 2,
    ActiveSubstitute  = 3,
    ActiveDegraded    = 4,
    Unavailable       = 5,
    Faulted           = 6,
    Cooldown          = 7
};

enum class EngineKind : uint8_t {
    RT     = 0,
    Tensor = 1,
    NPU    = 2,
    CUDA   = 3,
    Codec  = 4
};

constexpr size_t kEngineKindCount = 5;

enum class PlaybackMode : uint8_t {
    FullFilm   = 0,
    SoloRT     = 1,
    SoloTensor = 2,
    SoloNPU    = 3,
    SoloCUDA   = 4,
    FinaleLoop = 5
};

enum class Edition : uint8_t {
    Family   = 0,
    Midnight = 1
};

enum class RendererFeatureState : uint8_t { Unavailable, Off, Active, Idle };
enum class PathTracingLevel : uint8_t { Off, Low, Medium, High };
enum class DlssMode : uint8_t { Off, Quality, Balanced, Performance };
enum class FrameGenerationMode : uint8_t { Off, Auto, X2, X3, X4, X5, X6 };
FrameGenerationMode availableFrameGenerationMode(FrameGenerationMode request, uint32_t maxGenerated) noexcept;
FrameGenerationMode nextFrameGenerationMode(FrameGenerationMode current, uint32_t maxGenerated) noexcept;
enum class ReflexMode : uint8_t { Off, On, Boost, FrameWarp };

// Phase 0..4 / v2.4.1 graphics feature switches (parsed in both main app and integration harness).
struct GraphicsFeatureSwitches {
    bool noFroxelFog = false;
    bool noPracticalLights = false;
    bool noWetnessV2 = false;
    bool forceFroxelFog = false;
    bool noCaDefocusFix = false;
    bool noSkylineStage = false;
    bool noAnisoMetals = false;
    bool noMsGgx = false;
    bool noLocalProbes = false;
    bool noResolveFireflyClamp = false;
    bool noHorizonBelt = false;
    bool noMediaFacades = false;
    bool noRiverCraft = false;
    bool noFarTraffic = false;
    bool noAirspaceCorridors = false;
    bool noRooftopStrobes = false;
};

// Neural rendering suite (include/boo/neural_rendering.hpp). Solo shows one feature on its own.
enum class NeuralFeature : uint8_t { Shading = 0, Textures = 1, RadianceCache = 2 };
inline constexpr size_t kNeuralFeatureCount = 3;
enum class NeuralSolo : uint8_t { None = 0, Shading = 1, Textures = 2, RadianceCache = 3 };
// Centre and size of the bird flock on the last frame; valid is false in shots without birds.
struct FlockFocus {
    bool valid = false;
    float center[3]{};
    float radius = 0.0f;      // covers most of the flock
    float headingYaw = 0.0f;  // lead bird's heading
    uint32_t species = 0;     // 0 black kite (Milvus migrans), 1 great egret (Ardea alba)
    float air[3]{};           // centre of the birds' airspace in this city (the first thermal rises here)
    uint32_t kettles = 0;     // thermals the kettling kites are using; 0 unless the flock is kettling
};

// A building of the city as a solid box in world coordinates (metres, Y up), for PhysX collision and
// for testing the film's bird routes against the buildings.
struct CityCollisionBox {
    float center[3]{};
    float half[3]{};
    float rotation[4]{0.0f, 0.0f, 0.0f, 1.0f}; // quaternion x, y, z, w
};

// PhysX rigid bodies to draw this frame (the PhysX suite's rigid genre). Spheres drawn with the
// renderer's marble meshes: body i uses marble look `look[i]`, and bodies sharing a look are contiguous.
// Baked PhysX cloth being played back this frame (the canopy, the "Last Light" banner), for the
// dashboard: it reads BAKED, never LIVE, since nothing is simulated at run time.
struct BakedClothInfo {
    bool active = false;
    uint32_t nodes = 0;       // stored grid nodes
    float keyRate = 0.0f;     // keys a second
    float widestOffset = 0.0f; // metres from the rest shape, this frame
};

struct PhysxBodyFrame {
    uint32_t count = 0;
    const float* poses = nullptr;         // 8 floats a body: position xyz, rotation quaternion xyzw, radius
    const float* previousPoses = nullptr; // the same a frame earlier, for motion vectors; null on the first frame
    const float* stretch = nullptr;       // optional, 3 floats a body: scale along its own x, y, z (a soft body's ellipsoid)
    const float* previousStretch = nullptr;
    uint32_t lookStart[7]{};              // bodies [lookStart[k], lookStart[k+1]) use marble look k (6 looks)
};

struct NeuralRenderingControls {
    bool enabled = false;       // Master switch; off leaves every frame untouched
    bool shading = true;        // Neural shading: MLP film grade applied to the scene
    bool textures = true;       // Neural texture compression: latent grid + decoder MLP
    bool radianceCache = true;  // Neural radiance cache: MLP trained online every frame
    bool tensorCores = true;    // Use the SM 6.10 tensor-core path when the build and GPU support it
    NeuralSolo solo = NeuralSolo::None;

    bool runs(NeuralFeature f) const noexcept {
        if (solo != NeuralSolo::None && static_cast<uint8_t>(solo) == static_cast<uint8_t>(f) + 1u) return true;
        if (!enabled) return false;
        return f == NeuralFeature::Shading ? shading : (f == NeuralFeature::Textures ? textures : radianceCache);
    }
};

enum class QualityPresetId : uint8_t {
    Safe           = 0,
    Balanced       = 1,
    Showcase       = 2,
    Experimental4K = 3,
    Lite           = 4
};

enum class AbCompareEngine : uint8_t {
    RT     = 0,
    CUDA   = 1,
    Tensor = 2,
    Codec  = 3,
    NPU    = 4
};

enum class ShowVisualMode : uint8_t {
    LegacyM0      = 0,
    M1Slice60s    = 1,
    M2Trilogy180s = 2,
    FullFilm360s  = 3,
    SoloRT        = 4,
    SoloCUDA      = 5,
    SoloTensor    = 6,
    SoloNPU       = 7
};

// Section 3.4: Honest hardware probe/execution result
struct HardwareResult {
    EngineKind engine = EngineKind::RT;
    BackendStatus status = BackendStatus::Unavailable;
    HealthState health = HealthState::Unavailable;
    std::string requestedBackend;
    std::string activeBackend;
    std::string detectedHardwareDetail;
    std::string diagnosticCode;
    std::string humanReadableReason;
    bool capabilityDetected = false;
    bool successfullyExecutedTestWork = false;
};

struct SceneCue {
    std::string sceneId;
    double startSeconds = 0.0;
    double endSeconds = 0.0;
    int64_t startSample = 0;
    int64_t endSample = 0;
    uint64_t deterministicSeed = 0;
    std::string visualPreset;
    std::string fallbackVisual;
    std::string preferredEngine;
    std::string audioSection;
    std::string revealId;
    int64_t revealSample = -1;
    bool allowDirectorModulation = true;
};

// Live "Explore" mode (NVIDIA-demo style): free-fly camera, interactive sun/time-of-day and
// practical-lamp control, AOV buffer inspection, interactive ray-traced physics marbles, plus
// NRD REBLUR motion denoising and NRD REFERENCE progressive accumulation while still.
// Default-constructed (inactive) values leave the deterministic film output untouched.
struct InteractiveView {
    static constexpr uint32_t kMaxMarbles = 12;

    bool exploreActive = false;          // Active interactive Explore session
    float blendWeight = 0.0f;            // [0..1] camera blend (1=Explore, (0,1)=smooth cubic return to film)
    float exploreGradeWeight = 0.0f;     // [0..1] Explore only (the bird camera leaves it 0): fades the act grade to neutral
    float eye[3]{0.0f, 0.0f, 0.0f};
    float target[3]{0.0f, 0.0f, 1.0f};
    float up[3]{0.0f, 1.0f, 0.0f};
    float fovYRadians = 0.92f;
    bool sunOverride = false;            // Use sunDir/sunScale instead of the scripted sun
    float sunDir[3]{0.80f, 0.34f, -0.49f};
    float sunScale = 1.0f;
    float sunElevation01 = 0.52f;        // [0..1] UI slider normalized elevation (night -> dawn -> day)
    float sunAzimuth01 = 0.42f;          // [0..1] UI slider normalized azimuth
    bool lampsOff = false;               // Switch off practical lamps (sconce / mirror halo / RTXDI emitters)
    bool accumulate = false;             // Progressive temporal accumulation + sub-pixel jitter
    uint32_t accumFrame = 0;             // 0 = reset history this frame
    // Benchmark-only half-open output-pixel rectangle. Each tile starts at
    // accumFrame 0; renderTileReset clears the image once, at the first tile.
    bool renderTileEnabled = false;
    bool renderTileReset = false;
    uint32_t renderTileX = 0;
    uint32_t renderTileY = 0;
    uint32_t renderTileWidth = 0;
    uint32_t renderTileHeight = 0;
    float abSplitRatio = 0.5f;           // [0.05..0.95] draggable RTX ON / OFF A/B split curtain
    bool soloWipeActive = false;         // Renderer-owned automatic solo presentation
    uint32_t activePreset = 0;           // 0 = free-fly, 1..6 = hero macro bookmark
    uint32_t aovMode = 0;                // 0 = Final, 1..7 = AOV buffer inspection modes
    uint32_t soloEngine = 0;             // 0 = All (Full Orchestra), 1 = RT, 2 = Tensor, 3 = NPU, 4 = CUDA, 5 = Codec
    bool studioDrawerOpen = false;       // Keeps persistent bottom Studio Dock visible across Film/Explore/Wipe
    bool customAudioActive = false;      // Highlights [MP3+] pill when external MP3/WAV/FLAC soundtrack is active
    bool audioMuted = false;             // Reflects live [MUSC]/[MUTE] state on the Studio Dock
    uint32_t audioTrackSlot = 0;         // 0 = SYNT, 1..4 = Bundled OST TRK1..4, 5 = External MP3+
    float audioToastAlpha = 0.0f;        // [0..1] fade alpha for Now Playing track toast above Studio Dock
    uint32_t marbleCount = 0;            // 0 = none (canonical), 1..kMaxMarbles = active physics spheres
    float marblePosRad[kMaxMarbles][4]{};  // xyz = world position, w = sphere radius (m)
    float marblePrevPos[kMaxMarbles][4]{}; // xyz = previous frame world position (for 3D motion vectors)
    float marbleRotQuat[kMaxMarbles][4]{}; // xyzw = unit rotation quaternion for rolling grain/anisotropy
    uint32_t marbleMat[kMaxMarbles]{};     // Material ID (3 crystal, 4 celadon, 35 amber, 8 gold, 23 nickel)
};

// Smoothed, auto-levelled, flash-safe drive signals derived from the live audio bands (see
// boo/audio_reactive.hpp). All zero means "no audio reactivity", which is what deterministic
// capture and test contexts use.
struct AudioReactiveState {
    float low = 0.0f;   // bass energy [0,1]
    float mid = 0.0f;   // mid-range energy [0,1]
    float high = 0.0f;  // treble energy [0,1]
    float beat = 0.0f;  // decaying kick / onset envelope [0,1], retriggers capped below 3 Hz
    float level = 0.0f; // overall loudness [0,1]
};

struct DirectorComparisonControls {
    float bloomStrength = 0.35f;
    float irisAngle = 0.5f;
    float lightTension = 0.25f;
    float spectralShift = 0.15f;
    float cutAccent = 0.0f;
};

// The workout flock this frame. The app's WorkoutGovernor (boo/workout_governor.hpp) fills it in;
// the default is no extra birds, which is the authored film.
struct WorkoutFlock {
    uint32_t birds = 0;   // birds to draw
    uint32_t grown = ~0u; // birds below this index are full size (all of them unless a batch is arriving)
    float front = 0.f;    // arrival front: a newer bird grows in as the front passes it
    float band = 1.f;     // birds the front covers while one bird grows in
    float size = 0.f;     // `birds` as it changes smoothly while a batch arrives
};

struct FrameContext {
    InteractiveView interactive{};
    uint64_t presentationFrame = 0;
    uint64_t hudInteractionSerial = 0; // Changes on viewer input to refresh cached controls immediately.
    int64_t samplePosition = 0;
    int32_t sampleRate = 48000;
    PlaybackMode playbackMode = PlaybackMode::FullFilm;
    int64_t playbackLoopStartSample = 0;
    int64_t playbackLoopEndSample = 0; // Exclusive; zero means no active range.
    double filmTimeSeconds = 0.0;
    double dtSeconds = 0.0; // Bounded/clamped after stall
    bool seeking = false;
    bool paused = false;
    uint64_t randomSeed = 0;
    uint32_t actIndex = 0;
    float actProgress = 0.0f;
    float audioEnvelope = 0.0f;
    AudioReactiveState audioReactive{}; // Live-playback only; never part of deterministic contexts
    float moodIrisAngle = 0.5f;
    float moodIntensity = 0.5f;
    float moodPaletteAccent = 0.5f;
    float moodBloomStrength = 0.35f;
    float moodCutAccent = 0.0f;
    DirectorComparisonControls scriptedDirectorComparison{};
    Edition edition = Edition::Family;
    QualityPresetId qualityPreset = QualityPresetId::Balanced;
    uint32_t hudMode = 0; // Full, compact, A/B, off
    bool showOverlay = true;
    bool showCaptions = false;
    const std::wstring* transientNoticeText = nullptr; // App-owned text, valid through renderFrame.
    float transientNoticeAlpha = 0.0f;
    bool reducedFlash = false;
    float motionScale = 1.0f;
    uint32_t effectsDetail = 1; // 0 sparse, 1 standard, 2 dense
    PathTracingLevel pathTracing = PathTracingLevel::Low;
    DlssMode dlssMode = DlssMode::Quality;
    bool rayReconstruction = true;
    FrameGenerationMode frameGeneration = FrameGenerationMode::Auto;
    ReflexMode reflex = ReflexMode::On;
    bool reflexAbCompare = false;   // Live Reflex 2 Frame Warp A/B split (left=warped, right=unwarped)
    bool reflexPanDemo = false;     // Continuous Explore yaw sweep to demonstrate Frame Warp hands-free
    bool reflexFreeLook = false;    // Raw-input cursor-locked free-look inside Explore mode
    NeuralRenderingControls neural{};
    uint32_t physxGenre = 0;     // PhysX suite genre (boo/physx_genres.hpp). Live only; the film itself has none
    const PhysxBodyFrame* physxBodies = nullptr; // the rigid genre's bodies, owned by the app for this frame
    uint32_t gpuWorkout = 0;     // workout dial level 0..10 (what the user asked for)
    WorkoutFlock workout{};      // the birds that level has released so far
    uint32_t flockFormation = 0; // FlockFormation (src/render/bird_flight.hpp) for the workout flock
};

inline uint32_t effectiveEffectsDetail(const FrameContext& frame) noexcept {
    return (frame.qualityPreset == QualityPresetId::Safe || frame.qualityPreset == QualityPresetId::Lite) ? 0u : frame.effectsDetail;
}

struct IEffect {
    virtual ~IEffect() = default;
    virtual const char* name() const noexcept = 0;
    virtual HardwareResult probeAndInitialize() = 0;
    virtual void preload(double atFilmTime) = 0;
    virtual void resetTo(double filmTime) = 0;
    virtual void render(const FrameContext& ctx) = 0;
    virtual void shutdown() noexcept = 0;
    virtual bool captureClean(const FrameContext&, const std::filesystem::path&, std::string* error) { if (error) *error = "Clean capture requires the M1 renderer."; return false; }

    // Optional Milestone M1+ live orchestration hooks
    virtual void onSceneBoundary(uint32_t /*actIndex*/, double /*filmTimeSeconds*/) noexcept {}
    virtual bool syncPresetBeforeFrame(const QualityPresetSpec& /*spec*/, bool /*allowImmediateResize*/) { return true; }
    virtual void setHudTelemetry(const HudTelemetrySnapshot& /*snapshot*/) noexcept {}
    virtual void setDisableRt(bool /*disable*/) noexcept {}
    virtual void setDisableCuda(bool /*disable*/) noexcept {}
    virtual void setDisableTensor(bool /*disable*/) noexcept {}
    virtual void setDisableCodec(bool /*disable*/) noexcept {}
    virtual void setCodecSignalHijackActive(bool /*active*/) noexcept {}
    virtual void setAbCompareEngine(AbCompareEngine /*engine*/) noexcept {}
    virtual bool ownsLiveEngineStatus(EngineKind /*kind*/) const noexcept { return false; }
    virtual bool queryLiveEngineStatus(EngineKind /*kind*/, HardwareResult& /*outStatus*/) const noexcept { return false; }
    virtual bool isUsingEmbeddedFallbackShader() const noexcept { return false; }
};

const char* toString(BackendStatus status) noexcept;
const char* toString(HealthState state) noexcept;
const char* toString(EngineKind kind) noexcept;
const char* toString(PlaybackMode mode) noexcept;
const char* toString(Edition edition) noexcept;
// Exact Intel PCI IDs for Gen9/Gen9.5 integrated graphics.
bool isIntelGen9Gpu(uint32_t vendorId, uint32_t deviceId) noexcept;
QualityPresetId selectStartupPreset(
    QualityPresetId requested,
    bool explicitPreset,
    bool integrated,
    bool warp,
    uint32_t vendorId,
    uint32_t deviceId,
    uint64_t totalPhysicalRamBytes,
    uint64_t localVideoMemoryBudgetBytes) noexcept;
const char* startupPresetReason(
    QualityPresetId requested,
    bool explicitPreset,
    bool integrated,
    bool warp,
    uint32_t vendorId,
    uint32_t deviceId,
    uint64_t totalPhysicalRamBytes,
    uint64_t localVideoMemoryBudgetBytes) noexcept;
const char* toString(QualityPresetId preset) noexcept;
const char* toString(AbCompareEngine engine) noexcept;
const char* toString(ShowVisualMode mode) noexcept;

bool parsePlaybackMode(std::string_view text, PlaybackMode& out) noexcept;
bool parseEdition(std::string_view text, Edition& out) noexcept;
bool parseQualityPreset(std::string_view text, QualityPresetId& out) noexcept;

// Resolves relative asset/config paths across working directory, exe directory, and repo root.
bool useInstalledAssetDirectory(); // Call once during private worker entry, before starting other threads.
std::filesystem::path resolveResourcePath(const std::filesystem::path& relativeOrAbs);

} // namespace boo
