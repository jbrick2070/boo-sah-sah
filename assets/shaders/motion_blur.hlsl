// Camera and object motion blur for the film camera (src/render/motion_blur.cpp).
// One pass over the scene's HDR picture, before bloom, depth of field, grading and any text. It reads the
// motion vectors the renderer already writes for DLSS, scaled from the frame's own duration to the shutter's.

cbuffer MotionBlurCB : register(b0) {
    uint2 gCanvas;       // size of the picture, pixels
    uint2 gMotionSize;   // size of the motion vectors (the DLSS input size, or the canvas)
    float gShutter;      // shutter time / frame time
    float gMaxPixels;    // longest blur, canvas pixels
    float2 gPad;
};

Texture2D<float4>   gScene    : register(t0); // copy of the picture before this pass
Texture2D<float2>   gMotion   : register(t1); // previous - current position, motion-buffer pixels
Texture2D<float>    gDistance : register(t2);
RWTexture2D<float4> gOut      : register(u0);
SamplerState gLinearClamp     : register(s0);

static const uint kTaps = 14u;

// Blur streak through a canvas pixel, in canvas pixels, no longer than the clamp.
float2 streak(int2 p) {
    int2 q = int2((float2(clamp(p, int2(0, 0), int2(gCanvas) - 1)) + 0.5) * float2(gMotionSize) / float2(gCanvas));
    float2 v = gMotion.Load(int3(q, 0)) * float2(gCanvas) / float2(gMotionSize) * gShutter;
    float len = length(v);
    return v * (min(len, gMaxPixels) / max(len, 1e-4));
}

[numthreads(8, 8, 1)]
void CSMotionBlur(uint3 id : SV_DispatchThreadID) {
    if (any(id.xy >= gCanvas)) return;
    int2 p = int2(id.xy);
    float2 own = streak(p);
    // A fast object also smears over its slower surroundings: find the longest streak that could reach here.
    static const int2 kRing[8] = { int2(2,0), int2(-2,0), int2(0,2), int2(0,-2), int2(1,1), int2(-1,1), int2(1,-1), int2(-1,-1) };
    float2 longest = own;
    [unroll] for (uint k = 0u; k < 8u; ++k) {
        float2 v = streak(p + int2(float2(kRing[k]) * gMaxPixels * 0.22));
        if (dot(v, v) > dot(longest, longest)) longest = v;
    }
    float4 centre = gScene.Load(int3(p, 0));
    if (dot(longest, longest) < 0.5) {         // under about 0.7 pixels: keep the sharp picture
#ifdef BOO_BLUR_TO_NEW_TEXTURE
        gOut[id.xy] = centre;                  // the Mac player keeps its scene texture read-only
#endif
        return;
    }
    float centreDistance = max(gDistance.Load(int3(p, 0)), 0.05);
    float centreHalf = 0.5 * length(own);
    float jitter = frac(52.9829189 * frac(dot(float2(p), float2(0.06711056, 0.00583715)))) - 0.5;
    // An even number, no further apart than the longest streak needs: 14 for the longest allowed.
    uint taps = clamp(2u * uint(ceil(length(longest) * float(kTaps) / (2.0 * gMaxPixels))), 4u, kTaps);
    float3 sum = min(centre.rgb, 64.0);
    float weight = 1.0;
    [loop] for (uint i = 0u; i < taps; ++i) {
        float t = (float(i) + 0.5 + jitter) / float(taps) - 0.5;   // the shutter is centred on the frame
        float2 offset = ((i & 1u) != 0u ? longest : own) * t;
        float2 at = float2(p) + 0.5 + offset;
        int2 q = clamp(int2(at), int2(0, 0), int2(gCanvas) - 1);
        float reach = length(offset);
        float d = max(gDistance.Load(int3(q, 0)), 0.05);
        // In front of this pixel the tap only counts if its own streak reaches here; behind it, or level with
        // it, this pixel's streak decides. So a subject the camera follows stays sharp against a moving city.
        float nearer = saturate((centreDistance - d) / (0.04 * centreDistance));
        float tapReach = saturate(0.5 * length(streak(q)) - reach + 1.0);
        float ownReach = saturate(centreHalf - reach + 1.0);
        float w = lerp(ownReach, tapReach, nearer);
        sum += min(gScene.SampleLevel(gLinearClamp, at / float2(gCanvas), 0.0).rgb, 64.0) * w;
        weight += w;
    }
    gOut[id.xy] = float4(sum / weight, centre.a);
}
