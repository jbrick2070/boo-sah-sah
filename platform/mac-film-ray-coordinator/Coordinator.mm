#include "Coordinator.hpp"
#include <atomic>
#include <bit>
#include <cmath>
#include <cstring>
#include <mutex>
#include <optional>
#include <utility>
namespace macfilm::rays {
using namespace boo;
namespace {
struct Key {
    uint64_t generation, timeline, sceneRevision, presentationFrame, seed, sample,editionToken;
    uint32_t rate, quality, edition, detail, motion, iris, shot, insert;
    bool paused, reduced;
    std::array<uint32_t, 10> lighting;
    std::array<uint32_t, 16> camera;
    std::array<uint32_t, 40> scene;
    bool operator==(const Key &) const = default;
};
struct Job {
    Key key;
    FrameContext frame;
    M1CameraState camera;
    float aspect;
};
struct Published {
    Key key;
    std::shared_ptr<const Snapshot> snapshot;
    std::string failure;
};
using Answer = std::shared_ptr<const Published>;
uint32_t bits(float f) { return std::bit_cast<uint32_t>(f); }
Result result(Availability s, const char *why = "") { return {s, {}, why}; }
struct Flights {
    std::atomic<unsigned> count{0};
    unsigned max;
};
struct Hold {
    std::shared_ptr<const Snapshot> snapshot;
    std::shared_ptr<Flights> flights;
    std::atomic<bool> released{false};
    void finish() {
        if (!released.exchange(true)) {
            snapshot.reset();
            flights->count.fetch_sub(1);
        }
    }
    ~Hold() { finish(); }
};
struct Shared {
    std::shared_ptr<const scene::Catalog> catalog;
    std::shared_ptr<const GeneratedGeometry> generated;
    id<MTLDevice> device;
    dispatch_queue_t queue;
    std::unique_ptr<Atlas> atlas; // worker only
    std::mutex mutex;
    std::optional<Job> pending, active;
    std::array<Answer, 2> published;
    std::atomic<bool> currentPipeline{false};
    uint64_t warmGeneration=0;
    std::shared_ptr<const Atlas> warm;
    bool scheduled = false;
    std::atomic<uint64_t> generation{1};
    std::atomic<bool> closed{false};
#ifdef BOO_RAY_COORDINATOR_TEST
    dispatch_semaphore_t entered = nil, resume = nil;
#endif
    // Neither the GPU build nor callback execution holds mutex.
};
bool processOne(const std::shared_ptr<Shared> &s) {
    @autoreleasepool {
        Job j;
        {
            std::lock_guard lock(s->mutex);
            if (s->closed.load() || !s->pending) {
                s->active.reset();
                s->scheduled = false;
                return false;
            }
            j = std::move(*s->pending);
            s->pending.reset();
            s->active = j;
        }
        if (j.key.generation != s->generation.load())
            return true;
        std::string error;
        std::shared_ptr<const Snapshot> snapshot;
        try {
            if (!s->atlas)
                s->atlas = Atlas::create(s->device, s->catalog, s->generated, error);
            if (s->atlas && !s->closed.load() && s->generation.load() == j.key.generation)
                snapshot = s->atlas->prepare(j.frame, j.camera, j.aspect, error);
            if (!snapshot && error.empty())
                error = "Ray scene unavailable";
        } catch (const std::exception &e) {
            error = e.what();
        }
        // Geometry tables and completed BLAS are the only cross-frame inputs.
        std::shared_ptr<const Atlas> warm;
        if(snapshot && s->currentPipeline.load()) {
            auto owner=s->atlas->completedGeometry();
            auto ptr=owner.get();auto q=s->queue;
            warm=std::shared_ptr<const Atlas>(ptr,[q,owner=std::move(owner)](const Atlas*) mutable {
                auto retiring=std::move(owner);dispatch_async(q,^{(void)retiring;});
            });
        }
        // Leases may be released by the renderer or by Metal completion. Schedule
        // the actual final snapshot release on the worker as well.
        if (snapshot) {
            auto q = s->queue;
            auto ptr = snapshot.get();
            auto owner = std::move(snapshot);
            snapshot = std::shared_ptr<const Snapshot>(
                ptr, [q, owner = std::move(owner)](const Snapshot *) mutable {
                    auto retire = std::move(owner);
                    dispatch_async(q, ^{
                      (void)retire;
                    });
                });
        }
        auto prepared =
            std::make_shared<Published>(Published{j.key, std::move(snapshot), std::move(error)});
#ifdef BOO_RAY_COORDINATOR_TEST
        dispatch_semaphore_t entered = nil, resume = nil;
        {
            std::lock_guard lock(s->mutex);
            entered = s->entered;
            resume = s->resume;
            s->entered = nil;
            s->resume = nil;
        }
        if (entered) {
            dispatch_semaphore_signal(entered);
            dispatch_semaphore_wait(resume, DISPATCH_TIME_FOREVER);
        }
#endif
        Answer replaced;
        {
            std::lock_guard lock(s->mutex);
            if(warm && !s->closed.load() && s->generation.load()==j.key.generation) {
                std::swap(warm,s->warm);s->warmGeneration=j.key.generation;
            }
            if (!s->closed.load() && s->generation.load() == j.key.generation && !s->pending) {
                replaced = std::move(s->published[1]);
                s->published[1] = std::move(s->published[0]);
                s->published[0] = std::move(prepared);
            }
            s->active.reset();
        } // expensive destruction happens outside the lock, on this worker
        return true;
    }
}
void drain(std::shared_ptr<Shared> s) {
    // Yield the serial worker between builds so retirement tasks cannot pile
    // up behind continuous prefetch traffic.
    if (processOne(s))
        dispatch_async(s->queue, ^{
          drain(s);
        });
}
struct Frozen {
    std::optional<Job> job;
    Availability state;
    const char *reason;
};
Frozen freeze(const Demand &in, uint64_t generation, uint64_t timeline, uint64_t revision,
              bool generated) {
    auto reject = [](Availability s, const char *msg) { return Frozen{std::nullopt, s, msg}; };
    auto &f = in.frame;
    auto &c = in.camera;
    auto &scene = in.scene;
    if (in.timeline != timeline || in.sceneRevision != revision)
        return reject(Availability::WrongTimeline, "Timeline or scene revision does not match");
    if (!in.timingValid || f.seeking || f.sampleRate != 48000 || f.samplePosition < 0 ||
        f.samplePosition >= 360LL * 48000 || f.playbackMode != PlaybackMode::FullFilm)
        return reject(Availability::Invalid, "No stable full-film sample");
    if (in.coverage !=
            (generated ? Coverage::CatalogWithGeneratedGeometry : Coverage::EvaluatedCatalog) ||
        in.needsDeformedTriangles || f.physxBodies || f.physxGenre || f.interactive.marbleCount || f.workout.birds || f.gpuWorkout)
        return reject(Availability::MissingGeometry,
                      "Requested content exceeds evaluated catalog coverage");
    if (isOrbitalCutaway(ShowVisualMode::FullFilm360s, f))
        return reject(Availability::MissingGeometry, "Orbital cue has no packet geometry");
    if (!std::isfinite(c.focusDistance) || !std::isfinite(c.focusWeight) ||
        !std::isfinite(c.rasterFocusDistance) || !std::isfinite(c.anamorphicWeight))
        return reject(Availability::Invalid, "Invalid camera lens controls");
    mac::FilmSceneResult base;
    std::string why;
    mac::FilmSceneOptions opts;
    opts.width = scene.width;
    opts.height = scene.height;
    opts.canonical = scene.canonical != 0;
    if (!mac::buildFilmSceneConstants(f, c, opts, base, why) ||
        memcmp(&base.constants, &scene, offsetof(mac::FilmSceneConstants, day)) != 0)
        return reject(Availability::Invalid,
                      "Scene projection, route, sample or viewport disagrees with the frame/camera");
    // Additional downstream lighting/ray flags and accumulation data are legal.
    // Preserve all 160 bytes in the key and reject nonfinite floating-point lanes.
    auto encoded = std::bit_cast<std::array<uint32_t, 40>>(scene);
    for (size_t i = 0; i < encoded.size(); ++i) {
        if ((i >= 16 && i <= 19) || i == 22 || i == 27 || i == 32 || i == 33)
            continue;
        if (!std::isfinite(std::bit_cast<float>(encoded[i])))
            return reject(Availability::Invalid, "Nonfinite scene constants");
    }
    Job j{};
    auto &k = j.key;
    k.generation = generation;
    k.timeline = timeline;
    k.sceneRevision = revision;k.editionToken=in.editionToken;
    if(bool(in.editionToken&1)!=(f.edition==Edition::Midnight))return reject(Availability::Invalid,"Edition token differs from frame");
    size_t lightIndex=0;
    for(float v:{f.moodIntensity,f.moodPaletteAccent,f.moodBloomStrength,f.moodCutAccent,f.audioEnvelope,
                 f.audioReactive.low,f.audioReactive.mid,f.audioReactive.high,f.audioReactive.beat,f.audioReactive.level}) {
        if(!std::isfinite(v)) return reject(Availability::Invalid,"Invalid ray lighting controls");
        k.lighting[lightIndex++]=bits(v);
    }
    k.presentationFrame = f.presentationFrame;
    k.seed = f.randomSeed;
    k.sample = f.samplePosition;
    k.rate = f.sampleRate;
    k.quality = uint32_t(f.qualityPreset);
    k.edition = uint32_t(f.edition);
    k.detail = f.effectsDetail;
    k.motion = bits(f.motionScale);
    k.iris = bits(f.moodIrisAngle);
    k.shot = c.shotIndex;
    k.insert = uint32_t(c.insert);
    k.paused = f.paused;
    k.reduced = f.reducedFlash;
    k.scene = encoded;
    size_t n = 0;
    for (const float *v : {c.eye, c.target, c.up})
        for (int i = 0; i < 3; i++)
            k.camera[n++] = bits(v[i]);
    for (float v : {c.fovYRadians, c.revealOpen01, c.emissivePulse, c.focusDistance, c.focusWeight,
                    c.rasterFocusDistance, c.anamorphicWeight})
        k.camera[n++] = bits(v);
    // Copy the frame by value and strip every borrowed pointer before queuing it.
    j.frame = f;
    j.frame.transientNoticeText = nullptr;
    j.frame.physxBodies = nullptr;
    j.camera = c;
    j.aspect = scene.aspect;
    return {j, Availability::Pending, ""};
}
} // namespace
struct Coordinator::Owner {
    std::shared_ptr<Shared> s;
    std::shared_ptr<Flights> flights;
    uint64_t timeline = 0, revision = 0;
    bool configured = false, timingLost = false;
    std::optional<Key> currentKey; // owner only, exact prime/encode handshake
    Frozen frozen(const Demand &d) {
        if (!configured)
            return {{}, Availability::WrongTimeline, "Reset the timeline before use"};
        return freeze(d, s->generation.load(), timeline, revision, bool(s->generated));
    }
    Result lookup(const Demand &d, id<MTLCommandBuffer> cb, bool acquire, bool enqueue, bool currentPrime=false) {
        if(currentPrime) currentKey.reset();
        if (configured && d.timeline == timeline && d.sceneRevision == revision) {
            if (!d.timingValid || d.frame.seeking) {
                if (!timingLost) {
                    s->generation.fetch_add(1);
                    timingLost = true;
                }
            } else
                timingLost = false;
        }
        auto j = frozen(d);
        if (!j.job)
            return result(j.state, j.reason);
        if(currentPrime) currentKey=j.job->key;
        if (acquire && (!cb || cb.device != s->device || cb.status != MTLCommandBufferStatusNotEnqueued))
            return result(Availability::Invalid,
                          "Supply an uncommitted command buffer from the same device");
        Answer a;
        std::shared_ptr<const Atlas> warm;
        bool schedule = false, waiting = false;
        {
            std::unique_lock lock(s->mutex, std::try_to_lock);
            if (!lock.owns_lock())
                return result(Availability::Busy, "Worker mailbox busy");
            const auto &key = j.job->key;
            for (auto &r : s->published)
                if (r && r->key == key) {
                    a = r;
                    break;
                }
            if((currentPrime || (acquire && currentKey && *currentKey==key)) && s->warmGeneration==key.generation) warm=s->warm;
            if (!a && !(currentPrime && warm)) {
                bool queued = s->pending && s->pending->key == key;
                bool building = s->active && s->active->key == key;
                if (enqueue && !queued) {
                    if (building)
                        s->pending.reset(); // restore priority to the in-progress request
                    else {
                        s->pending = *j.job;
                    }
                    if (!s->scheduled) {
                        s->scheduled = true;
                        schedule = true;
                    }
                }
                waiting = queued || building || enqueue;
            }
        }
        if (schedule) {
            auto state = s;
            dispatch_async(s->queue, ^{
              drain(state);
            });
        }
        std::shared_ptr<const Snapshot> snapshot;
        if(!a && !(acquire && warm))
            return result(Availability::Pending, warm?"Completed triangles available for current command":
                          waiting ? "Exact scene is being prepared" : "Exact scene has not been published");
        if(a && !a->snapshot) return {Availability::Failed,{},a->failure};
        if(!acquire) return result(Availability::Ready);
        if(flights->count.load()>=flights->max)
            return result(Availability::InFlightLimit,"Command-buffer retention limit reached");
        if(a) snapshot=a->snapshot;
        else {
            std::string reason;
            const auto &job=*j.job;
            snapshot=warm->encodeCurrent(job.frame,job.camera,job.aspect,cb,Coordinator::currentByteBudget,reason);
            if(!snapshot) {
                if(reason=="Current ray scene needs unbuilt triangles") {
                    lookup(d,nil,false,true); // worker fills only missing immutable geometry, no wait
                    return {Availability::Pending,{},reason};
                }
                return {reason=="Current scene evaluator busy" ? Availability::Busy : Availability::Failed,{},reason};
            }
        }
        auto hold = std::make_shared<Hold>();
        hold->snapshot = snapshot;
        hold->flights = flights;
        flights->count.fetch_add(1);
        [cb addCompletedHandler:^(id<MTLCommandBuffer>) {
          hold->finish();
        }];
        return {Availability::Ready, std::move(snapshot), {}};
    }
};
Coordinator::Coordinator(std::unique_ptr<Owner> p) : p_(std::move(p)) {}
std::unique_ptr<Coordinator> Coordinator::create(id<MTLDevice> device,
                                                 std::shared_ptr<const scene::Catalog> catalog,
                                                 unsigned max, std::string &error) {
    return create(device, std::move(catalog), {}, max, error);
}
std::unique_ptr<Coordinator> Coordinator::create(id<MTLDevice> device,
                                                 std::shared_ptr<const scene::Catalog> catalog,
                                                 std::shared_ptr<const GeneratedGeometry> generated,
                                                 unsigned max, std::string &error) {
    error.clear();
    if (!device.supportsRaytracing || !catalog || max == 0) {
        error = "Missing Metal ray capability, catalog, or command capacity";
        return {};
    }
    auto p = std::make_unique<Owner>();
    p->s = std::make_shared<Shared>();
    p->s->device = device;
    p->s->catalog = std::move(catalog);
    p->s->generated = std::move(generated);
    p->s->queue = dispatch_queue_create("boo.film.packet-rays", DISPATCH_QUEUE_SERIAL);
    p->flights = std::make_shared<Flights>();
    p->flights->max = max;
    return std::unique_ptr<Coordinator>(new Coordinator(std::move(p)));
}
void Coordinator::reset(uint64_t timeline, uint64_t revision) {
    p_->currentKey.reset();
    p_->timeline = timeline;
    p_->revision = revision;
    p_->configured = true;
    p_->timingLost = false;
    p_->s->generation.fetch_add(1);
}
Coordinator::~Coordinator() {
    auto s = std::move(p_->s);
    s->closed.store(true);
    s->generation.fetch_add(1);
    // Ensure expensive Metal/catalog releases happen on the worker even when idle.
    dispatch_async(s->queue, ^{
      s->atlas.reset();
      s->catalog.reset();
      std::array<Answer, 2> old;
      {
          std::lock_guard lock(s->mutex);
          old = std::move(s->published);
          s->pending.reset();
      }
    });
}
void Coordinator::enableCurrentPipeline() {p_->s->currentPipeline.store(true);}
Result Coordinator::primeCurrent(const Demand &d) {
    return p_->lookup(d,nil,false,true,p_->s->currentPipeline.load());
}
Result Coordinator::prefetch(const Demand &d) { return p_->lookup(d, nil, false, true); }
Result Coordinator::status(const Demand &d) { return p_->lookup(d, nil, false, false); }
Result Coordinator::acquireFor(const Demand &d, id<MTLCommandBuffer> cb) {
    return p_->lookup(d, cb, true, false);
}
#ifdef BOO_RAY_COORDINATOR_TEST
void Coordinator::testGateNextPublication(dispatch_semaphore_t e, dispatch_semaphore_t r) {
    std::lock_guard l(p_->s->mutex);
    p_->s->entered = e;
    p_->s->resume = r;
}
void Coordinator::testGate(dispatch_semaphore_t entered, dispatch_semaphore_t resume) {
    dispatch_async(p_->s->queue, ^{
      dispatch_semaphore_signal(entered);
      dispatch_semaphore_wait(resume, DISPATCH_TIME_FOREVER);
    });
}
#endif
} // namespace macfilm::rays
