#ifndef BOO_FOG_COMMON_HLSLI
#define BOO_FOG_COMMON_HLSLI

static const uint  kFogGridW = 96u;
static const uint  kFogGridH = 54u;
static const uint  kFogGridD = 48u;
static const float kFogZNear = 0.1f;
static const float kFogZFar  = 90.0f;

// Exponential froxel slice depth in view-Z: z_k = zNear * (zFar / zNear)^(k / 48).
float fogSliceZ(float k, float zNear, float zFar) {
    return zNear * pow(zFar / max(zNear, 1e-4f), k * (1.0f / (float)kFogGridD));
}

float fogViewZToSlice(float viewZ, float zNear, float zFar) {
    float safeZ = max(viewZ, zNear);
    float logRatio = log(max(zFar / max(zNear, 1e-4f), 1.0001f));
    return (float)kFogGridD * log(safeZ / max(zNear, 1e-4f)) / logRatio;
}

// Normalized Henyey-Greenstein phase function (integrates to 1 over 4*pi steradians).
float fogPhaseHG(float cosT, float g) {
    float g2 = g * g;
    return (1.0f - g2) / (12.5663706f * pow(max(1.0f + g2 - 2.0f * g * cosT, 1e-4f), 1.5f));
}

// Normalized Draine phase function (Jendersie & d'Eon 2023, integrates to 1 over 4*pi steradians).
float fogPhaseDraine(float cosT, float g, float alpha) {
    float g2 = g * g;
    float base = (1.0f - g2) / (12.5663706f * pow(max(1.0f + g2 - 2.0f * g * cosT, 1e-4f), 1.5f));
    float num = 1.0f + alpha * cosT * cosT;
    float den = 1.0f + alpha * (1.0f + 2.0f * g2) * (1.0f / 3.0f);
    return base * (num / max(den, 1e-4f));
}

// Normalized 80% HG+Draine primary lobe + 20% wide HG(0.45*gD) secondary lobe.
// phaseParams = (gHG, gD, alpha, wD).
float fogPhaseHgDraine(float cosT, float4 phaseParams) {
    float hg = fogPhaseHG(cosT, phaseParams.x);
    float dr = fogPhaseDraine(cosT, phaseParams.y, phaseParams.z);
    float primary = lerp(hg, dr, saturate(phaseParams.w));
    float secondary = fogPhaseHG(cosT, 0.45f * phaseParams.y);
    return 0.80f * primary + 0.20f * secondary;
}

float4 fogPhasePreset(uint act) {
    // Harbor fog (Shanghai, act == 0) vs rain mist (Taipei / Shenzhen, act == 1 or 2)
    if (act == 0u) {
        return float4(0.99046f, 0.56686f, 23.3775f, 0.48742f);
    }
    return float4(0.98447f, 0.54106f, 20.3257f, 0.47364f);
}

bool fogInsideDawnBathroom(float3 p) {
    return p.x > -1.45f && p.x < 1.85f && p.y > 2.60f && p.y < 5.75f && p.z > 1.85f && p.z < 6.85f;
}

// Height-falling exterior extinction coefficient sigma_t (world units^-1).
// Matches m2_mesh.hlsl cityHazeWeight height stratification so the far-field handoff at zFar = 90 is seamless.
float fogMediumExtinction(float3 worldPos, uint act, uint showFlags, float daylight, float densityScale) {
    if (fogInsideDawnBathroom(worldPos)) return 0.0f;
    float lowAir = exp2(-max(worldPos.y, 0.0f) * (1.0f / 16.0f));
    float base = lerp(0.0025f, 0.0068f, lowAir) * (1.0f - 0.33f * saturate(daylight));
    if (act == 0u) base *= 1.12f; // Humid Huangpu river mist
    if ((showFlags & 2u) != 0u) base *= 1.15f; // Midnight edition richer atmospheric veil
    return max(base * densityScale, 0.0f);
}

// Far-field haze weight beyond sFar = zFar / dot(ray, forward), matching fogMediumExtinction.
float fogFarFieldHazeWeight(float dist, float sFar, float3 eyePos, float3 rayDir, uint act, uint showFlags, float daylight) {
    float segLen = max(dist - sFar, 0.0f);
    if (segLen <= 1e-4f) return 0.0f;
    float3 p0 = eyePos + rayDir * sFar;
    float3 p1 = eyePos + rayDir * dist;
    float3 pMid = 0.5f * (p0 + p1);
    float s0 = fogMediumExtinction(p0, act, showFlags, daylight, 1.0f);
    float sM = fogMediumExtinction(pMid, act, showFlags, daylight, 1.0f);
    float s1 = fogMediumExtinction(p1, act, showFlags, daylight, 1.0f);
    float avgSigma = (s0 + 4.0f * sM + s1) * (1.0f / 6.0f);
    return 0.90f * (1.0f - exp(-segLen * avgSigma));
}

// Analytic segment fog integral [d1, d2] along a ray (used for flat glass behind-pane transmission
// when froxel fog is active, replacing transmission-hit analytic haze exactly once).
// Returns float4(inScatter.rgb, transmittance).
float4 fogIntegrateAnalyticSegment(
    float3 origin,
    float3 rayDir,
    float d1,
    float d2,
    uint act,
    uint showFlags,
    float daylight,
    float3 sunDir,
    float3 sunRadiance,
    float3 ambientSky)
{
    float segLen = max(d2 - d1, 0.0f);
    if (segLen <= 1e-4f) return float4(0.0f, 0.0f, 0.0f, 1.0f);

    float4 phaseParams = fogPhasePreset(act);
    float phase = fogPhaseHgDraine(dot(rayDir, sunDir), phaseParams);
    float sunGain = lerp(0.28f, 0.55f, saturate(daylight));
    float3 scatterTint = ambientSky + sunRadiance * (phase * sunGain);
    if ((showFlags & 2u) != 0u) {
        scatterTint = lerp(scatterTint, scatterTint * float3(0.88f, 0.68f, 1.18f), 0.25f);
    }

    const uint kSteps = 4u;
    float dt = segLen * (1.0f / (float)kSteps);
    float3 accScatter = 0.0f.xxx;
    float accTrans = 1.0f;
    [unroll] for (uint s = 0u; s < kSteps; ++s) {
        float t = d1 + ((float)s + 0.5f) * dt;
        float3 p = origin + rayDir * t;
        float sigmaT = fogMediumExtinction(p, act, showFlags, daylight, 1.0f);
        float stepT = exp(-sigmaT * dt);
        float3 stepS = (sigmaT < 1e-6f)
            ? (scatterTint * (sigmaT * dt))
            : (scatterTint * (1.0f - stepT));
        accScatter += accTrans * stepS;
        accTrans *= stepT;
    }
    return float4(accScatter, accTrans);
}

#endif // BOO_FOG_COMMON_HLSLI
