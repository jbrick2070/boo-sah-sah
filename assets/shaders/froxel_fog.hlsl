// Stateless 96x54x48 HG+Draine Froxel Volumetric Fog (BOO SAH SAH 2.4.0.0)
// Entry points:
//   - CSInject    (cs_6_5, -DBOO_FOG_INJECT=1)    : 2 static-IGN substeps + 1 RayQuery (mask 0x01, CULL_NON_OPAQUE) + practical lights
//   - CSFilter    (cs_6_0, -DBOO_FOG_FILTER=1)    : separable [0.25, 0.5, 0.25] filter along X/Y/Z
//   - CSIntegrate (cs_6_0, -DBOO_FOG_INTEGRATE=1) : exact exponential front-to-back transmittance + in-scattering accumulation
//   - CSComposite (cs_6_0, -DBOO_FOG_COMPOSITE=1) : nearest physical depth lookup + alpha-preserving HDR composite

#include "city_lights.hlsli"
#include "fog_common.hlsli"
#include "cloud_common.hlsli"

cbuffer FroxelFogCB : register(b0) {
    float3 gEye;            float  gTanHalfFovY;
    float3 gRight;          float  gAspect;
    float3 gUp;             float  gZNear;
    float3 gForward;        float  gZFar;
    float3 gSunDir;         float  gDaylight;
    float3 gSunRadiance;    float  gTime;
    float3 gAmbientSky;     float  gDensityScale;
    float4 gPhaseParams;    // (gHG, gD, alpha, wD)
    float4 gTaipeiKit;      // (tx, ty, tz, 0.08/s)
    float3 gFogTint;        float  gUnitsPerMeter;
    uint   gAct;
    uint   gShowFlags;
    uint   gCanvasW;
    uint   gCanvasH;
    uint   gFogFlags;       // bit 0: practicals, bit 1: harbor broad skylight, bit 2: reduced motion, bit 3: weather lighting
    float  gAudioLow;
    uint   gPad0;
    uint   gPad1;
    float4 gPadVec[4];
};

cbuffer FilterAxisCB : register(b1) {
    uint gFilterAxis;
};

#if defined(BOO_FOG_INJECT)
RaytracingAccelerationStructure      gTlas           : register(t0);
StructuredBuffer<CityPracticalLight> gCityLights     : register(t1);
StructuredBuffer<uint>               gCityLightCells : register(t2);
RWTexture3D<float4>                  gVolumeOut      : register(u0);
#elif defined(BOO_FOG_FILTER) || defined(BOO_FOG_INTEGRATE)
Texture3D<float4>                    gVolumeIn       : register(t3);
RWTexture3D<float4>                  gVolumeOut      : register(u0);
#elif defined(BOO_FOG_COMPOSITE)
Texture3D<float4>                    gVolumeIn       : register(t3);
Texture2D<float>                     gSceneDepth     : register(t4);
RWTexture2D<float4>                  gSceneHdr       : register(u1);
SamplerState                         gLinearClamp    : register(s0);
#endif

float3 froxelRayDir(float2 uv) {
    float2 ndc = float2(uv.x * 2.0f - 1.0f, 1.0f - uv.y * 2.0f);
    return normalize(gForward + (gRight * ndc.x * gAspect + gUp * ndc.y) * gTanHalfFovY);
}

#if defined(BOO_FOG_INJECT)
// Static 3D interleaved gradient noise (zero frame index -> 100% repeat-seek deterministic).
float fogStaticIgn(uint3 id) {
    float2 p = float2((float)id.x + (float)id.z * 5.588238f, (float)id.y + (float)id.z * 3.14159f);
    return frac(52.9829189f * frac(0.06711056f * p.x + 0.00583715f * p.y));
}

[numthreads(8, 6, 4)]
void CSInject(uint3 id : SV_DispatchThreadID) {
    if (id.x >= kFogGridW || id.y >= kFogGridH || id.z >= kFogGridD) return;

    float2 uv = (float2(id.xy) + 0.5f) / float2((float)kFogGridW, (float)kFogGridH);
    float3 rayDir = froxelRayDir(uv);
    float cosView = max(dot(rayDir, gForward), 0.1f);

    float z0 = fogSliceZ((float)id.z, gZNear, gZFar);
    float z1 = fogSliceZ((float)(id.z + 1u), gZNear, gZFar);
    float ign = fogStaticIgn(id);

    // One visibility RayQuery per froxel (ignoring alpha-tested cutouts per Astra tie-break:
    // shadow mask 0x01 + RAY_FLAG_CULL_NON_OPAQUE + ACCEPT_FIRST_HIT_AND_END_SEARCH).
    float sunVis = 1.0f;
    bool harbor = (gFogFlags & 2u) != 0u;
    float zMid = lerp(z0, z1, 0.25f + 0.50f * ign);
    float3 pMid = gEye + rayDir * (zMid / cosView);
    if (!harbor && !fogInsideDawnBathroom(pMid)) {
        RayDesc ray;
        ray.Origin = pMid;
        ray.Direction = gSunDir;
        ray.TMin = 0.05f;
        ray.TMax = 80.0f;
        RayQuery<RAY_FLAG_SKIP_PROCEDURAL_PRIMITIVES | RAY_FLAG_CULL_NON_OPAQUE | RAY_FLAG_ACCEPT_FIRST_HIT_AND_END_SEARCH> q;
        q.TraceRayInline(gTlas, RAY_FLAG_CULL_NON_OPAQUE | RAY_FLAG_ACCEPT_FIRST_HIT_AND_END_SEARCH, 0x01u, ray);
        q.Proceed();
        sunVis = (q.CommittedStatus() == COMMITTED_TRIANGLE_HIT) ? 0.0f : 1.0f;
    }

    bool reducedMotion = (gFogFlags & 4u) != 0u;
    bool weatherLighting = (gFogFlags & 8u) != 0u;
    float cloudTrans = cloudKeyTransmissionFor(pMid, gSunDir, gTime, gDaylight, weatherLighting, reducedMotion);

    float phase = fogPhaseHgDraine(dot(rayDir, gSunDir), gPhaseParams);
    float sunGain = lerp(0.45f, 0.92f, saturate(gDaylight)) * (0.92f + 0.16f * gAudioLow);
    if (harbor) sunGain *= 0.62f;
    float3 sunScatter = gSunRadiance * (sunVis * cloudTrans * phase * sunGain);
    if ((gShowFlags & 2u) != 0u) {
        sunScatter = lerp(sunScatter, float3(0.62f, 0.32f, 0.84f) * dot(sunScatter, float3(0.2126f, 0.7152f, 0.0722f)), 0.30f);
    }

    bool doPracticals = (gFogFlags & 1u) != 0u;
    uint lightSet = cityLightSetForAct(gAct);
    float nightWeight = smoothstep(0.68f, 0.08f, gDaylight);

    float3 sumScatter = 0.0f.xxx;
    float sumExtinct = 0.0f;
    // Two deterministic stratified substeps across [z0, z1]
    [unroll] for (uint sub = 0u; sub < 2u; ++sub) {
        float jitter = frac(ign + (float)sub * 0.5f);
        float u = ((float)sub + 0.25f + 0.50f * jitter) * 0.5f;
        float viewZSub = lerp(z0, z1, u);
        float sWorld = viewZSub / cosView;
        float3 p = gEye + rayDir * sWorld;
        float sigmaT = fogMediumExtinction(p, gAct, gShowFlags, gDaylight, gDensityScale);

        float3 localScatter = gAmbientSky + sunScatter;
        float pracFade = 1.0f - smoothstep(70.0f, 88.0f, viewZSub);
        if (doPracticals && nightWeight > 0.001f && sigmaT > 1e-6f && pracFade > 0.001f) {
            float3 lightSpacePos = worldToCityLightSpace(p, lightSet, gTaipeiKit);
            float3 prac = cityPracticalFogScatter(gCityLights, gCityLightCells, lightSet, lightSpacePos, rayDir);
            localScatter += prac * (nightWeight * 1.45f * pracFade);
        }

        sumScatter += (localScatter * gFogTint) * (sigmaT * 0.5f);
        sumExtinct += sigmaT * 0.5f;
    }

    gVolumeOut[id] = float4(max(sumScatter, 0.0f.xxx), max(sumExtinct, 0.0f));
}
#endif

#if defined(BOO_FOG_FILTER)
[numthreads(8, 6, 4)]
void CSFilter(uint3 id : SV_DispatchThreadID) {
    if (id.x >= kFogGridW || id.y >= kFogGridH || id.z >= kFogGridD) return;
    int3 p = int3(id);
    int3 maxC = int3((int)kFogGridW - 1, (int)kFogGridH - 1, (int)kFogGridD - 1);
    int3 d = (gFilterAxis == 0u) ? int3(1, 0, 0) : ((gFilterAxis == 1u) ? int3(0, 1, 0) : int3(0, 0, 1));
    int3 pLo = clamp(p - d, int3(0, 0, 0), maxC);
    int3 pHi = clamp(p + d, int3(0, 0, 0), maxC);

    float4 vLo = gVolumeIn.Load(int4(pLo, 0));
    float4 vC  = gVolumeIn.Load(int4(p,   0));
    float4 vHi = gVolumeIn.Load(int4(pHi, 0));
    gVolumeOut[id] = 0.25f * vLo + 0.50f * vC + 0.25f * vHi;
}
#endif

#if defined(BOO_FOG_INTEGRATE)
[numthreads(8, 6, 1)]
void CSIntegrate(uint3 id : SV_DispatchThreadID) {
    if (id.x >= kFogGridW || id.y >= kFogGridH) return;

    float2 uv = (float2(id.xy) + 0.5f) / float2((float)kFogGridW, (float)kFogGridH);
    float3 rayDir = froxelRayDir(uv);
    float cosView = max(dot(rayDir, gForward), 0.1f);

    float3 accScatter = 0.0f.xxx;
    float accTrans = 1.0f;
    float zPrev = fogSliceZ(0.0f, gZNear, gZFar);

    [loop] for (uint k = 0u; k < kFogGridD; ++k) {
        float zNext = fogSliceZ((float)(k + 1u), gZNear, gZFar);
        float ds = (zNext - zPrev) / cosView;
        zPrev = zNext;

        float4 val = gVolumeIn.Load(int4((int)id.x, (int)id.y, (int)k, 0));
        float3 S = max(val.rgb, 0.0f.xxx);
        float sigmaT = max(val.a, 0.0f);
        float sliceT = exp(-sigmaT * ds);
        float3 sliceS = (sigmaT < 1e-6f)
            ? (S * ds)
            : (S * ((1.0f - sliceT) / sigmaT));

        accScatter += accTrans * sliceS;
        accTrans *= sliceT;
        gVolumeOut[uint3(id.xy, k)] = float4(accScatter, accTrans);
    }
}
#endif

#if defined(BOO_FOG_COMPOSITE)
[numthreads(8, 8, 1)]
void CSComposite(uint3 id : SV_DispatchThreadID) {
    if (id.x >= gCanvasW || id.y >= gCanvasH) return;

    float dist = gSceneDepth.Load(int3((int)id.x, (int)id.y, 0));
    float2 uv = (float2(id.xy) + 0.5f) / float2((float)gCanvasW, (float)gCanvasH);
    float3 rayDir = froxelRayDir(uv);
    float cosView = max(dot(rayDir, gForward), 0.1f);
    float viewZ = dist * cosView;
    if (viewZ <= gZNear) return;

    float kf = fogViewZToSlice(viewZ, gZNear, gZFar);
    float w = clamp((kf - 0.5f) * (1.0f / (float)kFogGridD),
                    0.5f / (float)kFogGridD,
                    ((float)kFogGridD - 0.5f) / (float)kFogGridD);
    float4 fog = gVolumeIn.SampleLevel(gLinearClamp, float3(uv, w), 0.0f);
    if (kf < 1.0f) {
        fog = lerp(float4(0.0f, 0.0f, 0.0f, 1.0f), fog, saturate(kf));
    }

    float4 hdr = gSceneHdr[id.xy];
    float3 composited = max(hdr.rgb * saturate(fog.a) + max(fog.rgb, 0.0f.xxx), 0.0f.xxx);
    gSceneHdr[id.xy] = float4(composited, hdr.a);
}
#endif
