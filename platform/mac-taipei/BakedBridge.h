#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct BooBakedPhysicsHandle BooBakedPhysicsHandle;

typedef struct BooBakedTrackInfo {
    const char* name;
    float first_time;
    float last_time;
    float key_rate;
    uint32_t key_count;
} BooBakedTrackInfo;

typedef struct BooBakedGridInfo {
    const char* name;
    float first_time;
    float last_time;
    float key_rate;
    float offset_scale;
    uint32_t node_count;
    uint32_t key_count;
} BooBakedGridInfo;

BooBakedPhysicsHandle* boo_bphys_load(const char* path, char* error_buf, size_t error_buf_size);
void boo_bphys_free(BooBakedPhysicsHandle* handle);

uint32_t boo_bphys_track_count(const BooBakedPhysicsHandle* handle);
bool boo_bphys_track_info(const BooBakedPhysicsHandle* handle, uint32_t index, BooBakedTrackInfo* out_info);

uint32_t boo_bphys_grid_count(const BooBakedPhysicsHandle* handle);
bool boo_bphys_grid_info(const BooBakedPhysicsHandle* handle, uint32_t index, BooBakedGridInfo* out_info);

bool boo_bphys_sample_track(const BooBakedPhysicsHandle* handle,
                            const char* name,
                            float time,
                            float out_position[3],
                            float out_rotation[4]);

bool boo_bphys_sample_grid_offsets(const BooBakedPhysicsHandle* handle,
                                   const char* name,
                                   float time,
                                   float* out_offsets,
                                   uint32_t float_count);

float boo_bphys_wrap_film_time(float film_seconds);

// Evaluates parcel_winch.bphys ("parcel_case") + authored sanctuaryParcelPose fallback/line transform.
bool boo_bphys_eval_parcel_winch(const BooBakedPhysicsHandle* handle,
                                 float film_seconds,
                                 float motion_scale,
                                 float out_case_rows[12],
                                 float out_line_rows[12]);

// Evaluates iris_mechanism.bphys ("iris_vane_0..3") local pivot transforms T(pv)*R*T(-pv) for opening in [0, 1].
bool boo_bphys_eval_iris_mechanism(const BooBakedPhysicsHandle* handle,
                                   float opening,
                                   float out_vane_local_rows[48]);

// Evaluates iris_mechanism.bphys composed with the sanctuary iris base model transform at film_seconds.
bool boo_bphys_eval_iris_world(const BooBakedPhysicsHandle* handle,
                               float film_seconds,
                               float mood_iris_angle,
                               float out_vane_world_rows[48]);

// Evaluates taipei_damper.bphys pendulum swing about kDamperPivotY (local kit-2 rows and FullFilm360s world rows).
bool boo_bphys_eval_taipei_damper(const BooBakedPhysicsHandle* handle,
                                  float film_seconds,
                                  float motion_scale,
                                  float out_local_rows[12],
                                  float out_world_rows[12]);

uint32_t boo_bphys_canopy_node_count(void);
bool boo_bphys_eval_canopy_cloth(const BooBakedPhysicsHandle* handle,
                                 float film_seconds,
                                 float motion_scale,
                                 bool tensor_solo,
                                 float* out_positions_xyz,
                                 uint32_t float_count,
                                 bool* out_active);

uint32_t boo_bphys_banner_node_count(void);
bool boo_bphys_eval_wind_banner(const BooBakedPhysicsHandle* handle,
                                float film_seconds,
                                float motion_scale,
                                float* out_positions_xyz,
                                uint32_t float_count,
                                bool* out_active);

#ifdef __cplusplus
}
#endif
