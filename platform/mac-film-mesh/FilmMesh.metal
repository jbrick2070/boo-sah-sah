#include <metal_stdlib>
using namespace metal;
struct FilmVertex { float4 positionMaterial, normalPart, uvThicknessRoughness, tangentSign; };
struct FilmUniforms { float4 model0, model1, model2, eyeFov, rightAspect, up, forward; uint textured; };
struct FilmVarying { float4 position [[position]]; float3 world; float3 normal; float2 uv; uint material [[flat]]; };
vertex FilmVarying filmMeshVertex(uint id [[vertex_id]], const device FilmVertex* vertices [[buffer(0)]], constant FilmUniforms& u [[buffer(1)]]) {
    FilmVertex v = vertices[id];
    float4 p = float4(v.positionMaterial.xyz, 1);
    float3 world = float3(dot(u.model0,p), dot(u.model1,p), dot(u.model2,p));
    float3 d = world-u.eyeFov.xyz;
    float z = dot(d,u.forward.xyz), t = tan(u.eyeFov.w * .5);
    FilmVarying out;
    out.position = float4(dot(d,u.rightAspect.xyz)/(t*u.rightAspect.w), dot(d,u.up.xyz)/t, (z-.1)*3200.0/3199.9, z);
    float3 n = v.normalPart.xyz;
    out.normal = normalize(float3(dot(u.model0.xyz,n),dot(u.model1.xyz,n),dot(u.model2.xyz,n)));
    out.world = world;
    out.uv = v.uvThicknessRoughness.xy;
    out.material = min(uint(v.positionMaterial.w), 41u);
    return out;
}
fragment float4 filmMeshFragment(FilmVarying in [[stage_in]], constant FilmUniforms& u [[buffer(1)]],
                                 texture2d_array<float> albedo [[texture(0)]], sampler wrapSampler [[sampler(0)]]) {
    float3 base = u.textured ? albedo.sample(wrapSampler, in.uv, in.material).rgb : float3(.35,.35,.35);
    float light = .22 + .78*abs(dot(normalize(in.normal), normalize(float3(.35,.8,-.4))));
    return float4(base*light,1);
}
struct FilmSceneOutput { float4 hdr [[color(0)]]; float rayDistance [[color(1)]]; };
fragment FilmSceneOutput filmMeshOccludedFragment(FilmVarying in [[stage_in]], constant FilmUniforms& u [[buffer(1)]],
        texture2d_array<float> albedo [[texture(0)]], texture2d<float, access::read> sceneDistance [[texture(1)]],
        sampler wrapSampler [[sampler(0)]]) {
    float distance = length(in.world-u.eyeFov.xyz);
    if (distance > sceneDistance.read(uint2(in.position.xy)).r + .001) discard_fragment();
    float3 base = u.textured ? albedo.sample(wrapSampler, in.uv, in.material).rgb : float3(.35,.35,.35);
    float light = .22 + .78*abs(dot(normalize(in.normal), normalize(float3(.35,.8,-.4))));
    return {float4(base*light,1), distance};
}
