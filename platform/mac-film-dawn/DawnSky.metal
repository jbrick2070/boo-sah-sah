#include <metal_stdlib>
using namespace metal;
#include "DawnClouds.metal"

// The dawn branch of skyImpl in assets/shaders/m2_mesh.hlsl. Scene fog,
// cloud shadows, and the tensorField cloud tint are not yet ported.
float3 dawnClearSky(float3 direction, float time) {
    float3 d=normalize(direction);
    float dawn=smoothstep(336.0f,346.0f,time);
    float3 sun=normalize(float3(0.80f,0.34f,-0.49f));
    float horizon=pow(saturate(1.0f-max(d.y,0.0f)),2.35f);
    float sunDot=saturate(dot(d,sun));
    float3 zenith=mix(float3(.025f,.048f,.110f),float3(.54f,.66f,.86f),dawn);
    float3 warm=mix(float3(.08f,.13f,.22f),float3(2.15f,1.68f,1.24f),dawn);
    float3 cool=mix(float3(.05f,.09f,.16f),float3(1.28f,1.22f,1.26f),dawn);
    float azimuth=saturate(dot(normalize(d.xz+float2(1e-5f)),normalize(sun.xz)));
    float3 sky=mix(zenith,mix(cool,warm,pow(azimuth,1.20f)),horizon);
    float3 mist=mix(float3(.05f,.08f,.14f),float3(1.26f,1.14f,1.04f),dawn);
    sky=mix(sky,mist,saturate(-d.y*5.0f));
    float glow=pow(sunDot,12.0f)*.62f*dawn;
    float disc=pow(sunDot,260.0f)*6.0f*dawn;
    return sky+float3(1.0f,.76f,.52f)*(disc+glow);
}
float2 dawnEquirectUv(float3 d) {
    d=normalize(d);
    return float2(atan2(d.x,d.z)/(2.0f*M_PI_F)+.5f,acos(clamp(d.y,-1.0f,1.0f))/M_PI_F);
}
float3 dawnSkyWithEnvironment(float3 direction,float time,texture2d_array<float> env,sampler equi) {
    float3 d=normalize(direction); float dawn=smoothstep(336.0f,346.0f,time);
    float mask=smoothstep(.14f,.52f,d.x)*(1.0f-smoothstep(.16f,.48f,d.y))*smoothstep(-.14f,-.01f,d.y)*dawn;
    float3 clear=dawnClearSky(d,time);
    // The source blends the HDRI into clearDawn before adding the sun. Remove
    // and restore the solar contribution so it is never faded by the HDRI.
    float sunDot=saturate(dot(d,normalize(float3(.80f,.34f,-.49f))));
    float3 sun=float3(1,.76f,.52f)*(pow(sunDot,12.0f)*.62f+pow(sunDot,260.0f)*6.0f)*dawn;
    if (mask>.001f) clear=mix(clear-sun,env.sample(equi,dawnEquirectUv(d),2,level(0)).rgb*1.88f,mask*.78f)+sun;
    return clear;
}
struct DawnScene { float4 eyeFov, rightAspect, upTime, forward, options; };
struct DawnIn { float2 uv [[user(locn0)]]; };
struct DawnOut { float4 hdr [[color(0)]]; float distance [[color(1)]]; };
fragment DawnOut PSDawnSky(DawnIn in [[stage_in]],constant DawnScene& c [[buffer(0)]],texture2d_array<float> env [[texture(0)]],sampler equi [[sampler(0)]]) {
    float2 p=in.uv*float2(2,-2)+float2(-1,1);
    float t=tan(c.eyeFov.w*.5f);
    float3 d=normalize(c.forward.xyz+c.rightAspect.xyz*(p.x*c.rightAspect.w*t)+c.upTime.xyz*(p.y*t));
    float day=smoothstep(336.0f,346.0f,c.upTime.w);
    float mask=smoothstep(.14f,.52f,d.x)*(1.0f-smoothstep(.16f,.48f,d.y))*smoothstep(-.14f,-.01f,d.y)*day;
    float3 sky=dawnSkyWithEnvironment(d,c.upTime.w,env,equi);
    if (c.options.x>0.5f) sky=dawnCloudSky(sky,c.eyeFov.xyz,d,normalize(float3(.80f,.34f,-.49f)),c.upTime.w,mask);
    DawnOut out; out.hdr=float4(sky,1); out.distance=3200.0f; return out;
}
struct DawnProbe { float4 directionTime; };
kernel void dawnReference(const device DawnProbe* probes [[buffer(0)]], device float4* result [[buffer(1)]],uint id [[thread_position_in_grid]]) {
    result[id]=float4(dawnClearSky(probes[id].directionTime.xyz,probes[id].directionTime.w),1);
}

kernel void dawnEnvironmentReference(const device DawnProbe* probes [[buffer(0)]],device float4* result [[buffer(1)]],
       texture2d_array<float> env [[texture(0)]],sampler equi [[sampler(0)]],uint id [[thread_position_in_grid]]) {
    result[id]=float4(dawnSkyWithEnvironment(probes[id].directionTime.xyz,probes[id].directionTime.w,env,equi),1);
}

kernel void dawnCloudReference(const device DawnProbe* probes [[buffer(0)]],device float4* output [[buffer(1)]],uint id [[thread_position_in_grid]]) {
    float3 d=normalize(probes[id].directionTime.xyz);
    float3 sky=float3(.3f,.4f,.6f);
    output[id]=float4(dawnCloudSky(sky,float3(.2f,4.3f,5.0f),d,normalize(float3(.80f,.34f,-.49f)),probes[id].directionTime.w,0.0f),1);
}
kernel void dawnCloudNoiseReference(const device float2* points [[buffer(0)]],device float4* output [[buffer(1)]],uint id [[thread_position_in_grid]]) {
    output[id]=float4(dawnCloudNoise(points[id]),1);
}
kernel void dawnCloudPanoramaReference(const device DawnProbe* probes [[buffer(0)]],device float4* output [[buffer(1)]],uint id [[thread_position_in_grid]]) {
    float3 d=normalize(probes[id].directionTime.xyz);
    output[id]=float4(dawnCloudSky(float3(.3f,.4f,.6f),float3(.2f,4.3f,5.0f),d,
        normalize(float3(.80f,.34f,-.49f)),probes[id].directionTime.w,1.0f),1);
}
