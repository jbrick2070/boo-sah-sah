#include "boo/baked_cloth.hpp"
#include "boo/city_modules.hpp"
#include "boo/wind_banner.hpp"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <stdexcept>

namespace boo {
std::vector<BmeshVertex> sourceClothReference(const Bmesh& mesh, const BakedPhysics& physics,
                                            bool banner, bool solo, float time, float motion,
                                            uint32_t& first, float& rate, float& widest);
}

using namespace boo;
void verifyMetalCloth(const char* library, const Bmesh& mesh, const BmeshSubmesh& part,
                      const BakedClothPose& pose, float time, float motion);

static void check(bool value, const char* why) {
    if (!value) throw std::runtime_error(why);
}

static bool sameVertexValues(const BmeshVertex& a, const BmeshVertex& b) {
    return std::ranges::equal(a.positionMaterial, b.positionMaterial) &&
           std::ranges::equal(a.normalPart, b.normalPart) &&
           std::ranges::equal(a.uvThicknessRoughness, b.uvThicknessRoughness) &&
           std::ranges::equal(a.tangentSign, b.tangentSign);
}

int main(int argc, char** argv) try {
    check(argc == 3, "verify <assets> <metal library>");
    const std::filesystem::path assets = argv[1];
    struct Cue { float time, motion; bool solo = false; };
    const Cue bannerCues[]{
        {0.f, 1.f}, {0.157f, 1.f}, {20.23f, 1.f}, {44.992f, 1.f},
        {20.23f, .749f}, {20.23f, .75f}, {0.156f, .45f}, {20.23f, 1.f},
    };
    const Cue canopyCues[]{
        {100.f, 1.f}, {128.733f, 1.f}, {149.995f, .45f}, {150.51f, 1.f},
        {274.51f, .45f}, {330.05f, 1.f}, {330.05f, .45f}, {338.5f, 1.f},
        {339.01f, 1.f}, {28.733f, 1.f, true}, {78.733f, .45f, true},
        {128.733f, 1.f},
    };
    for (const bool banner : {true, false}) {
        Bmesh mesh;
        BakedPhysics physics;
        std::string error;
        if (banner) mesh = buildWindBanner(kBannerCloth);
        else if (!loadBmesh(assets / "meshes/enamel_cathedral.bmesh", mesh, &error)) throw std::runtime_error(error);
        const auto bake = assets / "physics" / (banner ? "wind_banner.bphys" : "canopy_cloth.bphys");
        if (!loadBakedPhysics(bake, physics, &error)) throw std::runtime_error(error);
        const auto& layout = banner ? bannerClothLayout() : canopyClothLayout();
        std::vector<BmeshSubmesh> parts;
        for (const auto& sub : mesh.submeshes)
            if (sub.part >= layout.firstPart && sub.part - layout.firstPart < layout.ribbons &&
                sub.material == layout.material && sub.vertexCount)
                parts.push_back(sub);
        BakedClothPose pose;
        if (!pose.prepare(layout, mesh.vertices, parts, error)) throw std::runtime_error(error);
        size_t changedFrames = 0;
        const auto cues = banner ? std::span<const Cue>(bannerCues) : std::span<const Cue>(canopyCues);
        for (const auto& cue : cues) {
            uint32_t first = 0;
            float rate = 0, widest = 0;
            const auto reference = sourceClothReference(mesh, physics, banner, cue.solo, cue.time, cue.motion,
                                                       first, rate, widest);
            const auto sample = banner ? bannerClothSample(physics, cue.time, cue.motion)
                                       : canopyClothSample(physics, cue.time, cue.motion, cue.solo);
            check(pose.sample(sample), "Cloth sampling failed");
            const auto posed = pose.vertices();
            check(posed.size() == reference.size() && pose.firstVertex() == first, "Vertex span mismatch");
            check(pose.keyRate() == rate && pose.widestOffset() == widest, "Bake diagnostics mismatch");
            check(std::memcmp(posed.data(), reference.data(), posed.size_bytes()) == 0, "Source vertex bytes differ");
            if (widest > 0) ++changedFrames;
            std::printf("%s t=%.3f motion=%.3f solo=%d vertices=%zu bytes=%zu rate=%.1f widest=%.6f match=exact\n",
                        banner ? "banner" : "canopy", cue.time, cue.motion, cue.solo, posed.size(),
                        posed.size_bytes(), pose.keyRate(), pose.widestOffset());
            const bool metalCase = banner ? cue.time == 0.f || cue.time == 44.992f || cue.motion == .749f
                                         : cue.time == 330.05f || cue.time == 28.733f;
            if (metalCase)
                for (const auto& part : parts)
                    verifyMetalCloth(argv[2], mesh, part, pose, cue.time, cue.motion);
        }
        check(changedFrames > 0, "No authored deformation sampled");
        check(pose.sample({nullptr, 0.f, 1.f}), "Rest fallback failed");
        const auto rest = pose.vertices();
        const auto authored = std::span(mesh.vertices).subspan(pose.firstVertex(), rest.size());
        check(std::ranges::equal(rest, authored, sameVertexValues), "Rest fallback changed authored vertex values");
        std::printf("%s parts=%zu restRms=%.9f animated=%zu/%zu rest=exact-values\n",
                    banner ? "banner" : "canopy", parts.size(), pose.restRms(), changedFrames, cues.size());
    }
    return 0;
} catch (const std::exception& error) {
    std::fprintf(stderr, "%s\n", error.what());
    return 1;
}
