#import <CoreML/CoreML.h>
#import <Foundation/Foundation.h>
#include "Director.hpp"
#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <thread>

namespace {
void require(bool ok, const char* message) {
    if (!ok) { std::fprintf(stderr, "FAIL: %s\n", message); std::exit(1); }
}
bool near(float a, float b, float tolerance = 0.0001f) { return std::abs(a-b) < tolerance; }

template<class F> bool waitUntil(F predicate, int milliseconds = 10000) {
    auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(milliseconds);
    while (std::chrono::steady_clock::now() < deadline) {
        if (predicate()) return true;
        std::this_thread::sleep_for(std::chrono::milliseconds(10));
    }
    return predicate();
}

std::array<float, 10> directPrediction(const char* path, const boo::DirectorFeatureVector& features) {
    NSError* error = nil;
    MLModelConfiguration* config = [MLModelConfiguration new];
    config.computeUnits = MLComputeUnitsCPUOnly;
    MLModel* model = [MLModel modelWithContentsOfURL:[NSURL fileURLWithPath:@(path)] configuration:config error:&error];
    require(model != nil, "load independent Core ML reference");
    MLMultiArray* input = [[MLMultiArray alloc] initWithShape:@[@16] dataType:MLMultiArrayDataTypeFloat32 error:&error];
    require(input != nil, "allocate reference input");
    for (NSUInteger i=0; i<16; ++i) input[i] = @(features.values[i]);
    auto* provider = [[MLDictionaryFeatureProvider alloc] initWithDictionary:@{@"features":input} error:&error];
    auto output = [[model predictionFromFeatures:provider error:&error] featureValueForName:@"director_out"].multiArrayValue;
    require(output != nil && output.count == 10, "independent reference prediction");
    std::array<float, 10> result{};
    for (NSUInteger i=0; i<10; ++i) result[i] = output[i].floatValue;
    return result;
}
}

int main(int argc, char** argv) {
    @autoreleasepool {
        require(argc == 2, "supply compiled Core ML model path");
        constexpr uint64_t seed = 266203;
        boo::FrameContext frame{};
        frame.filmTimeSeconds = 105;
        frame.samplePosition = 105 * 48000;
        frame.actIndex = 2;
        frame.actProgress = .38f;
        frame.audioEnvelope = .4f;
        frame.dtSeconds = 1.0/60.0;
        boo::SceneCue cue{};
        boo::mac::Director director(argv[1], seed);
        require(waitUntil([&]{ auto t=director.telemetry(); return t.status != boo::mac::Director::Status::Loading; }), "model loading finishes");
        require(director.telemetry().status == boo::mac::Director::Status::Ready, "model loaded");

        boo::ScriptedDirector scripted;
        scripted.reset(seed);
        auto baseline = scripted.evaluate(frame, &cue);
        auto expected = directPrediction(argv[1], scripted.buildFeatures(frame, &cue));
        auto first = director.evaluate(frame, &cue);
        require(first.isScriptedFallback, "scripted fallback while waiting for first inference");
        require(near(first.bloomStrength, baseline.bloomStrength), "fallback follows original scripted director");
        require(waitUntil([&]{ return director.telemetry().hasCurrentSample; }), "background inference completes");
        auto second = director.evaluate(frame, &cue);
        float alpha = 1.0f - std::exp(-6.0f/60.0f);
        require(!second.isScriptedFallback, "completed inference selected");
        require(near(second.bloomStrength, baseline.bloomStrength + (expected[5]-baseline.bloomStrength)*alpha), "Core ML bloom and source smoothing");
        require(near(second.irisAngle, baseline.irisAngle + (expected[6]-baseline.irisAngle)*alpha), "Core ML iris and source smoothing");
        require(near(second.lightTension, baseline.lightTension + (expected[7]-baseline.lightTension)*alpha), "Core ML light and source smoothing");
        require(near(second.spectralShift, baseline.spectralShift + (expected[8]-baseline.spectralShift)*alpha), "Core ML spectral and source smoothing");
        require(near(second.cutAccent, baseline.cutAccent + (expected[9]-baseline.cutAccent)*alpha), "Core ML cut and source smoothing");
        require(near(second.confidence, *std::max_element(expected.begin(), expected.begin()+5)), "category confidence from model");
        director.freezeAndExpireSampleForTest(true);
        require(!director.telemetry().hasCurrentSample, "expired neural sample was reported current");
        require(director.evaluate(frame,&cue).isScriptedFallback, "stalled inference did not fall back to scripted direction");
        director.freezeAndExpireSampleForTest(false);

        frame.seeking = true;
        frame.filmTimeSeconds = 175;
        frame.samplePosition = 175 * 48000;
        cue.allowDirectorModulation = false;
        auto sought = director.evaluate(frame, &cue);
        require(sought.isScriptedFallback, "seek discards prior sample before selecting output");
        require(near(sought.bloomStrength, .4f) && near(sought.irisAngle, .5f) && near(sought.lightTension, .35f) && near(sought.spectralShift, .2f) && near(sought.cutAccent, 0), "seek fallback respects no-modulation cue");
        frame.seeking = false;
        require(waitUntil([&]{ return director.telemetry().hasCurrentSample; }), "post-seek inference completes");
        auto protectedCue = director.evaluate(frame, &cue);
        require(!protectedCue.isScriptedFallback, "post-seek sample selected");
        require(near(protectedCue.bloomStrength, .4f) && near(protectedCue.irisAngle, .5f) && near(protectedCue.lightTension, .35f) && near(protectedCue.spectralShift, .2f) && near(protectedCue.cutAccent, 0), "neural result respects no-modulation cue");
        director.reset(seed);
        require(!director.telemetry().hasCurrentSample, "reset clears prior sample");
        require(director.evaluate(frame, &cue).isScriptedFallback, "reset returns to scripted warmup");

        boo::mac::Director missing("/nonexistent/boo-director-model.mlmodelc", seed);
        require(waitUntil([&]{ return missing.telemetry().status == boo::mac::Director::Status::Failed; }), "missing model reported");
        require(missing.evaluate(frame, &cue).isScriptedFallback, "missing model keeps scripted fallback");
        std::printf("PASS: background Core ML inference, source smoothing, seek/reset, cue guard and missing-model fallback\n");
    }
}
