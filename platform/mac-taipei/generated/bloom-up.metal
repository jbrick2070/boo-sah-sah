#include <metal_stdlib>
#include <simd/simd.h>

using namespace metal;

struct type_M1PostCB
{
    float2 gSrcTexelSize;
    float gBloomThreshold;
    float gBloomRadiusScale;
    uint gIsFirstDownsample;
    uint gDitherSeed;
    float gPreExposure;
    float gBloomIntensity;
};

struct PSBloomUpsample_out
{
    float4 out_var_SV_Target [[color(0)]];
};

struct PSBloomUpsample_in
{
    float2 in_var_TEXCOORD0 [[user(locn0)]];
};

fragment PSBloomUpsample_out PSBloomUpsample(PSBloomUpsample_in in [[stage_in]], constant type_M1PostCB& M1PostCB [[buffer(0)]], texture2d<float> gSrcTex [[texture(0)]], sampler gLinearClamp [[sampler(0)]])
{
    PSBloomUpsample_out out = {};
    float2 _41 = M1PostCB.gSrcTexelSize * M1PostCB.gBloomRadiusScale;
    float _44 = _41.x;
    float _45 = -_44;
    float _46 = _41.y;
    float _47 = -_46;
    out.out_var_SV_Target = float4(((((((((((gSrcTex.sample(gLinearClamp, (in.in_var_TEXCOORD0 + float2(_45, _47)), level(0.0)).xyz * 1.0) + (gSrcTex.sample(gLinearClamp, (in.in_var_TEXCOORD0 + float2(0.0, _47)), level(0.0)).xyz * 2.0)) + (gSrcTex.sample(gLinearClamp, (in.in_var_TEXCOORD0 + float2(_44, _47)), level(0.0)).xyz * 1.0)) + (gSrcTex.sample(gLinearClamp, (in.in_var_TEXCOORD0 + float2(_45, 0.0)), level(0.0)).xyz * 2.0)) + (gSrcTex.sample(gLinearClamp, in.in_var_TEXCOORD0, level(0.0)).xyz * 4.0)) + (gSrcTex.sample(gLinearClamp, (in.in_var_TEXCOORD0 + float2(_44, 0.0)), level(0.0)).xyz * 2.0)) + (gSrcTex.sample(gLinearClamp, (in.in_var_TEXCOORD0 + float2(_45, _46)), level(0.0)).xyz * 1.0)) + (gSrcTex.sample(gLinearClamp, (in.in_var_TEXCOORD0 + float2(0.0, _46)), level(0.0)).xyz * 2.0)) + (gSrcTex.sample(gLinearClamp, (in.in_var_TEXCOORD0 + _41), level(0.0)).xyz * 1.0)) * float3(0.0625)) * M1PostCB.gBloomIntensity, 1.0);
    return out;
}
