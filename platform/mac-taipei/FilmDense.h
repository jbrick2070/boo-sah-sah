#pragma once

#include <metal_stdlib>
#include <metal_tensor>
#include <MetalPerformancePrimitives/MetalPerformancePrimitives.h>

using namespace metal;
using namespace mpp::tensor_ops;

// One SIMD group evaluates 32 pixels. Matrices use input-major storage.
// Both networks use half products and hidden states with FP32 biases.
template<int In, int Out>
static void dense(threadgroup half *src, device half *weights, threadgroup half *dst) {
    auto x = tensor(src, extents<int, In, 32>{}, array<int, 2>{1, In});
    auto w = tensor(weights, extents<int, Out, In>{}, array<int, 2>{1, Out});
    auto y = tensor(dst, extents<int, Out, 32>{}, array<int, 2>{1, Out});
    constexpr auto op = matmul2d_descriptor(32, Out, In);
    matmul2d<op, execution_simdgroup> product;
    simdgroup_barrier(mem_flags::mem_threadgroup);
    product.run(x, w, y);
    simdgroup_barrier(mem_flags::mem_threadgroup);
}

struct Scratch {
    half a[32 * 32], b[32 * 32];
};

// The offline grade uses constant biases. The radiance cache reads the
// biases just updated by Adam from device memory.
template<typename Bias>
static float3 tensorRGB(Bias b1, Bias b2, Bias b3, device half *w,
                        thread const float *x, threadgroup Scratch &s, uint lane) {
    for (int i = 0; i < 16; ++i) s.a[16 * lane + i] = half(x[i]);
    dense<16, 32>(s.a, w, s.b);
    for (int i = 0; i < 32; ++i) {
        uint p = lane * 32 + i;
        s.b[p] = half(max(0.f, float(s.b[p]) + b1[i]));
    }
    dense<32, 32>(s.b, w + 512, s.a);
    for (int i = 0; i < 32; ++i) {
        uint p = lane * 32 + i;
        s.a[p] = half(max(0.f, float(s.a[p]) + b2[i]));
    }
    dense<32, 8>(s.a, w + 1536, s.b);
    float3 y;
    for (int i = 0; i < 3; ++i) y[i] = float(s.b[8 * lane + i]) + b3[i];
    return y;
}
