#pragma once
#include <cstddef>
#include <cstdint>

namespace boo::mac {
// Metal's float4 gives the translated Draw argument 16-byte alignment.
struct alignas(16) MetalDraw {
    float kit[4];
    uint32_t base;
    uint32_t padding[3]{};
};

static_assert(offsetof(MetalDraw, base) == 16 && sizeof(MetalDraw) == 32);
}
