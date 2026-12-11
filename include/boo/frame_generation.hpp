#pragma once

#include "boo/api.hpp"
#include <cstdint>
#include <memory>

struct ID3D12Device;
struct ID3D12GraphicsCommandList;
struct ID3D12Resource;

namespace boo {
struct M1CameraState;

struct ReflexHardwareReport {
    bool valid = false;
    float totalPcLatencyMs = 0.0f;
    float simMs = 0.0f;
    float renderSubmitMs = 0.0f;
    float gpuRenderMs = 0.0f;
    float queueWaitMs = 0.0f;
};

struct FrameGenerationStats {
    RendererFeatureState state = RendererFeatureState::Unavailable;
    RendererFeatureState reflexState = RendererFeatureState::Unavailable;
    uint32_t generatedPerFrame = 0, maxGeneratedPerFrame = 0, framesActuallyPresented = 0;
    double renderedFps = 0, displayedFps = 0;
    bool latewarpSupported = false;   // True when official signed sl.latewarp.dll is active
    bool latewarpActive = false;      // True when official NVIDIA Reflex 2 Latewarp ran this frame
    bool fgSuspendedForWarp = false;  // True when DLSS-G yielded to Reflex 2 Frame Warp
    ReflexHardwareReport reflexReport{};
};

class FrameGeneration {
public:
    FrameGeneration();
    ~FrameGeneration();
    void load();
    void shutdown();
    bool attach(ID3D12Device* device);
    bool upgrade(void** native);
    void disablePresentation();
    void beginSimulation(FrameGenerationMode mode, ReflexMode reflex,
                         bool exploreActive = false, bool reflexAbActive = false,
                         bool pausedAccumulating = false);
    void recordInputSample();
    void recordCameraConstructed(const M1CameraState& camera, uint32_t width, uint32_t height);
    void endSimulation();
    void beginRender();
    void beginLateWarpRender();
    void endLateWarpRender();
    void beforePresent(bool lateWarpActive = false);
    void afterPresent(bool presented, bool lateWarpActive = false);
    void invalidate();
    bool needsInputs() const noexcept;
    bool isLatewarpSupported() const noexcept;
    FrameGenerationStats stats() const noexcept;
    void scene(const M1CameraState& camera, ID3D12Resource* depth, ID3D12Resource* motion,
               uint32_t width, uint32_t height, const float* jitter, bool reset);
    bool hasScene() const noexcept;
    void tag(ID3D12GraphicsCommandList* cmd, ID3D12Resource* hudless, ID3D12Resource* uiAlpha);
private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};
} // namespace boo
