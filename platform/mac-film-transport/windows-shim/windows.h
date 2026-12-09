// Compatibility for compiling the original Windows timeline clock in the
// isolated Mac probe. Its injected audio sample reader drives the film; these
// two functions only supply its monotonic wall-time bookkeeping.
#pragma once
#include <chrono>
#include <cstdint>
struct LARGE_INTEGER { std::int64_t QuadPart; };
inline int QueryPerformanceFrequency(LARGE_INTEGER* frequency) noexcept {
    if (!frequency) return 0;
    frequency->QuadPart=1000000000LL; return 1;
}
inline int QueryPerformanceCounter(LARGE_INTEGER* counter) noexcept {
    if (!counter) return 0;
    counter->QuadPart=std::chrono::duration_cast<std::chrono::nanoseconds>(
        std::chrono::steady_clock::now().time_since_epoch()).count(); return 1;
}
