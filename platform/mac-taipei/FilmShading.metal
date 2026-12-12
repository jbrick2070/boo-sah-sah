#include <metal_stdlib>
#include <metal_tensor>
#include <MetalPerformancePrimitives/MetalPerformancePrimitives.h>

using namespace metal;
using namespace mpp::tensor_ops;

// assets/shaders/neural_rendering.hlsl: evalMlp16, filmReference, CSNeuralComposite.
// The first network in BNRL is W1,b1,W2,b2,W3,b3 in output-major order.
struct Network {
    float w1[32][16], b1[32], w2[32][32], b2[32], w3[3][32], b3[3];
};

static float3 scalarGrade(constant Network &n, thread const float *x) {
    float a[32], b[32];
    for (int o = 0; o < 32; ++o) {
        float s = n.b1[o];
        for (int i = 0; i < 16; ++i) s += n.w1[o][i] * x[i];
        a[o] = max(s, 0.f);
    }
    for (int o = 0; o < 32; ++o) {
        float s = n.b2[o];
        for (int i = 0; i < 32; ++i) s += n.w2[o][i] * a[i];
        b[o] = max(s, 0.f);
    }
    float3 y;
    for (int o = 0; o < 3; ++o) {
        float s = n.b3[o];
        for (int i = 0; i < 32; ++i) s += n.w3[o][i] * b[i];
        y[o] = s;
    }
    return y;
}

// One SIMD group evaluates 32 pixels. Matrices are transposed once on load.
// Keep Windows' half products and hidden states, FP32 biases and residual.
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

static float3 tensorGrade(constant Network &n, device half *w, thread const float *x,
                          threadgroup Scratch &s, uint lane) {
    for (int i = 0; i < 16; ++i) s.a[16 * lane + i] = half(x[i]);
    dense<16, 32>(s.a, w, s.b);
    for (int i = 0; i < 32; ++i) {
        uint p = lane * 32 + i;
        s.b[p] = half(max(0.f, float(s.b[p]) + n.b1[i]));
    }
    dense<32, 32>(s.b, w + 512, s.a);
    for (int i = 0; i < 32; ++i) {
        uint p = lane * 32 + i;
        s.a[p] = half(max(0.f, float(s.a[p]) + n.b2[i]));
    }
    dense<32, 8>(s.a, w + 1536, s.b);
    float3 y;
    for (int i = 0; i < 3; ++i) y[i] = float(s.b[8 * lane + i]) + n.b3[i];
    return y;
}

static float luma(float3 c) { return dot(c, float3(.2126f, .7152f, .0722f)); }
static float3 tone(float3 c) { return c / (1.f + c); }

static float3 reference(float3 rgb, float d, float r2) {
    float3 c(dot(rgb, float3(.92f, .06f, .02f)), dot(rgb, float3(.05f, .89f, .06f)),
             dot(rgb, float3(.02f, .07f, .91f)));
    c += .020f * float3(1.f, .62f, .80f) * exp(-6.f * luma(c));
    c /= 1.f + .04f * c;
    c += (luma(c) * float3(.85f, .95f, 1.15f) - c) * (.10f * d * d);
    return c * (1.f - .22f * r2);
}

struct Stats {
    atomic_float sum;
    atomic_uint count;
};

constant bool useTensor [[function_constant(0)]];

kernel void filmNeuralGrade(texture2d<float, access::read> hdr [[texture(0)]],
                            texture2d<float, access::read> depth [[texture(1)]],
                            texture2d<half, access::write> out [[texture(2)]],
                            constant Network &n [[buffer(0)]],
                            device half *w [[buffer(1)]],
                            device Stats &stats [[buffer(2)]],
                            constant uint &compare [[buffer(3)]],
                            uint2 id [[thread_position_in_grid]],
                            uint lane [[thread_index_in_simdgroup]],
                            uint group [[simdgroup_index_in_threadgroup]]) {
    // Partial tiles still execute the collective operations and both barriers.
    uint2 size(hdr.get_width(), hdr.get_height());
    bool inside = all(id < size);
    uint2 p = min(id, size - 1);
    float2 uv = (float2(p) + .5f) / float2(size);
    float4 src = hdr.read(p);
    float3 rgb = max(src.rgb, 0.f);
    float z = depth.read(p).r;
    float d = saturate(z / (z + 4.f));
    float3 t = tone(rgb);
    float y = luma(rgb);
    float r2 = dot(uv - .5f, uv - .5f);
    float2 angle = M_PI_F * uv;
    float x[16] = {t.r, t.g, t.b, y / (1.f + y), log2(y + 1e-4f) / 12.f, d, d*d,
                   uv.x, uv.y, r2, sin(angle.x), cos(angle.x), sin(angle.y), cos(angle.y),
                   sin(2.f * angle.x), sin(2.f * angle.y)};
    threadgroup Scratch scratch[2];
    float3 residual = useTensor ? tensorGrade(n, w, x, scratch[group], lane) : scalarGrade(n, x);
    float3 pred = clamp(t + residual, 0.f, .999f);
    half3 graded = half3(pred / (1.f - pred));
    if (compare) {
        if (uv.x < .5f) graded = half3(rgb);
        // Pixel centres in the open three-pixel interval around the split.
        if (abs(2 * int(p.x) + 1 - int(size.x)) < 3) graded = half3(2.h, 2.4h, 2.2h);
    }
    if (inside) out.write(half4(graded, half(src.a)), p);

    // Full-frame score, even when only the right half is displayed. Round
    // each 8x8 tile to Windows' 16.16 precision without a 32-bit frame cap.
    float3 e = pred - tone(max(reference(rgb, d, r2), 0.f));
    float sum = simd_sum(inside ? dot(e, e) / 3.f : 0.f);
    uint count = simd_sum(uint(inside));
    threadgroup float firstSum;
    threadgroup uint firstCount;
    if (group == 0 && lane == 0) { firstSum = sum; firstCount = count; }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (group == 1 && lane == 0) {
        float fixed = floor((sum + firstSum) * 65536.f + .5f);
        atomic_fetch_add_explicit(&stats.sum, fixed, memory_order_relaxed);
        atomic_fetch_add_explicit(&stats.count, count + firstCount, memory_order_relaxed);
    }
}
