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

constant float _273 = {};

struct PSCompositeCanvas_out
{
    float4 out_var_SV_Target [[color(0)]];
};

struct PSCompositeCanvas_in
{
    float2 in_var_TEXCOORD0 [[user(locn0)]];
    float in_var_TEXCOORD1 [[user(locn1), flat]];
};

fragment PSCompositeCanvas_out PSCompositeCanvas(PSCompositeCanvas_in in [[stage_in]], constant type_M1PostCB& M1PostCB [[buffer(0)]], texture2d<float> gSceneHdrTex [[texture(0)]], texture2d<float> gBloomMip0 [[texture(1)]], texture2d<float> gDofDistTex [[texture(2)]], texture2d<float> gBloomHaloA [[texture(3)]], texture2d<float> gBloomHaloB [[texture(4)]], sampler gLinearClamp [[sampler(0)]], float4 gl_FragCoord [[position]])
{
    PSCompositeCanvas_out out = {};
    uint _280 = M1PostCB.gIsFirstDownsample & 255u;
    uint _281 = M1PostCB.gIsFirstDownsample >> 8u;
    bool _284 = (M1PostCB.gIsFirstDownsample & 2048u) != 0u;
    uint _286 = (M1PostCB.gIsFirstDownsample >> 12u) & 15u;
    float2 _291 = floor(gl_FragCoord.xy);
    float4 _295 = gSceneHdrTex.sample(gLinearClamp, in.in_var_TEXCOORD0, level(0.0));
    float3 _296 = _295.xyz;
    float3 _2540;
    if (_280 != 0u)
    {
        float3 _2539;
        if (_280 == 1u)
        {
            float3 _2531 = precise::max(fast::clamp(_296, float3(0.0), float3(1.0)), float3(0.0));
            _2539 = mix(_2531 * 12.9200000762939453125, (powr(precise::max(_2531, float3(9.9999999747524270787835121154785e-07)), float3(0.4166666567325592041015625)) * 1.05499994754791259765625) - float3(0.054999999701976776123046875), step(float3(0.003130800090730190277099609375), _2531));
        }
        else
        {
            bool _2500;
            if (_280 != 2u)
            {
                _2500 = _280 == 3u;
            }
            else
            {
                _2500 = true;
            }
            bool _2505;
            if (!_2500)
            {
                _2505 = _280 >= 7u;
            }
            else
            {
                _2505 = true;
            }
            float3 _2529;
            if (_2505)
            {
                _2529 = fast::clamp(_296, float3(0.0), float3(1.0));
            }
            else
            {
                float3 _2513 = precise::max(precise::max(_296, float3(0.0)) * M1PostCB.gPreExposure, float3(0.0));
                float3 _2520 = precise::max((_2513 * (_2513 + float3(0.019175000488758087158203125))) / ((_2513 * (_2513 + float3(0.20246799290180206298828125))) + float3(0.065481998026371002197265625)), float3(0.0));
                _2529 = mix(_2520 * 12.9200000762939453125, (powr(precise::max(_2520, float3(9.9999999747524270787835121154785e-07)), float3(0.4166666567325592041015625)) * 1.05499994754791259765625) - float3(0.054999999701976776123046875), step(float3(0.003130800090730190277099609375), _2520));
            }
            _2539 = _2529;
        }
        _2540 = _2539;
    }
    else
    {
        int2 _305 = int2(rint(float2(1.0) / M1PostCB.gCanvasInvSize));
        float _307 = float(_305.y);
        float _308 = _307 * 0.0006944444612599909305572509765625;
        bool _310 = (_281 & 1u) != 0u;
        float _1580;
        float _1581;
        float3 _1582;
        if (_310)
        {
            float _331;
            if (M1PostCB.gFocusWeight < 1.0)
            {
                float _330;
                if (M1PostCB.gFocusWeight > 0.0)
                {
                    _330 = 1.0 / mix(1.0 / precise::max(in.in_var_TEXCOORD1, 0.0500000007450580596923828125), 1.0 / precise::max(M1PostCB.gFocusDistance, 0.0500000007450580596923828125), M1PostCB.gFocusWeight);
                }
                else
                {
                    _330 = in.in_var_TEXCOORD1;
                }
                _331 = _330;
            }
            else
            {
                _331 = M1PostCB.gFocusDistance;
            }
            int2 _333 = _305 - int2(1);
            float4 _340 = gDofDistTex.read(uint2(int3(clamp(int2(_291), int2(0), _333), 0).xy), 0);
            float _341 = _340.x;
            float _348 = precise::max(_331, 0.60000002384185791015625);
            float _351 = precise::min((abs(1.0 - (_331 / precise::max(_341, 0.0500000007450580596923828125))) * 34.0) / _348, 14.0) * _308;
            float _357 = fract(52.98291778564453125 * fract(dot(_291 + float2(2263.236328125, 383.27398681640625), float2(0.067110560834407806396484375, 0.005837149918079376220703125)))) * 6.283185482025146484375;
            float2 _366 = (((_291 + float2(0.5)) / float2(_305)) - float2(0.5)) * float2(float(_305.x) / _307, 1.0);
            float _367 = dot(_366, _366);
            float2 _370 = _366 * rsqrt(precise::max(_367, 9.9999999747524270787835121154785e-07));
            float2 _377 = _370 * ((M1PostCB.gAnamorphicWeight * 0.550000011920928955078125) * fast::clamp(_367 * 1.35000002384185791015625, 0.0, 1.0));
            float _378 = _307 * 0.0014032819308340549468994140625;
            float _379 = mix(1.0, 0.579999983310699462890625, M1PostCB.gAnamorphicWeight);
            float2 _383 = float2(_379 * cos(_357), sin(_357));
            int2 _394 = int3(clamp(int2(_291 + ((_383 - (_377 * dot(_383, _370))) * _378)), int2(0), _333), 0).xy;
            float4 _396 = gDofDistTex.read(uint2(_394), 0);
            float _397 = _396.x;
            float3 _401 = precise::min(gSceneHdrTex.read(uint2(_394), 0).xyz, float3(64.0));
            float _409 = precise::min((abs(1.0 - (_331 / precise::max(_397, 0.0500000007450580596923828125))) * 34.0) / _348, 14.0) * _308;
            float _415;
            if (_397 > _341)
            {
                _415 = precise::min(_409, _351);
            }
            else
            {
                _415 = _409;
            }
            float _424 = fast::clamp((_415 - _378) + 1.0, 0.0, 1.0) * (1.0 + fast::clamp((dot(_401, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)) - 1.0) * 0.60000002384185791015625, 0.0, 1.0));
            float _428 = _307 * 0.00243055564351379871368408203125;
            float _429 = 2.3999631404876708984375 + _357;
            float2 _433 = float2(_379 * cos(_429), sin(_429));
            int2 _444 = int3(clamp(int2(_291 + ((_433 - (_377 * dot(_433, _370))) * _428)), int2(0), _333), 0).xy;
            float4 _446 = gDofDistTex.read(uint2(_444), 0);
            float _447 = _446.x;
            float3 _451 = precise::min(gSceneHdrTex.read(uint2(_444), 0).xyz, float3(64.0));
            float _459 = precise::min((abs(1.0 - (_331 / precise::max(_447, 0.0500000007450580596923828125))) * 34.0) / _348, 14.0) * _308;
            float _465;
            if (_447 > _341)
            {
                _465 = precise::min(_459, _351);
            }
            else
            {
                _465 = _459;
            }
            float _474 = fast::clamp((_465 - _428) + 1.0, 0.0, 1.0) * (1.0 + fast::clamp((dot(_451, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)) - 1.0) * 0.60000002384185791015625, 0.0, 1.0));
            float _478 = _307 * 0.00313783367164433002471923828125;
            float _479 = 4.799926280975341796875 + _357;
            float2 _483 = float2(_379 * cos(_479), sin(_479));
            int2 _494 = int3(clamp(int2(_291 + ((_483 - (_377 * dot(_483, _370))) * _478)), int2(0), _333), 0).xy;
            float4 _496 = gDofDistTex.read(uint2(_494), 0);
            float _497 = _496.x;
            float3 _501 = precise::min(gSceneHdrTex.read(uint2(_494), 0).xyz, float3(64.0));
            float _509 = precise::min((abs(1.0 - (_331 / precise::max(_497, 0.0500000007450580596923828125))) * 34.0) / _348, 14.0) * _308;
            float _515;
            if (_497 > _341)
            {
                _515 = precise::min(_509, _351);
            }
            else
            {
                _515 = _509;
            }
            float _524 = fast::clamp((_515 - _478) + 1.0, 0.0, 1.0) * (1.0 + fast::clamp((dot(_501, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)) - 1.0) * 0.60000002384185791015625, 0.0, 1.0));
            float _528 = _307 * 0.00371273490600287914276123046875;
            float _529 = 7.19988918304443359375 + _357;
            float2 _533 = float2(_379 * cos(_529), sin(_529));
            int2 _544 = int3(clamp(int2(_291 + ((_533 - (_377 * dot(_533, _370))) * _528)), int2(0), _333), 0).xy;
            float4 _546 = gDofDistTex.read(uint2(_544), 0);
            float _547 = _546.x;
            float3 _551 = precise::min(gSceneHdrTex.read(uint2(_544), 0).xyz, float3(64.0));
            float _559 = precise::min((abs(1.0 - (_331 / precise::max(_547, 0.0500000007450580596923828125))) * 34.0) / _348, 14.0) * _308;
            float _565;
            if (_547 > _341)
            {
                _565 = precise::min(_559, _351);
            }
            else
            {
                _565 = _559;
            }
            float _574 = fast::clamp((_565 - _528) + 1.0, 0.0, 1.0) * (1.0 + fast::clamp((dot(_551, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)) - 1.0) * 0.60000002384185791015625, 0.0, 1.0));
            float _578 = _307 * 0.0042098457925021648406982421875;
            float _579 = 9.59985256195068359375 + _357;
            float2 _583 = float2(_379 * cos(_579), sin(_579));
            int2 _594 = int3(clamp(int2(_291 + ((_583 - (_377 * dot(_583, _370))) * _578)), int2(0), _333), 0).xy;
            float4 _596 = gDofDistTex.read(uint2(_594), 0);
            float _597 = _596.x;
            float3 _601 = precise::min(gSceneHdrTex.read(uint2(_594), 0).xyz, float3(64.0));
            float _609 = precise::min((abs(1.0 - (_331 / precise::max(_597, 0.0500000007450580596923828125))) * 34.0) / _348, 14.0) * _308;
            float _615;
            if (_597 > _341)
            {
                _615 = precise::min(_609, _351);
            }
            else
            {
                _615 = _609;
            }
            float _624 = fast::clamp((_615 - _578) + 1.0, 0.0, 1.0) * (1.0 + fast::clamp((dot(_601, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)) - 1.0) * 0.60000002384185791015625, 0.0, 1.0));
            float _628 = _307 * 0.00465415976941585540771484375;
            float _629 = 11.99981594085693359375 + _357;
            float2 _633 = float2(_379 * cos(_629), sin(_629));
            int2 _644 = int3(clamp(int2(_291 + ((_633 - (_377 * dot(_633, _370))) * _628)), int2(0), _333), 0).xy;
            float4 _646 = gDofDistTex.read(uint2(_644), 0);
            float _647 = _646.x;
            float3 _651 = precise::min(gSceneHdrTex.read(uint2(_644), 0).xyz, float3(64.0));
            float _659 = precise::min((abs(1.0 - (_331 / precise::max(_647, 0.0500000007450580596923828125))) * 34.0) / _348, 14.0) * _308;
            float _665;
            if (_647 > _341)
            {
                _665 = precise::min(_659, _351);
            }
            else
            {
                _665 = _659;
            }
            float _674 = fast::clamp((_665 - _628) + 1.0, 0.0, 1.0) * (1.0 + fast::clamp((dot(_651, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)) - 1.0) * 0.60000002384185791015625, 0.0, 1.0));
            float _678 = _307 * 0.0050596049986779689788818359375;
            float _679 = 14.3997783660888671875 + _357;
            float2 _683 = float2(_379 * cos(_679), sin(_679));
            int2 _694 = int3(clamp(int2(_291 + ((_683 - (_377 * dot(_683, _370))) * _678)), int2(0), _333), 0).xy;
            float4 _696 = gDofDistTex.read(uint2(_694), 0);
            float _697 = _696.x;
            float3 _701 = precise::min(gSceneHdrTex.read(uint2(_694), 0).xyz, float3(64.0));
            float _709 = precise::min((abs(1.0 - (_331 / precise::max(_697, 0.0500000007450580596923828125))) * 34.0) / _348, 14.0) * _308;
            float _715;
            if (_697 > _341)
            {
                _715 = precise::min(_709, _351);
            }
            else
            {
                _715 = _709;
            }
            float _724 = fast::clamp((_715 - _678) + 1.0, 0.0, 1.0) * (1.0 + fast::clamp((dot(_701, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)) - 1.0) * 0.60000002384185791015625, 0.0, 1.0));
            float _728 = _307 * 0.0054348879493772983551025390625;
            float _729 = 16.7997417449951171875 + _357;
            float2 _733 = float2(_379 * cos(_729), sin(_729));
            int2 _744 = int3(clamp(int2(_291 + ((_733 - (_377 * dot(_733, _370))) * _728)), int2(0), _333), 0).xy;
            float4 _746 = gDofDistTex.read(uint2(_744), 0);
            float _747 = _746.x;
            float3 _751 = precise::min(gSceneHdrTex.read(uint2(_744), 0).xyz, float3(64.0));
            float _759 = precise::min((abs(1.0 - (_331 / precise::max(_747, 0.0500000007450580596923828125))) * 34.0) / _348, 14.0) * _308;
            float _765;
            if (_747 > _341)
            {
                _765 = precise::min(_759, _351);
            }
            else
            {
                _765 = _759;
            }
            float _774 = fast::clamp((_765 - _728) + 1.0, 0.0, 1.0) * (1.0 + fast::clamp((dot(_751, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)) - 1.0) * 0.60000002384185791015625, 0.0, 1.0));
            float _778 = _307 * 0.0057858792133629322052001953125;
            float _779 = 19.1997051239013671875 + _357;
            float2 _783 = float2(_379 * cos(_779), sin(_779));
            int2 _794 = int3(clamp(int2(_291 + ((_783 - (_377 * dot(_783, _370))) * _778)), int2(0), _333), 0).xy;
            float4 _796 = gDofDistTex.read(uint2(_794), 0);
            float _797 = _796.x;
            float3 _801 = precise::min(gSceneHdrTex.read(uint2(_794), 0).xyz, float3(64.0));
            float _809 = precise::min((abs(1.0 - (_331 / precise::max(_797, 0.0500000007450580596923828125))) * 34.0) / _348, 14.0) * _308;
            float _815;
            if (_797 > _341)
            {
                _815 = precise::min(_809, _351);
            }
            else
            {
                _815 = _809;
            }
            float _824 = fast::clamp((_815 - _778) + 1.0, 0.0, 1.0) * (1.0 + fast::clamp((dot(_801, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)) - 1.0) * 0.60000002384185791015625, 0.0, 1.0));
            float _828 = _307 * 0.00611676461994647979736328125;
            float _829 = 21.5996685028076171875 + _357;
            float2 _833 = float2(_379 * cos(_829), sin(_829));
            int2 _844 = int3(clamp(int2(_291 + ((_833 - (_377 * dot(_833, _370))) * _828)), int2(0), _333), 0).xy;
            float4 _846 = gDofDistTex.read(uint2(_844), 0);
            float _847 = _846.x;
            float3 _851 = precise::min(gSceneHdrTex.read(uint2(_844), 0).xyz, float3(64.0));
            float _859 = precise::min((abs(1.0 - (_331 / precise::max(_847, 0.0500000007450580596923828125))) * 34.0) / _348, 14.0) * _308;
            float _865;
            if (_847 > _341)
            {
                _865 = precise::min(_859, _351);
            }
            else
            {
                _865 = _859;
            }
            float _874 = fast::clamp((_865 - _828) + 1.0, 0.0, 1.0) * (1.0 + fast::clamp((dot(_851, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)) - 1.0) * 0.60000002384185791015625, 0.0, 1.0));
            float _878 = _307 * 0.006430645473301410675048828125;
            float _879 = 23.9996318817138671875 + _357;
            float2 _883 = float2(_379 * cos(_879), sin(_879));
            int2 _894 = int3(clamp(int2(_291 + ((_883 - (_377 * dot(_883, _370))) * _878)), int2(0), _333), 0).xy;
            float4 _896 = gDofDistTex.read(uint2(_894), 0);
            float _897 = _896.x;
            float3 _901 = precise::min(gSceneHdrTex.read(uint2(_894), 0).xyz, float3(64.0));
            float _909 = precise::min((abs(1.0 - (_331 / precise::max(_897, 0.0500000007450580596923828125))) * 34.0) / _348, 14.0) * _308;
            float _915;
            if (_897 > _341)
            {
                _915 = precise::min(_909, _351);
            }
            else
            {
                _915 = _909;
            }
            float _924 = fast::clamp((_915 - _878) + 1.0, 0.0, 1.0) * (1.0 + fast::clamp((dot(_901, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)) - 1.0) * 0.60000002384185791015625, 0.0, 1.0));
            float _928 = _307 * 0.0067299040965735912322998046875;
            float _929 = 26.3995952606201171875 + _357;
            float2 _933 = float2(_379 * cos(_929), sin(_929));
            int2 _944 = int3(clamp(int2(_291 + ((_933 - (_377 * dot(_933, _370))) * _928)), int2(0), _333), 0).xy;
            float4 _946 = gDofDistTex.read(uint2(_944), 0);
            float _947 = _946.x;
            float3 _951 = precise::min(gSceneHdrTex.read(uint2(_944), 0).xyz, float3(64.0));
            float _959 = precise::min((abs(1.0 - (_331 / precise::max(_947, 0.0500000007450580596923828125))) * 34.0) / _348, 14.0) * _308;
            float _965;
            if (_947 > _341)
            {
                _965 = precise::min(_959, _351);
            }
            else
            {
                _965 = _959;
            }
            float _974 = fast::clamp((_965 - _928) + 1.0, 0.0, 1.0) * (1.0 + fast::clamp((dot(_951, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)) - 1.0) * 0.60000002384185791015625, 0.0, 1.0));
            float _978 = _307 * 0.0070164091885089874267578125;
            float _979 = 28.799556732177734375 + _357;
            float2 _983 = float2(_379 * cos(_979), sin(_979));
            int2 _994 = int3(clamp(int2(_291 + ((_983 - (_377 * dot(_983, _370))) * _978)), int2(0), _333), 0).xy;
            float4 _996 = gDofDistTex.read(uint2(_994), 0);
            float _997 = _996.x;
            float3 _1001 = precise::min(gSceneHdrTex.read(uint2(_994), 0).xyz, float3(64.0));
            float _1009 = precise::min((abs(1.0 - (_331 / precise::max(_997, 0.0500000007450580596923828125))) * 34.0) / _348, 14.0) * _308;
            float _1015;
            if (_997 > _341)
            {
                _1015 = precise::min(_1009, _351);
            }
            else
            {
                _1015 = _1009;
            }
            float _1024 = fast::clamp((_1015 - _978) + 1.0, 0.0, 1.0) * (1.0 + fast::clamp((dot(_1001, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)) - 1.0) * 0.60000002384185791015625, 0.0, 1.0));
            float _1028 = _307 * 0.007291667163372039794921875;
            float _1029 = 31.199520111083984375 + _357;
            float2 _1033 = float2(_379 * cos(_1029), sin(_1029));
            int2 _1044 = int3(clamp(int2(_291 + ((_1033 - (_377 * dot(_1033, _370))) * _1028)), int2(0), _333), 0).xy;
            float4 _1046 = gDofDistTex.read(uint2(_1044), 0);
            float _1047 = _1046.x;
            float3 _1051 = precise::min(gSceneHdrTex.read(uint2(_1044), 0).xyz, float3(64.0));
            float _1059 = precise::min((abs(1.0 - (_331 / precise::max(_1047, 0.0500000007450580596923828125))) * 34.0) / _348, 14.0) * _308;
            float _1065;
            if (_1047 > _341)
            {
                _1065 = precise::min(_1059, _351);
            }
            else
            {
                _1065 = _1059;
            }
            float _1074 = fast::clamp((_1065 - _1028) + 1.0, 0.0, 1.0) * (1.0 + fast::clamp((dot(_1051, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)) - 1.0) * 0.60000002384185791015625, 0.0, 1.0));
            float _1078 = _307 * 0.0075569045729935169219970703125;
            float _1079 = 33.599483489990234375 + _357;
            float2 _1083 = float2(_379 * cos(_1079), sin(_1079));
            int2 _1094 = int3(clamp(int2(_291 + ((_1083 - (_377 * dot(_1083, _370))) * _1078)), int2(0), _333), 0).xy;
            float4 _1096 = gDofDistTex.read(uint2(_1094), 0);
            float _1097 = _1096.x;
            float3 _1101 = precise::min(gSceneHdrTex.read(uint2(_1094), 0).xyz, float3(64.0));
            float _1109 = precise::min((abs(1.0 - (_331 / precise::max(_1097, 0.0500000007450580596923828125))) * 34.0) / _348, 14.0) * _308;
            float _1115;
            if (_1097 > _341)
            {
                _1115 = precise::min(_1109, _351);
            }
            else
            {
                _1115 = _1109;
            }
            float _1124 = fast::clamp((_1115 - _1078) + 1.0, 0.0, 1.0) * (1.0 + fast::clamp((dot(_1101, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)) - 1.0) * 0.60000002384185791015625, 0.0, 1.0));
            float _1128 = _307 * 0.007813143543899059295654296875;
            float _1129 = 35.999446868896484375 + _357;
            float2 _1133 = float2(_379 * cos(_1129), sin(_1129));
            int2 _1144 = int3(clamp(int2(_291 + ((_1133 - (_377 * dot(_1133, _370))) * _1128)), int2(0), _333), 0).xy;
            float4 _1146 = gDofDistTex.read(uint2(_1144), 0);
            float _1147 = _1146.x;
            float3 _1151 = precise::min(gSceneHdrTex.read(uint2(_1144), 0).xyz, float3(64.0));
            float _1159 = precise::min((abs(1.0 - (_331 / precise::max(_1147, 0.0500000007450580596923828125))) * 34.0) / _348, 14.0) * _308;
            float _1165;
            if (_1147 > _341)
            {
                _1165 = precise::min(_1159, _351);
            }
            else
            {
                _1165 = _1159;
            }
            float _1174 = fast::clamp((_1165 - _1128) + 1.0, 0.0, 1.0) * (1.0 + fast::clamp((dot(_1151, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)) - 1.0) * 0.60000002384185791015625, 0.0, 1.0));
            float _1178 = _307 * 0.0080612413585186004638671875;
            float _1179 = 38.399410247802734375 + _357;
            float2 _1183 = float2(_379 * cos(_1179), sin(_1179));
            int2 _1194 = int3(clamp(int2(_291 + ((_1183 - (_377 * dot(_1183, _370))) * _1178)), int2(0), _333), 0).xy;
            float4 _1196 = gDofDistTex.read(uint2(_1194), 0);
            float _1197 = _1196.x;
            float3 _1201 = precise::min(gSceneHdrTex.read(uint2(_1194), 0).xyz, float3(64.0));
            float _1209 = precise::min((abs(1.0 - (_331 / precise::max(_1197, 0.0500000007450580596923828125))) * 34.0) / _348, 14.0) * _308;
            float _1215;
            if (_1197 > _341)
            {
                _1215 = precise::min(_1209, _351);
            }
            else
            {
                _1215 = _1209;
            }
            float _1224 = fast::clamp((_1215 - _1178) + 1.0, 0.0, 1.0) * (1.0 + fast::clamp((dot(_1201, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)) - 1.0) * 0.60000002384185791015625, 0.0, 1.0));
            float3 _1226 = ((((((((((((((((precise::min(_296, float3(64.0)) + (_401 * _424)) + (_451 * _474)) + (_501 * _524)) + (_551 * _574)) + (_601 * _624)) + (_651 * _674)) + (_701 * _724)) + (_751 * _774)) + (_801 * _824)) + (_851 * _874)) + (_901 * _924)) + (_951 * _974)) + (_1001 * _1024)) + (_1051 * _1074)) + (_1101 * _1124)) + (_1151 * _1174)) + (_1201 * _1224);
            float _1228 = _307 * 0.00830192863941192626953125;
            float _1229 = 40.799373626708984375 + _357;
            float2 _1233 = float2(_379 * cos(_1229), sin(_1229));
            int2 _1244 = int3(clamp(int2(_291 + ((_1233 - (_377 * dot(_1233, _370))) * _1228)), int2(0), _333), 0).xy;
            float4 _1246 = gDofDistTex.read(uint2(_1244), 0);
            float _1247 = _1246.x;
            float3 _1251 = precise::min(gSceneHdrTex.read(uint2(_1244), 0).xyz, float3(64.0));
            float _1259 = precise::min((abs(1.0 - (_331 / precise::max(_1247, 0.0500000007450580596923828125))) * 34.0) / _348, 14.0) * _308;
            float _1265;
            if (_1247 > _341)
            {
                _1265 = precise::min(_1259, _351);
            }
            else
            {
                _1265 = _1259;
            }
            float _1274 = fast::clamp((_1265 - _1228) + 1.0, 0.0, 1.0) * (1.0 + fast::clamp((dot(_1251, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)) - 1.0) * 0.60000002384185791015625, 0.0, 1.0));
            float _1278 = _307 * 0.00853583030402660369873046875;
            float _1279 = 43.199337005615234375 + _357;
            float2 _1283 = float2(_379 * cos(_1279), sin(_1279));
            int2 _1294 = int3(clamp(int2(_291 + ((_1283 - (_377 * dot(_1283, _370))) * _1278)), int2(0), _333), 0).xy;
            float4 _1296 = gDofDistTex.read(uint2(_1294), 0);
            float _1297 = _1296.x;
            float3 _1301 = precise::min(gSceneHdrTex.read(uint2(_1294), 0).xyz, float3(64.0));
            float _1309 = precise::min((abs(1.0 - (_331 / precise::max(_1297, 0.0500000007450580596923828125))) * 34.0) / _348, 14.0) * _308;
            float _1315;
            if (_1297 > _341)
            {
                _1315 = precise::min(_1309, _351);
            }
            else
            {
                _1315 = _1309;
            }
            float _1324 = fast::clamp((_1315 - _1278) + 1.0, 0.0, 1.0) * (1.0 + fast::clamp((dot(_1301, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)) - 1.0) * 0.60000002384185791015625, 0.0, 1.0));
            float _1328 = _307 * 0.008763493038713932037353515625;
            float _1329 = 45.599300384521484375 + _357;
            float2 _1333 = float2(_379 * cos(_1329), sin(_1329));
            int2 _1344 = int3(clamp(int2(_291 + ((_1333 - (_377 * dot(_1333, _370))) * _1328)), int2(0), _333), 0).xy;
            float4 _1346 = gDofDistTex.read(uint2(_1344), 0);
            float _1347 = _1346.x;
            float3 _1351 = precise::min(gSceneHdrTex.read(uint2(_1344), 0).xyz, float3(64.0));
            float _1359 = precise::min((abs(1.0 - (_331 / precise::max(_1347, 0.0500000007450580596923828125))) * 34.0) / _348, 14.0) * _308;
            float _1365;
            if (_1347 > _341)
            {
                _1365 = precise::min(_1359, _351);
            }
            else
            {
                _1365 = _1359;
            }
            float _1374 = fast::clamp((_1365 - _1328) + 1.0, 0.0, 1.0) * (1.0 + fast::clamp((dot(_1351, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)) - 1.0) * 0.60000002384185791015625, 0.0, 1.0));
            float _1378 = _307 * 0.0089853890240192413330078125;
            float _1379 = 47.999263763427734375 + _357;
            float2 _1383 = float2(_379 * cos(_1379), sin(_1379));
            int2 _1394 = int3(clamp(int2(_291 + ((_1383 - (_377 * dot(_1383, _370))) * _1378)), int2(0), _333), 0).xy;
            float4 _1396 = gDofDistTex.read(uint2(_1394), 0);
            float _1397 = _1396.x;
            float3 _1401 = precise::min(gSceneHdrTex.read(uint2(_1394), 0).xyz, float3(64.0));
            float _1409 = precise::min((abs(1.0 - (_331 / precise::max(_1397, 0.0500000007450580596923828125))) * 34.0) / _348, 14.0) * _308;
            float _1415;
            if (_1397 > _341)
            {
                _1415 = precise::min(_1409, _351);
            }
            else
            {
                _1415 = _1409;
            }
            float _1424 = fast::clamp((_1415 - _1378) + 1.0, 0.0, 1.0) * (1.0 + fast::clamp((dot(_1401, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)) - 1.0) * 0.60000002384185791015625, 0.0, 1.0));
            float _1428 = _307 * 0.00920193456113338470458984375;
            float _1429 = 50.399227142333984375 + _357;
            float2 _1433 = float2(_379 * cos(_1429), sin(_1429));
            int2 _1444 = int3(clamp(int2(_291 + ((_1433 - (_377 * dot(_1433, _370))) * _1428)), int2(0), _333), 0).xy;
            float4 _1446 = gDofDistTex.read(uint2(_1444), 0);
            float _1447 = _1446.x;
            float3 _1451 = precise::min(gSceneHdrTex.read(uint2(_1444), 0).xyz, float3(64.0));
            float _1459 = precise::min((abs(1.0 - (_331 / precise::max(_1447, 0.0500000007450580596923828125))) * 34.0) / _348, 14.0) * _308;
            float _1465;
            if (_1447 > _341)
            {
                _1465 = precise::min(_1459, _351);
            }
            else
            {
                _1465 = _1459;
            }
            float _1474 = fast::clamp((_1465 - _1428) + 1.0, 0.0, 1.0) * (1.0 + fast::clamp((dot(_1451, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)) - 1.0) * 0.60000002384185791015625, 0.0, 1.0));
            float _1478 = _307 * 0.009413502179086208343505859375;
            float _1479 = 52.799190521240234375 + _357;
            float2 _1483 = float2(_379 * cos(_1479), sin(_1479));
            int2 _1494 = int3(clamp(int2(_291 + ((_1483 - (_377 * dot(_1483, _370))) * _1478)), int2(0), _333), 0).xy;
            float4 _1496 = gDofDistTex.read(uint2(_1494), 0);
            float _1497 = _1496.x;
            float3 _1501 = precise::min(gSceneHdrTex.read(uint2(_1494), 0).xyz, float3(64.0));
            float _1509 = precise::min((abs(1.0 - (_331 / precise::max(_1497, 0.0500000007450580596923828125))) * 34.0) / _348, 14.0) * _308;
            float _1515;
            if (_1497 > _341)
            {
                _1515 = precise::min(_1509, _351);
            }
            else
            {
                _1515 = _1509;
            }
            float _1524 = fast::clamp((_1515 - _1478) + 1.0, 0.0, 1.0) * (1.0 + fast::clamp((dot(_1501, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)) - 1.0) * 0.60000002384185791015625, 0.0, 1.0));
            float _1528 = _307 * 0.0096204169094562530517578125;
            float _1529 = 55.199153900146484375 + _357;
            float2 _1533 = float2(_379 * cos(_1529), sin(_1529));
            int2 _1544 = int3(clamp(int2(_291 + ((_1533 - (_377 * dot(_1533, _370))) * _1528)), int2(0), _333), 0).xy;
            float4 _1546 = gDofDistTex.read(uint2(_1544), 0);
            float _1547 = _1546.x;
            float3 _1551 = precise::min(gSceneHdrTex.read(uint2(_1544), 0).xyz, float3(64.0));
            float _1559 = precise::min((abs(1.0 - (_331 / precise::max(_1547, 0.0500000007450580596923828125))) * 34.0) / _348, 14.0) * _308;
            float _1565;
            if (_1547 > _341)
            {
                _1565 = precise::min(_1559, _351);
            }
            else
            {
                _1565 = _1559;
            }
            float _1574 = fast::clamp((_1565 - _1528) + 1.0, 0.0, 1.0) * (1.0 + fast::clamp((dot(_1551, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)) - 1.0) * 0.60000002384185791015625, 0.0, 1.0));
            _1580 = _331;
            _1581 = _341;
            _1582 = (((((((_1226 + (_1251 * _1274)) + (_1301 * _1324)) + (_1351 * _1374)) + (_1401 * _1424)) + (_1451 * _1474)) + (_1501 * _1524)) + (_1551 * _1574)) / float3((((((((((((((((((((((((1.0 + _424) + _474) + _524) + _574) + _624) + _674) + _724) + _774) + _824) + _874) + _924) + _974) + _1024) + _1074) + _1124) + _1174) + _1224) + _1274) + _1324) + _1374) + _1424) + _1474) + _1524) + _1574);
        }
        else
        {
            _1580 = M1PostCB.gFocusDistance;
            _1581 = 0.0;
            _1582 = _296;
        }
        float2 _1583 = in.in_var_TEXCOORD0 - float2(0.5);
        float2 _1584 = _1583 * float2(1.77777779102325439453125, 1.0);
        float _1585 = dot(_1584, _1584);
        bool _1586 = (M1PostCB.gIsFirstDownsample & 1024u) == 0u;
        float3 _1681;
        if (_1586)
        {
            float2 _1595 = _1583 * ((0.002199999988079071044921875 * _1585) * (1.0 + (0.449999988079071044921875 * M1PostCB.gAudioKick)));
            float2 _1598 = in.in_var_TEXCOORD0 + _1595;
            float4 _1600 = gSceneHdrTex.sample(gLinearClamp, _1598, level(0.0));
            float _1601 = _1600.x;
            float2 _1604 = in.in_var_TEXCOORD0 - _1595;
            float4 _1606 = gSceneHdrTex.sample(gLinearClamp, _1604, level(0.0));
            float _1607 = _1606.z;
            float3 _1680;
            if (((M1PostCB.gIsFirstDownsample & 131072u) != 0u) ? _310 : false)
            {
                float _1623 = precise::max(_1580, 0.60000002384185791015625);
                float _1627 = 1.0 - smoothstep(0.5, 2.0, precise::min((abs(1.0 - (_1580 / precise::max(_1581, 0.0500000007450580596923828125))) * 34.0) / _1623, 14.0));
                float2 _1628 = float2(_305);
                int2 _1632 = _305 - int2(1);
                _1680 = _1582 + float3((_1601 - _295.x) * precise::min(_1627, 1.0 - smoothstep(0.5, 2.0, precise::min((abs(1.0 - (_1580 / precise::max(gDofDistTex.read(uint2(int3(clamp(int2(floor(_1598 * _1628)), int2(0), _1632), 0).xy), 0).x, 0.0500000007450580596923828125))) * 34.0) / _1623, 14.0))), 0.0, (_1607 - _295.z) * precise::min(_1627, 1.0 - smoothstep(0.5, 2.0, precise::min((abs(1.0 - (_1580 / precise::max(gDofDistTex.read(uint2(int3(clamp(int2(floor(_1604 * _1628)), int2(0), _1632), 0).xy), 0).x, 0.0500000007450580596923828125))) * 34.0) / _1623, 14.0))));
            }
            else
            {
                _1680 = _1582 + float3(_1601 - _295.x, 0.0, _1607 - _295.z);
            }
            _1681 = _1680;
        }
        else
        {
            _1681 = _1582;
        }
        float3 _1695;
        if (_284)
        {
            _1695 = float3(0.0);
        }
        else
        {
            _1695 = gBloomMip0.sample(gLinearClamp, in.in_var_TEXCOORD0, level(0.0)).xyz;
        }
        float3 _1697;
        _1697 = float3(0.0);
        for (int _1700 = 0; (_1700 < 4) ? _1586 : false; )
        {
            float _1705 = float(_1700);
            float2 _1715 = float2(M1PostCB.gCanvasInvSize.x * (0.008333333767950534820556640625 * (powr(2.2000000476837158203125, _1705) * _307)), 0.0);
            _1697 += ((gBloomMip0.sample(gLinearClamp, (in.in_var_TEXCOORD0 + _1715), level(0.0)).xyz + gBloomMip0.sample(gLinearClamp, (in.in_var_TEXCOORD0 - _1715), level(0.0)).xyz) * (1.0 / (1.0 + (_1705 * 1.60000002384185791015625))));
            _1700++;
            continue;
        }
        float3 _1735 = (_1697 * float3(0.4199999868869781494140625, 0.699999988079071044921875, 1.0)) * (1.0 + (0.4000000059604644775390625 * M1PostCB.gAudioKick));
        float3 _1905;
        if ((_281 & 2u) != 0u)
        {
            float2 _1741 = (float2(0.5) - in.in_var_TEXCOORD0) * 0.4600000083446502685546875;
            float2 _1743 = in.in_var_TEXCOORD0 + (_1741 * 1.0);
            float2 _1747 = smoothstep(float2(0.0), float2(0.07999999821186065673828125), _1743) * smoothstep(float2(0.0), float2(0.07999999821186065673828125), float2(1.0) - _1743);
            float3 _1763 = gBloomMip0.sample(gLinearClamp, fast::clamp(_1743, float2(0.0), float2(1.0)), level(0.0)).xyz;
            float2 _1774 = in.in_var_TEXCOORD0 + (_1741 * 2.0);
            float2 _1778 = smoothstep(float2(0.0), float2(0.07999999821186065673828125), _1774) * smoothstep(float2(0.0), float2(0.07999999821186065673828125), float2(1.0) - _1774);
            float3 _1794 = gBloomMip0.sample(gLinearClamp, fast::clamp(_1774, float2(0.0), float2(1.0)), level(0.0)).xyz;
            float2 _1805 = in.in_var_TEXCOORD0 + (_1741 * 3.0);
            float2 _1809 = smoothstep(float2(0.0), float2(0.07999999821186065673828125), _1805) * smoothstep(float2(0.0), float2(0.07999999821186065673828125), float2(1.0) - _1805);
            float3 _1825 = gBloomMip0.sample(gLinearClamp, fast::clamp(_1805, float2(0.0), float2(1.0)), level(0.0)).xyz;
            float2 _1836 = in.in_var_TEXCOORD0 + (_1741 * 4.0);
            float2 _1840 = smoothstep(float2(0.0), float2(0.07999999821186065673828125), _1836) * smoothstep(float2(0.0), float2(0.07999999821186065673828125), float2(1.0) - _1836);
            float3 _1856 = gBloomMip0.sample(gLinearClamp, fast::clamp(_1836, float2(0.0), float2(1.0)), level(0.0)).xyz;
            float3 _1865 = (((_1735 + ((_1763 * float3(0.89999997615814208984375, 0.550000011920928955078125, 1.0)) * (((powr(1.0 - fast::clamp(length(float2(0.5) - _1743) * 1.41421353816986083984375, 0.0, 1.0), 8.0) * (_1747.x * _1747.y)) * fast::clamp((dot(_1763, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)) - 1.14999997615814208984375) * 0.64999997615814208984375, 0.0, 1.0)) * 0.23999999463558197021484375))) + ((_1794 * float3(0.449999988079071044921875, 0.949999988079071044921875, 0.85000002384185791015625)) * (((powr(1.0 - fast::clamp(length(float2(0.5) - _1774) * 1.41421353816986083984375, 0.0, 1.0), 8.0) * (_1778.x * _1778.y)) * fast::clamp((dot(_1794, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)) - 1.14999997615814208984375) * 0.64999997615814208984375, 0.0, 1.0)) * 0.23999999463558197021484375))) + ((_1825 * float3(1.0, 0.800000011920928955078125, 0.449999988079071044921875)) * (((powr(1.0 - fast::clamp(length(float2(0.5) - _1805) * 1.41421353816986083984375, 0.0, 1.0), 8.0) * (_1809.x * _1809.y)) * fast::clamp((dot(_1825, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)) - 1.14999997615814208984375) * 0.64999997615814208984375, 0.0, 1.0)) * 0.23999999463558197021484375))) + ((_1856 * float3(0.550000011920928955078125, 0.699999988079071044921875, 1.0)) * (((powr(1.0 - fast::clamp(length(float2(0.5) - _1836) * 1.41421353816986083984375, 0.0, 1.0), 8.0) * (_1840.x * _1840.y)) * fast::clamp((dot(_1856, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)) - 1.14999997615814208984375) * 0.64999997615814208984375, 0.0, 1.0)) * 0.23999999463558197021484375));
            float2 _1873 = float2(1.0) - in.in_var_TEXCOORD0;
            float2 _1875 = (in.in_var_TEXCOORD0 + float2(-0.5)) * 0.0350000001490116119384765625;
            float4 _1879 = gBloomMip0.sample(gLinearClamp, _1873, level(0.0));
            _1905 = _1865 + (float3(gBloomMip0.sample(gLinearClamp, fast::clamp(_1873 + _1875, float2(0.0), float2(1.0)), level(0.0)).x, _1879.y, gBloomMip0.sample(gLinearClamp, fast::clamp(_1873 - _1875, float2(0.0), float2(1.0)), level(0.0)).z) * ((powr(1.0 - fast::clamp(abs(sqrt(_1585) - 0.36000001430511474609375) * 9.0, 0.0, 1.0), 3.0) * fast::clamp((dot(_1879.xyz, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)) - 1.14999997615814208984375) * 0.64999997615814208984375, 0.0, 1.0)) * 0.1599999964237213134765625));
        }
        else
        {
            _1905 = _1735;
        }
        float3 _1914;
        if (_284)
        {
            _1914 = float3(0.0);
        }
        else
        {
            _1914 = gBloomHaloA.sample(gLinearClamp, in.in_var_TEXCOORD0, level(0.0)).xyz;
        }
        float3 _1923;
        if (_284)
        {
            _1923 = float3(0.0);
        }
        else
        {
            _1923 = gBloomHaloB.sample(gLinearClamp, in.in_var_TEXCOORD0, level(0.0)).xyz;
        }
        float _1935;
        if (_286 <= 1u)
        {
            _1935 = 1.0;
        }
        else
        {
            float _1934;
            if (_286 == 3u)
            {
                _1934 = 2.5357139110565185546875;
            }
            else
            {
                _1934 = (_286 == 4u) ? 2.2184069156646728515625 : 1.55355703830718994140625;
            }
            _1935 = _1934;
        }
        float3 _1963 = float3(M1PostCB.gGrade1.w, M1PostCB.gGrade2.xy);
        float3 _2374;
        do
        {
            float3 _1982 = precise::max(precise::max(powr(precise::max(((((((_1681 + (_1695 * M1PostCB.gBloomIntensity)) + (_1905 * 0.01200000010430812835693359375)) + ((((_1914 + _1923) * 0.5) * float3(0.0500000007450580596923828125, 0.01200000010430812835693359375, 0.00200000009499490261077880859375)) * _1935)) * M1PostCB.gPreExposure) * fast::clamp(1.13999998569488525390625 - (M1PostCB.gVignetteStrength * _1585), 0.0, 1.0)) * M1PostCB.gGrade0.xyz) + M1PostCB.gGrade1.xyz, float3(0.0)) + float3(9.9999999747524270787835121154785e-07), _1963) - powr(float3(9.9999999747524270787835121154785e-07), _1963), float3(0.0)), float3(0.0));
            float _1983 = _1982.x;
            float _1984 = _1982.y;
            float _1985 = _1982.z;
            if (precise::max(_1983, precise::max(_1984, _1985)) <= 0.0)
            {
                _2374 = float3(0.0);
                break;
            }
            float _1991 = dot(_1982, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875));
            float _1992 = precise::max(_1991, 0.0);
            float _1998 = (_1992 * (_1992 + 0.019175000488758087158203125)) / ((_1992 * (_1992 + 0.20246799290180206298828125)) + 0.065481998026371002197265625);
            float _2002 = precise::max(_1998, precise::min(0.994000017642974853515625, 0.5 * (_1998 + 0.995999991893768310546875)));
            float3 _2005 = _1982 * (_1998 / precise::max(_1991, 9.9999997473787516355514526367188e-06));
            float _2010 = precise::max(_2005.x, precise::max(_2005.y, _2005.z));
            bool _2015;
            if (_1998 <= 0.3499999940395355224609375)
            {
                _2015 = _2010 <= _2002;
            }
            else
            {
                _2015 = false;
            }
            if (_2015)
            {
                _2374 = _2005;
                break;
            }
            float3 _2030;
            if (_2010 > _2002)
            {
                _2030 = mix(_2005, float3(_1998), float3(fast::clamp(((_2010 - _2002) / precise::max(_2010 - _1998, 9.9999997473787516355514526367188e-05)) * 0.64999997615814208984375, 0.0, 1.0)));
            }
            else
            {
                _2030 = _2005;
            }
            float3 _2031 = precise::max(_1982, float3(0.0));
            float3 _2041 = mix(_2030, (_2031 * (_2031 + float3(0.019175000488758087158203125))) / ((_2031 * (_2031 + float3(0.20246799290180206298828125))) + float3(0.065481998026371002197265625)), float3(0.23999999463558197021484375 * smoothstep(0.3499999940395355224609375, 0.980000019073486328125, _1998)));
            float3 _2059 = powr(precise::max(float3(((0.4122214615345001220703125 * _1983) + (0.536332547664642333984375 * _1984)) + (0.0514459945261478424072265625 * _1985), ((0.21190349757671356201171875 * _1983) + (0.680699527263641357421875 * _1984)) + (0.10739696025848388671875 * _1985), ((0.0883024632930755615234375 * _1983) + (0.28171885013580322265625 * _1984)) + (0.629978716373443603515625 * _1985)), float3(0.0)), float3(0.3333333432674407958984375));
            float _2060 = _2059.x;
            float _2061 = _2059.y;
            float _2062 = _2059.z;
            float3 _2094 = powr(precise::max(float3(((0.4122214615345001220703125 * _2041.x) + (0.536332547664642333984375 * _2041.y)) + (0.0514459945261478424072265625 * _2041.z), ((0.21190349757671356201171875 * _2041.x) + (0.680699527263641357421875 * _2041.y)) + (0.10739696025848388671875 * _2041.z), ((0.0883024632930755615234375 * _2041.x) + (0.28171885013580322265625 * _2041.y)) + (0.629978716373443603515625 * _2041.z)), float3(0.0)), float3(0.3333333432674407958984375));
            float _2095 = _2094.x;
            float _2097 = _2094.y;
            float _2100 = _2094.z;
            float _2102 = ((0.2104542553424835205078125 * _2095) + (0.793617784976959228515625 * _2097)) - (0.004072046838700771331787109375 * _2100);
            float2 _2114 = float3(_273, ((1.9779984951019287109375 * _2060) - (2.428592205047607421875 * _2061)) + (0.4505937099456787109375 * _2062), ((0.025904037058353424072265625 * _2060) + (0.782771766185760498046875 * _2061)) - (0.8086757659912109375 * _2062)).yz;
            float _2115 = length(_2114);
            float _2117 = length(float3(_2102, ((1.9779984951019287109375 * _2095) - (2.428592205047607421875 * _2097)) + (0.4505937099456787109375 * _2100), ((0.025904037058353424072265625 * _2095) + (0.782771766185760498046875 * _2097)) - (0.8086757659912109375 * _2100)).yz);
            bool _2122;
            if ((isunordered(_2115, 9.9999997473787516355514526367188e-06) || _2115 >= 9.9999997473787516355514526367188e-06))
            {
                _2122 = _2117 < 9.9999997473787516355514526367188e-06;
            }
            else
            {
                _2122 = true;
            }
            if (_2122)
            {
                _2374 = fast::clamp(_2041, float3(0.0), float3(_2002));
                break;
            }
            float2 _2128 = _2114 / float2(_2115);
            float _2137;
            if (_2102 > powr(precise::max(_2002, 0.0), 0.3333333432674407958984375))
            {
                _2137 = powr(precise::max(_1998, 0.0), 0.3333333432674407958984375);
            }
            else
            {
                _2137 = _2102;
            }
            float2 _2138 = _2128 * _2117;
            float _2139 = _2138.x;
            float _2140 = _2138.y;
            float _2144 = (_2137 + (0.3963377773761749267578125 * _2139)) + (0.21580375730991363525390625 * _2140);
            float _2148 = (_2137 - (0.1055613458156585693359375 * _2139)) - (0.06385417282581329345703125 * _2140);
            float _2152 = (_2137 - (0.089484177529811859130859375 * _2139)) - (1.2914855480194091796875 * _2140);
            float _2154 = (_2144 * _2144) * _2144;
            float _2156 = (_2148 * _2148) * _2148;
            float _2158 = (_2152 * _2152) * _2152;
            float _2163 = ((4.076741695404052734375 * _2154) - (3.30771160125732421875 * _2156)) + (0.2309699356555938720703125 * _2158);
            float _2168 = (((-1.26843798160552978515625) * _2154) + (2.60975742340087890625 * _2156)) - (0.341319382190704345703125 * _2158);
            float _2173 = (((-0.0041960864327847957611083984375) * _2154) - (0.70341861248016357421875 * _2156)) + (1.7076146602630615234375 * _2158);
            float _2176 = precise::min(_2163, precise::min(_2168, _2173));
            bool _2183;
            if ((isunordered(_2176, 0.0) || _2176 >= 0.0))
            {
                _2183 = precise::max(_2163, precise::max(_2168, _2173)) > _2002;
            }
            else
            {
                _2183 = true;
            }
            float3 _2371;
            if (_2183)
            {
                float2 _2187 = _2128 * (_2117 * 0.5);
                float _2188 = _2187.x;
                float _2189 = _2187.y;
                float _2193 = (_2137 + (0.3963377773761749267578125 * _2188)) + (0.21580375730991363525390625 * _2189);
                float _2197 = (_2137 - (0.1055613458156585693359375 * _2188)) - (0.06385417282581329345703125 * _2189);
                float _2201 = (_2137 - (0.089484177529811859130859375 * _2188)) - (1.2914855480194091796875 * _2189);
                float _2203 = (_2193 * _2193) * _2193;
                float _2205 = (_2197 * _2197) * _2197;
                float _2207 = (_2201 * _2201) * _2201;
                float _2212 = ((4.076741695404052734375 * _2203) - (3.30771160125732421875 * _2205)) + (0.2309699356555938720703125 * _2207);
                float _2217 = (((-1.26843798160552978515625) * _2203) + (2.60975742340087890625 * _2205)) - (0.341319382190704345703125 * _2207);
                float _2222 = (((-0.0041960864327847957611083984375) * _2203) - (0.70341861248016357421875 * _2205)) + (1.7076146602630615234375 * _2207);
                bool _2231;
                if (precise::min(_2212, precise::min(_2217, _2222)) >= 0.0)
                {
                    _2231 = precise::max(_2212, precise::max(_2217, _2222)) <= _2002;
                }
                else
                {
                    _2231 = false;
                }
                float _2232 = _2231 ? 1.0 : 0.5;
                float _2233 = _2231 ? 0.5 : 0.0;
                float _2235 = 0.5 * (_2233 + _2232);
                float2 _2237 = _2128 * (_2117 * _2235);
                float _2243 = (_2137 + (0.3963377773761749267578125 * _2237.x)) + (0.21580375730991363525390625 * _2237.y);
                float _2247 = (_2137 - (0.1055613458156585693359375 * _2237.x)) - (0.06385417282581329345703125 * _2237.y);
                float _2251 = (_2137 - (0.089484177529811859130859375 * _2237.x)) - (1.2914855480194091796875 * _2237.y);
                float _2253 = (_2243 * _2243) * _2243;
                float _2255 = (_2247 * _2247) * _2247;
                float _2257 = (_2251 * _2251) * _2251;
                float _2262 = ((4.076741695404052734375 * _2253) - (3.30771160125732421875 * _2255)) + (0.2309699356555938720703125 * _2257);
                float _2267 = (((-1.26843798160552978515625) * _2253) + (2.60975742340087890625 * _2255)) - (0.341319382190704345703125 * _2257);
                float _2272 = (((-0.0041960864327847957611083984375) * _2253) - (0.70341861248016357421875 * _2255)) + (1.7076146602630615234375 * _2257);
                bool _2281;
                if (precise::min(_2262, precise::min(_2267, _2272)) >= 0.0)
                {
                    _2281 = precise::max(_2262, precise::max(_2267, _2272)) <= _2002;
                }
                else
                {
                    _2281 = false;
                }
                float _2283 = _2281 ? _2235 : _2233;
                float _2285 = 0.5 * (_2283 + (_2281 ? _2232 : _2235));
                float2 _2287 = _2128 * (_2117 * _2285);
                float _2293 = (_2137 + (0.3963377773761749267578125 * _2287.x)) + (0.21580375730991363525390625 * _2287.y);
                float _2297 = (_2137 - (0.1055613458156585693359375 * _2287.x)) - (0.06385417282581329345703125 * _2287.y);
                float _2301 = (_2137 - (0.089484177529811859130859375 * _2287.x)) - (1.2914855480194091796875 * _2287.y);
                float _2303 = (_2293 * _2293) * _2293;
                float _2305 = (_2297 * _2297) * _2297;
                float _2307 = (_2301 * _2301) * _2301;
                float _2312 = ((4.076741695404052734375 * _2303) - (3.30771160125732421875 * _2305)) + (0.2309699356555938720703125 * _2307);
                float _2317 = (((-1.26843798160552978515625) * _2303) + (2.60975742340087890625 * _2305)) - (0.341319382190704345703125 * _2307);
                float _2322 = (((-0.0041960864327847957611083984375) * _2303) - (0.70341861248016357421875 * _2305)) + (1.7076146602630615234375 * _2307);
                bool _2331;
                if (precise::min(_2312, precise::min(_2317, _2322)) >= 0.0)
                {
                    _2331 = precise::max(_2312, precise::max(_2317, _2322)) <= _2002;
                }
                else
                {
                    _2331 = false;
                }
                float2 _2334 = _2128 * (_2117 * (_2331 ? _2285 : _2283));
                float _2340 = (_2137 + (0.3963377773761749267578125 * _2334.x)) + (0.21580375730991363525390625 * _2334.y);
                float _2344 = (_2137 - (0.1055613458156585693359375 * _2334.x)) - (0.06385417282581329345703125 * _2334.y);
                float _2348 = (_2137 - (0.089484177529811859130859375 * _2334.x)) - (1.2914855480194091796875 * _2334.y);
                float _2350 = (_2340 * _2340) * _2340;
                float _2352 = (_2344 * _2344) * _2344;
                float _2354 = (_2348 * _2348) * _2348;
                _2371 = float3(((4.076741695404052734375 * _2350) - (3.30771160125732421875 * _2352)) + (0.2309699356555938720703125 * _2354), (((-1.26843798160552978515625) * _2350) + (2.60975742340087890625 * _2352)) - (0.341319382190704345703125 * _2354), (((-0.0041960864327847957611083984375) * _2350) - (0.70341861248016357421875 * _2352)) + (1.7076146602630615234375 * _2354));
            }
            else
            {
                _2371 = float3(_2163, _2168, _2173);
            }
            _2374 = fast::clamp(_2371, float3(0.0), float3(_2002));
            break;
        } while(false);
        float3 _2375 = precise::max(_2374, float3(0.0));
        float3 _2382 = mix(_2375 * 12.9200000762939453125, (powr(precise::max(_2375, float3(9.9999999747524270787835121154785e-07)), float3(0.4166666567325592041015625)) * 1.05499994754791259765625) - float3(0.054999999701976776123046875), step(float3(0.003130800090730190277099609375), _2375));
        float3 _2389 = precise::max(mix(float3(dot(_2382, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875))), _2382, float3(M1PostCB.gGrade0.w)), float3(0.0));
        float _2391 = fast::clamp(dot(_2389, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)), 0.0, 1.0);
        float _2392 = 1.0 - _2391;
        float3 _2403 = precise::max((_2389 * mix(float3(1.0), float3(M1PostCB.gGrade2.zw, M1PostCB.gGrade3.x), float3((_2392 * _2392) * smoothstep(0.0, 0.0599999986588954925537109375, _2391)))) * mix(float3(1.0), M1PostCB.gGrade3.yzw, float3(_2391 * _2391)), float3(0.0));
        float _2404 = _2403.x;
        float _2414;
        if (_2404 <= 0.959999978542327880859375)
        {
            _2414 = _2404;
        }
        else
        {
            _2414 = 0.959999978542327880859375 + (0.0379999987781047821044921875 * precise::tanh((_2404 - 0.959999978542327880859375) * 26.3157901763916015625));
        }
        float _2415 = _2403.y;
        float _2425;
        if (_2415 <= 0.959999978542327880859375)
        {
            _2425 = _2415;
        }
        else
        {
            _2425 = 0.959999978542327880859375 + (0.0379999987781047821044921875 * precise::tanh((_2415 - 0.959999978542327880859375) * 26.3157901763916015625));
        }
        float _2426 = _2403.z;
        float _2436;
        if (_2426 <= 0.959999978542327880859375)
        {
            _2436 = _2426;
        }
        else
        {
            _2436 = 0.959999978542327880859375 + (0.0379999987781047821044921875 * precise::tanh((_2426 - 0.959999978542327880859375) * 26.3157901763916015625));
        }
        float3 _2437 = float3(_2414, _2425, _2436);
        float _2439 = fast::clamp(dot(_2437, float3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875)), 0.0, 1.0);
        float2 _2440 = _291 * 0.5;
        uint _2444 = M1PostCB.gDitherSeed ^ 625341585u;
        uint _2459 = M1PostCB.gDitherSeed ^ 3144846632u;
        float _2478 = ((((fract(52.98291778564453125 * fract(dot((_2440 + float2(7.0)) + float2(float(_2444 & 1023u) * 5.588237762451171875, float((_2444 >> 10u) & 1023u) * 3.141590118408203125), float2(0.067110560834407806396484375, 0.005837149918079376220703125)))) - fract(52.98291778564453125 * fract(dot((_2440 + float2(24.0, 38.0)) + float2(float(_2459 & 1023u) * 5.588237762451171875, float((_2459 >> 10u) & 1023u) * 3.141590118408203125), float2(0.067110560834407806396484375, 0.005837149918079376220703125))))) * 0.01400000043213367462158203125) * _2439) * (1.0 - _2439)) * 4.0;
        float _2488;
        if (_2478 > 0.0)
        {
            _2488 = _2478 * fast::clamp((0.999499976634979248046875 - precise::max(_2414, precise::max(_2425, _2436))) * 71.42856597900390625, 0.0, 1.0);
        }
        else
        {
            _2488 = _2478;
        }
        _2540 = fast::clamp(_2437 + float3(_2488), float3(0.0), float3(0.999499976634979248046875));
    }
    float3 _2579;
    if ((M1PostCB.gIsFirstDownsample & 65536u) == 0u)
    {
        uint _2560 = M1PostCB.gDitherSeed ^ 2654435769u;
        _2579 = fast::clamp(_2540 + float3((fract(52.98291778564453125 * fract(dot(_291 + float2(float(M1PostCB.gDitherSeed & 1023u) * 5.588237762451171875, float((M1PostCB.gDitherSeed >> 10u) & 1023u) * 3.141590118408203125), float2(0.067110560834407806396484375, 0.005837149918079376220703125)))) - fract(52.98291778564453125 * fract(dot((_291 + float2(17.0, 31.0)) + float2(float(_2560 & 1023u) * 5.588237762451171875, float((_2560 >> 10u) & 1023u) * 3.141590118408203125), float2(0.067110560834407806396484375, 0.005837149918079376220703125))))) * 0.000977517105638980865478515625), float3(0.0), float3(1.0));
    }
    else
    {
        _2579 = _2540;
    }
    out.out_var_SV_Target = float4(_2579, 1.0);
    return out;
}
