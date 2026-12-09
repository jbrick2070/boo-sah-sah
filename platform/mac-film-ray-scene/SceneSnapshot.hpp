#pragma once
#include "boo/bmesh.hpp"
#include <cstdint>
#include <filesystem>
#include <string>
#include <vector>

namespace macfilm::rays {
struct alignas(16) Vertex { float x,y,z,w; };
struct Primitive { uint32_t actor,part,material; };
// Actor 0 = main orchid, 1/2 = planter orchids, 3 = cathedral.
struct Snapshot {
    std::vector<Vertex> vertices; // Three unindexed vertices per primitive, world space.
    std::vector<Primitive> primitives;
};
class SceneSource {
public:
    explicit SceneSource(const std::filesystem::path& assetRoot);
    // Only the graph's ordinary night-sky interval is modeled. Returns false
    // and clears output on invalid or unsupported times; never retains stale geometry.
    bool snapshot(float seconds, Snapshot& output, std::string& error) const;
private:
    boo::Bmesh orchid_, cathedral_;
};
}
