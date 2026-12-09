// Source full-detail cloud domain; Shenzhen nighttime lighting is supplied below.
float2 shenzhenCloudTurn(float2 p) { return float2(.8f*p.x-.6f*p.y,.6f*p.x+.8f*p.y); }
float3 shenzhenCloudNoise(float2 p) {
    int2 cell=int2(floor(p)); float2 f=fract(p), w=f*f*(3.0f-2.0f*f);
    uint seed=as_type<uint>(cell.x)*0x8da6b343u+as_type<uint>(cell.y)*0xd8163841u;
    uint4 h=uint4(seed)+uint4(0u,0x8da6b343u,0xd8163841u,0x65bceb84u);
    h^=h>>16u; h*=0x7feb352du; h^=h>>15u;
    float4 n=float4(h>>8u)*(1.0f/16777216.0f);
    float2 rows=mix(n.xz,n.yw,w.x);
    float2 slope=6.0f*f*(1.0f-f)*float2(mix(n.y-n.x,n.w-n.z,w.y),rows.y-rows.x);
    return float3(mix(rows.x,rows.y,w.y),slope);
}
float2 shenzhenCloudLayer(float3 origin,float3 direction,float altitude) {
    float height=max(altitude-origin.y,1.0f);
    float travel=2.0f*height/(sqrt(direction.y*direction.y+height/4800.0f)+direction.y);
    return origin.xz+travel*direction.xz;
}
float3 shenzhenCloudSky(float3 sky,float3 origin,float3 d,float3 sun,float time,float panoramaWeight, float knotMix) {
    float day=0.0f;
    float visible=smoothstep(.008f,.095f,d.y)*(1.0f-panoramaWeight);
    if(visible<.002f) return sky;
    float2 wind=time*float2(.70f,.24f);
    float2 p=(shenzhenCloudLayer(origin,d,145.0f)-wind)*.013f;
    float3 broad=shenzhenCloudNoise(p);
    float3 lobe=shenzhenCloudNoise(shenzhenCloudTurn(p)*2.14f+float2(13.4f,8.2f));
    float2 curl=float2(lobe.y+broad.x,broad.z-lobe.x);
    float3 tuft=shenzhenCloudNoise(p*9.5f+1.12f*curl+float2(25.2f,2.4f));
    float2 windBasis=float2(.946f,.324f), crossWind=float2(-windBasis.y,windBasis.x);
    float2 wispyP=float2(dot(p,windBasis)*14.0f,dot(p,crossWind)*37.0f);
    float3 filament=shenzhenCloudNoise(wispyP+2.8f*curl+float2(tuft.x,2.7f*tuft.x));
    float coarse=dot(float3(broad.x,lobe.x,tuft.x),float3(.54f,.31f,.15f));
    float fringe=1.0f-smoothstep(.035f,.17f,abs(coarse-.52f));
    float density=coarse+fringe*.125f*(filament.x-.5f);
    float cover=smoothstep(.465f,.64f,density);
    float2 high=shenzhenCloudTurn((shenzhenCloudLayer(origin,d,335.0f)-1.38f*wind)*.004f);
    float envelope=shenzhenCloudNoise(high*1.25f).x;
    float streak=shenzhenCloudNoise(float2(high.x*1.9f,high.y*11.0f)+float2(1.4f,4.7f)*envelope).x;
    float wisp=smoothstep(.51f,.82f,.69f*streak+.31f*envelope);
    // Source ambient and cloud-height sunlight at the -6.5 degree knot.
    float3 ambient=mix(float3(.0582f,.08392f,.1746f),float3(.08222f,.1077f,.2147f),knotMix);
    float3 wispLight=.45f*ambient;
    float3 base=.85f*ambient;
    float3 edge=base;
    sky+=wispLight*(visible*wisp*.55f);
    float2 light=normalize(sun.xz+float2(.0001f,0));
    float slope=.54f*dot(broad.yz,light)+.66f*dot(lobe.yz,shenzhenCloudTurn(light));
    float smallSlope=dot(tuft.yz,light)+fringe*.42f*filament.z*dot(crossWind,light);
    float rim=saturate(.45f-slope*.78f-smallSlope*.27f-(density-.55f)*1.1f);
    // Neutral 0.5 in place of the as-yet-unverified tensorField cloud tint.
    float3 cloud=mix(base,edge,rim);
    float uplight=(.20f+.80f*saturate(dot(d.xz,float2(-.62f,.78f))))*(1.0f-day);
    cloud+=float3(.052f,.019f,.005f)*uplight*(1.0f-.74f*d.y)*(.35f+.65f*cover);
    return mix(sky,cloud,visible*cover*.84f);
}
