// Reuse the experimental renderer's real vertex, material, and GGX functions.
#include "../mac-film-mesh/FilmMesh.metal"

struct SplitLightOutput { float4 ambient [[color(0)]]; float4 direct [[color(1)]]; float distance [[color(2)]]; };
fragment SplitLightOutput splitFilmLighting(FilmVarying in [[stage_in]], bool front [[front_facing]],
        constant FilmUniforms& u [[buffer(1)]], texture2d_array<float> albedo [[texture(0)]],
        texture2d<float, access::read> sceneDistance [[texture(1)]], texture2d_array<float> normals [[texture(2)]],
        texture2d_array<float> ormt [[texture(3)]], sampler wrapSampler [[sampler(0)]]) {
    // Match filmShade sampling order and its ambient/direct decomposition.
    float3 base=(u.materialOptions&1u) ? albedo.sample(wrapSampler,in.uv,in.material).rgb : float3(.35);
    float2 xy=(u.materialOptions&2u) ? normals.sample(wrapSampler,in.uv,in.material).xy : float2(.5);
    float4 orm=(u.materialOptions&4u) ? ormt.sample(wrapSampler,in.uv,in.material) : float4(1,.5,0,0);
    float distance=length(in.world-u.eyeFov.xyz);
    float3 n=filmNormal(in.normal,in.tangent,xy,distance,in.material,front);
    float3 v=normalize(u.eyeFov.xyz-in.world),l=normalize(float3(.35,.8,-.4));
    float rough=clamp(orm.y,.020,.98),metallic=saturate(orm.z);
    float3 ambient=base*orm.x*.12, direct=filmGgx(n,v,l,base,rough,metallic)*2.0;
    if (!filmAlbedoCovered(in, albedo) || distance > sceneDistance.read(uint2(in.position.xy)).r + .001) discard_fragment();
    return {float4(ambient,1),float4(direct,1),distance};
}

kernel void composeDirectShadow(texture2d<float,access::read> ambient [[texture(0)]],
                                texture2d<float,access::read> direct [[texture(1)]],
                                texture2d<float,access::read> emission [[texture(2)]],
                                texture2d<float,access::read> visibility [[texture(3)]],
                                texture2d<float,access::write> output [[texture(4)]],
                                uint2 p [[thread_position_in_grid]]) {
    if(p.x>=output.get_width() || p.y>=output.get_height()) return;
    float3 value=ambient.read(p).rgb+emission.read(p).rgb+visibility.read(p).r*direct.read(p).rgb;
    output.write(float4(value,1),p);
}
