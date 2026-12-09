#include "RecentScheduler.hpp"
#include <algorithm>
#include <array>
#include <cmath>
#include <limits>
#include <stdexcept>
#include <utility>
namespace macfilm::citycache {
namespace {
struct Vec {double x,y,z;};
Vec sub(const float* a,const float* b){return {double(a[0])-b[0],double(a[1])-b[1],double(a[2])-b[2]};}
double length(Vec v){return std::hypot(v.x,v.y,v.z);}
Vec cross(Vec a,Vec b){return {a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x};}
double dot(Vec a,Vec b){return a.x*b.x+a.y*b.y+a.z*b.z;}
bool basis(const boo::M1CameraState& c,Vec& forward,Vec& right) {
    for(int i=0;i<3;++i)if(!std::isfinite(c.eye[i])||!std::isfinite(c.target[i])||!std::isfinite(c.up[i]))return false;
    forward=sub(c.target,c.eye);double l=length(forward);if(!std::isfinite(l)||l<1e-6)return false;forward={forward.x/l,forward.y/l,forward.z/l};
    right=cross({c.up[0],c.up[1],c.up[2]},forward);l=length(right);if(!std::isfinite(l)||l<1e-6)return false;right={right.x/l,right.y/l,right.z/l};return true;
}
bool valid(const RecentRequest& r,std::string& why){
    const auto& f=r.frame;Vec a,b;
    if(f.transientNoticeText||f.physxBodies){why="Caller-owned frame pointers are not supported";return false;}
    if(!r.width||!r.height||f.sampleRate<=0||f.samplePosition<0||f.samplePosition>=360LL*f.sampleRate||!std::isfinite(f.motionScale)||!std::isfinite(f.moodIrisAngle)||!std::isfinite(f.interactive.blendWeight)||!std::isfinite(r.camera.revealOpen01)||!std::isfinite(r.camera.fovYRadians)||r.camera.fovYRadians<=0||r.camera.fovYRadians>=3.14159265f||!basis(r.camera,a,b)){why="Invalid city time, viewport, state or camera";return false;}
    return true;
}
int cue(const boo::FrameContext& f) {
    const double t=double(f.samplePosition)/f.sampleRate;
    constexpr double breaks[]{36,45,82,90,100,150,175,195,245,275,295,301,335.5,338.5,341.5,342};
    return int(std::upper_bound(std::begin(breaks),std::end(breaks),t)-std::begin(breaks));
}
bool sameState(const RecentRequest& a,const RecentRequest& b) {
    const auto& x=a.frame;const auto& y=b.frame;
    return a.width==b.width&&a.height==b.height&&a.traceCity==b.traceCity&&a.sceneEpoch==b.sceneEpoch&&a.cueSerial==b.cueSerial&&x.sampleRate==y.sampleRate&&cue(x)==cue(y)&&
        x.playbackMode==y.playbackMode&&x.interactive.exploreActive==y.interactive.exploreActive&&x.interactive.blendWeight==y.interactive.blendWeight&&x.interactive.aovMode==y.interactive.aovMode&&
        x.randomSeed==y.randomSeed&&x.motionScale==y.motionScale&&x.moodIrisAngle==y.moodIrisAngle&&x.reducedFlash==y.reducedFlash&&x.edition==y.edition&&x.qualityPreset==y.qualityPreset&&
        a.camera.shotIndex==b.camera.shotIndex&&a.camera.insert==b.camera.insert;
}
bool poseWithin(const RecentRequest& a,const RecentRequest& b,double eye,double angle,double fov) {
    Vec af,ar,bf,br;if(!basis(a.camera,af,ar)||!basis(b.camera,bf,br))return false;
    return length(sub(a.camera.eye,b.camera.eye))<=eye&&dot(af,bf)>=std::cos(angle)&&dot(ar,br)>=std::cos(angle)&&std::abs(double(a.camera.fovYRadians)-b.camera.fovYRadians)<=fov;
}
bool discontinuity(const RecentRequest& a,const RecentRequest& b) {
    if(!sameState(a,b)||a.frame.seeking||b.frame.seeking)return true;
    const auto d=b.frame.samplePosition-a.frame.samplePosition;
    return d<0||double(d)/b.frame.sampleRate>.2||!poseWithin(a,b,2.,15.*3.141592653589793/180.,.2);
}
}
RecentSchedule::RecentSchedule(std::shared_ptr<const Geometry> g,RecentLimits limits):geometry_(std::move(g)),limits_(limits){
    if(!geometry_||!std::isfinite(limits.maxAgeSeconds)||!std::isfinite(limits.maxEyeDistance)||!std::isfinite(limits.maxAngleRadians)||!std::isfinite(limits.maxFovDifference)||!std::isfinite(limits.maxWorldDisplacement)||limits.maxAgeSeconds<0||limits.maxEyeDistance<0||limits.maxAngleRadians<0||limits.maxFovDifference<0||limits.maxWorldDisplacement<0||limits.maxAgeSeconds>1.0/30.0||limits.maxEyeDistance>.05||limits.maxAngleRadians>.25*3.141592653589793/180.||limits.maxFovDifference>.0005||limits.maxWorldDisplacement>.05)throw std::invalid_argument("Recent city policy must be within the experimental limits");
}
uint64_t RecentSchedule::submit(const RecentRequest& request){
    if(latest_==UINT64_MAX)throw std::overflow_error("City request token exhausted");auto token=++latest_;std::string why;
    if(!valid(request,why)){++generation_;current_.reset();previous_.reset();pending_.reset();readyJob_.reset();ready_.reset();error_=why;return token;}
    if(!previous_||discontinuity(*previous_,request)){++generation_;readyJob_.reset();ready_.reset();}
    current_=request;previous_=request;pending_=RecentJob{token,generation_,request};error_.clear();return token;
}
std::optional<RecentJob> RecentSchedule::take(){if(!hasWork())return {};auto out=pending_;pending_.reset();running_=true;runningToken_=out->token;runningJob_=out;return out;}
bool RecentSchedule::finish(const RecentJob& job,std::shared_ptr<const Frame> frame,std::string error){
    if(!running_||runningToken_!=job.token||!runningJob_)return false;
    const auto original=*runningJob_;running_=false;runningToken_=0;runningJob_.reset();
    if(original.generation!=generation_)return true;
    const float expected=float(double(original.request.frame.samplePosition)/original.request.frame.sampleRate);
    if(!frame||frame->filmTime!=expected||frame->identities.size()!=frame->instances.size()){
        ready_.reset();readyJob_.reset();error_=error.empty()?"City preparation failed or returned the wrong frame":std::move(error);
    } else {ready_=std::move(frame);readyJob_=original;error_.clear();}
    return true;
}
RecentResult RecentSchedule::poll(uint64_t token,std::shared_ptr<const RecentProof> proof)const {
    if(!token||token>latest_)return {};
    if(token<latest_)return {Availability::Superseded,{},{},0,0,"Request was superseded"};
    if(!current_)return {Availability::Failed,{},{},0,0,error_};
    if(!ready_||!readyJob_)return {error_.empty()?Availability::Pending:Availability::Failed,{},{},0,0,error_};
    if(readyJob_->token==token)return {Availability::Exact,ready_,token,0,0,{}};
    const auto& candidate=readyJob_->request;const auto& current=*current_;
    const double age=double(current.frame.samplePosition-candidate.frame.samplePosition)/current.frame.sampleRate;
    if(candidate.frame.seeking||current.frame.seeking||!sameState(candidate,current)||age<0||age>limits_.maxAgeSeconds||!poseWithin(candidate,current,limits_.maxEyeDistance,limits_.maxAngleRadians,limits_.maxFovDifference))
        return {Availability::Incompatible,{},readyJob_->token,age,0,"Prepared frame exceeds age, cue, state or camera bounds"};
    if(!proof||proof->requestToken!=token||proof->preparedToken!=readyJob_->token||proof->generation!=generation_)
        return {Availability::NeedsProof,{},readyJob_->token,age,0,"Current source-selection proof required"};
    if(!proof->compatible)return {Availability::Incompatible,{},readyJob_->token,age,proof->maxDisplacement,proof->reason};
    return {Availability::Recent,ready_,readyJob_->token,age,proof->maxDisplacement,{}};
}
std::optional<RecentProofWork> RecentSchedule::captureProof(uint64_t token)const {
    if(poll(token).state!=Availability::NeedsProof)return {};
    RecentProofWork w;w.requestToken=token;w.preparedToken=readyJob_->token;w.generation=generation_;w.request=*current_;w.candidate=ready_;w.geometry=geometry_;w.limits=limits_;return w;
}
std::shared_ptr<const RecentProof> RecentSchedule::computeProof(const RecentProofWork& w){
    auto p=std::make_shared<RecentProof>();p->requestToken=w.requestToken;p->preparedToken=w.preparedToken;p->generation=w.generation;
    try {
        boo::scene::Evaluation eval;boo::scene::EvaluationOptions opts;opts.aspect=float(w.request.width)/w.request.height;opts.traceCity=w.request.traceCity;std::string error;
        if(!boo::scene::evaluate(w.geometry->catalog(),w.request.frame,w.request.camera,eval,error,opts)){p->reason=error;return p;}
        const auto& candidate=*w.candidate;const auto& layout=w.geometry->catalog().cityModules();size_t i=0;uint32_t glass=0,cut=0,ray=0;
        for(const auto& item:eval.cityPackets){
            if(item.rayOnly){++ray;continue;}if(item.glassCandidate){++glass;continue;}if(item.cutout){++cut;continue;}
            if(i>=candidate.instances.size()||i>=candidate.identities.size()){p->reason="City source selection changed";return p;}
            const auto& id=candidate.identities[i];const auto& inst=candidate.instances[i];
            if(id.module!=item.module||id.submesh!=item.submesh||id.placement!=item.placement||inst.materialSlice!=item.material||inst.buildingSeed!=item.seed||inst.flags!=item.shaderPart||item.module>=layout.modules.size()){p->reason="City source selection or LOD changed";return p;}
            const auto& bounds=layout.modules[item.module].bounds;double sum=0;
            for(int row=0;row<3;++row){double axis=std::abs(double(inst.world[4*row+3])-item.world[4*row+3]);
                for(int k=0;k<3;++k){double extent=std::max(std::abs(double(bounds[k])),std::abs(double(bounds[k+3])));axis+=std::abs(double(inst.world[4*row+k])-item.world[4*row+k])*extent;}
                sum+=axis*axis;
            }
            const double bound=std::sqrt(sum);if(!std::isfinite(bound)){p->reason="Non-finite city transform bound";return p;}p->maxDisplacement=std::max(p->maxDisplacement,bound);++i;
        }
        if(i!=candidate.instances.size()||i!=candidate.identities.size()||glass!=candidate.skippedGlass||cut!=candidate.skippedCutout||ray!=candidate.skippedRay){p->reason="City source selection or fallback classes changed";return p;}
        if(p->maxDisplacement>w.limits.maxWorldDisplacement){p->reason="City transform displacement exceeds bound";return p;}
        p->compatible=true;return p;
    }catch(const std::exception& e){p->reason=e.what();return p;}
}
std::shared_ptr<const RecentProof> RecentSchedule::prove(uint64_t token)const {auto work=captureProof(token);return work?computeProof(*work):nullptr;}
RecentWorker::RecentWorker(std::shared_ptr<const Geometry> g,RecentLimits l):schedule_(std::move(g),l){thread_=std::thread(&RecentWorker::run,this);}
RecentWorker::~RecentWorker(){{std::lock_guard lock(mutex_);stopped_=true;}wake_.notify_one();if(thread_.joinable())thread_.join();}
uint64_t RecentWorker::submit(const RecentRequest& r){std::lock_guard lock(mutex_);auto t=schedule_.submit(r);wake_.notify_one();return t;}
RecentResult RecentWorker::poll(uint64_t t,std::shared_ptr<const RecentProof> p)const {std::lock_guard lock(mutex_);return schedule_.poll(t,std::move(p));}
std::shared_ptr<const RecentProof> RecentWorker::prove(uint64_t t)const {std::optional<RecentProofWork> w;{std::lock_guard lock(mutex_);w=schedule_.captureProof(t);}return w?RecentSchedule::computeProof(*w):nullptr;}
void RecentWorker::run(){for(;;){std::optional<RecentJob> job;{std::unique_lock lock(mutex_);wake_.wait(lock,[&]{return stopped_||schedule_.hasWork();});if(stopped_)return;job=schedule_.take();}
    std::shared_ptr<const Frame> result;std::string error;try {boo::scene::Evaluation eval;boo::scene::EvaluationOptions opts;opts.aspect=float(job->request.width)/job->request.height;opts.traceCity=job->request.traceCity;
        if(boo::scene::evaluate(schedule_.geometry_->catalog(),job->request.frame,job->request.camera,eval,error,opts)){auto frame=std::make_shared<Frame>();if(schedule_.geometry_->prepare(eval,*frame,error))result=std::move(frame);}
    }catch(const std::exception& e){error=e.what();}
    {std::lock_guard lock(mutex_);schedule_.finish(*job,std::move(result),std::move(error));}wake_.notify_one();
}}
}
