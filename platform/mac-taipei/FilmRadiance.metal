#include "FilmDense.h"

// The online network from assets/shaders/neural_rendering.hlsl. The four
// bilinear feature grids and 9→32→32→3 MLP share a flat parameter layout.
constant uint gridStart[4] = {0, 512, 2560, 10752};
constant uint W1 = 43520, B1 = W1 + 32 * 9;
constant uint W2 = B1 + 32, B2 = W2 + 32 * 32;
constant uint W3 = B2 + 32, B3 = W3 + 3 * 32;
constant uint paramCount = B3 + 3;
constant float fixedScale = 65536.f;
constant bool useTensor [[function_constant(0)]];

struct CacheStats {
    atomic_float sum;
    atomic_uint count;
};

static uint hash32(uint x) {
    x ^= x >> 16; x *= 0x7feb352du;
    x ^= x >> 15; x *= 0x846ca68bu;
    return x ^ (x >> 16);
}

kernel void cacheInit(device float *p [[buffer(0)]],
                      device float2 *adam [[buffer(1)]],
                      device atomic_int *grad [[buffer(2)]],
                      uint id [[thread_position_in_grid]]) {
    if (id >= paramCount) return;
    uint seed = hash32(id * 0x9e3779b9u + 0x6a09e667u);
    float r = float(seed & 0xffffffu) / 16777215.f * 2.f - 1.f;
    float value = 0.f;
    if (id < W1) value = r * 1e-4f;
    else if (id < B1) value = r * sqrt(6.f / 9.f);
    else if (id >= W2 && id < B2) value = r * sqrt(6.f / 32.f);
    else if (id >= W3 && id < B3) value = r * sqrt(6.f / 32.f) * .1f;
    p[id] = value;
    adam[id] = 0.f;
    atomic_store_explicit(grad + id, 0, memory_order_relaxed);
}

struct GridTaps {
    uint4 index[4];
    float4 weight[4];
};

static GridTaps features(const device float *p, float2 uv, float depth, thread float *x) {
    GridTaps taps;
    for (uint l = 0; l < 4; ++l) {
        int size = 16 << l;
        float2 f = uv * float(size) - .5f;
        int2 b = int2(floor(f));
        float2 t = f - float2(b);
        int2 lo = clamp(b, 0, size - 1), hi = clamp(b + 1, 0, size - 1);
        int4 rows(lo.y, lo.y, hi.y, hi.y);
        int4 cols(lo.x, hi.x, lo.x, hi.x);
        taps.index[l] = gridStart[l] + 2u * uint4(rows * size + cols);
        taps.weight[l] = float4(1.f - t.x, t.x, 1.f - t.x, t.x)
                       * float4(1.f - t.y, 1.f - t.y, t.y, t.y);
        float2 pair = 0.f;
        for (uint k = 0; k < 4; ++k) {
            uint idx = taps.index[l][k];
            pair += taps.weight[l][k] * float2(p[idx], p[idx + 1]);
        }
        x[l * 2] = pair.x;
        x[l * 2 + 1] = pair.y;
    }
    x[8] = saturate(depth / (depth + 4.f));
    return taps;
}

// Training and the non-tensor query use identical FP32 arithmetic.
template<uint In, uint Out>
static void forward(const device float *p, uint start, thread const float *x, thread float *y) {
    for (uint o = 0; o < Out; ++o) {
        float sum = p[start + Out * In + o];
        for (uint i = 0; i < In; ++i) sum += p[start + o * In + i] * x[i];
        y[o] = Out == 3 ? sum : max(0.f, sum);
    }
}

static float3 predict(const device float *p, thread const float *x, thread float *h1, thread float *h2) {
    float y[3];
    forward<9, 32>(p, W1, x, h1);
    forward<32, 32>(p, W2, h1, h2);
    forward<32, 3>(p, W3, h2, y);
    return float3(y[0], y[1], y[2]);
}

static int quantize(float g) {
    return int(rint(clamp(g, -.5f, .5f) * fixedScale));
}

// MLP gradients have the same destination for every lane. Reduce the
// individually rounded integers first to avoid a contended atomic per lane.
static void accumulate(device atomic_int *dst, float value, uint lane) {
    int sum = simd_sum(quantize(value));
    if (lane == 0 && sum != 0) atomic_fetch_add_explicit(dst, sum, memory_order_relaxed);
}

template<uint In, uint Out>
static void backward(const device float *p, device atomic_int *grad, uint start, uint lane,
                     thread const float *x, thread const float *delta, thread float *dx) {
    for (uint i = 0; i < In; ++i) dx[i] = 0.f;
    for (uint o = 0; o < Out; ++o) {
        float dz = delta[o];
        if (!simd_any(dz != 0.f)) continue;
        accumulate(grad + start + Out * In + o, dz, lane);
        for (uint i = 0; i < In; ++i) {
            uint idx = start + o * In + i;
            accumulate(grad + idx, dz * x[i], lane);
            dx[i] += dz * p[idx];
        }
    }
    // Backprop through the input's ReLU only for the two hidden activations.
    if (In == 32) {
        for (uint i = 0; i < In; ++i) if (x[i] <= 0.f) dx[i] = 0.f;
    }
}

// One canonical frame uses 128 groups of 128 samples. Learn the original
// scene in log space before any optional grading or comparison overlay.
kernel void cacheTrain(const device float *p [[buffer(0)]],
                       device atomic_int *grad [[buffer(2)]],
                       device CacheStats &stats [[buffer(3)]],
                       constant uint2 &step [[buffer(4)]],
                       texture2d<float, access::read> hdr [[texture(0)]],
                       texture2d<float, access::read> depth [[texture(1)]],
                       uint id [[thread_position_in_grid]],
                       uint gi [[thread_index_in_threadgroup]],
                       uint lane [[thread_index_in_simdgroup]]) {
    uint h = hash32(id * 0x2545f491u ^ hash32(step.x + 0x51u));
    uint2 size(hdr.get_width(), hdr.get_height());
    uint2 px(h % size.x, hash32(h) % size.y);
    float2 uv = (float2(px) + .5f) / float2(size);
    float3 target = log2(1.f + clamp(hdr.read(px).rgb, 0.f, 255.f));
    float x[9], h1[32], h2[32];
    GridTaps taps = features(p, uv, depth.read(px).r, x);
    float3 diff = predict(p, x, h1, h2) - target;
    float3 dy = diff * (2.f / 3.f);
    float delta[3] = {dy.r, dy.g, dy.b};
    float d2[32], d1[32], dx[9];
    backward<32, 3>(p, grad, W3, lane, h2, delta, d2);
    backward<32, 32>(p, grad, W2, lane, h1, d2, d1);
    backward<9, 32>(p, grad, W1, lane, x, d1, dx);
    for (uint l = 0; l < 4; ++l) {
        for (uint k = 0; k < 4; ++k) {
            for (uint f = 0; f < 2; ++f) {
                int g = quantize(dx[2 * l + f] * taps.weight[l][k]);
                if (g) atomic_fetch_add_explicit(grad + taps.index[l][k] + f, g, memory_order_relaxed);
            }
        }
    }

    threadgroup float loss[128];
    loss[gi] = dot(diff, diff) / 3.f;
    for (uint stride = 64; stride > 0; stride >>= 1) {
        threadgroup_barrier(mem_flags::mem_threadgroup);
        if (gi < stride) loss[gi] += loss[gi + stride];
    }
    if (gi == 0) {
        // Preserve Windows' per-group 16.16 rounding. A bright frame can
        // exceed a uint32 total, hence the floating point accumulator.
        float fixed = floor(min(loss[0], 60000.f) * fixedScale + .5f);
        atomic_fetch_add_explicit(&stats.sum, fixed, memory_order_relaxed);
        atomic_fetch_add_explicit(&stats.count, 128u, memory_order_relaxed);
    }
}

kernel void cacheUpdate(device float *p [[buffer(0)]],
                        device float2 *adam [[buffer(1)]],
                        device atomic_int *grad [[buffer(2)]],
                        constant uint2 &step [[buffer(4)]],
                        uint id [[thread_position_in_grid]]) {
    if (id >= paramCount) return;
    int total = atomic_exchange_explicit(grad + id, 0, memory_order_relaxed);
    float g = float(total) / (fixedScale * 16384.f);
    float2 mv = adam[id];
    mv.x = .9f * mv.x + .1f * g;
    mv.y = .99f * mv.y + .01f * g * g;
    adam[id] = mv;
    float t = float(step.y);
    float mh = mv.x / (1.f - pow(.9f, t));
    float vh = mv.y / (1.f - pow(.99f, t));
    float lr = id < W1 ? .01f : .0025f;
    p[id] -= lr * mh / (sqrt(vh) + 1e-10f);
}

// Repack after Adam. Metal's SIMD products consume [16×32][32×32][32×8]
// transposes. Pad inputs 9…15 and outputs 3…7 with zeros.
kernel void cachePack(const device float *p [[buffer(0)]],
                      device half *w [[buffer(5)]],
                      uint id [[thread_position_in_grid]]) {
    if (id >= 1792) return;
    float value = 0.f;
    if (id < 512) {
        uint i = id / 32, o = id % 32;
        if (i < 9) value = p[W1 + o * 9 + i];
    } else if (id < 1536) {
        uint i = (id - 512) / 32, o = id % 32;
        value = p[W2 + o * 32 + i];
    } else {
        uint i = (id - 1536) / 8, o = id % 8;
        if (o < 3) value = p[W3 + o * 32 + i];
    }
    w[id] = half(value);
}

kernel void cacheInfer(const device float *p [[buffer(0)]],
                       device half *w [[buffer(5)]],
                       texture2d<float, access::read> depth [[texture(1)]],
                       texture2d<half, access::write> predicted [[texture(2)]],
                       uint2 id [[thread_position_in_grid]],
                       uint lane [[thread_index_in_simdgroup]],
                       uint group [[simdgroup_index_in_threadgroup]]) {
    // Keep partial 8×8 tiles converged for the SIMD matrix products.
    uint2 size(predicted.get_width(), predicted.get_height());
    uint2 pos = min(id, size - 1);
    float2 uv = (float2(pos) + .5f) / float2(size);
    float x[16] = {};
    features(p, uv, depth.read(pos * 2u).r, x);
    threadgroup Scratch scratch[2];
    float h1[32], h2[32];
    float3 y = useTensor ? tensorRGB(p + B1, p + B2, p + B3, w, x, scratch[group], lane)
                         : predict(p, x, h1, h2);
    float3 radiance = clamp(exp2(y) - 1.f, 0.f, 65504.f);
    if (all(id < size)) predicted.write(half4(half3(radiance), 1.h), id);
}

kernel void cacheSplit(texture2d<half, access::read> hdr [[texture(0)]],
                       texture2d<float, access::read> predicted [[texture(2)]],
                       texture2d<half, access::write> out [[texture(3)]],
                       uint2 id [[thread_position_in_grid]]) {
    uint2 size(hdr.get_width(), hdr.get_height());
    if (any(id >= size)) return;
    half4 src = hdr.read(id);
    int side = int(2 * id.x + 1) - int(size.x);
    if (abs(side) < 3) {
        src.rgb = half3(2.4h, 1.6h, .6h);
    } else if (side < 0) {
        src.rgb = max(src.rgb, 0.h);
    } else {
        int2 extent(predicted.get_width(), predicted.get_height());
        float2 uv = (float2(id) + .5f) / float2(size);
        float2 f = uv * float2(extent) - .5f;
        int2 b = int2(floor(f));
        float2 t = f - float2(b);
        uint2 lo = uint2(clamp(b, int2(0), extent - 1));
        uint2 hi = uint2(clamp(b + 1, int2(0), extent - 1));
        float3 top = mix(predicted.read(lo).rgb, predicted.read(uint2(hi.x, lo.y)).rgb, t.x);
        float3 bottom = mix(predicted.read(uint2(lo.x, hi.y)).rgb, predicted.read(hi).rgb, t.x);
        src.rgb = half3(mix(top, bottom, t.y));
    }
    out.write(src, id);
}
