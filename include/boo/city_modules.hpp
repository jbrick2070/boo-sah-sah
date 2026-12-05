#pragma once

#include "boo/bmesh.hpp"

#include <array>
#include <cstdint>
#include <string_view>
#include <vector>

namespace boo {
struct CityModulePlacement {
    uint32_t kit = 0, part = 0, seed = 0;
    std::array<uint32_t, 3> modules{}; // Near, middle and distant meshes.
    std::array<float, 12> rows{}; // Module to authored kit, row-major affine transform.
    std::array<float, 3> center{}; // Bounding sphere in authored kit coordinates.
    float radius = 0.0f;
    std::array<int32_t, 2> chunk{};
};

struct CityStreetLampSource {
    uint32_t kit = 0, seed = 0;
    std::array<float, 12> rows{}; // Module-to-kit affine transform (unit lamp pole -> kit coordinates).
};

struct CityModuleLayout {
    std::vector<Bmesh> modules;
    std::vector<CityModulePlacement> placements;
    std::vector<CityStreetLampSource> streetLamps;
};

// Shared 48-byte GPU practical light layout (matches assets/shaders/city_lights.hlsli).
struct CityPracticalLight {
    float posA[3]{};
    float radius = 0.0f;
    float posB[3]{};
    float range = 0.0f;
    float color[3]{};
    uint32_t flags = 0; // bits 0..1: type (0=point, 1=tube); bit 2: 1=1.0u/m, 0=0.080u/m; bits 8..23: stable 16-bit id
};
static_assert(sizeof(CityPracticalLight) == 48, "CityPracticalLight must match HLSL 48-byte stride");

inline constexpr uint32_t kCityLightMaxCount = 128u;
inline constexpr uint32_t kCityLightSetCount = 3u;
inline constexpr uint32_t kCityLightGridDim = 32u;
inline constexpr uint32_t kCityLightHeaderUints = kCityLightSetCount * 4u;
inline constexpr uint32_t kCityLightCellBufferUints =
    kCityLightHeaderUints + kCityLightSetCount * kCityLightGridDim * kCityLightGridDim;

struct CityPracticalLightTable {
    std::vector<CityPracticalLight> lights; // Always >= 1 element (dummy zero-range sentinel if empty), <= 128
    std::vector<uint32_t> cells;            // Exact size kCityLightCellBufferUints (3084)
    std::array<uint32_t, kCityLightSetCount> setCounts{};
};

// Deterministically builds the static city practical light list (<= 128 total across Taipei/Shanghai/Shenzhen)
// and per-set 32x32 XZ lookup cell grid.
CityPracticalLightTable buildCityPracticalLights(
    const CityModuleLayout& layout,
    const Bmesh* shanghai,
    const Bmesh* shenzhen,
    const Bmesh* taipei);

// Convert the two procedural district partitions into placements at their original
// block coordinates. Retain authored structures, hero kits and unrecognized geometry.
void appendCityModules(CityModuleLayout& layout, uint32_t kit, Bmesh& authored);
inline constexpr uint32_t kSkyPlane = 76, kSkyDrone = 77;
Bmesh buildCityAircraft(uint32_t part);
inline constexpr uint32_t kHorizonSilhouette = 140u, kHorizonApron = 141u;
inline constexpr uint32_t kMediaFacadeBand = 142u;
inline constexpr uint32_t kHuangpuVessel = 143u, kHuangpuWake = 144u;
inline constexpr uint32_t kShenzhenBuoy = 145u, kRooftopStrobe = 146u, kTrafficCapsule = 147u, kAirspacePod = 148u;
inline constexpr uint32_t kTaipeiDamperPart = 178u;
inline constexpr uint32_t kShanghaiPoliceCabin=184, kShanghaiPoliceRotor=185, kShanghaiPoliceFan=186;
inline constexpr std::array<float,3> kShanghaiMainHub{0.f,1.39f,-.28f};
inline constexpr std::array<float,3> kShanghaiTailHub{0.f,.57f,-5.18f};
Bmesh buildShanghaiPoliceHelicopter();
struct ShanghaiPolicePose {
    std::array<float,3> center;
    float yaw, bank;
};
ShanghaiPolicePose shanghaiPolicePose(float riverSeconds, float motionScale) noexcept;
inline constexpr uint32_t kParcelCase=173, kParcelLine=174, kParcelDock=175;
inline constexpr std::array<float,3> kParcelDockPosition{3.35f,0.f,8.53f};
Bmesh buildParcelHardware(uint32_t part);
// "Last Light": the banner's mast (kBannerMast) or its silk (kBannerCloth), include/boo/wind_banner.hpp.
Bmesh buildWindBanner(uint32_t part);
inline constexpr uint32_t kObservatoryLiftShaft=180, kObservatoryLiftCab=181;
inline constexpr uint32_t kWaterfrontLiftRails=182, kWaterfrontLiftCab=183;
Bmesh buildCityLift(uint32_t part);
float cityLiftTravel(bool observatory, float routeSeconds, float motionScale) noexcept;
struct ParcelPose {
    std::array<float,3> center;
    std::array<float,3> lineOrigin;
    float lineLength, yaw;
};
ParcelPose sanctuaryParcelPose(float filmTime, float motionScale) noexcept;
inline constexpr uint32_t kShenzhenRelay = 86;
inline constexpr uint32_t kShenzhenRelayReceiver = 87;
inline constexpr uint32_t kShenzhenRelayHose = 88;
struct RelayFlyby {
    std::array<float,3> center;
    float yaw, pitch, bank, cameraWeight;
};
// Both the full film and the trilogy express the Shenzhen sequence in 60 local seconds.
RelayFlyby relayFlyby(float localSeconds, float motionScale) noexcept;
enum class CityBirdSpecies { BlackKite, Egret, NightHeron };
// Each body is followed by the left/right inner wings and the left/right hands.
// Bird-local axes are +Z forward and +Y up. Both hinges turn about local Z.
inline constexpr uint32_t kKiteBody = 160, kEgretBody = 165, kNightHeronBody = 192;
inline constexpr float kBirdShoulderX = .09f, kBirdWristX = .52f;
Bmesh buildCityBird(CityBirdSpecies species);
inline constexpr uint32_t kSkyBlimp = 172u;
struct BlimpSignFace {
    std::wstring_view text;
    uint32_t width, height;
    std::string_view rows; // Hex nibbles, four pixels per digit, padded at each row end.
};
struct BlimpSigns {
    std::string_view languageTag;
    BlimpSignFace front, back;
};
const BlimpSigns& cityBlimpSigns(std::string_view languageTag) noexcept;
Bmesh buildCityBlimp(const BlimpSigns& signs = cityBlimpSigns("en-US"));
inline constexpr std::array<uint32_t, 41> kAllProceduralPartIds{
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
    kNightHeronBody, kNightHeronBody + 1u, kNightHeronBody + 2u, kNightHeronBody + 3u, kNightHeronBody + 4u
};
// unit_main.cpp verifies all 43 procedural part IDs including kBannerMast/kBannerCloth (190..191).

struct HorizonSector {
    Bmesh mesh;
    std::array<float, 3> center{};
    float radius = 0.0f;
    uint32_t kit = 2u;
    uint32_t sectorIndex = 0u; // 0..7 compass arc
    uint32_t tier = 0u;        // 0 = inner basin (all presets), 1 = outer feather (skipped on Lite)
    uint32_t blockCount = 0u;
    uint32_t seed = 0u;
};

// Deterministically builds arc-split Taipei mid-distance basin horizon silhouettes
// in Taipei kit-local metres, avoiding existing placements, hero parts 2/3/4,
// Taipei 101 (>= 1250 m), Sanctuary terrace (>= 1600 m), and foothill slopes.
std::vector<HorizonSector> buildTaipeiHorizonSectors(
    const Bmesh& relief,
    const CityModuleLayout& existingLayout,
    const Bmesh& authoredTaipei);

struct MediaFacadeMount {
    Bmesh mesh;
    std::array<float, 3> center{};
    float radius = 0.0f;
    uint32_t kit = 0u;
    uint8_t aspectByte = 64u; // round(aspect * 64), clamped [32, 255]
    uint8_t phaseSeed = 0u;   // Stable per-tower phase offset in [0..255]
};

// Deterministically snaps conformal architectural media-facade bands onto surviving
// planar authored hero walls in Shanghai (kit 0, 2 mounts), Shenzhen (kit 1, 3 mounts),
// and Taipei (kit 2, 2 mounts). Gated on exact asset payload CRC per city.
std::vector<MediaFacadeMount> buildCityMediaFacades(
    uint32_t kit,
    const Bmesh& authored);

struct VesselPose {
    std::array<float, 3> center{};
    float yaw = 0.0f, pitch = 0.0f, roll = 0.0f;
};

struct BuoyPose {
    std::array<float, 3> center{};
    float pitch = 0.0f, roll = 0.0f;
    bool starboard = false;
};

struct TrafficPose {
    std::array<float, 3> center{};
    float yaw = 0.0f;
    float scale = 1.0f;
    int32_t wrapIndex = 0;
};

inline constexpr uint32_t kShenzhenBuoyCount = 4u;
inline constexpr uint32_t kShenzhenTrafficCapsuleCount = 22u;

// Phase 3 closed-manifold builders (all existing untouched m2_mesh.hlsl materials, strict UV islands).
Bmesh buildHuangpuVessel();
Bmesh buildShenzhenPatrolCraft();
Bmesh buildVesselWake();
Bmesh buildShenzhenBuoy(bool starboard);
Bmesh buildTrafficCapsule();

// Phase 3 closed-form deterministic poses (kit-local coordinates; motion = cityFlightMotion(reducedFlash, motionScale)).
VesselPose huangpuVesselPose(float riverSeconds, float motion) noexcept;
VesselPose shenzhenPatrolPose(float filmSeconds, float motion, bool exploreActive) noexcept;
BuoyPose shenzhenBuoyPose(uint32_t index, float sceneTime, float motion) noexcept;
TrafficPose shenzhenTrafficPose(uint32_t index, float sceneTime, float motion) noexcept;

struct AirspacePose {
    std::array<float, 3> center{}; // World coordinates (matching existing kSkyPlane convention)
    float yaw = 0.0f, pitch = 0.0f, roll = 0.0f, scale = 1.0f;
};

struct RooftopStrobeAnchor {
    std::array<float, 3> kitPos{}; // Kit-local coordinates (world units for kits 0/1; metres for kit 2)
    uint32_t kit = 0u;
    uint32_t seed = 0u;
};

inline constexpr uint32_t kShenzhenAirspacePodCount = 2u;
inline constexpr uint32_t kMaxRooftopStrobesPerCity = 6u;
inline constexpr uint32_t kMaxTotalRooftopStrobes = 18u;

// Phase 4 closed-manifold builders (existing untouched m2_mesh.hlsl materials, strict UV islands).
Bmesh buildAirspacePod();
Bmesh buildRooftopStrobe();

// Phase 4 closed-form deterministic airspace poses & synchronized warm-amber beacon anchors/pulse.
AirspacePose shanghaiCorridorJetPose(float riverSeconds, float motion) noexcept;
AirspacePose taipeiSongshanJetPose(float filmSeconds, float motion) noexcept;
AirspacePose shenzhenAirspacePodPose(uint32_t index, float filmSeconds, float motion) noexcept;
std::vector<RooftopStrobeAnchor> buildCityRooftopStrobeAnchors(
    uint32_t kit,
    const Bmesh& postAppendAuthored,
    const CityModuleLayout& layout);
float rooftopStrobeCrownScale(float sceneTime, bool reducedFlash, float motion) noexcept;

std::array<float,3> sanctuaryCourierPosition(float filmTime,float motionScale=1.f,float* heading=nullptr) noexcept;
uint32_t selectCityModuleLod(float distanceWorld, float worldUnitsPerMeter, uint32_t seed) noexcept;
float cityDetailScale(float distanceWorld, float worldUnitsPerMeter, uint32_t seed, uint32_t detailTier) noexcept;
} // namespace boo
