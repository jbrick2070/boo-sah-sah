#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal;
using namespace raytracing;

struct FilmShadowCamera {
    float4 eyeFov, rightAspect, up, forward, lightBias;
    float farDistance;
    uint width, height, padding;
};

kernel void filmShadowMask(primitive_acceleration_structure geometry [[buffer(0)]],
                           constant FilmShadowCamera& camera [[buffer(1)]],
                           texture2d<float,access::read> distance [[texture(0)]],
                           texture2d<float,access::write> mask [[texture(1)]],
                           uint2 pixel [[thread_position_in_grid]]) {
    if (pixel.x>=camera.width || pixel.y>=camera.height) return;
    float depth=distance.read(pixel).r;
    if (!isfinite(depth) || depth<=0.f || depth>=camera.farDistance) {
        mask.write(float4(1.f),pixel); return;
    }
    float2 screen=(float2(pixel)+0.5f)/float2(camera.width,camera.height)*2.f-1.f;
    screen.y=-screen.y;
    float fov=tan(camera.eyeFov.w*.5f);
    float3 direction=normalize(camera.forward.xyz + camera.rightAspect.xyz*(screen.x*camera.rightAspect.w*fov)
                               + camera.up.xyz*(screen.y*fov));
    float3 point=camera.eyeFov.xyz+direction*depth;
    ray visibility;
    visibility.origin=point+camera.lightBias.xyz*camera.lightBias.w;
    visibility.direction=camera.lightBias.xyz;
    visibility.min_distance=.001f;
    visibility.max_distance=10000.f;
    intersector<triangle_data> cast;
    cast.assume_geometry_type(geometry_type::triangle);
    auto hit=cast.intersect(visibility,geometry);
    mask.write(float4(hit.type==intersection_type::triangle ? 0.f : 1.f),pixel);
}
