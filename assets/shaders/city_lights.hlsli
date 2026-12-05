#ifndef BOO_CITY_LIGHTS_HLSLI
#define BOO_CITY_LIGHTS_HLSLI

// Shared city practical light representation (48 bytes exact; C++ static_assert in city_modules.hpp).
// flags:
//   bits 0..1  : light type (0 = point, 1 = tube)
//   bit  2     : 0 = district scale (0.080 units/m), 1 = architectural 1:1 scale (1.0 units/m)
//   bits 8..23 : stable 16-bit fixture id
struct CityPracticalLight {
    float3 posA;
    float  radius;
    float3 posB;
    float  range;
    float3 color;
    uint   flags;
};

static const uint kCityLightMaxCount   = 128u;
static const uint kCityLightSetCount   = 3u;
static const uint kCityLightGridDim    = 32u;
static const uint kCityLightHeaderSize = 12u; // 3 sets * 4 uints: {first | count<<16, originX, originZ, invPitch}
static const uint kCityLightEmptyIndex = 255u;

// Maps M2 act index to city practical light set:
//   act 2 (Taipei)   -> set 0 (0.080 units/m via taipeiKit)
//   act 0 (Shanghai) -> set 1 (1.0 units/m world space)
//   act 1 (Shenzhen) -> set 2 (world space; district 0.080 units/m, seawall/apron 1.0 units/m)
uint cityLightSetForAct(uint act) {
    if (act == 2u) return 0u;
    if (act == 0u) return 1u;
    return 2u;
}

float3 worldToCityLightSpace(float3 worldPos, uint set, float4 taipeiKit) {
    if (set == 0u) {
        return (worldPos - taipeiKit.xyz) * taipeiKit.w;
    }
    return worldPos;
}

// Lookup up to 4 global light indices packed into one uint (255 = empty).
// Shared identically by m2_mesh.hlsl and froxel_fog.hlsl.
uint lookupCityLightCell(StructuredBuffer<uint> cells, uint set, float2 setXZ) {
    if (set >= kCityLightSetCount) return 0xFFFFFFFFu;
    uint hBase = set * 4u;
    uint firstCount = cells[hBase + 0u];
    uint count = firstCount >> 16u;
    float invPitch = asfloat(cells[hBase + 3u]);
    if (count == 0u || invPitch <= 0.0f) return 0xFFFFFFFFu;
    float originX = asfloat(cells[hBase + 1u]);
    float originZ = asfloat(cells[hBase + 2u]);
    int cx = (int)floor((setXZ.x - originX) * invPitch);
    int cz = (int)floor((setXZ.y - originZ) * invPitch);
    if (cx < 0 || cx >= (int)kCityLightGridDim || cz < 0 || cz >= (int)kCityLightGridDim) {
        return 0xFFFFFFFFu;
    }
    uint cellIdx = kCityLightHeaderSize + set * (kCityLightGridDim * kCityLightGridDim)
                 + (uint)cz * kCityLightGridDim + (uint)cx;
    return cells[cellIdx];
}

// Smooth windowed inverse-square attenuation (Karis 2013): C1-zero at dist == range,
// with a fixture-housing standoff proportional to range so mounting posts behind a luminaire never blow out.
float cityLightWindowedAtten(float dist, float range, float radius) {
    float safeRange = max(range, 1e-4f);
    float safeDist = max(dist, 1e-3f * safeRange);
    float r = safeDist / safeRange;
    float r2 = r * r;
    float win = saturate(1.0f - r2 * r2);
    win *= win;
    float softStandOff = max(radius, 0.075f * safeRange);
    return win / (safeDist * safeDist + softStandOff * softStandOff + 1e-5f);
}

// Evaluate primary-surface practical light spill (at most 4 candidates, Karis representative-point
// tube with point fallback on zero-length tubes, windowed inverse-square falloff, zero shadow rays).
float3 cityPracticalSpill(
    StructuredBuffer<CityPracticalLight> lights,
    StructuredBuffer<uint> cells,
    uint set,
    float3 setPos,
    float3 n,
    float3 v,
    float3 base,
    float rough,
    float metallic,
    float clearcoat,
    float wetPuddle,
    float msBoost)
{
    uint packed = lookupCityLightCell(cells, set, setPos.xz);
    if (packed == 0xFFFFFFFFu) return 0.0f.xxx;

    const float kPiLocal = 3.14159265f;
    float nv = max(dot(n, v), 1e-3f);
    float3 reflDir = reflect(-v, n);
    float alpha = max(rough * rough, 0.004f);
    float3 f0 = lerp(float3(0.04f, 0.04f, 0.04f), base, metallic);
    float3 diffAlbedo = (1.0f - f0) * (1.0f - metallic) * base * (1.0f / kPiLocal);

    float3 sum = 0.0f.xxx;
    [unroll] for (uint k = 0u; k < 4u; ++k) {
        uint idx = (packed >> (k * 8u)) & 0xFFu;
        if (idx == kCityLightEmptyIndex || idx >= kCityLightMaxCount) break;

        CityPracticalLight lt = lights[idx];
        float safeRange = max(lt.range, 1e-4f);
        float3 ab = lt.posB - lt.posA;
        float abLen2 = dot(ab, ab);
        bool isTube = ((lt.flags & 3u) == 1u) && (abLen2 > 1e-8f);

        float3 l0 = lt.posA - setPos;
        float tDiff = 0.0f;
        float tSpec = 0.0f;
        if (isTube) {
            tDiff = saturate(-dot(l0, ab) / abLen2);
            float rDotAb = dot(reflDir, ab);
            float denom = abLen2 - rDotAb * rDotAb;
            if (denom > 1e-6f) {
                tSpec = saturate((dot(l0, reflDir) * rDotAb - dot(l0, ab)) / denom);
            } else {
                tSpec = tDiff;
            }
        }

        // Diffuse contribution from closest point on fixture segment
        float3 toDiff = l0 + ab * tDiff;
        float distDiff = max(length(toDiff), 1e-3f * safeRange);
        float attenDiff = cityLightWindowedAtten(distDiff, safeRange, lt.radius);
        if (attenDiff <= 1e-6f) continue;

        float3 lDirDiff = toDiff / distDiff;
        float nlDiff = saturate(dot(n, lDirDiff));
        float3 radDiff = lt.color * attenDiff;

        // Specular contribution from Karis representative point on tube (or point centre)
        float3 toSpec = isTube ? (l0 + ab * tSpec) : toDiff;
        float distSpec = max(length(toSpec), 1e-3f * safeRange);
        float3 lDirSpec = toSpec / distSpec;
        float nlSpec = saturate(dot(n, lDirSpec));

        float3 specTerm = 0.0f.xxx;
        if (nlSpec > 1e-4f) {
            float attenSpec = isTube ? cityLightWindowedAtten(distSpec, safeRange, lt.radius) : attenDiff;
            float3 h = lDirSpec + v;
            float hLen2 = dot(h, h);
            h = (hLen2 > 1e-8f) ? (h * rsqrt(hLen2)) : n;
            float nh = saturate(dot(n, h));
            float vh = saturate(dot(v, h));

            float alphaPrime = saturate(alpha + lt.radius / (2.0f * distSpec));
            float specNorm = (alpha * alpha) / max(alpha * alphaPrime, 1e-5f);
            float a2 = alphaPrime * alphaPrime;
            float dDen = nh * nh * (a2 - 1.0f) + 1.0f;
            float D = a2 / (kPiLocal * dDen * dDen);
            float kSchlick = (rough + 1.0f) * (rough + 1.0f) * 0.125f;
            float G = (nv / (nv * (1.0f - kSchlick) + kSchlick))
                    * (nlSpec / (nlSpec * (1.0f - kSchlick) + kSchlick));
            float3 F = f0 + (1.0f - f0) * pow(1.0f - vh, 5.0f);
            float3 ggxRaw = D * G * F * specNorm / max(4.0f * nv * nlSpec, 0.004f);
            if (msBoost > 0.0f) ggxRaw *= (1.0f + f0 * msBoost);
            float3 ggx = min(ggxRaw, 10.0f.xxx);

            // Ground-contact wet curb / road spray sheen within 0.45 m of fixture ground plane
            float unitsPerMeter = ((lt.flags & 4u) != 0u) ? 1.0f : 0.080f;
            float sprayBand = saturate(1.0f - max(setPos.y, 0.0f) / (0.45f * unitsPerMeter))
                            * saturate(n.y * 2.0f - 0.8f);
            float wetBoost = 1.0f + (0.28f * wetPuddle + 0.16f * clearcoat) * sprayBand;

            specTerm = ggx * (lt.color * attenSpec) * nlSpec * wetBoost;
        }

        sum += diffAlbedo * radDiff * nlDiff + specTerm;
    }

    return sum;
}

// Shared froxel-fog practical light point/tube in-scattering lookup (same cell grid, isotropic/mild-forward mix).
float3 cityPracticalFogScatter(
    StructuredBuffer<CityPracticalLight> lights,
    StructuredBuffer<uint> cells,
    uint set,
    float3 setPos,
    float3 viewDir)
{
    uint packed = lookupCityLightCell(cells, set, setPos.xz);
    if (packed == 0xFFFFFFFFu) return 0.0f.xxx;

    const float kInvFourPi = 0.07957747f;
    float3 sum = 0.0f.xxx;
    [unroll] for (uint k = 0u; k < 4u; ++k) {
        uint idx = (packed >> (k * 8u)) & 0xFFu;
        if (idx == kCityLightEmptyIndex || idx >= kCityLightMaxCount) break;

        CityPracticalLight lt = lights[idx];
        float safeRange = max(lt.range, 1e-4f);
        float3 ab = lt.posB - lt.posA;
        float abLen2 = dot(ab, ab);
        bool isTube = ((lt.flags & 3u) == 1u) && (abLen2 > 1e-8f);

        float3 l0 = lt.posA - setPos;
        float t = isTube ? saturate(-dot(l0, ab) / abLen2) : 0.0f;
        float3 toLight = l0 + ab * t;
        float dist = max(length(toLight), 1e-3f * safeRange);
        float atten = cityLightWindowedAtten(dist, safeRange, lt.radius);
        if (atten <= 1e-6f) continue;

        float3 lDir = toLight / dist;
        // Mild forward scatter around street lamps in misty rain air (normalized HG g=0.35 blended with isotropic).
        float cosT = dot(viewDir, lDir);
        float g = 0.35f;
        float g2 = g * g;
        float hg = (1.0f - g2) / (12.5663706f * pow(max(1.0f + g2 - 2.0f * g * cosT, 1e-4f), 1.5f));
        float phase = lerp(kInvFourPi, hg, 0.55f);
        sum += lt.color * (atten * phase);
    }
    return sum;
}

#endif // BOO_CITY_LIGHTS_HLSLI
