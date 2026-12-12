#include "bird_flight.hpp"
#include "boo/api.hpp"
#include "boo/city_modules.hpp"
#include "boo/last_light.hpp"
#include "boo/m1_scene.hpp"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

namespace {

using BirdTransforms = std::array<std::array<float, 12>, 5>;

inline float cleanZero(float v) noexcept
{
    return v == 0.0f ? 0.0f : v;
}

void composeAffine(const float* outer, const float* inner, float* result) noexcept
{
    for (int row = 0; row < 3; ++row) {
        const float* a = outer + 4 * row;
        for (int col = 0; col < 4; ++col) {
            result[4 * row + col] = a[0] * inner[col] + a[1] * inner[4 + col] + a[2] * inner[8 + col];
        }
        result[4 * row + 3] += a[3];
    }
}

BirdTransforms articulateBird(const boo::BirdFlightPose& pose) noexcept
{
    BirdTransforms transforms{};
    boo::writeModelTransform(transforms[0].data(), pose.center.data(), pose.yaw, pose.pitch, pose.roll, pose.scale);
    auto hinge = [](const auto& parent, float x, float angle, auto& child) {
        const float c = std::cos(angle), s = std::sin(angle);
        const float local[12] = {c, -s, 0.f, x * (1.f - c), s, c, 0.f, -x * s, 0.f, 0.f, 1.f, 0.f};
        composeAffine(parent.data(), local, child.data());
    };
    for (unsigned side = 0; side < 2; ++side) {
        const float sign = side ? 1.f : -1.f;
        hinge(transforms[0], sign * boo::kBirdShoulderX, sign * pose.wingLift, transforms[1 + side]);
        hinge(transforms[1 + side], sign * boo::kBirdWristX, sign * pose.wingFlex, transforms[3 + side]);
    }
    return transforms;
}

struct BirdRecord {
    std::string id;
    const char* species;
    boo::BirdFlightPose pose;
    BirdTransforms transforms;
};

void printBird(const BirdRecord& b)
{
    static constexpr const char* kJointNames[5] = {
        "body", "wing_l_inner", "wing_r_inner", "wing_l_outer", "wing_r_outer"
    };
    std::printf(
        "bird %s species=%s pos=%.9g %.9g %.9g orient=%.9g %.9g %.9g scale=%.9g wing=%.9g %.9g\n",
        b.id.c_str(),
        b.species,
        static_cast<double>(cleanZero(b.pose.center[0])),
        static_cast<double>(cleanZero(b.pose.center[1])),
        static_cast<double>(cleanZero(b.pose.center[2])),
        static_cast<double>(cleanZero(b.pose.yaw)),
        static_cast<double>(cleanZero(b.pose.pitch)),
        static_cast<double>(cleanZero(b.pose.roll)),
        static_cast<double>(cleanZero(b.pose.scale)),
        static_cast<double>(cleanZero(b.pose.wingLift)),
        static_cast<double>(cleanZero(b.pose.wingFlex)));

    for (int j = 0; j < 5; ++j) {
        std::printf("  %s=", kJointNames[j]);
        for (int k = 0; k < 12; ++k) {
            std::printf("%s%.9g", k == 0 ? "" : " ", static_cast<double>(cleanZero(b.transforms[j][k])));
        }
        std::printf("\n");
    }
}

} // namespace

int main(int argc, char** argv)
{
    if (argc != 2) {
        std::fprintf(stderr, "Usage: birds_ref <seconds>\n");
        return 2;
    }

    char* endPtr = nullptr;
    const float seconds = std::strtof(argv[1], &endPtr);
    if (!endPtr || *endPtr != '\0' || !std::isfinite(seconds)) {
        std::fprintf(stderr, "Invalid seconds value: %s\n", argv[1]);
        return 2;
    }

    constexpr int32_t kSampleRate = 48000;
    constexpr int64_t kDurationSamples = 17280000;
    const double clampedSec = std::clamp(
        static_cast<double>(seconds), 0.0, static_cast<double>(kDurationSamples) / static_cast<double>(kSampleRate));
    const int64_t sample = static_cast<int64_t>(std::llround(clampedSec * static_cast<double>(kSampleRate)));

    boo::FrameContext f{};
    f.samplePosition = sample;
    f.sampleRate = kSampleRate;
    f.filmTimeSeconds = static_cast<double>(sample) / static_cast<double>(kSampleRate);
    f.qualityPreset = boo::QualityPresetId::Showcase;
    f.effectsDetail = 1u;
    f.reducedFlash = false;
    f.motionScale = 1.0f;

    const auto mode = boo::ShowVisualMode::FullFilm360s;
    const bool orbital = boo::isOrbitalCutaway(mode, f);
    const float filmTime = static_cast<float>(static_cast<double>(f.samplePosition) / f.sampleRate);
    const int64_t riverSample = boo::shanghaiRiverSample(mode, f);
    const float sceneTime = riverSample >= 0 ? static_cast<float>(static_cast<double>(riverSample) / f.sampleRate) : filmTime;
    const uint32_t act = riverSample >= 0 ? 0u : ((filmTime >= 245.f && filmTime < 275.f) ? 1u : 2u);
    const bool trilogyRoutes = riverSample >= 0;
    const float flightMotion = boo::cityFlightMotion(f.reducedFlash, f.motionScale);

    std::vector<BirdRecord> birds;

    if (!orbital && filmTime < 335.5f) {
        const bool showKites = (act == 2u);
        const char* filmSpeciesName = showKites ? "black_kite" : "great_egret";
        const uint32_t authored = std::min(boo::kCityBirdCount, 3u + boo::effectiveEffectsDetail(f));
        for (uint32_t bird = 0; bird < authored; ++bird) {
            const auto pose = boo::birdFlightPose(act, bird, sceneTime, flightMotion, trilogyRoutes);
            birds.push_back(BirdRecord{"city_" + std::to_string(bird), filmSpeciesName, pose, articulateBird(pose)});
        }

        if (f.motionScale >= 1.f && act == 2u && !trilogyRoutes &&
            filmTime >= boo::kMirrorWitnessStart && filmTime <= boo::kMirrorWitnessEnd) {
            const auto pose = boo::mirrorWitnessPose(filmTime, flightMotion);
            birds.push_back(BirdRecord{"mirror_witness_0", "night_heron", pose, articulateBird(pose)});
        }

        if (act == 2u && !trilogyRoutes && filmTime < static_cast<float>(boo::kLastLightEnd)) {
            const uint32_t filmKettle = boo::kLastLightKites;
            auto flockFrame = boo::workoutFlockFrame(act, sceneTime, flightMotion, trilogyRoutes);
            flockFrame.lean = boo::kLastLightKettleLean;
            const float flockSize = static_cast<float>(filmKettle);
            for (uint32_t b = 0; b < filmKettle; ++b) {
                const auto pose = boo::workoutBirdPose(
                    act, boo::FlockFormation::Kettle, b, filmKettle, flockSize,
                    sceneTime, flightMotion, trilogyRoutes, flockFrame);
                birds.push_back(BirdRecord{"kettle_" + std::to_string(b), "black_kite", pose, articulateBird(pose)});
            }
        }
    }

    if (!orbital && f.motionScale >= 1.f &&
        filmTime >= boo::kDawnEgretStart && filmTime <= boo::kDawnEgretEnd) {
        for (uint32_t bird = 0; bird < boo::kDawnEgretCount; ++bird) {
            const auto pose = boo::dawnEgretPose(filmTime, bird, flightMotion);
            birds.push_back(BirdRecord{"dawn_egret_" + std::to_string(bird), "great_egret", pose, articulateBird(pose)});
        }
    }

    std::printf("time=%.9g act=%u count=%zu\n", static_cast<double>(cleanZero(filmTime)), act, birds.size());
    for (const auto& bird : birds) {
        printBird(bird);
    }
    return 0;
}
