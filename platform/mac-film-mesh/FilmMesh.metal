#include <metal_stdlib>
using namespace metal;
struct FilmVertex { float4 positionMaterial, normalPart, uvThicknessRoughness, tangentSign; };
struct FilmUniforms { float4 model0, model1, model2, eyeFov, rightAspect, up, forward; uint materialOptions; float seconds; };
struct FilmVarying { float4 position [[position]]; float3 world; float3 normal; float4 tangent; float2 uv; float thickness; uint material [[flat]], part [[flat]]; };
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
    float3 tangent=v.tangentSign.xyz;
    out.tangent=float4(normalize(float3(dot(u.model0.xyz,tangent),dot(u.model1.xyz,tangent),dot(u.model2.xyz,tangent))),v.tangentSign.w);
    out.world = world;
    out.uv = v.uvThicknessRoughness.xy;
    out.thickness = v.uvThicknessRoughness.z;
    out.material = min(uint(v.positionMaterial.w), 41u);
    out.part = uint(v.normalPart.w);
    return out;
}
struct FilmCityInstance { float4 row0,row1,row2; };
float3 filmCityNormal(float3 c0,float3 c1,float3 c2,float3 n) {
    float3 normal=cross(c1,c2)*n.x+cross(c2,c0)*n.y+cross(c0,c1)*n.z;
    return normalize(normal*(dot(c0,cross(c1,c2))<0 ? -1.f : 1.f));
}
kernel void filmCityNormalReference(device float4* output [[buffer(0)]],uint id [[thread_position_in_grid]]) {
    if (id==0) output[0]=float4(filmCityNormal(float3(2,0,0),float3(0,1,0),float3(0,0,.5),normalize(float3(1,1,1))),1);
}
vertex FilmVarying filmCityVertex(uint id [[vertex_id]], uint instanceId [[instance_id]],
        const device FilmVertex* vertices [[buffer(0)]], constant FilmUniforms& u [[buffer(1)]],
        const device FilmCityInstance* instances [[buffer(2)]]) {
    FilmVertex v=vertices[id]; FilmCityInstance m=instances[instanceId];
    float4 p=float4(v.positionMaterial.xyz,1);
    float3 world=float3(dot(m.row0,p),dot(m.row1,p),dot(m.row2,p));
    float3 d=world-u.eyeFov.xyz;
    float z=dot(d,u.forward.xyz), t=tan(u.eyeFov.w*.5);
    FilmVarying out;
    out.position=float4(dot(d,u.rightAspect.xyz)/(t*u.rightAspect.w),dot(d,u.up.xyz)/t,(z-.1)*3200.0/3199.9,z);
    // City instances can be nonuniformly scaled. Transform normals by the
    // inverse transpose, while tangents use the forward linear transform.
    float3 c0=float3(m.row0.x,m.row1.x,m.row2.x),c1=float3(m.row0.y,m.row1.y,m.row2.y),c2=float3(m.row0.z,m.row1.z,m.row2.z);
    out.normal=filmCityNormal(c0,c1,c2,v.normalPart.xyz);
    float3 tangent=v.tangentSign.xyz;
    out.tangent=float4(normalize(c0*tangent.x+c1*tangent.y+c2*tangent.z),v.tangentSign.w);
    out.world=world; out.uv=v.uvThicknessRoughness.xy; out.thickness=v.uvThicknessRoughness.z; out.material=min(uint(v.positionMaterial.w),41u);
    out.part=uint(v.normalPart.w);
    return out;
}
// MikkTSpace reconstruction and distance fade follow PSMain in m2_mesh.hlsl.
float3 filmNormal(float3 geometric,float4 tangent,float2 sampleXY,float distance,uint material,bool front) {
    float3 n=normalize(front ? geometric : -geometric);
    float3 projected=tangent.xyz-n*dot(n,tangent.xyz);
    float len2=dot(projected,projected);
    float3 T=len2>1e-8 ? projected*rsqrt(len2) : normalize(abs(n.y)<.99 ? cross(float3(0,1,0),n) : cross(float3(1,0,0),n));
    float sign=(front ? 1.0 : -1.0)*(tangent.w>=0 ? 1.0 : -1.0);
    float3 B=cross(n,T)*sign;
    float fade=1.0/(1.0+distance*.016);
    if (material==34 || material==40) fade*=.03;
    float2 xy=(sampleXY*2.0-1.0)*fade;
    return normalize(T*xy.x+B*xy.y+n*sqrt(saturate(1.0-dot(xy,xy))));
}
// Isotropic direct GGX body from evalGgxDirect, with clearcoat and multi-scattering
// disabled until the surrounding original material and lighting paths are ported.
float3 filmGgx(float3 n,float3 v,float3 l,float3 base,float rough,float metallic) {
    float nl=saturate(dot(n,l)); if (nl<=1e-4) return float3(0);
    float nv=max(dot(n,v),1e-3);
    float3 h=normalize(v+l);
    float nh=saturate(dot(n,h)),vh=saturate(dot(v,h));
    float3 f0=mix(float3(.04),base,metallic);
    float3 F=f0+(1.0-f0)*pow(1.0-vh,5.0);
    float alpha=max(rough*rough,.0012),a2=alpha*alpha;
    float denom=nh*nh*(a2-1.0)+1.0;
    float D=a2/(M_PI_F*denom*denom);
    float k=(rough+1.0)*(rough+1.0)*.125;
    float G=(nv/(nv*(1.0-k)+k))*(nl/(nl*(1.0-k)+k));
    float3 spec=min(D*G*F/max(4.0*nv*nl,.004),float3(14.0));
    float3 diffuse=(1.0-F)*(1.0-metallic)*base/M_PI_F;
    return (diffuse+spec)*nl;
}
float3 filmShade(FilmVarying in,constant FilmUniforms& u,bool front,
                 texture2d_array<float> albedo,texture2d_array<float> normalMap,texture2d_array<float> ormt,sampler wrapSampler) {
    float3 base=(u.materialOptions&1u) ? albedo.sample(wrapSampler,in.uv,in.material).rgb : float3(.35);
    float2 normalXY=(u.materialOptions&2u) ? normalMap.sample(wrapSampler,in.uv,in.material).xy : float2(.5);
    float4 orm=(u.materialOptions&4u) ? ormt.sample(wrapSampler,in.uv,in.material) : float4(1,.5,0,0);
    const bool openingBanner=in.part==191u && in.material==33u;
    if (openingBanner) {
        base=float3(.62,.07,.035);
        orm=float4(1,.45,0,0);
        normalXY=float2(.5);
    }
    float3 n=filmNormal(in.normal,in.tangent,normalXY,length(in.world-u.eyeFov.xyz),in.material,front);
    float3 v=normalize(u.eyeFov.xyz-in.world), l=normalize(float3(.35,.8,-.4));
    float rough=clamp(orm.y,.020,.98),metallic=saturate(orm.z);
    if (openingBanner) {
        // Dusk sun and silk transmission from m2_mesh.hlsl.
        const float e=mix(11.f,-5.f,smoothstep(14.f,30.f,u.seconds))*(M_PI_F/180.f);
        const float3 sun=normalize(float3(-.92f*cos(e),sin(e),-.38f*cos(e)));
        const float3 radiance=u.seconds<26.f
            ? mix(float3(3.30f,1.70f,.72f),float3(3.60f,2.45f,1.30f),smoothstep(.02f,.19f,sun.y))*smoothstep(-.03f,.06f,sun.y)
            : float3(.52f,.78f,1.08f)*smoothstep(26.f,31.f,u.seconds);
        const float3 transmission=base*.55f*saturate(dot(-n,sun))*smoothstep(-.02f,.06f,sun.y);
        return base*.12f + (filmGgx(n,v,sun,base,rough,0.f)+transmission)*radiance;
    }
    return base*orm.x*.12 + filmGgx(n,v,l,base,rough,metallic)*2.0;
}
// Materials 29 and 36 use the authored texture alpha in the source depth
// and color cutout passes. Their transparent texels must not write depth.
bool filmAlbedoCovered(FilmVarying in, texture2d_array<float> albedo) {
    if (in.material != 29u && in.material != 36u) return true;
    constexpr sampler cutoutSampler(address::repeat, filter::linear, mip_filter::linear, max_anisotropy(16));
    return albedo.sample(cutoutSampler, in.uv, in.material).a >= 0.44f;
}

fragment float4 filmMeshFragment(FilmVarying in [[stage_in]], bool front [[front_facing]], constant FilmUniforms& u [[buffer(1)]],
                                 texture2d_array<float> albedo [[texture(0)]],texture2d_array<float> normals [[texture(2)]],
                                 texture2d_array<float> ormt [[texture(3)]], sampler wrapSampler [[sampler(0)]]) {
    const float3 shade = filmShade(in,u,front,albedo,normals,ormt,wrapSampler);
    if (!filmAlbedoCovered(in, albedo)) discard_fragment();
    return float4(shade, 1);
}
struct FilmSceneOutput { float4 hdr [[color(0)]]; float rayDistance [[color(1)]]; };
fragment FilmSceneOutput filmMeshOccludedFragment(FilmVarying in [[stage_in]], bool front [[front_facing]], constant FilmUniforms& u [[buffer(1)]],
        texture2d_array<float> albedo [[texture(0)]], texture2d<float, access::read> sceneDistance [[texture(1)]],
        texture2d_array<float> normals [[texture(2)]],texture2d_array<float> ormt [[texture(3)]],
        sampler wrapSampler [[sampler(0)]]) {
    // Sample mipmapped textures before the potentially divergent occlusion
    // discard, keeping implicit derivatives defined across the fragment quad.
    float3 shade=filmShade(in,u,front,albedo,normals,ormt,wrapSampler);
    float distance = length(in.world-u.eyeFov.xyz);
    if (!filmAlbedoCovered(in, albedo) || distance > sceneDistance.read(uint2(in.position.xy)).r + .001) discard_fragment();
    return {float4(shade,1), distance};
}

// Source crystal/celadon Beer absorption and body scattering from m2_mesh.hlsl.
// Sky reflections, stage lighting, film interference, dispersion and true
// 3D thickness remain approximations/omissions.
float3 filmOrchidGlassColor(float3 transmitted,float3 reflected,float ndotv,float thickness,float2 uv,uint material) {
    float u=saturate(uv.x), blade=uv.y<0 ? clamp(uv.y,-1.f,1.f) : clamp(uv.y*2.f-1.f,-1.f,1.f);
    float optical=clamp(thickness,material==4u ? .020f : .014f,.10f)/max(ndotv,.24f);
    float3 rate=material==4u ? float3(14.5f,4.2f,6.8f) : float3(2.8f,1.35f,1.45f);
    float3 beer=exp(-rate*optical);
    float edge=pow(1.f-ndotv,2.5f), margin=pow(saturate(abs(blade)),5.f)*smoothstep(.10f,.30f,u);
    float midrib=exp(-14.f*blade*blade)*(1.f-.45f*u);
    float3 scatter=material==4u ? float3(.012f,.048f,.032f)*(.55f+.70f*midrib) : float3(.010f,.015f,.018f)*(.25f+.75f*midrib);
    float3 rim=(material==4u ? float3(.18f,.30f,.28f) : float3(.26f,.32f,.36f))*(edge+.40f*margin);
    float3 nectar=float3(.32f,.19f,.07f)*exp(-u*5.6f)*(1.f-.45f*abs(blade));
    float fres=.04f+.96f*pow(1.f-ndotv,5.f), refl=clamp(.044f+.85f*fres,.044f,.92f);
    return mix(transmitted*beer+scatter*(1.f-beer)+nectar,reflected*float3(1.02f,1.04f,1.06f),refl)+rim;
}
// Translated from glassSceneSample / glassSceneRefraction in m2_mesh.hlsl.
// The four depth taps are the bilinear color footprint, clamped at the edge.
bool filmGlassSample(texture2d<float> color,texture2d<float> depth,float2 uv,float distance,float bias,thread float3& value) {
    value=float3(0);
    if (any(uv<0.f) || any(uv>=1.f)) return false;
    int2 size=int2(depth.get_width(),depth.get_height());
    int2 origin=int2(floor(uv*float2(size)-.5f));
    for (int y=0;y<2;++y) for (int x=0;x<2;++x) {
        uint2 p=uint2(clamp(origin+int2(x,y),int2(0),size-1));
        if (depth.read(p).r<distance-bias) return false;
    }
    constexpr sampler bilinear(coord::normalized,address::clamp_to_edge,filter::linear);
    value=color.sample(bilinear,uv,level(0)).rgb;
    return true;
}
float2 filmGlassShift(float2 baseUv,float3 world,float3 refrDir,float thickness,float ndotv,
                      float3 eye,float3 right,float3 up,float3 forward,float fov,float aspect,thread bool& valid) {
    float thick=clamp(thickness,.008f,.12f)/max(ndotv,.28f);
    float3 d=world+refrDir*thick-eye; float z=dot(d,forward);
    valid=z>.12f; if (!valid) return baseUv;
    float fy=1.f/tan(fov*.5f);
    float2 ndc=float2(dot(d,right)*fy/aspect,dot(d,up)*fy)/z;
    float2 delta=float2(.5f+.5f*ndc.x,.5f-.5f*ndc.y)-baseUv;
    float len=length(delta*float2(aspect,1.f)); if (len>.10f) delta*=.10f/len;
    return baseUv+delta;
}
bool filmGlassTransmit(texture2d<float> color,texture2d<float> depth,float2 baseUv,float2 refrUv,float distance,thread float3& result) {
    float bias=max(.015f,distance*.0025f); float3 baseColor,refrColor;
    bool baseValid=filmGlassSample(color,depth,baseUv,distance,bias,baseColor);
    bool refrValid=filmGlassSample(color,depth,refrUv,distance,bias,refrColor);
    result=baseColor;
    if (!refrValid) return baseValid;
    float2 edge=min(refrUv,1.f-refrUv);
    float fade=smoothstep(0.f,.035f,min(edge.x,edge.y));
    result=baseValid ? mix(baseColor,refrColor,fade) : refrColor;
    return true;
}
fragment FilmSceneOutput filmOrchidGlass(FilmVarying in [[stage_in]],bool front [[front_facing]],constant FilmUniforms& u [[buffer(1)]],
        texture2d<float> sceneColor [[texture(0)]],texture2d<float> sceneDistance [[texture(1)]],
        texture2d_array<float> environment [[texture(2)]],sampler equi [[sampler(0)]]) {
    float distance=length(in.world-u.eyeFov.xyz),behind=sceneDistance.read(uint2(in.position.xy)).r;
    if (behind<distance-max(.015f,distance*.0025f)) discard_fragment();
    float3 v=normalize(u.eyeFov.xyz-in.world),n=normalize(front ? in.normal : -in.normal);
    float ndotv=saturate(dot(n,v)); float3 rd=normalize(reflect(-v,n));
    float2 uv=float2(atan2(rd.x,rd.z)/(2.f*M_PI_F)+.5f,acos(clamp(rd.y,-1.f,1.f))/M_PI_F);
    float3 reflected=environment.sample(equi,uv,0,level(.16f)).rgb;
    float3 refrDir=normalize(mix(-v,refract(-v,n,1.f/1.5f),.65f));
    float2 baseUv=in.position.xy/float2(sceneColor.get_width(),sceneColor.get_height()); bool projected;
    float2 shifted=filmGlassShift(baseUv,in.world,refrDir,in.thickness,ndotv,u.eyeFov.xyz,u.rightAspect.xyz,u.up.xyz,u.forward.xyz,u.eyeFov.w,u.rightAspect.w,projected);
    float3 transmitted;
    if (!filmGlassTransmit(sceneColor,sceneDistance,baseUv,projected ? shifted : baseUv,distance,transmitted)) {
        // Original source evaluates its procedural sky here; until that path is
        // shared with this shader, use the original night IBL as a fallback.
        float2 skyUv=float2(atan2(refrDir.x,refrDir.z)/(2.f*M_PI_F)+.5f,acos(clamp(refrDir.y,-1.f,1.f))/M_PI_F);
        transmitted=environment.sample(equi,skyUv,0,level(.48f)).rgb;
    }
    float3 color=filmOrchidGlassColor(transmitted,reflected,ndotv,in.thickness,in.uv,in.material);
    return {float4(color,1),distance};
}
// Fixed fixture cases: individual depth-footprint samples and transmit fallback.
kernel void filmGlassSampleReference(texture2d<float> color [[texture(0)]],texture2d<float> depth [[texture(1)]],device float4* out [[buffer(0)]],uint id [[thread_position_in_grid]]) {
    float3 value; bool valid=false;
    if (id==0) valid=filmGlassSample(color,depth,float2(.125f,.125f),10.f,.025f,value);
    if (id==1) valid=filmGlassSample(color,depth,float2(.5f,.5f),10.f,.025f,value);
    if (id==2) valid=filmGlassSample(color,depth,float2(-.01f,.5f),10.f,.025f,value);
    if (id==3) valid=filmGlassTransmit(color,depth,float2(.375f,.125f),float2(.5f,.5f),10.f,value);
    if (id==4) valid=filmGlassTransmit(color,depth,float2(.5f,.5f),float2(.375f,.125f),10.f,value);
    if (id==5) valid=filmGlassTransmit(color,depth,float2(.5f,.5f),float2(1.01f,.5f),10.f,value);
    if (id==6) valid=filmGlassSample(color,depth,float2(.25f,.25f),10.f,.025f,value);
    if (id==7) valid=filmGlassTransmit(color,depth,float2(.125f,.125f),float2(.375f,.125f),10.f,value);
    out[id]=float4(value,valid ? 1.f : 0.f);
}
kernel void filmGlassShiftReference(device float4* out [[buffer(0)]],uint id [[thread_position_in_grid]]) {
    float2 uv=id==0 ? float2(.5f,.5f) : (id==1 ? float2(.85f,.5f) : float2(0));
    float3 world=id==1 ? float3(1.4f,0,2) : (id==3 ? float3(0,0,.1f) : float3(0,0,2));
    float3 ray=normalize(float3(.30f,0,-1)); bool valid;
    float2 shifted=filmGlassShift(uv,world,ray,.08f,.8f,float3(0),float3(1,0,0),float3(0,1,0),float3(0,0,1),M_PI_F/2.f,1.f,valid);
    out[id]=float4(shifted,0,valid ? 1.f : 0.f);
}
kernel void filmOrchidGlassReference(device float4* out [[buffer(0)]],uint id [[thread_position_in_grid]]) {
    if(id==0) out[0]=float4(filmOrchidGlassColor(float3(.8f,.6f,.4f),float3(.2f,.3f,.4f),.8f,.032f,float2(.45f,.7f),3),1);
    if(id==1) out[1]=float4(filmOrchidGlassColor(float3(.8f,.6f,.4f),float3(.2f,.3f,.4f),.8f,.032f,float2(.45f,.7f),4),1);
}

// Source material 40: low-iron float glass. The snapshot is the opaque HDR
// and distance after the sky; the partial reflection is the authored IBL
// lookup. The complete Windows cloud-key/reflection and normal-map paths remain.
float3 filmWindowColor(float3 transmitted,float3 reflected,float ndotv,float thickness,float3 sunRadiance,float specKey) {
    float fres=.04f+.96f*pow(1.0f-ndotv,5.0f);
    float paneThickness=clamp(thickness,.008f,.04f)/max(ndotv,.28f);
    float3 beer=exp(-float3(.28f,.10f,.14f)*paneThickness*1.8f);
    float reflection=clamp(.018f+.54f*fres,.018f,.60f);
    return mix(transmitted*beer,reflected*.88f,reflection)+specKey*sunRadiance*.95f;
}
fragment FilmSceneOutput filmDawnWindow(FilmVarying in [[stage_in]],bool front [[front_facing]],constant FilmUniforms& u [[buffer(1)]],
        texture2d<float,access::read> sceneColor [[texture(0)]], texture2d<float,access::read> sceneDistance [[texture(1)]],
        texture2d_array<float> environment [[texture(2)]], sampler equi [[sampler(0)]]) {
    float distance=length(in.world-u.eyeFov.xyz);
    float behind=sceneDistance.read(uint2(in.position.xy)).r;
    if (behind < distance-max(.015f,distance*.0025f)) discard_fragment();
    float3 v=normalize(u.eyeFov.xyz-in.world);
    float3 n=normalize(front ? in.normal : -in.normal);
    float nv=saturate(dot(n,v));
    float3 reflectedDir=normalize(reflect(-v,n));
    float2 uv=float2(atan2(reflectedDir.x,reflectedDir.z)/(2.0f*M_PI_F)+.5f,acos(clamp(reflectedDir.y,-1.0f,1.0f))/M_PI_F);
    float hemi=smoothstep(-.08f,.56f,reflectedDir.x)*smoothstep(-.22f,.24f,reflectedDir.y);
    float3 reflected=environment.sample(equi,uv,2,level(.16f)).rgb*mix(.11f,1.15f,hemi);
    float3 sun=normalize(float3(.80f,.34f,-.49f));
    float ramp=smoothstep(336.0f,346.0f,u.up.w);
    float3 sunRadiance=mix(float3(.55f,.62f,.82f),float3(4.68f,3.36f,2.04f),ramp);
    float specKey=pow(saturate(dot(n,normalize(v+sun))),220.0f);
    float3 color=filmWindowColor(sceneColor.read(uint2(in.position.xy)).rgb,reflected,nv,in.thickness,sunRadiance,specKey);
    return {float4(color,1),distance};
}
kernel void filmWindowReference(device float4* out [[buffer(0)]], uint id [[thread_position_in_grid]]) {
    if(id==0) out[0]=float4(filmWindowColor(float3(.8f,.6f,.4f),float3(.2f,.3f,.4f),.8f,.012f,float3(1),0),1);
}

// Fixed synthetic input for comparison to an independent CPU reference.
kernel void filmMaterialReference(device float4* out [[buffer(0)]], uint id [[thread_position_in_grid]]) {
    if (id==0) out[0]=float4(filmNormal(float3(0,0,1),float4(1,0,0,1),float2(.75,.25),10,0,true),1);
    if (id==1) out[1]=float4(filmGgx(float3(0,0,1),float3(0,0,1),normalize(float3(.3,.4,1)),float3(.6,.3,.1),.45,.25),1);
}
struct FilmSamplePoint { uint x,y,slice,mip; };
kernel void filmSampleNormal(texture2d_array<float,access::read> source [[texture(0)]],
                             device const FilmSamplePoint* points [[buffer(0)]],
                             device float4* out [[buffer(1)]], uint id [[thread_position_in_grid]]) {
    FilmSamplePoint p=points[id];
    out[id]=source.read(uint2(p.x,p.y),p.slice,p.mip);
}
