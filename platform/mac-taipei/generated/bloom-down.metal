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

struct PSBloomDownsample_out
{
    float4 out_var_SV_Target [[color(0)]];
};

struct PSBloomDownsample_in
{
    float2 in_var_TEXCOORD0 [[user(locn0)]];
};

fragment PSBloomDownsample_out PSBloomDownsample(PSBloomDownsample_in in [[stage_in]], constant type_M1PostCB& M1PostCB [[buffer(0)]], texture2d<float> gSrcTex [[texture(0)]], sampler gLinearClamp [[sampler(0)]])
{
    PSBloomDownsample_out out = {};
    float4 _475;
    do
    {
        float2 _62 = M1PostCB.gSrcTexelSize * M1PostCB.gBloomRadiusScale;
        float _65 = _62.x;
        float _66 = (-2.0) * _65;
        float _67 = _62.y;
        float _68 = (-2.0) * _67;
        float3 _73 = gSrcTex.sample(gLinearClamp, (in.in_var_TEXCOORD0 + float2(_66, _68)), level(0.0)).xyz;
        float3 _80 = gSrcTex.sample(gLinearClamp, (in.in_var_TEXCOORD0 + float2(0.0, _68)), level(0.0)).xyz;
        float _83 = 2.0 * _65;
        float3 _88 = gSrcTex.sample(gLinearClamp, (in.in_var_TEXCOORD0 + float2(_83, _68)), level(0.0)).xyz;
        float3 _95 = gSrcTex.sample(gLinearClamp, (in.in_var_TEXCOORD0 + float2(_66, 0.0)), level(0.0)).xyz;
        float3 _100 = gSrcTex.sample(gLinearClamp, in.in_var_TEXCOORD0, level(0.0)).xyz;
        float3 _107 = gSrcTex.sample(gLinearClamp, (in.in_var_TEXCOORD0 + float2(_83, 0.0)), level(0.0)).xyz;
        float _110 = 2.0 * _67;
        float3 _115 = gSrcTex.sample(gLinearClamp, (in.in_var_TEXCOORD0 + float2(_66, _110)), level(0.0)).xyz;
        float3 _122 = gSrcTex.sample(gLinearClamp, (in.in_var_TEXCOORD0 + float2(0.0, _110)), level(0.0)).xyz;
        float3 _129 = gSrcTex.sample(gLinearClamp, (in.in_var_TEXCOORD0 + float2(_83, _110)), level(0.0)).xyz;
        float _132 = -_65;
        float _133 = -_67;
        float3 _138 = gSrcTex.sample(gLinearClamp, (in.in_var_TEXCOORD0 + float2(_132, _133)), level(0.0)).xyz;
        float3 _145 = gSrcTex.sample(gLinearClamp, (in.in_var_TEXCOORD0 + float2(_65, _133)), level(0.0)).xyz;
        float3 _152 = gSrcTex.sample(gLinearClamp, (in.in_var_TEXCOORD0 + float2(_132, _67)), level(0.0)).xyz;
        float3 _158 = gSrcTex.sample(gLinearClamp, (in.in_var_TEXCOORD0 + _62), level(0.0)).xyz;
        if (M1PostCB.gIsFirstDownsample != 0u)
        {
            float3 _167 = precise::min(precise::max(_73, float3(0.0)), float3(8.0));
            float _172 = precise::max(_167.x, precise::max(_167.y, _167.z));
            float _173 = _172 - M1PostCB.gBloomThreshold;
            float _175 = fast::clamp(_173 + 0.4000000059604644775390625, 0.0, 0.800000011920928955078125);
            float3 _184 = precise::min(precise::max(_80, float3(0.0)), float3(8.0));
            float _189 = precise::max(_184.x, precise::max(_184.y, _184.z));
            float _190 = _189 - M1PostCB.gBloomThreshold;
            float _192 = fast::clamp(_190 + 0.4000000059604644775390625, 0.0, 0.800000011920928955078125);
            float3 _199 = _184 * fast::clamp(precise::max((_192 * _192) * 0.62499606609344482421875, _190) / precise::max(_189, 9.9999997473787516355514526367188e-05), 0.0, 1.0);
            float3 _201 = precise::min(precise::max(_88, float3(0.0)), float3(8.0));
            float _206 = precise::max(_201.x, precise::max(_201.y, _201.z));
            float _207 = _206 - M1PostCB.gBloomThreshold;
            float _209 = fast::clamp(_207 + 0.4000000059604644775390625, 0.0, 0.800000011920928955078125);
            float3 _218 = precise::min(precise::max(_95, float3(0.0)), float3(8.0));
            float _223 = precise::max(_218.x, precise::max(_218.y, _218.z));
            float _224 = _223 - M1PostCB.gBloomThreshold;
            float _226 = fast::clamp(_224 + 0.4000000059604644775390625, 0.0, 0.800000011920928955078125);
            float3 _233 = _218 * fast::clamp(precise::max((_226 * _226) * 0.62499606609344482421875, _224) / precise::max(_223, 9.9999997473787516355514526367188e-05), 0.0, 1.0);
            float3 _235 = precise::min(precise::max(_100, float3(0.0)), float3(8.0));
            float _240 = precise::max(_235.x, precise::max(_235.y, _235.z));
            float _241 = _240 - M1PostCB.gBloomThreshold;
            float _243 = fast::clamp(_241 + 0.4000000059604644775390625, 0.0, 0.800000011920928955078125);
            float3 _250 = _235 * fast::clamp(precise::max((_243 * _243) * 0.62499606609344482421875, _241) / precise::max(_240, 9.9999997473787516355514526367188e-05), 0.0, 1.0);
            float3 _252 = precise::min(precise::max(_107, float3(0.0)), float3(8.0));
            float _257 = precise::max(_252.x, precise::max(_252.y, _252.z));
            float _258 = _257 - M1PostCB.gBloomThreshold;
            float _260 = fast::clamp(_258 + 0.4000000059604644775390625, 0.0, 0.800000011920928955078125);
            float3 _267 = _252 * fast::clamp(precise::max((_260 * _260) * 0.62499606609344482421875, _258) / precise::max(_257, 9.9999997473787516355514526367188e-05), 0.0, 1.0);
            float3 _269 = precise::min(precise::max(_115, float3(0.0)), float3(8.0));
            float _274 = precise::max(_269.x, precise::max(_269.y, _269.z));
            float _275 = _274 - M1PostCB.gBloomThreshold;
            float _277 = fast::clamp(_275 + 0.4000000059604644775390625, 0.0, 0.800000011920928955078125);
            float3 _286 = precise::min(precise::max(_122, float3(0.0)), float3(8.0));
            float _291 = precise::max(_286.x, precise::max(_286.y, _286.z));
            float _292 = _291 - M1PostCB.gBloomThreshold;
            float _294 = fast::clamp(_292 + 0.4000000059604644775390625, 0.0, 0.800000011920928955078125);
            float3 _301 = _286 * fast::clamp(precise::max((_294 * _294) * 0.62499606609344482421875, _292) / precise::max(_291, 9.9999997473787516355514526367188e-05), 0.0, 1.0);
            float3 _303 = precise::min(precise::max(_129, float3(0.0)), float3(8.0));
            float _308 = precise::max(_303.x, precise::max(_303.y, _303.z));
            float _309 = _308 - M1PostCB.gBloomThreshold;
            float _311 = fast::clamp(_309 + 0.4000000059604644775390625, 0.0, 0.800000011920928955078125);
            float3 _320 = precise::min(precise::max(_138, float3(0.0)), float3(8.0));
            float _325 = precise::max(_320.x, precise::max(_320.y, _320.z));
            float _326 = _325 - M1PostCB.gBloomThreshold;
            float _328 = fast::clamp(_326 + 0.4000000059604644775390625, 0.0, 0.800000011920928955078125);
            float3 _337 = precise::min(precise::max(_145, float3(0.0)), float3(8.0));
            float _342 = precise::max(_337.x, precise::max(_337.y, _337.z));
            float _343 = _342 - M1PostCB.gBloomThreshold;
            float _345 = fast::clamp(_343 + 0.4000000059604644775390625, 0.0, 0.800000011920928955078125);
            float3 _354 = precise::min(precise::max(_152, float3(0.0)), float3(8.0));
            float _359 = precise::max(_354.x, precise::max(_354.y, _354.z));
            float _360 = _359 - M1PostCB.gBloomThreshold;
            float _362 = fast::clamp(_360 + 0.4000000059604644775390625, 0.0, 0.800000011920928955078125);
            float3 _371 = precise::min(precise::max(_158, float3(0.0)), float3(8.0));
            float _376 = precise::max(_371.x, precise::max(_371.y, _371.z));
            float _377 = _376 - M1PostCB.gBloomThreshold;
            float _379 = fast::clamp(_377 + 0.4000000059604644775390625, 0.0, 0.800000011920928955078125);
            float3 _390 = ((((_320 * fast::clamp(precise::max((_328 * _328) * 0.62499606609344482421875, _326) / precise::max(_325, 9.9999997473787516355514526367188e-05), 0.0, 1.0)) + (_337 * fast::clamp(precise::max((_345 * _345) * 0.62499606609344482421875, _343) / precise::max(_342, 9.9999997473787516355514526367188e-05), 0.0, 1.0))) + (_354 * fast::clamp(precise::max((_362 * _362) * 0.62499606609344482421875, _360) / precise::max(_359, 9.9999997473787516355514526367188e-05), 0.0, 1.0))) + (_371 * fast::clamp(precise::max((_379 * _379) * 0.62499606609344482421875, _377) / precise::max(_376, 9.9999997473787516355514526367188e-05), 0.0, 1.0))) * 0.25;
            float3 _394 = ((((_167 * fast::clamp(precise::max((_175 * _175) * 0.62499606609344482421875, _173) / precise::max(_172, 9.9999997473787516355514526367188e-05), 0.0, 1.0)) + _199) + _233) + _250) * 0.25;
            float3 _398 = (((_199 + (_201 * fast::clamp(precise::max((_209 * _209) * 0.62499606609344482421875, _207) / precise::max(_206, 9.9999997473787516355514526367188e-05), 0.0, 1.0))) + _250) + _267) * 0.25;
            float3 _402 = (((_233 + _250) + (_269 * fast::clamp(precise::max((_277 * _277) * 0.62499606609344482421875, _275) / precise::max(_274, 9.9999997473787516355514526367188e-05), 0.0, 1.0))) + _301) * 0.25;
            float3 _406 = (((_250 + _267) + _301) + (_303 * fast::clamp(precise::max((_311 * _311) * 0.62499606609344482421875, _309) / precise::max(_308, 9.9999997473787516355514526367188e-05), 0.0, 1.0))) * 0.25;
            float _409 = 0.5 / (1.0 + dot(_390, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)));
            float _412 = 0.125 / (1.0 + dot(_394, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)));
            float _415 = 0.125 / (1.0 + dot(_398, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)));
            float _418 = 0.125 / (1.0 + dot(_402, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)));
            float _421 = 0.125 / (1.0 + dot(_406, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)));
            _475 = float4(((((((_390 * _409) + (_394 * _412)) + (_398 * _415)) + (_402 * _418)) + (_406 * _421)) / float3(precise::max((((_409 + _412) + _415) + _418) + _421, 9.9999999747524270787835121154785e-07))) * M1PostCB.gBloomIntensity, 1.0);
            break;
        }
        _475 = float4((((((_138 + _145) + _152) + _158) * 0.25) * 0.5) + ((((((((_73 + _80) + _95) + _100) * 0.25) + ((((_80 + _88) + _100) + _107) * 0.25)) + ((((_95 + _100) + _115) + _122) * 0.25)) + ((((_100 + _107) + _122) + _129) * 0.25)) * 0.125), 1.0);
        break;
    } while(false);
    out.out_var_SV_Target = _475;
    return out;
}
