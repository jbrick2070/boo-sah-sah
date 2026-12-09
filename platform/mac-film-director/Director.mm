#import <CoreML/CoreML.h>
#import <Foundation/Foundation.h>
#include "Director.hpp"
#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <mutex>
#include <limits>
#include <thread>

namespace boo::mac {
namespace {
float clamp01(float x) { return std::clamp(x, 0.0f, 1.0f); }
bool infer(MLModel* model, const DirectorFeatureVector& fv, NeuralInferenceSample& sample, std::string& why) {
    for (float v : fv.values) if (!std::isfinite(v)) { why = "Non-finite director input"; return false; }
    NSError* error = nil;
    MLMultiArray* input = [[MLMultiArray alloc] initWithShape:@[@16] dataType:MLMultiArrayDataTypeFloat32 error:&error];
    if (!input) { why = error.localizedDescription.UTF8String ?: "Cannot allocate input"; return false; }
    for (NSUInteger i=0; i<16; ++i) input[i] = @(fv.values[i]);
    MLDictionaryFeatureProvider* provider = [[MLDictionaryFeatureProvider alloc] initWithDictionary:@{ @"features":input } error:&error];
    if (!provider) { why = error.localizedDescription.UTF8String ?: "Cannot prepare input"; return false; }
    auto start = std::chrono::steady_clock::now();
    id<MLFeatureProvider> prediction = [model predictionFromFeatures:provider error:&error];
    sample.latencyMs = std::chrono::duration<float, std::milli>(std::chrono::steady_clock::now()-start).count();
    MLMultiArray* output = [[prediction featureValueForName:@"director_out"] multiArrayValue];
    if (!output || output.count != 10) { why = error.localizedDescription.UTF8String ?: "Invalid output shape"; return false; }
    std::array<float,10> raw{};
    for (NSUInteger i=0; i<10; ++i) {
        raw[i] = output[i].floatValue;
        if (!std::isfinite(raw[i]) || raw[i] < -0.01f || raw[i] > 1.01f) { why = "Invalid model output"; return false; }
    }
    float sum=0; int best=0;
    for (int i=0;i<5;++i) { sum += raw[i]; if(raw[i]>raw[best]) best=i; }
    if (sum < .95f || sum > 1.05f) { why = "Invalid category probabilities"; return false; }
    sample.category = static_cast<DirectorCategory>(best);
    sample.confidence = clamp01(raw[best]);
    for (int i=0;i<5;++i) sample.controls[i]=clamp01(raw[i+5]);
    return true;
}
}
struct Director::Impl {
    mutable std::mutex mutex;
    std::condition_variable cv;
    std::thread worker;
    bool stop=false, haveFeatures=false, haveSample=false;
    uint64_t revision=0, completed=0;
    DirectorFeatureVector features{};
    NeuralInferenceSample sample{};
    std::chrono::steady_clock::time_point sampleTime{};
#ifdef BOO_DIRECTOR_TESTING
    bool freezeSampleForTest=false;
#endif
    Status status=Status::Loading;
    std::string detail="Loading Core ML model";
    ScriptedDirector scripted;
    DirectorMoodState smoothed{};
    bool initialized=false;
    double lastCategoryChange=-10;

    Impl(const std::string& path, uint64_t seed) {
        scripted.reset(seed);
        worker=std::thread([this,path] { run(path); });
    }
    ~Impl() {
        { std::lock_guard lock(mutex); stop=true; }
        cv.notify_all();
        if (worker.joinable()) worker.join();
    }
    void run(const std::string& path) {
        @autoreleasepool {
            NSError* error=nil;
            MLModelConfiguration* config=[[MLModelConfiguration alloc] init];
            config.computeUnits=MLComputeUnitsCPUAndNeuralEngine;
            NSURL* url=[NSURL fileURLWithPath:[NSString stringWithUTF8String:path.c_str()] isDirectory:YES];
            MLModel* model=[MLModel modelWithContentsOfURL:url configuration:config error:&error];
            {
                std::lock_guard lock(mutex);
                if (!model) { status=Status::Failed; detail=error.localizedDescription.UTF8String ?: "Model load failed"; return; }
                status=Status::Ready; detail="Core ML permits CPU and Neural Engine; execution device unverified";
            }
            std::unique_lock lock(mutex);
            while (!stop) {
                cv.wait(lock, [&]{ return stop || haveFeatures; });
                if (stop) break;
                auto input=features; auto currentRevision=revision;
                lock.unlock();
                NeuralInferenceSample result{}; std::string why;
                bool ok;
                @autoreleasepool { ok=infer(model,input,result,why); }
                lock.lock();
                if (!ok) { status=Status::Failed; detail=why; haveSample=false; break; }
                ++completed;
                if (revision==currentRevision
#ifdef BOO_DIRECTOR_TESTING
                    && !freezeSampleForTest
#endif
                ) { sample=result; sampleTime=std::chrono::steady_clock::now(); haveSample=true; }
                cv.wait_for(lock,std::chrono::milliseconds(200),[&]{ return stop; });
            }
            if (stop) status=Status::Stopped;
        }
    }
};
Director::Director(const std::string& path,uint64_t seed):impl_(std::make_unique<Impl>(path,seed)) {}
Director::~Director()=default;
#ifdef BOO_DIRECTOR_TESTING
void Director::freezeAndExpireSampleForTest(bool freeze) {
    std::lock_guard lock(impl_->mutex);
    impl_->freezeSampleForTest=freeze;
    if (freeze && impl_->haveSample) impl_->sampleTime=std::chrono::steady_clock::now()-std::chrono::seconds(2);
}
#endif
void Director::reset(uint64_t seed) {
    auto& p=*impl_;
    { std::lock_guard lock(p.mutex); ++p.revision; p.haveFeatures=false; p.haveSample=false; }
    p.scripted.reset(seed); p.initialized=false; p.lastCategoryChange=-10;
}
Director::Telemetry Director::telemetry() const {
    std::lock_guard lock(impl_->mutex);
    const double age=impl_->haveSample ? std::chrono::duration<double,std::milli>(std::chrono::steady_clock::now()-impl_->sampleTime).count() : std::numeric_limits<double>::infinity();
    return {impl_->status,impl_->completed,impl_->sample.latencyMs,impl_->haveSample && age<=1000.0,age,impl_->detail};
}
DirectorMoodState Director::evaluate(const FrameContext& ctx,const SceneCue* cue) {
    auto& p=*impl_;
    auto target=p.scripted.evaluate(ctx,cue);
    auto features=p.scripted.buildFeatures(ctx,cue);
    {
        std::lock_guard lock(p.mutex);
        if (ctx.seeking) { ++p.revision; p.haveSample=false; }
        p.features=features; p.haveFeatures=true;
        const double age=p.haveSample ? std::chrono::duration<double,std::milli>(std::chrono::steady_clock::now()-p.sampleTime).count() : std::numeric_limits<double>::infinity();
        if (p.haveSample && age>1000.0) p.haveSample=false;
        if (p.haveSample && p.status==Status::Ready) {
            target.category=p.sample.category; target.confidence=p.sample.confidence;
            target.bloomStrength=p.sample.controls[0]; target.irisAngle=p.sample.controls[1];
            target.lightTension=p.sample.controls[2]; target.spectralShift=p.sample.controls[3];
            target.cutAccent=p.sample.controls[4]; target.isScriptedFallback=false;
            if (cue && !cue->allowDirectorModulation) {
                target.bloomStrength=.4f; target.irisAngle=.5f; target.lightTension=.35f;
                target.spectralShift=.2f; target.cutAccent=0;
            }
        }
    }
    p.cv.notify_one();
    if (!p.initialized || ctx.seeking) {
        p.smoothed=target; p.lastCategoryChange=ctx.filmTimeSeconds; p.initialized=true; return p.smoothed;
    }
    if (target.category!=p.smoothed.category && std::abs(ctx.filmTimeSeconds-p.lastCategoryChange)>=1.5) {
        p.smoothed.category=target.category; p.lastCategoryChange=ctx.filmTimeSeconds;
    }
    float dt=static_cast<float>(std::clamp(ctx.dtSeconds,0.0,0.1));
    float alpha=clamp01(1.0f-std::exp(-6.0f*(dt>0 ? dt : 1.0f/60.0f)));
    auto lerp=[&](float a,float b){ return clamp01(a+(b-a)*alpha); };
    p.smoothed.bloomStrength=lerp(p.smoothed.bloomStrength,target.bloomStrength);
    p.smoothed.irisAngle=lerp(p.smoothed.irisAngle,target.irisAngle);
    p.smoothed.lightTension=lerp(p.smoothed.lightTension,target.lightTension);
    p.smoothed.spectralShift=lerp(p.smoothed.spectralShift,target.spectralShift);
    p.smoothed.cutAccent=lerp(p.smoothed.cutAccent,target.cutAccent);
    p.smoothed.confidence=target.confidence; p.smoothed.isScriptedFallback=target.isScriptedFallback;
    return p.smoothed;
}
}
