#pragma once
#import <Metal/Metal.h>
#include "../mac-scene-evaluator/ScenePackets.hpp"
#include <memory>
namespace macfilm::rays {
struct Origin {
    bool city, rayOnly;
    uint32_t mesh, submesh, actorOrPlacement, mask;
    bool generated = false; // mesh indexes the immutable generated geometry provider
};
struct OpaqueDraw {
    uint32_t firstInstance, instanceCount, indexCount;
};
struct Snapshot {
    // Immutable after publication; retain the snapshot through GPU completion.
    id<MTLAccelerationStructure> scene = nil;
    NSArray<id<MTLAccelerationStructure>> *referenced = nil;
    id<MTLBuffer> vertices = nil, indices = nil, meshFirstIndices = nil, sceneInstances = nil;
    std::vector<Origin> origins;
    // Visible authored packets whose source geometry is opaque for both raster
    // and ray purposes. firstInstance is also the TLAS user ID and never compacted.
    std::vector<OpaqueDraw> authoredOpaque;
    // Eligible visible city packets retain their exact sparse TLAS instance IDs.
    std::vector<OpaqueDraw> cityOpaque;
    uint32_t cityRasterPackets = 0;
    uint32_t newlyBuilt = 0, cutouts = 0, glass = 0, rayOnly = 0;
    size_t blasBytes = 0, cachedBlasBytes = 0, tlasBytes = 0, sharedGeometryBytes = 0;
    // Present only for a freshly encoded same-command TLAS; retained through shading.
    id<MTLBuffer> buildDescriptors=nil, buildScratch=nil;
    size_t currentBuildBytes=0;
    void declareResidency(id<MTLComputeCommandEncoder>) const;
    void declareResidency(id<MTLRenderCommandEncoder>) const;
};
// Optional independent source of rigid geometry. Its mesh table must be immutable
// for the atlas lifetime. Packet mesh/submesh indices are local to this table.
class GeneratedGeometry {
  public:
    virtual ~GeneratedGeometry() = default;
    virtual const std::vector<boo::scene::Mesh> &meshes() const noexcept = 0;
    virtual bool packets(const boo::FrameContext &, const boo::scene::Evaluation &,
                         std::vector<boo::scene::Packet> &, std::string &) const = 0;
    // Camera-aware providers can reproduce source frustum selection. Existing
    // providers continue to use their frame-only implementation.
    virtual bool packets(const boo::FrameContext &frame, const boo::scene::Evaluation &evaluation,
                         const boo::M1CameraState &, float, std::vector<boo::scene::Packet> &out,
                         std::string &error) const { return packets(frame,evaluation,out,error); }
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
    static std::unique_ptr<Atlas> create(id<MTLDevice>, std::shared_ptr<const boo::scene::Catalog>,
                                         std::shared_ptr<const GeneratedGeometry>, std::string &);
    // Worker-only publication of immutable geometry and completed BLAS handles.
    // Contains no per-frame TLAS, transforms, draw lists, camera or Scene bytes.
    std::shared_ptr<const Atlas> completedGeometry() const;
    // Render owner only. Fresh evaluation and TLAS encoding, never submit/wait or build a BLAS.
    std::shared_ptr<const Snapshot> encodeCurrent(const boo::FrameContext &,const boo::M1CameraState &,
                    float aspect,id<MTLCommandBuffer>,size_t byteBudget,std::string &) const;
    // Evaluation-only callers must explicitly supply generated packets if the
    // atlas has a provider. A frame request evaluates the provider itself.
    std::shared_ptr<const Snapshot> prepare(const boo::scene::Evaluation &, std::string &);
    std::shared_ptr<const Snapshot> prepare(const boo::scene::Evaluation &,
                                            const std::vector<boo::scene::Packet> &generated,
                                            std::string &);
    // Ensures the city's offscreen ray-only selection uses the caller's camera.
    std::shared_ptr<const Snapshot> prepare(const boo::FrameContext &, const boo::M1CameraState &,
                                            float aspect, std::string &);
};
} // namespace macfilm::rays
