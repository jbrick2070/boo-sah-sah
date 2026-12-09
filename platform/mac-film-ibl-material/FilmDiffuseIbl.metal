#include <metal_stdlib>
using namespace metal;
#include "FilmSky.metal"
#include "FilmMaterialInputs.metal"
#include "../mac-film-material-finish/FilmSkyFinish.metal"
#include "../mac-film-material-finish/FilmStreetFinish.metal"

// Inputs represent already-evaluated source material and sky-knot values.
// No assumption is made that the unfinished film renderer computes them yet.
struct FilmIblMaterialInput {
    float4 normal, base, stageTrim, tracedBathGi;
    float4 skyUp, skyAway, skySunward, skyGrade, sunDirection;
    float4 controls; // x=metallic, y=texAO, z=rtContactAO, w=night amount
    float4 ramps; // x=timeRamp(336,345), y=timeRamp(336.5,346), z=ndotv
    uint material, insideBath, dawnFinale, sunOverride, tracedBath, alternatePalette, padding0, padding1;
};
struct FilmIblMaterialOutput { float4 irradiance, response, diffuse, f0; };
// Prepare the actual source sky fields for the subsequent diffuse kernel;
// all other source material and scene fields still come from the caller.
kernel void filmAttachSourceSky(device FilmIblMaterialInput* material [[buffer(0)]],
                                device const FilmSkyInput* skyInputs [[buffer(1)]],
                                uint id [[thread_position_in_grid]]) {
    FilmSkyInput source=skyInputs[id]; FilmSkyOutput sky=filmEvaluateSourceSky(source);
    material[id].skyUp=sky.up; material[id].skyAway=sky.away;
    material[id].skySunward=sky.sunward; material[id].skyGrade=sky.grade;
    material[id].sunDirection=sky.sunDirection; material[id].controls.w=sky.night;
    material[id].sunOverride=(source.interFlags&1u)!=0u;
    material[id].ramps.x=material[id].sunOverride ? filmSmooth(-.10f,.30f,sky.sunDirection.y) : filmSmooth(336.f,345.f,source.time);
    material[id].ramps.y=material[id].sunOverride ? material[id].ramps.x : filmSmooth(336.5f,346.f,source.time);
}
// Only valid when the caller has applied all source material modifications
// needed for the chosen surface; later normal edits are not represented.
kernel void filmAttachSourceSurface(device FilmIblMaterialInput* material [[buffer(0)]],
                                    device const SurfaceInput* surfaces [[buffer(1)]],
                                    device const SkyFinishInput* finishInputs [[buffer(2)]],
                                    device const StreetInput* streetInputs [[buffer(3)]], uint id [[thread_position_in_grid]]) {
    SurfaceInput input=surfaces[id]; SkyFinishInput finish=finishInputs[id];
    StreetInput street=streetInputs[id]; street.base=input.base; street.orm=input.orm;
    StreetOutput streetResult=sourceStreetFinish(street);
    finish.base=streetResult.base; finish.orm=streetResult.orm; SkyFinishOutput result=sourceSkyFinish(finish);
    input.base=result.base; input.orm=result.orm; input.citySkyFinish=result.normalReset;
    SurfaceOutput surface=filmEvaluateSourceSurface(input);
    material[id].normal=surface.normal; material[id].base=surface.base;
    material[id].controls.x=surface.orm.z; material[id].controls.y=surface.orm.x;
}
kernel void filmDiffuseIblTerms(device const FilmIblMaterialInput* inputs [[buffer(0)]],
                               device FilmIblMaterialOutput* outputs [[buffer(1)]],
                               texture2d_array<float> env [[texture(0)]], sampler envSampler [[sampler(0)]],
                               uint id [[thread_position_in_grid]]) {
    FilmIblMaterialInput s=inputs[id]; float3 n=filmSourceNorm(s.normal.xyz);
    float2 uv=float2(atan2(n.x,n.z)/(2.f*M_PI_F)+.5f,acos(clamp(n.y,-1.f,1.f))/M_PI_F);
    // This pass is limited to diffuse roughness .94, so the source's sharp
    // skyClear branch (roughness < .70) is deliberately not needed here.
    float3 night=env.sample(envSampler,uv,0,level(7.52f)).rgb;
    float3 irradiance;
    if(s.insideBath) {
        float3 dawn=env.sample(envSampler,uv,2,level(7.52f)).rgb;
        float hemi=smoothstep(-.08f,.56f,n.x)*smoothstep(-.22f,.24f,n.y);
        dawn*=mix(.11f,1.15f,hemi);
        irradiance=s.sunOverride ? mix(night*.14f,dawn,s.ramps.x) : dawn;
        if(s.tracedBath) irradiance=s.tracedBathGi.rgb*.90f+irradiance*.025f;
        else {
            float3 warm=float3(.14f,.11f,.09f)*(.45f+.55f*saturate(-n.y*.4f+.6f));
            irradiance=irradiance*.30f+warm*s.ramps.y;
        }
    } else if(s.dawnFinale) {
        float3 dawn=env.sample(envSampler,uv,2,level(7.52f)).rgb;
        irradiance=mix(night,dawn,s.ramps.x);
    } else {
        float2 bearing=s.sunDirection.xz*rsqrt(max(dot(s.sunDirection.xz,s.sunDirection.xz),1e-8f));
        float facing=.5f+.5f*dot(n.xz,bearing);
        float3 wall=mix(s.skyAway.rgb,s.skySunward.rgb,facing);
        float3 fromSky=n.y>=0.f ? mix(wall,s.skyUp.rgb,n.y) : wall*(1.f+n.y);
        float3 ambient=(fromSky+s.skyUp.rgb*(.22f*(.5f-.5f*n.y)))*s.skyGrade.rgb;
        irradiance=ambient*(1.f-.25f*s.controls.w)+night*(.55f*s.controls.w);
        if(s.alternatePalette) irradiance=mix(irradiance,irradiance.bgr*float3(1.15f,.75f,1.25f),.35f);
    }
    float metallic=s.controls.x; float3 f0=mix(float3(.04f),s.base.rgb,metallic);
    if(s.material==34u) f0=mix(float3(.95f,.955f,.95f),float3(.80f,.89f,.86f),pow(1.f-s.ramps.z,3.2f));
    float occlusion=(s.insideBath && s.tracedBath) ? s.controls.y*(.16f+.84f*s.controls.z) : s.controls.y*s.controls.z;
    float3 response=((1.f-f0)*(1.f-metallic)*s.base.rgb+(s.material==20u?s.stageTrim.rgb:float3(0.f)))*occlusion;
    outputs[id]={float4(irradiance,0),float4(response,0),float4(response*irradiance,0),float4(f0,0)};
}
