#include "boo/m1_scene.hpp"
#include "camera.h"
#include "cue_seed.hpp"

#include <simd/simd.h>

float taipeiCamera(float seconds, float aspect, float* constants)
{
    const auto sample = static_cast<int64_t>(seconds * static_cast<double>(TaipeiSampleRate));
    const auto camera = boo::evaluateShowCamera(boo::ShowVisualMode::FullFilm360s, sample, TaipeiSampleRate, 0.5f, false);
    const simd_float3 eye{camera.eye[0], camera.eye[1], camera.eye[2]};
    const simd_float3 target{camera.target[0], camera.target[1], camera.target[2]};
    const simd_float3 forward = simd_normalize(target - eye);
    const simd_float3 right = simd_normalize(simd_cross(simd_make_float3(0, 1, 0), forward));
    const simd_float3 up = simd_cross(forward, right);
    const simd_float4 rows[] = {
        {eye.x, eye.y, eye.z, camera.fovYRadians},
        {right.x, right.y, right.z, aspect},
        {up.x, up.y, up.z, seconds},
        {forward.x, forward.y, forward.z, camera.revealOpen01},
        {},
        {camera.emissivePulse, 0, 0, 0},
        {},
    };
    static_assert(sizeof(rows) == TaipeiSceneWordCount * sizeof(float));
    __builtin_memcpy(constants, rows, sizeof(rows));
    return camera.revealOpen01;
}

uint32_t taipeiCueSeed(float seconds)
{
    // Scene IDs and base seed from assets/cues/m1_taipei_60s.json.
    constexpr std::string_view scenes[] = {
        "taipei_rain_corridor", "enamel_monolith_ascent", "glass_orchid_opening_reveal"
    };
    const auto scene = seconds < 20.0f ? 0u : (seconds < 40.0f ? 1u : 2u);
    return static_cast<uint32_t>(boo::mixDeterministicSeed(266203u, scenes[scene], scene));
}
