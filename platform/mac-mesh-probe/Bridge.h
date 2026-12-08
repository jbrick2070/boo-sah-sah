#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
void* filmProbeLoadMesh(const char* path);
void filmProbeFreeMesh(void* mesh);
const void* filmProbeVertices(void* mesh);
const void* filmProbeIndices(void* mesh);
uint32_t filmProbeVertexCount(void* mesh);
uint32_t filmProbeIndexCount(void* mesh);
uint32_t filmProbeCrc(void* mesh);
// Eight float4 rows: authored model transform (3), camera eye/FOV,
// camera right/aspect, up, forward, and a reserved row.
void filmProbeUniforms(float seconds, float aspect, float* rows);
#ifdef __cplusplus
}
#endif
