#ifndef BOO_CLOUD_COMMON_HLSLI
#define BOO_CLOUD_COMMON_HLSLI

// Shared procedural cloud-deck domain & key-light transmission helpers (BOO SAH SAH 2.4.1.0).
// Consumed by both assets/shaders/m2_mesh.hlsl (surface/sky cloud shadows) and
// assets/shaders/froxel_fog.hlsl (CSInject volumetric cloud shadows).

// Value and analytic slope from the same four lattice corners. The slope
// lets the sun catch individual lobes without additional lighting samples.
float3 cloudNoise(float2 p) {
    int2 cell = int2(floor(p));
    float2 f = frac(p);
    float2 w = f * f * (3.0 - 2.0 * f);
    uint seed = asuint(cell.x) * 0x8da6b343u + asuint(cell.y) * 0xd8163841u;
    uint4 h = seed + uint4(0u, 0x8da6b343u, 0xd8163841u, 0x65bceb84u);
    h ^= h >> 16u;
    h *= 0x7feb352du;
    h ^= h >> 15u;
    float4 n = float4(h >> 8u) * (1.0 / 16777216.0);
    float2 rows = lerp(n.xz, n.yw, w.x);
    float2 slope = 6.0 * f * (1.0 - f) * float2(lerp(n.y - n.x, n.w - n.z, w.y), rows.y - rows.x);
    return float3(lerp(rows.x, rows.y, w.y), slope);
}

float2 cloudLayerPoint(float3 origin, float3 d, float altitude) {
    // A gently curved deck has a finite sightline even along the horizon.
    // Both wind and camera motion translate this plane in world coordinates.
    float heightAboveEye = max(altitude - origin.y, 1.0);
    float travel = 2.0 * heightAboveEye / (sqrt(d.y * d.y + heightAboveEye / 4800.0) + d.y);
    return origin.xz + travel * d.xz;
}

static const float2x2 kCloudTurn = float2x2(0.8, -0.6, 0.6, 0.8);

float2 cloudLobeDomain(float2 p) {
    return mul(kCloudTurn, p) * 2.14 + float2(13.4, 8.2);
}

// Projected two-lobe cloud shadow opacity at an already-projected cloud domain point.
float cloudProjectedOpacity(float2 domain, float lightY) {
    // The projected shadow uses the two broad lobes. Integrate out the
    // small detail so the penumbra travels smoothly across blocks.
    float density = 0.54 * cloudNoise(domain).x + 0.31 * cloudNoise(cloudLobeDomain(domain)).x + 0.075;
    return smoothstep(0.46, 0.68, density) * smoothstep(0.008, 0.095, lightY);
}

float2 cloudWindFor(float simTime, bool reducedMotion) {
    return reducedMotion ? float2(0.0, 0.0) : simTime * float2(0.70, 0.24);
}

float2 cloudBankDomainFor(float3 origin, float3 direction, float2 wind) {
    return (cloudLayerPoint(origin, direction, 145.0) - wind) * 0.013;
}

float cloudKeyTransmissionFor(float3 p, float3 light, float simTime, float simDaylight,
                              bool weatherEnabled, bool reducedMotion) {
    if (!weatherEnabled || light.y <= 0.008 || p.y >= 145.0) return 1.0;
    float2 domain = cloudBankDomainFor(p, light, cloudWindFor(simTime, reducedMotion));
    float opacity = cloudProjectedOpacity(domain, light.y);
    return 1.0 - lerp(0.27, 0.44, simDaylight) * opacity;
}

#endif // BOO_CLOUD_COMMON_HLSLI
