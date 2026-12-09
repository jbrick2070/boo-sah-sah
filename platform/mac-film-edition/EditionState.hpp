#pragma once
#include <atomic>
#include <cstdint>

namespace macfilm {
// A single atomic token associates each edition with its generation. Consumers
// can carry one snapshot through camera, scene, captions and audio preflight.
// Family is the initial state; changing to the same edition is a no-op.
class EditionState {
    std::atomic<uint64_t> token_{0};
public:
    static_assert(std::atomic<uint64_t>::is_always_lock_free);
    uint64_t snapshot() const noexcept { return token_.load(std::memory_order_acquire); }
    static bool midnight(uint64_t token) noexcept { return (token&1u)!=0; }
    static uint64_t generation(uint64_t token) noexcept { return token>>1; }
    uint64_t set(bool midnightValue) noexcept {
        uint64_t old=token_.load(std::memory_order_relaxed);
        for(;;) {
            if(midnight(old)==midnightValue)return old;
            // Saturating generation avoids wrapping a stale token into a new one.
            if(generation(old)==(UINT64_MAX>>1))return old;
            const uint64_t next=((generation(old)+1)<<1)|uint64_t(midnightValue);
            if(token_.compare_exchange_weak(old,next,std::memory_order_acq_rel,std::memory_order_relaxed))return next;
        }
    }
};
}
