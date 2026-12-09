#include <metal_stdlib>
using namespace metal;
#include "SkyTables.metal"
#include "ShenzhenClouds.metal"
// Family full-film Signal Hijack: act 1, daylight 0, city exterior,
// no override and no sanctuary spots. Tensor cloud tint uses neutral 0.5.
float3 shenzhenUnpack(uint v) { return float3(v&511u,(v>>9u)&511u,(v>>18u)&511u)*exp2(float(v>>27u)-24.0f); }
float2 shenzhenBearing(float3 v) { return v.xz*rsqrt(max(dot(v.xz,v.xz),1e-8f)); }
float3 shenzhenSun() {
    float r=-6.5f*(M_PI_F/180.0f);
    return normalize(float3(-.48f*cos(r),.865f*sin(r),.72f*cos(r)));
}
float shenzhenKnotMix(float3 sun) { return saturate(((asin(clamp(sun.y,-1.0f,1.0f))*(180.0f/M_PI_F))+6.5f)/2.0f); }
float3 shenzhenTableSample(constant uint* table,uint a,uint b,float fa,float fe) {
    return mix(mix(shenzhenUnpack(table[a]),shenzhenUnpack(table[a+1]),fa),
               mix(shenzhenUnpack(table[b]),shenzhenUnpack(table[b+1]),fa),fe);
}
float3 shenzhenNightSky(float3 direction) {
    float3 d=normalize(direction),sun=shenzhenSun();float knot=shenzhenKnotMix(sun);
    float ue=sqrt(asin(saturate(d.y))*(2.0f/M_PI_F))*7.0f;
    float azimuth=acos(clamp(dot(shenzhenBearing(d),shenzhenBearing(sun)),-1.0f,1.0f))/M_PI_F;
    float ua=pow(azimuth,1.0f/1.5f)*8.0f;
    uint i=min(uint(ue),6u),j=min(uint(ua),7u);float fe=ue-float(i),fa=ua-float(j);
    uint a=i*9u+j,b=a+9u;
    float3 ray=mix(shenzhenTableSample(shenzhenkSkyRayleigh,a,b,fa,fe),shenzhenTableSample(shenzhenkSkyRayleigh,a+72,b+72,fa,fe),knot);
    float3 mie=mix(shenzhenTableSample(shenzhenkSkyMie,a,b,fa,fe),shenzhenTableSample(shenzhenkSkyMie,a+72,b+72,fa,fe),knot);
    float cg=dot(d,sun),g=.78f;
    float phase=(3.0f/(8.0f*M_PI_F))*((1.0f-g*g)*(1.0f+cg*cg))/((2.0f+g*g)*pow(1.0f+g*g-2.0f*g*cg,1.5f));
    float3 c=ray+mie*phase;
    float3 ambient=mix(float3(.0582f,.08392f,.1746f),float3(.08222f,.1077f,.2147f),knot);
    if(d.y<0) c=mix(c,.5f*ambient+float3(.052f,.032f,.016f),1.0f-smoothstep(-.10f,0.0f,d.y));
    float urban=pow(saturate(1.0f-max(d.y+.04f,0.0f)*3.8f),3.0f);
    float warm=smoothstep(.52f,.99f,dot(d.xz,float2(-.62f,.78f)));
    float cool=smoothstep(.57f,.99f,dot(d.xz,float2(.64f,.77f)));
    float elevation=d.y-.018f,lowHaze=exp2(-95.0f*elevation*elevation);
    return c+float3(.032f,.024f,.016f)*urban+lowHaze*(warm*float3(.136f,.056f,.024f)+cool*float3(.012f,.068f,.084f));
}
struct ShenzhenScene { float4 eyeFov,rightAspect,upTime,forwardReveal,mood; };
struct ShenzhenIn { float2 uv [[user(locn0)]]; };
struct ShenzhenOut { float4 hdr [[color(0)]]; float distance [[color(1)]]; };
fragment ShenzhenOut PSShenzhenSky(ShenzhenIn in [[stage_in]],constant ShenzhenScene& c [[buffer(0)]]) {
    float2 p=in.uv*float2(2,-2)+float2(-1,1);float t=tan(c.eyeFov.w*.5f);
    float3 d=normalize(c.forwardReveal.xyz+c.rightAspect.xyz*(p.x*c.rightAspect.w*t)+c.upTime.xyz*(p.y*t));
    float3 sun=shenzhenSun();float3 sky=shenzhenNightSky(d);
    sky=shenzhenCloudSky(sky,c.eyeFov.xyz,d,sun,c.upTime.w,0,shenzhenKnotMix(sun));
    return {float4(sky,1),3200.0f};
}
struct ShenzhenProbe { float4 directionTime,eye; };
kernel void shenzhenSkyReference(const device ShenzhenProbe* in [[buffer(0)]],device float4* out [[buffer(1)]],uint id [[thread_position_in_grid]]) {
    out[id]=float4(shenzhenNightSky(in[id].directionTime.xyz),1);
}
kernel void shenzhenCloudReference(const device ShenzhenProbe* in [[buffer(0)]],device float4* out [[buffer(1)]],uint id [[thread_position_in_grid]]) {
    float3 sun=shenzhenSun(),d=normalize(in[id].directionTime.xyz);
    out[id]=float4(shenzhenCloudSky(float3(.3f,.4f,.6f),in[id].eye.xyz,d,sun,in[id].directionTime.w,0,shenzhenKnotMix(sun)),1);
}
