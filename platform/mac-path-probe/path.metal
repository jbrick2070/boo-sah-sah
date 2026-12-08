#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal;
using namespace raytracing;

struct CameraRay { float4 origin; float4 direction; };
struct PathOutput { float4 color; float primaryDistance, firstDistance; uint flags, padding; };
struct PathParams { uint width, height, temporalFrames, pathsPerFrame, frameOffset; };

// Same generator, cosine basis, and per-frame/per-path seed mix as the source.
// The convergence test averages successive temporal seeds in one dispatch.
float pathRandom(thread uint& state) {
    state=state*747796405u+2891336453u;
    uint word=((state>>((state>>28u)+4u))^state)*277803737u;
    return float((word^(word>>22u))>>8u)*(1.0f/16777216.0f);
}
float3 diffuseDirection(float3 n,thread uint& state) {
    float radius2=pathRandom(state),phi=6.283185307179586f*pathRandom(state);
    float3 up=abs(n.y)<.94f ? float3(0,1,0) : float3(1,0,0);
    float3 tangent=normalize(cross(up,n)),bitangent=cross(n,tangent);
    return n*sqrt(1.f-radius2)+(tangent*cos(phi)+bitangent*sin(phi))*sqrt(radius2);
}
float3 environment(float3 direction) {
    // Explicit diagnostic sky; Windows uses its authored sky and HDR assets.
    return float3(.10f,.14f,.22f)+max(direction.y,0.f)*float3(.20f,.25f,.36f);
}
float3 geometricNormal(device const float4* vertices,device const uint* indices,uint primitive,float3 incoming) {
    uint offset=primitive*3u;
    float3 a=vertices[indices[offset]].xyz,b=vertices[indices[offset+1]].xyz,c=vertices[indices[offset+2]].xyz;
    float3 n=normalize(cross(b-a,c-a));
    return dot(n,incoming)>0.f ? -n : n;
}
bool anyHit(intersector<triangle_data> cast,primitive_acceleration_structure scene,float3 origin,float3 direction,float minimum) {
    ray r; r.origin=origin; r.direction=direction; r.min_distance=minimum; r.max_distance=3200.f;
    return cast.intersect(r,scene).type==intersection_type::triangle;
}

kernel void diffusePath(primitive_acceleration_structure scene [[buffer(0)]],
                        device const float4* vertices [[buffer(1)]], device const uint* indices [[buffer(2)]],
                        device const CameraRay* camera [[buffer(3)]], device PathOutput* output [[buffer(4)]],
                        constant PathParams& params [[buffer(5)]], uint pixel [[thread_position_in_grid]]) {
    if(pixel>=params.width*params.height) return;
    intersector<triangle_data> cast; cast.assume_geometry_type(geometry_type::triangle);
    ray primary; primary.origin=camera[pixel].origin.xyz; primary.direction=camera[pixel].direction.xyz;
    primary.min_distance=.001f; primary.max_distance=3200.f;
    auto first=cast.intersect(primary,scene);
    if(first.type!=intersection_type::triangle) {
        output[pixel]=PathOutput{float4(environment(primary.direction),1),-1.f,-1.f,0u,0u}; return;
    }
    float3 n=geometricNormal(vertices,indices,first.primitive_id,primary.direction);
    float3 p=primary.origin+primary.direction*first.distance+n*.010f;
    float3 sum=float3(0); uint firstFlags=1u; float firstBounceDistance=-1.f;
    for(uint frame=0;frame<params.temporalFrames;++frame) for(uint sample=0;sample<params.pathsPerFrame;++sample) {
        uint seed=pixel^((frame+params.frameOffset)*1597334677u)^(sample*277803737u);
        ray bounce; bounce.origin=p; bounce.direction=diffuseDirection(n,seed); bounce.min_distance=.008f; bounce.max_distance=3200.f;
        auto hit=cast.intersect(bounce,scene);
        if(hit.type!=intersection_type::triangle) { sum+=environment(bounce.direction); continue; }
        if(frame==0 && sample==0) { firstFlags|=2u; firstBounceDistance=hit.distance; }
        float3 hitPoint=bounce.origin+bounce.direction*hit.distance;
        float3 hitNormal=geometricNormal(vertices,indices,hit.primitive_id,bounce.direction);
        float3 nextOrigin=hitPoint+hitNormal*.012f;
        // Fixed opaque material/light replace Windows texture, emissive, cloud,
        // and environment evaluations; transport topology is kept explicit.
        const float3 reflectance=float3(.65f,.55f,.40f)*(.96f*(1.f-.20f));
        const float3 key=normalize(float3(.35f,.8f,-.4f));
        const float3 keyRadiance=float3(2.f,1.7f,1.4f);
        float cosine=max(dot(hitNormal,key),0.f);
        if(cosine>0.f) {
            if(frame==0 && sample==0) firstFlags|=8u;
            bool occluded=anyHit(cast,scene,nextOrigin,key,.016f);
            if(frame==0 && sample==0 && occluded) firstFlags|=4u;
            if(!occluded) sum+=reflectance*keyRadiance*(cosine/M_PI_F);
        }
        float3 continuation=diffuseDirection(hitNormal,seed);
        bool occluded=anyHit(cast,scene,nextOrigin,continuation,.016f);
        if(frame==0 && sample==0 && occluded) firstFlags|=16u;
        if(!occluded) sum+=reflectance*environment(continuation);
    }
    output[pixel]=PathOutput{float4(sum/float(params.temporalFrames*params.pathsPerFrame),1),first.distance,firstBounceDistance,firstFlags,0u};
}
