#include "boo/api.hpp"
#include "boo/baked_physics.hpp"
#include "boo/canopy_cloth.hpp"
#include "boo/city_modules.hpp"
#include "boo/m1_scene.hpp"
#include "boo/wind_banner.hpp"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <string>
#include <string_view>
#include <vector>

namespace {

constexpr float kFilmDurationSeconds = 360.0f;
constexpr float kDamperPivotY = 426.8f;

inline float cleanZero(float v) noexcept
{
    return v == 0.0f ? 0.0f : v;
}

float wrapFilmTime(float filmSeconds) noexcept
{
    if (!std::isfinite(filmSeconds)) {
        return 0.0f;
    }
    if (filmSeconds >= kFilmDurationSeconds && filmSeconds <= kFilmDurationSeconds + 1e-4f) {
        return kFilmDurationSeconds;
    }
    float wrapped = std::fmod(filmSeconds, kFilmDurationSeconds);
    if (wrapped < 0.0f) {
        wrapped += kFilmDurationSeconds;
    }
    return cleanZero(wrapped);
}

void quatToMat3(const float q[4], float r[9]) noexcept
{
    const float qx = q[0], qy = q[1], qz = q[2], qw = q[3];
    r[0] = 1.0f - 2.0f * (qy * qy + qz * qz);
    r[1] = 2.0f * (qx * qy - qz * qw);
    r[2] = 2.0f * (qx * qz + qy * qw);
    r[3] = 2.0f * (qx * qy + qz * qw);
    r[4] = 1.0f - 2.0f * (qx * qx + qz * qz);
    r[5] = 2.0f * (qy * qz - qx * qw);
    r[6] = 2.0f * (qx * qz - qy * qw);
    r[7] = 2.0f * (qy * qz + qx * qw);
    r[8] = 1.0f - 2.0f * (qx * qx + qy * qy);
}

void writePivotRotation(const float r[9], const float pv[3], float outRows[12]) noexcept
{
    for (int row = 0; row < 3; ++row) {
        outRows[row * 4]     = cleanZero(r[row * 3]);
        outRows[row * 4 + 1] = cleanZero(r[row * 3 + 1]);
        outRows[row * 4 + 2] = cleanZero(r[row * 3 + 2]);
        outRows[row * 4 + 3] = cleanZero(pv[row] - (r[row * 3] * pv[0] + r[row * 3 + 1] * pv[1] + r[row * 3 + 2] * pv[2]));
    }
}

void printAffineRowsAs4x4(const float rows[12])
{
    for (int i = 0; i < 12; ++i) {
        std::printf("%.9g\n", static_cast<double>(cleanZero(rows[i])));
    }
    std::printf("%.9g\n%.9g\n%.9g\n%.9g\n", 0.0, 0.0, 0.0, 1.0);
}

uint64_t fnv1a64Floats(const float* data, size_t floatCount) noexcept
{
    uint64_t hash = 0xcbf29ce484222325ULL;
    for (size_t i = 0; i < floatCount; ++i) {
        const float v = cleanZero(data[i]);
        uint32_t bits = 0;
        std::memcpy(&bits, &v, sizeof(bits));
        for (int b = 0; b < 4; ++b) {
            const uint8_t byte = static_cast<uint8_t>((bits >> (8 * b)) & 0xffu);
            hash ^= static_cast<uint64_t>(byte);
            hash *= 0x100000001b3ULL;
        }
    }
    return hash;
}

void printGrid(const std::vector<float>& positionsXyz)
{
    const size_t vertexCount = positionsXyz.size() / 3u;
    std::printf("%zu\n", vertexCount);
    const size_t headCount = std::min<size_t>(8u, vertexCount);
    for (size_t i = 0; i < headCount; ++i) {
        std::printf("%.9g %.9g %.9g\n",
                    static_cast<double>(cleanZero(positionsXyz[i * 3u])),
                    static_cast<double>(cleanZero(positionsXyz[i * 3u + 1u])),
                    static_cast<double>(cleanZero(positionsXyz[i * 3u + 2u])));
    }
    const size_t tailStart = vertexCount > 8u ? (vertexCount - 8u) : 0u;
    for (size_t i = tailStart; i < vertexCount; ++i) {
        std::printf("%.9g %.9g %.9g\n",
                    static_cast<double>(cleanZero(positionsXyz[i * 3u])),
                    static_cast<double>(cleanZero(positionsXyz[i * 3u + 1u])),
                    static_cast<double>(cleanZero(positionsXyz[i * 3u + 2u])));
    }
    const uint64_t hash = fnv1a64Floats(positionsXyz.data(), positionsXyz.size());
    std::printf("0x%016llx\n", static_cast<unsigned long long>(hash));
}

std::string normalizeTrackName(std::string_view raw)
{
    std::string s(raw);
    const auto slash = s.find_last_of("/\\");
    if (slash != std::string::npos) {
        s.erase(0, slash + 1);
    }
    constexpr std::string_view ext = ".bphys";
    if (s.size() > ext.size() && s.compare(s.size() - ext.size(), ext.size(), ext) == 0) {
        s.erase(s.size() - ext.size());
    }
    if (s == "parcel_case") {
        return "parcel_winch";
    }
    return s;
}

} // namespace

int main(int argc, char** argv)
{
    if (argc < 3 || argc > 4) {
        std::fprintf(stderr, "Usage: bphys_ref <track> <seconds> [physics_dir]\n");
        return 1;
    }

    const std::string trackKey = normalizeTrackName(argv[1]);
    char* endPtr = nullptr;
    const float seconds = std::strtof(argv[2], &endPtr);
    if (!endPtr || *endPtr != '\0' || !std::isfinite(seconds)) {
        std::fprintf(stderr, "Invalid seconds '%s'\n", argv[2]);
        return 1;
    }

    std::string fileStem = trackKey;
    int singleIrisVane = -1;
    if (trackKey.rfind("iris_vane_", 0) == 0 && trackKey.size() == 11 &&
        trackKey[10] >= '0' && trackKey[10] <= '3') {
        fileStem = "iris_mechanism";
        singleIrisVane = trackKey[10] - '0';
    } else if (trackKey == "canopy_velvet" || trackKey == "canopy_sanctuary") {
        fileStem = "canopy_cloth";
    } else if (trackKey == "banner_wind" || trackKey == "banner_calm") {
        fileStem = "wind_banner";
    }

    if (fileStem != "parcel_winch" &&
        fileStem != "iris_mechanism" &&
        fileStem != "taipei_damper" &&
        fileStem != "canopy_cloth" &&
        fileStem != "wind_banner") {
        std::fprintf(stderr,
                     "Unknown track '%s' (expected parcel_winch, iris_mechanism, taipei_damper, canopy_cloth, or wind_banner)\n",
                     argv[1]);
        return 1;
    }

    std::filesystem::path bphysPath;
    if (argc == 4) {
        bphysPath = std::filesystem::path(argv[3]) / (fileStem + ".bphys");
    } else {
        bphysPath = boo::resolveResourcePath(std::filesystem::path("assets/physics") / (fileStem + ".bphys"));
    }

    boo::BakedPhysics physics;
    std::string loadError;
    if (!boo::loadBakedPhysics(bphysPath, physics, &loadError)) {
        std::fprintf(stderr, "Failed to load %s: %s\n", bphysPath.string().c_str(), loadError.c_str());
        return 1;
    }

    if (fileStem == "parcel_winch") {
        const boo::BakedTrack* track = physics.find("parcel_case");
        if (!track) {
            std::fprintf(stderr, "Missing parcel_case track\n");
            return 1;
        }
        const float time = wrapFilmTime(seconds);
        const float motion = boo::cityFlightMotion(false, 1.0f);
        const boo::ParcelPose parcel = boo::sanctuaryParcelPose(time, motion);
        float rows[12]{};
        boo::writeModelTransform(rows, parcel.center.data(), parcel.yaw, 0.0f, 0.0f, 1.0f);
        if (track->covers(time)) {
            const boo::ParcelPose rest = parcel;
            const boo::ParcelPose rest1 = boo::sanctuaryParcelPose(time, 1.0f);
            const boo::BakedPose baked = track->sample(time);
            auto mul = [](const float a[4], const float b[4], float out[4]) {
                out[0] = a[3] * b[0] + a[0] * b[3] + a[1] * b[2] - a[2] * b[1];
                out[1] = a[3] * b[1] - a[0] * b[2] + a[1] * b[3] + a[2] * b[0];
                out[2] = a[3] * b[2] + a[0] * b[1] - a[1] * b[0] + a[2] * b[3];
                out[3] = a[3] * b[3] - a[0] * b[0] - a[1] * b[1] - a[2] * b[2];
            };
            const float yawInv[4] = {0.0f, -std::sin(0.5f * rest1.yaw), 0.0f, std::cos(0.5f * rest1.yaw)};
            const float yawNow[4] = {0.0f,  std::sin(0.5f * rest.yaw),  0.0f, std::cos(0.5f * rest.yaw)};
            float swing[4];
            mul(baked.rotation.data(), yawInv, swing);
            if (swing[3] < 0.0f) {
                for (float& c : swing) c = -c;
            }
            float scaled[4];
            float n = 0.0f;
            for (int k = 0; k < 4; ++k) {
                scaled[k] = (k == 3 ? 1.0f : 0.0f) * (1.0f - motion) + swing[k] * motion;
                n += scaled[k] * scaled[k];
            }
            n = std::sqrt(std::max(n, 1e-12f));
            for (float& c : scaled) c /= n;
            float q[4];
            mul(scaled, yawNow, q);
            const float centre[3] = {
                rest.center[0] + motion * (baked.position[0] - rest1.center[0]),
                rest.center[1] + motion * (baked.position[1] - rest1.center[1]),
                rest.center[2] + motion * (baked.position[2] - rest1.center[2])
            };
            float r[9];
            quatToMat3(q, r);
            for (int row = 0; row < 3; ++row) {
                rows[row * 4]     = r[row * 3];
                rows[row * 4 + 1] = r[row * 3 + 1];
                rows[row * 4 + 2] = r[row * 3 + 2];
                rows[row * 4 + 3] = centre[row];
            }
        }
        printAffineRowsAs4x4(rows);
        return 0;
    }

    if (fileStem == "iris_mechanism") {
        const float clamped = std::clamp(seconds, 0.0f, 1.0f);
        const int first = singleIrisVane >= 0 ? singleIrisVane : 0;
        const int last = singleIrisVane >= 0 ? singleIrisVane : 3;
        for (int k = first; k <= last; ++k) {
            const boo::BakedTrack* vane = physics.find("iris_vane_" + std::to_string(k));
            if (!vane) {
                std::fprintf(stderr, "Missing iris_vane_%d\n", k);
                return 1;
            }
            const boo::BakedPose turn = vane->sample(clamped);
            float r[9];
            quatToMat3(turn.rotation.data(), r);
            float rows[12]{};
            writePivotRotation(r, turn.position.data(), rows);
            printAffineRowsAs4x4(rows);
        }
        return 0;
    }

    if (fileStem == "taipei_damper") {
        const boo::BakedTrack* damper = physics.find("taipei_damper");
        if (!damper) {
            std::fprintf(stderr, "Missing taipei_damper\n");
            return 1;
        }
        const float time = wrapFilmTime(seconds);
        const float motion = boo::cityFlightMotion(false, 1.0f);
        const boo::BakedPose swing = damper->sample(time);
        float q[4] = {
            swing.rotation[0] * motion,
            swing.rotation[1] * motion,
            swing.rotation[2] * motion,
            1.0f + (swing.rotation[3] - 1.0f) * motion
        };
        const float n = std::sqrt(q[0] * q[0] + q[1] * q[1] + q[2] * q[2] + q[3] * q[3]);
        for (float& c : q) c /= std::max(n, 1e-9f);
        float r[9];
        quatToMat3(q, r);
        const float pv[3] = {0.0f, kDamperPivotY, 0.0f};
        float rows[12]{};
        writePivotRotation(r, pv, rows);
        printAffineRowsAs4x4(rows);
        return 0;
    }

    if (fileStem == "canopy_cloth") {
        const float time = wrapFilmTime(seconds);
        const float sampleTime = boo::canopyBakeTime(time, false);
        const float scale = boo::cityFlightMotion(false, 1.0f);
        const boo::BakedGridTrack* track = nullptr;
        for (const auto& span : boo::kCanopySpans) {
            if (const boo::BakedGridTrack* g = physics.findGrid(span.track);
                g && g->nodes == static_cast<uint32_t>(boo::kCanopyTrackNodes) &&
                sampleTime >= g->firstTime - 0.5f && sampleTime <= g->lastTime() + 0.5f) {
                track = g;
            }
        }
        std::vector<float> offsets(static_cast<size_t>(boo::kCanopyTrackNodes) * 3u, 0.0f);
        if (track) {
            track->sample(sampleTime, offsets.data());
        }
        std::vector<float> positions(offsets.size(), 0.0f);
        size_t idx = 0;
        for (int r = 0; r < boo::kCanopyRibbons; ++r) {
            for (int i = 0; i < boo::kCanopyGridU; ++i) {
                const float u = static_cast<float>(i) / static_cast<float>(boo::kCanopyGridU - 1);
                for (int j = 0; j < boo::kCanopyGridV; ++j) {
                    const float v = (static_cast<float>(j) / static_cast<float>(boo::kCanopyGridV - 1)) * 2.0f - 1.0f;
                    const auto rest = boo::canopyRibbonPoint(r, u, v);
                    positions[idx]     = cleanZero(rest[0] + offsets[idx]     * scale);
                    positions[idx + 1] = cleanZero(rest[1] + offsets[idx + 1] * scale);
                    positions[idx + 2] = cleanZero(rest[2] + offsets[idx + 2] * scale);
                    idx += 3;
                }
            }
        }
        printGrid(positions);
        return 0;
    }

    if (fileStem == "wind_banner") {
        const float time = wrapFilmTime(seconds);
        const float motion = boo::cityFlightMotion(false, 1.0f);
        const char* subName = (trackKey == "banner_calm") ? boo::kBannerCalmTrack
                            : (trackKey == "banner_wind") ? boo::kBannerWindTrack
                            : boo::bannerTrackFor(motion);
        const boo::BakedGridTrack* track = physics.findGrid(subName);
        if (!track || track->nodes != static_cast<uint32_t>(boo::kBannerGridNodes)) {
            std::fprintf(stderr, "Missing %s grid track\n", subName);
            return 1;
        }
        std::vector<float> offsets(static_cast<size_t>(boo::kBannerGridNodes) * 3u, 0.0f);
        track->sample(time, offsets.data());
        std::vector<float> positions(offsets.size(), 0.0f);
        size_t idx = 0;
        for (int i = 0; i < boo::kBannerGridU; ++i) {
            const float u = static_cast<float>(i) / static_cast<float>(boo::kBannerGridU - 1);
            for (int j = 0; j < boo::kBannerGridV; ++j) {
                const float v = static_cast<float>(j) / static_cast<float>(boo::kBannerGridV - 1);
                const auto rest = boo::bannerRestPoint(u, v);
                positions[idx]     = cleanZero(rest[0] + offsets[idx]);
                positions[idx + 1] = cleanZero(rest[1] + offsets[idx + 1]);
                positions[idx + 2] = cleanZero(rest[2] + offsets[idx + 2]);
                idx += 3;
            }
        }
        printGrid(positions);
        return 0;
    }

    return 1;
}
