#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal;
using namespace raytracing;

struct FilmRay { float4 origin; float4 direction; };

kernel void traceOrchid(primitive_acceleration_structure geometry [[buffer(0)]],
                        device const FilmRay* rays [[buffer(1)]],
                        device float* distances [[buffer(2)]], uint i [[thread_position_in_grid]]) {
    ray r;
    r.origin = rays[i].origin.xyz;
    r.direction = rays[i].direction.xyz;
    r.min_distance = 0.001f;
    r.max_distance = 10000.0f;
    intersector<triangle_data> cast;
    cast.assume_geometry_type(geometry_type::triangle);
    auto hit = cast.intersect(r, geometry);
    distances[i] = hit.type == intersection_type::triangle ? hit.distance : -1.0f;
}
