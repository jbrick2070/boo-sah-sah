#pragma once
#include "../mac-film-ray-coordinator/Coordinator.hpp"
#include "../mac-film-original-path/PathSampling.hpp"
namespace macfilm::rays {
// Resource tables are owned by the original raster material renderer. Each
// invocation can substitute the graph's tensor texture. Keep the shader inputs
// and attachments alive through command completion as for any Metal encoder.
struct Materials {
    NSDictionary<NSString *, id<MTLTexture>> *textures = nil;
    NSDictionary<NSString *, id<MTLSamplerState>> *samplers = nil;
    id<MTLBuffer> verified = nil, cityLights = nil, cityLightCells = nil;
};
// Private renderable shader-read slots 2...5. Caller supplies the matching private
// HDR base in slot 0. The split bit must be present in the exact prepared demand.
struct SplitGuides {
    id<MTLTexture> normalRoughness=nil,diffuse=nil,specular=nil,modulationDepth=nil;
};
struct OverlayResult {
    bool encoded = false;
    size_t draws = 0, instances = 0;
    Availability state = Availability::Invalid;
    std::string reason;
    id<MTLBuffer> pathEvidence = nil;
    size_t cityDraws = 0, cityInstances = 0, currentBuildBytes=0;
};
// This pass requires an already-encoded opaque fallback on the same command,
// with its same-frame D32 stored. It loads and writes HDR only on equal depth.
// All checks and resource acquisition precede encoder creation.
class RayOverlay {
    struct Impl;
    std::unique_ptr<Impl> p_;
    explicit RayOverlay(std::unique_ptr<Impl>);

  public:
    ~RayOverlay();
    static std::unique_ptr<RayOverlay> create(id<MTLDevice>, const std::filesystem::path &raster,
                                              const std::filesystem::path &ray, std::string &);
    bool enableSplit(std::string &reason);
    OverlayResult encode(Coordinator &, const Demand &, id<MTLCommandBuffer>, id<MTLTexture> hdr,
                         id<MTLTexture> storedDepth, const Materials &,
                         id<MTLTexture> tensorOverride = nil, const macfilm::path::Sampling &sampling = {},
                         const SplitGuides *split = nullptr, size_t expectedCityRasterPackets = 0);
};
} // namespace macfilm::rays
