#include <metal_stdlib>
#include <metal_tensor>
#include <MetalPerformancePrimitives/MetalPerformancePrimitives.h>

using namespace metal;
using namespace mpp::tensor_ops;

constant int kRows = 32;
constant int kState = 16;
constant int kExpansion = 32;
constant int kLayers = 64;

kernel void taipeiSirenCaustics(constant float4& parameters [[buffer(0)]],
                               device half* weights [[buffer(1)]],
                               texture2d<half, access::write> field [[texture(0)]],
                               uint2 tile [[threadgroup_position_in_grid]],
                               uint lane [[thread_index_in_threadgroup]])
{
    const uint2 pixel(tile.x * kRows + lane, tile.y);
    const float u = fma(float(pixel.x), 2.0f / 320.0f, -1.0f);
    const float v = fma(float(pixel.y), 2.0f / 180.0f, -1.0f);
    const float4 frequencies = float4(1, 2, 3, 4) * 2.7182817f;
    const float4 phaseX = fma(u, frequencies, fma(parameters.x, 0.65f, parameters.z));
    const float4 phaseY = fma(v, frequencies, parameters.y);
    const float4 axesX = sin(phaseX);
    const float4 axesY = cos(phaseY);
    const float4 sumPhase = sin(phaseX + phaseY);
    const float4 diffPhase = cos(phaseX - phaseY);

    threadgroup half state[kRows * kState];
    threadgroup float residual[kRows * kState];
    threadgroup half activated[kRows * kExpansion];
    const uint base = lane * kState;
    for (uint i = 0; i < 4; ++i) {
        residual[base + i * 2] = axesX[i];
        residual[base + i * 2 + 1] = axesY[i];
        residual[base + 8 + i * 2] = sumPhase[i];
        residual[base + 9 + i * 2] = diffPhase[i];
    }
    for (uint i = 0; i < kState; ++i) {
        state[base + i] = half(residual[base + i]);
    }
    simdgroup_barrier(mem_flags::mem_threadgroup);

    auto stateTensor = tensor(state, extents<int, kState, kRows>{}, array<int, 2>{1, kState});
    auto residualTensor = tensor(residual, extents<int, kState, kRows>{}, array<int, 2>{1, kState});
    auto activatedTensor = tensor(activated, extents<int, kExpansion, kRows>{}, array<int, 2>{1, kExpansion});
    auto expansionWeights = tensor(weights, extents<int, kExpansion, kState>{}, array<int, 2>{1, kExpansion});
    auto projectionWeights = tensor(weights + kState * kExpansion, extents<int, kState, kExpansion>{},
                                    array<int, 2>{1, kState});

    constexpr auto expand = matmul2d_descriptor(kRows, kExpansion, kState);
    constexpr auto project = matmul2d_descriptor(kRows, kState, kExpansion, false, false, false,
                                                matmul2d_descriptor::mode::multiply_accumulate);
    matmul2d<expand, execution_simdgroup> expandOp;
    matmul2d<project, execution_simdgroup> projectOp;
    auto projected = projectOp.get_destination_cooperative_tensor<decltype(activatedTensor),
        decltype(projectionWeights), float>();
    auto nextState = projectOp.get_destination_cooperative_tensor<decltype(activatedTensor),
        decltype(projectionWeights), half>();
    projected.load(residualTensor);

    for (int layer = 0; layer < kLayers; ++layer) {
        device half* layerWeights = weights + layer * 1024;
        expansionWeights = tensor(layerWeights, extents<int, kExpansion, kState>{},
                                  array<int, 2>{1, kExpansion});
        projectionWeights = tensor(layerWeights + kState * kExpansion, extents<int, kState, kExpansion>{},
                                   array<int, 2>{1, kState});
        auto expanded = expandOp.get_destination_cooperative_tensor<decltype(stateTensor),
            decltype(expansionWeights), float>();
        auto activation = expandOp.get_destination_cooperative_tensor<decltype(stateTensor),
            decltype(expansionWeights), half>();
        expandOp.run(stateTensor, expansionWeights, expanded);
        for (int i = 0; i < activation.get_capacity(); ++i) {
            activation[i] = half(sin(expanded[i]));
        }
        activation.store(activatedTensor);
        simdgroup_barrier(mem_flags::mem_threadgroup);

        projectOp.run(activatedTensor, projectionWeights, projected);
        for (int i = 0; i < nextState.get_capacity(); ++i) {
            nextState[i] = half(projected[i]);
        }
        nextState.store(stateTensor);
        simdgroup_barrier(mem_flags::mem_threadgroup);
    }

    projected.store(residualTensor);
    simdgroup_barrier(mem_flags::mem_threadgroup);
    float4 channels(residual[base], residual[base + 1], residual[base + 8], residual[base + 9]);
    channels = fma(sin(channels), 0.5f, 0.5f);
    channels.a *= channels.a;
    field.write(half4(channels), pixel);
}

kernel void taipeiSirenCausticsScalar(constant float4& parameters [[buffer(0)]],
                                      const device half* weights [[buffer(1)]],
                                      texture2d<half, access::write> field [[texture(0)]],
                                      uint2 pixel [[thread_position_in_grid]],
                                      uint2 lid [[thread_position_in_threadgroup]])
{
    // Dispatched as 10 x 45 threadgroups of 32 x 4 = 128 threads (exact 320 x 180, zero wasted threads).
    // 128 threads share one 2 KB threadgroup weight cache -> 16 B/thread -> maximum GPU occupancy.
    const uint tid = lid.y * 32u + lid.x; // 0..127
    const float u = fma(float(pixel.x), 2.0f / 320.0f, -1.0f);
    const float v = fma(float(pixel.y), 2.0f / 180.0f, -1.0f);
    const float4 frequencies = float4(1, 2, 3, 4) * 2.7182817f;
    const float4 phaseX = fma(u, frequencies, fma(parameters.x, 0.65f, parameters.z));
    const float4 phaseY = fma(v, frequencies, parameters.y);
    const float4 axesX = fast::sin(phaseX);
    const float4 axesY = fast::cos(phaseY);
    const float4 sumPhase = fast::sin(phaseX + phaseY);
    const float4 diffPhase = fast::cos(phaseX - phaseY);

    float4 s0 = float4(axesX[0], axesY[0], axesX[1], axesY[1]);
    float4 s1 = float4(axesX[2], axesY[2], axesX[3], axesY[3]);
    float4 s2 = float4(sumPhase[0], diffPhase[0], sumPhase[1], diffPhase[1]);
    float4 s3 = float4(sumPhase[2], diffPhase[2], sumPhase[3], diffPhase[3]);

    threadgroup half4 tgExp[128];  // 16 x 32 packed as 16 x 8 half4
    threadgroup half4 tgProj[128]; // 32 x 16 packed as 32 x 4 half4
    const device half4* weights4 = reinterpret_cast<const device half4*>(weights);

    for (int layer = 0; layer < kLayers; ++layer) {
        const device half4* layerWeights4 = weights4 + layer * 256;
        tgExp[tid]  = layerWeights4[tid];
        tgProj[tid] = layerWeights4[128u + tid];
        threadgroup_barrier(mem_flags::mem_threadgroup);

        // Quantize state to half once per layer, convert back to float once per layer (not 8x).
        const float4 q0 = float4(half4(s0));
        const float4 q1 = float4(half4(s1));
        const float4 q2 = float4(half4(s2));
        const float4 q3 = float4(half4(s3));

        for (int g = 0; g < 8; ++g) {
            float4 sum = q0.x * float4(tgExp[ 0 * 8 + g]);
            sum = fma(q0.y, float4(tgExp[ 1 * 8 + g]), sum);
            sum = fma(q0.z, float4(tgExp[ 2 * 8 + g]), sum);
            sum = fma(q0.w, float4(tgExp[ 3 * 8 + g]), sum);
            sum = fma(q1.x, float4(tgExp[ 4 * 8 + g]), sum);
            sum = fma(q1.y, float4(tgExp[ 5 * 8 + g]), sum);
            sum = fma(q1.z, float4(tgExp[ 6 * 8 + g]), sum);
            sum = fma(q1.w, float4(tgExp[ 7 * 8 + g]), sum);
            sum = fma(q2.x, float4(tgExp[ 8 * 8 + g]), sum);
            sum = fma(q2.y, float4(tgExp[ 9 * 8 + g]), sum);
            sum = fma(q2.z, float4(tgExp[10 * 8 + g]), sum);
            sum = fma(q2.w, float4(tgExp[11 * 8 + g]), sum);
            sum = fma(q3.x, float4(tgExp[12 * 8 + g]), sum);
            sum = fma(q3.y, float4(tgExp[13 * 8 + g]), sum);
            sum = fma(q3.z, float4(tgExp[14 * 8 + g]), sum);
            sum = fma(q3.w, float4(tgExp[15 * 8 + g]), sum);

            const float4 a = float4(half4(fast::sin(sum)));
            const int r = g * 16; // g * 4 rows * 4 half4/row
            s0 = fma(a.x, float4(tgProj[r +  0]), s0);
            s1 = fma(a.x, float4(tgProj[r +  1]), s1);
            s2 = fma(a.x, float4(tgProj[r +  2]), s2);
            s3 = fma(a.x, float4(tgProj[r +  3]), s3);
            s0 = fma(a.y, float4(tgProj[r +  4]), s0);
            s1 = fma(a.y, float4(tgProj[r +  5]), s1);
            s2 = fma(a.y, float4(tgProj[r +  6]), s2);
            s3 = fma(a.y, float4(tgProj[r +  7]), s3);
            s0 = fma(a.z, float4(tgProj[r +  8]), s0);
            s1 = fma(a.z, float4(tgProj[r +  9]), s1);
            s2 = fma(a.z, float4(tgProj[r + 10]), s2);
            s3 = fma(a.z, float4(tgProj[r + 11]), s3);
            s0 = fma(a.w, float4(tgProj[r + 12]), s0);
            s1 = fma(a.w, float4(tgProj[r + 13]), s1);
            s2 = fma(a.w, float4(tgProj[r + 14]), s2);
            s3 = fma(a.w, float4(tgProj[r + 15]), s3);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }

    float4 channels(s0.x, s0.y, s2.x, s2.y);
    channels = fma(fast::sin(channels), 0.5f, 0.5f);
    channels.a *= channels.a;
    field.write(half4(channels), pixel);
}
