#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal;
using namespace raytracing;
struct Instance {
    float4 world[3], inverse[3];
    uint mesh, material, seed, flags;
};
struct Input {
    float4 originAndLimit, directionAndMask;
};
struct Hit {
    float distance;
    uint instance, primitive, material, seed, flags;
    float u, v;
};
kernel void probe(instance_acceleration_structure scene [[buffer(0)]],
                  device const Input *rays [[buffer(1)]], device Hit *out [[buffer(2)]],
                  device const Instance *inst [[buffer(3)]], device const uint *first [[buffer(4)]],
                  device const uint *indices [[buffer(5)]], device const float4 *verts [[buffer(6)]],
                  uint i [[thread_position_in_grid]]) {
    ray r;
    r.origin = rays[i].originAndLimit.xyz;
    r.direction = rays[i].directionAndMask.xyz;
    r.min_distance = 0.00001f;
    r.max_distance = rays[i].originAndLimit.w;
    intersector<triangle_data, instancing> cast;
    cast.force_opacity(forced_opacity::opaque);
    auto h = cast.intersect(r, scene, uint(rays[i].directionAndMask.w));
    Hit v = {-1.f, ~0u, ~0u, ~0u, ~0u, ~0u, 0, 0};
    if (h.type == intersection_type::triangle) {
        uint id = h.user_instance_id;
        auto p = inst[id];
        uint off = first[p.mesh] + 3 * h.primitive_id;
        float2 b = h.triangle_barycentric_coord;
        float2 uv = verts[4 * indices[off] + 2].xy * (1 - b.x - b.y) +
                    verts[4 * indices[off + 1] + 2].xy * b.x + verts[4 * indices[off + 2] + 2].xy * b.y;
        v = Hit{h.distance, id, h.primitive_id, p.material, p.seed, p.flags, uv.x, uv.y};
    }
    out[i] = v;
}
