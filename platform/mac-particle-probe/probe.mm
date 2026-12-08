#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include "cue_seed.hpp"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <vector>

struct Particle { float px, py, pz, age, vx, vy, vz, kind; };
struct Params { uint32_t count, seed; float time, reveal; uint32_t mode, substeps; };
static_assert(sizeof(Particle) == 32 && sizeof(Params) == 24);

uint32_t familyKernelSeed(uint32_t mode, float seconds) {
    const size_t index = mode ? 4 : (seconds >= 45.f ? 1 : 0);
    const char* scene = mode ? "particle_mutiny" : (index ? "mirror_intelligence" : "taipei_intro");
    return static_cast<uint32_t>(boo::mixDeterministicSeed(266203u, scene, index)) ^ 0x243F6A88u;
}

// Independent scalar reference, transcribed from the original CUDA PTX's
// seeded rain/pollen and mutiny modes and its 16-step curl-vortex loop.
Particle cpuParticle(uint32_t id, const Params& p) {
    uint32_t hash = (id ^ p.seed) * 0x2C9277B5u + 0xAC564B05u;
    hash = (hash ^ (hash >> 16)) * 277803737u;
    const uint32_t hash2 = hash * 1664525u + 1013904223u;
    const float h0 = float(hash & 65535u) / 65536.f, h1 = float(hash >> 16) / 65536.f;
    const float h2 = float(hash2 & 65535u) / 65536.f, h3 = float(hash2 >> 16) / 65536.f;
    Particle s{};
    if (p.mode) {
        const float progress = std::fma(p.time, .04f, h0);
        s.age = progress - std::floor(progress);
        float theta = std::fma(s.age, 12.566370964050293f, (id & 4u) ? 3.1415927410125732f : 0.f);
        theta = std::fma(p.time, .24f, theta);
        const float ct = std::cos(theta), st = std::sin(theta);
        float phi = h1 * 6.2831854820251465f;
        const float disk = std::sqrt(h2) * .24f;
        const float helixRadius = std::fma(disk, std::cos(phi), 2.9f);
        const float helixY = std::fma(disk, std::sin(phi), std::fma(s.age, 6.2f, 2.95f));
        phi = std::fma(p.time, .72f, phi);
        const float cp = std::cos(phi), sp = std::sin(phi);
        const float minor = std::fma(h3, .12f, .78f);
        const float ringRadius = std::fma(minor, cp, 3.75f), ringY = std::fma(minor, sp, 5.55f);
        const float phase = p.time * .35f;
        const float w = std::fma(std::cos(phase), -.5f, .5f), wr = std::sin(phase) * .175f;
        const float deltaR = ringRadius - helixRadius, deltaY = ringY - helixY;
        const float radius = std::fma(w, deltaR, helixRadius);
        s.px = radius * ct; s.py = std::fma(w, deltaY, helixY); s.pz = std::fma(radius, st, 5.5f);
        const float azimuth = radius * .7426548004150391f, minorSpeed = minor * .72f * w;
        const float radial = std::fma(minorSpeed, -sp, wr * deltaR);
        s.vx = std::fma(radial, ct, -azimuth * st);
        s.vy = std::fma(minorSpeed, cp, std::fma(wr, deltaY, (1.f-w) * .248f));
        s.vz = std::fma(radial, st, azimuth * ct);
        s.kind = (id & 3u) == 0u ? .32f : std::fma(h3, .45f, .55f);
    } else if ((id & 7u) < 3u) {
        const float phase = std::fma(p.time, .11f, h0);
        s.age = phase - std::trunc(phase);
        const float angle = std::fma(h1, 6.2831854820251465f, p.time * .55f);
        const float radius = std::fma(h2, 2.5f, 2.65f), ct = std::cos(angle), st = std::sin(angle);
        const float baseY = std::fma(h3, 8.4f, 1.2f), orchidY = std::fma(h3, 5.2f, 5.2f);
        const float baseZ = std::fma(h0, 15.f, -9.f), orchidZ = std::fma(st, radius, 5.5f);
        s.px = ct * radius; s.py = std::fma(p.reveal, orchidY-baseY, baseY); s.pz = std::fma(p.reveal, orchidZ-baseZ, baseZ);
        s.vx = -st * 1.35f; s.vy = .65f; s.vz = ct * 1.35f;
        s.kind = std::fma(h3, .45f, .55f);
    } else {
        const float phase = std::fma(p.time, .28f, h0);
        s.age = phase - std::trunc(phase);
        s.px = std::fma(h1, 10.4f, -5.2f); s.py = std::fma(1.f-s.age, 13.f, .12f); s.pz = std::fma(h2, 23.f, -13.5f);
        s.vx = std::fma(h3, .25f, .30f); s.vy = -6.2f; s.vz = -.8f; s.kind = .2f;
    }
    for (uint32_t step=0; step<p.substeps; ++step) {
        const float sx = std::fma(s.px,.75f,p.time), sy = std::fma(s.py,.75f,p.time), sz = std::fma(s.pz,.75f,p.time);
        const float curlX = std::sin(sy)-std::cos(sz), curlY = std::sin(sz)-std::cos(sx), curlZ = std::sin(sx)-std::cos(sy);
        const float dx = s.px, dz = s.pz - 5.5f;
        const float reciprocal = 1.f / (std::fma(dz,dz,dx*dx) + 1.f);
        const float swirlX = -dz * reciprocal, swirlZ = dx * reciprocal;
        s.vx = std::fma(swirlX,.25f,std::fma(curlX,.18f,s.vx*.985f));
        s.vy = std::fma(curlY,.15f,s.vy*.995f);
        s.vz = std::fma(swirlZ,.25f,std::fma(curlZ,.18f,s.vz*.985f));
        s.px = std::fma(s.vx,.016f,s.px); s.py = std::fma(s.vy,.016f,s.py); s.pz = std::fma(s.vz,.016f,s.pz);
        if (s.py < .04f) { s.py=.04f; s.vy=std::abs(s.vy)*.3f; }
    }
    return s;
}

int main(int argc, char** argv) {
    @autoreleasepool {
        if (argc != 2) { std::fprintf(stderr, "Usage: particle-probe library.metallib\n"); return 2; }
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        id<MTLCommandQueue> queue = [device newCommandQueue];
        NSError* error = nil;
        id<MTLLibrary> library = [device newLibraryWithURL:[NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]]] error:&error];
        id<MTLFunction> function = [library newFunctionWithName:@"authoredParticles"];
        id<MTLComputePipelineState> pipeline = function ? [device newComputePipelineStateWithFunction:function error:&error] : nil;
        constexpr uint32_t maximumCount = 262144;
        id<MTLBuffer> output = [device newBufferWithLength:maximumCount*sizeof(Particle) options:MTLResourceStorageModeShared];
        if (!device || !queue || !pipeline || !output) { std::fprintf(stderr, "Metal setup failed\n"); return 1; }
        const std::array<float,3> times0{1.f, 23.f, 48.f}, times1{195.f, 220.f, 244.f};
        const std::array<uint32_t,4> steps{0,1,8,16};
        float maxError = 0.f;
        size_t comparisons = 0;
        std::array<std::vector<double>,2> fullTimes;
        for (size_t sizeIndex = 0; sizeIndex < 2; ++sizeIndex) {
          const uint32_t count = sizeIndex == 0 ? 65536u : maximumCount;
          for (uint32_t mode = 0; mode < 2; ++mode) {
            size_t timeIndex = 0;
            for (float time : mode ? times1 : times0) {
                for (uint32_t substeps : steps) {
                    const Params p{count,familyKernelSeed(mode,time),time,std::array<float,3>{0.f,0.6f,1.f}[timeIndex],mode,substeps};
                    id<MTLCommandBuffer> command = [queue commandBuffer];
                    id<MTLComputeCommandEncoder> encoder = [command computeCommandEncoder];
                    if (!command || !encoder) { std::fprintf(stderr, "Metal command creation failed\n"); return 1; }
                    [encoder setComputePipelineState:pipeline];
                    [encoder setBuffer:output offset:0 atIndex:0];
                    [encoder setBytes:&p length:sizeof(p) atIndex:1];
                    [encoder dispatchThreads:MTLSizeMake(count,1,1) threadsPerThreadgroup:MTLSizeMake(256,1,1)];
                    [encoder endEncoding]; [command commit]; [command waitUntilCompleted];
                    if (command.status != MTLCommandBufferStatusCompleted) { std::fprintf(stderr, "Metal dispatch failed\n"); return 1; }
                    if (substeps == 16) fullTimes[sizeIndex].push_back((command.GPUEndTime-command.GPUStartTime)*1000);
                    const auto* actual = static_cast<const Particle*>(output.contents);
                    for (uint32_t i=0; i<count; ++i) {
                        const auto& s = actual[i];
                        if (!(std::isfinite(s.px) && std::isfinite(s.py) && std::isfinite(s.pz) &&
                              std::isfinite(s.vx) && std::isfinite(s.vy) && std::isfinite(s.vz) &&
                              s.age >= 0.f && s.age < 1.f && std::isfinite(s.kind)) ||
                            (substeps > 0 && s.py < 0.04f)) {
                            std::fprintf(stderr, "Invalid particle %u at mode %u time %.1f steps %u\n",i,mode,time,substeps);
                            return 1;
                        }
                    }
                    for (uint32_t j=0; j<513; ++j) {
                        const uint32_t index = (j * 509u) % count;
                        const Particle expected = cpuParticle(index,p), got = actual[index];
                        const std::array<float,8> a{expected.px,expected.py,expected.pz,expected.age,expected.vx,expected.vy,expected.vz,expected.kind};
                        const std::array<float,8> b{got.px,got.py,got.pz,got.age,got.vx,got.vy,got.vz,got.kind};
                        for (size_t k=0; k<8; ++k) {
                            const float delta = std::abs(a[k]-b[k]);
                            if (!std::isfinite(b[k]) || delta > 0.003f) {
                                std::fprintf(stderr, "Mismatch mode %u time %.1f steps %u particle %u field %zu CPU %.8f GPU %.8f delta %.8f\n",mode,time,substeps,index,k,a[k],b[k],delta);
                                return 1;
                            }
                            maxError=std::max(maxError,delta); ++comparisons;
                        }
                    }
                }
                ++timeIndex;
            }
          }
        }
        const auto* last = static_cast<const Particle*>(output.contents);
        std::vector<Particle> snapshot(last, last + maximumCount);
        const Params repeat{maximumCount,familyKernelSeed(1u,244.f),244.f,1.f,1u,16u};
        id<MTLCommandBuffer> repeated = [queue commandBuffer];
        id<MTLComputeCommandEncoder> repeatedEncoder = [repeated computeCommandEncoder];
        if (!repeated || !repeatedEncoder) { std::fprintf(stderr, "Repeat dispatch creation failed\n"); return 1; }
        [repeatedEncoder setComputePipelineState:pipeline];
        [repeatedEncoder setBuffer:output offset:0 atIndex:0];
        [repeatedEncoder setBytes:&repeat length:sizeof(repeat) atIndex:1];
        [repeatedEncoder dispatchThreads:MTLSizeMake(maximumCount,1,1) threadsPerThreadgroup:MTLSizeMake(256,1,1)];
        [repeatedEncoder endEncoding]; [repeated commit]; [repeated waitUntilCompleted];
        if (repeated.status != MTLCommandBufferStatusCompleted ||
            std::memcmp(snapshot.data(), output.contents, maximumCount*sizeof(Particle)) != 0) {
            std::fprintf(stderr, "Repeated particle dispatch changed its output\n"); return 1;
        }
        std::printf("%s | authored rain/pollen and mutiny modes | 65536 and 262144 particles | 48 dispatches\n",device.name.UTF8String);
        std::printf("PASS %zu sampled field comparisons at 0, 1, 8, and 16 substeps; max CPU/GPU error %.7f; repeat output bit-identical\n",comparisons,maxError);
        for (size_t i=0; i<fullTimes.size(); ++i) {
            auto& times = fullTimes[i]; std::sort(times.begin(),times.end());
            std::printf("%u particles, 16-substep GPU dispatch, 6 single runs: min %.3f ms, median %.3f ms, max %.3f ms (not film timing)\n",
                        i==0 ? 65536u : maximumCount,times.front(),times[times.size()/2],times.back());
        }
        return 0;
    }
}
