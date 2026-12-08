#include <metal_stdlib>
using namespace metal;

kernel void writeFrame(texture2d<float, access::write> image [[texture(0)]],
                       constant uint& frame [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {
    if (p.x >= image.get_width() || p.y >= image.get_height()) return;
    uint4 rgba = uint4((p.x + frame * 37) & 255, (p.y + frame * 53) & 255,
                       ((p.x ^ p.y) + frame * 71) & 255, 255);
    image.write(float4(rgba) / 255.0f, p);
}

kernel void readFrame(texture2d<float, access::read> image [[texture(0)]],
                      device uchar4* output [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {
    if (p.x >= image.get_width() || p.y >= image.get_height()) return;
    output[p.y * image.get_width() + p.x] = uchar4(round(image.read(p) * 255.0f));
}
