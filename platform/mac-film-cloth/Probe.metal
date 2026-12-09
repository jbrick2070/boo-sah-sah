#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal;
using namespace raytracing;

struct Vertex {
    float4 positionMaterial, normalPart, uvThicknessRoughness, tangentSign;
};
struct View {
    float4 origin, right, up, forward;
};
struct RasterVertex {
    float4 clip [[position]];
    float3 normal;
    float distance;
};

vertex RasterVertex clothVertex(uint index [[vertex_id]], device const Vertex* mesh [[buffer(0)]],
                               constant View& view [[buffer(1)]]) {
    const auto item = mesh[index];
    const float3 p = item.positionMaterial.xyz - view.origin.xyz;
    const float depth = dot(p, view.forward.xyz);
    return {float4(dot(p, view.right.xyz) / view.right.w, dot(p, view.up.xyz) / view.up.w,
                   depth / view.forward.w, 1), item.normalPart.xyz, depth};
}

fragment float4 clothFragment(RasterVertex in [[stage_in]]) {
    return float4(normalize(in.normal), in.distance);
}

kernel void traceCloth(primitive_acceleration_structure scene [[buffer(0)]],
                       device const Vertex* mesh [[buffer(1)]], device const uint* indices [[buffer(2)]],
                       constant View& view [[buffer(3)]], texture2d<float, access::write> out [[texture(0)]],
                       uint2 pixel [[thread_position_in_grid]]) {
    const float2 ndc = (float2(pixel) + 0.5f) * (2.0f / float2(out.get_width(), out.get_height())) - 1.0f;
    const float3 origin = view.origin.xyz + ndc.x * view.right.xyz * view.right.w -
                          ndc.y * view.up.xyz * view.up.w;
    intersector<triangle_data> cast;
    cast.force_opacity(forced_opacity::opaque);
    const auto hit = cast.intersect(ray(origin, view.forward.xyz, 0.0f, view.forward.w), scene);
    float4 result = float4(0);
    if (hit.type == intersection_type::triangle) {
        const auto offset = 3 * hit.primitive_id;
        const float2 uv = hit.triangle_barycentric_coord;
        const float3 normal = (1 - uv.x - uv.y) * mesh[indices[offset]].normalPart.xyz +
            uv.x * mesh[indices[offset + 1]].normalPart.xyz + uv.y * mesh[indices[offset + 2]].normalPart.xyz;
        result = float4(normalize(normal), hit.distance);
    }
    out.write(result, pixel);
}
