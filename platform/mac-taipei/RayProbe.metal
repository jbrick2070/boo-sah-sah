#include <metal_stdlib>
#include <metal_raytracing>

using namespace metal;
using namespace raytracing;

kernel void verifyTaipeiRayTracing(primitive_acceleration_structure geometry [[buffer(0)]],
                                  device float* distances [[buffer(1)]],
                                  uint rayIndex [[thread_position_in_grid]])
{
    ray probe;
    probe.origin = float3(rayIndex == 0 ? 0.0f : 3.0f, 0.0f, 0.0f);
    probe.direction = float3(0.0f, 0.0f, 1.0f);
    probe.min_distance = 0.001f;
    probe.max_distance = 10.0f;

    intersector<triangle_data> cast;
    cast.assume_geometry_type(geometry_type::triangle);
    auto hit = cast.intersect(probe, geometry);
    distances[rayIndex] = hit.type == intersection_type::triangle ? hit.distance : -1.0f;
}
