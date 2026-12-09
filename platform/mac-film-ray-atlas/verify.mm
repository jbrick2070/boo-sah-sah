#include "RayAtlas.hpp"
#include "../mac-film-original-city/CityPacking.hpp"
#include "../mac-film-mesh/FilmCamera.hpp"
#include <simd/simd.h>
#include <fstream>
#include <set>
#include <cstdio>
#include <cstring>
using namespace macfilm::rays;
using namespace boo;
using namespace boo::scene;
using macfilm::originalcity::InstanceData;
namespace fs = std::filesystem;
namespace boo {
void startupReading(const fs::path &) {}
void startupAssetLoaded(const fs::path &) {}
} // namespace boo
namespace {
void ok(bool c, const char *s) {
    if (!c)
        throw std::runtime_error(s ? s : "Verification failed");
}
template <class T> std::vector<T> read(fs::path p) {
    std::ifstream f(p, std::ios::binary | std::ios::ate);
    ok(bool(f), p.c_str());
    size_t n = f.tellg();
    ok(n % sizeof(T) == 0, "Bad file size");
    std::vector<T> v(n / sizeof(T));
    f.seekg(0);
    f.read((char *)v.data(), n);
    ok(bool(f), "short read");
    return v;
}
using V = simd_double3;
struct Input {
    float v[8];
};
struct Hit {
    float t;
    uint32_t id, prim, material, seed, flags;
    float u, v;
};
struct Src {
    const Bmesh &m;
    const BmeshSubmesh &sub;
    const std::array<float, 12> &world;
    uint32_t flags, seed;
};
Src source(const Catalog &c, const Evaluation &e, size_t i) {
    if (i < e.packets.size()) {
        auto &p = e.packets.at(i);
        auto &m = c.meshes().at(p.mesh).data;
        return {m, m.submeshes.at(p.submesh), p.world.value(), p.part, 0};
    }
    auto &p = e.cityPackets.at(i - e.packets.size());
    auto &m = c.cityModules().modules.at(p.module);
    return {m, m.submeshes.at(p.submesh), p.world, p.shaderPart, p.seed};
}
uint32_t mask(uint32_t m) {
    static std::set<uint32_t> glass{3, 4, 18, 21, 35, 40};
    return glass.contains(m) ? 2 : 1;
}
V pos(const Src &s, unsigned prim, int corner) {
    auto &v = s.m.vertices.at(s.m.indices.at(s.sub.firstIndex + prim * 3 + corner));
    V p;
    for (int k = 0; k < 3; k++)
        p[k] = double(v.positionMaterial[0]) * s.world[k * 4] +
               double(v.positionMaterial[1]) * s.world[k * 4 + 1] +
               double(v.positionMaterial[2]) * s.world[k * 4 + 2] + s.world[k * 4 + 3];
    return p;
}
Input aim(Src s) {
    for (unsigned p = 0; p < s.sub.indexCount / 3; p++) {
        auto a = pos(s, p, 0), b = pos(s, p, 1), c = pos(s, p, 2);
        auto cross = simd_cross(b - a, c - a);
        if (simd_length(cross) < 1e-8)
            continue;
        V n = simd_normalize(cross), center = (a + b + c) / 3., o = center + n * .02;
        return {{float(o.x), float(o.y), float(o.z), .0401f, -float(n.x), -float(n.y), -float(n.z),
                 float(mask(s.sub.material))}};
    }
    throw std::runtime_error("No nondegenerate reference triangle");
}
struct Intersection {
    double t, u, v;
};
Intersection tri(Src s, unsigned prim, const Input &r) {
    auto a = pos(s, prim, 0), e = pos(s, prim, 1) - a, f = pos(s, prim, 2) - a;
    V o{r.v[0], r.v[1], r.v[2]}, d{r.v[4], r.v[5], r.v[6]};
    auto h = simd_cross(d, f);
    double det = simd_dot(e, h);
    if (std::abs(det) < 1e-14)
        return {-1, 0, 0};
    V k = o - a, q = simd_cross(k, e);
    double u = simd_dot(k, h) / det, v = simd_dot(d, q) / det, t = simd_dot(f, q) / det;
    return {t, u, v};
}
struct GPU {
    id<MTLDevice> d;
    id<MTLCommandQueue> q;
    id<MTLComputePipelineState> probe;
    id<MTLComputePipelineState> pipeline(fs::path path, NSString *name) {
        NSError *e = nil;
        auto lib = [d newLibraryWithURL:[NSURL fileURLWithPath:@(path.c_str())] error:&e];
        ok(lib, e.localizedDescription.UTF8String);
        auto ps = [d newComputePipelineStateWithFunction:[lib newFunctionWithName:name] error:&e];
        ok(ps, e.localizedDescription.UTF8String);
        return ps;
    }
    void end(id<MTLComputeCommandEncoder> enc, id<MTLCommandBuffer> cb, size_t n) {
        [enc dispatchThreads:MTLSizeMake(n, 1, 1)
            threadsPerThreadgroup:MTLSizeMake(std::min<size_t>(64, n), 1, 1)];
        [enc endEncoding];
        [cb commit];
        [cb waitUntilCompleted];
        ok(cb.status == MTLCommandBufferStatusCompleted, cb.error.localizedDescription.UTF8String);
    }
    std::vector<Hit> trace(const Snapshot &s, const std::vector<Input> &rays) {
        auto in = [d newBufferWithBytes:rays.data()
                                 length:sizeof(Input) * rays.size()
                                options:MTLResourceStorageModeShared];
        auto out = [d newBufferWithLength:rays.size() * sizeof(Hit)
                                  options:MTLResourceStorageModeShared];
        auto cb = [q commandBuffer];
        auto en = [cb computeCommandEncoder];
        [en setComputePipelineState:probe];
        s.declareResidency(en);
        [en setAccelerationStructure:s.scene atBufferIndex:0];
        NSUInteger j = 0;
        for (id<MTLBuffer> b in
             @[ in, out, s.sceneInstances, s.meshFirstIndices, s.indices, s.vertices ])
            [en setBuffer:b offset:0 atIndex:++j];
        end(en, cb, rays.size());
        Hit *v = (Hit *)out.contents;
        return {v, v + rays.size()};
    }
};
size_t packedCheck(const Catalog &c, const Evaluation &e, const Snapshot &s) {
    auto ins = (const InstanceData *)s.sceneInstances.contents;
    auto first = (const uint32_t *)s.meshFirstIndices.contents;
    auto idx = (const uint32_t *)s.indices.contents;
    auto v = (const BmeshVertex *)s.vertices.contents;
    size_t n = s.origins.size(), rayOnly = 0, glass = 0, cut = 0;
    ok(n == e.packets.size() + e.cityPackets.size() &&
           n * sizeof(InstanceData) == s.sceneInstances.length,
       "Instance count");
    std::set<uint32_t> checked;
    for (size_t i = 0; i < n; i++) {
        auto f = source(c, e, i);
        auto &o = s.origins[i];
        auto &a = ins[i];
        ok(!memcmp(a.world, f.world.data(), 48) && a.materialSlice == f.sub.material &&
               a.flags == f.flags && a.buildingSeed == f.seed && o.mask == mask(f.sub.material),
           "Packet shader metadata does not match source");
        if (i < e.packets.size()) {
            auto &p = e.packets[i];
            ok(!o.city && !o.rayOnly && o.actorOrPlacement == p.actor && o.mesh == p.mesh &&
                   o.submesh == p.submesh,
               "Authored origin");
        } else {
            auto &p = e.cityPackets[i - e.packets.size()];
            ok(o.city && o.rayOnly == p.rayOnly && o.actorOrPlacement == p.placement &&
                   o.mesh == p.module && o.submesh == p.submesh,
               "City origin");
        }
        rayOnly += o.rayOnly;
        glass += o.mask == 2;
        cut += f.sub.material == 29 || f.sub.material == 36;
        if (checked.insert(a.meshId).second) {
            ok(4ull * a.meshId < s.meshFirstIndices.length, "Geometry ID");
            auto off = first[a.meshId];
            ok((uint64_t(off) + f.sub.indexCount) * 4 <= s.indices.length, "Packed range");
            for (unsigned k = 0; k < f.sub.indexCount; k++) {
                auto j = idx[off + k];
                ok((uint64_t(j) + 1) * sizeof(*v) <= s.vertices.length &&
                       !memcmp(v + j, &f.m.vertices.at(f.m.indices.at(f.sub.firstIndex + k)),
                               sizeof(*v)),
                   "Packed vertex differs from BMESH");
            }
        }
    }
    // Sparse draw IDs must remain identical to the TLAS user IDs even when
    // skipped glass/cutout packets introduce holes, or planter instances share a mesh.
    std::vector<unsigned> raster(e.packets.size());
    for (const auto &b : s.authoredOpaque) {
        ok(b.instanceCount && uint64_t(b.firstInstance) + b.instanceCount <= e.packets.size(),
           "Draw ID outside authored atlas");
        for (unsigned i = 0; i < b.instanceCount; i++) {
            auto id = b.firstInstance + i;
            auto &p = e.packets[id];
            ok(ins[id].meshId == ins[b.firstInstance].meshId && p.indexCount == b.indexCount,
               "Sparse draw mixes geometries");
            ++raster[id];
        }
    }
    for (size_t i = 0; i < e.packets.size(); i++)
        ok(raster[i] == unsigned(mask(e.packets[i].material) == 1 && !e.packets[i].cutout &&
                                 !e.packets[i].glassCandidate),
           "Wrong sparse draw coverage");
    // Source city raster and ray draw identities must retain the same sparse
    // TLAS IDs even across glass/cutout and offscreen ray-only gaps.
    std::vector<unsigned> cityRaster(e.cityPackets.size());
    for (const auto &b : s.cityOpaque) {
        ok(b.instanceCount && b.firstInstance >= e.packets.size() &&
           uint64_t(b.firstInstance) + b.instanceCount <= n, "City draw range");
        for (unsigned i=0;i<b.instanceCount;++i) {
            const auto id=b.firstInstance+i;
            auto &p=e.cityPackets.at(id-e.packets.size());
            ok(ins[id].meshId==ins[b.firstInstance].meshId && p.indexCount==b.indexCount &&
               s.origins[id].city && !s.origins[id].rayOnly, "City draw identity");
            ++cityRaster[id-e.packets.size()];
        }
    }
    size_t visibleRaster=0;
    for (size_t i=0;i<e.cityPackets.size();++i) {
        auto &p=e.cityPackets[i];
        visibleRaster+=!p.rayOnly && !p.cutout && !p.glassCandidate;
        ok(cityRaster[i]==unsigned(!p.rayOnly && !p.cutout && !p.glassCandidate && mask(p.material)==1),
           "City ray draw eligibility");
    }
    ok(s.cityRasterPackets==visibleRaster,"City raster selection count");
    ok(rayOnly == s.rayOnly && glass == s.glass && cut == s.cutouts &&
           checked.size() == s.referenced.count,
       "Origin counts");
    return n;
}
size_t probeCheck(GPU &gpu, const Catalog &c, const Evaluation &e, const Snapshot &s, bool nearest) {
    std::vector<Input> rays;
    std::vector<size_t> target;
    for (size_t i = 0; i < s.origins.size(); i += std::max<size_t>(1, s.origins.size() / 8)) {
        auto r = aim(source(c, e, i));
        rays.push_back(r);
        target.push_back(i);
        if (nearest) {
            r.v[7] = float(3u - unsigned(r.v[7]));
            rays.push_back(r);
            target.push_back(i);
        }
    }
    auto hits = gpu.trace(s, rays);
    size_t verified = 0;
    for (size_t k = 0; k < hits.size(); k++) {
        auto r = rays[k];
        auto h = hits[k];
        if (nearest && k % 2) {
            ok(h.t < 0, "Wrong source mask hit");
            continue;
        }
        ok(h.t > 0 && h.id < s.origins.size(), "Aimed ray missed valid TLAS geometry");
        auto f = source(c, e, h.id);
        ok((mask(f.sub.material) & unsigned(r.v[7])) && h.material == f.sub.material &&
               h.seed == f.seed && h.flags == f.flags && h.prim < f.sub.indexCount / 3,
           "GPU source identity");
        auto hit = tri(f, h.prim, r);
        ok(std::abs(hit.t - h.t) < .002 && hit.u >= -.03 && hit.v >= -.03 && hit.u + hit.v <= 1.03,
           "TLAS matrix, ID or primitive differs from world triangle");
        for (int coord = 0; coord < 2; coord++) {
            double uv = 0;
            for (int j = 0; j < 3; j++) {
                auto &v = f.m.vertices.at(f.m.indices.at(f.sub.firstIndex + h.prim * 3 + j));
                uv += v.uvThicknessRoughness[coord] * (j == 0   ? 1 - hit.u - hit.v
                                                       : j == 1 ? hit.u
                                                                : hit.v);
            }
            ok(std::abs(uv - (coord ? h.v : h.u)) < .03, "GPU material UV differs from source triangle");
        }
        if (nearest) {
            auto only = source(c, e, target[k]);
            double best = r.v[3];
            for (unsigned j = 0; j < only.sub.indexCount / 3; j++) {
                auto h = tri(only, j, r);
                if (h.t >= 1e-5 && h.u >= 0 && h.v >= 0 && h.u + h.v <= 1 && h.t < best)
                    best = h.t;
            }
            ok(std::abs(best - h.t) < .001,
               "Closest GPU intersection differs from double-precision CPU oracle");
        }
        verified++;
    }
    return verified;
}
#include "verify-alpha.inc"
} // namespace
int main(int argc, char **argv) {
    @autoreleasepool {
        try {
            ok(argc == 3 || argc == 4, "verify assets scratch [alpha]");
            fs::path w = argv[2];
            std::string why;
            auto loaded = Catalog::load(argv[1], why);
            ok(bool(loaded), why.c_str());
            auto cat = std::make_shared<Catalog>(std::move(*loaded));
            GPU gpu;
            gpu.d = MTLCreateSystemDefaultDevice();
            gpu.q = [gpu.d newCommandQueue];
            gpu.probe = gpu.pipeline(w / "probe.metallib", @"probe");
            auto atlas = Atlas::create(gpu.d, cat, why);
            ok(bool(atlas), why.c_str());
            auto eval = [&](int t, float iris) {
                FrameContext f{};
                f.sampleRate = 48000;
                f.samplePosition = 48000ll * t;
                f.motionScale = 1;
                f.moodIrisAngle = iris;
                Evaluation e;
                ok(evaluate(*cat, f, macfilm::filmCamera(f.samplePosition), e, why, {16.f / 9, true}),
                   why.c_str());
                return e;
            };
            auto snap = [&](const Evaluation &e) {
                auto s = atlas->prepare(e, why);
                ok(bool(s), why.c_str());
                packedCheck(*cat, e, *s);
                return s;
            };
            auto isolate = [&](const Evaluation &e, auto pred) {
                auto out = e;
                out.packets.clear();
                out.cityPackets.clear();
                for (auto &p : e.packets)
                    if (pred(p)) {
                        out.packets.push_back(p);
                        break;
                    }
                ok(out.packets.size() == 1, "No matching authored packet");
                return out;
            };
            std::set<unsigned> checkedGlass;
            for (int sec : {105, 175, 250, 48, 86, 275, 350}) {
                @autoreleasepool {
                    auto e = eval(sec, .5);
                    auto s = snap(e);
                    auto probes = probeCheck(gpu, *cat, e, *s, false);
                    printf("sample=%d instances=%zu distinctBLAS=%lu newBLAS=%u mask2=%u alpha=%u "
                           "rayOnly=%u geometryBytes=%zu usedBLASBytes=%zu cachedBLASBytes=%zu "
                           "TLASBytes=%zu validatedGPUHits=%zu\n",
                           sec, s->origins.size(), s->referenced.count, s->newlyBuilt, s->glass,
                           s->cutouts, s->rayOnly, s->sharedGeometryBytes, s->blasBytes,
                           s->cachedBlasBytes, s->tlasBytes, probes);
                    fflush(stdout);
                    for (auto &p : e.packets)
                        if (mask(p.material) == 2 && checkedGlass.insert(p.material).second) {
                            auto single = isolate(e, [&](auto &a) { return a.material == p.material; });
                            probeCheck(gpu, *cat, single, *snap(single), true);
                        }
                    if (sec == 250) {
                        auto broken = e;
                        broken.cityPackets.front().seed ^= 1;
                        ok(!atlas->prepare(broken, why), "Forged city seed accepted");
                        broken = e;
                        broken.cityPackets.front().world[5] = NAN;
                        ok(!atlas->prepare(broken, why), "Nonfinite city pose accepted");
                    }
                    if (sec == 48) {
                        FrameContext f{};
                        f.sampleRate = 48000;
                        f.samplePosition = 48000ll * sec;
                        f.moodIrisAngle = .5;
                        auto again =
                            atlas->prepare(f, macfilm::filmCamera(f.samplePosition), 16.f / 9, why);
                        ok(again && again->rayOnly == s->rayOnly &&
                               again->origins.size() == s->origins.size() && !again->newlyBuilt,
                           "Frame did not include all ray-only city placements");
                    }
                    if (sec == 250 || sec == 48) {
                        ok(s->rayOnly > 0, "Missing offscreen city packets");
                        auto sub = e;
                        sub.packets.clear();
                        sub.cityPackets.clear();
                        auto it = std::find_if(e.cityPackets.begin(), e.cityPackets.end(),
                                               [](auto &p) { return p.rayOnly; });
                        sub.cityPackets.push_back(*it);
                        probeCheck(gpu, *cat, sub, *snap(sub), true);
                    }
                }
            }
            printf("GPU-tested mask-2 source materials");
            for (auto m : checkedGlass)
                printf(" %u", m);
            puts("");
            auto a = isolate(eval(175, 0), [](auto &p) { return p.kit == 5 && p.part == 220; });
            auto b = isolate(eval(175, 1), [](auto &p) { return p.kit == 5 && p.part == 220; });
            ok(a.packets[0].world != b.packets[0].world, "Iris source pose unchanged");
            auto s0 = snap(a), s1 = snap(b);
            ok(s0->referenced[0] == s1->referenced[0] && s0->scene != s1->scene,
               "Animated BLAS not shared/TLAS not versioned");
            probeCheck(gpu, *cat, a, *s0, true);
            probeCheck(gpu, *cat, b, *s1, true);
            for (auto &e : {a, b}) {
                auto bad = e;
                bad.packets[0].world.reset();
                ok(!atlas->prepare(bad, why) && !why.empty(), "Missing transform accepted");
                bad = e;
                bad.packets[0].material ^= 1;
                ok(!atlas->prepare(bad, why), "Forged material accepted");
                bad = e;
                bad.packets[0].world.value().fill(0);
                ok(!atlas->prepare(bad, why), "Singular transform accepted");
            }
            auto empty = eval(298, .5);
            ok(empty.orbital && !atlas->prepare(empty, why), "Orbital returned stale TLAS");
            auto back = snap(a);
            ok(!back->newlyBuilt, "Seek rebuilt unchanged BLAS");
            probeCheck(gpu, *cat, a, *s0, true);
            probeCheck(gpu, *cat, a, *back, true);
            auto glass = isolate(eval(105, .5), [](auto &p) { return mask(p.material) == 2; });
            probeCheck(gpu, *cat, glass, *snap(glass), true);
            if (argc == 4) {
                for (unsigned mat : {29u, 36u}) {
                    auto e = isolate(eval(175, .5), [&](auto &p) {
                        return p.kit == 5 && p.part == 224 && p.material == mat && p.actor == 0;
                    });
                    auto s = snap(e);
                    alphaCheck(gpu, *s, w, mat);
                }
            }
            auto ray = aim(source(*cat, a, 0));
            atlas.reset();
            cat.reset();
            auto hits = gpu.trace(*s0, {ray});
            ok(hits[0].t > 0, "Prior snapshot lost dependent GPU resources");
            printf("PASS animated iris, masks, ray-only city, backward seek, invalid inputs and "
                   "detached snapshot\n");
            return 0;
        } catch (const std::exception &ex) {
            fprintf(stderr, "%s\n", ex.what());
            return 1;
        }
    }
}
