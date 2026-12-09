#pragma once
#include <array>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <limits>
#include <optional>
namespace macfilm::transport {
// One callback producer; concurrent readers. beginEpoch/invalidate run only
// while that producer is stopped. Sample positions count *all output frames*,
// including paused/muted silence, and never wrap with the film position.
struct PresentedSample {uint64_t sample=0,timeline=0,epoch=0;};
inline std::optional<int64_t> clockDriver(const PresentedSample& sample) noexcept {
    if(sample.sample>static_cast<uint64_t>(std::numeric_limits<int64_t>::max()))return {};
    return static_cast<int64_t>(sample.sample);
}
class PresentedSampleMap {
    static constexpr uint64_t kSlots=256;
    struct Slot {std::atomic<uint64_t> version{0},host{0},sample{0},count{0},timeline{0},epoch{0};};
    std::array<Slot,kSlots> slots_{};
    std::atomic<uint64_t> published_{0},epoch_{0},latency_{0};
    std::atomic<bool> invalid_{true};
    const double ticksPerSecond_;
    uint64_t expected_=0,lastHost_=0;
    bool hasPrevious_=false;
public:
    explicit PresentedSampleMap(double ticksPerSecond):ticksPerSecond_(ticksPerSecond){}
    bool beginEpoch(uint64_t latencyTicks) noexcept {
        invalid_.store(true);if(!std::isfinite(ticksPerSecond_)||ticksPerSecond_<=0)return false;
        epoch_.fetch_add(1);latency_.store(latencyTicks);expected_=lastHost_=0;hasPrevious_=false;invalid_.store(false);return true;
    }
    void invalidate() noexcept {invalid_.store(true);epoch_.fetch_add(1);}
    bool publish(uint64_t host,uint64_t sample,uint64_t count,uint64_t timeline) noexcept {
        if(invalid_.load())return false;
        if(!host||!count||sample>std::numeric_limits<uint64_t>::max()-count ||
           (hasPrevious_&&(sample!=expected_||host<=lastHost_))) {invalid_.store(true);return false;}
        expected_=sample+count;lastHost_=host;hasPrevious_=true;
        uint64_t i=published_.fetch_add(1);auto& slot=slots_[i%kSlots];uint64_t v=i*2+1;
        slot.version.store(v);slot.host.store(host);slot.sample.store(sample);slot.count.store(count);slot.timeline.store(timeline);slot.epoch.store(epoch_.load());slot.version.store(v+1);
        return true;
    }
    std::optional<PresentedSample> estimate(uint64_t now) const noexcept {
        if(invalid_.load())return {};
        auto latency=latency_.load();if(now<latency)return {};
        uint64_t target=now-latency,n=published_.load(),generation=epoch_.load();
        for(uint64_t i=n;i>0 && n-i<kSlots;--i){
            const auto& slot=slots_[(i-1)%kSlots];uint64_t version=slot.version.load();
            if(version!=(i-1)*2+2)continue;
            uint64_t host=slot.host.load(),sample=slot.sample.load(),count=slot.count.load(),timeline=slot.timeline.load(),epoch=slot.epoch.load();
            if(slot.version.load()!=version||epoch!=generation||target<host)continue;
            double elapsed=double(target-host)*48000.0/ticksPerSecond_;
            if(elapsed>=0&&elapsed<double(count)){
                auto result=PresentedSample{sample+static_cast<uint64_t>(elapsed),timeline,generation};
                if(invalid_.load()||epoch_.load()!=generation)return {};return result;
            }
        }
        return {};
    }
};
}
