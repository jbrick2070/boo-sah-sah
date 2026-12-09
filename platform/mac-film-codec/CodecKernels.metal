#include <metal_stdlib>
using namespace metal;
// BT.709 video-range NV12. One thread owns a 2x2 luma block and one CbCr texel.
kernel void pack709(texture2d<float,access::sample> src [[texture(0)]],
                    texture2d<float,access::write> ytex [[texture(1)]],
                    texture2d<float,access::write> uvtex [[texture(2)]],
                    uint2 p [[thread_position_in_grid]]) {
    if(p.x>=uvtex.get_width() || p.y>=uvtex.get_height()) return;
    constexpr sampler samp(coord::normalized, address::clamp_to_edge, filter::linear);
    float3 avg=0;
    for(uint j=0;j<2;j++) for(uint i=0;i<2;i++) {
        uint2 q=2*p+uint2(i,j);
        float3 rgb=clamp(src.sample(samp,(float2(q)+0.5)/float2(ytex.get_width(),ytex.get_height())).rgb,0.0,1.0);
        avg+=rgb*0.25;
        float y=dot(rgb,float3(0.2126,0.7152,0.0722));
        ytex.write(float4((16.0+219.0*y)/255.0,0,0,1),q);
    }
    float y=dot(avg,float3(0.2126,0.7152,0.0722));
    float cb=(avg.b-y)/1.8556, cr=(avg.r-y)/1.5748;
    uvtex.write(float4((128.0+224.0*cb)/255.0,(128.0+224.0*cr)/255.0,0,1),p);
}
kernel void unpack709(texture2d<float,access::read> ytex [[texture(0)]],
                      texture2d<float,access::read> uvtex [[texture(1)]],
                      texture2d<float,access::write> dst [[texture(2)]],
                      uint2 p [[thread_position_in_grid]]) {
    if(p.x>=dst.get_width() || p.y>=dst.get_height()) return;
    float y=(ytex.read(p).r*255.0-16.0)/219.0;
    float2 uv=(uvtex.read(p/2).rg*255.0-128.0)/224.0;
    float r=y+1.5748*uv.y, b=y+1.8556*uv.x;
    float g=(y-0.2126*r-0.0722*b)/0.7152;
    dst.write(float4(clamp(float3(r,g,b),0.0,1.0),1.0),p);
}
// Windows' non-external Signal Hijack shader substitute, independent of VT.
kernel void codecSubstitute(texture2d<float,access::sample> src [[texture(0)]],
                            texture2d<float,access::write> dst [[texture(1)]],
                            uint2 p [[thread_position_in_grid]]) {
    if(p.x>=dst.get_width() || p.y>=dst.get_height()) return;
    constexpr sampler s(coord::normalized,address::clamp_to_edge,filter::linear);
    float2 uv=(float2(p)+0.5)/float2(dst.get_width(),dst.get_height());
    float2 block=(floor(uv*float2(160,90))+0.5)/float2(160,90);
    float2 chroma=(floor(uv*float2(320,180))+0.5)/float2(320,180);
    float3 fine=src.sample(s,uv).rgb, blk=src.sample(s,block).rgb, chr=src.sample(s,chroma).rgb;
    float3 weights=float3(0.2126,0.7152,0.0722);
    float y=floor(mix(dot(fine,weights),dot(blk,weights),0.58)*28.0+0.5)/28.0;
    dst.write(float4(clamp(chr*(y/max(dot(chr,weights),0.001)),0.0,1.0),1),p);
}
kernel void fixture(texture2d<float,access::write> dst [[texture(0)]],constant uint& frame [[buffer(0)]],uint2 p [[thread_position_in_grid]]) {
    if(p.x>=dst.get_width() || p.y>=dst.get_height()) return;
    float2 uv=(float2(p)+0.5)/float2(dst.get_width(),dst.get_height());
    float checker=((p.x/96+p.y/72+frame/4)%2)*0.12;
    float pulse=0.10*sin(float(p.x+frame*5)*0.035);
    float3 rgb=clamp(float3(uv.x*.7+checker,uv.y*.65+pulse,(1.0-uv.x)*.55+checker),0.0,1.0);
    dst.write(float4(rgb,1),p);
}
kernel void resample(texture2d<float,access::sample> src [[texture(0)]],texture2d<float,access::write> dst [[texture(1)]],uint2 p [[thread_position_in_grid]]) {
    if(p.x>=dst.get_width() || p.y>=dst.get_height()) return;
    constexpr sampler s(coord::normalized,address::clamp_to_edge,filter::linear);
    dst.write(src.sample(s,(float2(p)+0.5)/float2(dst.get_width(),dst.get_height())),p);
}
struct CodecPresentVertex { float4 position [[position]]; float2 uv; };
vertex CodecPresentVertex codecPresentVertex(uint id [[vertex_id]]) {
    float2 uv=float2(float((id<<1u)&2u),float(id&2u));
    return {float4(uv*float2(2,-2)+float2(-1,1),0,1),uv};
}
struct CodecPresentConstants { uint mode; uint hardware; };
fragment float4 codecPresentFragment(CodecPresentVertex in [[stage_in]],
                                     texture2d<float> clean [[texture(0)]],
                                     texture2d<float> effect [[texture(1)]],
                                     constant CodecPresentConstants& params [[buffer(0)]]) {
    constexpr sampler s(coord::normalized,address::clamp_to_edge,filter::linear);
    if(params.mode==1) return float4(effect.sample(s,in.uv).rgb,1);
    float2 size=float2(clean.get_width(),clean.get_height());
    float2 px=in.uv*size, monitor=size*0.19;
    float2 origin=float2(size.x-monitor.x-size.y*0.026,size.y*0.026);
    float2 local=px-origin;
    if(size.x>=640 && all(local>=0) && all(local<monitor)) {
        float border=min(min(local.x,local.y),min(monitor.x-local.x,monitor.y-local.y));
        if(border<max(1.0,size.y/750.0)) return params.hardware?float4(.12,.67,.56,1):float4(.19,.51,.66,1);
        return float4(effect.sample(s,local/monitor).rgb,1);
    }
    return float4(clean.sample(s,in.uv).rgb,1);
}
// Synthetic, configurable GPU work for a paced loaded-mailbox experiment.
kernel void codecLoadedFixture(texture2d<float,access::write> dst [[texture(0)]],constant uint2& params [[buffer(0)]],uint2 p [[thread_position_in_grid]]) {
    if(p.x>=dst.get_width() || p.y>=dst.get_height()) return;
    float2 uv=(float2(p)+0.5)/float2(dst.get_width(),dst.get_height());
    float v=uv.x*3.0+uv.y*2.0+float(params.x)*0.01;
    for(uint i=0;i<params.y;++i) v=sin(v*1.11+0.12)+cos(v*0.73-0.31);
    float detail=0.03*v;
    float checker=float((p.x/160+p.y/120+params.x/4)%2)*0.12;
    dst.write(float4(clamp(float3(uv.x*.7+checker+detail,uv.y*.65+detail,(1-uv.x)*.55+checker-detail),0.0,1.0),1),p);
}
