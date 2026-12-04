#pragma once

#include <array>
#include <cstddef>
#include <cstdint>
#include <cstring>

namespace boo {

// Portable slicing-by-8 reflected IEEE 802.3 CRC32 (polynomial 0xEDB88320, init/final XOR 0xFFFFFFFF).
// Bit-exact match with bit-at-a-time BTEX/BMESH CRC32 and zlib.crc32; avoids x86 CRC32C instruction.
inline uint32_t computeCrc32Ieee(const uint8_t* data, size_t size) noexcept {
    static const auto tables = []() {
        std::array<std::array<uint32_t, 256>, 8> t{};
        for (uint32_t i = 0; i < 256; ++i) {
            uint32_t c = i;
            for (int b = 0; b < 8; ++b) {
                c = (c >> 1) ^ ((0u - (c & 1u)) & 0xEDB88320u);
            }
            t[0][i] = c;
        }
        for (size_t s = 1; s < 8; ++s) {
            for (uint32_t i = 0; i < 256; ++i) {
                const uint32_t prev = t[s - 1][i];
                t[s][i] = (prev >> 8) ^ t[0][prev & 0xFFu];
            }
        }
        return t;
    }();

    uint32_t c = ~0u;
    size_t i = 0;
    while (i + 8 <= size) {
        uint32_t lo = 0;
        uint32_t hi = 0;
        std::memcpy(&lo, data + i, 4);
        std::memcpy(&hi, data + i + 4, 4);
        lo ^= c;
        c = tables[7][lo & 0xFFu] ^
            tables[6][(lo >> 8) & 0xFFu] ^
            tables[5][(lo >> 16) & 0xFFu] ^
            tables[4][(lo >> 24) & 0xFFu] ^
            tables[3][hi & 0xFFu] ^
            tables[2][(hi >> 8) & 0xFFu] ^
            tables[1][(hi >> 16) & 0xFFu] ^
            tables[0][(hi >> 24) & 0xFFu];
        i += 8;
    }
    while (i < size) {
        c = (c >> 8) ^ tables[0][(c ^ data[i]) & 0xFFu];
        ++i;
    }
    return ~c;
}

} // namespace boo
