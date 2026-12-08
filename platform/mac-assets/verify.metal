#include <metal_stdlib>
using namespace metal;

struct SamplePoint { uint x, y, slice, mip; };

kernel void readTexture(texture2d_array<float, access::read> source [[texture(0)]],
                        device const SamplePoint* points [[buffer(0)]],
                        device float4* results [[buffer(1)]],
                        uint id [[thread_position_in_grid]]) {
    SamplePoint p = points[id];
    results[id] = source.read(uint2(p.x, p.y), p.slice, p.mip);
}
