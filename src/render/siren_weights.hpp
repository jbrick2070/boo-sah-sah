#pragma once

#include <cstdint>
#include <cstring>
#include <vector>

namespace boo::siren {

inline constexpr uint32_t kLayers = 64;
inline constexpr uint32_t kWordsPerLayer = 512;

inline uint16_t floatToFp16Bits(float value) noexcept {
    uint32_t bits = 0;
    std::memcpy(&bits, &value, sizeof(bits));
    const uint32_t sign = (bits >> 16u) & 0x8000u;
    const int32_t exponent = static_cast<int32_t>((bits >> 23u) & 0xFFu) - 127 + 15;
    uint32_t mantissa = bits & 0x007FFFFFu;
    if (exponent <= 0) {
        if (exponent < -10) return static_cast<uint16_t>(sign);
        mantissa = (mantissa | 0x00800000u) >> static_cast<uint32_t>(1 - exponent);
        return static_cast<uint16_t>(sign | ((mantissa + 0x00001000u) >> 13u));
    }
    if (exponent >= 31) return static_cast<uint16_t>(sign | 0x7C00u);
    return static_cast<uint16_t>(sign | (static_cast<uint32_t>(exponent) << 10u) | ((mantissa + 0x00001000u) >> 13u));
}

// Preserve the existing CUDA matrix-fragment order and FP16 bit patterns.
inline std::vector<uint32_t> buildDeterministicTensorWeights() {
    std::vector<uint32_t> words(kLayers * kWordsPerLayer);
    uint32_t state = 0x266203A5u;
    auto nextFloatSigned = [&]() noexcept -> float {
        state ^= state << 13u;
        state ^= state >> 17u;
        state ^= state << 5u;
        return (static_cast<float>(state & 0xFFFFu) / 32768.0f) - 1.0f;
    };
    auto nextPair = [&](float scale) {
        const auto lo = static_cast<uint32_t>(floatToFp16Bits(nextFloatSigned() * scale));
        const auto hi = static_cast<uint32_t>(floatToFp16Bits(nextFloatSigned() * scale));
        return lo | (hi << 16u);
    };

    for (uint32_t layer = 0; layer < kLayers; ++layer) {
        for (uint32_t matrix = 0; matrix < 8; ++matrix) {
            const float scale = matrix < 4 ? (layer == 0 ? 0.85f : 0.44f) : 0.048f;
            const uint32_t offset = layer * kWordsPerLayer + matrix * 64;
            for (uint32_t word = 0; word < 64; ++word) {
                words[offset + word] = nextPair(scale);
            }
        }
    }
    return words;
}

} // namespace boo::siren
