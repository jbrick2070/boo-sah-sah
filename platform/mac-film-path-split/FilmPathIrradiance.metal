#include "../mac-film-path/FilmDiffusePath.metal"

// Mirrors the M2_RT opaque path gate in m2_mesh.hlsl. The caller must use
// evaluated material/part IDs, metalness and camera distance from the same
// surface as the lighting pass; an intersection alone is not sufficient.
struct FilmPathGateInput {
    float distance, metallic;
    uint material, part, act, pathLevel, aovMode, temporalSampling, forceTemporal, alphaCutout;
};
float filmPathWeight(FilmPathGateInput s) {
    bool glass=s.material==3u || s.material==4u || s.material==18u || s.material==35u || s.material==40u;
    bool marble=s.part>=900u && s.part<920u;
    if(s.alphaCutout || s.pathLevel==0u || s.aovMode!=0u || glass || marble ||
       s.material==7u || s.material==12u || s.material==17u || s.material==21u || s.material==34u ||
       (s.material==9u && s.act==2u) || !(s.metallic<.98f)) return 0.f;
    return (1.f-smoothstep(150.f,230.f,s.distance))*((s.temporalSampling || s.forceTemporal) ? 1.f : .55f);
}
kernel void filmPathEligibility(device const FilmPathGateInput* input [[buffer(0)]],
                                device float* output [[buffer(1)]], uint id [[thread_position_in_grid]]) {
    output[id]=filmPathWeight(input[id]);
}

kernel void filmPathIrradiance(primitive_acceleration_structure scene [[buffer(0)]],
                        device const float4* vertices [[buffer(1)]], device const uint* indices [[buffer(2)]],
                        constant PathParams& params [[buffer(5)]],
                        device const float2* uvs [[buffer(6)]], device const uint* materials [[buffer(7)]],
                        texture2d_array<float> albedo [[texture(0)]], texture2d_array<float> ormt [[texture(1)]],
                        texture2d_array<float> env [[texture(2)]], texture2d<float,access::read> input [[texture(3)]],
                        texture2d<float,access::read> depth [[texture(4)]], texture2d<float,access::write> output [[texture(5)]],
                        sampler materialSampler [[sampler(0)]], sampler envSampler [[sampler(1)]],
                        uint2 xy [[thread_position_in_grid]]) {
    if(xy.x>=params.width || xy.y>=params.height) return;
    float d=depth.read(xy).r;
    if(!isfinite(d) || d<=0.f || d>=999.f) { output.write(float4(0.f),xy); return; }
    uint pixel=xy.x+xy.y*params.width;
    float2 screen=(float2(xy)+.5f)/float2(params.width,params.height)*2.f-1.f; screen.y=-screen.y;
    float scale=tan(params.eyeFov.w*.5f);
    intersector<triangle_data> cast; cast.assume_geometry_type(geometry_type::triangle);
    ray primary; primary.origin=params.eyeFov.xyz;
    primary.direction=normalize(params.forward.xyz+params.rightAspect.xyz*(screen.x*params.rightAspect.w*scale)+params.up.xyz*(screen.y*scale));
    primary.min_distance=.001f; primary.max_distance=3200.f;
    auto first=cast.intersect(primary,scene);
    if(first.type!=intersection_type::triangle || abs(first.distance-d)>max(.01f,d*.001f)) { output.write(float4(0.f),xy); return; }
    float3 n=filmPathNormal(vertices,indices,first.primitive_id,primary.direction);
    float3 p=primary.origin+primary.direction*first.distance+n*.010f;
    float3 sum=float3(0); uint firstFlags=1u; float firstBounceDistance=-1.f;
    for(uint frame=0;frame<params.temporalFrames;++frame) for(uint sample=0;sample<params.pathsPerFrame;++sample) {
        uint seed=pixel^((frame+params.frameOffset)*1597334677u)^(sample*277803737u);
        ray bounce; bounce.origin=p; bounce.direction=filmPathDirection(n,seed); bounce.min_distance=.008f; bounce.max_distance=3200.f;
        auto hit=cast.intersect(bounce,scene);
        if(hit.type!=intersection_type::triangle) { sum+=filmPathEnvironment(bounce.direction,params.sourceMode,env,envSampler); continue; }
        if(frame==0 && sample==0) { firstFlags|=2u; firstBounceDistance=hit.distance; }
        float3 hitPoint=bounce.origin+bounce.direction*hit.distance;
        float3 hitNormal=filmPathNormal(vertices,indices,hit.primitive_id,bounce.direction);
        float3 nextOrigin=hitPoint+hitNormal*.012f;
        // Diagnostic mode retains a constant material; source mode samples original
        // albedo and metalness. Alpha, emission and cloud transmission are omitted.
        float3 reflectance=float3(.65f,.55f,.40f)*(.96f*(1.f-.20f));
        if(params.sourceMode) {
            uint off=hit.primitive_id*3u;
            float2 uv0=uvs[indices[off]], uv1=uvs[indices[off+1]], uv2=uvs[indices[off+2]];
            float2 uv=uv0+hit.triangle_barycentric_coord.x*(uv1-uv0)+hit.triangle_barycentric_coord.y*(uv2-uv0);
            uint mat=min(materials[hit.primitive_id],41u);
            float mip=clamp(log2(1.f+hit.distance*1.5f),1.f,7.f);
            reflectance=saturate(albedo.sample(materialSampler,uv,mat,level(mip)).rgb)*
                (.96f*(1.f-saturate(ormt.sample(materialSampler,uv,mat,level(mip)).z)));
        }
        const float3 key=params.sourceMode ? normalize(float3(-.48f,.22f,.72f)) : normalize(float3(.35f,.8f,-.4f));
        const float3 keyRadiance=params.sourceMode ? float3(.30f,.44f,.66f) : float3(2.f,1.7f,1.4f);
        float cosine=max(dot(hitNormal,key),0.f);
        if(cosine>0.f) {
            if(frame==0 && sample==0) firstFlags|=8u;
            bool occluded=filmPathAnyHit(cast,scene,nextOrigin,key,.016f);
            if(frame==0 && sample==0 && occluded) firstFlags|=4u;
            if(!occluded) sum+=reflectance*keyRadiance*(cosine/M_PI_F);
        }
        float3 continuation=filmPathDirection(hitNormal,seed);
        bool occluded=filmPathAnyHit(cast,scene,nextOrigin,continuation,.016f);
        if(frame==0 && sample==0 && occluded) firstFlags|=16u;
        if(!occluded) sum+=reflectance*filmPathEnvironment(continuation,params.sourceMode,env,envSampler);
    }
    output.write(float4(sum/float(params.temporalFrames*params.pathsPerFrame),1.f),xy);
}

// Exact pre-post-lighting opaque response to source diffIrr, including the
// mat-20 stageTrim sheen contribution. Caller supplies source values and mask.
struct FilmIblInput {
    float4 direct, emission, other, baseIrradiance, base, f0, stageTrim, pathIrradiance;
    float metallic, occlusion, weight; uint pathValid, materialId; uint padding0, padding1, padding2;
};
struct FilmIblOutput { float4 direct, emission, diffuse, combined; };
kernel void filmReplaceDiffuseIbl(device const FilmIblInput* source [[buffer(0)]],
                                  device FilmIblOutput* output [[buffer(1)]],
                                  uint id [[thread_position_in_grid]]) {
    FilmIblInput s=source[id];
    float3 irradiance=s.baseIrradiance.rgb;
    if(s.pathValid && s.weight>0.f)
        irradiance=mix(irradiance,min(s.pathIrradiance.rgb,float3(12.f)),s.weight);
    float3 kd=(1.f-s.f0.rgb)*(1.f-s.metallic);
    float3 diffuse=(kd*s.base.rgb+(s.materialId==20u?s.stageTrim.rgb:float3(0.f)))*irradiance*s.occlusion;
    output[id]={s.direct,s.emission,float4(diffuse,0.f),float4(s.direct.rgb+s.emission.rgb+s.other.rgb+diffuse,1.f)};
}
