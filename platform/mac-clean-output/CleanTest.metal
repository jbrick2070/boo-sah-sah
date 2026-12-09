#include <metal_stdlib>
using namespace metal;
// Deliberate presentation-only marker added after the clean surface snapshot.
kernel void cleanTestOverlay(texture2d<float,access::write> output [[texture(0)]],uint2 p [[thread_position_in_grid]]) {
    if(p.x<80 && p.y<40) output.write(float4(1,0,1,1),p);
}
