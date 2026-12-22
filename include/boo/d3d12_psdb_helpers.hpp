#pragma once

#include <d3d12.h>

namespace boo {

// Tells the D3D12 runtime which app this is, which the bundled shader databases are looked up by.
// Call it before ANY ID3D12Device exists in the process, even a throwaway one. Measured with Agility SDK
// 1.621.0 and NVIDIA driver 621.47: when a device exists first, nothing compiled in that process is found
// again by the next launch, so every launch compiles as if it were the first (2.4.2 to 2.5.0 did, about
// 25 s each on an RTX 5080 Laptop GPU). Only the first call does anything.
void declareD3D12ApplicationIdentity() noexcept;

// Returns true when an explicit device-default PSDB session is attached to `device`.
// On Agility SDK 1.621.0 + NVIDIA driver 621.47, calling ID3D12Device::CreateRootSignature
// before creating the first PSO for that root signature blob causes subsequent explicit-PSDB
// lookups for that root signature to miss. When true, callers serialize the root signature first,
// pass the serialized blob (with desc->pRootSignature == nullptr) to
// create*PipelineStateWithSerializedRootSig, and call CreateRootSignature afterward for
// command-list binding. When an explicit PSDB is active and desc->pRootSignature is null,
// create*PipelineStateWithSerializedRootSig never creates an ordinary ID3D12RootSignature on
// failure, preserving serialized-blob ordering for sequential and parallel sibling pipelines.
bool hasActiveExplicitPsdb(ID3D12Device* device) noexcept;

// Creates an ID3D12RootSignature and attaches its serialized blob as COM private data.
HRESULT createRootSignatureForPsdb(
    ID3D12Device* device,
    UINT nodeMask,
    const void* blobWithRootSignature,
    SIZE_T blobLengthInBytes,
    REFIID riid,
    void** ppvRootSignature) noexcept;

// Creates a graphics PSO using D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_SERIALIZED_ROOT_SIGNATURE
// when an explicit PSDB is active and a serialized root signature blob is supplied; otherwise
// falls back cleanly to ID3D12Device::CreateGraphicsPipelineState.
HRESULT createGraphicsPipelineStateWithSerializedRootSig(
    ID3D12Device* device,
    const D3D12_GRAPHICS_PIPELINE_STATE_DESC* desc,
    const void* serializedRootSig,
    SIZE_T serializedRootSigBytes,
    REFIID riid,
    void** ppvPipelineState) noexcept;

// Creates a compute PSO using D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_SERIALIZED_ROOT_SIGNATURE
// when an explicit PSDB is active and a serialized root signature blob is supplied; otherwise
// falls back cleanly to ID3D12Device::CreateComputePipelineState.
HRESULT createComputePipelineStateWithSerializedRootSig(
    ID3D12Device* device,
    const D3D12_COMPUTE_PIPELINE_STATE_DESC* desc,
    const void* serializedRootSig,
    SIZE_T serializedRootSigBytes,
    REFIID riid,
    void** ppvPipelineState) noexcept;

// Convenience overloads that read the serialized root signature blob from COM private data
// attached by createRootSignatureForPsdb (used when the root signature already exists).
HRESULT createGraphicsPipelineStateForPsdb(
    ID3D12Device* device,
    const D3D12_GRAPHICS_PIPELINE_STATE_DESC* desc,
    REFIID riid,
    void** ppvPipelineState) noexcept;

HRESULT createComputePipelineStateForPsdb(
    ID3D12Device* device,
    const D3D12_COMPUTE_PIPELINE_STATE_DESC* desc,
    REFIID riid,
    void** ppvPipelineState) noexcept;

// Test-only: marks `device` as having an active explicit PSDB and optionally forces serialized-root
// CreatePipelineState stream calls to fail with E_INVALIDARG so tests can exercise deferred
// root-signature materialization and legacy PSO fallback end-to-end.
void setExplicitPsdbTestOverride(ID3D12Device* device, bool active, bool forceStreamReject) noexcept;

} // namespace boo
