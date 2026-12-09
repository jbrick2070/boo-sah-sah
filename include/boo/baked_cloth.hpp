#pragma once

#include "boo/baked_physics.hpp"
#include "boo/bmesh.hpp"
#include <span>

namespace boo {

struct BakedClothLayout {
    uint32_t firstPart, ribbons, material;
    int gridU, gridV;
    std::array<float, 3> (*restPoint)(int ribbon, float u, float v);

    int gridNodes() const noexcept { return gridU * gridV; }
    int trackNodes() const noexcept { return int(ribbons) * gridNodes(); }
};

const BakedClothLayout& bannerClothLayout() noexcept;
const BakedClothLayout& canopyClothLayout() noexcept;

struct BakedClothSample {
    const BakedGridTrack* track;
    float time, scale;
};

BakedClothSample bannerClothSample(const BakedPhysics& physics, float time, float motion);
BakedClothSample canopyClothSample(const BakedPhysics& physics, float time, float motion, bool tensorSolo);

// One deformed vertex stream supplies positions, shading normals and tangents to
// both raster and ray tracing. The indices and the other vertex lanes stay
// in the authored mesh. Each player owns its sampling buffers.
class BakedClothPose {
public:
    bool prepare(const BakedClothLayout& layout, std::span<const BmeshVertex> vertices,
                 std::span<const BmeshSubmesh> submeshes, std::string& error);
    bool sample(BakedClothSample sample) noexcept;

    std::span<const BmeshVertex> vertices() const noexcept { return current_; }
    uint32_t firstVertex() const noexcept { return firstVertex_; }
    double restRms() const noexcept { return restRms_; }
    float keyRate() const noexcept { return keyRate_; }
    float widestOffset() const noexcept { return widestOffset_; }

private:
    struct Moving { uint32_t local, ribbon; float gu, gv; };
    BakedClothLayout layout_{};
    uint32_t firstVertex_ = 0;
    double restRms_ = 0;
    float keyRate_ = 0, widestOffset_ = 0;
    std::vector<BmeshVertex> rest_, current_;
    std::vector<Moving> moving_;
    std::vector<float> restNodes_, offsets_, deformedNodes_, restNormals_, deformedNormals_;

    void gridNormals(const std::vector<float>& nodes, std::vector<float>& normals) const noexcept;
};

} // namespace boo
