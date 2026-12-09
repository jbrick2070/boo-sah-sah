#include <metal_stdlib>
using namespace metal;
#include "SkyTables.metal"
#include "SanctuaryClouds.metal"
// 90–245s Family sky source: daylight=0, act 2, non-exterior, no sun
// override. Director inputs default to the source FrameContext values until
// runtime director modulation is integrated; cloud neural tint is neutral.
float3 sanctuaryUnpack(uint v) { return float3(v&511u,(v>>9u)&511u,(v>>18u)&511u)*exp2(float(v>>27u)-24.0f); }
float2 sanctuaryBearing(float3 v) { return v.xz*rsqrt(max(dot(v.xz,v.xz),1e-8f)); }
float3 sanctuarySun() {
    float r=-6.5f*(M_PI_F/180.0f);
    return normalize(float3(-.92f*cos(r),sin(r),-.38f*cos(r)));
}
float3 sanctuaryNightSky(float3 direction) {
    float3 d=normalize(direction),sun=sanctuarySun();
    float ue=sqrt(asin(saturate(d.y))*(2.0f/M_PI_F))*7.0f;
    float azimuth=acos(clamp(dot(sanctuaryBearing(d),sanctuaryBearing(sun)),-1.0f,1.0f))/M_PI_F;
    float ua=pow(azimuth,1.0f/1.5f)*8.0f;
    uint i=min(uint(ue),6u),j=min(uint(ua),7u);float fe=ue-float(i),fa=ua-float(j);
    uint a=i*9u+j,b=a+9u;
    float3 ray=mix(mix(sanctuaryUnpack(sanctuarykSkyRayleigh[a]),sanctuaryUnpack(sanctuarykSkyRayleigh[a+1]),fa),
                   mix(sanctuaryUnpack(sanctuarykSkyRayleigh[b]),sanctuaryUnpack(sanctuarykSkyRayleigh[b+1]),fa),fe);
    float3 mie=mix(mix(sanctuaryUnpack(sanctuarykSkyMie[a]),sanctuaryUnpack(sanctuarykSkyMie[a+1]),fa),
                   mix(sanctuaryUnpack(sanctuarykSkyMie[b]),sanctuaryUnpack(sanctuarykSkyMie[b+1]),fa),fe);
    float cg=dot(d,sun),g=.78f;
    float phase=(3.0f/(8.0f*M_PI_F))*((1.0f-g*g)*(1.0f+cg*cg))/((2.0f+g*g)*pow(1.0f+g*g-2.0f*g*cg,1.5f));
    float3 c=ray+mie*phase;
    // At this night knot the source haze reduces to 0.5 * sky ambient + family lamps.
    if(d.y<0) c=mix(c,.5f*float3(.0582f,.08392f,.1746f)+float3(.052f,.032f,.016f),1.0f-smoothstep(-.10f,0.0f,d.y));
    float urban=pow(saturate(1.0f-max(d.y+.04f,0.0f)*3.8f),3.0f);
    return c+float3(.032f,.024f,.016f)*urban;
}
struct SanctuarySpot { float3 origin,axis,radiance; };
SanctuarySpot sanctuarySpot(float side,float3 mood) {
    // mood.x = light tension, mood.y = bloom, mood.z = spectral shift.
    float3 origin=float3(side*2.9f,8.0f,4.0f);
    float pan=(mood.x-.5f)*5.0f,gel=mood.z*10.0f+mood.y*2.5f;
    float3 target=float3(side*.25f+sin(pan+side*.65f)*2.65f,4.3f+(mood.y-.45f)*2.1f,5.55f+side*.35f);
    float wheel=.5f+.5f*sin(gel+side*1.4f);
    float3 cool=side<0 ? float3(.10f,.80f,1.00f) : float3(.35f,.19f,.85f);
    float3 warm=side<0 ? float3(.96f,.24f,.38f) : float3(1.00f,.53f,.18f);
    return {origin,normalize(target-origin),mix(cool,warm,wheel)*(1.05f+.80f*(mood.y-.5f))};
}
float3 sanctuaryBeam(SanctuarySpot spot,float3 eye,float3 ray,float bloom) {
    float3 from=eye-spot.origin;float dv=dot(ray,spot.axis);
    float t=clamp((dv*dot(from,spot.axis)-dot(from,ray))/max(1.0f-dv*dv,.02f),0.0f,16.0f);
    float3 path=from+t*ray;float along=dot(path,spot.axis),radius=.08f+.17f*max(along,0.0f);
    float3 radial=path-along*spot.axis;
    float core=exp2(-2.0f*dot(radial,radial)/(radius*radius));
    float reach=smoothstep(0.0f,.5f,along)*(1.0f-smoothstep(4.8f,7.0f,along));
    return spot.radiance*core*reach*(.36f+.48f*bloom);
}
float3 sanctuaryHaze(float3 eye,float3 ray,float3 mood) {
    return sanctuaryBeam(sanctuarySpot(-1,mood),eye,ray,mood.y)+sanctuaryBeam(sanctuarySpot(1,mood),eye,ray,mood.y);
}
float3 sanctuaryCueHaze(float3 eye,float3 ray,float3 mood,float time) {
    return (time >= 150.0f && time < 195.0f) ? sanctuaryHaze(eye,ray,mood) : float3(0);
}
struct SanctuaryScene { float4 eyeFov,rightAspect,upTime,forwardReveal,mood; };
struct SanctuaryIn { float2 uv [[user(locn0)]]; };
struct SanctuaryOut { float4 hdr [[color(0)]]; float distance [[color(1)]]; };
fragment SanctuaryOut PSSanctuarySky(SanctuaryIn in [[stage_in]],constant SanctuaryScene& c [[buffer(0)]]) {
    float2 p=in.uv*float2(2,-2)+float2(-1,1);float t=tan(c.eyeFov.w*.5f);
    float3 d=normalize(c.forwardReveal.xyz+c.rightAspect.xyz*(p.x*c.rightAspect.w*t)+c.upTime.xyz*(p.y*t));
    float3 sky=sanctuaryNightSky(d);
    sky=sanctuaryCloudSky(sky,c.eyeFov.xyz,d,sanctuarySun(),c.upTime.w,0);
    // Windows enables the sanctuary spotlights only during this cue.
    sky+=sanctuaryCueHaze(c.eyeFov.xyz,d,c.mood.xyz,c.upTime.w);
    return {float4(sky,1),3200.0f};
}
struct SanctuaryProbe { float4 directionTime,eye; };
kernel void sanctuarySkyReference(const device SanctuaryProbe* in [[buffer(0)]],device float4* out [[buffer(1)]],uint id [[thread_position_in_grid]]) {
    out[id]=float4(sanctuaryNightSky(in[id].directionTime.xyz),1);
}
kernel void sanctuaryHazeReference(const device SanctuaryProbe* in [[buffer(0)]],device float4* out [[buffer(1)]],uint id [[thread_position_in_grid]]) {
    out[id]=float4(sanctuaryHaze(in[id].eye.xyz,normalize(in[id].directionTime.xyz),float3(.5f,.35f,.5f)),1);
}
kernel void sanctuaryCloudReference(const device SanctuaryProbe* in [[buffer(0)]],device float4* out [[buffer(1)]],uint id [[thread_position_in_grid]]) {
    float3 d=normalize(in[id].directionTime.xyz);
    out[id]=float4(sanctuaryCloudSky(float3(.3f,.4f,.6f),in[id].eye.xyz,d,sanctuarySun(),in[id].directionTime.w,0),1);
}

kernel void sanctuaryCueReference(const device SanctuaryProbe* in [[buffer(0)]],device float4* out [[buffer(1)]],uint id [[thread_position_in_grid]]) {
    out[id]=float4(sanctuaryCueHaze(in[id].eye.xyz,normalize(in[id].directionTime.xyz),float3(.5f,.35f,.5f),in[id].directionTime.w),1);
}
