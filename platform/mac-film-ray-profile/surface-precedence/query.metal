#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal;
using namespace metal::raytracing;

kernel void surfaceQuery(instance_acceleration_structure scene [[buffer(0)]],
                         constant float4* input [[buffer(1)]],
                         device uint4* result [[buffer(2)]]) {
    const ray r(input[0].xyz, input[1].xyz, input[0].w, input[1].w);
    intersection_params params;
    params.set_geometry_cull_mode(geometry_cull_mode::bounding_box);
    intersection_query<instancing, triangle_data> query;
    query.reset(r, scene, 1, params);
    while (query.next()) {}
    const auto kind = query.get_committed_intersection_type();
    result[0] = kind == intersection_type::triangle
        ? uint4(1u, query.get_committed_user_instance_id(), as_type<uint>(query.get_committed_distance()), query.get_committed_primitive_id())
        : uint4(0u);
}
