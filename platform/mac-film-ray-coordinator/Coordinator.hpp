#pragma once
#include "../mac-film-ray-atlas/RayAtlas.hpp"
#include "../mac-film-scene-constants/FilmSceneConstants.hpp"

namespace macfilm::rays {
// FullFilm is the safe default: the partial packet catalog cannot certify it.
enum class Coverage { FullFilm, EvaluatedCatalog, CatalogWithGeneratedGeometry };
struct Demand {
    Coverage coverage = Coverage::FullFilm;
    uint64_t timeline = 0, sceneRevision = 0;
    bool timingValid = false;
    boo::FrameContext frame{};
    boo::M1CameraState camera{};
    boo::mac::FilmSceneConstants scene{};
};
enum class Availability {
    Pending,
    Ready,
    WrongTimeline,
    MissingGeometry,
    Invalid,
    Busy,
    Failed,
    InFlightLimit
};
struct Result {
    Availability state;
    // Present only after acquireFor has arranged retention through command completion.
    std::shared_ptr<const Snapshot> snapshot;
    std::string reason;
};
class Coordinator {
    struct Owner;
    std::unique_ptr<Owner> p_;
    explicit Coordinator(std::unique_ptr<Owner>);

  public:
    // One caller/owner thread. Catalog is immutable and shared. All atlas/AS
    // construction and explicit atlas teardown are scheduled on a serial worker.
    static std::unique_ptr<Coordinator> create(id<MTLDevice>, std::shared_ptr<const boo::scene::Catalog>,
                                               unsigned maxInFlight, std::string &error);
    static std::unique_ptr<Coordinator> create(id<MTLDevice>, std::shared_ptr<const boo::scene::Catalog>,
                                               std::shared_ptr<const GeneratedGeometry>,
                                               unsigned maxInFlight, std::string &error);
    ~Coordinator();
    // Call at every seek, invalidation, asset/scene revision or timeline change.
    // Calling again with identical values still invalidates old work.
    void reset(uint64_t timeline, uint64_t sceneRevision);
    Result prefetch(const Demand &); // bounded latest-wins queue; try again on Busy
    Result status(const Demand &);   // never queues or waits
    Result acquireFor(const Demand &, id<MTLCommandBuffer> uncommitted);
#ifdef BOO_RAY_COORDINATOR_TEST
    void testGateNextPublication(dispatch_semaphore_t entered, dispatch_semaphore_t resume);
    void testGate(dispatch_semaphore_t entered, dispatch_semaphore_t resume);
#endif
};
} // namespace macfilm::rays
