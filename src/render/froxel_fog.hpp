#pragma once

#include "boo/api.hpp"

#include <cstdint>
#include <memory>
#include <string>

namespace boo {

class D3D12Context;
class PipelineCompiler;

struct FroxelFogFrameParams {
    float eye[3]{};
    float fovYRadians = 0.86f;
    float right[3]{1.0f, 0.0f, 0.0f};
    float aspect = 16.0f / 9.0f;
    float up[3]{0.0f, 1.0f, 0.0f};
    float forward[3]{0.0f, 0.0f, 1.0f};
    float sunDir[3]{0.36f, 0.52f, -0.78f};
    float daylight = 0.0f;
    float sunRadiance[3]{};
    float time = 0.0f;
    float ambientSky[3]{};
    float densityScale = 1.0f;
    float taipeiKit[4]{18.5f, 0.0f, 60.0f, 1.0f};
    uint32_t act = 2u;
    uint32_t showFlags = 0u;
    uint32_t canvasW = 0u;
    uint32_t canvasH = 0u;
    bool practicalLightsEnabled = false;
    bool harborBroadSkylight = false;
    bool reducedMotion = false;
    bool weatherLightingEnabled = false;
    float audioLow = 0.0f;
};

// Stateless 96x54x48 HG+Draine volumetric froxel fog pass (Phase 2B).
// Volumes are allocated lazily on the first admitted frame with non-sticky soft-cap VRAM admission.
class FroxelFogPass {
public:
    static constexpr uint32_t kGridW = 96u;
    static constexpr uint32_t kGridH = 54u;
    static constexpr uint32_t kGridD = 48u;

    explicit FroxelFogPass(D3D12Context& d3d);
    ~FroxelFogPass();
    FroxelFogPass(const FroxelFogPass&) = delete;
    FroxelFogPass& operator=(const FroxelFogPass&) = delete;

    // Adapter policy (Astra tie-break): default-on only on measured/passing adapters (RTX 5080 Laptop);
    // unmeasured DXR 1.1 + >= 8 GiB VRAM adapters default to analytic fog unless forceFroxelFog is set.
    static bool adapterAdmitted(const D3D12Context& d3d, QualityPresetId preset, bool forceFroxelFog) noexcept;

    // Starts compiling the 4 compute PSOs (asynchronously when compiler != nullptr) without allocating
    // 3D volumes. Must be paired with finishPipelinePrewarm() on the main thread after compiler->waitAll().
    bool beginPipelinePrewarm(PipelineCompiler* compiler);

    // Finalizes deferred root signature + parallel PSDB-miss fallback retries, frees temporary bytecode,
    // and allocates the descriptor heap + 2 KiB constant buffer (still zero 3D volume VRAM).
    bool finishPipelinePrewarm(PipelineCompiler* retryCompiler = nullptr);

    // Ensures compute pipelines, lazy 3D volumes (soft-cap admitted, non-sticky), and canvas views
    // (rebound on canvasGeneration change). Returns true iff this draw may run froxel fog.
    bool prepare(uint64_t softVramLimitBytes, void* sceneHdr, void* sceneDepth, uint64_t canvasGeneration);

    // Records all 6 compute dispatches (Inject -> Filter X/Y/Z -> Integrate -> Composite).
    // Expects sceneHdr and sceneDepth in PIXEL_SHADER_RESOURCE on entry, and restores both to
    // PIXEL_SHADER_RESOURCE on exit. Caller restores M1 descriptor heap afterward.
    bool record(void* commandList,
                const FroxelFogFrameParams& params,
                uint32_t slot,
                bool isComparison,
                uint64_t tlasGpuVa,
                uint64_t cityLightsGpuVa,
                uint64_t cityLightCellsGpuVa);

    bool pipelinesReady() const noexcept;
    bool volumesAllocated() const noexcept;
    uint64_t dispatchCount() const noexcept;
    uint64_t allocatedVolumeBytes() const noexcept;

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

} // namespace boo
