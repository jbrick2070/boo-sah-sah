#include <metal_stdlib>
using namespace metal;
#include "SkyTables.metal"
#include "ShanghaiClouds.metal"
// Family film river insert: act 0, zero daylight, raster (froxel fog off).
// The source evaluates sceneTime = filmTime - 36s for these 82–90s shots.
// Neutral 0.5 stands in for the unverified cloud tensor tint.
float3 shanghaiUnpack(uint v) { return float3(v&511u,(v>>9u)&511u,(v>>18u)&511u)*exp2(float(v>>27u)-24.0f); }
float2 shanghaiBearing(float3 v) { return v.xz*rsqrt(max(dot(v.xz,v.xz),1e-8f)); }
float3 shanghaiSun() {
    float r=-6.5f*(M_PI_F/180.0f);
    return normalize(float3(-.92f*cos(r),sin(r),-.38f*cos(r)));
}
float3 shanghaiNightSky(float3 direction) {
    float3 d=normalize(direction),sun=shanghaiSun();
    float ue=sqrt(asin(saturate(d.y))*(2.0f/M_PI_F))*7.0f;
    float azimuth=acos(clamp(dot(shanghaiBearing(d),shanghaiBearing(sun)),-1.0f,1.0f))/M_PI_F;
    float ua=pow(azimuth,1.0f/1.5f)*8.0f;
    uint i=min(uint(ue),6u),j=min(uint(ua),7u);float fe=ue-float(i),fa=ua-float(j);
    uint a=i*9u+j,b=a+9u;
    float3 ray=mix(mix(shanghaiUnpack(shanghaikSkyRayleigh[a]),shanghaiUnpack(shanghaikSkyRayleigh[a+1]),fa),
                   mix(shanghaiUnpack(shanghaikSkyRayleigh[b]),shanghaiUnpack(shanghaikSkyRayleigh[b+1]),fa),fe);
    float3 mie=mix(mix(shanghaiUnpack(shanghaikSkyMie[a]),shanghaiUnpack(shanghaikSkyMie[a+1]),fa),
                   mix(shanghaiUnpack(shanghaikSkyMie[b]),shanghaiUnpack(shanghaikSkyMie[b+1]),fa),fe);
    float cg=dot(d,sun),g=.78f;
    float phase=(3.0f/(8.0f*M_PI_F))*((1.0f-g*g)*(1.0f+cg*cg))/((2.0f+g*g)*pow(1.0f+g*g-2.0f*g*cg,1.5f));
    float3 c=ray+mie*phase;
    // At this night knot the source haze reduces to 0.5 * sky ambient + family lamps.
    if(d.y<0) c=mix(c,.5f*float3(.0582f,.08392f,.1746f)+float3(.052f,.032f,.016f),1.0f-smoothstep(-.10f,0.0f,d.y));
    float urban=pow(saturate(1.0f-max(d.y+.04f,0.0f)*3.8f),3.0f);
    return c+float3(.032f,.024f,.016f)*urban;
}

struct ShanghaiScene { float4 eyeFov,rightAspect,upTime,forwardReveal,mood; };
struct ShanghaiIn { float2 uv [[user(locn0)]]; };
struct ShanghaiOut { float4 hdr [[color(0)]]; float distance [[color(1)]]; };
fragment ShanghaiOut PSShanghaiSky(ShanghaiIn in [[stage_in]],constant ShanghaiScene& c [[buffer(0)]]) {
    float2 p=in.uv*float2(2,-2)+float2(-1,1);float t=tan(c.eyeFov.w*.5f);
    float3 d=normalize(c.forwardReveal.xyz+c.rightAspect.xyz*(p.x*c.rightAspect.w*t)+c.upTime.xyz*(p.y*t));
    float3 sky=shanghaiNightSky(d);
    sky=shanghaiCloudSky(sky,c.eyeFov.xyz,d,shanghaiSun(),c.upTime.w-36.0f,0);
    return {float4(sky,1),3200.0f};
}
struct ShanghaiProbe { float4 directionTime,eye; };
kernel void shanghaiSkyReference(const device ShanghaiProbe* in [[buffer(0)]],device float4* out [[buffer(1)]],uint id [[thread_position_in_grid]]) {
    out[id]=float4(shanghaiNightSky(in[id].directionTime.xyz),1);
}
kernel void shanghaiCloudReference(const device ShanghaiProbe* in [[buffer(0)]],device float4* out [[buffer(1)]],uint id [[thread_position_in_grid]]) {
    float3 d=normalize(in[id].directionTime.xyz);
    out[id]=float4(shanghaiCloudSky(float3(.3f,.4f,.6f),in[id].eye.xyz,d,shanghaiSun(),in[id].directionTime.w-36.0f,0),1);
}
