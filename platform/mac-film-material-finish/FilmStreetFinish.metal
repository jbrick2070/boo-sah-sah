#include <metal_stdlib>
using namespace metal;
#pragma clang fp contract(off)
struct StreetInput { float4 base,orm; float localY; uint part,material,seed; };
struct StreetOutput { float4 base,orm; float hashValue; uint glows,padding0,padding1; };
float streetHash(float2 p) {
    float3 p3=fract(float3(p.x,p.y,p.x)*float3(.1031f,.1030f,.0973f));
    // Explicit scalar sum plus disabled contraction makes this discontinuous
    // hash stable against the matching CPU reference on this device. Compare
    // against Direct3D before claiming cross-platform seed identity.
    float d=p3.x*(p3.y+33.33f)+p3.y*(p3.z+33.33f)+p3.z*(p3.x+33.33f);
    p3+=d; return fract((p3.x+p3.y)*p3.z);
}
StreetOutput sourceStreetFinish(StreetInput s) {
    float3 base=s.base.rgb; float4 orm=s.orm; bool glows=true; float h=0.f;
    if(s.part>=63u && s.part<=65u) {
        h=streetHash(float2(float(s.seed&4095u)*.137f,7.31f));
        if(s.part==65u && s.material==38u) {base=float3(.15f,.115f,.085f)*(.80f+.40f*h); orm=float4(1.f,.86f,0,0);}
        else if(s.material==10u) {
            if(s.part==63u && s.localY<.30f) {base=float3(.15f,.115f,.085f)*(.80f+.40f*h); orm=float4(1.f,.86f,0,0);}
            else {base*=mix(float3(.66f,.84f,.60f),float3(1.12f,1.04f,.70f),h*h); if(s.part==63u) base*=.70f+.40f*saturate((s.localY-.30f)/.70f);}
        } else if(s.part==63u && s.material==16u && s.localY<.90f) {base=float3(.085f,.09f,.10f); orm=float4(1.f,.40f,.80f,0.f); glows=false;}
    }
    return {float4(base,s.base.a),orm,h,uint(glows),0,0};
}
kernel void filmSourceStreetFinish(device const StreetInput* inputs [[buffer(0)]],device StreetOutput* outputs [[buffer(1)]],uint id [[thread_position_in_grid]]) {outputs[id]=sourceStreetFinish(inputs[id]);}
