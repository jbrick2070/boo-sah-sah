#include "BakedBridge.h"

#include "boo/api.hpp"
#include "boo/baked_physics.hpp"
#include "boo/canopy_cloth.hpp"
#include "boo/city_modules.hpp"
#include "boo/last_light.hpp"
#include "boo/m1_scene.hpp"
#include "boo/wind_banner.hpp"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <exception>
#include <filesystem>
#include <memory>
#include <string>
#include <vector>

// Thin Mac shim for boo::resolveResourcePath referenced by filmBakedPhysics()
// in src/core/baked_physics.cpp (startupReading/startupAssetLoaded live in AssetsBridge.cpp).
namespace boo {
std::filesystem::path resolveResourcePath(const std::filesystem::path& relativeOrAbs)
{
    if (relativeOrAbs.empty() || relativeOrAbs.is_absolute()) {
        return relativeOrAbs;
    }
    std::error_code ec;
    if (std::filesystem::exists(relativeOrAbs, ec)) {
        return relativeOrAbs;
    }
    const std::filesystem::path repoCandidate = std::filesystem::path("../..") / relativeOrAbs;
    if (std::filesystem::exists(repoCandidate, ec)) {
        return repoCandidate;
    }
    return relativeOrAbs;
}
} // namespace boo

struct BooBakedPhysicsHandle {
    boo::BakedPhysics physics;
};

namespace {

constexpr float kFilmDurationSeconds = 360.0f;
constexpr float kDamperPivotY = 426.8f;

inline float cleanZero(float v) noexcept
{
    return v == 0.0f ? 0.0f : v;
}

inline void sanitizeBuffer(float* values, size_t count) noexcept
{
    for (size_t i = 0; i < count; ++i) {
        values[i] = cleanZero(values[i]);
    }
}

void writeError(char* buf, size_t bufSize, const std::string& msg) noexcept
{
    if (!buf || bufSize == 0) {
        return;
    }
    const size_t copyLen = std::min(msg.size(), bufSize - 1);
    if (copyLen > 0) {
        std::memcpy(buf, msg.data(), copyLen);
    }
    buf[copyLen] = '\0';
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

float smoother01(float v) noexcept
{
    v = std::clamp(v, 0.0f, 1.0f);
    return v * v * v * (v * (v * 6.0f - 15.0f) + 10.0f);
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
        outRows[row * 4]     = r[row * 3];
        outRows[row * 4 + 1] = r[row * 3 + 1];
        outRows[row * 4 + 2] = r[row * 3 + 2];
        outRows[row * 4 + 3] = pv[row] - (r[row * 3] * pv[0] + r[row * 3 + 1] * pv[1] + r[row * 3 + 2] * pv[2]);
    }
}

} // namespace

BooBakedPhysicsHandle* boo_bphys_load(const char* path, char* error_buf, size_t error_buf_size)
{
    if (error_buf && error_buf_size > 0) {
        error_buf[0] = '\0';
    }
    if (!path || path[0] == '\0') {
        writeError(error_buf, error_buf_size, "Invalid path passed to boo_bphys_load");
        return nullptr;
    }

    try {
        auto handle = std::make_unique<BooBakedPhysicsHandle>();
        std::string err;
        if (!boo::loadBakedPhysics(std::filesystem::path(path), handle->physics, &err)) {
            writeError(error_buf, error_buf_size, err.empty() ? "Failed to load .bphys file" : err);
            return nullptr;
        }
        return handle.release();
    } catch (const std::exception& e) {
        writeError(error_buf, error_buf_size, e.what());
        return nullptr;
    } catch (...) {
        writeError(error_buf, error_buf_size, "Unknown C++ exception in boo_bphys_load");
        return nullptr;
    }
}

void boo_bphys_free(BooBakedPhysicsHandle* handle)
{
    delete handle;
}

uint32_t boo_bphys_track_count(const BooBakedPhysicsHandle* handle)
{
    return handle ? static_cast<uint32_t>(handle->physics.tracks.size()) : 0u;
}

bool boo_bphys_track_info(const BooBakedPhysicsHandle* handle, uint32_t index, BooBakedTrackInfo* out_info)
{
    if (!handle || !out_info || index >= handle->physics.tracks.size()) {
        return false;
    }
    const boo::BakedTrack& t = handle->physics.tracks[index];
    out_info->name = t.name.c_str();
    out_info->first_time = t.firstTime;
    out_info->last_time = t.lastTime();
    out_info->key_rate = t.keyRate;
    out_info->key_count = static_cast<uint32_t>(t.keys.size());
    return true;
}

uint32_t boo_bphys_grid_count(const BooBakedPhysicsHandle* handle)
{
    return handle ? static_cast<uint32_t>(handle->physics.grids.size()) : 0u;
}

bool boo_bphys_grid_info(const BooBakedPhysicsHandle* handle, uint32_t index, BooBakedGridInfo* out_info)
{
    if (!handle || !out_info || index >= handle->physics.grids.size()) {
        return false;
    }
    const boo::BakedGridTrack& g = handle->physics.grids[index];
    out_info->name = g.name.c_str();
    out_info->first_time = g.firstTime;
    out_info->last_time = g.lastTime();
    out_info->key_rate = g.keyRate;
    out_info->offset_scale = g.offsetScale;
    out_info->node_count = g.nodes;
    out_info->key_count = g.keyCount();
    return true;
}

bool boo_bphys_sample_track(const BooBakedPhysicsHandle* handle,
                            const char* name,
                            float time,
                            float out_position[3],
                            float out_rotation[4])
{
    if (!handle || !name || !out_position || !out_rotation) {
        return false;
    }
    const boo::BakedTrack* track = handle->physics.find(name);
    if (!track) {
        return false;
    }
    const boo::BakedPose pose = track->sample(time);
    for (int i = 0; i < 3; ++i) {
        out_position[i] = cleanZero(pose.position[size_t(i)]);
    }
    for (int i = 0; i < 4; ++i) {
        out_rotation[i] = cleanZero(pose.rotation[size_t(i)]);
    }
    return true;
}

bool boo_bphys_sample_grid_offsets(const BooBakedPhysicsHandle* handle,
                                   const char* name,
                                   float time,
                                   float* out_offsets,
                                   uint32_t float_count)
{
    if (!handle || !name || !out_offsets) {
        return false;
    }
    const boo::BakedGridTrack* grid = handle->physics.findGrid(name);
    if (!grid || float_count < grid->nodes * 3u) {
        return false;
    }
    grid->sample(time, out_offsets);
    sanitizeBuffer(out_offsets, size_t(grid->nodes) * 3u);
    return true;
}

float boo_bphys_wrap_film_time(float film_seconds)
{
    if (!std::isfinite(film_seconds)) {
        return 0.0f;
    }
    if (film_seconds >= kFilmDurationSeconds && film_seconds <= kFilmDurationSeconds + 1e-4f) {
        return kFilmDurationSeconds;
    }
    float wrapped = std::fmod(film_seconds, kFilmDurationSeconds);
    if (wrapped < 0.0f) {
        wrapped += kFilmDurationSeconds;
    }
    return cleanZero(wrapped);
}

bool boo_bphys_eval_parcel_winch(const BooBakedPhysicsHandle* handle,
                                 float film_seconds,
                                 float motion_scale,
                                 float out_case_rows[12],
                                 float out_line_rows[12])
{
    if (!handle || !out_case_rows) {
        return false;
    }
    const boo::BakedTrack* track = handle->physics.find("parcel_case");
    if (!track) {
        return false;
    }

    const float time = boo_bphys_wrap_film_time(film_seconds);
    const float motion = boo::cityFlightMotion(false, motion_scale);
    const boo::ParcelPose parcel = boo::sanctuaryParcelPose(time, motion);

    float caseRows[12]{};
    float lineRows[12]{};
    boo::writeModelTransform(caseRows, parcel.center.data(), parcel.yaw, 0.0f, 0.0f, 1.0f);
    boo::writeModelTransform(lineRows, parcel.lineOrigin.data(), 0.0f, 0.0f, 0.0f, 1.0f);
    lineRows[5] *= parcel.lineLength;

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
            caseRows[row * 4]     = r[row * 3];
            caseRows[row * 4 + 1] = r[row * 3 + 1];
            caseRows[row * 4 + 2] = r[row * 3 + 2];
            caseRows[row * 4 + 3] = centre[row];
        }

        const float latch[3] = {centre[0] + r[1] * 0.26f, centre[1] + r[4] * 0.26f, centre[2] + r[7] * 0.26f};
        const float d[3] = {latch[0] - rest.lineOrigin[0], latch[1] - rest.lineOrigin[1], latch[2] - rest.lineOrigin[2]};
        const float length = std::max(0.018f, std::sqrt(d[0] * d[0] + d[1] * d[1] + d[2] * d[2]));
        const float yAxis[3] = {-d[0] / length, -d[1] / length, -d[2] / length};
        const float ref[3] = {std::abs(yAxis[2]) < 0.9f ? 0.0f : 1.0f, 0.0f, std::abs(yAxis[2]) < 0.9f ? 1.0f : 0.0f};
        float xAxis[3] = {
            yAxis[1] * ref[2] - yAxis[2] * ref[1],
            yAxis[2] * ref[0] - yAxis[0] * ref[2],
            yAxis[0] * ref[1] - yAxis[1] * ref[0]
        };
        const float xl = std::sqrt(xAxis[0] * xAxis[0] + xAxis[1] * xAxis[1] + xAxis[2] * xAxis[2]);
        for (float& c : xAxis) c /= std::max(xl, 1e-6f);
        const float zAxis[3] = {
            xAxis[1] * yAxis[2] - xAxis[2] * yAxis[1],
            xAxis[2] * yAxis[0] - xAxis[0] * yAxis[2],
            xAxis[0] * yAxis[1] - xAxis[1] * yAxis[0]
        };
        for (int row = 0; row < 3; ++row) {
            lineRows[row * 4]     = xAxis[row];
            lineRows[row * 4 + 1] = yAxis[row] * length;
            lineRows[row * 4 + 2] = zAxis[row];
            lineRows[row * 4 + 3] = rest.lineOrigin[row];
        }
    }

    sanitizeBuffer(caseRows, 12);
    std::memcpy(out_case_rows, caseRows, sizeof(caseRows));
    if (out_line_rows) {
        sanitizeBuffer(lineRows, 12);
        std::memcpy(out_line_rows, lineRows, sizeof(lineRows));
    }
    return true;
}

bool boo_bphys_eval_iris_mechanism(const BooBakedPhysicsHandle* handle,
                                   float opening,
                                   float out_vane_local_rows[48])
{
    if (!handle || !out_vane_local_rows) {
        return false;
    }
    const float clamped = std::clamp(opening, 0.0f, 1.0f);
    for (int k = 0; k < 4; ++k) {
        const boo::BakedTrack* vane = handle->physics.find("iris_vane_" + std::to_string(k));
        if (!vane) {
            return false;
        }
        const boo::BakedPose turn = vane->sample(clamped);
        float r[9];
        quatToMat3(turn.rotation.data(), r);
        float* dst = out_vane_local_rows + k * 12;
        writePivotRotation(r, turn.position.data(), dst);
        sanitizeBuffer(dst, 12);
    }
    return true;
}

bool boo_bphys_eval_iris_world(const BooBakedPhysicsHandle* handle,
                               float film_seconds,
                               float mood_iris_angle,
                               float out_vane_world_rows[48])
{
    if (!handle || !out_vane_world_rows) {
        return false;
    }
    float localAll[48]{};
    if (!boo_bphys_eval_iris_mechanism(handle, mood_iris_angle, localAll)) {
        return false;
    }
    const float time = boo_bphys_wrap_film_time(film_seconds);
    const float iris = std::clamp(mood_iris_angle, 0.0f, 1.0f);
    const float pos[3] = {0.0f, 5.75f, 5.50f};
    const float scale = 0.96f + 0.08f * iris;
    for (int k = 0; k < 4; ++k) {
        const float dir = (k & 1) ? -1.0f : 1.0f;
        const float roll = dir * (0.04f * std::sin(time * 0.32f));
        const float yaw = 0.018f * std::sin(time * 0.4f + static_cast<float>(k));
        float baseRows[12]{};
        boo::writeModelTransform(baseRows, pos, yaw, 0.0f, roll, scale);
        float* dst = out_vane_world_rows + k * 12;
        composeAffine(baseRows, localAll + k * 12, dst);
        sanitizeBuffer(dst, 12);
    }
    return true;
}

bool boo_bphys_eval_taipei_damper(const BooBakedPhysicsHandle* handle,
                                  float film_seconds,
                                  float motion_scale,
                                  float out_local_rows[12],
                                  float out_world_rows[12])
{
    if (!handle || !out_local_rows) {
        return false;
    }
    const boo::BakedTrack* damper = handle->physics.find("taipei_damper");
    if (!damper) {
        return false;
    }

    const float time = boo_bphys_wrap_film_time(film_seconds);
    const float motion = boo::cityFlightMotion(false, motion_scale);
    const boo::BakedPose swing = damper->sample(time);
    float q[4] = {
        swing.rotation[0] * motion,
        swing.rotation[1] * motion,
        swing.rotation[2] * motion,
        1.0f + (swing.rotation[3] - 1.0f) * motion
    };
    const float n = std::sqrt(q[0] * q[0] + q[1] * q[1] + q[2] * q[2] + q[3] * q[3]);
    for (float& c : q) {
        c /= std::max(n, 1e-9f);
    }

    float r[9];
    quatToMat3(q, r);
    const float pv[3] = {0.0f, kDamperPivotY, 0.0f};
    float localRows[12]{};
    writePivotRotation(r, pv, localRows);
    sanitizeBuffer(localRows, 12);
    std::memcpy(out_local_rows, localRows, sizeof(localRows));

    if (out_world_rows) {
        float scale = 0.080f;
        float pos[3] = {18.5f, 0.0f, 60.0f};
        if (time >= 335.5f) {
            const float care = smoother01((time - 335.5f) / 6.0f);
            scale = 0.080f - 0.016f * care;
            pos[0] = 18.5f + 14.5f * care;
            pos[1] = -9.6f * care;
            pos[2] = 60.0f + 6.0f * care;
        }
        float baseRows[12]{};
        boo::writeModelTransform(baseRows, pos, 0.0f, 0.0f, 0.0f, scale);
        composeAffine(baseRows, localRows, out_world_rows);
        sanitizeBuffer(out_world_rows, 12);
    }
    return true;
}

uint32_t boo_bphys_canopy_node_count(void)
{
    return static_cast<uint32_t>(boo::kCanopyTrackNodes);
}

bool boo_bphys_eval_canopy_cloth(const BooBakedPhysicsHandle* handle,
                                 float film_seconds,
                                 float motion_scale,
                                 bool tensor_solo,
                                 float* out_positions_xyz,
                                 uint32_t float_count,
                                 bool* out_active)
{
    const uint32_t requiredFloats = static_cast<uint32_t>(boo::kCanopyTrackNodes) * 3u;
    if (!handle || !out_positions_xyz || float_count < requiredFloats) {
        return false;
    }
    if (!handle->physics.findGrid(boo::kCanopySpans[0].track)) {
        return false;
    }

    const float time = tensor_solo ? std::max(film_seconds, 0.0f) : boo_bphys_wrap_film_time(film_seconds);
    const float sampleTime = boo::canopyBakeTime(time, tensor_solo);
    const float scale = boo::cityFlightMotion(false, motion_scale);

    const boo::BakedGridTrack* track = nullptr;
    for (const auto& span : boo::kCanopySpans) {
        if (const boo::BakedGridTrack* g = handle->physics.findGrid(span.track);
            g && g->nodes == static_cast<uint32_t>(boo::kCanopyTrackNodes) &&
            sampleTime >= g->firstTime - 0.5f && sampleTime <= g->lastTime() + 0.5f) {
            track = g;
        }
    }

    std::vector<float> offsets(requiredFloats, 0.0f);
    if (track) {
        track->sample(sampleTime, offsets.data());
    }
    if (out_active) {
        *out_active = (track != nullptr);
    }

    size_t idx = 0;
    for (int r = 0; r < boo::kCanopyRibbons; ++r) {
        for (int i = 0; i < boo::kCanopyGridU; ++i) {
            const float u = static_cast<float>(i) / static_cast<float>(boo::kCanopyGridU - 1);
            for (int j = 0; j < boo::kCanopyGridV; ++j) {
                const float v = (static_cast<float>(j) / static_cast<float>(boo::kCanopyGridV - 1)) * 2.0f - 1.0f;
                const auto rest = boo::canopyRibbonPoint(r, u, v);
                out_positions_xyz[idx]     = cleanZero(rest[0] + offsets[idx]     * scale);
                out_positions_xyz[idx + 1] = cleanZero(rest[1] + offsets[idx + 1] * scale);
                out_positions_xyz[idx + 2] = cleanZero(rest[2] + offsets[idx + 2] * scale);
                idx += 3;
            }
        }
    }
    return true;
}

uint32_t boo_bphys_banner_node_count(void)
{
    return static_cast<uint32_t>(boo::kBannerGridNodes);
}

bool boo_bphys_eval_wind_banner(const BooBakedPhysicsHandle* handle,
                                float film_seconds,
                                float motion_scale,
                                float* out_positions_xyz,
                                uint32_t float_count,
                                bool* out_active)
{
    const uint32_t requiredFloats = static_cast<uint32_t>(boo::kBannerGridNodes) * 3u;
    if (!handle || !out_positions_xyz || float_count < requiredFloats) {
        return false;
    }

    const float time = boo_bphys_wrap_film_time(film_seconds);
    const float motion = boo::cityFlightMotion(false, motion_scale);
    const boo::BakedGridTrack* track = handle->physics.findGrid(boo::bannerTrackFor(motion));
    if (!track || track->nodes != static_cast<uint32_t>(boo::kBannerGridNodes)) {
        return false;
    }

    std::vector<float> offsets(requiredFloats, 0.0f);
    track->sample(time, offsets.data());
    if (out_active) {
        *out_active = (time < static_cast<float>(boo::kLastLightEnd));
    }

    size_t idx = 0;
    for (int i = 0; i < boo::kBannerGridU; ++i) {
        const float u = static_cast<float>(i) / static_cast<float>(boo::kBannerGridU - 1);
        for (int j = 0; j < boo::kBannerGridV; ++j) {
            const float v = static_cast<float>(j) / static_cast<float>(boo::kBannerGridV - 1);
            const auto rest = boo::bannerRestPoint(u, v);
            out_positions_xyz[idx]     = cleanZero(rest[0] + offsets[idx]);
            out_positions_xyz[idx + 1] = cleanZero(rest[1] + offsets[idx + 1]);
            out_positions_xyz[idx + 2] = cleanZero(rest[2] + offsets[idx + 2]);
            idx += 3;
        }
    }
    return true;
}
