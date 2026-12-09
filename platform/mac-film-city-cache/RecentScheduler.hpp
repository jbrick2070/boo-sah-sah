#pragma once
#include "CityCache.hpp"
#include "SelectionCertificate.hpp"
namespace macfilm::citycache {
// Experimental bounds; a recent result is never offered without an exact
// source-selection proof for the current request.
struct RecentLimits { double maxAgeSeconds=1.0/30.0,maxEyeDistance=.05,maxAngleRadians=.25*3.141592653589793/180.,maxFovDifference=.0005,maxWorldDisplacement=.05; };
struct RecentRequest {
    boo::FrameContext frame{};boo::M1CameraState camera{};
    uint32_t width=0,height=0;bool traceCity=false;
    // Owner must advance these for a seek/reset and every cue/state change not
    // captured by FrameContext. The source route boundaries are checked too.
    uint64_t sceneEpoch=0,cueSerial=0;
};
enum class Availability { Invalid,Pending,Exact,NeedsProof,Recent,Incompatible,Failed,Superseded };
struct RecentResult { Availability state=Availability::Invalid;std::shared_ptr<const Frame> frame;uint64_t preparedToken=0;double ageSeconds=0,maxDisplacement=0;std::string reason; };
struct RecentJob { uint64_t token=0,generation=0;RecentRequest request; };
struct RecentProof {
private:
    friend class RecentSchedule;
    uint64_t requestToken=0,preparedToken=0,generation=0;
    bool compatible=false;double maxDisplacement=0;std::string reason;
};
struct RecentProofWork {
private:
    friend class RecentSchedule;friend class RecentWorker;
    uint64_t requestToken=0,preparedToken=0,generation=0;
    RecentRequest request;std::shared_ptr<const Frame> candidate;
    std::shared_ptr<const SelectionCertificate> certificate;RecentLimits limits;
};
// Deterministic state machine; caller serializes all access. A single producer
// takes/finishes jobs; requesters can coalesce updates while it is working.
class RecentSchedule {
public:
    explicit RecentSchedule(std::shared_ptr<const Geometry>,RecentLimits={});
    uint64_t submit(const RecentRequest&);
    bool hasWork()const noexcept{return pending_.has_value()&&!running_;}
    std::optional<RecentJob> take();
    bool finish(const RecentJob&,std::shared_ptr<const Frame>,std::string error={});
    // Replay exact source city selection and conservative transform bounds.
    // Run off the render thread; null means the request/candidate is ineligible.
    std::optional<RecentProofWork> captureProof(uint64_t token)const;
    static std::shared_ptr<const RecentProof> computeProof(const RecentProofWork&);
    std::shared_ptr<const RecentProof> prove(uint64_t token)const;
    RecentResult poll(uint64_t token,std::shared_ptr<const RecentProof> proof={})const;
private:
    friend class RecentWorker;
    std::shared_ptr<const Geometry> geometry_;std::shared_ptr<const SelectionCertificate> certificate_;RecentLimits limits_;
    uint64_t latest_=0,generation_=0,runningToken_=0;
    bool running_=false;std::optional<RecentRequest> current_,previous_;
    std::optional<RecentJob> pending_,runningJob_,readyJob_;
    std::shared_ptr<const Frame> ready_;std::string error_;
};
// Threaded wrapper of the same state machine; submit/poll are short. prove()
// is deliberately synchronous and must run off the render thread.
class RecentWorker {
public:
    explicit RecentWorker(std::shared_ptr<const Geometry>,RecentLimits={});~RecentWorker();
    RecentWorker(const RecentWorker&)=delete;RecentWorker& operator=(const RecentWorker&)=delete;
    uint64_t submit(const RecentRequest&);RecentResult poll(uint64_t,std::shared_ptr<const RecentProof> proof={})const;
    std::shared_ptr<const RecentProof> prove(uint64_t)const;
private:
    void run();mutable std::mutex mutex_;std::condition_variable wake_;bool stopped_=false;
    RecentSchedule schedule_;std::thread thread_;
};
}
