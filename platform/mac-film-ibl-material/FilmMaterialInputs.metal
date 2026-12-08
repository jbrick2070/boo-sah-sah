#include <metal_stdlib>
using namespace metal;
float3 sourceNorm(float3 x) { return x*rsqrt(max(dot(x,x),1e-10f)); }
// Inputs are sampled values AFTER any source streetFurniture / citySkyFinish
// modifications; later wetness and procedural normal edits are not included.
struct SurfaceInput { float4 geometricNormal,tangent,normalSample,base,orm; float distance; uint material,front,aircraft,districtFacade,citySkyFinish,padding[2]; };
struct SurfaceOutput { float4 normal,base,orm; };
SurfaceOutput filmEvaluateSourceSurface(SurfaceInput s) {
    float3 geom=sourceNorm(s.front ? s.geometricNormal.xyz : -s.geometricNormal.xyz);
    float3 projected=s.tangent.xyz-geom*dot(geom,s.tangent.xyz); float len2=dot(projected,projected);
    float3 T=len2>1e-8f ? projected*rsqrt(len2) : sourceNorm(abs(geom.y)<.99f ? cross(float3(0,1,0),geom) : cross(float3(1,0,0),geom));
    float sign=(s.front?1.f:-1.f)*(s.tangent.w>=0.f?1.f:-1.f); float3 B=cross(geom,T)*sign;
    float2 xy=s.citySkyFinish ? float2(0) : s.normalSample.xy*2.f-1.f;
    float fade=1.f/(1.f+s.distance*.016f);
    if(s.material==34u || s.material==40u) fade*=.03f;
    if(s.aircraft && (s.material==11u || s.material==18u)) fade*=.18f;
    if(s.districtFacade) fade*=.04f;
    xy*=fade; float z=sqrt(saturate(1.f-dot(xy,xy)));
    float3 normal=sourceNorm(T*xy.x+B*xy.y+geom*z);
    return {float4(normal,0),s.base,float4(s.orm.x,clamp(s.orm.y,.020f,.98f),saturate(s.orm.z),s.orm.w)};
}
kernel void filmSourceMaterialInputs(device const SurfaceInput* inputs [[buffer(0)]],device SurfaceOutput* outputs [[buffer(1)]],uint id [[thread_position_in_grid]]) {
    outputs[id]=filmEvaluateSourceSurface(inputs[id]);
}
