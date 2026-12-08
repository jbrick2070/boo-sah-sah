#include <metal_stdlib>
using namespace metal;
// These are ordered excerpts from PSMain. Inputs must already include texture,
// furniture and sky-subject changes; other later material effects are omitted.
struct FinishInput { float4 base,normal,view,tangent,uvWidth,world; float rough,metallic; uint material,part,detail,inBath,wetnessV2,protectedSurface,dusk,padding; };
struct FinishOutput { float4 base,stageTrim,properties; };
float finishSmooth(float a,float b,float x) { float t=saturate((x-a)/(b-a)); return t*t*(3.f-2.f*t); }
float finishPuddle(float2 xz) {
    float a=.5f+.5f*sin(xz.x*.43f+sin(xz.y*.31f)*1.4f);
    float b=.5f+.5f*cos(xz.y*.67f-sin(xz.x*.52f)*1.2f);
    return finishSmooth(.36f,.78f,a*.58f+b*.42f);
}
FinishOutput sourceFinish(FinishInput s) {
    float3 base=s.base.rgb,trim=float3(0); float rough=s.rough,metal=s.metallic;
    float2 uv=s.uvWidth.xy,w=s.uvWidth.zw; float twoPi=6.28318530f;
    if(s.material==12u && s.part>=200u && s.part<=207u) {
        float across=abs(2.f*uv.y-1.f),end=min(uv.x,1.f-uv.x);
        float fan=abs(fract(5.f*end-.36f*across+.50f)-.50f);
        float aa=clamp(max(w.x,w.y)*5.4f,.002f,.22f);
        float etched=(1.f-finishSmooth(.011f,.018f+aa,fan))*(1.f-finishSmooth(.13f,.29f,end))*(1.f-finishSmooth(.045f,.11f,max(w.x,w.y)));
        float brass=max(etched,finishSmooth(.78f,.86f,across)*.78f);
        base=mix(base,float3(.51f,.25f,.082f),brass); rough=mix(.048f,.32f,brass); metal=mix(metal,.86f,brass); trim=brass*float3(.13f,.061f,.015f);
    } else if(s.material==20u && s.part>=210u && s.part<=215u) {
        float height=saturate(uv.x),rib=.5f+.5f*cos(twoPi*(uv.y*6.f+.33f*height));
        float root=(1.f-finishSmooth(.05f,.66f,height))*(.55f+.38f*rib);
        base*=mix(float3(1.f),float3(.32f,.62f,.55f),root); rough=mix(rough,.28f,root);
        float grazing=pow(1.f-saturate(dot(s.normal.xyz,s.view.xyz)),2.f),band=.5f;
        if(s.detail>0u) {
            float phase=uv.x*24.f+.35f*sin(uv.y*twoPi*3.f);
            float phaseWidth=24.f*w.x+(.35f*twoPi*3.f)*w.y;
            band+=.5f*cos(twoPi*phase)*(1.f-finishSmooth(.12f,.5f,phaseWidth));
        }
        float chatoyance=(band-.5f)*dot(s.view.xyz,s.tangent.xyz);
        trim=float3(.12f,.30f,.40f)*grazing*(.32f+.32f*chatoyance)+float3(.38f,.19f,.055f)*(.04f+.14f*grazing)*finishSmooth(.50f,.95f,uv.x);
    }
    float roughDry=rough;
    if(s.inBath && s.material==23u) {base*=.88f; rough=clamp(rough*.86f,.075f,.27f);}
    if(s.inBath && (s.material==29u || s.material==36u)) {base=pow(max(base,float3(1e-4f)),float3(1.28f))*float3(.82f,.88f,.62f); rough=clamp(rough*.84f,.22f,.56f);}
    float puddle=s.material==1u ? finishPuddle(s.world.xz) : 0.f;
    bool wet=s.wetnessV2 && !s.protectedSurface && !s.dusk;
    if(s.material==1u) {
        if(wet) {
            float porosity=saturate((roughDry-.5f)/.4f),band=saturate(puddle*1.15f);
            float damp=finishSmooth(.08f,.50f,band),p=finishSmooth(.48f,.82f,band);
            base*=mix(1.f,mix(.86f,.48f,porosity),max(damp*.72f,p)); rough=mix(rough,.28f,damp); rough=mix(rough,.04f,p);
        } else {rough=mix(rough,.065f,puddle); base*=mix(1.f,.58f,puddle);}
    }
    return {float4(base,s.base.a),float4(trim,0),float4(rough,metal,puddle,0)};
}
kernel void filmSourceFinish(device const FinishInput* input [[buffer(0)]],device FinishOutput* output [[buffer(1)]],uint id [[thread_position_in_grid]]) {output[id]=sourceFinish(input[id]);}
