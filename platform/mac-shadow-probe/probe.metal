#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal;
using namespace raytracing;

struct Vertex { float4 position; float4 normalMaterial; };
struct CameraRay { float4 origin; float4 direction; };
struct PixelInfo { float distance; uint kind; uint shadow; uint primitive; };
struct Params { uint width, height, shadows, pad; float4 light; };

kernel void renderShadow(primitive_acceleration_structure geometry [[buffer(0)]],
                         device const Vertex* vertices [[buffer(1)]],
                         device const uint* indices [[buffer(2)]],
                         device const CameraRay* rays [[buffer(3)]],
                         device PixelInfo* info [[buffer(4)]],
                         constant Params& params [[buffer(5)]],
                         texture2d<float,access::write> output [[texture(0)]],
                         uint i [[thread_position_in_grid]]) {
    if (i >= params.width * params.height) return;
    ray primary;
    primary.origin = rays[i].origin.xyz;
    primary.direction = rays[i].direction.xyz;
    primary.min_distance = 0.001f;
    primary.max_distance = 10000.0f;
    intersector<triangle_data> cast;
    cast.assume_geometry_type(geometry_type::triangle);
    auto hit = cast.intersect(primary, geometry);
    float distance = hit.type == intersection_type::triangle ? hit.distance : 10000.0f;
    uint kind = hit.type == intersection_type::triangle ? 1u : 0u;
    // This neutral receiver is diagnostic, not the authored ground material.
    if (primary.direction.y < -0.00001f) {
        float ground = (2.64f - primary.origin.y) / primary.direction.y;
        if (ground > 0.001f && ground < distance) { distance = ground; kind = 2u; }
    }
    float3 color = float3(0.025f,0.035f,0.060f);
    uint shadow = 0;
    if (kind != 0) {
        float3 point = primary.origin + primary.direction * distance;
        float3 normal = float3(0,1,0), tint = float3(0.32f,0.36f,0.40f);
        if (kind == 1) {
            uint base = hit.primitive_id * 3u;
            Vertex a = vertices[indices[base]], b = vertices[indices[base+1]], c = vertices[indices[base+2]];
            float2 uv = hit.triangle_barycentric_coord;
            normal = normalize(a.normalMaterial.xyz * (1.f-uv.x-uv.y) + b.normalMaterial.xyz * uv.x + c.normalMaterial.xyz * uv.y);
            if (dot(normal,primary.direction) > 0.f) normal = -normal;
            float material = a.normalMaterial.w;
            tint = mix(float3(0.11f,0.36f,0.45f),float3(0.83f,0.35f,0.64f),fract(material*0.37f));
        }
        if (params.shadows) {
            ray visibility;
            visibility.origin = point + params.light.xyz * 0.002f;
            visibility.direction = params.light.xyz;
            visibility.min_distance = 0.001f;
            visibility.max_distance = 10000.0f;
            auto obstruction = cast.intersect(visibility, geometry);
            shadow = obstruction.type == intersection_type::triangle ? 1u : 0u;
        }
        float light = max(dot(normal,params.light.xyz),0.f);
        float direct = light * ((params.shadows && shadow) ? 0.0f : 1.0f);
        color = tint * (0.22f + 0.78f*direct);
    }
    info[i] = PixelInfo{kind ? distance : -1.f,kind,shadow,kind==1 ? hit.primitive_id : 0u};
    output.write(float4(color,1.f),uint2(i % params.width,i / params.width));
}
