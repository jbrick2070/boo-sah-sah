#import "ExactCityController.hpp"
#include <bit>
#include <cmath>
#include <stdexcept>
namespace macfilm::citycache {
namespace {
bool sameFloat(float a,float b){return std::bit_cast<uint32_t>(a)==std::bit_cast<uint32_t>(b);}
bool sameArray(const float* a,const float* b,size_t n){for(size_t i=0;i<n;++i)if(!sameFloat(a[i],b[i]))return false;return true;}
bool same(const ExactCityRequest& a,const ExactCityRequest& b){
    const auto& x=a.frame;const auto& y=b.frame;const auto& p=a.camera;const auto& q=b.camera;
    return a.width==b.width&&a.height==b.height&&a.timeline==b.timeline&&a.editionToken==b.editionToken&&a.timingValid==b.timingValid&&a.traceCity==b.traceCity&&
        x.samplePosition==y.samplePosition&&x.sampleRate==y.sampleRate&&x.playbackMode==y.playbackMode&&x.seeking==y.seeking&&x.randomSeed==y.randomSeed&&
        x.interactive.exploreActive==y.interactive.exploreActive&&sameFloat(x.interactive.blendWeight,y.interactive.blendWeight)&&x.interactive.aovMode==y.interactive.aovMode&&
        sameFloat(x.motionScale,y.motionScale)&&sameFloat(x.moodIrisAngle,y.moodIrisAngle)&&x.reducedFlash==y.reducedFlash&&x.edition==y.edition&&x.qualityPreset==y.qualityPreset&&
        sameArray(p.eye,q.eye,3)&&sameArray(p.target,q.target,3)&&sameArray(p.up,q.up,3)&&sameFloat(p.fovYRadians,q.fovYRadians)&&sameFloat(p.revealOpen01,q.revealOpen01)&&
        sameFloat(p.emissivePulse,q.emissivePulse)&&p.shotIndex==q.shotIndex&&sameFloat(p.focusDistance,q.focusDistance)&&sameFloat(p.focusWeight,q.focusWeight)&&
        sameFloat(p.rasterFocusDistance,q.rasterFocusDistance)&&sameFloat(p.anamorphicWeight,q.anamorphicWeight)&&p.insert==q.insert;
}
}
std::unique_ptr<ExactCityController> ExactCityController::create(id<MTLDevice> device,std::shared_ptr<const boo::scene::Catalog> catalog,std::string& error){
    error.clear();try {
        auto out=std::unique_ptr<ExactCityController>(new ExactCityController);
        out->geometry_=Geometry::create(std::move(catalog),error);if(!out->geometry_)return {};
        out->buffers_=MetalCityBuffers::create(device,out->geometry_,error);if(!out->buffers_)return {};
        out->worker_=std::make_unique<Worker>(out->geometry_);return out;
    }catch(const std::exception& e){error=e.what();return {};}
}
void ExactCityController::reset()noexcept{request_.reset();token_=0;lease_.reset();failure_.clear();}
ExactCityResult ExactCityController::step(const ExactCityRequest& request){
    if(!request.timingValid||!request.width||!request.height||request.frame.seeking||request.frame.transientNoticeText||request.frame.physxBodies ||
       bool(request.editionToken&1u)!=(request.frame.edition==boo::Edition::Midnight)){reset();return {ExactCityState::Fallback,0,{},"City cache requires matching edition, valid timing, viewport and owned non-seeking inputs"};}
    try {
        if(!request_||!same(*request_,request)){
            request_=request;lease_.reset();failure_.clear();boo::scene::EvaluationOptions options;options.aspect=float(request.width)/request.height;options.traceCity=request.traceCity;
            token_=worker_->submit(request.frame,request.camera,options);
        }
        if(!failure_.empty())return {ExactCityState::Failed,token_,{},failure_};
        if(lease_)return {ExactCityState::Ready,token_,lease_,{}};
        auto state=worker_->poll(token_);
        if(state.state==State::Pending)return {ExactCityState::Pending,token_,{},"Exact city preparation pending"};
        if(state.state!=State::Ready||!state.frame){failure_=state.error.empty()?"Exact city request failed or was superseded":state.error;return {ExactCityState::Failed,token_,{},failure_};}
        std::string error;lease_=buffers_->stage(std::move(state.frame),error);
        if(!lease_){failure_=error.empty()?"Exact city GPU staging failed":error;return {ExactCityState::Failed,token_,{},failure_};}
        return {ExactCityState::Ready,token_,lease_,{}};
    }catch(const std::exception& e){reset();return {ExactCityState::Failed,0,{},e.what()};}
}
}
