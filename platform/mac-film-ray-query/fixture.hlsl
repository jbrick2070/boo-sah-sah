// Original routines and scene declarations come directly from the production shader.
#include "m2_mesh.hlsl"
struct InputRay { float4 originAndMaxT; float4 direction; };
StructuredBuffer<InputRay> inputRays : register(t0,space2);
RWStructuredBuffer<float> observed : register(u0,space2);
[numthreads(64,1,1)]
void CSAmbient(uint3 tid:SV_DispatchThreadID) {
    InputRay ray=inputRays[tid.x];
    observed[tid.x]=traceAmbientRay(ray.originAndMaxT.xyz,ray.direction.xyz,ray.originAndMaxT.w);
}
[numthreads(64,1,1)]
void CSShadow(uint3 tid:SV_DispatchThreadID) {
    InputRay ray=inputRays[tid.x];
    observed[tid.x]=traceShadow(ray.originAndMaxT.xyz,ray.direction.xyz,ray.originAndMaxT.w)?1.f:0.f;
}
