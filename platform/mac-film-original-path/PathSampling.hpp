#pragma once
#include "../mac-film-scene-constants/FilmSceneConstants.hpp"

namespace macfilm::path {
// The graph's unsplit, nonjittered source raster can accept a spatial sample.
// Bit 17 selects a native path seed. It does not supply temporal history.
struct Sampling {
    unsigned level = 0;
    bool varySeed = false;
    uint32_t seed = 0;
    bool benchmarkEvidence = false;
    bool apply(boo::mac::FilmSceneConstants &scene) const {
        constexpr uint32_t baseFlags = (3u << 12) | (1u << 14) | (1u << 20) | (1u << 21) | (1u << 24);
        if (level > 3 || (varySeed && !level) || (!varySeed && seed) || scene.canonical != 1 ||
            scene.accumFrame || scene.jitter[0] || scene.jitter[1] || (scene.interFlags & ~baseFlags))
            return false;
        scene.interFlags |= (level << 15u) | (uint32_t(varySeed) << 17u) | (uint32_t(benchmarkEvidence) << 19u);
        scene.accumFrame = seed;
        return true;
    }
    bool matches(const boo::mac::FilmSceneConstants &scene) const {
        auto reconstructed = scene;
        constexpr unsigned mask = (3u << 15u) | (1u << 17u) | (1u << 19u);
        reconstructed.interFlags &= ~mask; reconstructed.accumFrame = 0;
        return apply(reconstructed) && reconstructed.interFlags == scene.interFlags && reconstructed.accumFrame == scene.accumFrame;
    }
};
}
