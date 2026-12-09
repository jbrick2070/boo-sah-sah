#!/usr/bin/env python3
"""Build an independent vertex oracle from the pre-extraction Windows renderer."""
from pathlib import Path
import subprocess
import sys

source = subprocess.check_output(
    ["git", "show", "2d90b18:src/render/trilogy_renderer.cpp"], text=True
)


def take(start, end):
    if source.count(start) != 1:
        raise ValueError(f"Could not identify source block {start}")
    first = source.index(start)
    return source[first:source.index(end, first)]


config = take("    void configureDeformingSurfaces()", "    // The track a surface plays")
config = "\n".join(line for line in config.splitlines() if ".buildFlags" not in line)
methods = take("    const BakedGridTrack* deformTrack(", "    // Poses a surface at")
start = methods.index("        for (uint32_t index : c.partIndices) {\n            const auto& sub = parts[index].sub;")
methods = methods[:start] + methods[methods.index("        c.current = c.rest;", start):]
methods = "\n".join(line for line in methods.splitlines()
                    if "BOO_LOG_WARN" not in line and "BOO_LOG_INFO" not in line
                    and "vertices in a range" not in line and "std::to_string(int(std::lround" not in line)
pose = take("        float sampleTime = time, scale = 1.f;", "        const uint32_t slot = c.ring++")
Path(sys.argv[1]).write_text('''#include "boo/baked_cloth.hpp"
#include "boo/canopy_cloth.hpp"
#include "boo/wind_banner.hpp"
#include <algorithm>
#include <cmath>
namespace boo {
namespace {
struct SourceCloth {
    struct DeformingSurface {
        const char* name="";
        uint32_t kit=0, firstPart=0, ribbons=0, material=0;
        int gridU=0, gridV=0;
        bool rebuild=false;
        std::array<float,3> (*restPoint)(int, float, float)=nullptr;
        int gridNodes() const noexcept { return gridU * gridV; }
        int trackNodes() const noexcept { return int(ribbons) * gridNodes(); }
        bool ready=false;
        uint32_t first=0, count=0;
        std::vector<uint32_t> partIndices;
        std::vector<BmeshVertex> rest, current;
        struct Moving { uint32_t local, ribbon; float gu, gv; };
        std::vector<Moving> moving;
        std::vector<float> restNodes, offsets, deformedNodes, restNormals, deformedNormals;
        std::vector<float> lastPositions, positions;
        float lastOffset=0, keyRate=0;
    };
    DeformingSurface canopy, banner;
    struct Part { uint32_t kit; BmeshSubmesh sub; };
    std::vector<Part> parts;
    enum class ShowVisualMode { FullFilm360s, SoloTensor };
    ShowVisualMode visualMode=ShowVisualMode::FullFilm360s;
    const BakedPhysics& physics;
    const BakedPhysics& filmBakedPhysics() const { return physics; }
''' + config + "\n" + methods + '''
    void sample(DeformingSurface& c, float time, float motion) {
''' + pose + '''
    }
};
}
std::vector<BmeshVertex> sourceClothReference(const Bmesh& mesh, const BakedPhysics& physics,
                                            bool isBanner, bool solo, float t, float motion,
                                            uint32_t& first, float& rate, float& widest) {
    SourceCloth oracle{.physics=physics};
    if (solo) oracle.visualMode=SourceCloth::ShowVisualMode::SoloTensor;
    oracle.configureDeformingSurfaces();
    for (const auto& sub : mesh.submeshes) oracle.parts.push_back({isBanner ? 2u : 4u, sub});
    auto& cloth = isBanner ? oracle.banner : oracle.canopy;
    oracle.prepareDeforming(cloth, mesh.vertices, mesh.indices);
    if (!cloth.ready) return {};
    oracle.sample(cloth, t, motion);
    first=cloth.first;
    rate=cloth.keyRate;
    widest=cloth.lastOffset;
    return std::move(cloth.current);
}
}
''')
