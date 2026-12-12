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
                                      uint2 pixel [[thread_position_in_grid]])
{
    if (pixel.x >= 320u || pixel.y >= 180u) {
        return;
    }
    const float u = fma(float(pixel.x), 2.0f / 320.0f, -1.0f);
    const float v = fma(float(pixel.y), 2.0f / 180.0f, -1.0f);
    const float4 frequencies = float4(1, 2, 3, 4) * 2.7182817f;
    const float4 phaseX = fma(u, frequencies, fma(parameters.x, 0.65f, parameters.z));
    const float4 phaseY = fma(v, frequencies, parameters.y);
    const float4 axesX = sin(phaseX);
    const float4 axesY = cos(phaseY);
    const float4 sumPhase = sin(phaseX + phaseY);
    const float4 diffPhase = cos(phaseX - phaseY);

    float state[kState];
    for (uint i = 0; i < 4; ++i) {
        state[i * 2] = axesX[i];
        state[i * 2 + 1] = axesY[i];
        state[8 + i * 2] = sumPhase[i];
        state[9 + i * 2] = diffPhase[i];
    }

    for (int layer = 0; layer < kLayers; ++layer) {
        const device half* layerWeights = weights + layer * 1024;
        half stateHalf[kState];
        for (int inIdx = 0; inIdx < kState; ++inIdx) {
            stateHalf[inIdx] = half(state[inIdx]);
        }
        half activation[kExpansion];
        for (int outIdx = 0; outIdx < kExpansion; ++outIdx) {
            float sum = 0.0f;
            for (int inIdx = 0; inIdx < kState; ++inIdx) {
                sum = fma(float(stateHalf[inIdx]), float(layerWeights[inIdx * kExpansion + outIdx]), sum);
            }
            activation[outIdx] = half(sin(sum));
        }
        const device half* projWeights = layerWeights + kState * kExpansion;
        for (int outIdx = 0; outIdx < kState; ++outIdx) {
            float sum = state[outIdx];
            for (int inIdx = 0; inIdx < kExpansion; ++inIdx) {
                sum = fma(float(activation[inIdx]), float(projWeights[inIdx * kState + outIdx]), sum);
            }
            state[outIdx] = sum;
        }
    }

    float4 channels(state[0], state[1], state[8], state[9]);
    channels = fma(sin(channels), 0.5f, 0.5f);
    channels.a *= channels.a;
    field.write(half4(channels), pixel);
}
