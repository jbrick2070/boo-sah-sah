#include "froxel_fog.hpp"

#include "boo/logging.hpp"
#include "boo/pipeline_compiler.hpp"
#include "boo/render.hpp"
#include "boo/startup_progress.hpp"
#include "boo/d3d12_psdb_helpers.hpp"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <d3d12.h>
#include <wrl/client.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <fstream>
#include <vector>

namespace boo {
namespace {
using Microsoft::WRL::ComPtr;

// Must match FroxelFogCB in assets/shaders/froxel_fog.hlsl (256 bytes exact).
struct alignas(16) GpuFroxelFogCB {
    float eye[3]{};           float tanHalfFovY = 0.46f;
    float right[3]{};         float aspect = 16.0f / 9.0f;
    float up[3]{};            float zNear = 0.1f;
    float forward[3]{};       float zFar = 90.0f;
    float sunDir[3]{};        float daylight = 0.0f;
    float sunRadiance[3]{};   float time = 0.0f;
    float ambientSky[3]{};    float densityScale = 1.0f;
    float phaseParams[4]{};
    float taipeiKit[4]{};
    float fogTint[3]{1.0f, 1.0f, 1.0f}; float unitsPerMeter = 1.0f;
    uint32_t act = 2u;
    uint32_t showFlags = 0u;
    uint32_t canvasW = 0u;
    uint32_t canvasH = 0u;
    uint32_t fogFlags = 0u;
    float audioLow = 0.0f;
    uint32_t pad0 = 0u;
    uint32_t pad1 = 0u;
    float padVec[16]{};
};
static_assert(sizeof(GpuFroxelFogCB) == 256, "GpuFroxelFogCB must match 256-byte HLSL cbuffer alignment");

constexpr uint32_t kNumCbSlices = 8u; // 4 slots (3 swapchain + 1 headless) * 2 (canonical + comparison)
constexpr uint32_t kFogHeapDescriptors = 8u;
constexpr uint32_t kFogRootSignatureDwords = 2u + 2u + 2u + 2u + 1u + 1u + 1u + 1u + 1u;
static_assert(kFogRootSignatureDwords == 13u, "FroxelFog compute root signature must be exactly 13 DWORDs");

void transition(ID3D12GraphicsCommandList* cmd,
                ID3D12Resource* res,
                D3D12_RESOURCE_STATES before,
                D3D12_RESOURCE_STATES after) {
    if (!res || before == after) return;
    D3D12_RESOURCE_BARRIER b{};
    b.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
    b.Transition.pResource = res;
    b.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
    b.Transition.StateBefore = before;
    b.Transition.StateAfter = after;
    cmd->ResourceBarrier(1u, &b);
}

std::vector<char> loadShaderBytes(const char* relativePath) {
    const auto path = resolveResourcePath(relativePath);
    std::ifstream file(path, std::ios::binary);
    if (!file) return {};
    std::vector<char> bytes((std::istreambuf_iterator<char>(file)), {});
    startupAssetLoaded(path);
    return bytes;
}

D3D12_RESOURCE_DESC makeFogVolumeDesc() {
    D3D12_RESOURCE_DESC d{};
    d.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE3D;
    d.Alignment = 0;
    d.Width = FroxelFogPass::kGridW;
    d.Height = FroxelFogPass::kGridH;
    d.DepthOrArraySize = static_cast<UINT16>(FroxelFogPass::kGridD);
    d.MipLevels = 1;
    d.Format = DXGI_FORMAT_R16G16B16A16_FLOAT;
    d.SampleDesc.Count = 1;
    d.SampleDesc.Quality = 0;
    d.Layout = D3D12_TEXTURE_LAYOUT_UNKNOWN;
    d.Flags = D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS;
    return d;
}

} // namespace

struct FroxelFogPass::Impl {
    explicit Impl(D3D12Context& ctx) : d3d(ctx) {}

    D3D12Context& d3d;
    bool capabilityChecked = false;
    bool capabilitySupported = false;
    bool pipelineAttempted = false;
    bool prewarmPending = false;
    bool prewarmDeferRs = false;
    bool pipelinesReady = false;
    bool volumesReady = false;
    uint64_t volumeBytes = 0;
    uint64_t dispatches = 0;

    ComPtr<ID3D12RootSignature> rootSig;
    ComPtr<ID3D12PipelineState> psoInject;
    ComPtr<ID3D12PipelineState> psoFilter;
    ComPtr<ID3D12PipelineState> psoIntegrate;
    ComPtr<ID3D12PipelineState> psoComposite;

    ComPtr<ID3DBlob> prewarmRootBlob;
    std::array<std::vector<char>, 4u> prewarmCodes;

    ComPtr<ID3D12DescriptorHeap> heap;
    ComPtr<ID3D12Resource> volA;
    ComPtr<ID3D12Resource> volB;
    ComPtr<ID3D12Resource> cbUpload;
    uint8_t* cbMapped = nullptr;

    ID3D12Resource* boundHdr = nullptr;
    ID3D12Resource* boundDepth = nullptr;
    uint64_t boundGeneration = 0;

    bool checkCapabilities(ID3D12Device* dev) {
        if (capabilityChecked) return capabilitySupported;
        capabilityChecked = true;
        if (!dev) return false;

        D3D12_FEATURE_DATA_D3D12_OPTIONS opts{};
        if (FAILED(dev->CheckFeatureSupport(D3D12_FEATURE_D3D12_OPTIONS, &opts, sizeof(opts))) ||
            !opts.TypedUAVLoadAdditionalFormats) {
            BOO_LOG_INFO("FroxelFog", "RGBA16F typed UAV load unsupported; using analytic fog.");
            return false;
        }
        D3D12_FEATURE_DATA_FORMAT_SUPPORT fmt{};
        fmt.Format = DXGI_FORMAT_R16G16B16A16_FLOAT;
        if (FAILED(dev->CheckFeatureSupport(D3D12_FEATURE_FORMAT_SUPPORT, &fmt, sizeof(fmt)))) {
            return false;
        }
        constexpr UINT kNeed = D3D12_FORMAT_SUPPORT2_UAV_TYPED_LOAD | D3D12_FORMAT_SUPPORT2_UAV_TYPED_STORE;
        if ((fmt.Support2 & kNeed) != kNeed) {
            BOO_LOG_INFO("FroxelFog", "R16G16B16A16_FLOAT lacks UAV typed load/store; using analytic fog.");
            return false;
        }
        D3D12_FEATURE_DATA_D3D12_OPTIONS5 opts5{};
        if (FAILED(dev->CheckFeatureSupport(D3D12_FEATURE_D3D12_OPTIONS5, &opts5, sizeof(opts5))) ||
            opts5.RaytracingTier < D3D12_RAYTRACING_TIER_1_1) {
            BOO_LOG_INFO("FroxelFog", "DXR 1.1 inline RayQuery unavailable; using analytic fog.");
            return false;
        }
        capabilitySupported = true;
        return true;
    }

    static constexpr std::array<const char*, 4u> kShaderPaths = {
        "assets/shaders/froxel_fog_inject_cs.cso",
        "assets/shaders/froxel_fog_filter_cs.cso",
        "assets/shaders/froxel_fog_integrate_cs.cso",
        "assets/shaders/froxel_fog_composite_cs.cso",
    };

    void clearPrewarmTemps() noexcept {
        prewarmRootBlob.Reset();
        for (auto& code : prewarmCodes) {
            code.clear();
            code.shrink_to_fit();
        }
    }

    ComPtr<ID3D12PipelineState>* psoSlot(size_t index) noexcept {
        switch (index) {
            case 0u: return &psoInject;
            case 1u: return &psoFilter;
            case 2u: return &psoIntegrate;
            case 3u: return &psoComposite;
            default: return nullptr;
        }
    }

    bool beginPipelinePrewarm(ID3D12Device* dev, PipelineCompiler* compiler) {
        if (pipelinesReady) return true;
        if (pipelineAttempted) return false;
        pipelineAttempted = true;
        if (!dev || !checkCapabilities(dev)) return false;

        // 13-DWORD compute root signature:
        // [0] Root CBV b0 (2)
        // [1] Root SRV t0 TLAS (2)
        // [2] Root SRV t1 lights (2)
        // [3] Root SRV t2 cells (2)
        // [4] Table SRV t3 volumeIn (1)
        // [5] Table SRV t4 sceneDepth (1)
        // [6] Table UAV u0 volumeOut (1)
        // [7] Table UAV u1 sceneHdr (1)
        // [8] Root 32-bit constant b1 filterAxis (1)
        D3D12_DESCRIPTOR_RANGE rVolSrv{D3D12_DESCRIPTOR_RANGE_TYPE_SRV, 1u, 3u, 0u, 0u};
        D3D12_DESCRIPTOR_RANGE rDepSrv{D3D12_DESCRIPTOR_RANGE_TYPE_SRV, 1u, 4u, 0u, 0u};
        D3D12_DESCRIPTOR_RANGE rVolUav{D3D12_DESCRIPTOR_RANGE_TYPE_UAV, 1u, 0u, 0u, 0u};
        D3D12_DESCRIPTOR_RANGE rHdrUav{D3D12_DESCRIPTOR_RANGE_TYPE_UAV, 1u, 1u, 0u, 0u};

        D3D12_ROOT_PARAMETER params[9]{};
        params[0].ParameterType = D3D12_ROOT_PARAMETER_TYPE_CBV;
        params[0].Descriptor = {0u, 0u};
        params[1].ParameterType = D3D12_ROOT_PARAMETER_TYPE_SRV;
        params[1].Descriptor = {0u, 0u};
        params[2].ParameterType = D3D12_ROOT_PARAMETER_TYPE_SRV;
        params[2].Descriptor = {1u, 0u};
        params[3].ParameterType = D3D12_ROOT_PARAMETER_TYPE_SRV;
        params[3].Descriptor = {2u, 0u};
        params[4].ParameterType = D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;
        params[4].DescriptorTable = {1u, &rVolSrv};
        params[5].ParameterType = D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;
        params[5].DescriptorTable = {1u, &rDepSrv};
        params[6].ParameterType = D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;
        params[6].DescriptorTable = {1u, &rVolUav};
        params[7].ParameterType = D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;
        params[7].DescriptorTable = {1u, &rHdrUav};
        params[8].ParameterType = D3D12_ROOT_PARAMETER_TYPE_32BIT_CONSTANTS;
        params[8].Constants = {1u, 0u, 1u};

        D3D12_STATIC_SAMPLER_DESC sampler{};
        sampler.Filter = D3D12_FILTER_MIN_MAG_MIP_LINEAR;
        sampler.AddressU = sampler.AddressV = sampler.AddressW = D3D12_TEXTURE_ADDRESS_MODE_CLAMP;
        sampler.MaxLOD = D3D12_FLOAT32_MAX;
        sampler.MaxAnisotropy = 1u;
        sampler.ComparisonFunc = D3D12_COMPARISON_FUNC_ALWAYS;
        sampler.ShaderRegister = 0u;
        sampler.ShaderVisibility = D3D12_SHADER_VISIBILITY_ALL;

        D3D12_ROOT_SIGNATURE_DESC rsDesc{};
        rsDesc.NumParameters = 9u;
        rsDesc.pParameters = params;
        rsDesc.NumStaticSamplers = 1u;
        rsDesc.pStaticSamplers = &sampler;
        rsDesc.Flags = D3D12_ROOT_SIGNATURE_FLAG_NONE;

        ComPtr<ID3DBlob> errBlob;
        prewarmDeferRs = hasActiveExplicitPsdb(dev);
        if (FAILED(D3D12SerializeRootSignature(&rsDesc, D3D_ROOT_SIGNATURE_VERSION_1, &prewarmRootBlob, &errBlob))) {
            BOO_LOG_WARN("FroxelFog", "Failed to serialize froxel fog compute root signature.");
            clearPrewarmTemps();
            return false;
        }
        if (!prewarmDeferRs &&
            FAILED(createRootSignatureForPsdb(dev, 0u, prewarmRootBlob->GetBufferPointer(),
                                              prewarmRootBlob->GetBufferSize(), IID_PPV_ARGS(&rootSig)))) {
            clearPrewarmTemps();
            return false;
        }

        // Load all 4 .cso bytecodes on the main thread so startupAssetLoaded() stays main-thread-only
        // and buffers remain immutable until finishPipelinePrewarm() runs after waitAll().
        for (size_t i = 0u; i < kShaderPaths.size(); ++i) {
            prewarmCodes[i] = loadShaderBytes(kShaderPaths[i]);
            if (prewarmCodes[i].empty()) {
                BOO_LOG_WARN("FroxelFog", std::string("Missing shader bytecode: ") + kShaderPaths[i]);
                clearPrewarmTemps();
                return false;
            }
        }

        ID3D12RootSignature* const rsPtr = rootSig.Get(); // nullptr when prewarmDeferRs is true
        const void* const blobPtr = prewarmRootBlob->GetBufferPointer();
        const size_t blobSize = prewarmRootBlob->GetBufferSize();

        for (size_t i = 0u; i < kShaderPaths.size(); ++i) {
            const char* const relPath = kShaderPaths[i];
            const char* const codePtr = prewarmCodes[i].data();
            const size_t codeSize = prewarmCodes[i].size();
            ComPtr<ID3D12PipelineState>* const outPtr = psoSlot(i);
            auto compileOne = [dev, rsPtr, blobPtr, blobSize, codePtr, codeSize, outPtr]() -> HRESULT {
                D3D12_COMPUTE_PIPELINE_STATE_DESC cpd{};
                cpd.pRootSignature = rsPtr;
                cpd.CS = {codePtr, codeSize};
                return createComputePipelineStateWithSerializedRootSig(
                    dev, &cpd, blobPtr, blobSize, IID_PPV_ARGS(outPtr->ReleaseAndGetAddressOf()));
            };
            if (compiler) {
                compiler->start(relPath, codeSize, [compileOne]() -> bool {
                    (void)compileOne();
                    return true; // Optional fog pass never faults startup.
                });
            } else {
                (void)compileWhilePainting(relPath, codeSize, [&]() { return static_cast<long>(compileOne()); });
            }
        }

        prewarmPending = true;
        return true;
    }

    bool finishPipelinePrewarm(ID3D12Device* dev, PipelineCompiler* retryCompiler) {
        if (!prewarmPending) return pipelinesReady;
        prewarmPending = false;
        struct TempCleanup {
            Impl& self;
            ~TempCleanup() { self.clearPrewarmTemps(); }
        } cleanup{*this};

        if (!dev || !prewarmRootBlob) return false;

        if (!rootSig &&
            FAILED(createRootSignatureForPsdb(dev, 0u, prewarmRootBlob->GetBufferPointer(),
                                              prewarmRootBlob->GetBufferSize(), IID_PPV_ARGS(&rootSig)))) {
            psoInject.Reset();
            psoFilter.Reset();
            psoIntegrate.Reset();
            psoComposite.Reset();
            return false;
        }

        if (prewarmDeferRs) {
            bool anyMissing = false;
            for (size_t i = 0u; i < kShaderPaths.size(); ++i) {
                if (!*psoSlot(i)) {
                    anyMissing = true;
                    break;
                }
            }
            if (anyMissing) {
                ID3D12RootSignature* const rsPtr = rootSig.Get();
                for (size_t i = 0u; i < kShaderPaths.size(); ++i) {
                    ComPtr<ID3D12PipelineState>* const outPtr = psoSlot(i);
                    if (*outPtr) continue;
                    const char* const relPath = kShaderPaths[i];
                    const char* const codePtr = prewarmCodes[i].data();
                    const size_t codeSize = prewarmCodes[i].size();
                    auto retryOne = [dev, rsPtr, codePtr, codeSize, outPtr]() -> HRESULT {
                        D3D12_COMPUTE_PIPELINE_STATE_DESC cpd{};
                        cpd.pRootSignature = rsPtr;
                        cpd.CS = {codePtr, codeSize};
                        return dev->CreateComputePipelineState(&cpd, IID_PPV_ARGS(outPtr->ReleaseAndGetAddressOf()));
                    };
                    if (retryCompiler) {
                        // Pass 0 shaderBytes so StartupProgress never double-counts the loading bar.
                        retryCompiler->start(std::string(relPath) + " (legacy fallback)", 0u, [retryOne]() -> bool {
                            (void)retryOne();
                            return true;
                        });
                    } else {
                        (void)retryOne();
                    }
                }
                if (retryCompiler) {
                    retryCompiler->waitAll();
                }
            }
        }

        if (!psoInject || !psoFilter || !psoIntegrate || !psoComposite) {
            BOO_LOG_WARN("FroxelFog", "One or more froxel fog compute PSOs failed to compile; falling back to analytic fog.");
            psoInject.Reset();
            psoFilter.Reset();
            psoIntegrate.Reset();
            psoComposite.Reset();
            return false;
        }

        D3D12_DESCRIPTOR_HEAP_DESC hd{};
        hd.Type = D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV;
        hd.NumDescriptors = kFogHeapDescriptors;
        hd.Flags = D3D12_DESCRIPTOR_HEAP_FLAG_SHADER_VISIBLE;
        if (FAILED(dev->CreateDescriptorHeap(&hd, IID_PPV_ARGS(&heap)))) return false;

        D3D12_HEAP_PROPERTIES upHeap{};
        upHeap.Type = D3D12_HEAP_TYPE_UPLOAD;
        D3D12_RESOURCE_DESC cbDesc{};
        cbDesc.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
        cbDesc.Width = static_cast<UINT64>(kNumCbSlices) * sizeof(GpuFroxelFogCB);
        cbDesc.Height = 1u;
        cbDesc.DepthOrArraySize = 1u;
        cbDesc.MipLevels = 1u;
        cbDesc.SampleDesc.Count = 1u;
        cbDesc.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
        if (FAILED(dev->CreateCommittedResource(&upHeap, D3D12_HEAP_FLAG_NONE, &cbDesc,
                                                D3D12_RESOURCE_STATE_GENERIC_READ, nullptr, IID_PPV_ARGS(&cbUpload)))) {
            return false;
        }
        D3D12_RANGE emptyRead{0u, 0u};
        if (FAILED(cbUpload->Map(0u, &emptyRead, reinterpret_cast<void**>(&cbMapped))) || !cbMapped) {
            cbUpload.Reset();
            return false;
        }

        pipelinesReady = true;
        return true;
    }

    bool ensureVolumes(ID3D12Device* dev, uint64_t softVramLimitBytes) {
        if (volumesReady) return true;
        const D3D12_RESOURCE_DESC volDesc = makeFogVolumeDesc();
        const D3D12_RESOURCE_ALLOCATION_INFO info = dev->GetResourceAllocationInfo(0u, 1u, &volDesc);
        if (info.SizeInBytes == UINT64_MAX || info.SizeInBytes == 0u) return false;
        const uint64_t needBytes = 2ull * info.SizeInBytes;

        // Non-sticky soft-cap admission: if budget rejects now, retry if budget changes later.
        if (softVramLimitBytes > 0u) {
            const uint64_t curVram = d3d.queryEstimatedAppVramBytes();
            if (needBytes > softVramLimitBytes || curVram > (softVramLimitBytes - needBytes)) {
                return false;
            }
        }

        D3D12_HEAP_PROPERTIES defHeap{};
        defHeap.Type = D3D12_HEAP_TYPE_DEFAULT;
        ComPtr<ID3D12Resource> newA, newB;
        if (FAILED(dev->CreateCommittedResource(&defHeap, D3D12_HEAP_FLAG_NONE, &volDesc,
                                                D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE, nullptr, IID_PPV_ARGS(&newA))) ||
            FAILED(dev->CreateCommittedResource(&defHeap, D3D12_HEAP_FLAG_NONE, &volDesc,
                                                D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE, nullptr, IID_PPV_ARGS(&newB)))) {
            return false;
        }

        const UINT inc = dev->GetDescriptorHandleIncrementSize(D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV);
        auto cpuAt = [&](UINT idx) {
            auto h = heap->GetCPUDescriptorHandleForHeapStart();
            h.ptr += static_cast<SIZE_T>(idx) * inc;
            return h;
        };

        D3D12_SHADER_RESOURCE_VIEW_DESC srv3d{};
        srv3d.Shader4ComponentMapping = D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;
        srv3d.Format = DXGI_FORMAT_R16G16B16A16_FLOAT;
        srv3d.ViewDimension = D3D12_SRV_DIMENSION_TEXTURE3D;
        srv3d.Texture3D.MipLevels = 1u;
        dev->CreateShaderResourceView(newA.Get(), &srv3d, cpuAt(0u));
        dev->CreateShaderResourceView(newB.Get(), &srv3d, cpuAt(1u));

        D3D12_UNORDERED_ACCESS_VIEW_DESC uav3d{};
        uav3d.Format = DXGI_FORMAT_R16G16B16A16_FLOAT;
        uav3d.ViewDimension = D3D12_UAV_DIMENSION_TEXTURE3D;
        uav3d.Texture3D.MipSlice = 0u;
        uav3d.Texture3D.FirstWSlice = 0u;
        uav3d.Texture3D.WSize = kGridD;
        dev->CreateUnorderedAccessView(newA.Get(), nullptr, &uav3d, cpuAt(3u));
        dev->CreateUnorderedAccessView(newB.Get(), nullptr, &uav3d, cpuAt(4u));

        volA = std::move(newA);
        volB = std::move(newB);
        volumeBytes = needBytes;
        volumesReady = true;
        BOO_LOG_INFO("FroxelFog", "Allocated 96x54x48x2 RGBA16F froxel fog volumes (" +
                                  std::to_string(needBytes) + " B aligned).");
        return true;
    }

    bool bindCanvasTargets(ID3D12Device* dev, ID3D12Resource* hdr, ID3D12Resource* depth, uint64_t canvasGeneration) {
        if (!hdr || !depth || !heap) return false;
        if (canvasGeneration != 0u && canvasGeneration == boundGeneration &&
            hdr == boundHdr && depth == boundDepth) {
            return true;
        }
        if (boundGeneration != 0u) {
            // Rewriting shader-visible descriptors while a previous frame references them is illegal.
            if (!d3d.waitForGpu("waitForGpu: froxel fog canvas rebind")) return false;
        }

        const UINT inc = dev->GetDescriptorHandleIncrementSize(D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV);
        auto cpuAt = [&](UINT idx) {
            auto h = heap->GetCPUDescriptorHandleForHeapStart();
            h.ptr += static_cast<SIZE_T>(idx) * inc;
            return h;
        };

        D3D12_SHADER_RESOURCE_VIEW_DESC depthSrv{};
        depthSrv.Shader4ComponentMapping = D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;
        depthSrv.Format = DXGI_FORMAT_R32_FLOAT;
        depthSrv.ViewDimension = D3D12_SRV_DIMENSION_TEXTURE2D;
        depthSrv.Texture2D.MipLevels = 1u;
        dev->CreateShaderResourceView(depth, &depthSrv, cpuAt(2u));

        D3D12_UNORDERED_ACCESS_VIEW_DESC hdrUav{};
        hdrUav.Format = DXGI_FORMAT_R16G16B16A16_FLOAT;
        hdrUav.ViewDimension = D3D12_UAV_DIMENSION_TEXTURE2D;
        hdrUav.Texture2D.MipSlice = 0u;
        dev->CreateUnorderedAccessView(hdr, nullptr, &hdrUav, cpuAt(5u));

        boundHdr = hdr;
        boundDepth = depth;
        boundGeneration = canvasGeneration;
        return true;
    }
};

FroxelFogPass::FroxelFogPass(D3D12Context& d3d) : impl_(std::make_unique<Impl>(d3d)) {}
FroxelFogPass::~FroxelFogPass() {
    if (impl_ && impl_->cbUpload && impl_->cbMapped) {
        impl_->cbUpload->Unmap(0u, nullptr);
        impl_->cbMapped = nullptr;
    }
}

bool FroxelFogPass::adapterAdmitted(const D3D12Context& d3d, QualityPresetId preset, bool forceFroxelFog) noexcept {
    if (d3d.isWarp() || !d3d.rayTracingAllowed()) return false;
    if (preset != QualityPresetId::Balanced &&
        preset != QualityPresetId::Showcase &&
        preset != QualityPresetId::Experimental4K) {
        return false;
    }
    // Adapter policy (v2.4.1.0 Phase 2 #1 measured gate):
    // - Default-on ONLY for measured & passing PCI Device IDs.
    // - RTX 5080 Laptop GPU (PCI 10DE:2C59) passes repeat-seek determinism and perf on Balanced, Showcase, and 4K.
    // - RTX 4060 Laptop GPU (PCI 10DE:28A0) was isolated on physical hardware (driver 32.0.16.2147) and remains
    //   excluded from default admission: it failed both Balanced Shenzhen p95 <= analytic p95 and Act-2 repeat-seek
    //   equality even with CSInject RayQuery disabled (opt-in via --force-froxel-fog remains available).
    // - Unmeasured discrete DXR 1.1 adapters with >= 8 GiB dedicated VRAM (7500 MiB threshold for VBIOS reserve)
    //   default to analytic fog and require --force-froxel-fog for qualification testing.
    const bool isMeasuredPassing5080 = (d3d.adapterVendorId() == 0x10DEu && d3d.adapterDeviceId() == 0x2C59u);
    if (isMeasuredPassing5080) return true;
    if (!forceFroxelFog) return false;
    constexpr uint64_t kMinDedicatedVramBytes = 7500ull * 1024ull * 1024ull;
    return !d3d.integratedAdapter() && d3d.dedicatedVideoMemoryBytes() >= kMinDedicatedVramBytes;
}

bool FroxelFogPass::beginPipelinePrewarm(PipelineCompiler* compiler) {
    auto* dev = static_cast<ID3D12Device*>(impl_->d3d.deviceRaw());
    return impl_->beginPipelinePrewarm(dev, compiler);
}

bool FroxelFogPass::finishPipelinePrewarm(PipelineCompiler* retryCompiler) {
    auto* dev = static_cast<ID3D12Device*>(impl_->d3d.deviceRaw());
    return impl_->finishPipelinePrewarm(dev, retryCompiler);
}

bool FroxelFogPass::prepare(uint64_t softVramLimitBytes, void* sceneHdrRaw, void* sceneDepthRaw, uint64_t canvasGeneration) {
    auto* dev = static_cast<ID3D12Device*>(impl_->d3d.deviceRaw());
    auto* hdr = static_cast<ID3D12Resource*>(sceneHdrRaw);
    auto* depth = static_cast<ID3D12Resource*>(sceneDepthRaw);
    if (!dev || !hdr || !depth) return false;
    if (!impl_->pipelinesReady) {
        if (!impl_->prewarmPending && !impl_->pipelineAttempted) {
            impl_->beginPipelinePrewarm(dev, nullptr);
        }
        if (!impl_->finishPipelinePrewarm(dev, nullptr)) return false;
    }
    if (!impl_->ensureVolumes(dev, softVramLimitBytes)) return false;
    return impl_->bindCanvasTargets(dev, hdr, depth, canvasGeneration);
}

bool FroxelFogPass::record(void* commandListRaw,
                           const FroxelFogFrameParams& params,
                           uint32_t slot,
                           bool isComparison,
                           uint64_t tlasGpuVa,
                           uint64_t cityLightsGpuVa,
                           uint64_t cityLightCellsGpuVa) {
    auto* cmd = static_cast<ID3D12GraphicsCommandList*>(commandListRaw);
    auto* dev = static_cast<ID3D12Device*>(impl_->d3d.deviceRaw());
    if (!cmd || !dev || !impl_->pipelinesReady || !impl_->volumesReady || !impl_->boundHdr || !impl_->boundDepth) {
        return false;
    }
    if (tlasGpuVa == 0ull || cityLightsGpuVa == 0ull || cityLightCellsGpuVa == 0ull) return false;
    if (params.canvasW == 0u || params.canvasH == 0u) return false;

    const uint32_t cbSlice = (slot & 3u) * 2u + (isComparison ? 1u : 0u);
    GpuFroxelFogCB cb{};
    std::copy_n(params.eye, 3, cb.eye);
    cb.tanHalfFovY = std::tan(params.fovYRadians * 0.5f);
    std::copy_n(params.right, 3, cb.right);
    cb.aspect = params.aspect;
    std::copy_n(params.up, 3, cb.up);
    cb.zNear = 0.1f;
    std::copy_n(params.forward, 3, cb.forward);
    cb.zFar = 90.0f;
    std::copy_n(params.sunDir, 3, cb.sunDir);
    cb.daylight = params.daylight;
    std::copy_n(params.sunRadiance, 3, cb.sunRadiance);
    cb.time = params.time;
    std::copy_n(params.ambientSky, 3, cb.ambientSky);
    cb.densityScale = params.densityScale;
    if (params.act == 0u) {
        // Harbor fog preset (Shanghai)
        cb.phaseParams[0] = 0.99046f;
        cb.phaseParams[1] = 0.56686f;
        cb.phaseParams[2] = 23.3775f;
        cb.phaseParams[3] = 0.48742f;
        cb.unitsPerMeter = 1.0f;
    } else {
        // Rain mist preset (Taipei / Shenzhen)
        cb.phaseParams[0] = 0.98447f;
        cb.phaseParams[1] = 0.54106f;
        cb.phaseParams[2] = 20.3257f;
        cb.phaseParams[3] = 0.47364f;
        cb.unitsPerMeter = (params.act == 2u) ? 0.080f : 1.0f;
    }
    std::copy_n(params.taipeiKit, 4, cb.taipeiKit);
    cb.fogTint[0] = 1.0f; cb.fogTint[1] = 1.0f; cb.fogTint[2] = 1.0f;
    cb.act = params.act;
    cb.showFlags = params.showFlags;
    cb.canvasW = params.canvasW;
    cb.canvasH = params.canvasH;
    cb.fogFlags = (params.practicalLightsEnabled ? 1u : 0u) |
                  (params.harborBroadSkylight ? 2u : 0u) |
                  (params.reducedMotion ? 4u : 0u) |
                  (params.weatherLightingEnabled ? 8u : 0u);
    cb.audioLow = params.audioLow;

    const size_t cbOffset = static_cast<size_t>(cbSlice) * sizeof(GpuFroxelFogCB);
    std::memcpy(impl_->cbMapped + cbOffset, &cb, sizeof(cb));

    const UINT inc = dev->GetDescriptorHandleIncrementSize(D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV);
    auto gpuAt = [&](UINT idx) {
        auto h = impl_->heap->GetGPUDescriptorHandleForHeapStart();
        h.ptr += static_cast<UINT64>(idx) * inc;
        return h;
    };

    ID3D12DescriptorHeap* fogHeaps[] = {impl_->heap.Get()};
    cmd->SetDescriptorHeaps(1u, fogHeaps);
    cmd->SetComputeRootSignature(impl_->rootSig.Get());
    cmd->SetComputeRootConstantBufferView(0u, impl_->cbUpload->GetGPUVirtualAddress() + cbOffset);
    cmd->SetComputeRootShaderResourceView(1u, tlasGpuVa);
    cmd->SetComputeRootShaderResourceView(2u, cityLightsGpuVa);
    cmd->SetComputeRootShaderResourceView(3u, cityLightCellsGpuVa);

    constexpr UINT kGx = kGridW / 8u; // 12
    constexpr UINT kGy = kGridH / 6u; // 9
    constexpr UINT kGz = kGridD / 4u; // 12

    // 1. Inject -> volA
    transition(cmd, impl_->volA.Get(), D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
    cmd->SetPipelineState(impl_->psoInject.Get());
    cmd->SetComputeRootDescriptorTable(6u, gpuAt(3u)); // u0 = volA
    cmd->Dispatch(kGx, kGy, kGz);
    transition(cmd, impl_->volA.Get(), D3D12_RESOURCE_STATE_UNORDERED_ACCESS, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE);

    // 2. Filter X: volA -> volB
    transition(cmd, impl_->volB.Get(), D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
    cmd->SetPipelineState(impl_->psoFilter.Get());
    cmd->SetComputeRootDescriptorTable(4u, gpuAt(0u)); // t3 = volA
    cmd->SetComputeRootDescriptorTable(6u, gpuAt(4u)); // u0 = volB
    cmd->SetComputeRoot32BitConstant(8u, 0u, 0u);
    cmd->Dispatch(kGx, kGy, kGz);
    transition(cmd, impl_->volB.Get(), D3D12_RESOURCE_STATE_UNORDERED_ACCESS, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE);

    // 3. Filter Y: volB -> volA
    transition(cmd, impl_->volA.Get(), D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
    cmd->SetComputeRootDescriptorTable(4u, gpuAt(1u)); // t3 = volB
    cmd->SetComputeRootDescriptorTable(6u, gpuAt(3u)); // u0 = volA
    cmd->SetComputeRoot32BitConstant(8u, 1u, 0u);
    cmd->Dispatch(kGx, kGy, kGz);
    transition(cmd, impl_->volA.Get(), D3D12_RESOURCE_STATE_UNORDERED_ACCESS, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE);

    // 4. Filter Z: volA -> volB
    transition(cmd, impl_->volB.Get(), D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
    cmd->SetComputeRootDescriptorTable(4u, gpuAt(0u)); // t3 = volA
    cmd->SetComputeRootDescriptorTable(6u, gpuAt(4u)); // u0 = volB
    cmd->SetComputeRoot32BitConstant(8u, 2u, 0u);
    cmd->Dispatch(kGx, kGy, kGz);
    transition(cmd, impl_->volB.Get(), D3D12_RESOURCE_STATE_UNORDERED_ACCESS, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE);

    // 5. Integrate: volB -> volA
    transition(cmd, impl_->volA.Get(), D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
    cmd->SetPipelineState(impl_->psoIntegrate.Get());
    cmd->SetComputeRootDescriptorTable(4u, gpuAt(1u)); // t3 = volB
    cmd->SetComputeRootDescriptorTable(6u, gpuAt(3u)); // u0 = volA
    cmd->Dispatch(kGx, kGy, 1u);
    transition(cmd, impl_->volA.Get(), D3D12_RESOURCE_STATE_UNORDERED_ACCESS, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE);

    // 6. Composite: volA + sceneDepth -> sceneHdr (in place, alpha preserved)
    transition(cmd, impl_->boundHdr, D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
    transition(cmd, impl_->boundDepth, D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE);
    cmd->SetPipelineState(impl_->psoComposite.Get());
    cmd->SetComputeRootDescriptorTable(4u, gpuAt(0u)); // t3 = volA
    cmd->SetComputeRootDescriptorTable(5u, gpuAt(2u)); // t4 = sceneDepth
    cmd->SetComputeRootDescriptorTable(7u, gpuAt(5u)); // u1 = sceneHdr
    cmd->Dispatch((params.canvasW + 7u) / 8u, (params.canvasH + 7u) / 8u, 1u);
    transition(cmd, impl_->boundHdr, D3D12_RESOURCE_STATE_UNORDERED_ACCESS, D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE);
    transition(cmd, impl_->boundDepth, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE, D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE);

    ++impl_->dispatches;
    return true;
}

bool FroxelFogPass::pipelinesReady() const noexcept {
    return impl_ && impl_->pipelinesReady;
}

bool FroxelFogPass::volumesAllocated() const noexcept {
    return impl_ && impl_->volumesReady;
}

uint64_t FroxelFogPass::dispatchCount() const noexcept {
    return impl_ ? impl_->dispatches : 0ull;
}

uint64_t FroxelFogPass::allocatedVolumeBytes() const noexcept {
    return impl_ ? impl_->volumeBytes : 0ull;
}

} // namespace boo
