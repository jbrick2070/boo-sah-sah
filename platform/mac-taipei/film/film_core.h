#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
#include "boo/api.hpp"
#include "boo/baked_physics.hpp"
#include "boo/bmesh.hpp"
#include "boo/city_modules.hpp"
#include "boo/director.hpp"
#include "boo/m1_scene.hpp"
#include "../../src/render/m1_post.hpp"

#include <array>
#include <filesystem>
#include <string>
#include <vector>

namespace boo {
struct BirdFlightPose;
}

namespace boo::film {

// Showcase raster defaults (no RT, Family edition, seed 266203, grain on).
inline constexpr uint32_t kDefaultShowcaseWidth  = 2560u;
inline constexpr uint32_t kDefaultShowcaseHeight = 1440u;
inline constexpr int32_t  kDefaultSampleRate     = 48000;
inline constexpr int64_t  kDefaultDurationSamples = 17280000LL;
inline constexpr uint64_t kDefaultFilmSeed       = 266203ULL;

// from src/render/trilogy_renderer.cpp:70
struct DrawConstants {
    float rows[12]{};
    uint32_t first = 0, mat = 0, part = 0, pad = 0;
};
static_assert(sizeof(DrawConstants) == 64, "CPU DrawConstants intermediate struct is 64 bytes");

// from src/render/trilogy_renderer.cpp:2086,3041,4100,4114 (cbuffer Draw : register(b1) in m2_mesh.hlsl:27-30)
struct DrawRootConstants {
    float taipeiKit[4]{};
    uint32_t instanceBase = 0;
};

// from src/render/trilogy_renderer.cpp:73-78
struct alignas(16) InstanceData {
    float world[12];
    float worldToObject[12];
    uint32_t meshId, materialSlice, buildingSeed, flags;
};
static_assert(sizeof(InstanceData) == 112 && offsetof(InstanceData, meshId) == 96);

// from src/render/trilogy_renderer.cpp:274
struct SceneConstants {
    float eye[3];
    float fov;
    float right[3];
    float aspect;
    float up[3];
    float time;
    float forward[3];
    float reveal;
    uint32_t width, height, act, canonical;
    float day, pulse;
    uint32_t showFlags;
    float moodAccent;
    float moodBloom, moodLight, moodCut, pad;
    float sunDir[3];
    float sunScale;
    uint32_t accumFrame, interFlags;
    float jitter[2];
    std::array<float, 4> courierLamp;
};

// from src/render/trilogy_renderer.cpp:275
using MotionRows = std::array<float, 12>;

// from src/render/trilogy_renderer.cpp:288-289
constexpr uint32_t kSceneDwords = sizeof(SceneConstants) / sizeof(uint32_t);
static_assert(kSceneDwords == 40, "Must match m2_mesh.hlsl cbuffer Scene");

// Per-set 16-byte header inside StructuredBuffer<uint> gCityLightCells (assets/shaders/city_lights.hlsli:21,45-50;
// include/boo/city_modules.hpp:42-48; uploaded in src/render/trilogy_renderer.cpp:1870,2029).
struct CityLightSetHeader {
    uint32_t firstAndCount = 0; // first | (count << 16)
    float originX = 0.0f;
    float originZ = 0.0f;
    float invPitch = 0.0f;
};

// from src/render/m1_taipei_slice.cpp:112-131 (type.M1SceneCB in docs/shader-reflection/particles-*.json)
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

// from src/render/m1_taipei_slice.cpp:133-137 (type.RotorWashCB in docs/shader-reflection/particles-vertex.json)
struct GpuRotorWashConstants {
    float hubs[6][4]{};
    float axisAndMotion[4]{};
};

// GpuLiveParticle in assets/shaders/m1_taipei_slice.hlsl / docs/shader-reflection/particles-*.json
struct GpuLiveParticle {
    float posAndAge[4]{};
    float velAndKind[4]{};
};

// from src/render/m1_taipei_slice.cpp:280-286 (type.M1TensorSubCB in tensor.spv)
struct alignas(16) GpuM1TensorSubConstants {
    float filmTime = 0.0f;
    float revealOpen01 = 0.0f;
    uint32_t midnight = 0;
    uint32_t seed = 0;
};

// from src/render/m1_taipei_slice.cpp:288-334 (type.M1PresentCB in docs/shader-reflection/present-fragment.json)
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
    float interactiveState[4]{0.5f, 0.52f, 0.42f, 1.0f};
    uint32_t interactiveMeta[4]{0, 0, 0, 0};
    float neuralMs[4]{};
    float neuralQuality[4]{};
    uint32_t neuralMeta[4]{};
    float gpuSensorA[4]{};
    float gpuSensorB[4]{};
    float cpuWorkout[4]{-1.0f, 0, 0, 0};
    float physx[4]{};
};

// ============================================================================
// Compile-time layout & offset verification against docs/shader-reflection/*.json
// ============================================================================

// 1. type.Scene (160 B, b0) in m2-mesh-vs.json, m2-depth-cutout-ps.json, m2-mesh-ps.json,
//    m2-mesh-glass-ps.json, m2-mesh-cutout-ps.json, m2-sky-ps.json, m2-facade-ps.json
static_assert(sizeof(SceneConstants) == 160, "type.Scene block_size == 160");
static_assert(offsetof(SceneConstants, eye) == 0, "type.Scene.eye offset == 0");
static_assert(offsetof(SceneConstants, fov) == 12, "type.Scene.fov offset == 12");
static_assert(offsetof(SceneConstants, right) == 16, "type.Scene.right offset == 16");
static_assert(offsetof(SceneConstants, aspect) == 28, "type.Scene.aspect offset == 28");
static_assert(offsetof(SceneConstants, up) == 32, "type.Scene.up offset == 32");
static_assert(offsetof(SceneConstants, time) == 44, "type.Scene.time offset == 44");
static_assert(offsetof(SceneConstants, forward) == 48, "type.Scene.forward offset == 48");
static_assert(offsetof(SceneConstants, reveal) == 60, "type.Scene.reveal offset == 60");
static_assert(offsetof(SceneConstants, width) == 64, "type.Scene.width offset == 64");
static_assert(offsetof(SceneConstants, height) == 68, "type.Scene.height offset == 68");
static_assert(offsetof(SceneConstants, act) == 72, "type.Scene.act offset == 72");
static_assert(offsetof(SceneConstants, canonical) == 76, "type.Scene.canonical offset == 76");
static_assert(offsetof(SceneConstants, day) == 80, "type.Scene.daylight (C++ day) offset == 80");
static_assert(offsetof(SceneConstants, pulse) == 84, "type.Scene.pulse offset == 84");
static_assert(offsetof(SceneConstants, showFlags) == 88, "type.Scene.showFlags offset == 88");
static_assert(offsetof(SceneConstants, moodAccent) == 92, "type.Scene.moodAccent offset == 92");
static_assert(offsetof(SceneConstants, moodBloom) == 96, "type.Scene.moodBloom offset == 96");
static_assert(offsetof(SceneConstants, moodLight) == 100, "type.Scene.moodLight offset == 100");
static_assert(offsetof(SceneConstants, moodCut) == 104, "type.Scene.moodCut offset == 104");
static_assert(offsetof(SceneConstants, pad) == 108, "type.Scene.audioPacked (C++ pad) offset == 108");
static_assert(offsetof(SceneConstants, sunDir) == 112, "type.Scene.sunOverrideDir (C++ sunDir) offset == 112");
static_assert(offsetof(SceneConstants, sunScale) == 124, "type.Scene.sunOverrideScale (C++ sunScale) offset == 124");
static_assert(offsetof(SceneConstants, accumFrame) == 128, "type.Scene.accumFrame offset == 128");
static_assert(offsetof(SceneConstants, interFlags) == 132, "type.Scene.interFlags offset == 132");
static_assert(offsetof(SceneConstants, jitter) == 136, "type.Scene.jitterNdc (C++ jitter) offset == 136");
static_assert(offsetof(SceneConstants, courierLamp) == 144, "type.Scene.courierLamp offset == 144");

// 2. type.Draw (20 B, b1) in m2-mesh-vs.json, m2-mesh-ps.json, m2-mesh-glass-ps.json, m2-mesh-cutout-ps.json
static_assert(sizeof(DrawRootConstants) == 20, "type.Draw block_size == 20");
static_assert(offsetof(DrawRootConstants, taipeiKit) == 0, "type.Draw.taipeiKit offset == 0");
static_assert(offsetof(DrawRootConstants, instanceBase) == 16, "type.Draw.instanceBase offset == 16");

// 3. StructuredBuffer<InstanceData> sceneInstances (stride 112 B, t8) in m2-mesh-vs.json
static_assert(sizeof(InstanceData) == 112, "InstanceData array_stride == 112");
static_assert(offsetof(InstanceData, world) == 0, "InstanceData.world offset == 0");
static_assert(offsetof(InstanceData, worldToObject) == 48, "InstanceData.worldToObject offset == 48");
static_assert(offsetof(InstanceData, meshId) == 96, "InstanceData.meshId offset == 96");
static_assert(offsetof(InstanceData, materialSlice) == 100, "InstanceData.materialSlice offset == 100");
static_assert(offsetof(InstanceData, buildingSeed) == 104, "InstanceData.buildingSeed offset == 104");
static_assert(offsetof(InstanceData, flags) == 108, "InstanceData.flags offset == 108");

// 4. StructuredBuffer<Vertex> vertices (stride 64 B, t0) in m2-mesh-vs.json
static_assert(sizeof(BmeshVertex) == 64, "Vertex array_stride == 64");
static_assert(offsetof(BmeshVertex, positionMaterial) == 0, "Vertex.p offset == 0");
static_assert(offsetof(BmeshVertex, normalPart) == 16, "Vertex.n offset == 16");
static_assert(offsetof(BmeshVertex, uvThicknessRoughness) == 32, "Vertex.uv offset == 32");
static_assert(offsetof(BmeshVertex, tangentSign) == 48, "Vertex.tangent offset == 48");

// 5. StructuredBuffer<CityPracticalLight> gCityLights (stride 48 B, t15) in m2-mesh-ps.json,
//    m2-mesh-glass-ps.json, m2-mesh-cutout-ps.json
static_assert(sizeof(CityPracticalLight) == 48, "CityPracticalLight array_stride == 48");
static_assert(offsetof(CityPracticalLight, posA) == 0, "CityPracticalLight.posA offset == 0");
static_assert(offsetof(CityPracticalLight, radius) == 12, "CityPracticalLight.radius offset == 12");
static_assert(offsetof(CityPracticalLight, posB) == 16, "CityPracticalLight.posB offset == 16");
static_assert(offsetof(CityPracticalLight, range) == 28, "CityPracticalLight.range offset == 28");
static_assert(offsetof(CityPracticalLight, color) == 32, "CityPracticalLight.color offset == 32");
static_assert(offsetof(CityPracticalLight, flags) == 44, "CityPracticalLight.flags offset == 44");

// 6. StructuredBuffer<uint> meshFirstIndices (t9), indices (t1), gCityLightCells (t16),
//    and RWStructuredBuffer<uint> verified (u0) in m2-mesh-vs.json and m2-mesh-ps.json
static_assert(sizeof(uint32_t) == 4, "StructuredBuffer<uint> array_stride == 4");
static_assert(sizeof(CityLightSetHeader) == 16, "Per-set city light cell header is 4 uints (16 B)");
static_assert(offsetof(CityLightSetHeader, firstAndCount) == 0);
static_assert(offsetof(CityLightSetHeader, originX) == 4);
static_assert(offsetof(CityLightSetHeader, originZ) == 8);
static_assert(offsetof(CityLightSetHeader, invPitch) == 12);
static_assert(kCityLightHeaderUints == 12u, "city_lights.hlsli kCityLightHeaderSize == 12");
static_assert(kCityLightCellBufferUints == 3084u, "3*4 header + 3*32*32 grid cells == 3084 uints");

// 7. Sibling film shader stages in docs/shader-reflection/{particles-*,present-fragment}.json
static_assert(sizeof(GpuM1SceneConstants) == 112, "type.M1SceneCB block_size == 112");
static_assert(offsetof(GpuM1SceneConstants, camEye) == 0);
static_assert(offsetof(GpuM1SceneConstants, fovY) == 12);
static_assert(offsetof(GpuM1SceneConstants, camRight) == 16);
static_assert(offsetof(GpuM1SceneConstants, aspect) == 28);
static_assert(offsetof(GpuM1SceneConstants, camUp) == 32);
static_assert(offsetof(GpuM1SceneConstants, filmTime) == 44);
static_assert(offsetof(GpuM1SceneConstants, camForward) == 48);
static_assert(offsetof(GpuM1SceneConstants, revealOpen01) == 60);
static_assert(offsetof(GpuM1SceneConstants, canvasWidth) == 64);
static_assert(offsetof(GpuM1SceneConstants, canvasHeight) == 68);
static_assert(offsetof(GpuM1SceneConstants, expectSeq) == 72);
static_assert(offsetof(GpuM1SceneConstants, sceneFlags) == 76);
static_assert(offsetof(GpuM1SceneConstants, emissivePulse) == 80);
static_assert(offsetof(GpuM1SceneConstants, moodIntensity) == 84);
static_assert(offsetof(GpuM1SceneConstants, shotIndex) == 88);
static_assert(offsetof(GpuM1SceneConstants, deterministicSeed) == 92);
static_assert(offsetof(GpuM1SceneConstants, meshBaseIndices) == 96);

static_assert(sizeof(GpuRotorWashConstants) == 112, "type.RotorWashCB block_size == 112");
static_assert(offsetof(GpuRotorWashConstants, hubs) == 0);
static_assert(offsetof(GpuRotorWashConstants, axisAndMotion) == 96);

static_assert(sizeof(GpuLiveParticle) == 32, "GpuLiveParticle array_stride == 32");
static_assert(offsetof(GpuLiveParticle, posAndAge) == 0);
static_assert(offsetof(GpuLiveParticle, velAndKind) == 16);

static_assert(sizeof(GpuM1TensorSubConstants) == 16, "type.M1TensorSubCB block_size == 16");
static_assert(offsetof(GpuM1TensorSubConstants, filmTime) == 0);
static_assert(offsetof(GpuM1TensorSubConstants, revealOpen01) == 4);
static_assert(offsetof(GpuM1TensorSubConstants, midnight) == 8);
static_assert(offsetof(GpuM1TensorSubConstants, seed) == 12);

// type.M1PostCB (112 B, b0) in bloom-down.spv, bloom-up.spv, composite-vertex.spv, composite-fragment.spv
static_assert(sizeof(GpuM1PostConstants) == 112, "type.M1PostCB block_size == 112");
static_assert(offsetof(GpuM1PostConstants, invSize) == 0);
static_assert(offsetof(GpuM1PostConstants, bloomThreshold) == 8);
static_assert(offsetof(GpuM1PostConstants, scaleOrVignette) == 12);
static_assert(offsetof(GpuM1PostConstants, isFirstDownsample) == 16);
static_assert(offsetof(GpuM1PostConstants, ditherSeed) == 20);
static_assert(offsetof(GpuM1PostConstants, preExposure) == 24);
static_assert(offsetof(GpuM1PostConstants, bloomIntensity) == 28);
static_assert(offsetof(GpuM1PostConstants, focusDistance) == 32);
static_assert(offsetof(GpuM1PostConstants, focusWeight) == 36);
static_assert(offsetof(GpuM1PostConstants, anamorphicWeight) == 40);
static_assert(offsetof(GpuM1PostConstants, padding) == 44);
static_assert(offsetof(GpuM1PostConstants, grade) == 48);

static_assert(sizeof(GpuM1PresentConstants) == 512, "type.M1PresentCB block_size == 512");
static_assert(offsetof(GpuM1PresentConstants, swapchainAndCanvas) == 0);
static_assert(offsetof(GpuM1PresentConstants, letterboxRect) == 16);
static_assert(offsetof(GpuM1PresentConstants, filmTime) == 32);
static_assert(offsetof(GpuM1PresentConstants, duration) == 36);
static_assert(offsetof(GpuM1PresentConstants, actProgress) == 40);
static_assert(offsetof(GpuM1PresentConstants, fps) == 44);
static_assert(offsetof(GpuM1PresentConstants, gpuMs) == 48);
static_assert(offsetof(GpuM1PresentConstants, p95Ms) == 52);
static_assert(offsetof(GpuM1PresentConstants, vramUsedMb) == 56);
static_assert(offsetof(GpuM1PresentConstants, vramBudgetMb) == 60);
static_assert(offsetof(GpuM1PresentConstants, hudFlags) == 64);
static_assert(offsetof(GpuM1PresentConstants, enginePacked) == 68);
static_assert(offsetof(GpuM1PresentConstants, swapchainBits) == 72);
static_assert(offsetof(GpuM1PresentConstants, benchProgress) == 76);
static_assert(offsetof(GpuM1PresentConstants, audioBands) == 80);
static_assert(offsetof(GpuM1PresentConstants, benchPrimary) == 96);
static_assert(offsetof(GpuM1PresentConstants, benchFill) == 112);
static_assert(offsetof(GpuM1PresentConstants, recentGpuMs) == 128);
static_assert(offsetof(GpuM1PresentConstants, volumeAndPadding) == 192);
static_assert(offsetof(GpuM1PresentConstants, livePillarMetrics) == 208);
static_assert(offsetof(GpuM1PresentConstants, livePillarMeta) == 272);
static_assert(offsetof(GpuM1PresentConstants, captionPacked) == 288);
static_assert(offsetof(GpuM1PresentConstants, captionStyle) == 352);
static_assert(offsetof(GpuM1PresentConstants, interactiveState) == 368);
static_assert(offsetof(GpuM1PresentConstants, interactiveMeta) == 384);
static_assert(offsetof(GpuM1PresentConstants, neuralMs) == 400);
static_assert(offsetof(GpuM1PresentConstants, neuralQuality) == 416);
static_assert(offsetof(GpuM1PresentConstants, neuralMeta) == 432);
static_assert(offsetof(GpuM1PresentConstants, gpuSensorA) == 448);
static_assert(offsetof(GpuM1PresentConstants, gpuSensorB) == 464);
static_assert(offsetof(GpuM1PresentConstants, cpuWorkout) == 480);
static_assert(offsetof(GpuM1PresentConstants, physx) == 496);

// ============================================================================
// Scene / Part / Transform / Constants Builders (verbatim from trilogy_renderer.cpp)
// ============================================================================

// from src/render/trilogy_renderer.cpp:480-490 (D3D12 BLAS fields dropped for Mac raster)
struct Part {
    BmeshSubmesh sub{};
    uint32_t kit = 0;
    uint32_t meshId = 0;
    std::array<float, 3> detailCenter{};
    std::array<float, 3> glassBoundsMin{}, glassBoundsMax{};
    bool glassBoundsValid = false;
    bool rasterOnly = false;
};

// from src/render/trilogy_renderer.cpp:537
struct DrawBatch {
    uint32_t first = 0, count = 0, indexCount = 0, meshId = 0;
    bool cutout = false;
    bool twoSided = false;
    bool mediaFacade = false;
};

// Logical part/draw table entry across all 7 acts of assets/cues/film_360s.json
// (from src/render/trilogy_renderer.cpp:1059-1106, 1319-1417, 1466-1605)
struct FilmPartTableEntry {
    const char* meshId;      // Committed .bmesh stem (e.g. "taipei_101_hero", "enamel_cathedral")
    const char* groupLabel;  // Sub-part group label (e.g. "vaults_210_215", "taipei_damper")
    const char* bphysId;     // Committed .bphys stem or "none"
    const char* bphysTrack;  // Track/grid name inside .bphys or "none"
    uint32_t kit;
    uint32_t partFirst;
    uint32_t partLast;
    uint32_t representativePart;
    const char* activeWindowSummary;
};

// Per-act cue metadata for all 7 acts of assets/cues/film_360s.json
struct FilmActEntry {
    uint32_t actIndex;
    const char* sceneId;
    int64_t startSample;
    int64_t endSample;
    const char* visual;
    const char* fallbackVisual;
    const char* preferredEngine;
    const char* revealId;
    int64_t revealSample;
    bool allowDirectorModulation;
};

// Plain settings/quality parameter pack with Showcase raster defaults
// (no RT, Family edition, seed 266203, grain on).
struct FilmRasterOptions {
    ShowVisualMode visualMode = ShowVisualMode::FullFilm360s;
    uint32_t width = kDefaultShowcaseWidth;
    uint32_t height = kDefaultShowcaseHeight;
    int32_t sampleRate = kDefaultSampleRate;
    int64_t durationSamples = kDefaultDurationSamples;
    Edition edition = Edition::Family;
    uint64_t seed = kDefaultFilmSeed;
    QualityPresetId qualityPreset = QualityPresetId::Showcase;
    uint32_t effectsDetail = 1u;
    bool useRt = false;
    bool grainOn = true;
    bool canonical = true;
    bool reducedFlash = false;
    float motionScale = 1.0f;
    // Live playback only (measured audio bands); zero for every reference / headless path.
    AudioReactiveState audioReactive{};
#ifdef BOO_FILM_DIRECTOR
    // The draw thread supplies one immutable snapshot to both rig and scene.
    const float* directorControls = nullptr;
    float directorAudio = -1.0f;
    double directorDelta = 1.0 / 60.0;
#endif
    bool compareDirectorLighting = false;
    const float* dlssJitterPixels = nullptr;
    bool rayReconstruction = false;
    bool temporalSuperResolution = false;
    bool integratedTensorSubstitute = false;
    bool allowFroxelFog = false;
    bool isBenchmark = false;
    bool isPtBenchmark = false;
    bool msGgxLutReady = true;
    bool localProbesReady = true;
    std::array<uint32_t, 3> cityLightSetCounts{1u, 1u, 1u};
    std::array<bool, 3> cityHasMediaFacades{true, true, true};
    GraphicsFeatureSwitches graphicsSwitches{};
};

// from src/render/trilogy_renderer.cpp:80-88
void composeAffine(const float* outer, const float* inner, float* result) noexcept;

// from src/render/trilogy_renderer.cpp:90-107
using BirdTransforms = std::array<std::array<float, 12>, 5>;
BirdTransforms articulateCityBird(const boo::BirdFlightPose& pose) noexcept;

enum class FilmBirdRole : uint32_t {
    AuthoredCity = 0,
    MirrorWitness = 1,
    FilmKettle = 2,
    DawnEgret = 3,
};

struct EvaluatedBird {
    uint32_t index = 0;
    FilmBirdRole role = FilmBirdRole::AuthoredCity;
    uint32_t species = 0; // 0 = BlackKite, 1 = GreatEgret, 2 = NightHeron
    std::array<float, 3> center{};
    float yaw = 0.f;
    float pitch = 0.f;
    float roll = 0.f;
    float scale = 1.f;
    float wingLift = 0.f;
    float wingFlex = 0.f;
    BirdTransforms transforms{};
};

struct EvaluatedBirdFrame {
    float filmTime = 0.f;
    float sceneTime = 0.f;
    uint32_t act = 2u;
    bool orbital = false;
    bool trilogyRoutes = false;
    uint32_t filmKettleCount = 0u;
    uint32_t flockSpecies = 1u; // 0 = BlackKite, 1 = GreatEgret
    std::array<float, 3> kettleFallbackCenter{};
    std::vector<EvaluatedBird> birds;
};

// Evaluates every active bird pose and articulated 5-joint transform from src/render/bird_flight.hpp.
// Shared by film_scene.cpp (FilmMeshPass) and the C bridge boo_film_evaluate_birds (--birds-dump).
EvaluatedBirdFrame evaluateFilmBirdsFrame(
    const FrameContext& f,
    ShowVisualMode visualMode = ShowVisualMode::FullFilm360s,
    uint32_t maxFlockBirds = 64u,
    bool hasKiteTemplates = true,
    bool hasEgretTemplates = true,
    bool hasHeronTemplates = true);

// from src/render/trilogy_renderer.cpp:115-117
float cityFlightMotion(const FrameContext& f) noexcept;

// from src/render/trilogy_renderer.cpp:119-152
void poseOrchid(DrawConstants& draw, uint32_t part, float reveal, float time,
                float movement, float phase, float rotorWash = 0.0f) noexcept;

// from src/render/trilogy_renderer.cpp:154-175
DrawConstants driftingPetal(uint32_t index, float time, float movement, float visibility) noexcept;

// from src/render/trilogy_renderer.cpp:178-205
bool fillInstanceData(const DrawConstants& dc, uint32_t meshId, uint32_t seed, InstanceData& out) noexcept;
InstanceData makeInstanceData(const DrawConstants& dc, uint32_t meshId, uint32_t seed);

// from src/render/trilogy_renderer.cpp:223-268
uint32_t splitTaipeiDamper(Bmesh& mesh);

// from src/render/trilogy_renderer.cpp:276-287
MotionRows cameraClipRows(const SceneConstants& c) noexcept;

// from src/render/trilogy_renderer.cpp:290-295
float halton(uint32_t i, uint32_t b) noexcept;
void normalize(float v[3]) noexcept;
void cross(const float a[3], const float b[3], float r[3]) noexcept;
bool isCutoutMaterial(uint32_t m) noexcept;
bool isGlassMaterial(uint32_t m) noexcept;

// from src/render/trilogy_renderer.cpp:296-353
uint16_t floatToHalfBits(float val) noexcept;
void packDrawMotionVectors(DrawConstants& dc, float mvX, float mvY, float mvZ) noexcept;
void buildColumnMajorCameraMatrices(
    const float eye[3],
    const float right[3],
    const float up[3],
    const float forward[3],
    float fovY,
    float aspect,
    float outWorldToView[16],
    float outViewToClip[16]) noexcept;

// from src/render/trilogy_renderer.cpp:1059-1106
bool isPartActiveInShow(const Part& p, float time, ShowVisualMode visualMode = ShowVisualMode::FullFilm360s) noexcept;

// from src/render/trilogy_renderer.cpp:2728-2737, 3003-3006
// Full per-frame part predicate combining isOrbitalCutaway, shanghaiRiverSample (82..90 s), and isPartActiveInShow.
bool isPartActiveAtFrame(const Part& p, const FrameContext& f, ShowVisualMode visualMode = ShowVisualMode::FullFilm360s) noexcept;

// from src/render/trilogy_renderer.cpp:1147-1443
DrawConstants transform(
    const Part& p,
    const FrameContext& f,
    float time,
    bool oppositeAirliner = false,
    ShowVisualMode visualMode = ShowVisualMode::FullFilm360s,
    const BakedPhysics* baked = nullptr);

// Reveal & camera timing helpers (from src/render/m1_taipei_slice.cpp:139-278, 3829-3917 and tests/integration/film_capture_gate.hpp:130-147)
const std::array<FilmActEntry, 7>& film360Acts() noexcept;
const std::vector<FilmPartTableEntry>& filmPartDrawTable() noexcept;
uint32_t findFilmActIndexAtSample(int64_t samplePosition) noexcept;
SceneCue makeFilmSceneCue(uint32_t actIndex, uint64_t baseSeed = kDefaultFilmSeed, int32_t sampleRate = kDefaultSampleRate);
FrameContext makeFilmFrameContext(
    double filmSeconds,
    const FilmRasterOptions& options = {},
    ScriptedDirector* persistentDirector = nullptr);
M1CameraState evaluateFilmCamera(
    ShowVisualMode visualMode,
    const FrameContext& ctx) noexcept;
GpuRotorWashConstants rotorWashConstants(ShowVisualMode mode, const FrameContext& ctx, float seconds) noexcept;

// from src/render/trilogy_renderer.cpp:4454-4461
SceneConstants buildOrbitalSceneConstants(
    const FrameContext& frame,
    uint32_t width,
    uint32_t height) noexcept;

// from src/render/trilogy_renderer.cpp:2728-2738, 3009-3010, 3270-3298, 3838-4081
SceneConstants buildSceneConstants(
    const FrameContext& f,
    const M1CameraState& camera,
    const FilmRasterOptions& options = {}) noexcept;

// End-to-end single-call helper: evaluates cue + ScriptedDirector + camera + SceneConstants at filmSeconds.
SceneConstants evaluateFilmSceneConstantsAt(
    double filmSeconds,
    const FilmRasterOptions& options = {},
    M1CameraState* outCamera = nullptr,
    FrameContext* outContext = nullptr) noexcept;

// Active part list query at filmSeconds across the 7 acts of film_360s.json.
std::vector<FilmPartTableEntry> evaluateActivePartsAt(
    double filmSeconds,
    const FilmRasterOptions& options = {});

// Returns districtKit[4] for cbuffer Draw : register(b1) (from src/render/trilogy_renderer.cpp:3038-3041).
std::array<float, 4> evaluateTaipeiDistrictKit(
    const FrameContext& f,
    ShowVisualMode visualMode = ShowVisualMode::FullFilm360s) noexcept;

// ============================================================================
// Post & Present Chain Builders (from src/render/m1_taipei_slice.cpp & m1_post.hpp)
// ============================================================================

// from src/render/m1_taipei_slice.cpp:54-63
uint32_t bloomLevelsFor(QualityPresetId preset) noexcept;

// from src/render/m1_taipei_slice.cpp:170-209, 254-278
ActGrade evalActGrade(float time) noexcept;
ActGrade evalFrameGrade(ShowVisualMode visualMode, const FrameContext& ctx) noexcept;

// from src/render/m1_taipei_slice.cpp:1300-1303
bool isCueSignalHijackAt(ShowVisualMode visualMode, double filmTimeSeconds) noexcept;

struct FilmPostChainConstants {
    uint32_t bloomCount = kNumBloomMips;
    std::array<uint32_t, kNumBloomMips> bloomWidths{};
    std::array<uint32_t, kNumBloomMips> bloomHeights{};
    uint32_t haloAMip = 2u;
    uint32_t haloBMip = 3u;
    std::array<GpuM1PostConstants, kNumBloomMips> bloomDown{};
    std::array<GpuM1PostConstants, kNumBloomMips> bloomUp{};
    GpuM1PostConstants composite{};
};

// from src/render/m1_taipei_slice.cpp:2131-2139, 2276-2277, 3919-4020, 4553-4564
FilmPostChainConstants buildFilmPostChainConstants(
    const FrameContext& ctx,
    const M1CameraState& cam,
    uint32_t canvasW,
    uint32_t canvasH,
    const FilmRasterOptions& options = {}) noexcept;

// from src/render/m1_taipei_slice.cpp:393-404, 3886-3917, 4401-4403, 4461-4480
// and src/render/live_accelerators.cpp:2301-2308
struct FilmLiveParticlesFrame {
    GpuM1SceneConstants scene{};
    GpuRotorWashConstants rotorWash{};
    uint32_t dispatchCount = 0u;
    uint32_t drawInstances = 0u;
    bool drawActive = false;
    std::array<float, 4> sirenParams{};
};

FilmLiveParticlesFrame buildFilmLiveParticlesFrame(
    const FrameContext& ctx,
    const M1CameraState& cam,
    uint32_t canvasW,
    uint32_t canvasH,
    const FilmRasterOptions& options = {}) noexcept;

// from src/render/m1_taipei_slice.cpp:4732-4816, 4925-4932
GpuM1PresentConstants buildFilmPresentConstants(
    const FrameContext& ctx,
    uint32_t targetWidth,
    uint32_t targetHeight,
    uint32_t canvasW,
    uint32_t canvasH,
    uint32_t targetBits,
    bool showOverlay,
    bool codecHijackActive,
    const FilmRasterOptions& options = {}) noexcept;

} // namespace boo::film
#endif // __cplusplus

// ============================================================================
// Plain C bridge exposed through PreviewBridging.h for Swift CLI & FilmRenderer
// ============================================================================
#ifdef __cplusplus
extern "C" {
#endif

typedef struct BooFilmSceneConstants {
    float eye[3];
    float fov;
    float right[3];
    float aspect;
    float up[3];
    float time;
    float forward[3];
    float reveal;
    uint32_t width;
    uint32_t height;
    uint32_t act;
    uint32_t canonical;
    float day;
    float pulse;
    uint32_t showFlags;
    float moodAccent;
    float moodBloom;
    float moodLight;
    float moodCut;
    float pad;
    float sunDir[3];
    float sunScale;
    uint32_t accumFrame;
    uint32_t interFlags;
    float jitter[2];
    float courierLamp[4];
} BooFilmSceneConstants;

_Static_assert(sizeof(BooFilmSceneConstants) == 160, "BooFilmSceneConstants must be 160 bytes (40 dwords)");

typedef struct BooFilmActivePart {
    const char* mesh_id;
    const char* group_label;
    const char* bphys_id;
    const char* bphys_track;
    uint32_t kit;
    uint32_t part_first;
    uint32_t part_last;
} BooFilmActivePart;

// Plain-C mirror of boo::GpuM1PostConstants (src/render/m1_post.hpp:28-43, 112 B = 28 dwords)
typedef struct BooFilmPostConstants {
    float inv_size[2];
    float bloom_threshold;
    float scale_or_vignette;
    uint32_t is_first_downsample;
    uint32_t dither_seed;
    float pre_exposure;
    float bloom_intensity;
    float focus_distance;
    float focus_weight;
    float anamorphic_weight;
    float padding;
    float grade[16];
} BooFilmPostConstants;

_Static_assert(sizeof(BooFilmPostConstants) == 112, "BooFilmPostConstants must be 112 bytes (28 dwords)");

// Plain-C mirror of boo::film::GpuM1SceneConstants (src/render/m1_taipei_slice.cpp:112-131, 112 B = 28 dwords)
typedef struct BooFilmM1SceneConstants {
    float cam_eye[3];
    float fov_y;
    float cam_right[3];
    float aspect;
    float cam_up[3];
    float film_time;
    float cam_forward[3];
    float reveal_open01;
    uint32_t canvas_width;
    uint32_t canvas_height;
    uint32_t expect_seq;
    uint32_t scene_flags;
    float emissive_pulse;
    float mood_intensity;
    uint32_t shot_index;
    uint32_t deterministic_seed;
    uint32_t mesh_base_indices[4];
} BooFilmM1SceneConstants;

_Static_assert(sizeof(BooFilmM1SceneConstants) == 112, "BooFilmM1SceneConstants must be 112 bytes (28 dwords)");

// Plain-C mirror of boo::film::GpuRotorWashConstants (src/render/m1_taipei_slice.cpp:133-137, 112 B = 28 dwords)
typedef struct BooFilmRotorWashConstants {
    float hubs[6][4];
    float axis_and_motion[4];
} BooFilmRotorWashConstants;

_Static_assert(sizeof(BooFilmRotorWashConstants) == 112, "BooFilmRotorWashConstants must be 112 bytes (28 dwords)");

// Plain-C mirror of boo::film::GpuM1PresentConstants (src/render/m1_taipei_slice.cpp:288-334, 512 B = 128 dwords)
typedef struct BooFilmPresentConstants {
    float swapchain_and_canvas[4];
    float letterbox_rect[4];
    float film_time;
    float duration;
    float act_progress;
    float fps;
    float gpu_ms;
    float p95_ms;
    float vram_used_mb;
    float vram_budget_mb;
    uint32_t hud_flags;
    uint32_t engine_packed;
    uint32_t swapchain_bits;
    float bench_progress;
    float audio_bands[4];
    float bench_primary[4];
    float bench_fill[4];
    float recent_gpu_ms[16];
    float volume_and_padding[4];
    float live_pillar_metrics[4][4];
    uint32_t live_pillar_meta[4];
    uint32_t caption_packed[16];
    float caption_style[4];
    float interactive_state[4];
    uint32_t interactive_meta[4];
    float neural_ms[4];
    float neural_quality[4];
    uint32_t neural_meta[4];
    float gpu_sensor_a[4];
    float gpu_sensor_b[4];
    float cpu_workout[4];
    float physx[4];
} BooFilmPresentConstants;

_Static_assert(sizeof(BooFilmPresentConstants) == 512, "BooFilmPresentConstants must be 512 bytes (128 dwords)");

typedef struct BooFilmLetterboxViewport {
    float x;
    float y;
    float width;
    float height;
} BooFilmLetterboxViewport;

BooFilmLetterboxViewport boo_film_letterbox_16x9(
    uint32_t swapchain_width,
    uint32_t swapchain_height);

void boo_film_build_present_constants(
    double film_seconds,
    uint32_t target_width,
    uint32_t target_height,
    uint32_t canvas_width,
    uint32_t canvas_height,
    uint32_t target_bits,
    uint32_t edition,
    uint64_t seed,
    bool show_overlay,
    bool codec_hijack_active,
    BooFilmPresentConstants* out_present);

size_t boo_film_scene_constants_size(void);
// Apply only after the Metal ray and split passes have admitted a held sample.
void boo_film_set_held_sample(BooFilmSceneConstants* scene, uint32_t prior);
bool boo_film_cbuffer_asserts_compiled(void);

// Evaluates SceneConstants at film_seconds with Showcase raster defaults (edition: 0 = Family, 1 = Midnight).
void boo_film_evaluate_scene_constants(
    double film_seconds,
    uint32_t width,
    uint32_t height,
    uint32_t edition,
    uint64_t seed,
    BooFilmSceneConstants* out_constants,
    bool* out_is_orbital);

// Prints the 40 SceneConstants as `name = value (0xHEX)` lines plus the active parts (mesh id, bphys id).
bool boo_film_dump_constants(
    double film_seconds,
    uint32_t edition,
    const char* resources_dir);

// Runs the R-a film-core self-test (part windows, orbital cutaway, bmesh submesh check, cbuffer size/offset asserts).
bool boo_film_run_selftest(const char* resources_dir);

// Plain-C bird evaluation bridge backed directly by src/render/bird_flight.hpp.
// role: 0 = authored_city, 1 = mirror_witness, 2 = film_kettle, 3 = dawn_egret
// species: 0 = black_kite, 1 = great_egret, 2 = night_heron
typedef struct BooFilmBirdPose {
    uint32_t role;
    uint32_t index;
    uint32_t species;
    float center[3];
    float yaw;
    float pitch;
    float roll;
    float scale;
    float wing_lift;
    float wing_flex;
    float transforms[5][12];
} BooFilmBirdPose;

typedef struct BooFilmBirdsResult {
    float film_time;
    uint32_t act;
    uint32_t count;
    uint32_t total_count;
} BooFilmBirdsResult;

// Evaluates all active film birds at film_seconds via src/render/bird_flight.hpp.
// Writes up to capacity entries into out_birds (may be NULL to query total_count).
bool boo_film_evaluate_birds(
    double film_seconds,
    uint32_t edition,
    uint64_t seed,
    BooFilmBirdPose* out_birds,
    uint32_t capacity,
    BooFilmBirdsResult* out_result);

#ifdef __cplusplus
} // extern "C"
#endif
