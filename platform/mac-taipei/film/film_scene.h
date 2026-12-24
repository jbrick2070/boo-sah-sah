#pragma once

#include "../AssetsBridge.h"
#include "film_core.h"

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct BooFilmSceneHandle BooFilmSceneHandle;

typedef struct BooFilmDrawRootConstants {
    float taipei_kit[4];
    uint32_t instance_base;
} BooFilmDrawRootConstants;

_Static_assert(sizeof(BooFilmDrawRootConstants) == 20, "BooFilmDrawRootConstants must be 20 bytes (5 dwords)");

typedef struct BooFilmDrawBatch {
    uint32_t first;
    uint32_t count;
    uint32_t index_count;
    uint32_t mesh_id;
    bool cutout;
    bool two_sided;
    bool media_facade;
    bool primary_glass;
} BooFilmDrawBatch;

// Per-geometry (meshId) facts needed to build one immutable BLAS per submesh.
enum {
    BOO_FILM_GEOMETRY_VERTEX_DEFORMED = 1u, // vertices are rewritten by deform patches (wind banner, canopy cloth)
    BOO_FILM_GEOMETRY_RASTER_ONLY = 2u      // horizon sectors, media facades, wakes, capsules, pods, strobes
};
typedef struct BooFilmGeometryInfo {
    uint32_t index_count;
    uint32_t material;
    uint32_t flags;
} BooFilmGeometryInfo;

typedef struct BooFilmStaticBuffers {
    const void* vertices;          // Boo::BmeshVertex (64 B stride)
    uint32_t vertex_count;
    uint32_t vertex_stride;        // 64
    const uint32_t* indices;       // 4 B stride
    uint32_t index_count;
    const uint32_t* first_indices; // meshFirstIndices (4 B stride)
    uint32_t first_index_count;
    const void* city_lights;       // Boo::CityPracticalLight (48 B stride)
    uint32_t city_light_count;
    uint32_t city_light_stride;    // 48
    const uint32_t* city_light_cells; // kCityLightCellBufferUints (3084 x 4 B)
    uint32_t city_light_cell_count;
    const BooFilmGeometryInfo* geometry; // first_index_count entries, indexed by meshId (appended last: earlier offsets unchanged)
} BooFilmStaticBuffers;

typedef struct BooFilmBakedFrameInputs {
    float parcel_case_rows[12];
    float parcel_line_rows[12];
    float iris_vane_world_rows[48];
    float taipei_damper_world_rows[12];
    const float* wind_banner_xyz;
    uint32_t wind_banner_float_count;
    bool wind_banner_active;
    const float* canopy_cloth_xyz;
    uint32_t canopy_cloth_float_count;
    bool canopy_cloth_active;
} BooFilmBakedFrameInputs;

typedef struct BooFilmDeformPatch {
    uint32_t first_vertex;
    uint32_t vertex_count;
    const void* vertices; // Boo::BmeshVertex[vertex_count] (64 B stride)
} BooFilmDeformPatch;

typedef struct BooFilmFrameView {
    BooFilmSceneConstants scene_constants;
    BooFilmDrawRootConstants draw_constants;
    float film_time;
    float reveal_open01;
    uint32_t deterministic_seed;
    bool is_orbital;
    const void* instances; // boo::film::InstanceData[instance_count] (112 B stride)
    uint32_t instance_count;
    uint32_t instance_stride; // 112
    const BooFilmDrawBatch* batches;
    uint32_t batch_count;
    const BooFilmDrawBatch* glass_batches;
    uint32_t glass_batch_count;
    BooFilmDeformPatch deform_patches[8];
    uint32_t deform_patch_count;
    // Post chain constants (from src/render/m1_taipei_slice.cpp:3919-4020, 4553-4564 & src/render/m1_post.hpp:9-79)
    uint32_t bloom_count;
    uint32_t bloom_widths[6];
    uint32_t bloom_heights[6];
    uint32_t halo_a_mip;
    uint32_t halo_b_mip;
    BooFilmPostConstants bloom_down_constants[6];
    BooFilmPostConstants bloom_up_constants[6];
    BooFilmPostConstants composite_constants;
    // SIREN64 tensor caustics & HLSL live particles constants (from live_accelerators.cpp:2301-2308; m1_taipei_slice.cpp:3829-3917, 4388-4489)
    float siren_params[4];
    BooFilmM1SceneConstants particle_scene_constants;
    BooFilmRotorWashConstants rotor_wash_constants;
    uint32_t particle_dispatch_count;
    uint32_t particle_draw_instances;
    bool particle_draw_active;
    // Offscreen city rows (appended last: earlier offsets unchanged). Only the ray-only fields (ray_only_row_count,
    // ray_only_rows, ray_only_placements, city_ray_only_placement_count) are zero/null unless the ray-only variant of
    // prepare_frame was asked for; those table rows have no entry in `batches` or `glass_batches`. The ordinary placement
    // statistics (city_placement_count, city_visible_placement_count) are filled on the raster path too.
    uint32_t ray_only_row_count;
    const uint32_t* ray_only_rows;       // table row IDs, ascending
    const uint32_t* ray_only_placements; // city placement index behind each ray-only row
    uint32_t city_placement_count;       // placements in the active kit (before any culling)
    uint32_t city_visible_placement_count;
    uint32_t city_ray_only_placement_count;
    // Optional original-order depth + color list including primary glass.
    // The ordinary and snapshot lists above remain valid until TLAS preflight.
    const BooFilmDrawBatch* primary_batches;
    uint32_t primary_batch_count;
    // Optional temporal correspondence. One (meshId, actor) key per instance,
    // including ray-only rows. Borrowed until the next frame evaluation.
    uint32_t motion_shot;
    const uint64_t* motion_keys;
    // The exact 48 kHz sample this frame shows. film_time is a float, too coarse to tell two samples apart after 256 s.
    int64_t film_sample;
} BooFilmFrameView;

// Expected mesh order (8 committed .bmesh assets verified by AssetCatalog in Assets.swift):
//   0: shanghai_trestle
//   1: shenzhen_evtol
//   2: taipei_101_hero
//   3: taipei_basin_relief
//   4: glass_orchid_hero
//   5: enamel_cathedral
//   6: microbial_sanctuary
//   7: dawn_alcove
// Live-playback controls. A null pointer means the reference defaults (full motion, flashes allowed, no audio drive).
typedef struct BooFilmLiveControls {
    bool reduced_flash;
    float motion_scale;   // 0.35 when reduced motion is on, else 1
    float audio_low;      // measured band state in [0,1] (already smoothed by the live follower)
    float audio_mid;
    float audio_high;
    float audio_beat;
    float audio_level;
#ifdef BOO_FILM_DIRECTOR
    bool use_director;
    float director[5];
#endif
} BooFilmLiveControls;

#ifdef BOO_FILM_DIRECTOR
typedef struct BooDirector BooDirector;
BooDirector* boo_director_create(void);
bool boo_director_eligible(double seconds);
void boo_director_destroy(BooDirector* handle);
// Uses the same feature builder and persistent baseline as Windows.
bool boo_director_input(BooDirector* handle, double seconds, uint32_t edition, uint64_t seed,
                        bool reset, double dt, float envelope, float features[16], uint32_t* category);
#endif

BooFilmSceneHandle* boo_film_scene_create(
    const BooBmeshView* meshes,
    uint32_t mesh_count,
    bool include_facade_geometry,
    BooFilmStaticBuffers* out_buffers,
    char* error_buf,
    size_t error_buf_size);

// Diagnostic only: a short human-readable origin of `mesh_id` (source group, index, kit, material, first index).
// Returns the length written (0 for an unknown id). `out` is always NUL-terminated when `out_size` > 0.
size_t boo_film_scene_geometry_origin(const BooFilmSceneHandle* handle, uint32_t mesh_id, char* out, size_t out_size);

void boo_film_scene_destroy(BooFilmSceneHandle* handle);

// Defaults off. Does not change the 112-byte GPU instance layout.
void boo_film_scene_set_motion(BooFilmSceneHandle* handle, bool enabled);

float boo_film_evaluate_mood_iris(
    double film_seconds,
    uint32_t edition,
    uint64_t seed);

bool boo_film_scene_prepare_frame(
    BooFilmSceneHandle* handle,
    double film_seconds,
    uint32_t width,
    uint32_t height,
    uint32_t edition,
    uint64_t seed,
    bool include_glass,
    bool include_facade,
    const BooFilmBakedFrameInputs* baked_inputs,
    BooFilmFrameView* out_frame);

// Same evaluation, plus the explicit opt-in expansion: city placements within 256 scene units of the frustum
// but outside it are written as table rows with no draw batch (ray scene only).
bool boo_film_scene_prepare_frame_rays(
    BooFilmSceneHandle* handle,
    double film_seconds,
    uint32_t width,
    uint32_t height,
    uint32_t edition,
    uint64_t seed,
    bool include_glass,
    bool include_facade,
    bool include_ray_only,
    const BooFilmBakedFrameInputs* baked_inputs,
    BooFilmFrameView* out_frame);

// Same as boo_film_scene_prepare_frame_rays with live controls (nullptr = reference defaults).
bool boo_film_scene_prepare_frame_live(
    BooFilmSceneHandle* handle,
    double film_seconds,
    uint32_t width,
    uint32_t height,
    uint32_t edition,
    uint64_t seed,
    bool include_glass,
    bool include_facade,
    bool include_ray_only,
    const BooFilmBakedFrameInputs* baked_inputs,
    const BooFilmLiveControls* live,
    bool request_primary_glass,
    BooFilmFrameView* out_frame);

float boo_film_evaluate_mood_iris_live(
    double film_seconds,
    uint32_t edition,
    uint64_t seed,
    const BooFilmLiveControls* live);

#ifdef __cplusplus
} // extern "C"
#endif
