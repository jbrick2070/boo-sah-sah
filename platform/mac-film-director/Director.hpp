#pragma once

#include "boo/director.hpp"
#include <memory>
#include <string>

namespace boo::mac {
// Call evaluate/reset from one owner thread. Loading and inference run on a worker.
// `modelPath` must name a compiled .mlmodelc directory.
class Director {
public:
    enum class Status { Loading, Ready, Failed, Stopped };
    struct Telemetry {
        Status status = Status::Loading;
        uint64_t completed = 0;
        double lastInferenceMs = 0;
        bool hasCurrentSample = false;
        double sampleAgeMs = 0;
        std::string detail;
    };
    Director(const std::string& modelPath, uint64_t seed);
    ~Director();
    Director(const Director&) = delete;
    Director& operator=(const Director&) = delete;
    DirectorMoodState evaluate(const FrameContext&, const SceneCue*);
    void reset(uint64_t seed);
    Telemetry telemetry() const;
#ifdef BOO_DIRECTOR_TESTING
    // Test-only deterministic stand-in for an indefinitely stalled request.
    void freezeAndExpireSampleForTest(bool freeze);
#endif
private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};
}
