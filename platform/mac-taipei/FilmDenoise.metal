#include <metal_stdlib>

using namespace metal;

// PSRay's interFlags bit 18 path in assets/shaders/m2_mesh.hlsl emits the
// complete noisy HDR image, a signed world normal with linear roughness in W,
// and the two linear surface reflectances. Only the bit-18 outputs qualify:
// ordinary spatial split guides contain irradiance, hit distances and
// nonzero modulation terms in the same slots.
enum GuideClass : uint {
    eligible = 0, depthMismatch = 1, absent = 2, invalid = 3, excluded = 4
};

// Use exponent bits so Metal fast-math cannot discard nonfinite checks.
static bool finiteHalf4(half4 v) {
    return all((as_type<ushort4>(v) & ushort(0x7c00)) != ushort(0x7c00));
}

static bool finiteBits(uint v) {
    return (v & 0x7f800000u) != 0x7f800000u;
}

static GuideClass classifyGuide(uint4 packed, float z, half4 nr, half4 diffuse, half4 specular,
                                uint material) {
    // The split pass clears to the same sentinel the raster companion
    // writes when its draw replaces a ray fragment at equal depth.
    if (packed.w == as_type<uint>(600000.f)) return absent;
    if (any(packed.xyz != 0u) || !finiteBits(packed.w) || !finiteBits(as_type<uint>(z)) ||
        !finiteHalf4(nr) || !finiteHalf4(diffuse) || !finiteHalf4(specular)) return invalid;
    float viewZ = as_type<float>(packed.w);
    float normalLength2 = dot(float3(nr.xyz), float3(nr.xyz));
    if (viewZ <= 0.f || z < 0.f || z > 1.f || normalLength2 < .98f || normalLength2 > 1.02f ||
        nr.w < 0.h || nr.w > 1.h || diffuse.a != 1.h || specular.a != 1.h ||
        any(diffuse.rgb < 0.h) || any(diffuse.rgb > 1.h) ||
        any(specular.rgb < 0.h) || any(specular.rgb > 1.h)) return invalid;

    // A later cutout, facade or pane may cover a perfectly valid earlier
    // guide. Validate both the material class and the final raster depth.
    if (!(material & 0x80u) || viewZ >= 480.f) return excluded;
    float expected = (viewZ - .1f) * 1.0000312328338623046875f / viewZ;
    if (abs(z - expected) > max(2e-6f, .0005f / viewZ)) return depthMismatch;
    return eligible;
}

static void countPixels(device atomic_uint *counter, bool selected) {
    uint count = simd_sum(uint(selected));
    if (simd_is_first() && count) atomic_fetch_add_explicit(counter, count, memory_order_relaxed);
}

// Slots 0–4 partition the frame. Slot 7 counts actual RR guides, including
// guides subsequently rejected by the final visibility test.
kernel void filmDenoiseGuides(texture2d<half, access::read> normalRoughness [[texture(0)]],
                               texture2d<half, access::read> diffuse [[texture(1)]],
                               texture2d<half, access::read> specular [[texture(2)]],
                               texture2d<uint, access::read> modulationDepth [[texture(3)]],
                               texture2d<float, access::read> motionDepth [[texture(4)]],
                               texture2d<half, access::write> roughness [[texture(5)]],
                               texture2d<half, access::write> ignore [[texture(6)]],
                               texture2d<uint, access::read> material [[texture(7)]],
                               device atomic_uint *stats [[buffer(0)]],
                               uint2 p [[thread_position_in_grid]]) {
    if (p.x >= roughness.get_width() || p.y >= roughness.get_height()) return;
    half4 nr = normalRoughness.read(p);
    GuideClass kind = classifyGuide(modulationDepth.read(p), motionDepth.read(p).r, nr,
                                    diffuse.read(p), specular.read(p), material.read(p).r);
    bool valid = kind != absent && kind != invalid;
    roughness.write(half4(valid ? nr.w : 1.h), p);
    // MTLFXTemporalDenoisedScaler uses one for areas it must ignore.
    ignore.write(half4(kind == eligible ? 0.h : 1.h), p);
    for (uint i = 0; i <= excluded; ++i) countPixels(stats + i, kind == i);
    countPixels(stats + 7, valid);
}

// Same-size HDR denoise only. Keep the original alpha and bypass excluded
// pixels exactly, even if the scaler filtered across an eligibility edge.
kernel void filmDenoiseMerge(texture2d<half, access::read> original [[texture(0)]],
                              texture2d<half, access::read> denoised [[texture(1)]],
                              texture2d<half, access::read> ignore [[texture(2)]],
                              texture2d<half, access::write> merged [[texture(3)]],
                              texture2d<uint, access::read> material [[texture(4)]],
                              device atomic_uint *stats [[buffer(0)]],
                              uint2 p [[thread_position_in_grid]]) {
    if (p.x >= merged.get_width() || p.y >= merged.get_height()) return;
    half4 result = original.read(p);
    bool bad = false, changed = false;
    if (ignore.read(p).r == 0.h) {
        half4 filtered = denoised.read(p);
        bad = !finiteHalf4(filtered);
        if (!bad) {
            // Emissive windows and rippling water carry high-frequency
            // authored light which is largely absent from the albedo guides.
            // Keep more of that radiance than on ordinary diffuse surfaces.
            // Same material IDs as isCurtainWall and the water pass in m2_mesh.
            uint m = material.read(p).r & 127u;
            bool windows = m == 5u || m == 13u || m == 14u;
            float strength = windows ? 1.f/3.f : (m == 7u ? .45f : .85f);
            half3 rgb = half3(mix(float3(result.rgb), float3(filtered.rgb), strength));
            changed = any(as_type<ushort3>(rgb) != as_type<ushort4>(result).rgb);
            result.rgb = rgb;
        }
    }
    merged.write(result, p);
    countPixels(stats + 5, bad);
    countPixels(stats + 6, changed);
}
