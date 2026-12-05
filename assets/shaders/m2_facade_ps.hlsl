// Dedicated SM 6.0 pixel shader for Phase 2 (#2) story-synced media facade bands (partId == 142:
// mat 2 front display quad + mat 11 dark anodized bezel). Kept separate from m2_mesh.hlsl so
// m2_mesh_ps.cso and m2_mesh_rt_ps.cso remain byte-identical to v2.4.1.0 (avoiding the Intel
// Gen12.1 Xe-LP register-allocation cliff on 8086:A7A0 while adding zero growth to the two
// monolithic mesh shaders across all 40 hardware PSDB caches).

cbuffer Scene : register(b0) {
    float3 eye;      float fov;
    float3 right;    float aspect;
    float3 up;       float time;
    float3 forward;  float reveal;
    uint width;      uint height;   uint act;       uint canonical;
    float daylight;  float pulse;   uint showFlags; float moodAccent;
    float moodBloom; float moodLight; float moodCut; uint audioPacked;
    float3 sunOverrideDir; float sunOverrideScale;
    uint accumFrame; uint interFlags; float2 jitterNdc;
    float4 courierLamp;
};

#include "fog_common.hlsli"

static const float kPi = 3.14159265f;

float3 norm(float3 v) { return v * rsqrt(max(dot(v, v), 1e-12f)); }

bool sunOverridden()       { return (interFlags & 1u) != 0u; }
bool lampsOff()            { return (interFlags & 4u) != 0u; }
bool froxelFogEnabled()    { return (interFlags & (1u << 25u)) != 0u; }
bool mediaFacadesEnabled() { return (interFlags & (1u << 31u)) != 0u; }
bool duskOpening()         { return ((showFlags & 65u) == 65u) && act == 2u && time < 45.0f && !sunOverridden(); }

// Sky ambient & haze knot tables copied verbatim from restored m2_mesh.hlsl:480-537.
static const uint kSkySunKnots = 10u;
static const float kSkySunElev[10] = { -6.5f, -4.5f, -3.0f, -1.5f, 0.0f, 2.0f, 5.0f, 11.0f, 25.0f, 60.0f };
static const float3 kSkyAmbUp[10] = {
    float3(0.0582f, 0.08392f, 0.1746f),
    float3(0.08222f, 0.1077f, 0.2147f),
    float3(0.1125f, 0.1319f, 0.2317f),
    float3(0.1332f, 0.1534f, 0.2352f),
    float3(0.1414f, 0.1715f, 0.2389f),
    float3(0.1311f, 0.1864f, 0.261f),
    float3(0.1197f, 0.1929f, 0.299f),
    float3(0.1174f, 0.2017f, 0.357f),
    float3(0.1343f, 0.2351f, 0.461f),
    float3(0.1613f, 0.2842f, 0.5878f),
};
static const float3 kSkyAmbSunward[10] = {
    float3(0.1307f, 0.1202f, 0.1392f),
    float3(0.0973f, 0.09112f, 0.1161f),
    float3(0.09068f, 0.08407f, 0.102f),
    float3(0.08948f, 0.08193f, 0.09058f),
    float3(0.1026f, 0.08931f, 0.08682f),
    float3(0.1039f, 0.1034f, 0.09632f),
    float3(0.0989f, 0.1151f, 0.1202f),
    float3(0.09427f, 0.1245f, 0.1568f),
    float3(0.09062f, 0.134f, 0.204f),
    float3(0.07912f, 0.1278f, 0.2234f),
};
static const float3 kSkyAmbAway[10] = {
    float3(0.004371f, 0.009079f, 0.02563f),
    float3(0.01233f, 0.01698f, 0.03758f),
    float3(0.02692f, 0.02876f, 0.04969f),
    float3(0.046f, 0.04414f, 0.05942f),
    float3(0.06257f, 0.06074f, 0.06753f),
    float3(0.06488f, 0.07691f, 0.0825f),
    float3(0.06111f, 0.08592f, 0.1041f),
    float3(0.0587f, 0.09107f, 0.1307f),
    float3(0.06155f, 0.09958f, 0.1635f),
    float3(0.06342f, 0.1046f, 0.1871f),
};
static const float3 kSkySunLight[10] = {
    float3(0.0f, 0.0f, 0.0f),
    float3(0.0f, 0.0f, 0.0f),
    float3(0.0f, 0.0f, 0.0f),
    float3(0.0f, 0.0f, 0.0f),
    float3(1.043f, 0.1962f, 0.0f),
    float3(2.477f, 0.9606f, 0.01962f),
    float3(2.989f, 1.828f, 0.5051f),
    float3(3.23f, 2.563f, 1.4f),
    float3(3.582f, 3.236f, 2.451f),
    float3(3.784f, 3.605f, 3.145f),
};

float cityNightAmount() {
    return sunOverridden() ? 1.0f - smoothstep(-0.10f, 0.30f, norm(sunOverrideDir).y) : smoothstep(0.68f, 0.08f, daylight);
}

float3 skySunDir() {
    if (sunOverridden()) return norm(sunOverrideDir);
    float e = -6.5f;
    if (duskOpening()) {
        e = lerp(11.0f, -5.0f, smoothstep(14.0f, 30.0f, time)) - 1.5f * smoothstep(30.0f, 44.0f, time);
    } else if (daylight > 0.0f) {
        e = lerp(-6.5f, 30.0f, pow(saturate(daylight), 1.6f));
    }
    float r = radians(e);
    if (act == 1u) return norm(float3(-0.48f * cos(r), 0.865f * sin(r), 0.72f * cos(r)));
    return norm(float3(-0.92f * cos(r), sin(r), -0.38f * cos(r)));
}

struct SkyKnot { uint lo; float f; float3 grade; float3 aureole; };
SkyKnot skyKnot(float3 sunDir) {
    float e = degrees(asin(clamp(sunDir.y, -1.0f, 1.0f)));
    SkyKnot k;
    k.lo = 0u;
    k.f = 0.0f;
    float golden = smoothstep(-4.0f, 1.0f, e) * (1.0f - smoothstep(10.0f, 35.0f, e));
    k.grade = lerp(1.0f.xxx, float3(1.13f, 0.98f, 0.80f), golden);
    k.aureole = lerp(1.0f.xxx, float3(1.22f, 0.95f, 0.66f), golden);
    [unroll] for (uint idx = 0u; idx + 1u < kSkySunKnots; ++idx) {
        if (e >= kSkySunElev[idx]) {
            k.lo = idx;
            k.f = saturate((e - kSkySunElev[idx]) / (kSkySunElev[idx + 1u] - kSkySunElev[idx]));
        }
    }
    return k;
}
#define SKY_KNOT_LERP(table, k) lerp(table[(k).lo], table[(k).lo + 1u], (k).f)

float2 skyBearing(float3 v) { return v.xz * rsqrt(max(dot(v.xz, v.xz), 1e-8f)); }

float3 skyHaze(float3 d, float3 sunDir, SkyKnot k) {
    float facing = 0.5f + 0.5f * dot(skyBearing(d), skyBearing(sunDir));
    float3 air = 0.45f * SKY_KNOT_LERP(kSkyAmbUp, k)
               + 0.90f * lerp(SKY_KNOT_LERP(kSkyAmbAway, k), SKY_KNOT_LERP(kSkyAmbSunward, k), facing);
    float forward = pow(saturate(0.5f + 0.5f * dot(d, sunDir)), 6.0f);
    air += SKY_KNOT_LERP(kSkySunLight, k) * (0.05f + 0.45f * forward * k.aureole);
    float night = cityNightAmount();
    air = lerp(air, 0.50f * SKY_KNOT_LERP(kSkyAmbUp, k), night);
    float3 lamps = ((showFlags & 2u) != 0u) ? float3(0.050f, 0.023f, 0.043f) : float3(0.052f, 0.032f, 0.016f);
    return air * k.grade + lamps * night;
}

float3 skyAerialFog(float3 d) {
    float3 sunDir = skySunDir();
    float3 haze = skyHaze(norm(d), sunDir, skyKnot(sunDir));
    if ((showFlags & 2u) != 0u) haze = lerp(haze, haze.bgr * float3(1.15f, 0.75f, 1.25f), 0.35f * cityNightAmount());
    return haze;
}

float cityHazeWeight(float distance, float startHeight, float endHeight) {
    float3 heights = float3(startHeight, (startHeight + endHeight) * 0.5f, endHeight);
    float3 layer = exp2(-max(heights, 0.0f) / 16.0f);
    float lowAir = dot(layer, float3(1.0f, 4.0f, 1.0f) / 6.0f);
    float density = lerp(0.0025f, 0.0068f, lowAir) * (1.0f - 0.33f * daylight);
    return 0.90f * (1.0f - exp(-max(distance - 8.0f, 0.0f) * density));
}

// Story-synced zero-texture procedural media facade bands (partId == 142, matId == 2).
// Algebraic 3-fold symmetry (zero atan2), uvWidth band-limited louver ribs, <= 0.10 Hz flash-safe
// motion, and fully held/steady under Reduced Flash / Reduced Motion (interFlags bit 14).
float3 mediaFacadeEmission(float2 uv, float2 uvWidth, uint seed) {
    if (!mediaFacadesEnabled() || lampsOff()) return 0.0f.xxx;
    float night = smoothstep(0.68f, 0.08f, daylight);
    float fade = float((seed >> 16u) & 255u) * (1.0f / 255.0f);
    if (night * fade <= 0.002f) return 0.0f.xxx;
    uint mode = (seed >> 24u) & 3u;
    float aspect = max(float((seed >> 8u) & 255u) * (1.0f / 64.0f), 0.5f);
    float phase = float(seed & 255u) * 0.0246399f;
    bool quiet = (interFlags & (1u << 14u)) != 0u;
    float animT = quiet ? 0.0f : time;
    float fw = max(uvWidth.x, uvWidth.y);
    float aa = saturate(1.0f - fw * 3.5f);
    float bw = max(0.045f, fw * 1.5f);
    float frame = smoothstep(0.025f, 0.025f + bw, min(uv.x, aspect - uv.x))
                * smoothstep(0.025f, 0.025f + bw, min(uv.y, 1.0f - uv.y));
    float louver = lerp(1.0f, 0.78f + 0.22f * cos(uv.y * 87.9646f), saturate(1.0f - uvWidth.y * 28.0f));
    float uNorm = uv.x / aspect;
    float3 col = 0.0f.xxx;
    if (mode == 0u) {
        // Shanghai Lujiazui curtain wall: deep twilight slate glass + twin luminous Huangpu ribbons (~0.045 Hz).
        float waveA = sin(uv.y * 7.5398f + sin(uNorm * 6.2832f + phase) * 0.65f - animT * 0.28f) * aa;
        float waveB = sin(uv.y * 11.3097f - cos(uNorm * 4.7124f + phase * 1.3f) * 0.55f + animT * 0.19f) * aa;
        float ribbonA = smoothstep(0.45f, 0.94f, 0.5f + 0.5f * waveA);
        float ribbonB = smoothstep(0.76f, 0.98f, 0.5f + 0.5f * waveB);
        col = float3(0.012f, 0.032f, 0.056f)
            + float3(0.14f, 0.58f, 0.72f) * (ribbonA * 0.62f)
            + float3(0.92f, 0.70f, 0.34f) * (ribbonB * 0.34f);
    } else if (mode == 1u) {
        // Shenzhen Bay Signal Hijack (4:05-4:35): dark glass LED louver with slender diagonal amber-orchid pulses (~0.10 Hz).
        float wa = (0.5f + 0.5f * sin((uv.x * 1.45f + uv.y * 1.95f) * 6.2832f - animT * 0.62f + phase)) * aa;
        float wb = (0.5f + 0.5f * sin((uv.x * 1.10f - uv.y * 2.15f) * 6.2832f + animT * 0.40f + phase * 1.7f)) * aa;
        float bandA = smoothstep(0.64f, 0.95f, wa);
        float bandB = smoothstep(0.68f, 0.96f, wb);
        col = float3(0.014f, 0.020f, 0.046f)
            + float3(1.02f, 0.48f, 0.12f) * (bandA * 0.66f)
            + float3(0.86f, 0.22f, 0.58f) * (bandB * 0.52f)
            + float3(0.10f, 0.52f, 0.62f) * (bandA * bandB * 0.42f);
    } else {
        // Taipei Orchid Resonance (4:35-4:55 & 5:11-5:31): obsidian-jade glass + algebraic 3-petal Glass Orchid rosette (~0.057 Hz).
        float2 p = float2((uNorm - 0.5f) * 2.1f, (uv.y - 0.5f) * 1.9f);
        float r2 = dot(p, p);
        float invR = rsqrt(max(r2, 1e-4f));
        float r = r2 * invR;
        float nx = p.x * invR;
        float ny = p.y * invR;
        float petal = 0.5f + 0.5f * (nx * (nx * nx - 3.0f * ny * ny));
        float bloom = smoothstep(0.35f, 0.90f, petal) * smoothstep(0.95f, 0.22f, r) * smoothstep(0.04f, 0.24f, r);
        float ring = smoothstep(0.72f, 0.96f, (0.5f + 0.5f * cos(r * 7.5f - animT * 0.36f)) * aa) * smoothstep(1.05f, 0.42f, r);
        float core = smoothstep(0.28f, 0.03f, r);
        col = float3(0.010f, 0.026f, 0.034f)
            + float3(0.08f, 0.68f, 0.54f) * (bloom * 0.68f + ring * 0.28f)
            + float3(1.08f, 0.78f, 0.24f) * (bloom * smoothstep(0.68f, 0.96f, petal) * 0.52f + core * 0.58f);
    }
    return col * (frame * louver * night * fade * (quiet ? 0.76f : 1.0f));
}

// Verbatim match to VOut output of m2_mesh_vs.cso (m2_mesh.hlsl:3001-3013).
struct VOut {
    float4 pos         : SV_Position;
    float3 world       : TEXCOORD0;
    float3 normal      : TEXCOORD1;
    float4 uv          : TEXCOORD2;
    nointerpolation uint mat : TEXCOORD3;
    float4 tangentSign : TEXCOORD4;
    nointerpolation uint flags : TEXCOORD5;
    nointerpolation uint seed : TEXCOORD6;
    float localY : TEXCOORD7;
    float2 roomMeters : TEXCOORD8;
    nointerpolation float3 objectOrigin : TEXCOORD9;
};

// Unconditional 8-target layout matching M2_RT Targets (m2_mesh.hlsl:3095-3106).
// In raster mode bindTargets(false) binds null RTV views on slots 2..6 so extra writes are safely discarded.
struct Targets {
    float4 color      : SV_Target0;
    float  distance   : SV_Target1;
    float4 normRough  : SV_Target2;
    float4 diffRadHit : SV_Target3;
    float4 specRadHit : SV_Target4;
    uint4  modViewZ   : SV_Target5;
    float4 worldMv    : SV_Target6;
    float  dofDistance: SV_Target7;
};

[earlydepthstencil]
Targets PSMediaFacade(VOut i, bool front : SV_IsFrontFace) {
    float2 uvWidth = fwidth(i.uv.xy);
    float3 n = norm(i.normal);
    if (!front) n = -n;
    float3 viewVec = i.world - eye;
    float dist = length(viewVec);
    float3 viewRay = viewVec / max(dist, 1e-4f);
    float3 v = -viewRay;
    float ndotv = saturate(dot(n, v));
    float fres = pow(1.0f - ndotv, 4.0f);
    float3 fogSky = skyAerialFog(viewRay);
    float3 reflSky = skyAerialFog(reflect(viewRay, n));

    float rough = 0.14f;
    float3 color;
    if (i.mat == 11u) {
        // Dark anodized bezel housing (matches earlier part-142 bezel material response).
        rough = 0.34f;
        float upW = 0.45f + 0.55f * saturate(0.5f + 0.5f * n.y);
        float3 baseCol = float3(0.025f, 0.028f, 0.034f);
        color = baseCol * (fogSky * 1.45f * upW + float3(0.03f, 0.035f, 0.045f))
              + reflSky * (0.06f + 0.24f * fres);
    } else {
        // Glossy obsidian glass display face with story-synced LED louver emission.
        float3 baseGlass = float3(0.008f, 0.010f, 0.014f);
        float3 emissive = mediaFacadeEmission(i.uv.xy, uvWidth, i.seed);
        color = baseGlass * (fogSky * 0.60f) + reflSky * (0.04f + 0.14f * fres) + emissive;
    }

    // Exact exterior aerial perspective parity with m2_mesh.hlsl (Froxel far-field handoff vs analytic city haze).
    float fogW;
    if (froxelFogEnabled()) {
        float sFar = kFogZFar / max(dot(viewRay, forward), 0.1f);
        fogW = fogFarFieldHazeWeight(dist, sFar, eye, viewRay, act, showFlags, daylight);
    } else {
        fogW = cityHazeWeight(dist, eye.y, i.world.y);
    }
    color = lerp(color, fogSky, fogW);

    float viewZ = dot(viewVec, forward);
    Targets o;
    o.color = float4(max(color, 0.0f.xxx), 1.0f);
    o.distance = dist;
    o.dofDistance = dist;
    o.normRough = float4(n, rough);
    // Static facade part 142 has zero world motion; for RR (R16_FLOAT target 6), writing 0.0f
    // ties the emissive LED panel's specular radiance to its surface depth rather than 65504.0f
    // (infinite-distance miss), preventing specular smearing across moving camera pans.
    o.worldMv = float4(0.0f, 0.0f, 0.0f, 0.0f);
    if ((interFlags & (1u << 18u)) != 0u) {
        o.diffRadHit = float4(0.0f.xxx, 1.0f);
        o.specRadHit = float4(0.04f.xxx, 1.0f);
        o.modViewZ   = uint4(0u, 0u, 0u, asuint(viewZ));
    } else {
        // Non-denoisable emissive sentinel matching m2_mesh.hlsl:4521-4527.
        o.diffRadHit = float4(0.0f, 0.0f, 0.0f, 0.0f);
        o.specRadHit = float4(0.0f, 0.0f, 0.0f, 0.0f);
        o.modViewZ   = uint4(0u, 0u, 0u, asuint(600000.0f));
    }
    return o;
}
