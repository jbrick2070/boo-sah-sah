#pragma once
#include <mach/mach_time.h>
#include <array>
#include <atomic>
#include <cstdint>

// Host-time map for the single AVAudioSourceNode driving the soundtrack.
// An estimate, not measured speaker presentation. Invalidate on route changes.
struct PresentedFilmSample {
    uint64_t frame=0, stream=0, timeline=0, epoch=0, loopCount=0;
    bool held=false, ended=false, looping=false;
};
struct PresentationClock {
    static constexpr uint64_t duration=360ull*48000, countSlots=256;
    struct Slot { std::atomic<uint64_t> version{0}, host{0}, frame{0}, count{0}, held{0}, epoch{0}, timeline{0}, stream{0}, ended{0}, looping{0}, loopCount{0}; };
    std::array<Slot,countSlots> slots{};
    std::atomic<uint64_t> count{0}, epoch{1}, latency{0};
    std::atomic<bool> invalid{true};
    double ticksPerSecond=0;
    PresentationClock() {
        mach_timebase_info_data_t base{};
        if(mach_timebase_info(&base)==KERN_SUCCESS && base.numer && base.denom)
            ticksPerSecond=1.0e9*base.denom/base.numer;
    }
    void publish(uint64_t host,uint64_t frame,uint64_t frames,bool held,uint64_t timeline=0,
                 uint64_t stream=0,bool ended=false,bool looping=true,uint64_t loopCount=0) noexcept {
        if(!host || !frames || ticksPerSecond<=0) return;
        uint64_t i=count.fetch_add(1,std::memory_order_relaxed); auto& s=slots[i%countSlots];
        uint64_t v=i*2+1; s.version.store(v); s.host.store(host); s.frame.store(frame);
        s.count.store(frames); s.held.store(held); s.epoch.store(epoch.load()); s.timeline.store(timeline);
        s.stream.store(stream); s.ended.store(ended); s.looping.store(looping); s.loopCount.store(loopCount); s.version.store(v+1);
    }
    bool estimate(uint64_t now,PresentedFilmSample& output) const noexcept {
        if(invalid.load() || ticksPerSecond<=0) return false;
        uint64_t lag=latency.load(); if(now<lag) return false;
        uint64_t target=now-lag, n=count.load(), generation=epoch.load();
        for(uint64_t i=n;i>0 && n-i<countSlots;--i) {
            const auto& s=slots[(i-1)%countSlots]; uint64_t v=s.version.load();
            if(v!=(i-1)*2+2) continue;
            uint64_t host=s.host.load(), start=s.frame.load(), frames=s.count.load(), held=s.held.load(), e=s.epoch.load(), t=s.timeline.load();
            uint64_t stream=s.stream.load(), ended=s.ended.load(), looping=s.looping.load(), loopCount=s.loopCount.load();
            if(s.version.load()!=v || e!=generation || target<host) continue;
            double elapsed=(target-host)*48000.0/ticksPerSecond;
            if(elapsed>=0 && elapsed<frames) {
                const uint64_t offset=static_cast<uint64_t>(elapsed);
                if(stream>UINT64_MAX-offset) return false;
                PresentedFilmSample result{held?start:(start+offset)%duration,stream+offset,t,generation,loopCount,bool(held),bool(ended),bool(looping)};
                if(ended) result.frame=duration;
                if(invalid.load() || epoch.load()!=generation) return false;
                output=result;return true;
            }
        }
        return false;
    }
    bool estimate(uint64_t now,uint64_t& frame,uint64_t* timeline=nullptr) const noexcept {
        PresentedFilmSample result;if(!estimate(now,result))return false;
        frame=result.frame;if(timeline)*timeline=result.timeline;return true;
    }
};
