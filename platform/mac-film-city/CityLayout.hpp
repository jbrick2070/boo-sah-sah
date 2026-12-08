#pragma once
#include "boo/city_modules.hpp"
#include "boo/m1_scene.hpp"
#include <array>
#include <cstdint>
#include <filesystem>
#include <string>
#include <vector>

namespace macfilm::city {
struct Chunk {
    uint32_t kit=0;
    std::array<float,3> center{};
    float radius=0;
    std::vector<uint32_t> placements;
};
struct Selected {
    uint32_t placement=0, module=0, lod=0;
    std::array<float,3> detailScale{};
    bool rayOnly=false;
};
struct Draw {
    uint32_t placement=0, module=0, submesh=0;
    std::array<float,12> rows{};
    bool rayOnly=false;
};
struct Scene {
    // The original generator removes converted blocks from these two authored
    // meshes. A host must use the compacted meshes with the generated modules.
    boo::Bmesh shanghai, shenzhen, taipei;
    boo::CityModuleLayout layout;
    std::vector<Chunk> chunks;
    // Cached source submesh anchors for per-frame detail fading.
    std::vector<std::vector<std::array<float,3>>> detailCenters;
    size_t shenzhenOriginalIndices=0, taipeiOriginalIndices=0;
    bool load(const std::filesystem::path& assets,std::string* error=nullptr);
    std::vector<Selected> select(const boo::M1CameraState& camera,float aspect,uint32_t kit,
                                 const std::array<float,12>& kitRows,bool trace) const;
    std::vector<Draw> draws(const std::vector<Selected>& selected,const std::array<float,12>& kitRows) const;
};
std::array<float,12> kitTransform(uint32_t kit,float filmSeconds) noexcept;
}
