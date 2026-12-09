#include "Coordinator.hpp"
// Share the independently verified CPU triangle intersection and ray fixture helpers.
#define main previousRayAtlasVerifier
#include "../mac-film-ray-atlas/verify.mm"
#undef main
#include <atomic>
#include <chrono>
#include <thread>
namespace {
using A = Availability;
void derived(Demand &d) {
    mac::FilmSceneResult r;
    std::string why;
    mac::FilmSceneOptions o;
    o.width = 320;
    o.height = 180;
    ok(mac::buildFilmSceneConstants(d.frame, d.camera, o, r, why), why.c_str());
    d.scene = r.constants;
}
Demand at(int sec, uint64_t timeline = 11) {
    Demand d;
    d.timingValid = true;
    d.timeline = timeline;
    d.sceneRevision = 73;
    d.coverage = Coverage::EvaluatedCatalog;
    d.frame.samplePosition = 48000ll * sec;
    d.frame.presentationFrame = uint64_t(sec) * 60;
    d.frame.randomSeed = 444;
    d.camera = macfilm::filmCamera(d.frame.samplePosition);
    derived(d);
    return d;
}
void waitSem(dispatch_semaphore_t s) {
    ok(!dispatch_semaphore_wait(s, dispatch_time(DISPATCH_TIME_NOW, 15ll * NSEC_PER_SEC)),
       "Timeout on deterministic worker gate");
}
Result eventually(Coordinator &c, const Demand &d, A desired = A::Ready) {
    auto end = std::chrono::steady_clock::now() + std::chrono::seconds(30);
    for (;;) {
        auto r = c.prefetch(d);
        if (r.state == desired)
            return r;
        if (r.state != A::Busy && r.state != A::Pending)
            throw std::runtime_error(r.reason);
        ok(std::chrono::steady_clock::now() < end, "Timed out waiting for exact ray scene");
        std::this_thread::sleep_for(std::chrono::milliseconds(2));
    }
}
Result acquire(Coordinator &c, const Demand &d, id<MTLCommandBuffer> cb) {
    for (unsigned n = 0; n < 1000; n++) {
        auto r = c.acquireFor(d, cb);
        if (r.state != A::Busy)
            return r;
        std::this_thread::yield();
    }
    throw std::runtime_error("Mailbox remained busy");
}
void notReady(Coordinator &c, const Demand &d) {
    auto r = c.status(d);
    ok(!r.snapshot && r.state != A::Ready, "Mismatched or incomplete ray scene escaped");
}
struct Captured {
    id<MTLBuffer> in, hits, ambient;
    id<MTLComputePipelineState> probe, original;
    std::vector<Input> rays;
};
Captured encode(GPU &gpu, id<MTLCommandBuffer> cb, const Snapshot &s, const Catalog &cat,
                const Evaluation &e, fs::path libs) {
    Captured f{};
    f.probe = gpu.probe;
    auto &rays = f.rays;
    for (size_t i = 0; i < s.origins.size() && rays.size() < 32; i++)
        if (s.origins[i].mask == 1) {
            auto r = aim(source(cat, e, i));
            r.v[7] = 1;
            rays.push_back(r);
        }
    ok(rays.size() == 32, "Expected 32 source targets");
    while (rays.size() < 64)
        rays.push_back({{100000.f, 100000.f, 100000.f, 8.f, 0, 1, 0, 1}});
    f.in = [gpu.d newBufferWithBytes:rays.data()
                              length:rays.size() * sizeof(Input)
                             options:MTLResourceStorageModeShared];
    f.hits = [gpu.d newBufferWithLength:rays.size() * sizeof(Hit) options:MTLResourceStorageModeShared];
    auto en = [cb computeCommandEncoder];
    [en setComputePipelineState:gpu.probe];
    s.declareResidency(en);
    [en setAccelerationStructure:s.scene atBufferIndex:0];
    NSUInteger i = 0;
    for (id<MTLBuffer> b in
         @[ f.in, f.hits, s.sceneInstances, s.meshFirstIndices, s.indices, s.vertices ])
        [en setBuffer:b offset:0 atIndex:++i];
    [en dispatchThreads:MTLSizeMake(64, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
    [en endEncoding];
    if (!libs.empty()) {
        f.original = gpu.pipeline(libs / "CSAmbient.metallib", @"CSAmbient");
        NSDictionary *abi = [NSJSONSerialization
            JSONObjectWithData:[NSData dataWithContentsOfFile:@((libs / "slots.json").c_str())]
                       options:0
                         error:nullptr][@"CSAmbient"];
        auto slot = [&](NSString *k) {
            ok(abi[k] != nil, k.UTF8String);
            return [abi[k][1] unsignedIntegerValue];
        };
        f.ambient = [gpu.d newBufferWithLength:64 * 4 options:MTLResourceStorageModeShared];
        auto enc = [cb computeCommandEncoder];
        [enc setComputePipelineState:f.original];
        s.declareResidency(enc);
        [enc setAccelerationStructure:s.scene atBufferIndex:slot(@"scene")];
        [enc setBuffer:f.in offset:0 atIndex:slot(@"inputRays")];
        [enc setBuffer:f.ambient offset:0 atIndex:slot(@"observed")];
        [enc dispatchThreads:MTLSizeMake(64, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
        [enc endEncoding];
    }
    return f;
}
#include "../mac-film-ray-current/CurrentFixture.inc"
} // namespace
int main(int argc, char **argv) {
    @autoreleasepool {
        try {
            ok(argc == 2 || argc == 3, "verify scratch [ray library dir]");
            fs::path w = argv[1], libs = argc == 3 ? argv[2] : "";
            std::string why;
            auto readCat = [&](fs::path p) {
                auto c = Catalog::load(p, why);
                ok(c.has_value(), why.c_str());
                return std::make_shared<Catalog>(std::move(*c));
            };
            auto cat = readCat("assets");
            GPU gpu;
            gpu.d = MTLCreateSystemDefaultDevice();
            gpu.q = [gpu.d newCommandQueue];
            gpu.probe = gpu.pipeline(w / "probe.metallib", @"probe");
            if(std::getenv("BOO_TEST_CURRENT_TLAS")) { verifyCurrent(gpu,cat,libs);return 0; }
            auto coord = Coordinator::create(gpu.d, cat, 1, why);
            ok(bool(coord), why.c_str());
            auto first = at(105), old = at(175), next = at(250);
            notReady(*coord, first);
            coord->reset(first.timeline, first.sceneRevision);
            auto entered = dispatch_semaphore_create(0), resume = dispatch_semaphore_create(0);
            coord->testGate(entered, resume);
            waitSem(entered);
            for (unsigned i = 0; i < 512; i++) {
                auto d = first;
                d.frame.presentationFrame += i;
                auto r = coord->prefetch(d);
                ok(r.state == A::Pending, "Blocked worker leaked ready frame");
            }
            ok(coord->prefetch(first).state == A::Pending, "Latest candidate");
            notReady(*coord, next);
            dispatch_semaphore_signal(resume);
            eventually(*coord, first);
            for (int i = 0; i < 12; i++) {
                auto d = first;
                switch (i) {
                case 0:
                    d.frame.presentationFrame++;
                    break;
                case 1:
                    d.frame.samplePosition++;
                    derived(d);
                    break;
                case 2:
                    d.frame.randomSeed++;
                    break;
                case 3:
                    d.camera.eye[0] += .001f;
                    derived(d);
                    break;
                case 4:
                    d.camera.focusWeight += .001f;
                    derived(d);
                    break;
                case 5:
                    d.scene.jitter[1] = .125f;
                    break;
                case 6:
                    d.frame.moodIrisAngle += .001f;
                    break;
                case 7:
                    d.frame.qualityPreset = QualityPresetId::Lite;
                    derived(d);
                    break;
                case 8:
                    d.timeline++;
                    break;
                case 9:
                    d.sceneRevision++;
                    break;
                case 10:
                    d.frame.edition = Edition::Midnight;
                    derived(d);
                    break;
                case 11:
                    d.scene.interFlags ^= 1;
                    break;
                }
                notReady(*coord, d);
            }
            auto bad = first;
            bad.timingValid = false;
            ok(coord->prefetch(bad).state == A::Invalid, "Invalid timing accepted");
            bad = first;
            bad.frame.seeking = true;
            ok(coord->prefetch(bad).state == A::Invalid, "Seeking accepted");
            bad = first;
            bad.coverage = Coverage::FullFilm;
            ok(coord->prefetch(bad).state == A::MissingGeometry, "Full coverage falsely claimed");
            bad = first;
            bad.frame.physxGenre = 1;
            ok(coord->prefetch(bad).state == A::MissingGeometry, "Live bodies accepted");
            bad = first;
            bad.scene.eye[0] += .1f;
            ok(coord->prefetch(bad).state == A::Invalid, "Mismatched scene camera accepted");
            bad = at(298);
            ok(coord->prefetch(bad).state == A::MissingGeometry, "Orbital cue accepted");
            bad = first;
            bad.scene.sunScale = NAN;
            ok(coord->prefetch(bad).state == A::Invalid, "NaN shader input accepted");
            notReady(*coord, first); // observing invalid timing invalidated old generation
            eventually(*coord, first);
            eventually(*coord, old);
            ok(coord->status(first).state == A::Ready && coord->status(old).state == A::Ready,
               "Lookahead evicted current frame");
            // Hold GPU execution with a shared event and an unretained-reference command buffer.
            // The fixture owns its shader and I/O; only acquireFor retains the ray resources.
            Evaluation e;
            ok(evaluate(*cat, first.frame, first.camera, e, why, {first.scene.aspect, true}),
               why.c_str());
            id<MTLSharedEvent> event = [gpu.d newSharedEvent];
            auto cb = [gpu.q commandBufferWithUnretainedReferences];
            [cb encodeWaitForEvent:event value:1];
            auto r = acquire(*coord, first, cb);
            ok(r.snapshot && r.state == A::Ready, "No exact command lease");
            std::weak_ptr<const Snapshot> weak = r.snapshot;
            auto count = r.snapshot->origins.size();
            auto captured = encode(gpu, cb, *r.snapshot, *cat, e, libs);
            r.snapshot.reset();
            auto retry = [gpu.q commandBuffer];
            ok(acquire(*coord, first, retry).state == A::InFlightLimit, "Exceeded flight bound");
            [cb commit];
            ok(acquire(*coord, first, cb).state == A::Invalid,
               "Already committed command buffer accepted");
            coord->testGateNextPublication(entered, resume);
            auto changedOld = old;
            changedOld.frame.moodIrisAngle = .15f;
            coord->prefetch(changedOld);
            waitSem(entered);
            ok(coord->status(first).state == A::Ready, "Future build displaced current published frame");
            coord->reset(first.timeline, first.sceneRevision);
            notReady(*coord, first);
            notReady(*coord, old);
            coord->reset(12, first.sceneRevision);
            next.timeline = 12;
            ok(coord->prefetch(next).state == A::Pending, "Requeue after seek");
            dispatch_semaphore_signal(resume);
            eventually(*coord, next);
            notReady(*coord, old);
            auto stale = old;
            stale.timeline = 12;
            notReady(*coord, stale);
            ok(!weak.expired(), "In-flight scene dropped on seek");
            coord->testGate(entered, resume);
            waitSem(entered);
            coord.reset();
            ok(!weak.expired(), "In-flight scene dropped on coordinator destruction");
            dispatch_semaphore_signal(resume);
            event.signaledValue = 1;
            [cb waitUntilCompleted];
            ok(cb.status == MTLCommandBufferStatusCompleted, cb.error.localizedDescription.UTF8String);
            unsigned hits = 0;
            float maxError = 0;
            auto h = (Hit *)captured.hits.contents;
            for (unsigned i = 0; i < 64; i++) {
                auto &ray = captured.rays[i];
                if (i < 32) {
                    ok(h[i].t >= .008 && h[i].id < count, "Source target missed");
                    auto src = source(*cat, e, h[i].id);
                    auto triangle = tri(src, h[i].prim, ray);
                    ok(std::abs(triangle.t - h[i].t) < .001 && src.sub.material == h[i].material,
                       "Wrong retained source triangle/material");
                    hits++;
                } else
                    ok(h[i].t < 0, "Miss control hit");
                if (captured.ambient) {
                    auto f = ((float *)captured.ambient.contents)[i];
                    float expected = h[i].t > 0 ? 1.f - h[i].t / ray.v[3] : 0.f;
                    ok(std::isfinite(f) && ((f > 0) == (h[i].t > 0)),
                       "Original ray function hit disagreement");
                    maxError = std::max(maxError, std::abs(expected - f));
                }
            }
            ok(maxError < .00001, "Original ambient distance disagreement");
            auto limit = std::chrono::steady_clock::now() + std::chrono::seconds(5);
            while (!weak.expired() && std::chrono::steady_clock::now() < limit)
                std::this_thread::sleep_for(std::chrono::milliseconds(1));
            ok(weak.expired(), "Completed command retained snapshot");
            printf("%s: 512 superseded requests; 12 exact-identity mismatches; reset during "
                   "publication; GPU survives seek and coordinator destruction\n",
                   gpu.d.name.UTF8String);
            printf("105s source packet scene: %zu instances, %u geometry hits, %u controlled misses, "
                   "original ambient %s; max error %.8g\n",
                   count, hits, 64 - hits, captured.ambient ? "tested" : "skipped", maxError);
            cat.reset();
            auto missing = readCat(w / "missing");
            auto broken = Coordinator::create(gpu.d, missing, 1, why);
            broken->reset(11, 73);
            auto failed = eventually(*broken, old, A::Failed);
            ok(!failed.snapshot && failed.reason.find("Unresolved") != std::string::npos,
               "Missing baked actors did not cause fallback");
            auto another = at(86);
            eventually(*broken, another);
            auto credit = [gpu.q commandBuffer];
            auto good = acquire(*broken, another, credit);
            ok(good.snapshot != nullptr, "No recovery after failed build");
            good.snapshot.reset();
            [credit commit];
            [credit waitUntilCompleted];
            auto after = [gpu.q commandBuffer];
            ok(acquire(*broken, another, after).snapshot != nullptr,
               "Completed command did not return capacity");
            [after commit];
            [after waitUntilCompleted];
            @autoreleasepool {
                auto abandoned = [gpu.q commandBuffer];
                ok(acquire(*broken, another, abandoned).snapshot != nullptr, "Uncommitted credit setup");
            }
            auto afterDrop = [gpu.q commandBuffer];
            ok(acquire(*broken, another, afterDrop).snapshot != nullptr,
               "Abandoned uncommitted command retained capacity");
            [afterDrop commit];
            [afterDrop waitUntilCompleted];
            puts("PASS missing iris data rejected, Shanghai recovered; capacity returned after "
                 "completion and uncommitted command release");
            return 0;
        } catch (const std::exception &x) {
            fprintf(stderr, "%s\n", x.what());
            return 1;
        }
    }
}
