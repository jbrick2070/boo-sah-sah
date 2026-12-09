#pragma once
#include "boo/api.hpp"
#include "boo/director.hpp"
#include "boo/m1_scene.hpp"
#include <array>
#include <cstddef>
#include <cstdint>
#include <optional>
#include <string>

namespace boo::mac {
// Exact source HLSL Scene cbuffer memory layout; no Metal types or ownership.
struct FilmSceneConstants {
    float eye[3],fov,right[3],aspect,up[3],time,forward[3],reveal;
    uint32_t width,height,act,canonical;
    float day,pulse;
    uint32_t showFlags;
    float moodAccent,moodBloom,moodLight,moodCut;
    uint32_t audioPacked;
    float sunDir[3],sunScale;
    uint32_t accumFrame,interFlags;
    float jitter[2];
    std::array<float,4> courierLamp;
};
static_assert(sizeof(FilmSceneConstants)==160 && offsetof(FilmSceneConstants,showFlags)==88 &&
              offsetof(FilmSceneConstants,audioPacked)==108 && offsetof(FilmSceneConstants,interFlags)==132 &&
              offsetof(FilmSceneConstants,courierLamp)==144);

// Features omitted from the result; their shader flags and values remain off.
enum SceneOmission : uint32_t {
    SceneAdvancedLighting = 1u<<0, // practicals, wetness, aniso, LUTs, local probes, media
    SceneRayAndFog = 1u<<1,       // RT/PT, denoising, ray reconstruction, froxel fog
    SceneTemporal = 1u<<2,        // jitter, accumulation and motion history
    SceneCourierLamp = 1u<<3      // set only if caller has the original evaluated lamp
};
struct FilmSceneOptions {
    uint32_t width=0,height=0;
    bool canonical=true;
    bool integratedTensorSubstitute=false;
    std::optional<std::array<float,4>> courierLamp;
};
struct FilmSceneResult { FilmSceneConstants constants{}; uint32_t omissions=0; bool river=false; bool orbital=false; };

// Atomic: nonfinite mood rejects without mutating frame. Call only with a
// current, cue-valid director result; timeline/seek checks are the caller's.
bool applyDirectorMood(FrameContext& frame,const DirectorMoodState& mood) noexcept;
// FullFilm360s only. Fails closed on unsupported interactive controls or invalid
// inputs and resets out. Caller supplies the correctly evaluated source camera.
bool buildFilmSceneConstants(const FrameContext& frame,const M1CameraState& camera,
                             const FilmSceneOptions& options,FilmSceneResult& out,std::string& error);
}
