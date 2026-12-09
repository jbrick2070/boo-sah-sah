#include <metal_stdlib>
using namespace metal;
kernel void copyPracticalBuffers(const device uint* lights [[buffer(0)]],const device uint* cells [[buffer(1)]],device uint* output [[buffer(2)]],constant uint2& sizes [[buffer(3)]],uint tid [[thread_position_in_grid]]) {
    if(tid<sizes.x) output[tid]=lights[tid];
    if(tid<sizes.y) output[sizes.x+tid]=cells[tid];
}
