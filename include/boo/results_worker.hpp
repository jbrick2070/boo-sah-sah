#pragma once

#include "boo/results_benchmark.hpp"
#include <memory>
#include <string>

namespace boo {
enum class ResultsWorkerState { idle, starting, running, completed, cancelled, timedOut, failed };

class ResultsWorker {
public:
    ResultsWorker();
    ~ResultsWorker();
    ResultsWorker(const ResultsWorker&) = delete;
    ResultsWorker& operator=(const ResultsWorker&) = delete;

    // One attempt per instance. A previous child must have exited before another can run.
    bool start(const BenchmarkRequest& request);
    void cancel();
    ResultsWorkerState poll();
    BenchmarkSnapshot snapshot() const;
    std::shared_ptr<const RenderTestImage> image() const;
    // Test-only: Win32 event signaled by the supervisor thread right after storing a GraphicsReset snapshot.
    void setResetStoredEventForTest(std::wstring eventName);
private:
    struct Shared;
    std::shared_ptr<Shared> shared_;
};

// Dispatch before viewer startup. Private children inherit only the request mapping and progress pipe.
int runResultsWorkerIfRequested(int argc, char** argv);
} // namespace boo
