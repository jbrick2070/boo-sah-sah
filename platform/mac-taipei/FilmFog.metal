#include <metal_stdlib>
#include <metal_raytracing>

using namespace metal;
using namespace raytracing;

// assets/shaders/froxel_fog.hlsl and its fog_common, cloud_common and
// city_lights helpers. The host supplies the Windows GpuFroxelFogCB verbatim.
struct FroxelFogCB {
    float4 eyeTanHalfFovY;
    float4 rightAspect;
    float4 upNear;
    float4 forwardFar;
    float4 sunDirDaylight;
    float4 sunRadianceTime;
    float4 ambientSkyDensity;
    float4 phaseParams;
    float4 taipeiKit;
    float4 fogTintUnits;
    uint4 actFlagsCanvas;
    uint fogFlags;
    float audioLow;
    uint pad0, pad1;
    float4 padVec[4];
};
static_assert(sizeof(FroxelFogCB) == 256, "FroxelFogCB layout");

struct CityPracticalLight {
    packed_float3 posA;
    float radius;
    packed_float3 posB;
    float range;
    packed_float3 color;
    uint flags;
};
static_assert(sizeof(CityPracticalLight) == 48, "CityPracticalLight layout");

constant uint3 grid = uint3(96, 54, 48);
constant bool countFog [[function_constant(0)]];

static float3 froxelRayDir(constant FroxelFogCB &cb, float2 uv) {
    float2 ndc(uv.x * 2.f - 1.f, 1.f - uv.y * 2.f);
    float3 plane = cb.rightAspect.xyz * ndc.x * cb.rightAspect.w + cb.upNear.xyz * ndc.y;
    return normalize(cb.forwardFar.xyz + plane * cb.eyeTanHalfFovY.w);
}

static float sliceZ(constant FroxelFogCB &cb, float k) {
    float nearZ = cb.upNear.w, farZ = cb.forwardFar.w;
    return nearZ * pow(farZ / max(nearZ, 1e-4f), k * (1.f / float(grid.z)));
}

static float viewZToSlice(constant FroxelFogCB &cb, float viewZ) {
    float nearZ = max(cb.upNear.w, 1e-4f);
    float logRatio = log(max(cb.forwardFar.w / nearZ, 1.0001f));
    return float(grid.z) * log(max(viewZ, cb.upNear.w) / nearZ) / logRatio;
}

static float phaseHG(float cosT, float g) {
    float g2 = g * g;
    return (1.f - g2) / (12.5663706f * pow(max(1.f + g2 - 2.f * g * cosT, 1e-4f), 1.5f));
}

static float phaseHgDraine(float cosT, float4 params) {
    float hg = phaseHG(cosT, params.x);
    float g = params.y, alpha = params.z;
    float num = 1.f + alpha * cosT * cosT;
    float den = 1.f + alpha * (1.f + 2.f * g * g) * (1.f / 3.f);
    float dr = phaseHG(cosT, g) * (num / max(den, 1e-4f));
    float primary = mix(hg, dr, saturate(params.w));
    return .80f * primary + .20f * phaseHG(cosT, .45f * g);
}

static bool insideDawnBathroom(float3 p) {
    return all(p > float3(-1.45f, 2.60f, 1.85f)) && all(p < float3(1.85f, 5.75f, 6.85f));
}

static float mediumExtinction(constant FroxelFogCB &cb, float3 p) {
    if (insideDawnBathroom(p)) return 0.f;
    float lowAir = exp2(-max(p.y, 0.f) * (1.f / 16.f));
    float base = mix(.0025f, .0068f, lowAir) * (1.f - .33f * saturate(cb.sunDirDaylight.w));
    if (cb.actFlagsCanvas.x == 0u) base *= 1.12f;
    if (cb.actFlagsCanvas.y & 2u) base *= 1.15f;
    return max(base * cb.ambientSkyDensity.w, 0.f);
}

// cloud_common.hlsli: the key-light shadow uses the two broad cloud lobes.
static float3 cloudNoise(float2 p) {
    int2 cell = int2(floor(p));
    float2 f = fract(p);
    float2 w = f * f * (3.f - 2.f * f);
    uint seed = as_type<uint>(cell.x) * 0x8da6b343u + as_type<uint>(cell.y) * 0xd8163841u;
    uint4 h = seed + uint4(0u, 0x8da6b343u, 0xd8163841u, 0x65bceb84u);
    h ^= h >> 16u;
    h *= 0x7feb352du;
    h ^= h >> 15u;
    float4 n = float4(h >> 8u) * (1.f / 16777216.f);
    float2 rows = mix(n.xz, n.yw, w.x);
    float2 slope = 6.f * f * (1.f - f) * float2(mix(n.y - n.x, n.w - n.z, w.y), rows.y - rows.x);
    return float3(mix(rows.x, rows.y, w.y), slope);
}

static float cloudKeyTransmission(constant FroxelFogCB &cb, float3 p) {
    float3 light = cb.sunDirDaylight.xyz;
    if (!(cb.fogFlags & 8u) || light.y <= .008f || p.y >= 145.f) return 1.f;
    float height = max(145.f - p.y, 1.f);
    float travel = 2.f * height / (sqrt(light.y * light.y + height / 4800.f) + light.y);
    float2 wind = (cb.fogFlags & 4u) ? float2(0.f) : cb.sunRadianceTime.w * float2(.70f, .24f);
    float2 domain = (p.xz + travel * light.xz - wind) * .013f;
    // HLSL mul(kCloudTurn, domain) uses rows, Metal constructs by columns.
    float2x2 turn(float2(.8f, .6f), float2(-.6f, .8f));
    float2 lobe = turn * domain * 2.14f + float2(13.4f, 8.2f);
    float density = .54f * cloudNoise(domain).x + .31f * cloudNoise(lobe).x + .075f;
    float opacity = smoothstep(.46f, .68f, density) * smoothstep(.008f, .095f, light.y);
    return 1.f - mix(.27f, .44f, cb.sunDirDaylight.w) * opacity;
}

// city_lights.hlsli: three four-word headers, then one 32×32 table per city.
// Each packed cell addresses up to four fixtures in the shared array.
static uint cityLightCell(const device uint *cells, uint set, float2 xz) {
    if (set >= 3u) return 0xffffffffu;
    uint base = set * 4u;
    uint count = cells[base] >> 16u;
    float invPitch = as_type<float>(cells[base + 3]);
    if (!count || invPitch <= 0.f) return 0xffffffffu;
    float2 origin(as_type<float>(cells[base + 1]), as_type<float>(cells[base + 2]));
    int2 cell = int2(floor((xz - origin) * invPitch));
    if (any(cell < 0) || any(cell >= 32)) return 0xffffffffu;
    return cells[12u + set * 1024u + uint(cell.y) * 32u + uint(cell.x)];
}

static float3 practicalScatter(const device CityPracticalLight *lights, const device uint *cells,
                               uint set, float3 pos, float3 viewDir) {
    uint indices = cityLightCell(cells, set, pos.xz);
    float3 sum = 0.f;
    for (uint k = 0; k < 4; ++k) {
        uint idx = (indices >> (8u * k)) & 255u;
        if (idx >= 128u) break; // Includes sentinel 255.
        CityPracticalLight lt = lights[idx];
        float range = max(lt.range, 1e-4f);
        float3 ab = float3(lt.posB) - float3(lt.posA);
        float abLen2 = dot(ab, ab);
        bool tube = (lt.flags & 3u) == 1u && abLen2 > 1e-8f;
        float3 l0 = float3(lt.posA) - pos;
        float t = tube ? saturate(-dot(l0, ab) / abLen2) : 0.f;
        float3 toLight = l0 + ab * t;
        float dist = max(length(toLight), 1e-3f * range);
        float r = dist / range, r2 = r * r;
        float window = saturate(1.f - r2 * r2);
        float standOff = max(lt.radius, .075f * range);
        float atten = (window * window) / (dist * dist + standOff * standOff + 1e-5f);
        if (atten <= 1e-6f) continue;
        float cosT = dot(viewDir, toLight / dist);
        float phase = mix(.07957747f, phaseHG(cosT, .35f), .55f);
        sum += float3(lt.color) * (atten * phase);
    }
    return sum;
}

// Static interleaved gradient noise. No temporal jitter is introduced on seek.
static float staticIgn(uint3 id) {
    float2 p = float2(id.xy) + float(id.z) * float2(5.588238f, 3.14159f);
    return fract(52.9829189f * fract(.06711056f * p.x + .00583715f * p.y));
}

// 8×6×4. Optional counters are queries, shadows, nonzero fixture substeps,
// and froxels attenuated by clouds. The uncounted specialization omits buffer 4.
kernel void fogInject(constant FroxelFogCB &cb [[buffer(0)]],
                      instance_acceleration_structure scene [[buffer(1)]],
                      const device CityPracticalLight *lights [[buffer(2)]],
                      const device uint *cells [[buffer(3)]],
                      device atomic_uint *stats [[buffer(4), function_constant(countFog)]],
                      texture3d<half, access::write> volume [[texture(0)]],
                      uint3 id [[thread_position_in_grid]],
                      uint lane [[thread_index_in_simdgroup]]) {
    if (any(id >= grid)) return;
    uint4 counts = 0;
    float2 uv = (float2(id.xy) + .5f) / float2(grid.xy);
    float3 dir = froxelRayDir(cb, uv);
    float cosView = max(dot(dir, cb.forwardFar.xyz), .1f);
    float z0 = sliceZ(cb, float(id.z)), z1 = sliceZ(cb, float(id.z + 1u));
    float ign = staticIgn(id);
    float zMid = mix(z0, z1, .25f + .50f * ign);
    float3 pMid = cb.eyeTanHalfFovY.xyz + dir * (zMid / cosView);
    float3 sunDir = cb.sunDirDaylight.xyz;
    float daylight = cb.sunDirDaylight.w;
    bool harbor = (cb.fogFlags & 2u) != 0u;
    float visibility = 1.f;
    if (!harbor && !insideDawnBathroom(pMid)) {
        ray shadow;
        shadow.origin = pMid;
        shadow.direction = sunDir;
        shadow.min_distance = .05f;
        shadow.max_distance = 80.f;
        intersection_params params;
        params.assume_geometry_type(geometry_type::triangle);
        params.set_opacity_cull_mode(opacity_cull_mode::non_opaque);
        params.accept_any_intersection(true);
        intersection_query<instancing, triangle_data> query(shadow, scene, 0x01u, params);
        // Opaque triangles commit automatically. Never commit a cutout.
        while (query.next()) {}
        bool hit = query.get_committed_intersection_type() == intersection_type::triangle;
        visibility = hit ? 0.f : 1.f;
        if (countFog) counts.xy = uint2(1u, uint(hit));
    }
    float transmission = cloudKeyTransmission(cb, pMid);
    if (countFog) counts.w = uint(transmission < 1.f);
    float phase = phaseHgDraine(dot(dir, sunDir), cb.phaseParams);
    float gain = mix(.45f, .92f, saturate(daylight)) * (.92f + .16f * cb.audioLow);
    if (harbor) gain *= .62f;
    float3 sunScatter = cb.sunRadianceTime.xyz * (visibility * transmission * phase * gain);
    if (cb.actFlagsCanvas.y & 2u) {
        float luma = dot(sunScatter, float3(.2126f, .7152f, .0722f));
        sunScatter = mix(sunScatter, float3(.62f, .32f, .84f) * luma, .30f);
    }

    uint act = cb.actFlagsCanvas.x;
    uint set = act == 2u ? 0u : act == 0u ? 1u : 2u;
    // HLSL smoothstep(.68, .08, daylight) has descending endpoints.
    float n = saturate((daylight - .68f) / (.08f - .68f));
    float nightWeight = n * n * (3.f - 2.f * n);
    float3 scatter = 0.f;
    float extinction = 0.f;
    for (uint sub = 0; sub < 2; ++sub) {
        float jitter = fract(ign + float(sub) * .5f);
        float u = (float(sub) + .25f + .50f * jitter) * .5f;
        float viewZ = mix(z0, z1, u);
        float3 p = cb.eyeTanHalfFovY.xyz + dir * (viewZ / cosView);
        float sigma = mediumExtinction(cb, p);
        float3 localScatter = cb.ambientSkyDensity.xyz + sunScatter;
        float fade = 1.f - smoothstep(70.f, 88.f, viewZ);
        if ((cb.fogFlags & 1u) && nightWeight > .001f && sigma > 1e-6f && fade > .001f) {
            float3 setPos = set == 0u ? (p - cb.taipeiKit.xyz) * cb.taipeiKit.w : p;
            float3 practical = practicalScatter(lights, cells, set, setPos, dir);
            localScatter += practical * (nightWeight * 1.45f * fade);
            if (countFog) counts.z += uint(any(practical > 0.f));
        }
        scatter += (localScatter * cb.fogTintUnits.xyz) * (sigma * .5f);
        extinction += sigma * .5f;
    }
    volume.write(half4(max(float4(scatter, extinction), 0.f)), id);
    if (countFog) {
        uint4 totals = simd_sum(counts);
        if (lane == 0) {
            for (uint i = 0; i < 4; ++i) {
                if (totals[i]) atomic_fetch_add_explicit(stats + i, totals[i], memory_order_relaxed);
            }
        }
    }
}

// 8×6×4. Ping-pong the original separable X, Y and Z passes in that order.
kernel void fogFilter(constant FroxelFogCB &cb [[buffer(0)]],
                      constant uint &axis [[buffer(1)]],
                      texture3d<float, access::read> input [[texture(0)]],
                      texture3d<half, access::write> output [[texture(1)]],
                      uint3 id [[thread_position_in_grid]]) {
    if (any(id >= grid)) return;
    int3 p = int3(id), upper = int3(grid) - 1;
    int3 delta = axis == 0u ? int3(1, 0, 0) : axis == 1u ? int3(0, 1, 0) : int3(0, 0, 1);
    float4 lo = input.read(uint3(clamp(p - delta, int3(0), upper)));
    float4 hi = input.read(uint3(clamp(p + delta, int3(0), upper)));
    output.write(half4(.25f * lo + .50f * input.read(id) + .25f * hi), id);
}

// 8×6×1. One thread integrates all slices along a single camera ray.
kernel void fogIntegrate(constant FroxelFogCB &cb [[buffer(0)]],
                         texture3d<float, access::read> input [[texture(0)]],
                         texture3d<half, access::write> output [[texture(1)]],
                         uint2 id [[thread_position_in_grid]]) {
    if (any(id >= grid.xy)) return;
    float2 uv = (float2(id) + .5f) / float2(grid.xy);
    float cosView = max(dot(froxelRayDir(cb, uv), cb.forwardFar.xyz), .1f);
    float3 scatter = 0.f;
    float trans = 1.f;
    float prev = sliceZ(cb, 0.f);
    for (uint k = 0; k < grid.z; ++k) {
        float next = sliceZ(cb, float(k + 1u));
        float ds = (next - prev) / cosView;
        prev = next;
        float4 v = max(input.read(uint3(id, k)), 0.f);
        float sliceT = exp(-v.a * ds);
        float3 sliceS = v.a < 1e-6f ? v.rgb * ds : v.rgb * ((1.f - sliceT) / v.a);
        scatter += trans * sliceS;
        trans *= sliceT;
        output.write(half4(half3(scatter), half(trans)), uint3(id, k));
    }
}

// 8×8. Preserve alpha and explicitly copy near-plane pixels because the
// Metal graph writes a separate HDR texture instead of updating in place.
kernel void fogComposite(constant FroxelFogCB &cb [[buffer(0)]],
                         texture3d<float, access::sample> integrated [[texture(0)]],
                         texture2d<float, access::read> depth [[texture(1)]],
                         texture2d<half, access::read> hdr [[texture(2)]],
                         texture2d<half, access::write> output [[texture(3)]],
                         uint2 id [[thread_position_in_grid]]) {
    uint2 size = cb.actFlagsCanvas.zw;
    if (any(id >= size)) return;
    half4 src = hdr.read(id);
    float2 uv = (float2(id) + .5f) / float2(size);
    float cosView = max(dot(froxelRayDir(cb, uv), cb.forwardFar.xyz), .1f);
    float viewZ = depth.read(id).r * cosView;
    if (viewZ > cb.upNear.w) {
        float k = viewZToSlice(cb, viewZ);
        float d = float(grid.z);
        float w = clamp((k - .5f) / d, .5f / d, (d - .5f) / d);
        constexpr sampler linearClamp(coord::normalized, address::clamp_to_edge, filter::linear);
        float4 fog = integrated.sample(linearClamp, float3(uv, w), level(0.f));
        if (k < 1.f) fog = mix(float4(0.f, 0.f, 0.f, 1.f), fog, saturate(k));
        src.rgb = half3(max(float3(src.rgb) * saturate(fog.a) + max(fog.rgb, 0.f), 0.f));
    }
    output.write(src, id);
}
