#include "film/film_core.h"

#include "boo/audio.hpp"
#include "boo/audio_reactive.hpp"
#include "boo/canopy_cloth.hpp"
#include "boo/film_flights.hpp"
#include "boo/last_light.hpp"
#include "boo/wind_banner.hpp"
#include "boo/wind_field.hpp"
#include "bird_flight.hpp"
#include "../../src/core/cue_seed.hpp"

#include <algorithm>
#include <array>
#include <bit>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <stdexcept>
#include <string>
#include <unordered_map>
#include <vector>

static_assert(sizeof(BooFilmSceneConstants) == sizeof(boo::film::SceneConstants),
              "C bridge BooFilmSceneConstants must match C++ SceneConstants size");
static_assert(offsetof(BooFilmSceneConstants, courierLamp) == offsetof(boo::film::SceneConstants, courierLamp),
              "C bridge BooFilmSceneConstants must match C++ SceneConstants layout");

namespace boo::film {

namespace {

// from src/render/trilogy_renderer.cpp:111-113
constexpr float kOrchidRoot[3]{0.03f, -2.68f, 0.34f};

// from src/render/trilogy_renderer.cpp:220-221
constexpr float kDamperCentre[3] = {0.f, 409.5f, 0.f};
constexpr float kDamperPivotY = 426.8f;

// from src/audio/audio_reactive.cpp:9,78-81
uint32_t packAudioReactive(const AudioReactiveState& s) noexcept {
    auto clamp01 = [](float v) noexcept { return std::min(1.0f, std::max(0.0f, v)); };
    auto q = [&](float v) noexcept { return static_cast<uint32_t>(clamp01(v) * 255.0f + 0.5f); };
    return q(s.low) | (q(s.mid) << 8u) | (q(s.high) << 16u) | (q(s.beat) << 24u);
}

// from src/render/m1_taipei_slice.cpp:352-371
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

} // namespace

// from src/render/trilogy_renderer.cpp:80-88
void composeAffine(const float* outer, const float* inner, float* result) noexcept {
    for (int row = 0; row < 3; ++row) {
        const float* a = outer + 4 * row;
        for (int col = 0; col < 4; ++col) {
            result[4 * row + col] = a[0] * inner[col] + a[1] * inner[4 + col] + a[2] * inner[8 + col];
        }
        result[4 * row + 3] += a[3];
    }
}

// from src/render/trilogy_renderer.cpp:92-107
BirdTransforms articulateCityBird(const boo::BirdFlightPose& pose) noexcept {
    BirdTransforms transforms{};
    writeModelTransform(transforms[0].data(), pose.center.data(), pose.yaw, pose.pitch, pose.roll, pose.scale);
    auto hinge = [](const auto& parent, float x, float angle, auto& child) {
        const float c = std::cos(angle), s = std::sin(angle);
        // T(pivot) * Rz(angle) * T(-pivot); tips inherit the shoulder rotation.
        const float local[12] = {c, -s, 0.f, x * (1.f - c), s, c, 0.f, -x * s, 0.f, 0.f, 1.f, 0.f};
        composeAffine(parent.data(), local, child.data());
    };
    for (unsigned side = 0; side < 2; ++side) {
        const float sign = side ? 1.f : -1.f;
        hinge(transforms[0], sign * kBirdShoulderX, sign * pose.wingLift, transforms[1 + side]);
        hinge(transforms[1 + side], sign * kBirdWristX, sign * pose.wingFlex, transforms[3 + side]);
    }
    return transforms;
}

// from src/render/trilogy_renderer.cpp:115-117
float cityFlightMotion(const FrameContext& f) noexcept {
    return boo::cityFlightMotion(f.reducedFlash, f.motionScale);
}

// from src/render/trilogy_renderer.cpp:2728-2737, 3084-3185, 3564-3678
EvaluatedBirdFrame evaluateFilmBirdsFrame(
    const FrameContext& f,
    ShowVisualMode visualMode,
    uint32_t maxFlockBirds,
    bool hasKiteTemplates,
    bool hasEgretTemplates,
    bool hasHeronTemplates) {
    EvaluatedBirdFrame out{};
    const bool orbital = isOrbitalCutaway(visualMode, f);
    const bool isM2 = (visualMode == ShowVisualMode::M2Trilogy180s);
    const int32_t sr = std::max<int32_t>(1, f.sampleRate);
    const float filmTime = float(double(f.samplePosition) / sr);
    const int64_t riverSample = shanghaiRiverSample(visualMode, f);
    const float sceneTime = riverSample >= 0 ? float(double(riverSample) / sr) : filmTime;
    const uint32_t act = riverSample >= 0 ? 0u : isM2
        ? static_cast<uint32_t>(std::clamp<int64_t>(f.samplePosition / 2880000, 0, 2))
        : ((visualMode == ShowVisualMode::FullFilm360s && filmTime >= 245.f && filmTime < 275.f) ? 1u : 2u);
    const bool trilogyRoutes = isM2 || riverSample >= 0;
    const float flightMotion = cityFlightMotion(f);

    out.filmTime = filmTime;
    out.sceneTime = sceneTime;
    out.act = act;
    out.orbital = orbital;
    out.trilogyRoutes = trilogyRoutes;

    auto pushPose = [&](FilmBirdRole role, uint32_t idx, uint32_t species, const boo::BirdFlightPose& pose) {
        EvaluatedBird entry{};
        entry.index = idx;
        entry.role = role;
        entry.species = species;
        entry.center = pose.center;
        entry.yaw = pose.yaw;
        entry.pitch = pose.pitch;
        entry.roll = pose.roll;
        entry.scale = pose.scale;
        entry.wingLift = pose.wingLift;
        entry.wingFlex = pose.wingFlex;
        entry.transforms = articulateCityBird(pose);
        out.birds.push_back(entry);
    };

    if (!orbital && (visualMode != ShowVisualMode::FullFilm360s || filmTime < 335.5f)) {
        const bool showKites = (act == 2u);
        const BirdSpecies filmSpecies = showKites ? BirdSpecies::BlackKite : BirdSpecies::GreatEgret;
        const auto formation = static_cast<FlockFormation>(std::min(f.flockFormation, kFlockFormationCount - 1u));
        const BirdSpecies joinSpecies = flockSpecies(formation, showKites);
        const uint32_t authored = std::min(kCityBirdCount, 3u + effectiveEffectsDetail(f));

        for (uint32_t bird = 0; bird < authored; ++bird) {
            const auto pose = birdFlightPose(act, bird, sceneTime, flightMotion, trilogyRoutes);
            pushPose(FilmBirdRole::AuthoredCity, bird, filmSpecies == BirdSpecies::BlackKite ? 0u : 1u, pose);
        }

        if (hasHeronTemplates && f.motionScale >= 1.f &&
            visualMode == ShowVisualMode::FullFilm360s && act == 2u && !trilogyRoutes &&
            filmTime >= kMirrorWitnessStart && filmTime <= kMirrorWitnessEnd) {
            const auto pose = mirrorWitnessPose(filmTime, flightMotion);
            pushPose(FilmBirdRole::MirrorWitness, 0u, 2u, pose);
        }

        BirdSpecies flockSp = joinSpecies;
        FlockFormation flockForm = formation;
        uint32_t flockBirds = 0u;
        uint32_t filmKettle = 0u;
        const bool hasJoinTemplates = (joinSpecies == BirdSpecies::BlackKite) ? hasKiteTemplates : hasEgretTemplates;
        if (hasJoinTemplates) {
            flockBirds = std::min({f.workout.birds, maxFlockBirds, kMaxWorkoutBirds});
        }
        if (visualMode == ShowVisualMode::FullFilm360s && act == 2u && !trilogyRoutes &&
            filmTime < float(kLastLightEnd) && hasKiteTemplates) {
            filmKettle = (f.qualityPreset == QualityPresetId::Lite) ? 12u : kLastLightKites;
            flockForm = FlockFormation::Kettle;
            flockSp = BirdSpecies::BlackKite;
            flockBirds = std::max(flockBirds, filmKettle);
        }
        out.filmKettleCount = filmKettle;
        out.flockSpecies = (flockSp == BirdSpecies::BlackKite) ? 0u : 1u;

        if (flockBirds > 0u) {
            auto flockFrame = workoutFlockFrame(act, sceneTime, flightMotion, trilogyRoutes);
            if (filmKettle) flockFrame.lean = kLastLightKettleLean;
            out.kettleFallbackCenter = flockFrame.centre;
            const WorkoutFlock arrival = f.workout;
            const float flockSize = filmKettle
                ? std::max(float(filmKettle), arrival.size > 0.f ? std::min(arrival.size, float(flockBirds)) : float(flockBirds))
                : (arrival.size > 0.f ? std::min(arrival.size, float(flockBirds)) : float(flockBirds));

            for (uint32_t b = 0; b < flockBirds; ++b) {
                auto pose = workoutBirdPose(act, flockForm, b, flockBirds, flockSize, sceneTime,
                                            flightMotion, trilogyRoutes, flockFrame);
                if (b >= filmKettle) {
                    pose.scale *= workoutBirdArrival(b, arrival.grown, arrival.front, arrival.band);
                }
                pushPose(FilmBirdRole::FilmKettle, b, out.flockSpecies, pose);
            }
        }
    }

    if (!orbital && hasEgretTemplates && f.motionScale >= 1.f &&
        visualMode == ShowVisualMode::FullFilm360s &&
        filmTime >= kDawnEgretStart && filmTime <= kDawnEgretEnd) {
        for (uint32_t bird = 0; bird < kDawnEgretCount; ++bird) {
            const auto pose = dawnEgretPose(filmTime, bird, flightMotion);
            pushPose(FilmBirdRole::DawnEgret, bird, 1u, pose);
        }
    }

    return out;
}

// from src/render/trilogy_renderer.cpp:119-152
void poseOrchid(DrawConstants& draw, uint32_t part, float reveal, float time,
                float movement, float phase, float rotorWash) noexcept {
    const float wind = terraceBreeze(time, phase); // the shared wind field (boo/wind_field.hpp)
    const float nod = std::sin(time * .62f + .65f + phase);
    const float origin[3]{};
    float stem[12];
    writeModelTransform(stem, origin, 0.f, movement * (.043f * nod - .13f * rotorWash),
                        movement * (.07f * wind + .28f * rotorWash), 1.f);
    for (int row = 0; row < 3; ++row) {
        const float* axis = stem + 4 * row;
        stem[4 * row + 3] = kOrchidRoot[row] -
            (axis[0] * kOrchidRoot[0] + axis[1] * kOrchidRoot[1] + axis[2] * kOrchidRoot[2]);
    }
    float rooted[12];
    composeAffine(draw.rows, stem, rooted);
    if (part < 10 || part > 16) {
        std::copy_n(rooted, 12, draw.rows);
        return;
    }
    // These parts were sculpted around the flower's throat. Opposite
    // wings cup toward the viewer together, with a small offset in timing.
    float pitch = 0.f, yaw = 0.f, roll = 0.f;
    if (part <= 14) {
        const float wingPhase = float(part - 10) * .58f + phase;
        const float wave = std::sin(time * .97f + wingPhase) + .28f * std::sin(time * 1.61f + wingPhase);
        const float side = (part == 11 || part == 13) ? -1.f : 1.f;
        yaw = part == 10 ? 0.f : side * .13f * wave * movement;
        pitch = (part == 10 ? .09f : .036f) * wave * movement;
        roll = part >= 13 ? side * .065f * wave * movement : 0.f;
    }
    float blade[12];
    writeModelTransform(blade, origin, yaw, pitch, roll, .35f + .65f * reveal);
    composeAffine(rooted, blade, draw.rows);
}

// from src/render/trilogy_renderer.cpp:154-175
DrawConstants driftingPetal(uint32_t index, float time, float movement, float visibility) noexcept {
    // Stagger launch, fall and tumble. Shrink at both ends so the reset is invisible.
    const float seed = float(index);
    const float clock = time * (.45f + .55f * movement);
    const float cycles = clock * (.075f + .004f * float(index % 5u)) + seed * .618034f;
    const float fall = cycles - std::floor(cycles);
    const float angle = seed * 2.39996f + fall * (1.35f + .65f * movement);
    const float radius = 1.1f + fall * (1.1f + .25f * float(index % 4u));
    const float position[3] = {
        radius * std::cos(angle) + .17f * std::sin(12.f * fall + seed),
        6.65f - 3.7f * fall + .17f * std::sin(8.f * fall + seed),
        5.55f + radius * .65f * std::sin(angle)
    };
    const float envelope = std::clamp(std::min(fall, 1.f - fall) * 9.f, 0.f, 1.f);
    const float scale = (.074f + .014f * float(index % 4u)) * visibility * envelope * envelope * (3.f - 2.f * envelope);
    DrawConstants draw{};
    writeModelTransform(draw.rows, position, angle + fall * 4.f, .65f * std::sin(9.f * fall + seed),
                        seed + .85f * std::sin(11.f * fall + seed), std::max(.0001f, scale));
    draw.mat = index % 3u == 0 ? 4u : 9u; // Celadon and ruby from the parent blossom.
    draw.part = 14u;
    return draw;
}

// from src/render/trilogy_renderer.cpp:178-205
bool fillInstanceData(const DrawConstants& dc, uint32_t meshId, uint32_t seed, InstanceData& out) noexcept {
    out = InstanceData{};
    std::copy_n(dc.rows, 12, out.world);
    const float* m = dc.rows;
    float* inv = out.worldToObject;
    inv[0] = m[5] * m[10] - m[6] * m[9]; inv[1] = m[2] * m[9] - m[1] * m[10]; inv[2] = m[1] * m[6] - m[2] * m[5];
    inv[4] = m[6] * m[8] - m[4] * m[10]; inv[5] = m[0] * m[10] - m[2] * m[8]; inv[6] = m[2] * m[4] - m[0] * m[6];
    inv[8] = m[4] * m[9] - m[5] * m[8];  inv[9] = m[1] * m[8] - m[0] * m[9];  inv[10] = m[0] * m[5] - m[1] * m[4];
    const float det = m[0] * inv[0] + m[1] * inv[4] + m[2] * inv[8];
    const float cofactorMagnitude = std::abs(m[0] * inv[0]) + std::abs(m[1] * inv[4]) + std::abs(m[2] * inv[8]);
    if (!std::isfinite(det) || std::abs(det) <= 1e-6f * cofactorMagnitude) return false;
    for (int row = 0; row < 3; ++row) {
        float* r = inv + 4 * row;
        for (int col = 0; col < 3; ++col) r[col] /= det;
        r[3] = -(r[0] * m[3] + r[1] * m[7] + r[2] * m[11]);
    }
    out.meshId = meshId;
    out.materialSlice = dc.mat;
    out.buildingSeed = seed;
    out.flags = dc.part;
    return true;
}

InstanceData makeInstanceData(const DrawConstants& dc, uint32_t meshId, uint32_t seed) {
    InstanceData out;
    if (!fillInstanceData(dc, meshId, seed, out)) throw std::runtime_error("Singular city instance transform");
    return out;
}

// from src/render/trilogy_renderer.cpp:223-268
uint32_t splitTaipeiDamper(Bmesh& mesh) {
    const size_t subCount = mesh.submeshes.size();
    uint32_t moved = 0;
    for (size_t si = 0; si < subCount; ++si) {
        BmeshSubmesh sub = mesh.submeshes[si];
        if (sub.part != 0u || sub.material != 8u) continue;
        auto inside = [&](uint32_t index) {
            const float* p = mesh.vertices[index].positionMaterial;
            const float dx = p[0] - kDamperCentre[0], dz = p[2] - kDamperCentre[2];
            return std::abs(p[1] - kDamperCentre[1]) <= 3.1f && dx * dx + dz * dz <= 3.0f * 3.0f;
        };
        std::vector<uint32_t> keep, damper;
        keep.reserve(sub.indexCount);
        for (uint32_t t = 0; t < sub.indexCount; t += 3) {
            const uint32_t* tri = &mesh.indices[sub.firstIndex + t];
            auto& to = (inside(tri[0]) && inside(tri[1]) && inside(tri[2])) ? damper : keep;
            to.insert(to.end(), tri, tri + 3);
        }
        if (damper.empty()) continue;
        std::copy(keep.begin(), keep.end(), mesh.indices.begin() + sub.firstIndex);
        mesh.submeshes[si].indexCount = static_cast<uint32_t>(keep.size());
        BmeshSubmesh own = sub;
        own.part = kTaipeiDamperPart;
        own.firstVertex = static_cast<uint32_t>(mesh.vertices.size());
        own.firstIndex = static_cast<uint32_t>(mesh.indices.size());
        std::unordered_map<uint32_t, uint32_t> remap;
        for (uint32_t index : damper) {
            auto [it, fresh] = remap.try_emplace(index, static_cast<uint32_t>(mesh.vertices.size()));
            if (fresh) {
                BmeshVertex v = mesh.vertices[index];
                v.normalPart[3] = float(kTaipeiDamperPart);
                mesh.vertices.push_back(v);
            }
            mesh.indices.push_back(it->second);
        }
        own.vertexCount = static_cast<uint32_t>(mesh.vertices.size()) - own.firstVertex;
        own.indexCount = static_cast<uint32_t>(damper.size());
        mesh.submeshes.push_back(own);
        moved += own.indexCount / 3u;
    }
    return moved;
}

// from src/render/trilogy_renderer.cpp:276-287
MotionRows cameraClipRows(const SceneConstants& c) noexcept {
    MotionRows rows{};
    const float fy = 1.f / std::tan(c.fov * 0.5f);
    for (size_t axis = 0; axis < 3; ++axis) {
        rows[axis] = c.right[axis] * fy / c.aspect;
        rows[4 + axis] = c.up[axis] * fy;
        rows[8 + axis] = c.forward[axis];
    }
    for (size_t row = 0; row < 3; ++row)
        for (size_t axis = 0; axis < 3; ++axis) rows[4 * row + 3] -= rows[4 * row + axis] * c.eye[axis];
    return rows;
}

// from src/render/trilogy_renderer.cpp:290-295
float halton(uint32_t i, uint32_t b) noexcept {
    float f = 1, r = 0;
    while (i) { f /= float(b); r += f * float(i % b); i /= b; }
    return r;
}

template <typename Scene>
static void setHeldSample(Scene& c, uint32_t prior) noexcept {
    c.interFlags |= 2u;
    c.accumFrame = prior;
    const uint32_t k = (prior % 64u) + 1u;
    c.jitter[0] = (halton(k, 2) - 0.5f) * 2.0f / float(c.width);
    c.jitter[1] = (halton(k, 3) - 0.5f) * 2.0f / float(c.height);
}

void normalize(float v[3]) noexcept {
    float l = std::sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
    for (int c = 0; c < 3; ++c) v[c] /= std::max(l, 1e-6f);
}

void cross(const float a[3], const float b[3], float r[3]) noexcept {
    r[0] = a[1] * b[2] - a[2] * b[1];
    r[1] = a[2] * b[0] - a[0] * b[2];
    r[2] = a[0] * b[1] - a[1] * b[0];
}

bool isCutoutMaterial(uint32_t m) noexcept { return m == 29u || m == 36u; }
bool isGlassMaterial(uint32_t m) noexcept { return m == 3u || m == 4u || m == 18u || m == 35u || m == 40u; }

// from src/render/trilogy_renderer.cpp:296-353
uint16_t floatToHalfBits(float val) noexcept {
    if (!std::isfinite(val)) return 0u;
    val = std::clamp(val, -65504.0f, 65504.0f);
    uint32_t bits = 0;
    std::memcpy(&bits, &val, sizeof(bits));
    const uint32_t sign = (bits >> 16u) & 0x8000u;
    const int32_t exp32 = static_cast<int32_t>((bits >> 23u) & 0xFFu) - 127;
    uint32_t mant = bits & 0x007FFFFFu;
    if (exp32 < -24) return static_cast<uint16_t>(sign);
    if (exp32 < -14) {
        mant |= 0x00800000u;
        const int32_t shift = -14 - exp32;
        const uint32_t sub = (mant + (1u << (shift + 12))) >> (shift + 13);
        return static_cast<uint16_t>(sign | (sub & 0x03FFu));
    }
    if (exp32 > 15) return static_cast<uint16_t>(sign | 0x7BFFu);
    const uint32_t exp16 = static_cast<uint32_t>(exp32 + 15) << 10u;
    const uint32_t mant16 = (mant + 0x00001000u) >> 13u;
    return static_cast<uint16_t>(sign | (exp16 + mant16));
}

void packDrawMotionVectors(DrawConstants& dc, float mvX, float mvY, float mvZ) noexcept {
    const uint16_t hx = floatToHalfBits(mvX);
    const uint16_t hy = floatToHalfBits(mvY);
    const uint16_t hz = floatToHalfBits(mvZ);
    dc.part = (dc.part & 0xFFFFu) | (static_cast<uint32_t>(hx) << 16u);
    dc.pad  = static_cast<uint32_t>(hy) | (static_cast<uint32_t>(hz) << 16u);
}

void buildColumnMajorCameraMatrices(
    const float eye[3],
    const float right[3],
    const float up[3],
    const float forward[3],
    float fovY,
    float aspect,
    float outWorldToView[16],
    float outViewToClip[16]) noexcept {
    const float tx = -(right[0] * eye[0] + right[1] * eye[1] + right[2] * eye[2]);
    const float ty = -(up[0] * eye[0] + up[1] * eye[1] + up[2] * eye[2]);
    const float tz = -(forward[0] * eye[0] + forward[1] * eye[1] + forward[2] * eye[2]);
    outWorldToView[0]  = right[0]; outWorldToView[1]  = up[0]; outWorldToView[2]  = forward[0]; outWorldToView[3]  = 0.0f;
    outWorldToView[4]  = right[1]; outWorldToView[5]  = up[1]; outWorldToView[6]  = forward[1]; outWorldToView[7]  = 0.0f;
    outWorldToView[8]  = right[2]; outWorldToView[9]  = up[2]; outWorldToView[10] = forward[2]; outWorldToView[11] = 0.0f;
    outWorldToView[12] = tx;       outWorldToView[13] = ty;    outWorldToView[14] = tz;         outWorldToView[15] = 1.0f;

    const float fy = 1.0f / std::tan(std::max(fovY * 0.5f, 0.05f));
    constexpr float zNear = 0.1f;
    constexpr float zFar = 3200.0f;
    std::memset(outViewToClip, 0, sizeof(float) * 16);
    outViewToClip[0]  = fy / std::max(aspect, 1e-4f);
    outViewToClip[5]  = fy;
    outViewToClip[10] = zFar / (zFar - zNear);
    outViewToClip[11] = 1.0f;
    outViewToClip[14] = -zNear * zFar / (zFar - zNear);
}

// from src/render/trilogy_renderer.cpp:1059-1106
bool isPartActiveInShow(const Part& p, float time, ShowVisualMode visualMode) noexcept {
    const uint32_t pt = p.sub.part;
    const bool hero = p.kit >= 4;
    // "Last Light" keeps the dusk sky clean: the blimp joins the city after the opening's 45 s cut.
    if (p.kit == 2 && pt == kSkyBlimp && visualMode == ShowVisualMode::FullFilm360s && time < float(kLastLightEnd)) return false;
    // Its banner stands on the terrace only in the full film's opening.
    if (p.kit == 2 && (pt == kBannerMast || pt == kBannerCloth))
        return visualMode == ShowVisualMode::FullFilm360s && time < float(kLastLightEnd);
    if (p.kit == 2 && (pt == kSkyPlane || pt == kSkyDrone || pt == kSkyBlimp || (pt >= kParcelCase && pt <= kParcelDock)) &&
        visualMode == ShowVisualMode::FullFilm360s && time >= 335.5f) return false;
    if (visualMode == ShowVisualMode::SoloRT) {
        return p.kit == 2 || p.kit == 3 || (hero && pt >= 200 && pt <= 215);
    }
    if (visualMode == ShowVisualMode::SoloTensor) {
        return p.kit == 2 || p.kit == 3 || (hero && pt >= 210 && pt <= 219);
    }
    if (visualMode == ShowVisualMode::SoloNPU) {
        return p.kit == 2 || p.kit == 3 || (hero && ((pt >= 210 && pt <= 215) || (pt >= 220 && pt <= 227)));
    }
    if (visualMode == ShowVisualMode::SoloCUDA) {
        return p.kit == 2 || p.kit == 3 || (hero && pt >= 210 && pt <= 215);
    }
    // FullFilm360s 7-act activation
    if (time < 45.f) {
        return p.kit == 2 || p.kit == 3 || (hero && pt >= 210 && pt <= 215 && time >= 30.5f);
    }
    if (time < 100.f) {
        return p.kit == 2 || p.kit == 3 || (hero && pt >= 200 && pt <= 215);
    }
    if (time < 150.f) {
        return p.kit == 2 || p.kit == 3 || (hero && pt >= 210 && pt <= 219);
    }
    if (time < 195.f) {
        return p.kit == 2 || p.kit == 3 || (hero && ((pt >= 210 && pt <= 215) || (pt >= 220 && pt <= 227)));
    }
    if (time < 245.f) {
        return p.kit == 2 || p.kit == 3 || (hero && pt >= 210 && pt <= 215);
    }
    if (time < 275.f) {
        return p.kit == 1; // Act 5 Signal Hijack over Shenzhen Bay eVTOL
    }
    if (time < 338.5f) {
        return p.kit == 2 || p.kit == 3 || (hero && ((pt >= 200 && pt <= 207) || (pt >= 210 && pt <= 227)));
    }
    // Dawn Bathroom / Alcove finale: show distant Taipei 101, Xinyi skyline & Taipei Basin ground/ridges (excluding street trees & rooftop altar)
    if (p.kit == 2) return pt == 0u || pt == 3u || pt == 4u || pt == 6u || pt == kTaipeiDamperPart;
    return p.kit == 3 || (hero && pt >= 230 && pt <= 249);
}

// from src/render/trilogy_renderer.cpp:2728-2737, 3003-3006
bool isPartActiveAtFrame(const Part& p, const FrameContext& f, ShowVisualMode visualMode) noexcept {
    if (isOrbitalCutaway(visualMode, f)) return false;
    const bool isM2 = (visualMode == ShowVisualMode::M2Trilogy180s);
    const float filmTime = float(double(f.samplePosition) / std::max<int32_t>(1, f.sampleRate));
    const int64_t riverSample = shanghaiRiverSample(visualMode, f);
    const uint32_t act = riverSample >= 0 ? 0u : isM2
        ? static_cast<uint32_t>(std::clamp<int64_t>(f.samplePosition / 2880000, 0, 2))
        : ((visualMode == ShowVisualMode::FullFilm360s && filmTime >= 245.f && filmTime < 275.f) ? 1u : 2u);
    return (isM2 || riverSample >= 0)
        ? (p.kit == act || (act == 2 && p.kit >= 2))
        : isPartActiveInShow(p, filmTime, visualMode);
}

// from src/render/trilogy_renderer.cpp:1147-1443
DrawConstants transform(
    const Part& p,
    const FrameContext& f,
    float time,
    bool oppositeAirliner,
    ShowVisualMode visualMode,
    const BakedPhysics* baked) {
    const BakedPhysics& phys = baked ? *baked : filmBakedPhysics();
    DrawConstants dc{};
    float scale = 1, x = 0, y = 0, z = 0, yaw = 0, pitch = 0, roll = 0;
    auto smoother = [](float v) { v = std::clamp(v, 0.f, 1.f); return v * v * v * (v * (v * 6.f - 15.f) + 10.f); };
    float rotorTilt = 0.0f;
    const bool police = p.kit == 0 && p.sub.part >= kShanghaiPoliceCabin && p.sub.part <= kShanghaiPoliceFan;
    if (police) {
        const auto helicopter = shanghaiPolicePose(time, cityFlightMotion(f));
        x = helicopter.center[0]; y = helicopter.center[1]; z = helicopter.center[2];
        yaw = helicopter.yaw; roll = helicopter.bank;
    }
    if (p.kit == 1 && p.sub.part >= 20u && p.sub.part <= 24u) {
        constexpr float radius = 12.f - 0.67f;
        constexpr float halfPi = 1.57079632679f;
        const float routeTime = visualMode == ShowVisualMode::FullFilm360s
            ? 2.f * (time - 245.f) : time - 60.f;
        const float along = -23.f + 1.1f * std::clamp(routeTime, 0.f, 60.f)
            + 4.25f * float(p.sub.part - 20u);
        const float turn = std::clamp(along / radius, 0.f, halfPi);
        x = -19.4f - radius * std::cos(turn) + std::max(0.f, along - radius * halfPi);
        z = 27.6f + radius * std::sin(turn) + std::min(0.f, along);
        yaw = turn - halfPi;
    }
    if (p.kit == 1 && p.sub.part >= 100 && p.sub.part <= 125) {
        const auto pose = evaluateEvtolPose(visualMode, time);
        x = pose.position[0]; y = pose.position[1]; z = pose.position[2];
        yaw = pose.yaw; pitch = pose.pitch; roll = pose.roll;
        rotorTilt = pose.rotorTilt();
    }
    if (p.kit == 2) {
        scale = .080f; x = 18.5f; z = 60.0f;
        if (visualMode == ShowVisualMode::FullFilm360s && time >= 335.5f) {
            const float care = keepsakeCare(time);
            scale = .080f - .016f * care;
            x = 18.5f + 14.5f * care;
            y = -9.6f * care;
            z = 60.0f + 6.0f * care;
        }
    }
    if (p.kit == 3) {
        x = 0; y = 5.85f; z = 5.5f; scale = 1.05f; yaw = -.10f;
        if (visualMode == ShowVisualMode::FullFilm360s) {
            const float care = keepsakeCare(time);
            scale *= 1.f - .962f * care;
            x = 0.402f * care;
            y -= 2.113f * care;
            z += 0.735f * care;
            yaw = -.10f - .08f * care;
        }
    }
    if (p.sub.part == kSkyDrone && p.kit == 2) {
        const float motion = cityFlightMotion(f);
        const auto pos = sanctuaryCourierPosition(time, motion, &yaw);
        x = pos[0]; y = pos[1]; z = pos[2]; scale = .61f;
        roll = .10f * motion;
    }
    if (p.kit == 1 && p.sub.part >= kShenzhenRelay && p.sub.part <= kShenzhenRelayHose) {
        const float localTime = visualMode == ShowVisualMode::FullFilm360s ? (time - 245.f) * 2.f : time - 60.f;
        const auto relay = relayFlyby(localTime, cityFlightMotion(f));
        x = relay.center[0]; y = relay.center[1]; z = relay.center[2];
        yaw = relay.yaw; pitch = relay.pitch; roll = relay.bank; scale = 1.8f;
    }
    if (p.sub.part == kSkyBlimp && p.kit == 2) {
        const float crossing = visualMode == ShowVisualMode::M2Trilogy180s ? 148.f : 13.f;
        const float phase = (time - crossing) * .019f * cityFlightMotion(f);
        const float sn = std::sin(phase), cs = std::cos(phase);
        x = 26.f + 30.f * sn; y = 32.f + .50f * sn; z = 104.f + 12.f * (1.f - cs);
        yaw = -std::atan2(12.f * sn, 30.f * cs);
        scale = 1.f;
    }
    if (p.sub.part == kSkyPlane && p.kit < 3) {
        const bool trilogy = visualMode == ShowVisualMode::M2Trilogy180s;
        const float crossing = p.kit == 2 ? (trilogy ? 148.f : 13.f) : (p.kit == 1 ? (trilogy ? 84.f : 257.f) : 40.f);
        const float motion = cityFlightMotion(f);
        if (oppositeAirliner) {
            const float a = (time - crossing - 4.f) * .026f * motion;
            x = -21.f - 111.f * std::sin(a); z = 162.f - 20.f * std::cos(a);
            y = 38.f + 1.6f * std::sin(a);
            yaw = std::atan2(-111.f * std::cos(a), 20.f * std::sin(a));
            roll = -.07f * motion; scale = .76f;
        } else {
            const float a = (time - crossing) * .031f * motion;
            x = 7.f + 125.f * std::sin(a); z = 119.f - 29.f * std::cos(a);
            y = (p.kit == 2 ? 41.f : (p.kit == 1 ? 26.f : 29.f)) + 2.f * std::sin(a);
            yaw = std::atan2(125.f * std::cos(a), 29.f * std::sin(a));
            roll = .085f * motion; scale = .90f;
        }
    }
    if (p.kit == 2 && (p.sub.part == kObservatoryLiftShaft || p.sub.part == kObservatoryLiftCab)) {
        const float local = visualMode == ShowVisualMode::M2Trilogy180s ? time - 120.f : time;
        const float lift = p.sub.part == kObservatoryLiftCab ? cityLiftTravel(true, local, cityFlightMotion(f)) : 0.f;
        x += -10.9f * scale;
        y += (396.5f + lift) * scale;
        z += -11.6f * scale;
    }
    if (p.kit == 1 && (p.sub.part == kWaterfrontLiftRails || p.sub.part == kWaterfrontLiftCab)) {
        const float local = visualMode == ShowVisualMode::FullFilm360s ? time - 245.f : time - 60.f;
        const float lift = p.sub.part == kWaterfrontLiftCab ? cityLiftTravel(false, local, cityFlightMotion(f)) : 0.f;
        scale = .80f;
        x = -7.28f; y = -.44f + lift * scale; z = 57.45f; yaw = -.05f;
    }
    if (p.kit >= 4) {
        const uint32_t pt = p.sub.part;
        if (pt >= 200 && pt <= 207) {
            yaw = 0.f;
        } else if (pt >= 210 && pt <= 215) {
            if (visualMode == ShowVisualMode::FullFilm360s && time < 45.f) {
                y = -4.5f * (1.f - smoother((time - 30.5f) / 7.5f));
            }
        } else if (pt >= 216 && pt <= 219) {
            y = 0.14f * std::sin(time * 0.85f + float(pt - 216) * 1.15f);
        } else if (pt >= 220 && pt <= 223) {
            const float iris = std::clamp(f.moodIrisAngle, 0.f, 1.f);
            const float dir = (pt & 1u) ? -1.f : 1.f;
            x = 0.f; y = 5.75f; z = 5.50f;
            scale = 0.96f + 0.08f * iris;
            const bool geared = phys.find("iris_vane_0") != nullptr;
            roll = dir * (0.04f * std::sin(time * .32f) + (geared ? 0.f : (iris - .5f) * .12f));
            yaw = .018f * std::sin(time * .4f + float(pt - 220));
        } else if (pt >= 224 && pt <= 227) {
            const float localT = (visualMode == ShowVisualMode::SoloNPU) ? std::fmod(time, 45.f) : (time - 150.f);
            const float bloom = smoother((localT - 20.f) / 6.5f);
            (void)bloom;
        }
    }
    float lineLength = 1.f;
    if (p.kit == 2 && (p.sub.part == kBannerMast || p.sub.part == kBannerCloth)) {
        x = 0.f; y = 0.f; z = 0.f; yaw = 0.f; pitch = 0.f; roll = 0.f; scale = 1.f;
    }
    if (p.kit == 2 && p.sub.part == kParcelDock) {
        x = kParcelDockPosition[0]; y = kParcelDockPosition[1]; z = kParcelDockPosition[2]; scale = 1.f;
    } else if (p.kit == 2 && (p.sub.part == kParcelCase || p.sub.part == kParcelLine)) {
        const auto parcel = sanctuaryParcelPose(time, cityFlightMotion(f));
        const bool line = p.sub.part == kParcelLine;
        const auto& position = line ? parcel.lineOrigin : parcel.center;
        x = position[0]; y = position[1]; z = position[2];
        yaw = line ? 0.f : parcel.yaw;
        scale = 1.f;
        if (line) lineLength = parcel.lineLength;
    }
    const float position[3] = {x, y, z};
    float rows[12];
    writeModelTransform(rows, position, yaw, pitch, roll, scale);
    rows[5] *= lineLength;
    std::copy_n(rows, 12, dc.rows);
    if (p.kit == 2 && p.sub.part == kTaipeiDamperPart) {
        if (const BakedTrack* damper = phys.find("taipei_damper")) {
            const BakedPose swing = damper->sample(time);
            const float motion = cityFlightMotion(f);
            float q[4] = {swing.rotation[0] * motion, swing.rotation[1] * motion, swing.rotation[2] * motion, 1.f + (swing.rotation[3] - 1.f) * motion};
            const float n = std::sqrt(q[0] * q[0] + q[1] * q[1] + q[2] * q[2] + q[3] * q[3]);
            for (float& c : q) c /= std::max(n, 1e-9f);
            const float qx = q[0], qy = q[1], qz = q[2], qw = q[3];
            const float r[9] = {1.f - 2.f * (qy * qy + qz * qz), 2.f * (qx * qy - qz * qw), 2.f * (qx * qz + qy * qw),
                                2.f * (qx * qy + qz * qw), 1.f - 2.f * (qx * qx + qz * qz), 2.f * (qy * qz - qx * qw),
                                2.f * (qx * qz - qy * qw), 2.f * (qy * qz + qx * qw), 1.f - 2.f * (qx * qx + qy * qy)};
            const float pv[3] = {0.f, kDamperPivotY, 0.f};
            float local[12];
            for (int row = 0; row < 3; ++row) {
                local[row * 4] = r[row * 3]; local[row * 4 + 1] = r[row * 3 + 1]; local[row * 4 + 2] = r[row * 3 + 2];
                local[row * 4 + 3] = pv[row] - (r[row * 3] * pv[0] + r[row * 3 + 1] * pv[1] + r[row * 3 + 2] * pv[2]);
            }
            float composed[12];
            composeAffine(dc.rows, local, composed);
            std::copy_n(composed, 12, dc.rows);
        }
    }
    if (p.kit >= 4 && p.sub.part >= 220 && p.sub.part <= 223) {
        if (const BakedTrack* vane = phys.find("iris_vane_" + std::to_string(p.sub.part - 220))) {
            const BakedPose turn = vane->sample(std::clamp(f.moodIrisAngle, 0.f, 1.f));
            const float qx = turn.rotation[0], qy = turn.rotation[1], qz = turn.rotation[2], qw = turn.rotation[3];
            const float r[9] = {1.f - 2.f * (qy * qy + qz * qz), 2.f * (qx * qy - qz * qw), 2.f * (qx * qz + qy * qw),
                                2.f * (qx * qy + qz * qw), 1.f - 2.f * (qx * qx + qz * qz), 2.f * (qy * qz - qx * qw),
                                2.f * (qx * qz - qy * qw), 2.f * (qy * qz + qx * qw), 1.f - 2.f * (qx * qx + qy * qy)};
            const float* pv = turn.position.data();
            float local[12];
            for (int row = 0; row < 3; ++row) {
                local[row * 4] = r[row * 3]; local[row * 4 + 1] = r[row * 3 + 1]; local[row * 4 + 2] = r[row * 3 + 2];
                local[row * 4 + 3] = pv[row] - (r[row * 3] * pv[0] + r[row * 3 + 1] * pv[1] + r[row * 3 + 2] * pv[2]);
            }
            float composed[12];
            composeAffine(dc.rows, local, composed);
            std::copy_n(composed, 12, dc.rows);
        }
    }
    if (p.kit == 2 && (p.sub.part == kParcelCase || p.sub.part == kParcelLine)) {
        if (const BakedTrack* track = phys.find("parcel_case"); track && track->covers(time)) {
            const float motion = cityFlightMotion(f);
            const auto rest = sanctuaryParcelPose(time, motion);
            const auto rest1 = sanctuaryParcelPose(time, 1.f);
            const BakedPose bakedPose = track->sample(time);
            auto mul = [](const float a[4], const float b[4], float out[4]) {
                out[0] = a[3] * b[0] + a[0] * b[3] + a[1] * b[2] - a[2] * b[1];
                out[1] = a[3] * b[1] - a[0] * b[2] + a[1] * b[3] + a[2] * b[0];
                out[2] = a[3] * b[2] + a[0] * b[1] - a[1] * b[0] + a[2] * b[3];
                out[3] = a[3] * b[3] - a[0] * b[0] - a[1] * b[1] - a[2] * b[2];
            };
            const float yawInv[4] = {0.f, -std::sin(.5f * rest1.yaw), 0.f, std::cos(.5f * rest1.yaw)};
            const float yawNow[4] = {0.f, std::sin(.5f * rest.yaw), 0.f, std::cos(.5f * rest.yaw)};
            float swing[4]; mul(bakedPose.rotation.data(), yawInv, swing);
            if (swing[3] < 0.f) for (float& c : swing) c = -c;
            float scaled[4]; float n = 0.f;
            for (int k = 0; k < 4; ++k) { scaled[k] = (k == 3 ? 1.f : 0.f) * (1.f - motion) + swing[k] * motion; n += scaled[k] * scaled[k]; }
            n = std::sqrt(std::max(n, 1e-12f));
            for (float& c : scaled) c /= n;
            float q[4]; mul(scaled, yawNow, q);
            const float centre[3] = {rest.center[0] + motion * (bakedPose.position[0] - rest1.center[0]),
                                     rest.center[1] + motion * (bakedPose.position[1] - rest1.center[1]),
                                     rest.center[2] + motion * (bakedPose.position[2] - rest1.center[2])};
            const float qx = q[0], qy = q[1], qz = q[2], qw = q[3];
            const float r[9] = {1.f - 2.f * (qy * qy + qz * qz), 2.f * (qx * qy - qz * qw), 2.f * (qx * qz + qy * qw),
                                2.f * (qx * qy + qz * qw), 1.f - 2.f * (qx * qx + qz * qz), 2.f * (qy * qz - qx * qw),
                                2.f * (qx * qz - qy * qw), 2.f * (qy * qz + qx * qw), 1.f - 2.f * (qx * qx + qy * qy)};
            if (p.sub.part == kParcelCase) {
                for (int row = 0; row < 3; ++row) {
                    dc.rows[row * 4] = r[row * 3]; dc.rows[row * 4 + 1] = r[row * 3 + 1]; dc.rows[row * 4 + 2] = r[row * 3 + 2]; dc.rows[row * 4 + 3] = centre[row];
                }
            } else {
                const float latch[3] = {centre[0] + r[1] * .26f, centre[1] + r[4] * .26f, centre[2] + r[7] * .26f};
                const float d[3] = {latch[0] - rest.lineOrigin[0], latch[1] - rest.lineOrigin[1], latch[2] - rest.lineOrigin[2]};
                const float length = std::max(.018f, std::sqrt(d[0] * d[0] + d[1] * d[1] + d[2] * d[2]));
                const float yAxis[3] = {-d[0] / length, -d[1] / length, -d[2] / length};
                const float ref[3] = {std::abs(yAxis[2]) < .9f ? 0.f : 1.f, 0.f, std::abs(yAxis[2]) < .9f ? 1.f : 0.f};
                float xAxis[3] = {yAxis[1] * ref[2] - yAxis[2] * ref[1], yAxis[2] * ref[0] - yAxis[0] * ref[2], yAxis[0] * ref[1] - yAxis[1] * ref[0]};
                const float xl = std::sqrt(xAxis[0] * xAxis[0] + xAxis[1] * xAxis[1] + xAxis[2] * xAxis[2]);
                for (float& c : xAxis) c /= std::max(xl, 1e-6f);
                const float zAxis[3] = {xAxis[1] * yAxis[2] - xAxis[2] * yAxis[1], xAxis[2] * yAxis[0] - xAxis[0] * yAxis[2], xAxis[0] * yAxis[1] - xAxis[1] * yAxis[0]};
                for (int row = 0; row < 3; ++row) {
                    dc.rows[row * 4] = xAxis[row]; dc.rows[row * 4 + 1] = yAxis[row] * length; dc.rows[row * 4 + 2] = zAxis[row];
                    dc.rows[row * 4 + 3] = rest.lineOrigin[row];
                }
            }
        }
    }
    if (police && p.sub.part != kShanghaiPoliceCabin) {
        const bool mainRotor = p.sub.part == kShanghaiPoliceRotor;
        const auto& hub = mainRotor ? kShanghaiMainHub : kShanghaiTailHub;
        const float spin = (mainRotor ? 12.7f : -19.1f) * time * cityFlightMotion(f);
        float local[12];
        writeModelTransform(local, hub.data(), mainRotor ? spin : 0.f, mainRotor ? 0.f : spin, 0.f, 1.f);
        composeAffine(rows, local, dc.rows);
    }
    if (p.kit == 1 && p.sub.part >= 110 && p.sub.part < 126) {
        const uint32_t rotor = std::min<uint32_t>(5u, p.sub.part >= 120 ? p.sub.part - 120 : p.sub.part - 110);
        const auto& pivot = kEvtolRotorPivots[rotor];
        const float px = pivot[0], py = pivot[1], pz = pivot[2];
        const float dir = (rotor & 1u) ? -1.f : 1.f;
        const float spin = p.sub.part >= 120 ? (dir * time * 38.f + float(rotor) * 1.05f) : 0.f;
        const float cs = std::cos(spin), ss = std::sin(spin), ct = std::cos(rotorTilt), st = std::sin(rotorTilt);
        const float local[12] = {
            cs,      0.f, -ss,    px - cs * px + ss * pz,
            ss * st, ct,  cs * st, py - ss * st * px - ct * py - cs * st * pz,
            ss * ct, -st, cs * ct, pz - ss * ct * px + st * py - cs * ct * pz
        };
        for (int row = 0; row < 3; ++row) {
            for (int col = 0; col < 3; ++col)
                dc.rows[row * 4 + col] = rows[row * 4] * local[col] + rows[row * 4 + 1] * local[4 + col] + rows[row * 4 + 2] * local[8 + col];
            dc.rows[row * 4 + 3] = rows[row * 4] * local[3] + rows[row * 4 + 1] * local[7] + rows[row * 4 + 2] * local[11] + rows[row * 4 + 3];
        }
    }
    dc.first = p.sub.firstIndex;
    dc.mat = p.sub.material;
    dc.part = p.sub.part;
    return dc;
}

// All 7 acts of assets/cues/film_360s.json (48,000 Hz, 17,280,000 samples = 360.0 s, seed 266203)
const std::array<FilmActEntry, 7>& film360Acts() noexcept {
    static constexpr std::array<FilmActEntry, 7> kActs{{
        {0u, "taipei_intro",        0LL,        2160000LL,  "intro_taipei_to_enamel",     "intro_raster",             "RT",       "opening_scale_reveal",       1728000LL,  true},
        {1u, "mirror_intelligence", 2160000LL,  4800000LL,  "mirror_orchid",              "mirror_probes",            "RT",       "",                           -1LL,       true},
        {2u, "neural_velvet",       4800000LL,  7200000LL,  "neural_velvet_field",        "neural_velvet_procedural", "Tensor",   "",                           -1LL,       true},
        {3u, "madame_n",            7200000LL,  9360000LL,  "madame_n_stage",             "madame_n_scripted",        "NPU",      "midpoint_ecology_reveal",    8400000LL,  true},
        {4u, "particle_mutiny",     9360000LL,  11760000LL, "particle_mutiny_cuda",       "particle_mutiny_hlsl",     "CUDA",     "",                           -1LL,       true},
        {5u, "signal_hijack",       11760000LL, 13200000LL, "signal_hijack_nvenc",        "signal_hijack_shader",     "Codec",    "",                           -1LL,       false},
        {6u, "silicon_rebellion",   13200000LL, 17280000LL, "silicon_rebellion_combined", "silicon_rebellion_raster", "Combined", "final_everyday_care_reveal", 16416000LL, true},
    }};
    return kActs;
}

// Part/draw table mapping every .bmesh asset, sub-part group, .bphys track, and time window across all 7 acts
// (from src/render/trilogy_renderer.cpp:1059-1106, 1319-1417, 1466-1605 and docs/FILM_RENDERER_MAP.md:16-23)
const std::vector<FilmPartTableEntry>& filmPartDrawTable() noexcept {
    static const std::vector<FilmPartTableEntry> kTable{
        {"shanghai_trestle",    "river_trestle_and_patrol", "none",           "none",                     0u, 0u,   186u, 0u,   "[82.0, 90.0) s"},
        {"shenzhen_evtol",      "bay_vertiport_and_evtol",  "none",           "none",                     1u, 0u,   183u, 100u, "[245.0, 275.0) s"},
        {"taipei_101_hero",     "tower_and_xinyi_skyline",  "none",           "none",                     2u, 0u,   4u,   0u,   "[0, 82), [90, 245), [275, 295), [301, 360] s"},
        {"taipei_101_hero",     "terrace_and_streets",      "none",           "none",                     2u, 1u,   181u, 1u,   "[0, 82), [90, 245), [275, 295), [301, 338.5) s"},
        {"taipei_101_hero",     "taipei_damper",            "taipei_damper",  "taipei_damper",            2u, 178u, 178u, 178u, "[0, 82), [90, 245), [275, 295), [301, 360] s"},
        {"taipei_101_hero",     "wind_banner",              "wind_banner",    "banner_wind",              2u, 190u, 191u, 191u, "[0.0, 45.0) s"},
        {"taipei_101_hero",     "parcel_winch",             "parcel_winch",   "parcel_case",              2u, 173u, 175u, 173u, "[0, 82), [90, 245), [275, 295), [301, 335.5) s"},
        {"taipei_101_hero",     "sky_aircraft_and_drone",   "none",           "none",                     2u, 76u,  77u,  77u,  "[0, 82), [90, 245), [275, 295), [301, 335.5) s"},
        {"taipei_101_hero",     "sky_blimp",                "none",           "none",                     2u, 172u, 172u, 172u, "[45, 82), [90, 245), [275, 295), [301, 335.5) s"},
        {"taipei_basin_relief", "basin_relief",             "none",           "none",                     2u, 6u,   6u,   6u,   "[0, 82), [90, 245), [275, 295), [301, 360] s"},
        {"glass_orchid_hero",   "glass_orchid",             "none",           "none",                     3u, 0u,   16u,  10u,  "[0, 82), [90, 245), [275, 295), [301, 360] s"},
        {"enamel_cathedral",    "mirror_stelae_200_207",    "none",           "none",                     4u, 200u, 207u, 200u, "[45, 82), [90, 100), [275, 295), [301, 338.5) s"},
        {"enamel_cathedral",    "enamel_vaults_210_215",    "none",           "none",                     4u, 210u, 215u, 210u, "[30.5, 82), [90, 245), [275, 295), [301, 338.5) s"},
        {"enamel_cathedral",    "canopy_ribbons_216_219",   "canopy_cloth",   "canopy_velvet/sanctuary",  4u, 216u, 219u, 216u, "[100, 150), [275, 295), [301, 338.5) s"},
        {"microbial_sanctuary", "brass_iris_220_223",       "iris_mechanism", "iris_vane_0..3",           5u, 220u, 223u, 220u, "[150, 195), [275, 295), [301, 338.5) s"},
        {"microbial_sanctuary", "micro_flora_224_227",      "none",           "none",                     5u, 224u, 227u, 224u, "[150, 195), [275, 295), [301, 338.5) s"},
        {"dawn_alcove",         "dawn_alcove_230_238",      "none",           "none",                     6u, 230u, 238u, 230u, "[338.5, 360.0] s"},
    };
    return kTable;
}

uint32_t findFilmActIndexAtSample(int64_t samplePosition) noexcept {
    const auto& acts = film360Acts();
    if (samplePosition <= acts.front().startSample) return 0u;
    for (const auto& act : acts) {
        if (samplePosition >= act.startSample && samplePosition < act.endSample) {
            return act.actIndex;
        }
    }
    return acts.back().actIndex;
}

// from src/core/cues.cpp:104-120
SceneCue makeFilmSceneCue(uint32_t actIndex, uint64_t baseSeed, int32_t sampleRate) {
    const auto& acts = film360Acts();
    const auto& entry = acts[std::min<size_t>(actIndex, acts.size() - 1u)];
    const int32_t sr = std::max<int32_t>(1, sampleRate);
    SceneCue cue{};
    cue.sceneId = entry.sceneId;
    cue.startSample = entry.startSample;
    cue.endSample = entry.endSample;
    cue.startSeconds = static_cast<double>(entry.startSample) / static_cast<double>(sr);
    cue.endSeconds = static_cast<double>(entry.endSample) / static_cast<double>(sr);
    cue.deterministicSeed = mixDeterministicSeed(baseSeed, cue.sceneId, entry.actIndex);
    cue.visualPreset = entry.visual;
    cue.fallbackVisual = entry.fallbackVisual;
    cue.preferredEngine = entry.preferredEngine;
    cue.revealId = entry.revealId;
    cue.revealSample = entry.revealSample;
    cue.allowDirectorModulation = entry.allowDirectorModulation;
    return cue;
}

// from tests/integration/film_capture_gate.hpp:130-147
FrameContext makeFilmFrameContext(
    double filmSeconds,
    const FilmRasterOptions& options,
    ScriptedDirector* persistentDirector) {
    const int32_t sr = std::max<int32_t>(1, options.sampleRate);
    const double clampedSec = std::clamp(static_cast<double>(filmSeconds), 0.0,
                                         static_cast<double>(options.durationSamples) / static_cast<double>(sr));
    const int64_t sample = static_cast<int64_t>(std::llround(clampedSec * static_cast<double>(sr)));
    const uint32_t actIdx = findFilmActIndexAtSample(sample);
    const SceneCue cue = makeFilmSceneCue(actIdx, options.seed, sr);

    FrameContext ctx{};
    ctx.samplePosition = sample;
    ctx.sampleRate = sr;
    ctx.filmTimeSeconds = static_cast<double>(sample) / static_cast<double>(sr);
    ctx.dtSeconds = 1.0 / 60.0;
    ctx.actIndex = actIdx;
    ctx.actProgress = static_cast<float>(
        static_cast<double>(sample - cue.startSample) /
        static_cast<double>(std::max<int64_t>(1, cue.endSample - cue.startSample)));
    ctx.randomSeed = cue.deterministicSeed;
    ctx.edition = options.edition;
    ctx.qualityPreset = options.grainOn ? options.qualityPreset : QualityPresetId::Lite;
    ctx.effectsDetail = options.effectsDetail;
    ctx.reducedFlash = options.reducedFlash;
    ctx.motionScale = options.motionScale;
    ctx.audioReactive = options.audioReactive;
    ctx.showOverlay = false;
    ctx.hudMode = 3u;
    ctx.showCaptions = false;
    ctx.dlssMode = DlssMode::Off;
    ctx.rayReconstruction = false;
    ctx.pathTracing = PathTracingLevel::Off;
    ctx.audioEnvelope = computeAnalyticalAudioBands(sample, sr, options.durationSamples, options.edition).rms;

    ScriptedDirector localDirector;
    ScriptedDirector& director = persistentDirector ? *persistentDirector : localDirector;
    if (!persistentDirector) {
        director.reset(options.seed);
    }
#ifdef BOO_FILM_DIRECTOR
    if (persistentDirector) {
        if (options.directorAudio >= 0.0f) ctx.audioEnvelope = options.directorAudio;
        ctx.dtSeconds = options.directorDelta;
    }
    if (options.directorControls && cue.allowDirectorModulation) {
        const auto* values = options.directorControls;
        ctx.moodBloomStrength = values[0];
        ctx.moodIrisAngle = values[1];
        ctx.moodIntensity = values[2];
        ctx.moodPaletteAccent = values[3];
        ctx.moodCutAccent = values[4];
        return ctx;
    }
#endif
    const DirectorMoodState mood = director.evaluate(ctx, &cue);
    ctx.moodIrisAngle = mood.irisAngle;
    ctx.moodIntensity = mood.lightTension;
    ctx.moodPaletteAccent = mood.spectralShift;
    ctx.moodBloomStrength = mood.bloomStrength;
    ctx.moodCutAccent = mood.cutAccent;
    return ctx;
}

// from src/render/m1_taipei_slice.cpp:3832-3885
M1CameraState evaluateFilmCamera(ShowVisualMode visualMode, const FrameContext& ctx) noexcept {
    const int64_t riverSample = shanghaiRiverSample(visualMode, ctx);
    M1CameraState outCam = riverSample >= 0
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
    return outCam;
}

// from src/render/m1_taipei_slice.cpp:139-164
GpuRotorWashConstants rotorWashConstants(ShowVisualMode mode, const FrameContext& ctx, float seconds) noexcept {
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

// from src/render/trilogy_renderer.cpp:3038-3041
std::array<float, 4> evaluateTaipeiDistrictKit(const FrameContext& f, ShowVisualMode visualMode) noexcept {
    const int32_t sr = std::max<int32_t>(1, f.sampleRate);
    const float filmTime = float(double(f.samplePosition) / sr);
    const int64_t riverSample = shanghaiRiverSample(visualMode, f);
    const float sceneTime = riverSample >= 0 ? float(double(riverSample) / sr) : filmTime;
    Part kitPart{};
    kitPart.kit = 2u;
    const DrawConstants taipei = transform(kitPart, f, sceneTime, false, visualMode);
    return {taipei.rows[3], taipei.rows[7], taipei.rows[11], .08f / taipei.rows[0]};
}

// from src/render/trilogy_renderer.cpp:4454-4461
SceneConstants buildOrbitalSceneConstants(
    const FrameContext& frame,
    uint32_t width,
    uint32_t height) noexcept {
    SceneConstants scene{};
    scene.width = width;
    scene.height = height;
    scene.aspect = float(width) / float(std::max(1u, height));
    scene.forward[2] = scene.up[1] = scene.right[0] = scene.fov = 1.f;
    scene.time = float(double(frame.samplePosition) / std::max<int32_t>(1, frame.sampleRate));
    scene.showFlags = 128u;
    if (frame.qualityPreset == QualityPresetId::Lite) scene.interFlags |= 1u << 20u;
    if (frame.reducedFlash || frame.motionScale < .99f) scene.interFlags |= 1u << 14u;
    return scene;
}

// from src/render/trilogy_renderer.cpp:2728-2738, 3009-3010, 3270-3298, 3838-4081
SceneConstants buildSceneConstants(
    const FrameContext& f,
    const M1CameraState& camera,
    const FilmRasterOptions& options) noexcept {
    const ShowVisualMode visualMode = options.visualMode;
    const uint32_t width = std::max(1u, options.width);
    const uint32_t height = std::max(1u, options.height);
    const InteractiveView& iv = f.interactive;
    const bool orbital = isOrbitalCutaway(visualMode, f);

    // Matches src/render/m1_taipei_slice.cpp:4204-4206 -> trilogyMesh->recordOrbital(...)
    if (orbital && iv.aovMode == 0u && !iv.accumulate) {
        return buildOrbitalSceneConstants(f, width, height);
    }

    const bool useRt = options.useRt;
    const bool canonical = options.canonical;
    const bool isM2 = (visualMode == ShowVisualMode::M2Trilogy180s);
    const int32_t sr = std::max<int32_t>(1, f.sampleRate);
    const float filmTime = float(double(f.samplePosition) / sr);
    const int64_t riverSample = shanghaiRiverSample(visualMode, f);
    const float sceneTime = riverSample >= 0 ? float(double(riverSample) / sr) : filmTime;
    const uint32_t act = riverSample >= 0 ? 0u : isM2
        ? static_cast<uint32_t>(std::clamp<int64_t>(f.samplePosition / 2880000, 0, 2))
        : ((visualMode == ShowVisualMode::FullFilm360s && filmTime >= 245.f && filmTime < 275.f) ? 1u : 2u);
    const bool traceIndirect = useRt && !orbital && iv.aovMode == 0u && f.pathTracing != PathTracingLevel::Off;

    // Courier underside lamp (from src/render/trilogy_renderer.cpp:2984, 3003-3011)
    std::array<float, 4> courierLamp{};
    if (!orbital) {
        Part dronePart{};
        dronePart.kit = 2u;
        dronePart.sub.part = kSkyDrone;
        const bool droneActive = (isM2 || riverSample >= 0)
            ? (dronePart.kit == act || (act == 2u && dronePart.kit >= 2u))
            : isPartActiveInShow(dronePart, filmTime, visualMode);
        if (droneActive) {
            float yaw = 0.0f;
            const auto pos = sanctuaryCourierPosition(sceneTime, cityFlightMotion(f), &yaw);
            courierLamp = {pos[0], pos[1], pos[2], 1.f};
        }
    }

    // Media facade active predicate (from src/render/trilogy_renderer.cpp:3270-3298)
    const uint32_t mfAov = std::min<uint32_t>(iv.aovMode, 7u);
    const bool filmCameraLive = !iv.exploreActive && iv.blendWeight == 0.0f;
    const MediaFacadeState mfState = evaluateMediaFacadeState(
        visualMode, act, filmTime, orbital, filmCameraLive,
        options.isBenchmark, iv.lampsOff, mfAov,
        f.qualityPreset, options.graphicsSwitches);
    const bool mediaFacadesActiveThisPass =
        mfState.active && act < 3u && options.cityHasMediaFacades[act];

    // Core SceneConstants fill (from src/render/trilogy_renderer.cpp:3838-3936, 4033-4081)
    SceneConstants c{};
    std::copy_n(camera.eye, 3, c.eye);
    c.fov = camera.fovYRadians;
    c.aspect = float(width) / float(height);
    for (int i = 0; i < 3; ++i) c.forward[i] = camera.target[i] - camera.eye[i];
    normalize(c.forward);
    cross(camera.up, c.forward, c.right);
    normalize(c.right);
    cross(c.forward, c.right, c.up);
    c.time = filmTime;
    c.reveal = camera.revealOpen01;
    c.width = width;
    c.height = height;
    c.act = act;
    c.canonical = canonical ? 1u : 0u;
    if (isM2 || riverSample >= 0) {
        c.time = sceneTime;
        c.day = act == 1 ? 1 - std::clamp((c.time - 72) / 32, 0.0f, 1.0f) : 0;
        c.showFlags = 0u;
        c.moodAccent = 0.0f;
    } else {
        auto sm = [](float v) { v = std::clamp(v, 0.f, 1.f); return v * v * v * (v * (v * 6.f - 15.f) + 10.f); };
        c.day = (visualMode == ShowVisualMode::FullFilm360s && c.time >= 335.5f)
            ? (0.84f * sm((c.time - 335.5f) / 12.5f)) : 0.0f;
        // "Last Light": the opening is at dusk, and the city's lights come on as the sun sets.
        if (visualMode == ShowVisualMode::FullFilm360s && c.time < float(kLastLightEnd))
            c.day = lastLightDaylight(c.time);
        const bool isHijack = (visualMode == ShowVisualMode::FullFilm360s && c.time >= 245.f && c.time < 275.f);
        c.showFlags = 1u | ((f.edition == Edition::Midnight) ? 2u : 0u) | (std::min<uint32_t>(camera.shotIndex, 7u) << 2u);
        if (orbital) c.showFlags |= 128u;
        const bool atCrown = isCrownOrbitWindow(visualMode, filmTime);
        if (visualMode == ShowVisualMode::FullFilm360s && (filmTime < 45.f || isHijack || atCrown))
            c.showFlags |= 64u;
        if (visualMode == ShowVisualMode::SoloNPU ||
            (visualMode == ShowVisualMode::FullFilm360s && filmTime >= 150.f && filmTime < 195.f))
            c.showFlags |= visualMode == ShowVisualMode::FullFilm360s && f.playbackMode == PlaybackMode::FullFilm ? 32u | 256u : 32u;
        // The night heron is in flight: without rays, m2_mesh.hlsl draws its reflection in the mirrors.
        if (visualMode == ShowVisualMode::FullFilm360s && act == 2 && f.motionScale >= 1.f &&
            filmTime >= kMirrorWitnessStart && filmTime <= kMirrorWitnessEnd)
            c.showFlags |= 512u;
        if (keepsakeLightOn(visualMode == ShowVisualMode::FullFilm360s, orbital, filmTime,
                            options.graphicsSwitches.noKeepsakeLight, options.isBenchmark))
            c.showFlags |= 1024u;
        c.moodAccent = isHijack ? 0.5f : std::clamp(f.moodPaletteAccent, 0.0f, 1.0f);
        c.moodBloom = isHijack ? 0.35f : std::clamp(f.moodBloomStrength, 0.f, 1.f);
        c.moodLight = isHijack ? 0.35f : std::clamp(f.moodIntensity, 0.f, 1.f);
        c.moodCut = isHijack ? 0.f : std::clamp(f.moodCutAccent, 0.f, 1.f);
    }
    c.pulse = camera.emissivePulse;
    c.courierLamp = courierLamp;
    c.interFlags |= effectiveEffectsDetail(f) << 12u;
    if (f.qualityPreset == QualityPresetId::Lite) c.interFlags |= 1u << 20u;
    if (options.integratedTensorSubstitute) c.interFlags |= 1u << 21u;
    if (iv.renderTileEnabled) c.interFlags |= 1u << 22u;
    const bool isPtBenchmark = options.isPtBenchmark;
    if (f.qualityPreset != QualityPresetId::Lite && !iv.lampsOff && !orbital &&
        std::min<uint32_t>(iv.aovMode, 7u) == 0u && !options.graphicsSwitches.noPracticalLights && !isPtBenchmark &&
        (act <= 2u && options.cityLightSetCounts[act == 2u ? 0u : (act == 0u ? 1u : 2u)] > 0u)) {
        c.interFlags |= 1u << 23u;
    }
    if (f.qualityPreset != QualityPresetId::Lite && !orbital &&
        std::min<uint32_t>(iv.aovMode, 7u) == 0u && !options.graphicsSwitches.noWetnessV2 && !isPtBenchmark) {
        c.interFlags |= 1u << 24u;
    }
    if (canonical && options.isBenchmark) c.interFlags |= 1u << 19u;
    if (traceIndirect) c.interFlags |= static_cast<uint32_t>(f.pathTracing) << 15u;
    if (f.reducedFlash || f.motionScale < 0.99f) c.interFlags |= 1u << 14u;
    uint32_t packedAudio = (f.interactive.aovMode == 0u && !f.interactive.accumulate)
        ? packAudioReactive(f.audioReactive) : 0u;
    if (f.reducedFlash) packedAudio &= 0x00ffffffu;
    std::memcpy(&c.pad, &packedAudio, sizeof(packedAudio));

    const uint32_t curAov = std::min<uint32_t>(iv.aovMode, 7u);
    if (act == 1u && !orbital && !iv.lampsOff && curAov == 0u &&
        !options.graphicsSwitches.noSkylineStage && !options.isBenchmark) {
        c.interFlags |= 1u << 26u;
    }
    if (f.qualityPreset != QualityPresetId::Lite && !orbital && curAov == 0u &&
        !options.graphicsSwitches.noAnisoMetals && !options.isBenchmark) {
        c.interFlags |= 1u << 27u;
    }
    if (options.msGgxLutReady && f.qualityPreset != QualityPresetId::Lite && !orbital && curAov == 0u &&
        !options.graphicsSwitches.noMsGgx && !options.isBenchmark) {
        c.interFlags |= 1u << 28u;
    }
    if (options.localProbesReady && (act == 0u || act == 1u) && f.qualityPreset != QualityPresetId::Lite && !orbital &&
        !iv.lampsOff && curAov == 0u && !options.graphicsSwitches.noLocalProbes && !options.isBenchmark) {
        c.interFlags |= 1u << 29u;
    }
    if (f.qualityPreset != QualityPresetId::Lite && !orbital && curAov == 0u && !options.isBenchmark) {
        if (!options.graphicsSwitches.noPoolLight) c.interFlags |= 1u << 6u;
        if (!options.graphicsSwitches.noGroundLife) c.interFlags |= 1u << 11u;
    }
    if (mediaFacadesActiveThisPass) {
        c.interFlags |= 1u << 31u;
    }

    const bool writeMotion = canonical && (options.dlssJitterPixels != nullptr);
    const bool rr = options.rayReconstruction && useRt && writeMotion && !orbital && !iv.aovMode;
    const bool temporalAllowed = canonical && !options.compareDirectorLighting && !rr;
    const bool accumulate = temporalAllowed && (curAov == 0u) && iv.accumulate;
    const bool fogWindow = (visualMode == ShowVisualMode::FullFilm360s) && !orbital && !isM2 &&
        (filmTime < 45.0f || riverSample >= 0 ||
         (filmTime >= 245.0f && filmTime < 275.0f) ||
         isCrownOrbitWindow(visualMode, filmTime));
    const bool fogPresetEligible =
        (f.qualityPreset == QualityPresetId::Balanced ||
         f.qualityPreset == QualityPresetId::Showcase ||
         f.qualityPreset == QualityPresetId::Experimental4K);
    const bool froxelFogActive = useRt && options.allowFroxelFog && fogWindow && fogPresetEligible &&
        !isPtBenchmark && !options.graphicsSwitches.noFroxelFog &&
        !iv.renderTileEnabled && !accumulate && curAov == 0u;
    if (froxelFogActive) {
        c.interFlags |= 1u << 25u;
    }

    const bool splitDenoise = (canonical || options.compareDirectorLighting) && useRt && (curAov == 0u) && !rr && !iv.renderTileEnabled;
    if (rr) {
        c.interFlags |= 1u << 18u;
    }
    if (iv.sunOverride) {
        std::copy_n(iv.sunDir, 3, c.sunDir);
        c.sunScale = iv.sunScale;
        c.interFlags |= 1u;
    }
    if (iv.lampsOff) c.interFlags |= 4u;
    if (iv.exploreActive) c.interFlags |= 8u;
    if (splitDenoise) c.interFlags |= 16u;
    c.interFlags |= (curAov << 8u);

    if (accumulate) {
        setHeldSample(c, iv.accumFrame);
    }

    if (options.dlssJitterPixels && (writeMotion || (options.temporalSuperResolution && options.compareDirectorLighting))) {
        c.jitter[0] = 2.f * options.dlssJitterPixels[0] / float(width);
        c.jitter[1] = -2.f * options.dlssJitterPixels[1] / float(height);
        if (options.temporalSuperResolution || rr) c.interFlags |= 1u << 17u;
        if (!accumulate) {
            const uint64_t sample = static_cast<uint64_t>(std::max<int64_t>(f.samplePosition, 0));
            const uint32_t rate = static_cast<uint32_t>(sr);
            c.accumFrame = static_cast<uint32_t>((sample / rate) * 60u + ((sample % rate) * 60u) / rate);
        }
    }
    return c;
}

SceneConstants evaluateFilmSceneConstantsAt(
    double filmSeconds,
    const FilmRasterOptions& options,
    M1CameraState* outCamera,
    FrameContext* outContext) noexcept {
    FrameContext ctx = makeFilmFrameContext(filmSeconds, options);
    M1CameraState cam = evaluateFilmCamera(options.visualMode, ctx);
    SceneConstants sc = buildSceneConstants(ctx, cam, options);
    if (outCamera) *outCamera = cam;
    if (outContext) *outContext = ctx;
    return sc;
}

std::vector<FilmPartTableEntry> evaluateActivePartsAt(
    double filmSeconds,
    const FilmRasterOptions& options) {
    const FrameContext ctx = makeFilmFrameContext(filmSeconds, options);
    std::vector<FilmPartTableEntry> active;
    if (isOrbitalCutaway(options.visualMode, ctx)) {
        return active;
    }
    const auto& table = filmPartDrawTable();
    active.reserve(table.size());
    for (const auto& entry : table) {
        Part probe{};
        probe.kit = entry.kit;
        probe.sub.part = entry.representativePart;
        if (isPartActiveAtFrame(probe, ctx, options.visualMode)) {
            active.push_back(entry);
        }
    }
    return active;
}

// from src/render/m1_taipei_slice.cpp:54-63
uint32_t bloomLevelsFor(QualityPresetId preset) noexcept {
    switch (preset) {
        case QualityPresetId::Lite:           return 1u;
        case QualityPresetId::Safe:           return 3u;
        case QualityPresetId::Balanced:       return 4u;
        case QualityPresetId::Showcase:       return 6u;
        case QualityPresetId::Experimental4K: return 6u;
    }
    return 4u;
}

// from src/render/m1_taipei_slice.cpp:170-197
namespace {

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

} // namespace

// from src/render/m1_taipei_slice.cpp:199-209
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

// from src/render/m1_taipei_slice.cpp:254-278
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
            const float night = std::clamp((exactTimeSec - 72.0f) / 32.0f, 0.0f, 1.0f);
            grade = blendActGrades(kGradeNeutral, kGradeSignal, night);
        } else grade = kGradeSanctuary;
    }
    const float exploreWeight = ctx.interactive.sunOverride ? 1.0f : std::clamp(ctx.interactive.exploreGradeWeight, 0.0f, 1.0f);
    grade = blendActGrades(grade, kGradeNeutral, exploreWeight);
    return grade;
}

// from src/render/m1_taipei_slice.cpp:1300-1303
bool isCueSignalHijackAt(ShowVisualMode visualMode, double filmTimeSeconds) noexcept {
    return visualMode == ShowVisualMode::FullFilm360s &&
           filmTimeSeconds >= 245.0 && filmTimeSeconds < 275.0;
}

// from src/render/m1_taipei_slice.cpp:2131-2139, 2276-2277, 3919-4020, 4553-4564
FilmPostChainConstants buildFilmPostChainConstants(
    const FrameContext& ctx,
    const M1CameraState& cam,
    uint32_t canvasW,
    uint32_t canvasH,
    const FilmRasterOptions& options) noexcept {
    FilmPostChainConstants out{};
    canvasW = std::max(1u, canvasW);
    canvasH = std::max(1u, canvasH);

    // from src/render/m1_taipei_slice.cpp:4174, 4553-4564
    const bool orbital = isOrbitalCutaway(options.visualMode, ctx);
    M1CameraState compositeCam = cam;
    if (!options.useRt && compositeCam.rasterFocusDistance > 0.0f) {
        compositeCam.focusDistance = compositeCam.rasterFocusDistance;
    }
    const float postFilmSec = static_cast<float>(double(ctx.samplePosition) / std::max(ctx.sampleRate, 1));
    const bool exteriorAct0Or1 = !orbital && (
        (options.visualMode == ShowVisualMode::FullFilm360s &&
         (shanghaiRiverSample(options.visualMode, ctx) >= 0 || (postFilmSec >= 245.0f && postFilmSec < 275.0f))) ||
        (options.visualMode == ShowVisualMode::M2Trilogy180s &&
         std::clamp<int64_t>(ctx.samplePosition / 2880000LL, 0LL, 2LL) < 2LL));
    const bool allowCaDefocusFade = exteriorAct0Or1 && !options.isBenchmark &&
        !options.graphicsSwitches.noCaDefocusFix;

    // from src/render/m1_taipei_slice.cpp:2131-2139, 2276-2277
    const uint32_t bloomCount = std::clamp(bloomLevelsFor(ctx.qualityPreset), 1u, kNumBloomMips);
    out.bloomCount = bloomCount;
    for (uint32_t m = 0; m < kNumBloomMips; ++m) {
        out.bloomWidths[m]  = std::max<uint32_t>(1u, canvasW >> (m + 1u));
        out.bloomHeights[m] = std::max<uint32_t>(1u, canvasH >> (m + 1u));
    }
    out.haloAMip = std::min<uint32_t>(2u, bloomCount - 1u);
    out.haloBMip = std::min<uint32_t>(3u, bloomCount - 1u);

    // from src/render/m1_taipei_slice.cpp:3933-3974
    const float prefilterGain = bloomPrefilterGainM(bloomCount);
    for (uint32_t m = 0; m < bloomCount; ++m) {
        const uint32_t srcW = (m == 0u) ? canvasW : out.bloomWidths[m - 1u];
        const uint32_t srcH = (m == 0u) ? canvasH : out.bloomHeights[m - 1u];
        out.bloomDown[m] = makeM1BloomDownConstants(srcW, srcH, m, prefilterGain);
    }
    for (int m = static_cast<int>(bloomCount) - 2; m >= 0; --m) {
        const uint32_t srcIdx = static_cast<uint32_t>(m) + 1u;
        out.bloomUp[srcIdx] = makeM1BloomUpConstants(out.bloomWidths[srcIdx], out.bloomHeights[srcIdx], srcIdx);
    }

    // from src/render/m1_taipei_slice.cpp:3990-4020, 5396
    const ActGrade grade = evalFrameGrade(options.visualMode, ctx);
    const uint64_t sampleBucket = static_cast<uint64_t>(std::max<int64_t>(0, ctx.samplePosition) / 800LL);
    const uint32_t curAov = std::min<uint32_t>(ctx.interactive.aovMode, 7u);
    const auto ditherSeed = static_cast<uint32_t>((sampleBucket ^ ctx.randomSeed) & 0xFFFFFFFFULL);
    auto pc = makeM1CompositeConstants(canvasW, canvasH, curAov, bloomCount, ditherSeed, compositeCam.revealOpen01, grade);
    const bool trilogy = (options.visualMode != ShowVisualMode::M1Slice60s &&
                          options.visualMode != ShowVisualMode::LegacyM0);
    // Bits 0..7 = AOV mode; bit8 = autofocus bokeh DoF (M2 linear scene distance), bit9 = lens ghosts + halo.
    pc.isFirstDownsample |= (ctx.qualityPreset == QualityPresetId::Lite ? 0x400u :
        (((trilogy && curAov == 0u && ctx.qualityPreset != QualityPresetId::Safe) ? 0x100u : 0u) |
         ((ctx.reducedFlash || curAov != 0u) ? 0u : 0x200u)));
    if (ctx.interactive.renderTileEnabled) {
        pc.isFirstDownsample = ((bloomCount & 0xFu) << 12u) | 0xC00u;
    }
    // Bit 17: fade sharp-sampled lateral CA on defocused pixels (strictly Act 0/1 exterior allowlist).
    if (allowCaDefocusFade && !ctx.interactive.renderTileEnabled && (pc.isFirstDownsample & 0x100u) != 0u) {
        pc.isFirstDownsample |= 0x20000u;
    }
    pc.focusDistance = compositeCam.focusDistance;
    pc.focusWeight = compositeCam.focusWeight;
    pc.anamorphicWeight = compositeCam.anamorphicWeight;
    if (curAov == 0u &&
        (options.visualMode == ShowVisualMode::SoloNPU ||
         (options.visualMode == ShowVisualMode::FullFilm360s &&
          ctx.filmTimeSeconds >= 150.0 && ctx.filmTimeSeconds < 195.0))) {
        pc.bloomIntensity *= 0.85f + 0.30f * std::clamp(ctx.moodBloomStrength, 0.f, 1.f);
    }

    const bool allowAudioDrive = (curAov == 0u) && !ctx.interactive.accumulate;
    const float audioKick = (allowAudioDrive && !ctx.reducedFlash)
        ? std::clamp(ctx.audioReactive.beat, 0.0f, 1.0f) : 0.0f;
    pc.bloomThreshold = audioKick; // Composite reads this slot as gAudioKick (m1_taipei_slice.cpp:4018)
    pc.bloomIntensity *= 1.0f + 0.12f * audioKick +
        0.06f * (allowAudioDrive ? std::clamp(ctx.audioReactive.low, 0.0f, 1.0f) : 0.0f);
    out.composite = pc;
    return out;
}

// from src/render/m1_taipei_slice.cpp:393-404, 3886-3917, 4401-4403, 4461-4480
// and src/render/live_accelerators.cpp:2301-2308
FilmLiveParticlesFrame buildFilmLiveParticlesFrame(
    const FrameContext& ctx,
    const M1CameraState& cam,
    uint32_t canvasW,
    uint32_t canvasH,
    const FilmRasterOptions& options) noexcept {
    canvasW = std::max(1u, canvasW);
    canvasH = std::max(1u, canvasH);
    const ShowVisualMode visualMode = options.visualMode;
    const double sr = static_cast<double>(std::max<int32_t>(1, ctx.sampleRate));
    const float exactTimeSec = static_cast<float>(static_cast<double>(ctx.samplePosition) / sr);

    uint32_t flags = (ctx.edition == Edition::Midnight) ? 1u : 0u;
    if (visualMode == ShowVisualMode::M2Trilogy180s) {
        flags |= 2u | (std::min(2u, static_cast<uint32_t>(ctx.samplePosition / 2880000)) << 2u);
    } else if (visualMode == ShowVisualMode::SoloCUDA ||
               (visualMode == ShowVisualMode::FullFilm360s && exactTimeSec >= 195.0f && exactTimeSec < 245.0f)) {
        flags |= 16u;
    } else if (visualMode != ShowVisualMode::M1Slice60s && visualMode != ShowVisualMode::LegacyM0) {
        flags |= 32u;
    }

    // Left-handed camera basis matching m1_taipei_slice.cpp:393-404 (buildCameraBasis)
    auto norm3 = [](float v[3]) noexcept {
        const float len = std::sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
        if (len > 1e-6f) {
            v[0] /= len;
            v[1] /= len;
            v[2] /= len;
        }
    };
    auto cr3 = [](const float a[3], const float b[3], float out[3]) noexcept {
        out[0] = a[1] * b[2] - a[2] * b[1];
        out[1] = a[2] * b[0] - a[0] * b[2];
        out[2] = a[0] * b[1] - a[1] * b[0];
    };

    FilmLiveParticlesFrame out{};
    std::memcpy(out.scene.camEye, cam.eye, sizeof(out.scene.camEye));
    out.scene.fovY = cam.fovYRadians;
    out.scene.aspect = 16.0f / 9.0f;
    out.scene.camForward[0] = cam.target[0] - cam.eye[0];
    out.scene.camForward[1] = cam.target[1] - cam.eye[1];
    out.scene.camForward[2] = cam.target[2] - cam.eye[2];
    norm3(out.scene.camForward);
    cr3(cam.up, out.scene.camForward, out.scene.camRight);
    norm3(out.scene.camRight);
    cr3(out.scene.camForward, out.scene.camRight, out.scene.camUp);
    norm3(out.scene.camUp);
    out.scene.filmTime = exactTimeSec;
    out.scene.revealOpen01 = cam.revealOpen01;
    out.scene.canvasWidth = canvasW;
    out.scene.canvasHeight = canvasH;
    // Bit 10 (1024u) marks particleBufferIsSubstitute (m1_taipei_slice.cpp:4443, 4461)
    out.scene.sceneFlags = flags | (effectiveEffectsDetail(ctx) << 8u) | 1024u;
    out.scene.emissivePulse = cam.emissivePulse;
    out.scene.moodIntensity = ctx.moodIntensity;
    out.scene.shotIndex = (cam.shotIndex & 0xFFu);
    out.scene.deterministicSeed = static_cast<uint32_t>(ctx.randomSeed & 0xFFFFFFFFULL);

    // Substitute particle count (m1_taipei_slice.cpp:4401-4402; kSubParticleCount = 8192u)
    const uint32_t subParticleCount = (ctx.qualityPreset == QualityPresetId::Lite) ? 2048u : 8192u;
    out.dispatchCount = subParticleCount;
    out.rotorWash = rotorWashConstants(visualMode, ctx, out.scene.filmTime);

    const bool orbital = isOrbitalCutaway(visualMode, ctx);
    const int64_t riverSample = shanghaiRiverSample(visualMode, ctx);
    out.drawActive = !ctx.interactive.renderTileEnabled &&
                     (ctx.interactive.aovMode == 0u) &&
                     !orbital &&
                     (riverSample < 0);
    const bool rotorWashDraw = out.rotorWash.axisAndMotion[3] > 0.0f;
    out.drawInstances = out.drawActive
        ? (rotorWashDraw ? (2u * 6u * 3u * 40u) : subParticleCount)
        : 0u;
    // The simulation must still run for the rotor-wash draw: the rotor-wash vertex path reads
    // gInParticles[61u * strip + 13u].velAndKind.xyz (m1_taipei_slice.hlsl). Skip it only when no draw
    // will read the particle buffer.
    if (!out.drawActive) out.dispatchCount = 0u;

    // Exact SIREN64 caustic inputs from src/render/live_accelerators.cpp:2301-2308
    const float exactSirenTime = static_cast<float>(
        std::fmod(std::max(0.0, static_cast<double>(ctx.samplePosition) / sr), 360.0));
    const float revealArg = std::clamp(cam.revealOpen01, 0.0f, 1.0f);
    const float editionShiftArg = ((ctx.edition == Edition::Midnight) ? 1.5707963f : 0.0f) +
                                  static_cast<float>(out.scene.deterministicSeed & 0xFFu) * 0.0125f;
    out.sirenParams = {exactSirenTime, revealArg, editionShiftArg, 0.0f};
    return out;
}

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
    const FilmRasterOptions& options) noexcept {
    targetWidth  = std::max(1u, targetWidth);
    targetHeight = std::max(1u, targetHeight);
    canvasW      = std::max(1u, canvasW);
    canvasH      = std::max(1u, canvasH);

    const LetterboxViewport lb = computeLetterboxViewport16x9(targetWidth, targetHeight);
    const bool cueCodec = isCueSignalHijackAt(options.visualMode, ctx.filmTimeSeconds);
    const uint32_t effHudMode = showOverlay ? 0u : 3u;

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
    const double durationSec = static_cast<double>(options.durationSamples) /
                               static_cast<double>(std::max<int32_t>(1, options.sampleRate));
    pc.duration = static_cast<float>(std::max(1.0, durationSec));
    pc.actProgress = ctx.actProgress;

    // from src/render/m1_taipei_slice.cpp:4770-4795
    uint32_t flags = 0u;
    if (showOverlay)                      flags |= (1u << 0u);
    if (ctx.edition == Edition::Midnight) flags |= (1u << 5u);
    flags |= ((effHudMode & 3u) << 8u);
    // bit 12: explicit full-screen codec view -> sampleCodecView -> sampleShaderCodecSubstitute (m1_taipei_slice.hlsl:2224, 3080, 3152)
    if (codecHijackActive)                flags |= (1u << 12u);
    // bit 18: cue codec broadcast monitor inset during Act 6 [245, 275) s when overlay is shown (m1_taipei_slice.cpp:4787-4788, m1_taipei_slice.hlsl:3162-3175, 3237-3256)
    if (cueCodec && !codecHijackActive && showOverlay && effHudMode < 2u) {
        flags |= (1u << 18u);
    }
    if (ctx.qualityPreset == QualityPresetId::Lite) flags |= (1u << 22u);
    pc.hudFlags = flags;
    pc.swapchainBits = (targetBits >= 10u) ? 10u : 8u;

    // from src/render/m1_taipei_slice.cpp:4925-4932
    pc.interactiveState[0] = std::clamp(ctx.interactive.abSplitRatio, 0.05f, 0.95f);
    pc.interactiveState[1] = std::clamp(ctx.interactive.sunElevation01, 0.0f, 1.0f);
    pc.interactiveState[2] = std::clamp(ctx.interactive.sunAzimuth01, 0.0f, 1.0f);
    pc.interactiveState[3] = 1.0f;
    return pc;
}

} // namespace boo::film

// ============================================================================
// Extern "C" Bridge Implementation
// ============================================================================

size_t boo_film_scene_constants_size(void) {
    return sizeof(boo::film::SceneConstants);
}

void boo_film_set_held_sample(BooFilmSceneConstants* scene, uint32_t prior) {
    if (scene && scene->width && scene->height) boo::film::setHeldSample(*scene, prior);
}

bool boo_film_cbuffer_asserts_compiled(void) {
    return sizeof(boo::film::SceneConstants) == 160u &&
           boo::film::kSceneDwords == 40u &&
           sizeof(boo::film::DrawRootConstants) == 20u &&
           sizeof(boo::film::InstanceData) == 112u &&
           sizeof(boo::BmeshVertex) == 64u &&
           sizeof(boo::CityPracticalLight) == 48u &&
           sizeof(boo::film::CityLightSetHeader) == 16u &&
           boo::kCityLightCellBufferUints == 3084u &&
           sizeof(boo::film::GpuM1SceneConstants) == 112u &&
           sizeof(BooFilmM1SceneConstants) == 112u &&
           sizeof(boo::film::GpuRotorWashConstants) == 112u &&
           sizeof(BooFilmRotorWashConstants) == 112u &&
           sizeof(boo::film::GpuLiveParticle) == 32u &&
           sizeof(boo::film::GpuM1TensorSubConstants) == 16u &&
           sizeof(boo::GpuM1PostConstants) == 112u &&
           sizeof(boo::film::GpuM1PresentConstants) == 512u;
}

BooFilmLetterboxViewport boo_film_letterbox_16x9(
    uint32_t swapchain_width,
    uint32_t swapchain_height) {
    const boo::LetterboxViewport lb = boo::computeLetterboxViewport16x9(swapchain_width, swapchain_height);
    return BooFilmLetterboxViewport{lb.x, lb.y, lb.width, lb.height};
}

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
    BooFilmPresentConstants* out_present) {
    if (!out_present) return;
    boo::film::FilmRasterOptions opts{};
    opts.width = std::max(1u, canvas_width);
    opts.height = std::max(1u, canvas_height);
    opts.edition = (edition == 1u) ? boo::Edition::Midnight : boo::Edition::Family;
    if (seed != 0ULL) opts.seed = seed;
    const boo::FrameContext ctx = boo::film::makeFilmFrameContext(film_seconds, opts);
    const boo::film::GpuM1PresentConstants pc = boo::film::buildFilmPresentConstants(
        ctx, target_width, target_height, canvas_width, canvas_height, target_bits,
        show_overlay, codec_hijack_active, opts);
    std::memcpy(out_present, &pc, sizeof(BooFilmPresentConstants));
}

void boo_film_evaluate_scene_constants(
    double film_seconds,
    uint32_t width,
    uint32_t height,
    uint32_t edition,
    uint64_t seed,
    BooFilmSceneConstants* out_constants,
    bool* out_is_orbital) {
    if (!out_constants) return;
    boo::film::FilmRasterOptions opts{};
    if (width > 0u) opts.width = width;
    if (height > 0u) opts.height = height;
    opts.edition = (edition == 1u) ? boo::Edition::Midnight : boo::Edition::Family;
    if (seed != 0ULL) opts.seed = seed;

    boo::FrameContext ctx{};
    const boo::film::SceneConstants sc = boo::film::evaluateFilmSceneConstantsAt(film_seconds, opts, nullptr, &ctx);
    std::memcpy(out_constants, &sc, sizeof(BooFilmSceneConstants));
    if (out_is_orbital) {
        *out_is_orbital = boo::isOrbitalCutaway(opts.visualMode, ctx);
    }
}

bool boo_film_dump_constants(
    double film_seconds,
    uint32_t edition,
    const char* /*resources_dir*/) {
    if (!std::isfinite(film_seconds)) {
        return false;
    }

    boo::film::FilmRasterOptions opts{};
    opts.edition = (edition == 1u) ? boo::Edition::Midnight : boo::Edition::Family;

    boo::FrameContext ctx{};
    const boo::film::SceneConstants sc = boo::film::evaluateFilmSceneConstantsAt(film_seconds, opts, nullptr, &ctx);
    const bool orbital = boo::isOrbitalCutaway(opts.visualMode, ctx);

    uint32_t words[boo::film::kSceneDwords]{};
    std::memcpy(words, &sc, sizeof(words));

    static constexpr const char* kFieldNames[boo::film::kSceneDwords] = {
        "eye[0]", "eye[1]", "eye[2]", "fov",
        "right[0]", "right[1]", "right[2]", "aspect",
        "up[0]", "up[1]", "up[2]", "time",
        "forward[0]", "forward[1]", "forward[2]", "reveal",
        "width", "height", "act", "canonical",
        "day", "pulse", "showFlags", "moodAccent",
        "moodBloom", "moodLight", "moodCut", "pad",
        "sunDir[0]", "sunDir[1]", "sunDir[2]", "sunScale",
        "accumFrame", "interFlags", "jitter[0]", "jitter[1]",
        "courierLamp[0]", "courierLamp[1]", "courierLamp[2]", "courierLamp[3]"
    };

    static constexpr bool kIsUintField[boo::film::kSceneDwords] = {
        false, false, false, false,
        false, false, false, false,
        false, false, false, false,
        false, false, false, false,
        true,  true,  true,  true,
        false, false, true,  false,
        false, false, false, true,
        false, false, false, false,
        true,  true,  false, false,
        false, false, false, false
    };

    for (uint32_t i = 0; i < boo::film::kSceneDwords; ++i) {
        const uint32_t bits = words[i];
        if (kIsUintField[i]) {
            std::printf("%s = %u (0x%08X)\n", kFieldNames[i], bits, bits);
        } else {
            const float fval = std::bit_cast<float>(bits);
            std::printf("%s = %.6f (0x%08X)\n", kFieldNames[i], static_cast<double>(fval), bits);
        }
    }

    const auto active = boo::film::evaluateActivePartsAt(film_seconds, opts);
    std::printf("active_parts (count = %zu%s):\n",
                active.size(),
                orbital ? ", orbital_cutaway = true" : "");
    for (const auto& p : active) {
        if (p.partFirst == p.partLast) {
            std::printf("  mesh = %s [%s, kit=%u, part=%u] | bphys = %s\n",
                        p.meshId, p.groupLabel, p.kit, p.partFirst, p.bphysId);
        } else {
            std::printf("  mesh = %s [%s, kit=%u, parts=%u..%u] | bphys = %s\n",
                        p.meshId, p.groupLabel, p.kit, p.partFirst, p.partLast, p.bphysId);
        }
    }
    std::fflush(stdout);
    return true;
}

bool boo_film_run_selftest(const char* resources_dir) {
    using namespace boo;
    using namespace boo::film;

    int failures = 0;
    auto reportCase = [&](const char* label, bool ok, const char* detail) {
        std::printf("%s | %s | %s\n", ok ? "PASS" : "FAIL", label, detail);
        if (!ok) ++failures;
    };

    const FilmRasterOptions opts{};
    auto hasActiveMesh = [&](float t, std::string_view meshId) {
        const auto active = evaluateActivePartsAt(t, opts);
        for (const auto& entry : active) {
            if (meshId == entry.meshId) return true;
        }
        return false;
    };
    auto hasActiveBphys = [&](float t, std::string_view bphysId) {
        const auto active = evaluateActivePartsAt(t, opts);
        for (const auto& entry : active) {
            if (bphysId == entry.bphysId) return true;
        }
        return false;
    };

    // 1. SceneConstants size (160 B / 40 dwords) and all cbuffer / structured-buffer static_asserts
    {
        const bool layoutOk = boo_film_cbuffer_asserts_compiled() &&
                              boo_film_scene_constants_size() == 160u;
        reportCase("cbuffer_layouts",
                   layoutOk,
                   "SceneConstants=160B (40 dwords), Draw=20B, InstanceData=112B, Vertex=64B, CityPracticalLight=48B, LightCells=3084x4B");
    }

    // 1b. A film time names one 48 kHz sample, and gets it back exactly: every frame, every cut to the sample, the end.
    {
        const auto resolves = [&](int64_t sample) {
            return makeFilmFrameContext(double(sample) / kDefaultSampleRate, opts).samplePosition == sample;
        };
        int64_t wrong = 0;
        for (int64_t sample = 0; sample <= opts.durationSamples; sample += 800) wrong += !resolves(sample);
        for (const auto& act : film360Acts()) {
            for (const int64_t offset : {-1, 0, 1}) wrong += act.startSample + offset >= 0 && !resolves(act.startSample + offset);
        }
        const bool typed = makeFilmFrameContext(1.3, opts).samplePosition == 62400 &&
                           makeFilmFrameContext(256.05, opts).samplePosition == 12290400 &&
                           makeFilmFrameContext(400.0, opts).samplePosition == opts.durationSamples;
        char detail[96]{};
        std::snprintf(detail, sizeof(detail), "%lld wrong of 21,601 frames and %zu cuts", static_cast<long long>(wrong),
                      film360Acts().size());
        reportCase("exact_film_samples", wrong == 0 && typed, detail);
    }

    // 2. enamel_cathedral active from 30.5 s
    {
        const bool beforeOk = !hasActiveMesh(0.0f, "enamel_cathedral") &&
                              !hasActiveMesh(16.0f, "enamel_cathedral") &&
                              !hasActiveMesh(30.49f, "enamel_cathedral");
        const bool fromOk = hasActiveMesh(30.5f, "enamel_cathedral") &&
                            hasActiveMesh(38.0f, "enamel_cathedral") &&
                            hasActiveMesh(51.0f, "enamel_cathedral") &&
                            hasActiveMesh(105.0f, "enamel_cathedral") &&
                            hasActiveMesh(155.0f, "enamel_cathedral") &&
                            hasActiveMesh(200.0f, "enamel_cathedral") &&
                            hasActiveMesh(284.0f, "enamel_cathedral") &&
                            hasActiveMesh(326.0f, "enamel_cathedral") &&
                            hasActiveMesh(338.49f, "enamel_cathedral");
        const bool cutawayExcluded = !hasActiveMesh(86.0f, "enamel_cathedral") &&
                                     !hasActiveMesh(250.0f, "enamel_cathedral") &&
                                     !hasActiveMesh(298.0f, "enamel_cathedral") &&
                                     !hasActiveMesh(338.5f, "enamel_cathedral");
        reportCase("enamel_cathedral_window",
                   beforeOk && fromOk && cutawayExcluded,
                   "inactive <30.5s; active from 30.5s across acts (off in Shanghai/Shenzhen/orbital/from 338.5s)");
    }

    // 3. shanghai_trestle only 82-90 s
    {
        const bool outsideOff = !hasActiveMesh(0.0f, "shanghai_trestle") &&
                                !hasActiveMesh(45.0f, "shanghai_trestle") &&
                                !hasActiveMesh(81.99f, "shanghai_trestle") &&
                                !hasActiveMesh(90.0f, "shanghai_trestle") &&
                                !hasActiveMesh(92.0f, "shanghai_trestle") &&
                                !hasActiveMesh(155.0f, "shanghai_trestle") &&
                                !hasActiveMesh(250.0f, "shanghai_trestle") &&
                                !hasActiveMesh(298.0f, "shanghai_trestle") &&
                                !hasActiveMesh(347.0f, "shanghai_trestle");
        const bool insideExclusive = hasActiveMesh(82.0f, "shanghai_trestle") &&
                                     hasActiveMesh(86.0f, "shanghai_trestle") &&
                                     hasActiveMesh(89.99f, "shanghai_trestle") &&
                                     !hasActiveMesh(86.0f, "taipei_101_hero") &&
                                     !hasActiveMesh(86.0f, "glass_orchid_hero") &&
                                     !hasActiveMesh(86.0f, "shenzhen_evtol");
        reportCase("shanghai_trestle_window",
                   outsideOff && insideExclusive,
                   "active exclusively in [82.0, 90.0) s");
    }

    // 4. shenzhen_evtol 245-275 s
    {
        const bool outsideOff = !hasActiveMesh(0.0f, "shenzhen_evtol") &&
                                !hasActiveMesh(86.0f, "shenzhen_evtol") &&
                                !hasActiveMesh(195.0f, "shenzhen_evtol") &&
                                !hasActiveMesh(244.99f, "shenzhen_evtol") &&
                                !hasActiveMesh(275.0f, "shenzhen_evtol") &&
                                !hasActiveMesh(284.0f, "shenzhen_evtol") &&
                                !hasActiveMesh(298.0f, "shenzhen_evtol") &&
                                !hasActiveMesh(347.0f, "shenzhen_evtol");
        const bool insideExclusive = hasActiveMesh(245.0f, "shenzhen_evtol") &&
                                     hasActiveMesh(250.0f, "shenzhen_evtol") &&
                                     hasActiveMesh(274.99f, "shenzhen_evtol") &&
                                     !hasActiveMesh(250.0f, "taipei_101_hero") &&
                                     !hasActiveMesh(250.0f, "glass_orchid_hero") &&
                                     !hasActiveMesh(250.0f, "enamel_cathedral");
        reportCase("shenzhen_evtol_window",
                   outsideOff && insideExclusive,
                   "active exclusively in [245.0, 275.0) s");
    }

    // 5. dawn_alcove from 338.5 s
    {
        const bool beforeOff = !hasActiveMesh(0.0f, "dawn_alcove") &&
                               !hasActiveMesh(30.5f, "dawn_alcove") &&
                               !hasActiveMesh(86.0f, "dawn_alcove") &&
                               !hasActiveMesh(155.0f, "dawn_alcove") &&
                               !hasActiveMesh(250.0f, "dawn_alcove") &&
                               !hasActiveMesh(284.0f, "dawn_alcove") &&
                               !hasActiveMesh(338.49f, "dawn_alcove");
        const bool fromOn = hasActiveMesh(338.5f, "dawn_alcove") &&
                            hasActiveMesh(342.0f, "dawn_alcove") &&
                            hasActiveMesh(347.0f, "dawn_alcove") &&
                            hasActiveMesh(360.0f, "dawn_alcove");
        reportCase("dawn_alcove_window",
                   beforeOff && fromOn,
                   "inactive <338.5s; active [338.5, 360.0] s");
    }

    // 6. orbital cutaway 295-301 s as in m1_scene.cpp:26-30
    {
        auto checkOrbital = [&](float t) {
            const FrameContext ctx = makeFilmFrameContext(t, opts);
            return isOrbitalCutaway(ShowVisualMode::FullFilm360s, ctx);
        };
        const bool outsideOff = !checkOrbital(0.0f) &&
                                !checkOrbital(284.0f) &&
                                !checkOrbital(294.99f) &&
                                !checkOrbital(301.0f) &&
                                !checkOrbital(305.0f) &&
                                !checkOrbital(347.0f);
        const SceneConstants scOrb = evaluateFilmSceneConstantsAt(298.0f, opts);
        const bool insideOn = checkOrbital(295.0f) &&
                              checkOrbital(298.0f) &&
                              checkOrbital(300.99f) &&
                              evaluateActivePartsAt(298.0f, opts).empty() &&
                              scOrb.showFlags == 128u;
        reportCase("orbital_cutaway_window",
                   outsideOff && insideOn,
                   "isOrbitalCutaway active exclusively in [295.0, 301.0) s (showFlags=128, 0 mesh parts)");
    }

    // 7. 7-act timeline + .bphys track windows + committed .bmesh submesh cross-check
    {
        const auto& acts = film360Acts();
        bool actsContiguous = (acts.front().startSample == 0LL) &&
                              (acts.back().endSample == kDefaultDurationSamples);
        for (size_t i = 1; i < acts.size(); ++i) {
            if (acts[i].startSample != acts[i - 1].endSample) actsContiguous = false;
        }
        const bool bphysOk =
            hasActiveBphys(16.0f, "wind_banner") && !hasActiveBphys(51.0f, "wind_banner") &&
            hasActiveBphys(120.0f, "canopy_cloth") && hasActiveBphys(284.0f, "canopy_cloth") &&
            !hasActiveBphys(64.0f, "canopy_cloth") && !hasActiveBphys(342.0f, "canopy_cloth") &&
            hasActiveBphys(175.0f, "iris_mechanism") && hasActiveBphys(284.0f, "iris_mechanism") &&
            !hasActiveBphys(120.0f, "iris_mechanism") && !hasActiveBphys(342.0f, "iris_mechanism") &&
            hasActiveBphys(16.0f, "taipei_damper") && !hasActiveBphys(86.0f, "taipei_damper") &&
            !hasActiveBphys(250.0f, "taipei_damper") && !hasActiveBphys(298.0f, "taipei_damper") &&
            hasActiveBphys(347.0f, "taipei_damper");

        bool meshesVerified = true;
        if (resources_dir && resources_dir[0] != '\0') {
            struct MeshCheck { const char* name; uint32_t kit; float activeTime; float inactiveTime; };
            static constexpr MeshCheck kMeshChecks[] = {
                {"shanghai_trestle",    0u, 86.0f,  16.0f},
                {"shenzhen_evtol",      1u, 250.0f, 16.0f},
                {"taipei_101_hero",     2u, 16.0f,  250.0f},
                {"taipei_basin_relief", 2u, 16.0f,  250.0f},
                {"glass_orchid_hero",   3u, 16.0f,  250.0f},
                {"enamel_cathedral",    4u, 120.0f, 16.0f},
                {"microbial_sanctuary", 5u, 175.0f, 120.0f},
                {"dawn_alcove",         6u, 347.0f, 284.0f},
            };
            const std::filesystem::path meshDir = std::filesystem::path(resources_dir) / "assets" / "meshes";
            for (const auto& mc : kMeshChecks) {
                Bmesh m;
                if (!loadBmesh(meshDir / (std::string(mc.name) + ".bmesh"), m, nullptr)) {
                    meshesVerified = false;
                    break;
                }
                if (mc.kit == 2u && std::string_view(mc.name) == "taipei_101_hero") {
                    if (splitTaipeiDamper(m) == 0u) meshesVerified = false;
                }
                const FrameContext onCtx = makeFilmFrameContext(mc.activeTime, opts);
                const FrameContext offCtx = makeFilmFrameContext(mc.inactiveTime, opts);
                bool anyActiveAtOn = false;
                bool anyActiveAtOff = false;
                for (const auto& sub : m.submeshes) {
                    Part p{sub, mc.kit};
                    if (isPartActiveAtFrame(p, onCtx, opts.visualMode)) anyActiveAtOn = true;
                    if (isPartActiveAtFrame(p, offCtx, opts.visualMode)) anyActiveAtOff = true;
                }
                if (!anyActiveAtOn || anyActiveAtOff) {
                    meshesVerified = false;
                    break;
                }
            }
        }

        reportCase("act_bphys_and_bmesh_tables",
                   actsContiguous && bphysOk && meshesVerified,
                   "7 contiguous acts (360s), 5 bphys track windows, and 8 committed .bmesh part tables verified");
    }

    if (failures == 0) {
        std::printf("FILM CORE OK\n");
        std::fflush(stdout);
        return true;
    }
    std::printf("FILM CORE FAIL (%d)\n", failures);
    std::fflush(stdout);
    return false;
}

bool boo_film_evaluate_birds(
    double film_seconds,
    uint32_t edition,
    uint64_t seed,
    BooFilmBirdPose* out_birds,
    uint32_t capacity,
    BooFilmBirdsResult* out_result) {
    if (!std::isfinite(film_seconds) || !out_result) {
        return false;
    }

    boo::film::FilmRasterOptions opts{};
    opts.edition = (edition == 1u) ? boo::Edition::Midnight : boo::Edition::Family;
    if (seed != 0ULL) opts.seed = seed;

    const boo::FrameContext ctx = boo::film::makeFilmFrameContext(film_seconds, opts);
    const boo::film::EvaluatedBirdFrame frame = boo::film::evaluateFilmBirdsFrame(ctx, opts.visualMode);

    const uint32_t total = static_cast<uint32_t>(frame.birds.size());
    const uint32_t written = out_birds ? std::min(total, capacity) : 0u;
    for (uint32_t i = 0; i < written; ++i) {
        const auto& src = frame.birds[i];
        auto& dst = out_birds[i];
        dst.role = static_cast<uint32_t>(src.role);
        dst.index = src.index;
        dst.species = src.species;
        for (int a = 0; a < 3; ++a) dst.center[a] = src.center[a];
        dst.yaw = src.yaw;
        dst.pitch = src.pitch;
        dst.roll = src.roll;
        dst.scale = src.scale;
        dst.wing_lift = src.wingLift;
        dst.wing_flex = src.wingFlex;
        for (int j = 0; j < 5; ++j) {
            std::copy(src.transforms[j].begin(), src.transforms[j].end(), dst.transforms[j]);
        }
    }

    out_result->film_time = frame.filmTime;
    out_result->act = frame.act;
    out_result->count = written;
    out_result->total_count = total;
    return true;
}
