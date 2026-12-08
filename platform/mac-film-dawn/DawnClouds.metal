// Sky cloud layers translated from cloud_common.hlsli and cityCloudsLit in
// m2_mesh.hlsl. This is the full-detail sky path; it does not yet apply cloud
// shadows to scene lighting. The source neural tint uses a neutral field here.
float2 dawnCloudTurn(float2 p) { return float2(.8f*p.x-.6f*p.y,.6f*p.x+.8f*p.y); }
float3 dawnCloudNoise(float2 p) {
    int2 cell=int2(floor(p)); float2 f=fract(p), w=f*f*(3.0f-2.0f*f);
    uint seed=as_type<uint>(cell.x)*0x8da6b343u+as_type<uint>(cell.y)*0xd8163841u;
    uint4 h=uint4(seed)+uint4(0u,0x8da6b343u,0xd8163841u,0x65bceb84u);
    h^=h>>16u; h*=0x7feb352du; h^=h>>15u;
    float4 n=float4(h>>8u)*(1.0f/16777216.0f);
    float2 rows=mix(n.xz,n.yw,w.x);
    float2 slope=6.0f*f*(1.0f-f)*float2(mix(n.y-n.x,n.w-n.z,w.y),rows.y-rows.x);
    return float3(mix(rows.x,rows.y,w.y),slope);
}
float2 dawnCloudLayer(float3 origin,float3 direction,float altitude) {
    float height=max(altitude-origin.y,1.0f);
    float travel=2.0f*height/(sqrt(direction.y*direction.y+height/4800.0f)+direction.y);
    return origin.xz+travel*direction.xz;
}
float3 dawnCloudSky(float3 sky,float3 origin,float3 d,float3 sun,float time,float panoramaWeight) {
    float day=smoothstep(336.0f,346.0f,time);
    float visible=smoothstep(.008f,.095f,d.y)*(1.0f-panoramaWeight);
    if(visible<.002f) return sky;
    float2 wind=time*float2(.70f,.24f);
    float2 p=(dawnCloudLayer(origin,d,145.0f)-wind)*.013f;
    float3 broad=dawnCloudNoise(p);
    float3 lobe=dawnCloudNoise(dawnCloudTurn(p)*2.14f+float2(13.4f,8.2f));
    float2 curl=float2(lobe.y+broad.x,broad.z-lobe.x);
    float3 tuft=dawnCloudNoise(p*9.5f+1.12f*curl+float2(25.2f,2.4f));
    float2 windBasis=float2(.946f,.324f), crossWind=float2(-windBasis.y,windBasis.x);
    float2 wispyP=float2(dot(p,windBasis)*14.0f,dot(p,crossWind)*37.0f);
    float3 filament=dawnCloudNoise(wispyP+2.8f*curl+float2(tuft.x,2.7f*tuft.x));
    float coarse=dot(float3(broad.x,lobe.x,tuft.x),float3(.54f,.31f,.15f));
    float fringe=1.0f-smoothstep(.035f,.17f,abs(coarse-.52f));
    float density=coarse+fringe*.125f*(filament.x-.5f);
    float cover=smoothstep(.465f,.64f,density);
    float2 high=dawnCloudTurn((dawnCloudLayer(origin,d,335.0f)-1.38f*wind)*.004f);
    float envelope=dawnCloudNoise(high*1.25f).x;
    float streak=dawnCloudNoise(float2(high.x*1.9f,high.y*11.0f)+float2(1.4f,4.7f)*envelope).x;
    float wisp=smoothstep(.51f,.82f,.69f*streak+.31f*envelope);
    float3 wispLight=mix(float3(.030f,.043f,.065f),float3(.31f,.31f,.33f),day);
    float3 base=mix(float3(.024f,.034f,.051f),float3(.32f,.38f,.48f),day);
    float3 edge=mix(float3(.119f,.132f,.153f),float3(1.01f,.86f,.69f),day);
    sky+=wispLight*(visible*wisp*.55f);
    float2 light=normalize(sun.xz+float2(.0001f,0));
    float slope=.54f*dot(broad.yz,light)+.66f*dot(lobe.yz,dawnCloudTurn(light));
    float smallSlope=dot(tuft.yz,light)+fringe*.42f*filament.z*dot(crossWind,light);
    float rim=saturate(.45f-slope*.78f-smallSlope*.27f-(density-.55f)*1.1f);
    // Neutral 0.5 in place of the as-yet-unverified tensorField cloud tint.
    float3 cloud=mix(base,edge,rim);
    float uplight=(.20f+.80f*saturate(dot(d.xz,float2(.52f,.85f))))*(1.0f-day);
    cloud+=float3(.052f,.019f,.005f)*uplight*(1.0f-.74f*d.y)*(.35f+.65f*cover);
    return mix(sky,cloud,visible*cover*.84f);
}
