#include <metal_stdlib>
#include <metal_raytracing>

using namespace metal;
using namespace raytracing;

// Receiver-geometry ABI fixture. This is geometry only: it reports which authored instance and triangle a ray
// reaches in the TLAS built from the production scene tables. It samples no material, texture or light.
struct ReceiverRay {
    float4 originAndLimit;  // xyz origin, w max distance
    float4 directionAndMask; // xyz direction, w instance mask
};

// Same 112-byte row the raster vertex shader reads as sceneInstances (HLSL StructuredBuffer, stride 112).
struct SceneInstance {
    float4 world[3];
    float4 worldToObject[3];
    uint meshId, materialSlice, buildingSeed, flags;
};

struct ReceiverHit {
    float distance;          // -1 on a miss
    uint instance;           // TLAS user ID == row in the 112-byte sceneInstances table, ~0 on a miss
    uint primitive;          // triangle index inside that instance's submesh range
    uint candidateInstance;  // user ID of the last nonopaque candidate that was committed, ~0 if none
    float u;
    float v;
    uint material;           // sceneInstances[instance].materialSlice, read on the GPU
    uint flags;              // sceneInstances[instance].flags
    uint meshId;             // sceneInstances[instance].meshId
    packed_float3 world;     // hit point rebuilt from meshFirstIndices -> indices -> 64-byte vertices -> world rows
};

kernel void verifyReceiverRays(instance_acceleration_structure scene [[buffer(0)]],
                               device const ReceiverRay *rays [[buffer(1)]],
                               device ReceiverHit *out [[buffer(2)]],
                               device const SceneInstance *sceneInstances [[buffer(3)]],
                               device const uint *meshFirstIndices [[buffer(4)]],
                               device const uint *indices [[buffer(5)]],
                               device const float4 *vertices [[buffer(6)]], // 64-byte stride; position is float4 #0
                               constant uint &instanceRows [[buffer(7)]],   // row count of sceneInstances
                               uint i [[thread_position_in_grid]])
{
    ray r;
    r.origin = rays[i].originAndLimit.xyz;
    r.direction = rays[i].directionAndMask.xyz;
    r.min_distance = 0.00001f;
    r.max_distance = rays[i].originAndLimit.w;

    // Opaque triangles commit automatically. Cutout geometry (flagged nonopaque in its BLAS) surfaces as a
    // candidate, which is what lets the original shadow shader sample alpha. Here every candidate is committed.
    intersection_query<instancing, triangle_data> query(r, scene, uint(rays[i].directionAndMask.w));
    uint candidate = ~0u;
    while (query.next()) {
        if (query.get_candidate_intersection_type() == intersection_type::triangle) {
            candidate = query.get_candidate_user_instance_id();
            query.commit_triangle_intersection();
        }
    }
    ReceiverHit hit = {-1.0f, ~0u, ~0u, candidate, 0.0f, 0.0f, ~0u, ~0u, ~0u, packed_float3(0.0f)};
    if (query.get_committed_intersection_type() == intersection_type::triangle) {
        float2 b = query.get_committed_triangle_barycentric_coord();
        hit.distance = query.get_committed_distance();
        hit.instance = query.get_committed_user_instance_id();
        hit.primitive = query.get_committed_primitive_id();
        hit.u = b.x;
        hit.v = b.y;
        // An out-of-range user ID keeps the sentinel material/flags/meshId (~0u); the host reports it.
        if (hit.instance < instanceRows) {
            SceneInstance inst = sceneInstances[hit.instance];
            uint at = meshFirstIndices[inst.meshId] + 3 * hit.primitive;
            float3 p0 = vertices[4 * indices[at]].xyz;
            float3 p1 = vertices[4 * indices[at + 1]].xyz;
            float3 p2 = vertices[4 * indices[at + 2]].xyz;
            float3 local = p0 * (1.0f - b.x - b.y) + p1 * b.x + p2 * b.y;
            hit.material = inst.materialSlice;
            hit.flags = inst.flags;
            hit.meshId = inst.meshId;
            hit.world = float3(dot(inst.world[0].xyz, local) + inst.world[0].w,
                               dot(inst.world[1].xyz, local) + inst.world[1].w,
                               dot(inst.world[2].xyz, local) + inst.world[2].w);
        }
    }
    out[i] = hit;
}
