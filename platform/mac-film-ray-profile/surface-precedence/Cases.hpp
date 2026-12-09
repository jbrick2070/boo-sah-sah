#pragma once
#include <array>
#include <cstdint>
#include <fstream>
#include <stdexcept>

namespace surface {
struct Case {
    float vertices[2][9];
    float ray[8];
    uint32_t userIDs[2];
};
using Cases = std::array<Case, 6>;
using Hit = std::array<uint32_t, 4>;
constexpr unsigned variantCount = 6;
static_assert(sizeof(Case) == 112 && sizeof(Hit) == 16);

// Both surfaces in their captured order, reversed, each alone, then the
// separated planes in both orders. The small lift is a geometric control.
struct Variant {
    unsigned first, count;
    bool separated;
};
constexpr Variant variants[variantCount] = {
    {0,2,false}, {1,2,false}, {0,1,false}, {1,1,false}, {0,2,true}, {1,2,true}
};
constexpr float lift = .0001f;

inline Cases load(const char *path) {
    std::ifstream input(path, std::ios::binary);
    Cases result{};
    if (!input.read(reinterpret_cast<char *>(result.data()), sizeof(result)) ||
        input.peek() != std::char_traits<char>::eof())
        throw std::runtime_error("Expected six captured ray/triangle pairs");
    return result;
}

inline std::array<float,9> triangle(const Case &item, unsigned id, bool separated) {
    std::array<float,9> points{};
    for (unsigned i=0;i<9;++i) points[i] = item.vertices[id][i];
    if (separated && id==1)
        for (const unsigned i : {1u,4u,7u}) points[i] += lift;
    return points;
}
}
