#pragma once

#include <cstddef>
#include <cstdint>
#include <string_view>

namespace boo {

inline uint64_t mixDeterministicSeed(uint64_t baseSeed, std::string_view sceneId, std::size_t index) noexcept {
    uint64_t h = baseSeed ^ (0x9E3779B97F4A7C15ULL * (index + 1));
    for (unsigned char c : sceneId) {
        h ^= static_cast<uint64_t>(c);
        h *= 0x100000001B3ULL;
    }
    return h;
}

} // namespace boo
