#pragma once
#include "FilmAudioBands.h"
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>

namespace macsoundtrack {
// Single audio-thread writer; bounded nonblocking reads from control threads.
class BandSnapshotStore {
    static_assert(std::atomic<float>::is_always_lock_free);
    static_assert(std::atomic<uint32_t>::is_always_lock_free);
    static_assert(std::atomic<uint64_t>::is_always_lock_free);
    std::atomic<uint64_t> seq_{0}, film_{0}, host_{0}, timeline_{0};
    std::atomic<uint32_t> frames_{0}, valid_{0};
    std::atomic<float> rms_{0}, low_{0}, mid_{0}, high_{0};
public:
    uint64_t sequence() const noexcept { return seq_.load(std::memory_order_acquire); }
    void publish(float rms,float low,float mid,float high,uint64_t film,uint64_t host,uint32_t frames,bool valid,uint64_t timeline=0) noexcept {
        seq_.fetch_add(1,std::memory_order_acq_rel);
        rms_.store(rms,std::memory_order_relaxed); low_.store(low,std::memory_order_relaxed);
        mid_.store(mid,std::memory_order_relaxed); high_.store(high,std::memory_order_relaxed);
        film_.store(film,std::memory_order_relaxed); host_.store(host,std::memory_order_relaxed);
        timeline_.store(timeline,std::memory_order_relaxed);
        frames_.store(frames,std::memory_order_relaxed); valid_.store(valid,std::memory_order_relaxed);
        seq_.fetch_add(1,std::memory_order_release);
    }
    bool read(FilmAudioBandSnapshot& out,uint64_t afterSequence=0) const noexcept {
        for(int attempt=0;attempt<3;++attempt) {
            const auto before=seq_.load(std::memory_order_acquire);
            if((before&1u) || before==0 || before==afterSequence) continue;
            FilmAudioBandSnapshot s{};
            s.rms=rms_.load(std::memory_order_relaxed); s.low=low_.load(std::memory_order_relaxed);
            s.mid=mid_.load(std::memory_order_relaxed); s.high=high_.load(std::memory_order_relaxed);
            s.filmFrameStart=film_.load(std::memory_order_relaxed); s.hostTime=host_.load(std::memory_order_relaxed);
            s.timelineSequence=timeline_.load(std::memory_order_relaxed);
            s.frameCount=frames_.load(std::memory_order_relaxed);
            const bool valid=valid_.load(std::memory_order_relaxed)!=0;
            std::atomic_thread_fence(std::memory_order_acquire);
            if(before==seq_.load(std::memory_order_relaxed)) {
                if(!valid) return false;
                s.sequence=before; out=s; return true;
            }
        }
        return false;
    }
};

// The same 48 kHz one-pole constants and RMS scaling as AudioSynthesizer48k.
// Persistent filters belong exclusively to the audio callback.
class BandAnalyzer {
    float lp180_=0,lp2400_=0;
    float all_=0,low_=0,mid_=0,high_=0;
    uint32_t count_=0;
public:
    void begin() noexcept { all_=low_=mid_=high_=0; count_=0; }
    void add(float mono) noexcept {
        lp180_+=.023288f*(mono-lp180_); lp2400_+=.269605f*(mono-lp2400_);
        const float low=lp180_, mid=lp2400_-lp180_, high=mono-lp2400_;
        all_+=mono*mono; low_+=low*low; mid_+=mid*mid; high_+=high*high; ++count_;
    }
    void publish(BandSnapshotStore& store,uint64_t film,uint64_t host,bool valid,uint64_t timeline=0) noexcept {
        const float inv=count_ ? 1.0f/static_cast<float>(count_) : 0.0f;
        store.publish(std::clamp(std::sqrt(all_*inv)*2.2f,0.f,1.f),
                      std::clamp(std::sqrt(low_*inv)*3.2f,0.f,1.f),
                      std::clamp(std::sqrt(mid_*inv)*2.8f,0.f,1.f),
                      std::clamp(std::sqrt(high_*inv)*4.5f,0.f,1.f),film,host,count_,valid && count_>0,timeline);
    }
};
}
