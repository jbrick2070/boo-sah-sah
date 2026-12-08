#include <metal_stdlib>
using namespace metal;
struct Vertex { float4 positionMaterial, normalPart, uvThicknessRoughness, tangentSign; };
struct Uniforms { float4 model0, model1, model2, eyeFov, rightAspect, up, forward, unused; };
struct Varying { float4 position [[position]]; float3 normal; float material; };
vertex Varying meshVertex(uint id [[vertex_id]], const device Vertex* vertices [[buffer(0)]], constant Uniforms& u [[buffer(1)]]) {
    Vertex v = vertices[id];
    float4 p = float4(v.positionMaterial.xyz, 1);
    float3 world = float3(dot(u.model0,p), dot(u.model1,p), dot(u.model2,p));
    float3 d = world-u.eyeFov.xyz;
    float z = dot(d,u.forward.xyz);
    float tanHalf = tan(u.eyeFov.w * 0.5);
    float3 n = v.normalPart.xyz;
    float3 worldNormal = normalize(float3(dot(u.model0.xyz,n),dot(u.model1.xyz,n),dot(u.model2.xyz,n)));
    Varying out;
    out.position = float4(dot(d,u.rightAspect.xyz)/(tanHalf*u.rightAspect.w), dot(d,u.up.xyz)/tanHalf, (z-0.1)*1000.0/999.9, z);
    out.normal = worldNormal;
    out.material = v.positionMaterial.w;
    return out;
}
fragment float4 meshFragment(Varying in [[stage_in]]) {
    float light = 0.22 + 0.78*abs(dot(normalize(in.normal), normalize(float3(0.35,0.8,-0.4))));
    float3 tint = mix(float3(0.12,0.36,0.44),float3(0.92,0.42,0.70),fract(in.material*0.37));
    return float4(tint*light,1);
}
