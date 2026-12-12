#pragma once

#include "boo/api.hpp"
#include <array>
#include <cstddef>
#include <cstdint>
#include <memory>

struct ID3D12Device;
struct ID3D12GraphicsCommandList;
struct ID3D12Resource;

namespace boo {
struct M1CameraState;
struct FrameGenerationStats {
    RendererFeatureState state=RendererFeatureState::Unavailable;
    RendererFeatureState reflexState=RendererFeatureState::Unavailable;
    uint32_t generatedPerFrame=0, maxGeneratedPerFrame=0, framesActuallyPresented=0;
    double renderedFps=0, displayedFps=0;
    ReflexMode effectiveReflex=ReflexMode::Off;
    const char* reflexReason="not_built"; // Stable diagnostic code, string literals only.
    uint32_t pclMessage=0;
    double simToGpuMs=0, simToGpuAvgMs=0, simToGpuP95Ms=0;
    uint32_t reflexSamples=0;
    static constexpr std::size_t latencyWindowSize=64;
    using LatencyWindow=std::array<double,latencyWindowSize>;
    void setLatencySamples(LatencyWindow byFrameAge) noexcept;
    void clearLatency() noexcept {
        simToGpuMs=simToGpuAvgMs=simToGpuP95Ms=0;
        reflexSamples=0;
    }
};

// The driver returns a history, including reports from before a mode change.
// Only the simulation-to-render interval is defined by these two timestamps.
constexpr double reflexSimToGpuMs(uint64_t frame, uint64_t epoch, uint64_t current,
                                 uint64_t simStartUs, uint64_t gpuEndUs) noexcept {
    if (!frame || frame < epoch || frame > current || current - frame >= FrameGenerationStats::latencyWindowSize ||
        !simStartUs || gpuEndUs <= simStartUs) return 0;
    return static_cast<double>(gpuEndUs - simStartUs) / 1000.0;
}

constexpr bool frameGenerationReady(FrameGenerationMode mode, bool supported,
                                    bool hasToken, RendererFeatureState reflexState) noexcept {
    return mode != FrameGenerationMode::Off && supported && hasToken &&
           reflexState == RendererFeatureState::Active;
}

class FrameGeneration {
public:
    FrameGeneration();
    ~FrameGeneration();
    void load();
    void bypass(const char* reason) noexcept;
    void shutdown();
    bool attach(ID3D12Device* device);
    bool upgrade(void** native);
    void disablePresentation();
    void beginSimulation(FrameGenerationMode mode,ReflexMode reflex);
    void recordInputMarkers(bool ping, bool triggerFlash);
    void endSimulation();
    void beginRender();
    void beforePresent();
    void afterPresent(bool presented, bool deviceFailed=false);
    void invalidate();
    bool needsNativeRecovery() const noexcept;
    bool needsInputs() const noexcept;
    FrameGenerationStats stats() const noexcept;
    void scene(const M1CameraState& camera,ID3D12Resource* depth,ID3D12Resource* motion,
               uint32_t width,uint32_t height,const float* jitter,bool reset);
    bool hasScene() const noexcept;
    void tag(ID3D12GraphicsCommandList* cmd,ID3D12Resource* hudless,ID3D12Resource* uiAlpha);
private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};
}
