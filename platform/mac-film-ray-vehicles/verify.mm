#include "Vehicles.hpp"
#include "../mac-film-ray-coordinator/Coordinator.hpp"
#define main earlierAtlasVerification
#include "../mac-film-ray-atlas/verify.mm"
#undef main
#include <map>
#include <thread>
#include <tuple>
namespace boo {
void sourceTransformReference(uint32_t, uint32_t, const FrameContext &, float, const BakedPhysics &,
                              float *, bool);
bool sourceSelectionReference(uint32_t, uint32_t, float);
} // namespace boo
namespace {
using namespace boo;
using ID = std::tuple<unsigned, unsigned, unsigned>;
struct State {
    FrameContext frame;
    M1CameraState camera;
    Evaluation eval;
    std::vector<Packet> gen;
};
State state(const Catalog &cat, const GeneratedGeometry &g, int64_t sample, float motion = 1,
            bool reduced = false) {
    State s{};
    s.frame.samplePosition = sample;
    s.frame.motionScale = motion;
    s.frame.reducedFlash = reduced;
    s.camera = macfilm::filmCamera(sample);
    std::string why;
    ok(evaluate(cat, s.frame, s.camera, s.eval, why, {16.f / 9, true}), why.c_str());
    ok(g.packets(s.frame, s.eval, s.gen, why), why.c_str());
    return s;
}
Src original(const GeneratedGeometry &lib, const Packet &p) {
    auto &m = lib.meshes().at(p.mesh).data;
    return {m, m.submeshes.at(p.submesh), p.world.value(), p.part, 0};
}
void reference(const GeneratedGeometry &lib, const State &s, bool corridors) {
    auto &e = s.eval;
    auto &f = s.frame;
    float time = float(double(f.samplePosition) / 48000);
    bool river = time >= 82 && time < 90, orbital = time >= 295 && time < 301;
    std::map<ID, int> expected, actual;
    for (unsigned i = 0; i < lib.meshes().size(); i++) {
        auto &m = lib.meshes()[i];
        for (unsigned j = 0; j < m.data.submeshes.size(); j++) {
            auto sub = m.data.submeshes[j];
            bool active =
                !orbital && (river ? m.kit == 0 : sourceSelectionReference(m.kit, sub.part, time));
            if (!active)
                continue;
            expected[{i, j, 0}]++;
            if (m.kit == 2 && sub.part == kSkyPlane)
                expected[{i, j, 1}]++;
            if (corridors && sub.part == kSkyPlane &&
                ((river && m.kit == 0) || (!river && time >= 301 && time < 331 && m.kit == 2)))
                expected[{i, j, 10}]++;
        }
    }
    BakedPhysics noBakes;
    for (auto &p : s.gen) {
        actual[{p.mesh, p.submesh, p.actor}]++;
        auto src = original(lib, p);
        ok(src.sub.part == p.part && src.sub.material == p.material &&
               p.indexCount == src.sub.indexCount,
           "Source packet metadata");
        float ref[12];
        if (p.actor == 10) {
            float motion = boo::cityFlightMotion(f.reducedFlash, f.motionScale);
            auto pose = river ? shanghaiCorridorJetPose(e.sceneTime, motion)
                              : taipeiSongshanJetPose(time, motion);
            writeModelTransform(ref, pose.center.data(), pose.yaw, pose.pitch, pose.roll, pose.scale);
        } else
            sourceTransformReference(p.kit, p.part, f, e.sceneTime, noBakes, ref, p.actor == 1);
        ok(memcmp(ref, p.world->data(), 48) == 0,
           "Generated affine matrix differs from full Windows transform");
    }
    ok(actual == expected, "Missing or duplicated Windows actor/submesh");
}
void geometry(const Snapshot &s, const Catalog &c, const GeneratedGeometry &lib, const State &state) {
    auto begin = state.eval.packets.size() + state.eval.cityPackets.size();
    ok(s.origins.size() == begin + state.gen.size(), "Merge discarded base or generated packets");
    auto ins = (InstanceData *)s.sceneInstances.contents;
    auto first = (uint32_t *)s.meshFirstIndices.contents;
    auto ix = (uint32_t *)s.indices.contents;
    auto vb = (BmeshVertex *)s.vertices.contents;
    std::set<uint32_t> checked;
    for (size_t i = 0; i < state.gen.size(); i++) {
        const auto &p = state.gen[i];
        const auto &id = s.origins.at(begin + i);
        auto src = original(lib, p);
        auto a = ins[begin + i];
        ok(id.generated && !id.city && !id.rayOnly && id.mesh == p.mesh && id.submesh == p.submesh &&
               id.actorOrPlacement == p.actor && id.mask == mask(p.material),
           "Origin or mask");
        ok(a.flags == p.part && a.materialSlice == p.material && a.buildingSeed == 0 &&
               !memcmp(a.world, src.world.data(), 48),
           "Shader instance differs from generated source");
        if (checked.insert(a.meshId).second) {
            auto offset = first[a.meshId];
            for (unsigned j = 0; j < p.indexCount; j++)
                ok(!memcmp(vb + ix[offset + j],
                           &src.m.vertices.at(src.m.indices.at(src.sub.firstIndex + j)),
                           sizeof(BmeshVertex)),
                   "Atlas lost generated BMESH vertex");
        }
    }
    for (size_t i = 0; i < begin; i++) {
        auto f = source(c, state.eval, i);
        ok(!s.origins[i].generated && ins[i].flags == f.flags && ins[i].materialSlice == f.sub.material,
           "Base scene identity changed");
    }
}
void single(GPU &gpu, Atlas &a, const GeneratedGeometry &lib, const State &s, const Packet &p) {
    Evaluation empty = s.eval;
    empty.packets.clear();
    empty.cityPackets.clear();
    std::string why;
    auto snap = a.prepare(empty, {p}, why);
    ok(bool(snap), why.c_str());
    auto src = original(lib, p);
    auto r = aim(src), wrong = r;
    wrong.v[7] = 3 - r.v[7];
    auto hits = gpu.trace(*snap, {r, wrong});
    auto h = hits[0];
    ok(h.id == 0 && h.material == p.material && h.flags == p.part && h.t > 0 && hits[1].t < 0,
       "Isolated source geometry/mask mismatch");
    double closest = r.v[3];
    for (unsigned i = 0; i < p.indexCount / 3; i++) {
        auto q = tri(src, i, r);
        if (q.t >= 1e-5 && q.u >= 0 && q.v >= 0 && q.u + q.v <= 1 && q.t < closest)
            closest = q.t;
    }
    ok(std::abs(closest - h.t) < .0005, "Isolated nearest distance disagrees with CPU");
}
void mergedRays(GPU &gpu, const Snapshot &snap, const Catalog &cat, const GeneratedGeometry &lib,
                const State &s) {
    const size_t base = s.eval.packets.size() + s.eval.cityPackets.size();
    if (s.gen.empty()) {
        ok(snap.origins.size() == base, "Inactive generated content leaked");
        return;
    }
    std::vector<Input> rays;
    for (auto &p : s.gen)
        rays.push_back(aim(original(lib, p)));
    auto hits = gpu.trace(snap, rays);
    size_t generated = 0;
    for (size_t i = 0; i < hits.size(); i++) {
        auto h = hits[i];
        ok(h.id < snap.origins.size() && h.t > 0, "Merged ray missed valid geometry");
        auto src = h.id >= base ? original(lib, s.gen.at(h.id - base)) : source(cat, s.eval, h.id);
        auto q = tri(src, h.prim, rays[i]);
        ok(std::abs(q.t - h.t) < .001 && h.material == src.sub.material && h.flags == src.flags,
           "Merged TLAS source hit mismatch");
        generated += (h.id >= base);
    }
    ok(generated > 0, "No ray hit generated geometry in merged scene");
}
void originalAmbient(GPU &gpu, fs::path libs, const Snapshot &snap, const GeneratedGeometry &lib,
                     const State &s) {
    std::vector<Input> rays;
    for (auto &p : s.gen)
        if (mask(p.material) == 1) {
            auto r = aim(original(lib, p));
            r.v[7] = 1;
            rays.push_back(r);
            if (rays.size() == 32)
                break;
        }
    ok(!rays.empty(), "Expected generated targets");
    while (rays.size() < 64)
        rays.push_back({{1e5f, 1e5f, 1e5f, 1, 0, 1, 0, 1}});
    auto in = [gpu.d newBufferWithBytes:rays.data()
                                 length:rays.size() * sizeof(Input)
                                options:MTLResourceStorageModeShared],
         out = [gpu.d newBufferWithLength:256 options:MTLResourceStorageModeShared];
    auto ps = gpu.pipeline(libs / "CSAmbient.metallib", @"CSAmbient");
    NSDictionary *abi = [NSJSONSerialization
        JSONObjectWithData:[NSData dataWithContentsOfFile:@((libs / "slots.json").c_str())]
                   options:0
                     error:nullptr][@"CSAmbient"];
    auto slot = [&](NSString *k) {
        ok(abi[k] != nil, k.UTF8String);
        return [abi[k][1] unsignedIntegerValue];
    };
    auto cb = [gpu.q commandBuffer];
    auto en = [cb computeCommandEncoder];
    [en setComputePipelineState:ps];
    snap.declareResidency(en);
    [en setAccelerationStructure:snap.scene atBufferIndex:slot(@"scene")];
    [en setBuffer:in offset:0 atIndex:slot(@"inputRays")];
    [en setBuffer:out offset:0 atIndex:slot(@"observed")];
    gpu.end(en, cb, 64);
    auto hit = gpu.trace(snap, rays);
    size_t nh = 0;
    float maximum = 0;
    for (size_t i = 0; i < hit.size(); i++) {
        float expected = hit[i].t < 0 ? 0 : 1.f - hit[i].t / rays[i].v[3],
              actual = ((float *)out.contents)[i];
        ok(std::isfinite(actual) && (expected > 0) == (actual > 0),
           "Original generated ray hit disagreement");
        maximum = std::max(maximum, std::abs(actual - expected));
        nh += actual > 0;
    }
    ok(nh && maximum < .00001f, "Original ambient result outside tolerance");
    printf("Original ambient shader on combined TLAS: %zu hits/%zu misses, max distance-weight "
           "error %.8g\n",
           nh, 64 - nh, maximum);
}
} // namespace
#ifndef BOO_VEHICLE_TEST_LIBRARY
int main(int argc, char **argv) {
    @autoreleasepool {
        try {
            ok(argc == 2 || argc == 3, "verify scratch [ray shader directory]");
            fs::path tmp = argv[1];
            std::string why;
            GPU gpu;
            gpu.d = MTLCreateSystemDefaultDevice();
            gpu.q = [gpu.d newCommandQueue];
            gpu.probe = gpu.pipeline(tmp / "probe.metallib", @"probe");
            auto loaded = Catalog::load("assets", why);
            ok(bool(loaded), why.c_str());
            auto cat = std::make_shared<Catalog>(std::move(*loaded));
            auto v = makeFilmVehicles("en-US", true, why);
            ok(bool(v), why.c_str());
            auto noJet = makeFilmVehicles("en-US", false, why);
            ok(bool(noJet), why.c_str());
            auto local = makeFilmVehicles("zh-TW", true, why);
            ok(bool(local), why.c_str());
            auto &eng = v->meshes().back().data;
            auto &zh = local->meshes().back().data;
            ok(eng.vertices.size() != zh.vertices.size() ||
                   memcmp(eng.vertices.data(), zh.vertices.data(),
                          eng.vertices.size() * sizeof(BmeshVertex)) != 0,
               "Blimp sign localization did not change geometry");
            local.reset();
            auto atlas = Atlas::create(gpu.d, cat, v, why);
            ok(bool(atlas), why.c_str());
            size_t np = 0, ns = 0;
            std::set<std::tuple<unsigned, unsigned, unsigned>> tested;
            std::map<uint32_t, std::array<float, 12>> firstPose;
            size_t moving = 0;
            for (int sec : {30, 48, 86, 105, 175, 210, 250, 280, 310, 350}) {
                @autoreleasepool {
                    auto s = state(*cat, *v, 48000ll * sec);
                    reference(*v, s, true);
                    auto snap = atlas->prepare(s.frame, s.camera, 16.f / 9, why);
                    ok(bool(snap), why.c_str());
                    geometry(*snap, *cat, *v, s);
                    mergedRays(gpu, *snap, *cat, *v, s);
                    std::set<unsigned> parts;
                    size_t tris = 0;
                    for (auto &p : s.gen) {
                        parts.insert(p.part);
                        tris += p.indexCount / 3;
                        auto id = std::tuple{p.part, p.material, p.actor};
                        if (tested.insert(id).second) {
                            single(gpu, *atlas, *v, s, p);
                            ns++;
                        }
                        np++;
                    }
                    printf("t=%d base=%zu generated=%zu instancedTriangles=%zu generatedParts=", sec,
                           s.eval.packets.size() + s.eval.cityPackets.size(), s.gen.size(), tris);
                    for (auto part : parts)
                        printf("%u,", part);
                    printf(" combined=%zu atlasBytes=%zu\n", snap->origins.size(),
                           snap->sharedGeometryBytes);
                    fflush(stdout);
                    if (sec == 86 && argc == 3) {
                        GPU ambient = gpu;
                        ambient.probe = gpu.pipeline(tmp / "ambient.metallib", @"probe");
                        originalAmbient(ambient, argv[2], *snap, *v, s);
                    }
                    if (sec == 86 || sec == 310) {
                        auto off = state(*cat, *noJet, 48000ll * sec);
                        reference(*noJet, off, false);
                        ok(off.gen.size() < s.gen.size(), "Corridor switch ineffective");
                    }
                    if (sec == 86) {
                        auto changed = state(*cat, *v, 48000ll * sec + 800, .2f, true);
                        reference(*v, changed, true);
                        for (auto &p : s.gen)
                            if (p.part >= 184 && p.part <= 186)
                                firstPose[p.part] = *p.world;
                        for (auto &p : changed.gen)
                            if (firstPose.contains(p.part) && *p.world != firstPose[p.part]) {
                                single(gpu, *atlas, *v, changed, p);
                                firstPose.erase(p.part);
                                moving++;
                            }
                        ok(moving == 3, "Expected cabin and both rotors to move");
                    }
                    if (sec == 105) {
                        ok(!atlas->prepare(s.eval, why), "Provider silently omitted");
                        auto bad = s.gen;
                        bad.front().material++;
                        ok(!atlas->prepare(s.eval, bad, why), "Bad generated packet accepted");
                    }
                }
            }
            for (int sec : {0, 45, 82, 90, 100, 150, 195, 245, 275, 295, 301, 331, 359})
                for (int offset : {-1, 0})
                    if (sec || offset == 0) {
                        auto s = state(*cat, *v, 48000ll * sec + offset, .3f, true);
                        reference(*v, s, true);
                        if (s.eval.orbital)
                            ok(s.gen.empty(), "Orbital generated instances leaked");
                    }
            for (int64_t t : {16104000ll - 1, 16104000ll}) {
                auto s = state(*cat, *v, t);
                reference(*v, s, true);
            }
            auto s = state(*cat, *v, 86 * 48000);
            auto mixed = state(*cat, *v, 105 * 48000);
            std::vector<Packet> discard;
            ok(!v->packets(mixed.frame, s.eval, discard, why), "Mixed time accepted");
            auto back = atlas->prepare(s.frame, s.camera, 16.f / 9, why);
            ok(back && !back->newlyBuilt, "Backward seek failed to reuse existing vehicle BLAS");
            geometry(*back, *cat, *v, s);
            mergedRays(gpu, *back, *cat, *v, s);
            back.reset();
            atlas.reset();
            auto coord = Coordinator::create(gpu.d, cat, v, 1, why);
            ok(bool(coord), why.c_str());
            Demand d;
            d.timingValid = true;
            d.timeline = 1;
            d.sceneRevision = 1;
            d.coverage = Coverage::CatalogWithGeneratedGeometry;
            d.frame = s.frame;
            d.camera = s.camera;
            mac::FilmSceneOptions opts;
            opts.width = 320;
            opts.height = 180;
            mac::FilmSceneResult scene;
            ok(mac::buildFilmSceneConstants(d.frame, d.camera, opts, scene, why), why.c_str());
            d.scene = scene.constants;
            coord->reset(1, 1);
            auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(30);
            while (true) {
                auto r = coord->prefetch(d);
                if (r.state == Availability::Ready)
                    break;
                ok((r.state == Availability::Pending || r.state == Availability::Busy) &&
                       std::chrono::steady_clock::now() < deadline,
                   r.reason.c_str());
                std::this_thread::sleep_for(std::chrono::milliseconds(2));
            }
            auto cb = [gpu.q commandBuffer];
            auto acquired = coord->acquireFor(d, cb);
            ok(acquired.snapshot != nullptr, "No generated scene lease");
            geometry(*acquired.snapshot, *cat, *v, s);
            [cb commit];
            [cb waitUntilCompleted];
            d.coverage = Coverage::EvaluatedCatalog;
            ok(coord->status(d).state == Availability::MissingGeometry, "Wrong coverage accepted");
            printf("PASS %zu sampled generated packets, %zu isolated part/material/actor combinations, "
                   "English and Chinese blimps, source matrices and ray masks, backward seek and "
                   "coordinator coverage\n",
                   np, ns);
            return 0;
        } catch (const std::exception &ex) {
            fprintf(stderr, "%s\n", ex.what());
            return 1;
        }
    }
}

#endif
