#include <metal_stdlib>
#include <simd/simd.h>

using namespace metal;

struct type_M1TensorSubCB
{
    float gFilmTime;
    float gRevealOpen01;
    uint gMidnight;
    uint gSeed;
};

kernel void CSLiveTensorSub(constant type_M1TensorSubCB& M1TensorSubCB [[buffer(0)]], texture2d<float, access::write> gOutTensorTex [[texture(0)]], uint3 gl_GlobalInvocationID [[thread_position_in_grid]])
{
    do
    {
        bool _54;
        if (gl_GlobalInvocationID.x < 320u)
        {
            _54 = gl_GlobalInvocationID.y >= 180u;
        }
        else
        {
            _54 = true;
        }
        if (_54)
        {
            break;
        }
        float2 _60 = (float2(gl_GlobalInvocationID.xy) + float2(0.5)) * float2(0.00312500004656612873077392578125, 0.0055555556900799274444580078125);
        gOutTensorTex.write(float4(float3(0.0350000001490116119384765625, 0.04500000178813934326171875, 0.054999999701976776123046875) + ((float3(0.0040000001899898052215576171875, 0.008000000379979610443115234375, 0.007000000216066837310791015625) * (0.5 + ((0.5 * sin((_60.x * 6.283185482025146484375) + (M1TensorSubCB.gFilmTime * 0.25))) * cos(_60.y * 6.283185482025146484375)))) * (0.5 + (0.5 * M1TensorSubCB.gRevealOpen01))), 0.5), uint2(gl_GlobalInvocationID.xy));
        break;
    } while(false);
}
