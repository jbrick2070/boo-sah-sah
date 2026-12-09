// Same bounds and mask as the source traceShadow and traceAmbientRay functions.
struct NativeInputRay {float4 originAndMaxT;float4 direction;};
kernel void checkNative(device const NativeInputRay *rays [[buffer(0)]],device float2 *out [[buffer(1)]],
                        instance_acceleration_structure scene [[buffer(2)]], NativeTable alpha [[buffer(3)]],
                        uint i [[thread_position_in_grid]]) {
    auto r=rays[i];NativeIntersector s;s.assume_geometry_type(geometry_type::triangle);s.accept_any_intersection(true);
    auto sh=s.intersect(ray(r.originAndMaxT.xyz,r.direction.xyz,0.016,r.originAndMaxT.w),scene,1u,alpha);
    NativeIntersector a;a.assume_geometry_type(geometry_type::triangle);a.force_opacity(forced_opacity::opaque);
    auto ao=a.intersect(ray(r.originAndMaxT.xyz,r.direction.xyz,0.008,r.originAndMaxT.w),scene,1u);
    out[i]=float2(sh.type==intersection_type::triangle?1.f:0.f,ao.type==intersection_type::triangle?saturate(1.f-ao.distance/r.originAndMaxT.w):0.f);
}
