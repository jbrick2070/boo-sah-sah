#include <metal_stdlib>
using namespace metal;

// One thread owns a 2x2 block. Sample the graded SDR canvas (including spatial
// upscale, when active) directly into the encoder's video-range NV12 surface.
kernel void filmCodec709(texture2d<float, access::sample> clean [[texture(0)]],
                         texture2d<float, access::write> yPlane [[texture(1)]],
                         texture2d<float, access::write> uvPlane [[texture(2)]],
                         uint2 cell [[thread_position_in_grid]]) {
    if (cell.x >= uvPlane.get_width() || cell.y >= uvPlane.get_height()) return;
    constexpr sampler linear(coord::normalized, address::clamp_to_edge, filter::linear);
    const float2 size(yPlane.get_width(), yPlane.get_height());
    const float3 weights(0.2126f, 0.7152f, 0.0722f);
    float2 chroma = 0;
    for (uint i = 0; i < 4; ++i) {
        uint2 pixel = cell * 2 + uint2(i & 1, i >> 1);
        float3 rgb = clean.sample(linear, (float2(pixel) + 0.5f) / size, level(0)).rgb;
        float y = dot(rgb, weights);
        yPlane.write(float4((16.0f + 219.0f * y) / 255.0f), pixel);
        chroma += (rgb.br - y) / (2.0f * (1.0f - weights.br));
    }
    uvPlane.write(float4((128.0f + 56.0f * chroma) / 255.0f, 0, 1), cell);
}
