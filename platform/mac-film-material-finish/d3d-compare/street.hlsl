// Extracted unchanged from the checked-in source shader for comparison.
float hash21(float2 p) {
    float3 p3 = frac(float3(p.xyx) * float3(0.1031, 0.1030, 0.0973));
    p3 += dot(p3, p3.yzx + 33.33);
    return frac((p3.x + p3.y) * p3.z);
}

bool streetFurniture(uint partId, uint m, float localY, uint seed, inout float3 base, inout float4 orm) {
    if (partId < 63u || partId > 65u) return true;
    float h = hash21(float2(float(seed & 4095u) * 0.137, 7.31));
    if (partId == 65u && m == 38u) {
        // A grove's trunks (part 65 keeps them in their own material).
        base = float3(0.15, 0.115, 0.085) * (0.80 + 0.40 * h);
        orm = float4(1.0, 0.86, 0.0, 0.0);
        return true;
    }
    if (m == 10u) {
        if (partId == 63u && localY < 0.30) {
            base = float3(0.15, 0.115, 0.085) * (0.80 + 0.40 * h);
            orm = float4(1.0, 0.86, 0.0, 0.0);
        } else {
            // Subtropical evergreens: camphor, banyan and Taiwan ash in deep greens, a few yellow-green.
            base *= lerp(float3(0.66, 0.84, 0.60), float3(1.12, 1.04, 0.70), h * h);
            if (partId == 63u) base *= 0.70 + 0.40 * saturate((localY - 0.30) / 0.70);
        }
        return true;
    }
    if (partId == 63u && m == 16u && localY < 0.90) {
        base = float3(0.085, 0.09, 0.10);
        orm = float4(1.0, 0.40, 0.80, 0.0);
        return false;
    }
    return true;
}

struct Out { float4 base, orm; float hash; uint glow; uint2 pad; };
RWStructuredBuffer<Out> results : register(u0);
[numthreads(64,1,1)] void main(uint3 tid : SV_DispatchThreadID) {
 uint i=tid.x; if(i>=20480u) return; uint mode=i/4096u,seed=i%4096u;
 uint parts[5]={63u,63u,63u,65u,62u}; uint mats[5]={10u,10u,16u,38u,1u};
 float heights[5]={.2f,.7f,.5f,.7f,.5f};
 float3 base=float3(.25f,.55f,.73f); float4 orm=float4(.8f,.4f,.2f,.1f);
 bool glow=streetFurniture(parts[mode],mats[mode],heights[mode],seed,base,orm);
 float h=hash21(float2(float(seed & 4095u)*.137,7.31));
 Out r; r.base=float4(base,.4f); r.orm=orm; r.hash=h; r.glow=glow?1u:0u; r.pad=uint2(0,0); results[i]=r; }
