using NativeIntersector = intersector<triangle_data, instancing, world_space_data>;
using NativeTable = intersection_function_table<triangle_data, instancing, world_space_data>;
struct NativeAlphaArgs {
    device const type_StructuredBuffer_InstanceData *instances [[id(0)]];
    device const type_StructuredBuffer_uint *first [[id(1)]];
    device const type_StructuredBuffer_Vertex *vertices [[id(2)]];
    device const type_StructuredBuffer_uint *indices [[id(3)]];
    texture2d_array<float> albedo [[id(4)]];
    sampler anisoWrap [[id(5)]];
};
[[intersection(triangle, triangle_data, instancing, world_space_data)]]
bool nativeAlpha(uint instance [[user_instance_id]],uint prim [[primitive_id]],float2 bary [[barycentric_coord]],
                 constant NativeAlphaArgs &a [[buffer(0)]]) {
    uint off=a.first->_m0[a.instances->_m0[instance].meshId]+3u*prim;
    float2 uv0=a.vertices->_m0[a.indices->_m0[off]].uv.xy;
    float2 uv1=a.vertices->_m0[a.indices->_m0[off+1u]].uv.xy;
    float2 uv2=a.vertices->_m0[a.indices->_m0[off+2u]].uv.xy;
    float2 uv=(uv0+(uv1-uv0)*bary.x)+(uv2-uv0)*bary.y;
    return a.albedo.sample(a.anisoWrap,uv,min(a.instances->_m0[instance].materialSlice,41u),level(1.0)).w>=0.439999997615814208984375;
}
