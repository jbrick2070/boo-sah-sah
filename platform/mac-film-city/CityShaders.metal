#include <metal_stdlib>
using namespace metal;
struct CityVertex { float4 positionMaterial, normalPart, uvThicknessRoughness, tangentSign; };
struct CityInstance { float4 row0,row1,row2; };
struct CityCamera { float4 eyeFov,rightAspect,up,forward; };
struct CityOut { float4 position [[position]]; float3 color; };
vertex CityOut cityVertex(uint vertexId [[vertex_id]],uint instanceId [[instance_id]],
                          const device CityVertex* vertices [[buffer(0)]],
                          const device CityInstance* instances [[buffer(1)]],
                          constant CityCamera& camera [[buffer(2)]]) {
    CityVertex v=vertices[vertexId]; CityInstance instance=instances[instanceId];
    float4 p=float4(v.positionMaterial.xyz,1);
    float3 world=float3(dot(instance.row0,p),dot(instance.row1,p),dot(instance.row2,p));
    float3 d=world-camera.eyeFov.xyz; float z=dot(d,camera.forward.xyz), t=tan(camera.eyeFov.w*.5);
    CityOut out;
    out.position=float4(dot(d,camera.rightAspect.xyz)/(t*camera.rightAspect.w),dot(d,camera.up.xyz)/t,(z-.1)*3200.0/3199.9,z);
    float h=fract(v.positionMaterial.w*.173);
    out.color=mix(float3(.12,.23,.31),float3(.73,.47,.24),h);
    return out;
}
fragment float4 cityFragment(CityOut in [[stage_in]]) { return float4(in.color,1); }
kernel void cityTransformReference(const device CityInstance* instances [[buffer(0)]],
                                   device float4* result [[buffer(1)]]) {
    float4 p=float4(.2,.3,.4,1);
    result[0]=float4(dot(instances[0].row0,p),dot(instances[0].row1,p),dot(instances[0].row2,p),1);
}
