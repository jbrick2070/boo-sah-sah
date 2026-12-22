#include <metal_stdlib>

using namespace metal;

// Motion only. The scene and mesh layouts match the raster VSMain and
// VSSceneMotion in assets/shaders/m2_mesh.hlsl (film/film_core.h).
struct MotionScene {
    packed_float3 eye;
    float fov;
    packed_float3 right;
    float aspect;
    packed_float3 up;
    float time;
    packed_float3 forward;
    float reveal;
    uint width, height, act, canonical;
    float daylight, pulse;
    uint showFlags;
    float moodAccent, moodBloom, moodLight, moodCut;
    uint audioPacked;
    packed_float3 sunOverrideDir;
    float sunOverrideScale;
    uint accumFrame, interFlags;
    float2 jitterNdc;
    float4 courierLamp;
};

struct MotionDraw {
    float4 taipeiKit;
    uint instanceBase;
};

struct MotionInstance {
    float4 world[3], worldToObject[3];
    uint meshId, materialSlice, buildingSeed, flags;
};

struct MotionTransform { float4 rows[3]; };
struct MotionVertex { float4 p, n, uv, tangent; };

static_assert(sizeof(MotionScene) == 160, "BooFilmSceneConstants");
static_assert(sizeof(MotionDraw) == 32, "FilmMetalDrawUniforms");
static_assert(sizeof(MotionInstance) == 112, "InstanceData");
static_assert(sizeof(MotionTransform) == 48, "Previous rows");
static_assert(sizeof(MotionVertex) == 64, "BmeshVertex");

struct MotionVaryings {
    float4 position [[position]];
    // Interpolate homogeneous coordinates using the current triangle's
    // perspective weights. Divide by previous W only at the covered pixel.
    float3 previousXYW;
    float2 uv;
    uint material [[flat]];
    float valid;
#ifdef BOO_DENOISE_GUIDES
    float viewZ;
    uint part [[flat]];
#endif
};

struct MotionTargets {
    half2 motion [[color(0)]];   // unjittered previous - current in render pixels
    float depth [[color(1)]];    // standard D32 depth, near = 0, far = 1
    half reactive [[color(2)]];  // R8Unorm, full for unreliable correspondences
#ifdef BOO_DENOISE_GUIDES
    // Low seven bits identify the final visible material. The top bit
    // admits opaque candidates for guide validation. Sky/clear use 127.
    uint material [[color(3)]] = 127u;
#endif
};

// Keep exactly the near/far coefficient used by the converted m2-mesh-vs.
// The render pass reuses the scene's depth attachment with writes disabled.
constant float sceneDepthScale = 1.0000312328338623046875f; // 3200 / (3200 - 0.1)

static float3 clipXYW(constant MotionScene &camera, float3 relative) {
    float fy = 1.f / tan(camera.fov * .5f);
    return float3(dot(relative, float3(camera.right)) * fy / camera.aspect,
                  dot(relative, float3(camera.up)) * fy, dot(relative, float3(camera.forward)));
}

vertex MotionVaryings motionSceneVS(constant MotionScene &scene [[buffer(0)]],
                                    constant MotionDraw &draw [[buffer(1)]],
                                    constant MotionScene &previous [[buffer(2)]],
                                    const device MotionTransform *transforms [[buffer(3)]],
                                    const device MotionVertex *vertices [[buffer(4)]],
                                    const device uint *indices [[buffer(5)]],
                                    const device float4 *deformed [[buffer(6)]],
                                    const device MotionInstance *instances [[buffer(12)]],
                                    const device uint *firstIndices [[buffer(13)]],
                                    uint id [[vertex_id]], uint instanceID [[instance_id]]) {
    uint index = draw.instanceBase + instanceID;
    const device MotionInstance &instance = instances[index];
    uint vi = indices[firstIndices[instance.meshId] + id];
    float4 local = float4(vertices[vi].p.xyz, 1.f);
    float3 world(dot(instance.world[0], local), dot(instance.world[1], local), dot(instance.world[2], local));
    float3 current = clipXYW(scene, world - float3(scene.eye));
    float z = current.z;
    MotionVaryings out = {};
    out.position = float4(current.xy + scene.jitterNdc * z, (z - .1f) * sceneDepthScale, z);
    out.uv = vertices[vi].uv.xy;
    out.material = instance.materialSlice;
#ifdef BOO_DENOISE_GUIDES
    out.viewZ = z;
    out.part = instance.flags & 0xffffu;
#endif
    if (!previous.width) return out;

    // The host matches actor identities before upload. An absent actor gets
    // zero rows so an unrelated object cannot inherit its history slot.
    const device MotionTransform &prev = transforms[index];
    if (all(prev.rows[0] == 0.f) && all(prev.rows[1] == 0.f) && all(prev.rows[2] == 0.f)) return out;

    // Header.x = range count. Each following uint4 stores first vertex,
    // count and absolute float4 offset, or offset zero for a new cloth patch.
    uint count = as_type<uint4>(deformed[0]).x;
    for (uint i = 0; i < count; ++i) {
        uint4 patch = as_type<uint4>(deformed[i + 1]);
        uint delta = vi - patch.x;
        if (delta < patch.y) {
            if (!patch.z) return out;
            local.xyz = deformed[patch.z + delta].xyz;
            break;
        }
    }
    float3 oldWorld(dot(prev.rows[0], local), dot(prev.rows[1], local), dot(prev.rows[2], local));
    out.previousXYW = clipXYW(previous, oldWorld - float3(previous.eye));
    out.valid = 1.f;
    return out;
}

static float2 currentNdc(constant MotionScene &scene, float2 position) {
    float2 size(scene.width, scene.height);
    return position / size * float2(2.f, -2.f) + float2(-1.f, 1.f) - scene.jitterNdc;
}

static half2 velocity(constant MotionScene &scene, constant MotionScene &previous, float4 position, float3 clip, bool valid) {
    if (!valid || previous.width != scene.width || previous.height != scene.height || clip.z <= .001f) return half2(0.h);
    float2 delta = (clip.xy / clip.z - currentNdc(scene, position.xy)) * float2(scene.width, scene.height) * float2(.5f, -.5f);
    return half2(clamp(delta, -32768.f, 32768.f));
}

static MotionTargets reproject(constant MotionScene &scene, constant MotionScene &previous,
                               texture2d<float, access::read> previousDepth,
                               float4 position, float3 clip, bool valid, bool transparent, bool sky) {
    MotionTargets out = {half2(0.h), saturate(position.z), 1.h};
    if (!valid || previous.width != scene.width || previous.height != scene.height || clip.z <= .001f) {
        return out;
    }
    float2 ndc = clip.xy / clip.z;
    float2 size(scene.width, scene.height);
    out.motion = velocity(scene, previous, position, clip, valid);
    if (transparent || (!sky && (clip.z < .1f || clip.z > 3200.f))) return out;

    // Unlike the velocity, last frame's visibility lookup must include its
    // raster jitter. Compare with the projected previous Z of the same point,
    // not the current camera's Z or a blurred optical focus distance.
    float2 uv = (ndc + previous.jitterNdc) * float2(.5f, -.5f) + .5f;
    if (any(uv < 0.f) || any(uv >= 1.f)) return out;
    uint2 pixel = min(uint2(uv * size), uint2(scene.width, scene.height) - 1u);
    float sampled = previousDepth.read(pixel).r;
    if (sky) {
        if (sampled == 1.f) out.reactive = 0.h;
    } else {
        float expected = (clip.z - .1f) * sceneDepthScale / clip.z;
        // Allow ~2% view-depth variation on sloped surfaces, with a small
        // floor for float precision at the far end of the 0.1–3200 frustum.
        float tolerance = max(1e-6f, .002f / clip.z);
        if (sampled < 1.f && abs(sampled - expected) <= tolerance) out.reactive = 0.h;
    }
    return out;
}

fragment MotionTargets motionOpaquePS(MotionVaryings in [[stage_in]],
                                       constant MotionScene &scene [[buffer(0)]],
                                       constant MotionScene &previous [[buffer(2)]],
                                       texture2d<float, access::read> previousDepth [[texture(1)]]) {
    // Primary ray glass participates in the opaque draw list.
    uint m = in.material;
    bool glass = m == 3u || m == 4u || m == 18u || m == 35u || m == 40u;
    MotionTargets out = reproject(scene, previous, previousDepth, in.position, in.previousXYW,
                                  in.valid > .999f, glass, false);
#ifdef BOO_DENOISE_GUIDES
    // PSMain's isDenoisable predicate, plus the separate media-facade
    // pass which has no matching ray guides even on coplanar geometry.
    bool eligible = !glass && m != 34u && m != 12u && !(m == 9u && scene.act == 2u)
                 && m != 21u && m != 17u && in.viewZ < 480.f && in.part != 142u;
    out.material = min(m, 41u) | (eligible ? 0x80u : 0u);
#endif
    return out;
}

// Reproduce PSDepthCutout's Lite and normal sampler selection.
static float cutoutAlpha(constant MotionScene &scene, MotionVaryings in, texture2d_array<float> albedo,
                         sampler anisoWrap, sampler linearWrap) {
    uint layer = min(in.material, 41u);
    return (scene.interFlags & (1u << 20)) ? albedo.sample(linearWrap, in.uv, layer).a
                                           : albedo.sample(anisoWrap, in.uv, layer).a;
}

fragment MotionTargets motionCutoutPS(MotionVaryings in [[stage_in]],
                                       constant MotionScene &scene [[buffer(0)]],
                                       constant MotionScene &previous [[buffer(2)]],
                                       texture2d_array<float> albedo [[texture(0)]],
                                       texture2d<float, access::read> previousDepth [[texture(1)]],
                                       sampler anisoWrap [[sampler(0)]], sampler linearWrap [[sampler(1)]]) {
    float alpha = cutoutAlpha(scene, in, albedo, anisoWrap, linearWrap);
    if (alpha < .44f) discard_fragment();
    MotionTargets out = reproject(scene, previous, previousDepth, in.position, in.previousXYW,
                                  in.valid > .999f, alpha < .99f, false);
#ifdef BOO_DENOISE_GUIDES
    out.material = min(in.material, 41u);
#endif
    return out;
}

fragment MotionTargets motionGlassPS(MotionVaryings in [[stage_in]],
                                      constant MotionScene &scene [[buffer(0)]],
                                      constant MotionScene &previous [[buffer(2)]],
                                      texture2d<float, access::read> previousDepth [[texture(1)]]) {
    // Keep the pane's own motion while rejecting refracted background history.
    MotionTargets out = reproject(scene, previous, previousDepth, in.position, in.previousXYW,
                                  in.valid > .999f, true, false);
#ifdef BOO_DENOISE_GUIDES
    out.material = min(in.material, 41u);
#endif
    return out;
}

// Directions have homogeneous W = 0 so translation cannot move the sky.
static float3 skyDirection(constant MotionScene &scene, float2 position) {
    float2 p = currentNdc(scene, position);
    return float3(scene.forward) + (float3(scene.right) * p.x * scene.aspect +
                                    float3(scene.up) * p.y) * tan(scene.fov * .5f);
}

vertex float4 motionSkyVS(uint id [[vertex_id]]) {
    float2 uv((id << 1u) & 2u, id & 2u);
    return float4(uv * float2(2.f, -2.f) + float2(-1.f, 1.f), 1.f, 1.f);
}

fragment MotionTargets motionSkyPS(float4 position [[position]],
                                    constant MotionScene &scene [[buffer(0)]],
                                    constant MotionScene &previous [[buffer(2)]],
                                    texture2d<float, access::read> previousDepth [[texture(1)]]) {
    if (!previous.width || ((scene.showFlags | previous.showFlags) & 128u)) {
        // The orbital insert is authored entirely in screen space.
        return {half2(0.h), 1.f, 1.h};
    }
    return reproject(scene, previous, previousDepth, position, clipXYW(previous, skyDirection(scene, position.xy)),
                     true, false, true);
}

// Motion blur (FilmMotionBlur.swift) reads the vectors alone: no depth pair and no history test. It never
// draws the orbital insert, and glass moves with its own pane as above.
fragment half2 velocityMeshPS(MotionVaryings in [[stage_in]], constant MotionScene &scene [[buffer(0)]],
                              constant MotionScene &previous [[buffer(2)]]) {
    return velocity(scene, previous, in.position, in.previousXYW, in.valid > .999f);
}

fragment half2 velocityCutoutPS(MotionVaryings in [[stage_in]], constant MotionScene &scene [[buffer(0)]],
                                constant MotionScene &previous [[buffer(2)]],
                                texture2d_array<float> albedo [[texture(0)]],
                                sampler anisoWrap [[sampler(0)]], sampler linearWrap [[sampler(1)]]) {
    if (cutoutAlpha(scene, in, albedo, anisoWrap, linearWrap) < .44f) discard_fragment();
    return velocity(scene, previous, in.position, in.previousXYW, in.valid > .999f);
}

fragment half2 velocitySkyPS(float4 position [[position]], constant MotionScene &scene [[buffer(0)]],
                             constant MotionScene &previous [[buffer(2)]]) {
    return velocity(scene, previous, position, clipXYW(previous, skyDirection(scene, position.xy)), true);
}
