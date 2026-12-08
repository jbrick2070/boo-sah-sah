#include <metal_stdlib>
#include <simd/simd.h>

using namespace metal;

struct type_M1PostCB
{
    float2 gCanvasInvSize;
    float gAudioKick;
    float gVignetteStrength;
    uint gIsFirstDownsample;
    uint gDitherSeed;
    float gPreExposure;
    float gBloomIntensity;
    float gFocusDistance;
    float gFocusWeight;
    float gAnamorphicWeight;
    float gPostPadding;
    float4 gGrade0;
    float4 gGrade1;
    float4 gGrade2;
    float4 gGrade3;
};

struct VSCompositeCanvas_out
{
    float2 out_var_TEXCOORD0 [[user(locn0)]];
    float out_var_TEXCOORD1 [[user(locn1)]];
    float4 gl_Position [[position]];
};

vertex VSCompositeCanvas_out VSCompositeCanvas(constant type_M1PostCB& M1PostCB [[buffer(0)]], texture2d<float> gSceneDistTex [[texture(0)]], uint gl_VertexIndex [[vertex_id]])
{
    VSCompositeCanvas_out out = {};
    float2 _94 = float2(float((gl_VertexIndex << 1u) & 2u), float(gl_VertexIndex & 2u));
    bool _109;
    if ((M1PostCB.gIsFirstDownsample & 255u) == 0u)
    {
        _109 = ((M1PostCB.gIsFirstDownsample >> 8u) & 1u) != 0u;
    }
    else
    {
        _109 = false;
    }
    bool _115;
    if (_109)
    {
        _115 = M1PostCB.gFocusWeight < 1.0;
    }
    else
    {
        _115 = false;
    }
    float _856;
    if (_115)
    {
        int2 _125 = int2(rint(float2(1.0) / M1PostCB.gCanvasInvSize));
        float2 _126 = float2(_125);
        float2 _128 = (float2(0.5, 0.5299999713897705078125) * _126) - float2(0.5);
        int2 _130 = int2(floor(_128));
        float2 _132 = _128 - float2(_130);
        int2 _133 = _125 - int2(1);
        float _177 = _132.x;
        float2 _184 = (float2(0.521375000476837158203125, 0.5299999713897705078125) * _126) - float2(0.5);
        int2 _186 = int2(floor(_184));
        float2 _188 = _184 - float2(_186);
        float _232 = _188.x;
        float2 _240 = (float2(0.478624999523162841796875, 0.5299999713897705078125) * _126) - float2(0.5);
        int2 _242 = int2(floor(_240));
        float2 _244 = _240 - float2(_242);
        float _288 = _244.x;
        float _294 = ((mix(mix(1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_130, int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), 1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_130 + int2(1, 0), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), _177), mix(1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_130 + int2(0, 1), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), 1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_130 + int2(1), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), _177), _132.y) * 1.5) + (mix(mix(1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_186, int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), 1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_186 + int2(1, 0), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), _232), mix(1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_186 + int2(0, 1), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), 1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_186 + int2(1), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), _232), _188.y) * 1.10000002384185791015625)) + (mix(mix(1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_242, int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), 1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_242 + int2(1, 0), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), _288), mix(1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_242 + int2(0, 1), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), 1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_242 + int2(1), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), _288), _244.y) * 1.10000002384185791015625);
        float2 _296 = (float2(0.5, 0.56799995899200439453125) * _126) - float2(0.5);
        int2 _298 = int2(floor(_296));
        float2 _300 = _296 - float2(_298);
        float _344 = _300.x;
        float2 _352 = (float2(0.5, 0.49199998378753662109375) * _126) - float2(0.5);
        int2 _354 = int2(floor(_352));
        float2 _356 = _352 - float2(_354);
        float _400 = _356.x;
        float2 _408 = (float2(0.52362501621246337890625, 0.571999967098236083984375) * _126) - float2(0.5);
        int2 _410 = int2(floor(_408));
        float2 _412 = _408 - float2(_410);
        float _456 = _412.x;
        float _462 = ((_294 + (mix(mix(1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_298, int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), 1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_298 + int2(1, 0), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), _344), mix(1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_298 + int2(0, 1), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), 1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_298 + int2(1), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), _344), _300.y) * 1.10000002384185791015625)) + (mix(mix(1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_354, int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), 1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_354 + int2(1, 0), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), _400), mix(1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_354 + int2(0, 1), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), 1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_354 + int2(1), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), _400), _356.y) * 1.10000002384185791015625)) + (mix(mix(1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_410, int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), 1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_410 + int2(1, 0), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), _456), mix(1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_410 + int2(0, 1), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), 1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_410 + int2(1), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), _456), _412.y) * 0.85000002384185791015625);
        float2 _464 = (float2(0.4763750135898590087890625, 0.571999967098236083984375) * _126) - float2(0.5);
        int2 _466 = int2(floor(_464));
        float2 _468 = _464 - float2(_466);
        float _512 = _468.x;
        float2 _520 = (float2(0.52362501621246337890625, 0.487999975681304931640625) * _126) - float2(0.5);
        int2 _522 = int2(floor(_520));
        float2 _524 = _520 - float2(_522);
        float _568 = _524.x;
        float2 _576 = (float2(0.4763750135898590087890625, 0.487999975681304931640625) * _126) - float2(0.5);
        int2 _578 = int2(floor(_576));
        float2 _580 = _576 - float2(_578);
        float _624 = _580.x;
        float _630 = ((_462 + (mix(mix(1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_466, int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), 1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_466 + int2(1, 0), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), _512), mix(1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_466 + int2(0, 1), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), 1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_466 + int2(1), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), _512), _468.y) * 0.85000002384185791015625)) + (mix(mix(1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_522, int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), 1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_522 + int2(1, 0), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), _568), mix(1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_522 + int2(0, 1), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), 1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_522 + int2(1), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), _568), _524.y) * 0.85000002384185791015625)) + (mix(mix(1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_578, int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), 1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_578 + int2(1, 0), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), _624), mix(1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_578 + int2(0, 1), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), 1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_578 + int2(1), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), _624), _580.y) * 0.85000002384185791015625);
        float2 _632 = (float2(0.547812521457672119140625, 0.5299999713897705078125) * _126) - float2(0.5);
        int2 _634 = int2(floor(_632));
        float2 _636 = _632 - float2(_634);
        float _680 = _636.x;
        float2 _688 = (float2(0.4521875083446502685546875, 0.5299999713897705078125) * _126) - float2(0.5);
        int2 _690 = int2(floor(_688));
        float2 _692 = _688 - float2(_690);
        float _736 = _692.x;
        float2 _744 = (float2(0.5, 0.614999949932098388671875) * _126) - float2(0.5);
        int2 _746 = int2(floor(_744));
        float2 _748 = _744 - float2(_746);
        float _792 = _748.x;
        float _798 = ((_630 + (mix(mix(1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_634, int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), 1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_634 + int2(1, 0), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), _680), mix(1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_634 + int2(0, 1), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), 1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_634 + int2(1), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), _680), _636.y) * 0.64999997615814208984375)) + (mix(mix(1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_690, int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), 1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_690 + int2(1, 0), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), _736), mix(1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_690 + int2(0, 1), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), 1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_690 + int2(1), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), _736), _692.y) * 0.64999997615814208984375)) + (mix(mix(1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_746, int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), 1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_746 + int2(1, 0), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), _792), mix(1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_746 + int2(0, 1), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), 1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_746 + int2(1), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), _792), _748.y) * 0.64999997615814208984375);
        float2 _800 = (float2(0.5, 0.4449999630451202392578125) * _126) - float2(0.5);
        int2 _802 = int2(floor(_800));
        float2 _804 = _800 - float2(_802);
        float _848 = _804.x;
        _856 = 11.89999866485595703125 / (_798 + (mix(mix(1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_802, int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), 1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_802 + int2(1, 0), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), _848), mix(1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_802 + int2(0, 1), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), 1.0 / precise::max(gSceneDistTex.read(uint2(int3(clamp(_802 + int2(1), int2(0), _133), 0).xy), 0).x, 0.0500000007450580596923828125), _848), _804.y) * 0.64999997615814208984375));
    }
    else
    {
        _856 = M1PostCB.gFocusDistance;
    }
    out.gl_Position = float4((_94 * float2(2.0, -2.0)) + float2(-1.0, 1.0), 0.0, 1.0);
    out.out_var_TEXCOORD0 = _94;
    out.out_var_TEXCOORD1 = _856;
    return out;
}
