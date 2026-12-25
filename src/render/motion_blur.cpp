#include "motion_blur.hpp"

#include "boo/api.hpp"
#include "boo/logging.hpp"
#include "boo/render.hpp"
#include "boo/d3d12_psdb_helpers.hpp"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <d3d12.h>
#include <wrl/client.h>

#include <algorithm>
#include <fstream>
#include <iterator>
#include <vector>

namespace boo {
namespace {
using Microsoft::WRL::ComPtr;

// Must match MotionBlurCB in assets/shaders/motion_blur.hlsl.
struct GpuMotionBlurConstants {
    uint32_t canvas[2];
    uint32_t motionSize[2];
    float shutter;
    float maxPixels;
    float pad[2];
};
constexpr uint32_t kSlots = 4u, kViews = 4u; // three buffered frames and the headless slot; t0..t2, u0
constexpr auto kPixel = D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE;
constexpr auto kCompute = D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE;

void transition(ID3D12GraphicsCommandList* cmd, ID3D12Resource* resource, D3D12_RESOURCE_STATES before,
                D3D12_RESOURCE_STATES after) {
    D3D12_RESOURCE_BARRIER b{};
    b.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
    b.Transition = {resource, D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES, before, after};
    cmd->ResourceBarrier(1u, &b);
}
} // namespace

struct MotionBlurPass::Impl {
    explicit Impl(D3D12Context& context) : d3d(context) {}
    D3D12Context& d3d;
    ComPtr<ID3D12RootSignature> root;
    ComPtr<ID3D12PipelineState> pipeline;
    ComPtr<ID3D12DescriptorHeap> heap;
    ComPtr<ID3D12Resource> copy; // the picture as it was before the blur
    bool attempted = false;

    bool createPipeline(ID3D12Device* device) {
        if (attempted) return pipeline != nullptr;
        attempted = true;
        if (!device) return false;
        const D3D12_DESCRIPTOR_RANGE ranges[2] = {{D3D12_DESCRIPTOR_RANGE_TYPE_SRV, 3u, 0u, 0u, 0u},
                                                  {D3D12_DESCRIPTOR_RANGE_TYPE_UAV, 1u, 0u, 0u, 3u}};
        D3D12_ROOT_PARAMETER params[2]{};
        params[0].ParameterType = D3D12_ROOT_PARAMETER_TYPE_32BIT_CONSTANTS;
        params[0].Constants = {0u, 0u, sizeof(GpuMotionBlurConstants) / 4u};
        params[1].ParameterType = D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;
        params[1].DescriptorTable = {2u, ranges};
        D3D12_STATIC_SAMPLER_DESC sampler{};
        sampler.Filter = D3D12_FILTER_MIN_MAG_LINEAR_MIP_POINT;
        sampler.AddressU = sampler.AddressV = sampler.AddressW = D3D12_TEXTURE_ADDRESS_MODE_CLAMP;
        sampler.ComparisonFunc = D3D12_COMPARISON_FUNC_ALWAYS;
        sampler.MaxLOD = D3D12_FLOAT32_MAX;
        const D3D12_ROOT_SIGNATURE_DESC desc{2u, params, 1u, &sampler, D3D12_ROOT_SIGNATURE_FLAG_NONE};
        ComPtr<ID3DBlob> blob, error;
        std::ifstream file(resolveResourcePath("assets/shaders/motion_blur_cs.cso"), std::ios::binary);
        const std::vector<char> code((std::istreambuf_iterator<char>(file)), {});
        D3D12_COMPUTE_PIPELINE_STATE_DESC pso{};
        pso.CS = {code.data(), code.size()};
        D3D12_DESCRIPTOR_HEAP_DESC views{D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV, kSlots * kViews,
                                         D3D12_DESCRIPTOR_HEAP_FLAG_SHADER_VISIBLE, 0u};
        const bool deferRs = hasActiveExplicitPsdb(device);
        if (code.empty() || FAILED(device->CreateDescriptorHeap(&views, IID_PPV_ARGS(&heap))) ||
            FAILED(D3D12SerializeRootSignature(&desc, D3D_ROOT_SIGNATURE_VERSION_1, &blob, &error)) ||
            (!deferRs && FAILED(createRootSignatureForPsdb(device, 0u, blob->GetBufferPointer(), blob->GetBufferSize(), IID_PPV_ARGS(&root))))) {
            BOO_LOG_WARN("Render", "Motion blur is unavailable; the film plays without it.");
            return false;
        }
        pso.pRootSignature = root.Get();
        HRESULT hr = createComputePipelineStateWithSerializedRootSig(
            device, &pso, blob->GetBufferPointer(), blob->GetBufferSize(), IID_PPV_ARGS(&pipeline));
        if (!root && FAILED(createRootSignatureForPsdb(device, 0u, blob->GetBufferPointer(), blob->GetBufferSize(), IID_PPV_ARGS(&root)))) {
            pipeline.Reset();
            BOO_LOG_WARN("Render", "Motion blur is unavailable; the film plays without it.");
            return false;
        }
        if (FAILED(hr) && deferRs) {
            pso.pRootSignature = root.Get();
            hr = device->CreateComputePipelineState(&pso, IID_PPV_ARGS(&pipeline));
        }
        if (FAILED(hr) || !pipeline) {
            pipeline.Reset();
            BOO_LOG_WARN("Render", "Motion blur pipeline failed; the film plays without it.");
        }
        return pipeline != nullptr;
    }

    // The copy follows the canvas size. An older one may still be in use by a buffered frame.
    bool ensureCopy(ID3D12Device* device, const D3D12_RESOURCE_DESC& scene) {
        if (copy) {
            const auto have = copy->GetDesc();
            if (have.Width == scene.Width && have.Height == scene.Height) return true;
            if (!d3d.waitForGpu("waitForGpu: motion blur resize")) return false;
            copy.Reset();
        }
        D3D12_HEAP_PROPERTIES local{};
        local.Type = D3D12_HEAP_TYPE_DEFAULT;
        auto desc = scene;
        desc.Flags = D3D12_RESOURCE_FLAG_NONE;
        return SUCCEEDED(device->CreateCommittedResource(&local, D3D12_HEAP_FLAG_NONE, &desc, kCompute, nullptr, IID_PPV_ARGS(&copy)));
    }
};

MotionBlurPass::MotionBlurPass(D3D12Context& d3d) : impl_(std::make_unique<Impl>(d3d)) {}
MotionBlurPass::~MotionBlurPass() = default;

bool MotionBlurPass::prepare() {
    return impl_->createPipeline(static_cast<ID3D12Device*>(impl_->d3d.deviceRaw()));
}

bool MotionBlurPass::record(void* commandList, void* sceneHdr, void* sceneDistance, void* motionVectors,
                            uint32_t slot, float frameSeconds) {
    auto& s = *impl_;
    auto* device = static_cast<ID3D12Device*>(s.d3d.deviceRaw());
    auto* cmd = static_cast<ID3D12GraphicsCommandList*>(commandList);
    auto* hdr = static_cast<ID3D12Resource*>(sceneHdr);
    auto* distance = static_cast<ID3D12Resource*>(sceneDistance);
    auto* motion = static_cast<ID3D12Resource*>(motionVectors);
    if (!device || !cmd || !hdr || !distance || !motion || frameSeconds <= 0.0f) return false;
    const auto size = hdr->GetDesc(), motionSize = motion->GetDesc();
    if (!s.createPipeline(device) || !s.ensureCopy(device, size)) return false;

    // Each buffered frame rewrites only its own four views.
    const UINT step = device->GetDescriptorHandleIncrementSize(D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV);
    const UINT first = (slot % kSlots) * kViews;
    auto cpu = s.heap->GetCPUDescriptorHandleForHeapStart();
    cpu.ptr += SIZE_T(first) * step;
    for (ID3D12Resource* source : {s.copy.Get(), motion, distance}) {
        device->CreateShaderResourceView(source, nullptr, cpu);
        cpu.ptr += step;
    }
    device->CreateUnorderedAccessView(hdr, nullptr, nullptr, cpu);
    auto gpu = s.heap->GetGPUDescriptorHandleForHeapStart();
    gpu.ptr += UINT64(first) * step;

    transition(cmd, s.copy.Get(), kCompute, D3D12_RESOURCE_STATE_COPY_DEST);
    transition(cmd, hdr, kPixel, D3D12_RESOURCE_STATE_COPY_SOURCE);
    cmd->CopyResource(s.copy.Get(), hdr);
    transition(cmd, s.copy.Get(), D3D12_RESOURCE_STATE_COPY_DEST, kCompute);
    transition(cmd, hdr, D3D12_RESOURCE_STATE_COPY_SOURCE, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
    transition(cmd, distance, kPixel, kCompute);

    const GpuMotionBlurConstants constants{
        {static_cast<uint32_t>(size.Width), size.Height},
        {static_cast<uint32_t>(motionSize.Width), motionSize.Height},
        static_cast<float>(kFilmShutterSeconds) / frameSeconds,
        kFilmMaxBlurAt1440 * static_cast<float>(size.Height) / 1440.0f, {}};
    ID3D12DescriptorHeap* heaps[] = {s.heap.Get()};
    cmd->SetDescriptorHeaps(1u, heaps);
    cmd->SetComputeRootSignature(s.root.Get());
    cmd->SetPipelineState(s.pipeline.Get());
    cmd->SetComputeRoot32BitConstants(0u, sizeof(constants) / 4u, &constants, 0u);
    cmd->SetComputeRootDescriptorTable(1u, gpu);
    cmd->Dispatch((constants.canvas[0] + 7u) / 8u, (constants.canvas[1] + 7u) / 8u, 1u);

    transition(cmd, hdr, D3D12_RESOURCE_STATE_UNORDERED_ACCESS, kPixel);
    transition(cmd, distance, kCompute, kPixel);
    return true;
}

} // namespace boo
