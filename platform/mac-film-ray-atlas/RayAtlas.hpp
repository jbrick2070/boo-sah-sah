#pragma once
#import <Metal/Metal.h>
#include "../mac-scene-evaluator/ScenePackets.hpp"
#include <memory>
namespace macfilm::rays {
struct Origin {
    bool city, rayOnly;
    uint32_t mesh, submesh, actorOrPlacement, mask;
};
struct Snapshot {
    // Immutable after publication; retain the snapshot through GPU completion.
    id<MTLAccelerationStructure> scene = nil;
    NSArray<id<MTLAccelerationStructure>> *referenced = nil;
    id<MTLBuffer> vertices = nil, indices = nil, meshFirstIndices = nil, sceneInstances = nil;
    std::vector<Origin> origins;
    uint32_t newlyBuilt = 0, cutouts = 0, glass = 0, rayOnly = 0;
    size_t blasBytes = 0, cachedBlasBytes = 0, tlasBytes = 0, sharedGeometryBytes = 0;
    void declareResidency(id<MTLComputeCommandEncoder>) const;
    void declareResidency(id<MTLRenderCommandEncoder>) const;
};
// Use from one preparation worker. Preparing a snapshot waits for GPU builds.
// Unsuccessful/empty evaluations return null, even after a successful frame.
class Atlas {
    struct Impl;
    std::unique_ptr<Impl> p_;
    explicit Atlas(std::unique_ptr<Impl>);

  public:
    ~Atlas();
    static std::unique_ptr<Atlas> create(id<MTLDevice>, std::shared_ptr<const boo::scene::Catalog>,
                                         std::string &);
    std::shared_ptr<const Snapshot> prepare(const boo::scene::Evaluation &, std::string &);
    // Ensures the city's offscreen ray-only selection uses the caller's camera.
    std::shared_ptr<const Snapshot> prepare(const boo::FrameContext &, const boo::M1CameraState &,
                                            float aspect, std::string &);
};
} // namespace macfilm::rays
