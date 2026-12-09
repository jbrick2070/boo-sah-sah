#include <metal_stdlib>
using namespace metal;
struct SkyFinishInput { float4 base,orm; uint part,material,padding0,padding1; };
struct SkyFinishOutput { float4 base,orm; uint normalReset,padding0,padding1,padding2; };
SkyFinishOutput sourceSkyFinish(SkyFinishInput s) {
    float3 base=s.base.rgb; float4 orm=s.orm; bool reset=true;
    uint part=s.part,material=s.material;
    if(part>=184u && part<=186u && (material==25u || material==27u || material==18u)) {
        base=material==27u ? float3(.82f,.80f,.74f) : material==25u ? float3(.017f,.050f,.105f) : float3(.06f,.11f,.14f);
        orm=float4(1.f,material==18u?.09f:.29f,material==18u?0.f:.06f,0.f);
    } else if(part>=86u && part<=88u) {
        bool transport=part==86u; base=transport?float3(.60f,.72f,.72f):float3(.66f,.29f,.075f);
        if(material==11u) base*=.63f; if(material==12u) base=float3(.038f,.12f,.17f);
        if(part==88u) base=float3(.54f,.40f,.21f);
        orm=float4(1.f,material==12u?.19f:.37f,transport?.28f:.45f,0.f);
    } else if(part==191u && material==33u) {base=float3(.62f,.07f,.035f); orm=float4(1.f,.45f,0.f,0.f);
    } else if(part==172u) {
        if(material==33u) base=float3(.31f,.16f,.28f); else if(material==24u) base=float3(.05f,.30f,.28f);
        else if(material==26u) base=float3(.54f,.27f,.10f); else if(material==11u) base=float3(.016f,.025f,.047f); else base=float3(.85f,.73f,.47f);
        orm=float4(1.f,material==26u?.47f:.72f,material==26u?.56f:0.f,0.f);
    } else if(part>=192u && part<=196u) {
        if(material==33u) base=float3(.60f,.59f,.54f); else if(material==37u) base=float3(.035f,.038f,.045f); else base=float3(.20f,.22f,.26f);
        orm=float4(1.f,.82f,0.f,0.f);
    } else if(part>=160u && part<=169u) {
        if(part<165u) base=material==37u?float3(.048f,.040f,.037f):part==160u?float3(.145f,.095f,.058f):float3(.105f,.075f,.053f);
        else base=material==37u?float3(.028f,.032f,.026f):material==26u?float3(.63f,.31f,.045f):float3(.78f,.77f,.72f);
        orm=float4(1.f,.83f,0.f,0.f);
    } else reset=false;
    return {float4(base,s.base.a),orm,uint(reset),0,0,0};
}
kernel void filmSourceSkyFinish(device const SkyFinishInput* inputs [[buffer(0)]],device SkyFinishOutput* outputs [[buffer(1)]],uint id [[thread_position_in_grid]]) { outputs[id]=sourceSkyFinish(inputs[id]); }
