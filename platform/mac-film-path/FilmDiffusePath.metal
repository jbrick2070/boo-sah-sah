#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal;
using namespace raytracing;

struct CameraRay { float4 origin; float4 direction; };
struct PathOutput { float4 color; float primaryDistance, firstDistance; uint flags, padding; };
struct PathParams { float4 eyeFov, rightAspect, up, forward; uint width, height, temporalFrames, pathsPerFrame, frameOffset, sourceMode; };

// Same generator, cosine basis, and per-frame/per-path seed mix as the source.
// The convergence test averages successive temporal seeds in one dispatch.
float filmPathRandom(thread uint& state) {
    state=state*747796405u+2891336453u;
    uint word=((state>>((state>>28u)+4u))^state)*277803737u;
    return float((word^(word>>22u))>>8u)*(1.0f/16777216.0f);
}
float3 filmPathDirection(float3 n,thread uint& state) {
    float radius2=filmPathRandom(state),phi=6.283185307179586f*filmPathRandom(state);
    float3 up=abs(n.y)<.94f ? float3(0,1,0) : float3(1,0,0);
    float3 tangent=normalize(cross(up,n)),bitangent=cross(n,tangent);
    return n*sqrt(1.f-radius2)+(tangent*cos(phi)+bitangent*sin(phi))*sqrt(radius2);
}
float3 filmPathEnvironment(float3 direction, uint sourceMode, texture2d_array<float> env, sampler envSampler) {
    if (sourceMode) {
        float3 d=normalize(direction);
        float2 uv=float2(atan2(d.x,d.z)/(2.f*M_PI_F)+.5f,acos(clamp(d.y,-1.f,1.f))/M_PI_F);
        return env.sample(envSampler,uv,0,level(1.44f)).rgb*.55f;
    }
    // Explicit diagnostic sky; Windows uses its authored sky and HDR assets.
    return float3(.10f,.14f,.22f)+max(direction.y,0.f)*float3(.20f,.25f,.36f);
}
float3 filmPathNormal(device const float4* vertices,device const uint* indices,uint primitive,float3 incoming) {
    uint offset=primitive*3u;
    float3 a=vertices[indices[offset]].xyz,b=vertices[indices[offset+1]].xyz,c=vertices[indices[offset+2]].xyz;
    float3 n=normalize(cross(b-a,c-a));
    return dot(n,incoming)>0.f ? -n : n;
}
bool filmPathAnyHit(intersector<triangle_data> cast,primitive_acceleration_structure scene,float3 origin,float3 direction,float minimum) {
    ray r; r.origin=origin; r.direction=direction; r.min_distance=minimum; r.max_distance=3200.f;
    return cast.intersect(r,scene).type==intersection_type::triangle;
}

kernel void filmDiffusePath(primitive_acceleration_structure scene [[buffer(0)]],
                        device const float4* vertices [[buffer(1)]], device const uint* indices [[buffer(2)]],
                        constant PathParams& params [[buffer(5)]],
                        device const float2* uvs [[buffer(6)]], device const uint* materials [[buffer(7)]],
                        texture2d_array<float> albedo [[texture(0)]], texture2d_array<float> ormt [[texture(1)]],
                        texture2d_array<float> env [[texture(2)]], texture2d<float,access::read> input [[texture(3)]],
                        texture2d<float,access::read> depth [[texture(4)]], texture2d<float,access::write> output [[texture(5)]],
                        sampler materialSampler [[sampler(0)]], sampler envSampler [[sampler(1)]],
                        uint2 xy [[thread_position_in_grid]]) {
    if(xy.x>=params.width || xy.y>=params.height) return;
    float4 original=input.read(xy); float d=depth.read(xy).r;
    if(!isfinite(d) || d<=0.f || d>=999.f) { output.write(original,xy); return; }
    uint pixel=xy.x+xy.y*params.width;
    float2 screen=(float2(xy)+.5f)/float2(params.width,params.height)*2.f-1.f; screen.y=-screen.y;
    float scale=tan(params.eyeFov.w*.5f);
    intersector<triangle_data> cast; cast.assume_geometry_type(geometry_type::triangle);
    ray primary; primary.origin=params.eyeFov.xyz;
    primary.direction=normalize(params.forward.xyz+params.rightAspect.xyz*(screen.x*params.rightAspect.w*scale)+params.up.xyz*(screen.y*scale));
    primary.min_distance=.001f; primary.max_distance=3200.f;
    auto first=cast.intersect(primary,scene);
    if(first.type!=intersection_type::triangle || abs(first.distance-d)>max(.01f,d*.001f)) { output.write(original,xy); return; }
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
    // Conservative additive preview only; source replaces a distinct diffuse-IBL
    // term, which the current film graph does not yet expose separately.
    uint off=first.primitive_id*3u; float2 a=uvs[indices[off]], b=uvs[indices[off+1]], c=uvs[indices[off+2]];
    float2 uv=a+first.triangle_barycentric_coord.x*(b-a)+first.triangle_barycentric_coord.y*(c-a);
    uint mat=min(materials[first.primitive_id],41u);
    float3 receiver=saturate(albedo.sample(materialSampler,uv,mat,level(0.f)).rgb)*
       (.96f*(1.f-saturate(ormt.sample(materialSampler,uv,mat,level(0.f)).z)));
    output.write(float4(original.rgb+receiver*sum/float(params.temporalFrames*params.pathsPerFrame)*.15f,original.a),xy);
}

// Verification-only depth fixture: actual AS hits except a central occluding strip.
kernel void filmPathTestDepth(primitive_acceleration_structure scene [[buffer(0)]],
                              constant PathParams& params [[buffer(1)]],
                              texture2d<float,access::write> depth [[texture(0)]], uint2 xy [[thread_position_in_grid]]) {
    if(xy.x>=params.width || xy.y>=params.height) return;
    float2 screen=(float2(xy)+.5f)/float2(params.width,params.height)*2.f-1.f; screen.y=-screen.y;
    float scale=tan(params.eyeFov.w*.5f);
    ray r; r.origin=params.eyeFov.xyz;
    r.direction=normalize(params.forward.xyz+params.rightAspect.xyz*(screen.x*params.rightAspect.w*scale)+params.up.xyz*(screen.y*scale));
    r.min_distance=.001f; r.max_distance=3200.f;
    intersector<triangle_data> cast; cast.assume_geometry_type(geometry_type::triangle);
    auto h=cast.intersect(r,scene); float d=h.type==intersection_type::triangle ? h.distance : 1000.f;
    if(xy.x<params.width/8 && d<999.f) d=max(.001f,d*.5f);
    depth.write(float4(d),xy);
}
