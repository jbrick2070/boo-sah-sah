#pragma once
#include <stdint.h>
#include <stddef.h>
// Private parent/child protocol, same machine/architecture only; not Spout or an external standard.
static constexpr uint32_t kCleanMagic=0x42434c4e, kCleanVersion=1;
enum CleanKind : uint32_t { CleanReady=1, CleanFrame=2, CleanAck=3, CleanReset=4 };
struct CleanMessage {
    uint32_t magic,version,kind,reserved;
    uint64_t sequence,generation;
    int64_t filmSample;
    uint32_t width,height;
};
static_assert(sizeof(CleanMessage)==48);
static constexpr int kCleanSocketFD=198;
