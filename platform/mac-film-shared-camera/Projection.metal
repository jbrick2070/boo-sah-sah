#include <metal_stdlib>
using namespace metal;
float4 project(float3 p,constant float4* c) {
    float3 d=p-c[0].xyz;float fy=1.0f/tan(c[0].w*.5f);float z=dot(d,c[3].xyz);
    return float4(dot(d,c[1].xyz)*fy/c[1].w,dot(d,c[2].xyz)*fy,(z-.1f)*(3200.0f/3199.9f),z);
}
kernel void cameraProjection(const device float4* points [[buffer(0)]],constant float4* shared [[buffer(1)]],
    constant float4* sourceScene [[buffer(2)]],device float4* out [[buffer(3)]],uint id [[thread_position_in_grid]]) {
    out[id*2]=project(points[id].xyz,shared);
    out[id*2+1]=project(points[id].xyz,sourceScene);
}
