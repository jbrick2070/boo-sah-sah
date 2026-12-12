#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct BooBmeshSubmesh {
    uint32_t first_index;
    uint32_t index_count;
    uint32_t material;
    uint32_t part;
    uint32_t first_vertex;
    uint32_t vertex_count;
} BooBmeshSubmesh;

typedef struct BooBmeshView {
    const void* vertices;
    uint32_t vertex_count;
    uint32_t vertex_stride;
    const uint32_t* indices;
    uint32_t index_count;
    const BooBmeshSubmesh* submeshes;
    uint32_t submesh_count;
    float bounds[6];
    uint32_t payload_crc;
} BooBmeshView;

typedef struct BooBmeshHandle BooBmeshHandle;

typedef struct BooBtexMip {
    const void* data;
    uint64_t byte_offset;
    uint64_t byte_size;
    uint32_t row_pitch;
    uint32_t num_rows;
    uint32_t width;
    uint32_t height;
} BooBtexMip;

typedef struct BooBtexView {
    uint32_t dxgi_format;
    uint32_t width;
    uint32_t height;
    uint32_t array_size;
    uint32_t mip_count;
    const void* payload;
    uint64_t payload_size;
    const BooBtexMip* mips; // length == array_size * mip_count (slice * mip_count + mip)
    uint32_t total_subresources;
} BooBtexView;

typedef struct BooBtexHandle BooBtexHandle;

BooBmeshHandle* boo_bmesh_load(const char* path, BooBmeshView* out_view, char* error_buf, size_t error_buf_size);
void boo_bmesh_free(BooBmeshHandle* handle);

BooBtexHandle* boo_btex_load(const char* path, BooBtexView* out_view, char* error_buf, size_t error_buf_size);
void boo_btex_free(BooBtexHandle* handle);

#ifdef __cplusplus
}
#endif
