#include "boo/render.hpp"
#include "boo/d3d12_psdb_helpers.hpp"
#include "boo/startup_progress.hpp"
#include "boo/pipeline_compiler.hpp"
#include "boo/dlss_bridge.hpp"
#include "boo/logging.hpp"

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <dxgi1_6.h>
#include <d3d12.h>
#include <d3d12sdklayers.h>
#include <vector>
#include <wrl/client.h>

#include <algorithm>
#include <array>
#include <chrono>
#include <cstdio>
#include <cwctype>
#include <filesystem>
#include <limits>
#include <iostream>

namespace boo {

using Microsoft::WRL::ComPtr;

namespace {
constexpr uint32_t kTimestampsPerFrame = 7;
constexpr ULONGLONG kGpuWaitTimeoutMs = 5000;
constexpr ULONGLONG kWarpGpuWaitTimeoutMs = 60000;
// Every shader is built for Shader Model 6.0, which a feature level 11 adapter need not have.
bool supportsShaderModel6(ID3D12Device* device) noexcept {
    D3D12_FEATURE_DATA_SHADER_MODEL model{D3D_SHADER_MODEL_6_0};
    return SUCCEEDED(device->CheckFeatureSupport(D3D12_FEATURE_SHADER_MODEL, &model, sizeof(model))) &&
           model.HighestShaderModel >= D3D_SHADER_MODEL_6_0;
}
// While loading, the window answers from its own thread, so a slow GPU or a busy driver gets longer.
constexpr ULONGLONG kStartupGpuWaitTimeoutMs = 60000;

std::string w2u8(const wchar_t* w) {
    if (!w || !*w) return {};
    const int n = WideCharToMultiByte(CP_UTF8, 0, w, -1, nullptr, 0, nullptr, nullptr);
    if (n <= 1) return {};
    std::string s(static_cast<size_t>(n), '\0');
    WideCharToMultiByte(CP_UTF8, 0, w, -1, s.data(), n, nullptr, nullptr);
    s.pop_back();
    return s;
}

std::string hrHex(HRESULT hr) {
    char buf[24]{};
    std::snprintf(buf, sizeof(buf), "0x%08X", static_cast<unsigned int>(hr));
    return std::string(buf);
}

class ActivityTagScope {
public:
    ActivityTagScope(std::atomic<const char*>* tag, const char* value) noexcept : tag_(tag), value_(value) {
        if (tag_) previous_ = tag_->exchange(value, std::memory_order_relaxed);
    }
    ~ActivityTagScope() {
        // Restore only if no other thread's scope replaced the tag meanwhile, so interleaved scopes on
        // worker threads cannot leave a stale activity behind for the watchdog.
        const char* expected = value_;
        if (tag_) tag_->compare_exchange_strong(expected, previous_, std::memory_order_relaxed);
    }
private:
    std::atomic<const char*>* tag_ = nullptr;
    const char* value_ = nullptr;
    const char* previous_ = nullptr;
};

// Waits for `handle` while keepWaiting (if given) pumps the window. When `satisfied` is given, a wake counts only
// if it reports true (it is also polled every slice), so a stale auto-reset signal cannot end the wait early.
// One deadline covers the whole wait. Returns nullopt when keepWaiting cancels.
std::optional<DWORD> waitForFrameHandle(
    HANDLE handle, DWORD timeoutMs, const std::function<bool()>& keepWaiting,
    const std::function<bool()>& satisfied = {}) {
    const ULONGLONG deadline = GetTickCount64() + timeoutMs;
    for (;;) {
        if (keepWaiting && !keepWaiting()) return std::nullopt;
        if (satisfied && satisfied()) return WAIT_OBJECT_0;
        const ULONGLONG now = GetTickCount64();
        if (now >= deadline) {
            if (satisfied) return satisfied() ? static_cast<DWORD>(WAIT_OBJECT_0) : static_cast<DWORD>(WAIT_TIMEOUT);
            return WaitForSingleObjectEx(handle, 0, FALSE);
        }
        const DWORD slice = static_cast<DWORD>(std::min<ULONGLONG>(deadline - now, 50));
        const DWORD result = keepWaiting
            ? MsgWaitForMultipleObjectsEx(1, &handle, slice, QS_ALLINPUT, MWMO_INPUTAVAILABLE)
            : WaitForSingleObjectEx(handle, slice, FALSE);
        if (result == WAIT_OBJECT_0) {
            if (!satisfied || satisfied()) return WAIT_OBJECT_0;
            continue; // Stale signal from an earlier registration; the real one is still armed.
        }
        if (result != WAIT_OBJECT_0 + 1 && result != WAIT_TIMEOUT) return result;
    }
}
} // namespace

struct D3D12Context::Impl {
    FrameGeneration frameGeneration;
    bool directNgxInitialized = false;
    ComPtr<IDXGIFactory2> fgFactory;
    ComPtr<ID3D12Device> fgDevice;
    ComPtr<ID3D12Resource> fgHudless,fgUiAlpha;
    // A comparison can reuse the mesh depth buffer after the canonical draw.
    // Keep the depth tagged to Streamline intact until this frame is presented.
    std::array<ComPtr<ID3D12Resource>, kFrameCount> fgDepthCopies;
    ComPtr<ID3D12DescriptorHeap> fgRtv;
    bool fgTargetsBound=false;
    ComPtr<IDXGIFactory6> factory;
    ComPtr<IDXGIAdapter3> adapter3;
    ComPtr<ID3D12Device> device;
    ComPtr<ID3D12Device5> removalDevice;
    ComPtr<ID3D12CommandQueue> commandQueue;
    ComPtr<IDXGISwapChain4> swapChain;
    ComPtr<ID3D12DescriptorHeap> rtvHeap;
    std::array<ComPtr<ID3D12Resource>, kFrameCount> renderTargets;
    std::array<ComPtr<ID3D12CommandAllocator>, kFrameCount> commandAllocators;
    ComPtr<ID3D12GraphicsCommandList> commandList;
    std::array<ComPtr<ID3D12CommandAllocator>, kFrameCount> warpCommandAllocators;
    ComPtr<ID3D12GraphicsCommandList> warpCommandList;
    ComPtr<ID3D12Fence> sceneFence;
    HANDLE sceneFenceEvent = nullptr;
    uint64_t nextSceneFenceValue = 1;
    bool usingWarpCommandList = false;
    bool lateWarpSubmittedThisFrame = false;
    double lastWarpSubmitToPresentMs = 0.0;
    uint32_t currentSwapChainMaxLatency = 2;

    ID3D12GraphicsCommandList* activeCommandList() const noexcept {
        return usingWarpCommandList ? warpCommandList.Get() : commandList.Get();
    }

    ComPtr<ID3D12Fence> fence;
    HANDLE fenceEvent = nullptr;
    HANDLE waitableHandle = nullptr;
    uint64_t nextFenceValue = 1;
    std::array<uint64_t, kFrameCount> frameFenceValues{0, 0, 0};

    // 7 GPU timestamp queries per buffered frame:
    // [0]=start, [1]=scene, [2]=bloom, [3]=composite, [4]=presentPass, [5]=fogBegin, [6]=fogEnd (subinterval of scene)
    ComPtr<ID3D12QueryHeap> timestampHeap;
    ComPtr<ID3D12Resource> timestampReadback;
    uint64_t gpuTimestampFreq = 0;
    uint8_t currentRecordedMask = 0;
    std::array<uint8_t, kFrameCount> frameRecordedMask{0, 0, 0};
    GpuPassTimingsMs lastPassTimings{};

    DXGI_FORMAT backBufferFormat = DXGI_FORMAT_R8G8B8A8_UNORM;
    UINT swapChainFlags = 0;
    uint32_t rtvDescriptorSize = 0;
    uint32_t frameIndex = 0;
    bool allowTearing = false;
    bool headless = false;
    bool frameOpen = false;
    bool occluded = false;
    bool synchronizationFailed = false;
    bool teardownRetired = false;
    bool teardownDrained = false;
    bool injectedDeviceLost = false;
    bool debugLayerEnabled = false;
#ifdef __ID3D12ShaderCacheSession1_INTERFACE_DEFINED__
    ComPtr<ID3D12ShaderCacheSession1> explicitPsdbSession;
#endif
    bool explicitPsdbSupported = false;
    bool explicitPsdbLoaded = false;
    bool psdbDisabledByOption = false;
    uint32_t agilitySdkVersion = 0;
    std::string adapterFamily;
    std::string psdbFilename;
    std::string psdbStatusCode = "unavailable_no_file";
    std::string psdbStatusDetail = "No bundled precompiled shader cache found";
    std::atomic<const char*>* activityTag = nullptr;
};

D3D12Context::D3D12Context() : impl_(std::make_unique<Impl>()) {}

D3D12Context::~D3D12Context() {
    shutdown();
}

bool D3D12Context::bypassShaderCaches(std::string* reason) {
    if (!impl_ || !impl_->device) {
        if (reason) *reason = "no device";
        return false;
    }
    ComPtr<ID3D12Device9> device9;
    if (FAILED(impl_->device.As(&device9))) {
        if (reason) *reason = "ID3D12Device9 is not available";
        return false;
    }
    // Clear the per-app D3D implicit driver cache rather than disabling it, because disabling
    // IMPLICIT_D3D_CACHE_FOR_DRIVER also suppresses D3D12's front-end PSDB lookups for linked
    // pipelines; disable the implicit driver-managed cache so the GPU driver compiles cold.
    bool usedDisableFallback = false;
    HRESULT hr = device9->ShaderCacheControl(
        D3D12_SHADER_CACHE_KIND_FLAG_IMPLICIT_D3D_CACHE_FOR_DRIVER,
        D3D12_SHADER_CACHE_CONTROL_FLAG_CLEAR);
    if (SUCCEEDED(hr)) {
        hr = device9->ShaderCacheControl(
            D3D12_SHADER_CACHE_KIND_FLAG_IMPLICIT_DRIVER_MANAGED,
            D3D12_SHADER_CACHE_CONTROL_FLAG_DISABLE);
    } else {
        hr = device9->ShaderCacheControl(
            D3D12_SHADER_CACHE_KIND_FLAG_IMPLICIT_DRIVER_MANAGED | D3D12_SHADER_CACHE_KIND_FLAG_IMPLICIT_D3D_CACHE_FOR_DRIVER,
            D3D12_SHADER_CACHE_CONTROL_FLAG_DISABLE);
        usedDisableFallback = SUCCEEDED(hr);
    }
    if (FAILED(hr)) {
        if (reason) *reason = "ShaderCacheControl refused (" + hrHex(hr) + "); it needs Windows Developer Mode";
        return false;
    }
    if (reason) {
        *reason = usedDisableFallback
            ? "Driver shader caches bypassed via DISABLE fallback (IMPLICIT_D3D_CACHE_FOR_DRIVER CLEAR failed; this may also suppress explicit PSDB lookups)."
            : "Driver shader caches bypassed (precompiled PSDB remains active if attached).";
    }
    return true;
}

namespace {
union BooD3D12VersionNumber {
    UINT64 version;
    UINT16 parts[4];
};

struct BooD3D12ApplicationDesc {
    LPCWSTR pExeFilename;
    LPCWSTR pName;
    BooD3D12VersionNumber Version;
    LPCWSTR pEngineName;
    BooD3D12VersionNumber EngineVersion;
};

MIDL_INTERFACE("82dc6c85-727b-4a8d-9169-db6ce3e975a0")
IBooD3D12ApplicationIdentity : public IUnknown {
    virtual HRESULT STDMETHODCALLTYPE SetApplicationIdentity(const BooD3D12ApplicationDesc* pDesc, REFGUID AppId) = 0;
};

struct BooD3D12CreateStateObjectStatistics {
    UINT NumCreated;
    UINT NumPSDBCacheMissed;
    UINT NumTotalCacheMissed;
    UINT NumCacheUnknown;
};

struct BooD3D12StateObjectStatistics {
    BOOL DefaultPSDBRegistered;
    BooD3D12CreateStateObjectStatistics PipelineStateObjectStatistics;
    BooD3D12CreateStateObjectStatistics StateObjectStatistics;
};

MIDL_INTERFACE("3d5ca1a8-a39e-4619-95e0-f9b0a40340f5")
IBooD3D12DeviceStatistics : public IUnknown {
    virtual HRESULT STDMETHODCALLTYPE GetStateObjectStatistics(BooD3D12StateObjectStatistics* pStatistics) = 0;
};

constexpr GUID kClsidD3D12ApplicationIdentity = {
    0x08d8e1e8, 0x75a6, 0x42a7, {0xbf, 0x3a, 0xd0, 0x5f, 0xe5, 0x29, 0xc4, 0x7c}};
constexpr GUID kIidD3D12ApplicationIdentity = {
    0x82dc6c85, 0x727b, 0x4a8d, {0x91, 0x69, 0xdb, 0x6c, 0xe3, 0xe9, 0x75, 0xa0}};
constexpr GUID kBooSahSahAppGuid = {
    0x93e78038, 0x1c1d, 0x4d88, {0x9f, 0x83, 0x94, 0x0b, 0x4d, 0x30, 0x22, 0x10}};
constexpr GUID kIidD3D12DeviceStatistics = {
    0x3d5ca1a8, 0xa39e, 0x4619, {0x95, 0xe0, 0xf9, 0xb0, 0xa4, 0x03, 0x40, 0xf5}};
constexpr GUID kPrivateGuidExplicitPsdbActive = {
    0x6a9f3e12, 0x7b4c, 0x4d89, {0x91, 0x2e, 0x5c, 0x8a, 0x1b, 0x4f, 0x0e, 0x73}};
constexpr GUID kPrivateGuidSerializedRootSig = {
    0x41c8b7d5, 0x2f19, 0x4a63, {0x8e, 0x3a, 0x94, 0x0d, 0x62, 0xc7, 0x51, 0x8b}};
std::atomic<bool> gForcePsdbStreamRejectForTest{false};

bool isExplicitPsdbDeviceActive(ID3D12Device* device) noexcept {
    if (!device) return false;
    uint8_t active = 0;
    UINT sz = sizeof(active);
    return SUCCEEDED(device->GetPrivateData(kPrivateGuidExplicitPsdbActive, &sz, &active)) &&
           sz == sizeof(active) && active != 0;
}

#if defined(__ID3D12Device16_INTERFACE_DEFINED__) && defined(__ID3D12Device17_INTERFACE_DEFINED__)
#ifdef _MSC_VER
#pragma warning(push)
#pragma warning(disable: 4324)
#endif
template <D3D12_PIPELINE_STATE_SUBOBJECT_TYPE Type, typename Inner>
struct alignas(void*) PsdbStreamSubobject {
    D3D12_PIPELINE_STATE_SUBOBJECT_TYPE type = Type;
    Inner value{};
};
#ifdef _MSC_VER
#pragma warning(pop)
#endif

bool readSerializedRootSigBlob(ID3D12RootSignature* rs, std::vector<uint8_t>& outBlob) noexcept {
    if (!rs) return false;
    UINT sz = 0;
    if (FAILED(rs->GetPrivateData(kPrivateGuidSerializedRootSig, &sz, nullptr)) || sz == 0) {
        return false;
    }
    try {
        outBlob.resize(sz);
    } catch (...) {
        return false;
    }
    return SUCCEEDED(rs->GetPrivateData(kPrivateGuidSerializedRootSig, &sz, outBlob.data())) &&
           sz == outBlob.size();
}
#endif

BooD3D12VersionNumber parseD3D12VersionNumber(const char* verStr) noexcept {
    BooD3D12VersionNumber out{};
    unsigned a = 0, b = 0, c = 0, d = 0;
    if (verStr && std::sscanf(verStr, "%u.%u.%u.%u", &a, &b, &c, &d) >= 3) {
        out.parts[3] = static_cast<UINT16>(a);
        out.parts[2] = static_cast<UINT16>(b);
        out.parts[1] = static_cast<UINT16>(c);
        out.parts[0] = static_cast<UINT16>(d);
    }
    return out;
}

void setD3D12ApplicationIdentityIfSupported() noexcept {
    HMODULE d3d12Mod = GetModuleHandleW(L"d3d12.dll");
    if (!d3d12Mod) d3d12Mod = LoadLibraryW(L"d3d12.dll");
    if (!d3d12Mod) return;
    using GetInterfaceFn = HRESULT(WINAPI*)(REFCLSID, REFIID, void**);
    const auto getIface = reinterpret_cast<GetInterfaceFn>(GetProcAddress(d3d12Mod, "D3D12GetInterface"));
    if (!getIface) return;

    ComPtr<IBooD3D12ApplicationIdentity> appIdentity;
    if (FAILED(getIface(kClsidD3D12ApplicationIdentity, kIidD3D12ApplicationIdentity,
                        reinterpret_cast<void**>(appIdentity.GetAddressOf()))) || !appIdentity) {
        return;
    }

    const BooD3D12VersionNumber ver = parseD3D12VersionNumber(
#ifdef BOO_RELEASE_VERSION
        BOO_RELEASE_VERSION
#else
        "0.0.0.0"
#endif
    );
    BooD3D12ApplicationDesc desc{};
    // Always pass canonical OriginalFilename so bundled FILE-mode PSDB identity matches even if renamed.
    desc.pExeFilename = L"boo_sah_sah.exe";
    desc.pName = L"Boo Sah Sah";
    desc.Version = ver;
    desc.pEngineName = L"BooSahSah";
    desc.EngineVersion = ver;
    (void)appIdentity->SetApplicationIdentity(&desc, kBooSahSahAppGuid);
}

bool envDisablesPsdb() noexcept {
    wchar_t buf[16]{};
    const DWORD n = GetEnvironmentVariableW(L"BOO_DISABLE_PSDB", buf, 16);
    return n > 0 && n < 16 && (buf[0] == L'1' || buf[0] == L'y' || buf[0] == L'Y' || buf[0] == L't' || buf[0] == L'T');
}

bool endsWithPsdb(const std::filesystem::path& p) {
    std::wstring ext = p.extension().wstring();
    for (wchar_t& ch : ext) ch = static_cast<wchar_t>(std::towlower(ch));
    return ext == L".psdb";
}

// Lowercase copy used for case-insensitive PSDB filename matching.
std::wstring lowerCopy(std::wstring s) {
    for (wchar_t& c : s) c = static_cast<wchar_t>(std::towlower(c));
    return s;
}

// Bundled caches: shader_cache\boo_sah_sah.psdb (canonical, NVIDIA_BLACKWELL_GB203) plus one
// shader_cache\boo_sah_sah.<ADAPTER_FAMILY>.psdb per additional GPU family. Only one explicit PSDB can be the
// device default, so the file named for this adapter's family is tried first, then the canonical file, then the rest
// (the runtime rejects caches built for another family or driver ABI, and the loader moves on to the next).
std::vector<std::filesystem::path> findBundledPsdbCandidates(const std::string& adapterFamily) noexcept {
    std::vector<std::filesystem::path> found;
    try {
        std::vector<std::filesystem::path> searchDirs;
        std::wstring modulePath(MAX_PATH, L'\0');
        for (;;) {
            const DWORD len = GetModuleFileNameW(nullptr, modulePath.data(), static_cast<DWORD>(modulePath.size()));
            if (len == 0) break;
            if (len < modulePath.size()) {
                modulePath.resize(len);
                searchDirs.push_back(std::filesystem::path(modulePath).parent_path() / L"shader_cache");
                break;
            }
            if (modulePath.size() >= 32768) break;
            const size_t nextSize = (std::min)(modulePath.size() * 2, static_cast<size_t>(32768));
            modulePath.resize(nextSize, L'\0');
        }
        std::error_code ec;
        const auto cwdCache = std::filesystem::current_path(ec) / L"shader_cache";
        if (!ec) {
            std::error_code eqEc;
            if (searchDirs.empty() || !std::filesystem::equivalent(searchDirs.front(), cwdCache, eqEc)) {
                searchDirs.push_back(cwdCache);
            }
        }

        for (const auto& dir : searchDirs) {
            ec.clear();
            if (!std::filesystem::is_directory(dir, ec) || ec) continue;
            std::filesystem::directory_iterator it(dir, ec);
            const std::filesystem::directory_iterator end;
            while (!ec && it != end) {
                std::error_code entryEc;
                if (it->is_regular_file(entryEc) && !entryEc && endsWithPsdb(it->path())) {
                    found.push_back(it->path());
                }
                it.increment(ec);
            }
            if (!found.empty()) break;
        }
        // Adapter family names can hold characters Windows file names cannot (AMD uses "AMD_NAVI48:gfx1201"),
        // so the bundled file name maps every character outside [A-Za-z0-9_-] to '_'.
        std::wstring safeFamily;
        for (const char ch : adapterFamily) {
            const bool keep = (ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') ||
                              ch == '_' || ch == '-';
            safeFamily.push_back(keep ? static_cast<wchar_t>(ch) : L'_');
        }
        const std::wstring familyName = safeFamily.empty()
            ? std::wstring()
            : lowerCopy(L"boo_sah_sah." + safeFamily + L".psdb");
        const auto rank = [&familyName](const std::wstring& lowerName) {
            if (!familyName.empty() && lowerName == familyName) return 0;
            if (lowerName == L"boo_sah_sah.psdb") return 1;
            return 2;
        };
        std::sort(found.begin(), found.end(), [&rank](const std::filesystem::path& a, const std::filesystem::path& b) {
            const std::wstring fa = lowerCopy(a.filename().wstring());
            const std::wstring fb = lowerCopy(b.filename().wstring());
            const int ra = rank(fa), rb = rank(fb);
            if (ra != rb) return ra < rb;
            return fa < fb;
        });
    } catch (...) {
        found.clear();
    }
    return found;
}
} // namespace

std::optional<D3D12Context::ShaderCacheStats> D3D12Context::queryShaderCacheStats() const noexcept {
    if (!impl_ || !impl_->device) return std::nullopt;
    ShaderCacheStats out{};
    out.explicitPsdbSupported = impl_->explicitPsdbSupported;
    out.explicitPsdbLoaded = impl_->explicitPsdbLoaded;
    out.psdbDisabledByOption = impl_->psdbDisabledByOption;
    out.agilitySdkVersion = impl_->agilitySdkVersion;
    out.adapterFamily = impl_->adapterFamily;
    out.psdbFilename = impl_->psdbFilename;
    out.statusCode = impl_->psdbStatusCode;
    out.statusDetail = impl_->psdbStatusDetail;

    ComPtr<IBooD3D12DeviceStatistics> statsIf;
    if (SUCCEEDED(impl_->device->QueryInterface(kIidD3D12DeviceStatistics,
                                                reinterpret_cast<void**>(statsIf.GetAddressOf()))) && statsIf) {
        BooD3D12StateObjectStatistics raw{};
        if (SUCCEEDED(statsIf->GetStateObjectStatistics(&raw))) {
            out.statsApiSupported = true;
            const auto& pso = raw.PipelineStateObjectStatistics;
            const uint32_t nonPsdb = pso.NumPSDBCacheMissed + pso.NumTotalCacheMissed + pso.NumCacheUnknown;
            out.defaultPsdbRegistered = (raw.DefaultPSDBRegistered != FALSE);
            out.psoCreated = pso.NumCreated;
            out.psoPsdbHits = pso.NumCreated >= nonPsdb ? (pso.NumCreated - nonPsdb) : 0u;
            out.psoPsdbCacheMissed = pso.NumPSDBCacheMissed;
            out.psoTotalCacheMissed = pso.NumTotalCacheMissed;
            out.psoCacheUnknown = pso.NumCacheUnknown;
            out.stateObjectsCreated = raw.StateObjectStatistics.NumCreated;
        }
    }

    if (out.psoPsdbHits > 0) {
        out.statusCode = "active";
        const std::string source = out.explicitPsdbLoaded
            ? ("explicit PSDB " + out.psdbFilename)
            : "registered system PSDB";
        out.statusDetail = "Used precompiled shaders (" + std::to_string(out.psoPsdbHits) + "/" +
                           std::to_string(out.psoCreated) + " startup pipelines from " + source + "; " +
                           std::to_string(out.psoTotalCacheMissed) + " compiled live)";
    } else if ((out.explicitPsdbLoaded || out.defaultPsdbRegistered) && out.statsApiSupported && out.psoCacheUnknown > 0) {
        out.statusCode = "attached_unverified";
        const std::string source = out.psdbFilename.empty() ? "system PSDB" : out.psdbFilename;
        out.statusDetail = "Shader cache attached (" + source + "), but " +
                           std::to_string(out.psoCacheUnknown) + "/" + std::to_string(out.psoCreated) +
                           " startup pipelines reported unknown cache origin";
    } else if ((out.explicitPsdbLoaded || out.defaultPsdbRegistered) && out.psoCreated > 0) {
        out.statusCode = "fallback_no_hits";
        const std::string source = out.psdbFilename.empty() ? "system PSDB" : out.psdbFilename;
        out.statusDetail = "Shader cache attached (" + source + "), but 0/" +
                           std::to_string(out.psoCreated) + " startup pipelines matched this GPU/driver (live driver fallback)";
    } else if (out.explicitPsdbLoaded && !out.statsApiSupported) {
        out.statusCode = "attached_unverified";
        out.statusDetail = "Explicit PSDB attached (" + out.psdbFilename + "), but D3D12 statistics were unavailable";
    }
    return out;
}

bool D3D12Context::initialize(
    HWND hwnd,
    uint32_t width,
    uint32_t height,
    bool forceWarp,
    bool enableDebugLayer,
    std::string* outError) {
    shutdown();
    impl_ = std::make_unique<Impl>();
    impl_->activityTag = activityTag_;
    impl_->headless = (hwnd == nullptr);
    setD3D12ApplicationIdentityIfSupported();
    if (!impl_->headless && !forceWarp) impl_->frameGeneration.load();

    if (enableDebugLayer) {
        ComPtr<ID3D12DeviceRemovedExtendedDataSettings> dred;
        if (SUCCEEDED(D3D12GetDebugInterface(IID_PPV_ARGS(&dred)))) {
            dred->SetAutoBreadcrumbsEnablement(D3D12_DRED_ENABLEMENT_FORCED_ON);
            dred->SetPageFaultEnablement(D3D12_DRED_ENABLEMENT_FORCED_ON);
        }
    }
    UINT dxgiFactoryFlags = 0;
    if (enableDebugLayer) {
        ComPtr<ID3D12Debug> debugController;
        if (SUCCEEDED(D3D12GetDebugInterface(IID_PPV_ARGS(&debugController)))) {
            debugController->EnableDebugLayer();
            impl_->debugLayerEnabled = true;
            dxgiFactoryFlags |= DXGI_CREATE_FACTORY_DEBUG;
            BOO_LOG_INFO("D3D12", "D3D12 debug layer enabled.");
        } else {
            BOO_LOG_WARN("D3D12", "D3D12 debug layer requested, but Graphics Tools SDKLayers not installed; continuing without it.");
        }
    }

    HRESULT hr = CreateDXGIFactory2(dxgiFactoryFlags, IID_PPV_ARGS(&impl_->factory));
    if (FAILED(hr)) {
        hr = CreateDXGIFactory2(0, IID_PPV_ARGS(&impl_->factory));
    }
    if (FAILED(hr) || !impl_->factory) {
        if (outError) *outError = "CreateDXGIFactory2 failed (" + hrHex(hr) + ")";
        return false;
    }

    BOOL tearing = FALSE;
    if (SUCCEEDED(impl_->factory->CheckFeatureSupport(DXGI_FEATURE_PRESENT_ALLOW_TEARING, &tearing, sizeof(tearing)))) {
        impl_->allowTearing = (tearing == TRUE);
    }

    ComPtr<IDXGIAdapter1> chosenAdapter;
    bool tooOld = false; // a hardware adapter without Shader Model 6.0
    if (forceWarp) {
        hr = impl_->factory->EnumWarpAdapter(IID_PPV_ARGS(&chosenAdapter));
        if (SUCCEEDED(hr) && chosenAdapter) {
            hr = D3D12CreateDevice(chosenAdapter.Get(), D3D_FEATURE_LEVEL_11_0, IID_PPV_ARGS(&impl_->device));
            isWarp_ = true;
        }
    } else {
        ComPtr<IDXGIAdapter1> candidate;
        for (UINT idx = 0;
             SUCCEEDED(impl_->factory->EnumAdapterByGpuPreference(
                 idx, lowPowerAdapter_ ? DXGI_GPU_PREFERENCE_MINIMUM_POWER : DXGI_GPU_PREFERENCE_HIGH_PERFORMANCE,
                 IID_PPV_ARGS(&candidate)));
             ++idx) {
            DXGI_ADAPTER_DESC1 desc{};
            candidate->GetDesc1(&desc);
            if (benchmark_ && (desc.AdapterLuid.HighPart != benchmark_->luidHigh ||
                               desc.AdapterLuid.LowPart != static_cast<DWORD>(benchmark_->luidLow))) continue;
            if ((desc.Flags & DXGI_ADAPTER_FLAG_SOFTWARE) != 0) {
                continue;
            }
            if (SUCCEEDED(D3D12CreateDevice(candidate.Get(), D3D_FEATURE_LEVEL_11_0, IID_PPV_ARGS(&impl_->device)))) {
                if (!supportsShaderModel6(impl_->device.Get())) {
                    impl_->device.Reset();
                    tooOld = true;
                    continue;
                }
                chosenAdapter = candidate;
                isWarp_ = false;
                break;
            }
        }
        // Graceful fallback to WARP if no hardware D3D12 GPU succeeded. A PC whose only GPU is too old gets the
        // plain "unsupported graphics device" message instead of the software renderer's test picture.
        if (!impl_->device && !tooOld && !benchmark_) {
            if (SUCCEEDED(impl_->factory->EnumWarpAdapter(IID_PPV_ARGS(&chosenAdapter))) && chosenAdapter) {
                if (SUCCEEDED(D3D12CreateDevice(chosenAdapter.Get(), D3D_FEATURE_LEVEL_11_0, IID_PPV_ARGS(&impl_->device)))) {
                    isWarp_ = true;
                    BOO_LOG_WARN("D3D12", "No hardware D3D12 adapter succeeded; fell back to WARP software adapter.");
                }
            }
        }
    }

    if (!impl_->device || !chosenAdapter) {
        if (outError) {
            *outError = tooOld ? "The graphics adapter has no Shader Model 6.0, which BOO SAH SAH needs; a newer "
                                 "graphics driver may add it."
                               : "No compatible Direct3D 12 device found on this system.";
        }
        return false;
    }
    // Windows 11 supplies Device5. Require its removal path before creating any
    // queue so a failed bounded drain can never leave live work using freed data.
    if (FAILED(impl_->device.As(&impl_->removalDevice))) {
        if (outError) *outError = "Direct3D 12 runtime lacks the safe device-removal interface required by Windows 11.";
        return false;
    }

    chosenAdapter.As(&impl_->adapter3);
    DXGI_ADAPTER_DESC1 adapterDesc{};
    chosenAdapter->GetDesc1(&adapterDesc);
    adapterName_ = w2u8(adapterDesc.Description);
    vendorId_    = adapterDesc.VendorId;
    deviceId_    = adapterDesc.DeviceId;
    dedicatedVideoMemoryBytes_ = static_cast<uint64_t>(adapterDesc.DedicatedVideoMemory);
    luidLow_     = static_cast<int32_t>(adapterDesc.AdapterLuid.LowPart);
    luidHigh_    = adapterDesc.AdapterLuid.HighPart;

    // Attach bundled precompiled shader database (.psdb) via retail Agility SDK 1.621.0
    // device-wide default explicit PSDB API (zero d3dconfig / registry overrides required).
    {
        const bool disabledByOpt = disablePsdb_ || envDisablesPsdb();
        impl_->psdbDisabledByOption = disabledByOpt;
#if defined(__ID3D12Device16_INTERFACE_DEFINED__) && defined(__ID3D12Device17_INTERFACE_DEFINED__)
        D3D12_FEATURE_DATA_SHADERCACHE_ABI_SUPPORT abiSupport{};
        if (SUCCEEDED(impl_->device->CheckFeatureSupport(D3D12_FEATURE_SHADER_CACHE_ABI_SUPPORT,
                                                         &abiSupport, sizeof(abiSupport)))) {
            impl_->adapterFamily = w2u8(abiSupport.szAdapterFamily);
        }
        D3D12_FEATURE_DATA_EXPLICIT_PSDBS explicitPsdbs{};
        if (SUCCEEDED(impl_->device->CheckFeatureSupport(D3D12_FEATURE_EXPLICIT_PSDBS,
                                                         &explicitPsdbs, sizeof(explicitPsdbs)))) {
            impl_->explicitPsdbSupported = (explicitPsdbs.ExplicitPsdbsSupported != FALSE);
        }
        ComPtr<ID3D12Device16> dev16;
        ComPtr<ID3D12Device17> dev17;
        const bool hasDevice17 = SUCCEEDED(impl_->device.As(&dev16)) && dev16 &&
                                 SUCCEEDED(impl_->device.As(&dev17)) && dev17;
        if (hasDevice17) {
#ifdef BOO_AGILITY_SDK_VERSION
            impl_->agilitySdkVersion = BOO_AGILITY_SDK_VERSION;
#else
            impl_->agilitySdkVersion = 621;
#endif
        }
        if (disabledByOpt) {
            impl_->psdbStatusCode = "disabled";
            impl_->psdbStatusDetail = "Disabled via --no-shader-cache (live driver compilation)";
            BOO_LOG_INFO("D3D12", "Precompiled shader cache: disabled via --no-shader-cache.");
        } else {
            const auto candidates = findBundledPsdbCandidates(impl_->adapterFamily);
            if (candidates.empty()) {
                impl_->psdbStatusCode = "unavailable_no_file";
                impl_->psdbStatusDetail = "No bundled .psdb shader cache found in shader_cache/";
            } else if (!impl_->explicitPsdbSupported || !hasDevice17) {
                impl_->psdbFilename = w2u8(candidates.front().filename().c_str());
                impl_->psdbStatusCode = "fallback_unsupported";
                impl_->psdbStatusDetail = isWarp_
                    ? "WARP software renderer does not support explicit precompiled shader databases (live fallback)"
                    : "D3D12 runtime or GPU driver does not support explicit precompiled shader databases (live fallback)";
                BOO_LOG_INFO("D3D12", "Precompiled shader cache fallback: " + impl_->psdbStatusDetail);
            } else {
                HRESULT lastHr = E_FAIL;
                for (const auto& cand : candidates) {
                    const std::wstring wpath = cand.wstring();
                    D3D12_CACHE_FILE_DESC fdesc{};
                    fdesc.Types = D3D12_CACHE_VALUE_TYPE_FLAGS_OBJECT_CODE | D3D12_CACHE_VALUE_TYPE_FLAGS_METADATA;
                    fdesc.MaximumSizeBytes = 0;
                    fdesc.pPath = wpath.c_str();

                    D3D12_SHADER_CACHE_SESSION_DESC1 sdesc{};
                    sdesc.Mode = D3D12_SHADER_CACHE_MODE_FILE;
                    sdesc.File.pDescs = &fdesc;
                    sdesc.File.NumDescs = 1;
                    sdesc.File.Flags = D3D12_SHADER_CACHE_SESSION_FILE_FLAG_READ_ONLY |
                                       D3D12_SHADER_CACHE_SESSION_FILE_FLAG_OPEN_EXISTING_ONLY;

                    ComPtr<ID3D12ShaderCacheSession1> sess;
                    lastHr = dev16->CreateShaderCacheSession1(&sdesc, IID_PPV_ARGS(&sess));
                    if (SUCCEEDED(lastHr) && sess) {
                        lastHr = dev17->SetDefaultPrecompiledShaderCacheSession(
                            sess.Get(), D3D12_SHADER_CACHE_SESSION_SUBOBJECT_FLAG_NONE);
                        if (SUCCEEDED(lastHr)) {
                            impl_->explicitPsdbSession = std::move(sess);
                            impl_->explicitPsdbLoaded = true;
                            const uint8_t psdbActiveFlag = 1;
                            (void)impl_->device->SetPrivateData(
                                kPrivateGuidExplicitPsdbActive, sizeof(psdbActiveFlag), &psdbActiveFlag);
                            impl_->psdbFilename = w2u8(cand.filename().c_str());
                            impl_->psdbStatusCode = "attached";
                            impl_->psdbStatusDetail = "Attached explicit PSDB (" + impl_->psdbFilename + ")";
                            BOO_LOG_INFO("D3D12", "Precompiled shader cache attached: " + impl_->psdbFilename +
                                                  " (explicit device-default PSDB, family=" +
                                                  (impl_->adapterFamily.empty() ? "unknown" : impl_->adapterFamily) + ")");
                            break;
                        }
                    }
                }
                if (!impl_->explicitPsdbLoaded) {
                    impl_->psdbFilename = w2u8(candidates.front().filename().c_str());
                    impl_->psdbStatusCode = "fallback_incompatible";
                    impl_->psdbStatusDetail = "Bundled cache (" + impl_->psdbFilename +
                                              ") did not match this GPU/driver (" + hrHex(lastHr) +
                                              "); running live driver fallback";
                    BOO_LOG_INFO("D3D12", "Precompiled shader cache fallback: " + impl_->psdbStatusDetail);
                }
            }
        }
#else
        if (disabledByOpt) {
            impl_->psdbStatusCode = "disabled";
            impl_->psdbStatusDetail = "Disabled via --no-shader-cache (live driver compilation)";
        } else {
            const auto candidates = findBundledPsdbCandidates(std::string());
            if (!candidates.empty()) impl_->psdbFilename = w2u8(candidates.front().filename().c_str());
            impl_->psdbStatusCode = "fallback_unsupported";
            impl_->psdbStatusDetail = "Build compiled without Agility SDK 1.621.0 explicit PSDB support (live fallback)";
        }
#endif
    }

    D3D12_COMMAND_QUEUE_DESC queueDesc{};
    queueDesc.Type  = D3D12_COMMAND_LIST_TYPE_DIRECT;
    queueDesc.Flags = D3D12_COMMAND_QUEUE_FLAG_NONE;
    if (!impl_->headless && !forceWarp && impl_->frameGeneration.attach(impl_->device.Get())) {
        void* factory=impl_->factory.Get();void* device=impl_->device.Get();
        if (impl_->frameGeneration.upgrade(&factory) && factory!=impl_->factory.Get())
            impl_->fgFactory.Attach(static_cast<IDXGIFactory2*>(factory));
        if (impl_->frameGeneration.upgrade(&device) && device!=impl_->device.Get())
            impl_->fgDevice.Attach(static_cast<ID3D12Device*>(device));
        if (!impl_->fgFactory || !impl_->fgDevice) {
            impl_->frameGeneration.disablePresentation();impl_->fgDevice.Reset();impl_->fgFactory.Reset();
        }
    }
    auto* queueDevice=impl_->fgDevice ? impl_->fgDevice.Get() : impl_->device.Get();
    hr = queueDevice->CreateCommandQueue(&queueDesc, IID_PPV_ARGS(&impl_->commandQueue));
    if(FAILED(hr) && impl_->fgDevice) {
        impl_->frameGeneration.disablePresentation();impl_->fgFactory.Reset();impl_->fgDevice.Reset();
        hr=impl_->device->CreateCommandQueue(&queueDesc,IID_PPV_ARGS(&impl_->commandQueue));
    }
    if (FAILED(hr)) {
        if (outError) *outError = "CreateCommandQueue failed (" + hrHex(hr) + ")";
        return false;
    }
    impl_->commandQueue->GetTimestampFrequency(&impl_->gpuTimestampFreq);

    hr = impl_->device->CreateFence(0, D3D12_FENCE_FLAG_NONE, IID_PPV_ARGS(&impl_->fence));
    if (FAILED(hr)) {
        if (outError) *outError = "CreateFence failed (" + hrHex(hr) + ")";
        return false;
    }
    impl_->fenceEvent = CreateEventW(nullptr, FALSE, FALSE, nullptr);
    if (!impl_->fenceEvent) {
        if (outError) *outError = "CreateEventW for D3D12 fence failed";
        return false;
    }

    for (uint32_t i = 0; i < kFrameCount; ++i) {
        hr = impl_->device->CreateCommandAllocator(
            D3D12_COMMAND_LIST_TYPE_DIRECT,
            IID_PPV_ARGS(&impl_->commandAllocators[i]));
        if (FAILED(hr)) {
            if (outError) *outError = "CreateCommandAllocator failed (" + hrHex(hr) + ")";
            return false;
        }
    }

    hr = impl_->device->CreateCommandList(
        0,
        D3D12_COMMAND_LIST_TYPE_DIRECT,
        impl_->commandAllocators[0].Get(),
        nullptr,
        IID_PPV_ARGS(&impl_->commandList));
    if (FAILED(hr)) {
        if (outError) *outError = "CreateCommandList failed (" + hrHex(hr) + ")";
        return false;
    }
    impl_->commandList->Close();

    // Secondary lightweight command list + mid-frame scene fence for Reflex 2 Late-Latch Frame Warp.
    if (SUCCEEDED(impl_->device->CreateFence(0, D3D12_FENCE_FLAG_NONE, IID_PPV_ARGS(&impl_->sceneFence)))) {
        impl_->sceneFenceEvent = CreateEventW(nullptr, FALSE, FALSE, nullptr);
        bool warpAllocsOk = (impl_->sceneFenceEvent != nullptr);
        for (uint32_t i = 0; warpAllocsOk && i < kFrameCount; ++i) {
            warpAllocsOk = SUCCEEDED(impl_->device->CreateCommandAllocator(
                D3D12_COMMAND_LIST_TYPE_DIRECT, IID_PPV_ARGS(&impl_->warpCommandAllocators[i])));
        }
        if (warpAllocsOk && SUCCEEDED(impl_->device->CreateCommandList(
                0, D3D12_COMMAND_LIST_TYPE_DIRECT, impl_->warpCommandAllocators[0].Get(), nullptr,
                IID_PPV_ARGS(&impl_->warpCommandList)))) {
            impl_->warpCommandList->Close();
        } else {
            impl_->warpCommandList.Reset();
            impl_->sceneFence.Reset();
            if (impl_->sceneFenceEvent) {
                CloseHandle(impl_->sceneFenceEvent);
                impl_->sceneFenceEvent = nullptr;
            }
        }
    }

    // Timestamp query heap + readback buffer (5 * kFrameCount uint64_t timestamps)
    D3D12_QUERY_HEAP_DESC qhDesc{};
    qhDesc.Type  = D3D12_QUERY_HEAP_TYPE_TIMESTAMP;
    qhDesc.Count = kFrameCount * kTimestampsPerFrame;
    if (SUCCEEDED(impl_->device->CreateQueryHeap(&qhDesc, IID_PPV_ARGS(&impl_->timestampHeap)))) {
        D3D12_HEAP_PROPERTIES readbackHeap{};
        readbackHeap.Type = D3D12_HEAP_TYPE_READBACK;

        D3D12_RESOURCE_DESC bufDesc{};
        bufDesc.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
        bufDesc.Width = sizeof(uint64_t) * kFrameCount * kTimestampsPerFrame;
        bufDesc.Height = 1;
        bufDesc.DepthOrArraySize = 1;
        bufDesc.MipLevels = 1;
        bufDesc.SampleDesc.Count = 1;
        bufDesc.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;

        impl_->device->CreateCommittedResource(
            &readbackHeap,
            D3D12_HEAP_FLAG_NONE,
            &bufDesc,
            D3D12_RESOURCE_STATE_COPY_DEST,
            nullptr,
            IID_PPV_ARGS(&impl_->timestampReadback));
    }

    width_  = std::max<uint32_t>(1, width);
    height_ = std::max<uint32_t>(1, height);

    if (impl_->headless) {
        impl_->backBufferFormat = DXGI_FORMAT_R8G8B8A8_UNORM;
        return true;
    }

    // Section 3.1 + M1 [G1.1]: 10-bit SDR swapchain with checked Rec.709 G22 color space & scoped 8-bit fallback
    const DXGI_FORMAT candidateFormats[2] = {
        DXGI_FORMAT_R10G10B10A2_UNORM,
        DXGI_FORMAT_R8G8B8A8_UNORM
    };
    const UINT baseTearingFlag = impl_->allowTearing ? DXGI_SWAP_CHAIN_FLAG_ALLOW_TEARING : 0u;
    const UINT candidateFlags[2] = {
        baseTearingFlag | DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT,
        baseTearingFlag
    };

    HRESULT lastSwapHr = E_FAIL;
    for (int attempt=0;attempt<(impl_->fgFactory ? 2 : 1) && !impl_->swapChain;++attempt) {
    auto* factory=attempt==0 && impl_->fgFactory ? impl_->fgFactory.Get() : impl_->factory.Get();
    if (attempt==1) impl_->frameGeneration.disablePresentation();
    for (DXGI_FORMAT fmt : candidateFormats) {
        for (UINT flags : candidateFlags) {
            DXGI_SWAP_CHAIN_DESC1 scDesc{};
            scDesc.BufferCount = kFrameCount;
            scDesc.Width       = width_;
            scDesc.Height      = height_;
            scDesc.Format      = fmt;
            scDesc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
            scDesc.SwapEffect  = DXGI_SWAP_EFFECT_FLIP_DISCARD;
            scDesc.SampleDesc.Count = 1;
            scDesc.Flags       = flags;

            // Keep both candidate COM pointers strictly scoped so failed 10-bit checks
            // release all flip-model swapchain references on hwnd before retrying 8-bit!
            ComPtr<IDXGISwapChain1> candSc1;
            lastSwapHr = factory->CreateSwapChainForHwnd(
                impl_->commandQueue.Get(),
                hwnd,
                &scDesc,
                nullptr,
                nullptr,
                &candSc1);
            if (FAILED(lastSwapHr) || !candSc1) {
                continue;
            }

            ComPtr<IDXGISwapChain4> candSc4;
            if (FAILED(candSc1.As(&candSc4)) || !candSc4) {
                continue;
            }

            if (fmt == DXGI_FORMAT_R10G10B10A2_UNORM) {
                UINT csSupport = 0;
                const HRESULT csHr = candSc4->CheckColorSpaceSupport(
                    DXGI_COLOR_SPACE_RGB_FULL_G22_NONE_P709,
                    &csSupport);
                if (FAILED(csHr) || (csSupport & DXGI_SWAP_CHAIN_COLOR_SPACE_SUPPORT_FLAG_PRESENT) == 0) {
                    continue;
                }
                if (FAILED(candSc4->SetColorSpace1(DXGI_COLOR_SPACE_RGB_FULL_G22_NONE_P709))) {
                    continue;
                }
            }

            impl_->swapChain = std::move(candSc4);
            impl_->backBufferFormat = fmt;
            impl_->swapChainFlags = flags;
            break;
        }
        if (impl_->swapChain) {
            break;
        }
    }

    }
    if (!impl_->swapChain) {
        if (outError) *outError = "CreateSwapChainForHwnd failed (" + hrHex(lastSwapHr) + ")";
        return false;
    }

    impl_->factory->MakeWindowAssociation(hwnd, DXGI_MWA_NO_ALT_ENTER);

    if ((impl_->swapChainFlags & DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT) != 0) {
        impl_->swapChain->SetMaximumFrameLatency(2);
        impl_->waitableHandle = impl_->swapChain->GetFrameLatencyWaitableObject();
    }

    BOO_LOG_INFO(
        "D3D12",
        std::string("Swapchain initialized: ") +
            (impl_->backBufferFormat == DXGI_FORMAT_R10G10B10A2_UNORM ? "10-bit R10G10B10A2_UNORM (Rec.709 G2.2 SDR)" : "8-bit R8G8B8A8_UNORM") +
            " | WaitableLatency=" + (impl_->waitableHandle ? "ON(max=2)" : "OFF"));
    startupCheckpoint();

    D3D12_DESCRIPTOR_HEAP_DESC rtvHeapDesc{};
    rtvHeapDesc.NumDescriptors = kFrameCount;
    rtvHeapDesc.Type  = D3D12_DESCRIPTOR_HEAP_TYPE_RTV;
    rtvHeapDesc.Flags = D3D12_DESCRIPTOR_HEAP_FLAG_NONE;
    hr = impl_->device->CreateDescriptorHeap(&rtvHeapDesc, IID_PPV_ARGS(&impl_->rtvHeap));
    if (FAILED(hr)) {
        if (outError) *outError = "CreateDescriptorHeap(RTV) failed (" + hrHex(hr) + ")";
        return false;
    }
    impl_->rtvDescriptorSize = impl_->device->GetDescriptorHandleIncrementSize(D3D12_DESCRIPTOR_HEAP_TYPE_RTV);

    D3D12_CPU_DESCRIPTOR_HANDLE rtvHandle = impl_->rtvHeap->GetCPUDescriptorHandleForHeapStart();
    for (uint32_t i = 0; i < kFrameCount; ++i) {
        hr = impl_->swapChain->GetBuffer(i, IID_PPV_ARGS(&impl_->renderTargets[i]));
        if (FAILED(hr)) {
            if (outError) *outError = "SwapChain GetBuffer failed (" + hrHex(hr) + ")";
            return false;
        }
        impl_->device->CreateRenderTargetView(impl_->renderTargets[i].Get(), nullptr, rtvHandle);
        rtvHandle.ptr += impl_->rtvDescriptorSize;
    }
    impl_->frameIndex = impl_->swapChain->GetCurrentBackBufferIndex();
    return true;
}

void D3D12Context::shutdown() noexcept {
    if (!impl_) return;
    auto t = std::chrono::steady_clock::now();
    auto lap = [&t](const char* what) {
        const auto now = std::chrono::steady_clock::now();
        char line[160]{};
        std::snprintf(line, sizeof(line), "D3D12 shutdown: %s took %.0f ms", what,
                      std::chrono::duration<double, std::milli>(now - t).count());
        BOO_LOG_DEBUG("Shutdown", line);
        t = now;
    };
    retireGpuForShutdown();
    lap("GPU retire");
#if defined(__ID3D12Device17_INTERFACE_DEFINED__) && defined(__ID3D12ShaderCacheSession1_INTERFACE_DEFINED__)
    if (impl_->explicitPsdbSession && impl_->device) {
        (void)impl_->device->SetPrivateData(kPrivateGuidExplicitPsdbActive, 0, nullptr);
        ComPtr<ID3D12Device17> dev17;
        if (SUCCEEDED(impl_->device.As(&dev17)) && dev17) {
            (void)dev17->SetDefaultPrecompiledShaderCacheSession(
                nullptr, D3D12_SHADER_CACHE_SESSION_SUBOBJECT_FLAG_NONE);
        }
        impl_->explicitPsdbSession.Reset();
    }
#endif
    impl_->frameGeneration.shutdown();
    lap("frame generation (Streamline)");
    if (impl_->directNgxInitialized) shutdownNgxDevice(impl_->device.Get());
    lap("NGX");
    if (impl_->waitableHandle) {
        CloseHandle(impl_->waitableHandle);
        impl_->waitableHandle = nullptr;
    }
    if (impl_->fenceEvent) {
        CloseHandle(impl_->fenceEvent);
        impl_->fenceEvent = nullptr;
    }
    if (impl_->sceneFenceEvent) {
        CloseHandle(impl_->sceneFenceEvent);
        impl_->sceneFenceEvent = nullptr;
    }
    // After a start that compiled shaders, the driver finishes its own background shader work
    // when the device is released: measured at 43 s after a cold start, under 0.1 s when warm.
    impl_.reset();
    lap("device and resources released");
    presentCount_ = 0;
    presentStallCount_ = 0;
}

bool D3D12Context::waitForGpu(const char* callerActivity) noexcept {
    ActivityTagScope activity(impl_ ? impl_->activityTag : nullptr, callerActivity);
    if (!impl_ || !impl_->commandQueue || !impl_->fence || !impl_->fenceEvent) return false;
    const auto failed = [this]() noexcept {
        impl_->synchronizationFailed = true;
        // Teardown (retireGpuForShutdown) drains or, on WARP, refuses to free in-flight
        // resources. Retiring here as well terminated the process while a queue that was
        // only briefly blocked could still drain (the quarantine integration test).
        return false;
    };
    if (impl_->synchronizationFailed || impl_->injectedDeviceLost ||
        FAILED(impl_->device->GetDeviceRemovedReason())) return failed();
    const uint64_t value = impl_->nextFenceValue++;
    if (FAILED(impl_->commandQueue->Signal(impl_->fence.Get(), value))) {
        return failed();
    }
    // UINT64_MAX is the documented removed-device sentinel, not fence completion.
    if (impl_->fence->GetCompletedValue() == std::numeric_limits<uint64_t>::max()) {
        return failed();
    }
    if (const int slowMs = simulatedSlowDriverMs(); slowMs > 0) Sleep(static_cast<DWORD>(slowMs / 4)); // test only
    if (impl_->fence->GetCompletedValue() < value) {
        if (FAILED(impl_->fence->SetEventOnCompletion(value, impl_->fenceEvent))) {
            return failed();
        }
        const ULONGLONG deadline = GetTickCount64() +
            (isWarp_ ? kWarpGpuWaitTimeoutMs :
             (StartupProgress::instance().active() ? kStartupGpuWaitTimeoutMs : kGpuWaitTimeoutMs));
        for (;;) {
            const DWORD result = WaitForSingleObjectEx(impl_->fenceEvent, 100, FALSE);
            const uint64_t completed = impl_->fence->GetCompletedValue();
            if (completed >= value && completed != std::numeric_limits<uint64_t>::max()) break;
            // A viewer closing during beginFrame can leave an earlier completion event registered.
            if ((result != WAIT_OBJECT_0 && result != WAIT_TIMEOUT) ||
                completed == std::numeric_limits<uint64_t>::max() || FAILED(impl_->device->GetDeviceRemovedReason()) ||
                GetTickCount64() >= deadline) {
                return failed();
            }
        }
    }
    if (!checkDeviceHealthy()) return failed();
    return true;
}

bool D3D12Context::retireGpuForShutdown() noexcept {
    if (!impl_ || !impl_->device || !impl_->commandQueue) return true;
    if (impl_->teardownRetired) return impl_->teardownDrained;
    impl_->synchronizationFailed = true; // Never make allocators reusable again.
    const auto finish = [&](bool drained) {
        impl_->teardownRetired = true;
        impl_->teardownDrained = drained;
        if (!drained && isWarp_) {
            // WARP may still use process memory after device removal. Never run
            // destructors or release resources unless the queue really drained.
            const HRESULT reason = impl_->device->GetDeviceRemovedReason();
            BOO_LOG_ERROR("D3D12", "WARP queue did not retire; removed reason " + hrHex(reason) +
                "; terminating without releasing in-flight resources (exit 4319).");
            try { if (fatalRetirementHandler_) fatalRetirementHandler_(); }
            catch (...) { BOO_LOG_ERROR("Diagnostics", "Fatal WARP diagnostics export failed."); }
            std::cout.flush();
            std::cerr.flush();
            std::fflush(nullptr);
            TerminateProcess(GetCurrentProcess(), kWarpRetirementFailureExitCode);
            for (;;) Sleep(INFINITE);
        }
        return drained;
    };
    if (FAILED(impl_->device->GetDeviceRemovedReason())) return finish(false);
    // The synthetic removal hook already drained the queue before setting its flag.
    if (impl_->injectedDeviceLost) return finish(true);

    // A previous timed-out SetEventOnCompletion can still signal its event later.
    // Poll this fresh fence target instead of trusting an old event notification.
    const uint64_t value = impl_->nextFenceValue++;
    if (impl_->fence && SUCCEEDED(impl_->commandQueue->Signal(impl_->fence.Get(), value))) {
        const ULONGLONG deadline = GetTickCount64() + (isWarp_ ? kWarpGpuWaitTimeoutMs : kGpuWaitTimeoutMs);
        for (;;) {
            const uint64_t completed = impl_->fence->GetCompletedValue();
            if (completed == std::numeric_limits<uint64_t>::max() ||
                FAILED(impl_->device->GetDeviceRemovedReason())) return finish(false);
            if (completed >= value) return finish(true);
            if (GetTickCount64() >= deadline) break;
            Sleep(1);
        }
    }
    // RemoveDevice cancels use of this device and signals its fences to UINT64_MAX;
    // that is removal, not successful GPU completion. Device5 was required before
    // queue creation, so all paths with submitted work have this interface.
    BOO_LOG_ERROR("D3D12", "GPU teardown drain failed; removing D3D12 device before releasing resources.");
    impl_->removalDevice->RemoveDevice();
    return finish(false);
}

bool D3D12Context::injectDeviceLostForTest() noexcept {
    if (!impl_ || impl_->frameOpen || !waitForGpu("waitForGpu: device-loss injection")) return false;
    impl_->injectedDeviceLost = true;
    BOO_LOG_WARN("D3D12", "Injected device loss after retiring GPU work (physical device remains intact).");
    return true;
}

bool D3D12Context::injectSynchronizationFailureForTest() noexcept {
    if (!impl_ || impl_->frameOpen || !checkDeviceHealthy()) return false;
    impl_->synchronizationFailed = true;
    return true;
}

bool D3D12Context::executeSingleCommandListAndWait(
    const std::function<void(void* cmdList)>& recordFn,
    std::string* outError) {
    if (!impl_ || !impl_->device || !impl_->commandQueue || !impl_->commandList) {
        if (outError) *outError = "D3D12Context not initialized";
        return false;
    }
    if (impl_->frameOpen) {
        if (outError) *outError = "Cannot call executeSingleCommandListAndWait while a swapchain frame is open";
        return false;
    }

    waitForGpu("waitForGpu: single-command setup");
    if (!checkDeviceHealthy(outError)) return false;
    HRESULT hr = impl_->commandAllocators[0]->Reset();
    if (FAILED(hr)) {
        if (outError) *outError = "CommandAllocator[0]->Reset failed (" + hrHex(hr) + ")";
        return false;
    }
    hr = impl_->commandList->Reset(impl_->commandAllocators[0].Get(), nullptr);
    if (FAILED(hr)) {
        if (outError) *outError = "CommandList->Reset failed (" + hrHex(hr) + ")";
        return false;
    }

    recordFn(impl_->commandList.Get());

    hr = impl_->commandList->Close();
    if (FAILED(hr)) {
        if (outError) *outError = "CommandList->Close failed (" + hrHex(hr) + ")";
        return false;
    }

    ID3D12CommandList* lists[] = {impl_->commandList.Get()};
    impl_->commandQueue->ExecuteCommandLists(1, lists);
    waitForGpu("waitForGpu: single-command completion");
    return checkDeviceHealthy(outError);
}

bool D3D12Context::resize(uint32_t width, uint32_t height) {
    if (!impl_ || impl_->headless || !impl_->swapChain) return false;
    if (impl_->frameOpen || !checkDeviceHealthy()) return false;
    if (width == 0 || height == 0) return true;
    if (width == width_ && height == height_) return true;

    if (!waitForGpu("waitForGpu: swapchain resize") || !checkDeviceHealthy()) return false;
    impl_->frameGeneration.invalidate();
    impl_->fgHudless.Reset();impl_->fgUiAlpha.Reset();impl_->fgTargetsBound=false;
    for (uint32_t i = 0; i < kFrameCount; ++i) {
        impl_->renderTargets[i].Reset();
        impl_->frameFenceValues[i] = 0;
        impl_->frameRecordedMask[i] = 0;
    }

    ActivityTagScope resizeActivity(impl_->activityTag, "swapchain resize");
    const HRESULT hr = impl_->swapChain->ResizeBuffers(
        kFrameCount,
        width,
        height,
        impl_->backBufferFormat,
        impl_->swapChainFlags);
    if (FAILED(hr)) {
        BOO_LOG_ERROR("D3D12", "SwapChain::ResizeBuffers failed (" + hrHex(hr) + ")");
        return false;
    }

    width_  = width;
    height_ = height;
    D3D12_CPU_DESCRIPTOR_HANDLE rtvHandle = impl_->rtvHeap->GetCPUDescriptorHandleForHeapStart();
    for (uint32_t i = 0; i < kFrameCount; ++i) {
        if (FAILED(impl_->swapChain->GetBuffer(i, IID_PPV_ARGS(&impl_->renderTargets[i])))) {
            return false;
        }
        impl_->device->CreateRenderTargetView(impl_->renderTargets[i].Get(), nullptr, rtvHandle);
        rtvHandle.ptr += impl_->rtvDescriptorSize;
    }
    impl_->frameIndex = impl_->swapChain->GetCurrentBackBufferIndex();
    return true;
}

bool D3D12Context::beginFrame(const std::function<bool()>& keepWaiting) {
    if (!impl_ || impl_->headless || !impl_->swapChain || impl_->frameOpen) return false;

    std::string healthReason;
    if (!checkDeviceHealthy(&healthReason)) {
        BOO_LOG_ERROR("D3D12", "beginFrame checkDeviceHealthy failed: " + healthReason);
        return false;
    }
    if (impl_->occluded) {
        ActivityTagScope activity(impl_->activityTag, "Present (occlusion test)");
        const HRESULT testHr = impl_->swapChain->Present(0, DXGI_PRESENT_TEST);
        if (FAILED(testHr)) {
            impl_->synchronizationFailed = true;
            return false;
        }
        if (testHr == DXGI_STATUS_OCCLUDED) {
            // Display is powered off / locked during non-minimized (--no-activate) execution.
            // Pace gently at ~60 Hz while still executing and verifying real GPU frames via fence sync.
            Sleep(16);
        } else {
            impl_->occluded = false;
        }
    }
    if (impl_->waitableHandle) {
        if (impl_->occluded) {
            // Drain any signaled latency token without blocking if DWM VBlank is asleep while occluded.
            (void)WaitForSingleObjectEx(impl_->waitableHandle, 0, FALSE);
        } else {
            ActivityTagScope activity(impl_->activityTag, "beginFrame latency wait");
            const auto waitRes = waitForFrameHandle(impl_->waitableHandle, 1000, keepWaiting);
            if (!waitRes) return false;
            if (*waitRes == WAIT_TIMEOUT) {
                // A very slow frame. Carry on, paced by the frame fence below, rather than draw nothing and
                // wait another second.
                static bool reported = false;
                if (!reported) BOO_LOG_WARN("D3D12", "Frame latency wait timed out; pacing slow frames on their fences.");
                reported = true;
            } else if (*waitRes != WAIT_OBJECT_0) {
                // A broken wait handle would otherwise fail every frame without a recovery: quarantine instead.
                BOO_LOG_WARN("D3D12", "beginFrame waitableHandle wait returned " + std::to_string(*waitRes));
                impl_->synchronizationFailed = true;
                return false;
            }
        }
    }

    impl_->frameIndex = impl_->swapChain->GetCurrentBackBufferIndex();
    const uint64_t requiredFence = impl_->frameFenceValues[impl_->frameIndex];
    if (requiredFence > 0 && impl_->fence->GetCompletedValue() < requiredFence) {
        ActivityTagScope activity(impl_->activityTag, "beginFrame fence wait");
        // fenceEvent is auto-reset and shared with waitForGpu, which can return on the fence value and leave its
        // signal behind. Drop any stale signal, register once, and accept only the fence value, under one deadline.
        (void)WaitForSingleObjectEx(impl_->fenceEvent, 0, FALSE);
        if (FAILED(impl_->fence->SetEventOnCompletion(requiredFence, impl_->fenceEvent))) {
            impl_->synchronizationFailed = true;
            return false;
        }
        const auto waitRes = waitForFrameHandle(
            impl_->fenceEvent,
            static_cast<DWORD>(isWarp_ ? kWarpGpuWaitTimeoutMs : kGpuWaitTimeoutMs),
            keepWaiting,
            [this, requiredFence] { return impl_->fence->GetCompletedValue() >= requiredFence; });
        if (!waitRes) return false;
        const uint64_t completed = impl_->fence->GetCompletedValue();
        if (completed < requiredFence || completed == std::numeric_limits<uint64_t>::max()) {
            impl_->synchronizationFailed = true;
            return false;
        }
    }
    if (!checkDeviceHealthy()) return false;

    // A missing timestamp must not repeat the preceding slot's measurement.
    impl_->lastPassTimings = {};
    // Read resolved 7-point GPU timestamps from this retired frame slot (zero GPU stall)
    if (requiredFence > 0 && impl_->timestampReadback && impl_->gpuTimestampFreq > 0) {
        const uint32_t slot = impl_->frameIndex;
        const size_t base = static_cast<size_t>(slot) * kTimestampsPerFrame;
        D3D12_RANGE readRange{
            sizeof(uint64_t) * base,
            sizeof(uint64_t) * (base + kTimestampsPerFrame)};
        void* mapped = nullptr;
        if (SUCCEEDED(impl_->timestampReadback->Map(0, &readRange, &mapped)) && mapped) {
            const auto* stamps = reinterpret_cast<const uint64_t*>(mapped);
            const uint64_t t0 = stamps[base + 0];
            const uint64_t t1 = stamps[base + 1];
            const uint64_t t2 = stamps[base + 2];
            const uint64_t t3 = stamps[base + 3];
            const uint64_t t4 = stamps[base + 4];
            const uint64_t t5 = stamps[base + 5];
            const uint64_t t6 = stamps[base + 6];
            D3D12_RANGE emptyWrite{0, 0};
            impl_->timestampReadback->Unmap(0, &emptyWrite);

            const double invFreqMs = 1000.0 / static_cast<double>(impl_->gpuTimestampFreq);
            const uint8_t mask = impl_->frameRecordedMask[slot];

            GpuPassTimingsMs pt{};
            if (t4 >= t0) {
                pt.totalMs = static_cast<double>(t4 - t0) * invFreqMs;
            }
            if ((mask & (1u << 1)) != 0 && t1 >= t0) {
                pt.sceneMs = static_cast<double>(t1 - t0) * invFreqMs;
            }
            if ((mask & (1u << 5)) != 0 && (mask & (1u << 6)) != 0 && t6 >= t5) {
                pt.fogMs = static_cast<double>(t6 - t5) * invFreqMs;
            }
            if ((mask & (1u << 2)) != 0 && (mask & (1u << 1)) != 0 && t2 >= t1) {
                pt.bloomMs = static_cast<double>(t2 - t1) * invFreqMs;
            }
            if ((mask & (1u << 3)) != 0 && (mask & (1u << 2)) != 0 && t3 >= t2) {
                pt.compositeMs = static_cast<double>(t3 - t2) * invFreqMs;
            }
            if ((mask & (1u << 3)) != 0 && t4 >= t3) {
                pt.presentPassMs = static_cast<double>(t4 - t3) * invFreqMs;
            }
            impl_->lastPassTimings = pt;
        }
    }

    auto& alloc = impl_->commandAllocators[impl_->frameIndex];
    if (FAILED(alloc->Reset()) || FAILED(impl_->commandList->Reset(alloc.Get(), nullptr))) {
        impl_->synchronizationFailed = true;
        return false;
    }

    impl_->currentRecordedMask = 0;
    if (impl_->timestampHeap) {
        const UINT baseIdx = impl_->frameIndex * kTimestampsPerFrame;
        impl_->commandList->EndQuery(impl_->timestampHeap.Get(), D3D12_QUERY_TYPE_TIMESTAMP, baseIdx + 0);
    }

    D3D12_RESOURCE_BARRIER toRt{};
    toRt.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
    toRt.Transition.pResource   = impl_->renderTargets[impl_->frameIndex].Get();
    toRt.Transition.StateBefore = D3D12_RESOURCE_STATE_PRESENT;
    toRt.Transition.StateAfter  = D3D12_RESOURCE_STATE_RENDER_TARGET;
    toRt.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
    impl_->commandList->ResourceBarrier(1, &toRt);

    D3D12_CPU_DESCRIPTOR_HANDLE rtvHandle = impl_->rtvHeap->GetCPUDescriptorHandleForHeapStart();
    rtvHandle.ptr += static_cast<SIZE_T>(impl_->frameIndex) * impl_->rtvDescriptorSize;

    // Pure matte black clear for clean 16:9 letterbox/pillarbox bars
    const float clearColor[4] = {0.0f, 0.0f, 0.0f, 1.0f};
    impl_->commandList->OMSetRenderTargets(1, &rtvHandle, FALSE, nullptr);
    impl_->commandList->ClearRenderTargetView(rtvHandle, clearColor, 0, nullptr);

    D3D12_VIEWPORT vp{0.0f, 0.0f, static_cast<float>(width_), static_cast<float>(height_), 0.0f, 1.0f};
    D3D12_RECT scissor{0, 0, static_cast<LONG>(width_), static_cast<LONG>(height_)};
    impl_->commandList->RSSetViewports(1, &vp);
    impl_->commandList->RSSetScissorRects(1, &scissor);

    impl_->usingWarpCommandList = false;
    impl_->lateWarpSubmittedThisFrame = false;
    impl_->frameOpen = true;
    impl_->frameGeneration.beginRender();
    return true;
}

void D3D12Context::bindSwapchainRenderTarget() noexcept {
    if (!impl_ || !impl_->frameOpen || !impl_->rtvHeap) return;
    auto* cmd = impl_->activeCommandList();
    if (!cmd) return;
    D3D12_CPU_DESCRIPTOR_HANDLE rtvHandle = impl_->rtvHeap->GetCPUDescriptorHandleForHeapStart();
    rtvHandle.ptr += static_cast<SIZE_T>(impl_->frameIndex) * impl_->rtvDescriptorSize;
    cmd->OMSetRenderTargets(1, &rtvHandle, FALSE, nullptr);
}

void D3D12Context::beginSimulation(
    FrameGenerationMode mode, ReflexMode reflex,
    bool exploreActive, bool reflexAbActive, bool pausedAccumulating) {
    if (!impl_ || !impl_->swapChain) return;
    const uint32_t desiredLatency = (reflex == ReflexMode::Off) ? 2u : 1u;
    if ((impl_->swapChainFlags & DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT) != 0 &&
        impl_->currentSwapChainMaxLatency != desiredLatency) {
        if (SUCCEEDED(impl_->swapChain->SetMaximumFrameLatency(desiredLatency))) {
            impl_->currentSwapChainMaxLatency = desiredLatency;
        }
    }
    impl_->frameGeneration.beginSimulation(mode, reflex, exploreActive, reflexAbActive, pausedAccumulating);
}
void D3D12Context::recordInputSample() { if (impl_) impl_->frameGeneration.recordInputSample(); }
void D3D12Context::recordCameraConstructed(const M1CameraState& camera, uint32_t width, uint32_t height) {
    if (impl_) impl_->frameGeneration.recordCameraConstructed(camera, width, height);
}
void D3D12Context::endSimulation() {if(impl_) impl_->frameGeneration.endSimulation();}
bool D3D12Context::allowTearing() const noexcept { return impl_ && impl_->allowTearing; }
bool D3D12Context::lateWarpSubmittedThisFrame() const noexcept { return impl_ && impl_->lateWarpSubmittedThisFrame; }
double D3D12Context::lastWarpSubmitToPresentMs() const noexcept { return impl_ ? impl_->lastWarpSubmitToPresentMs : 0.0; }

bool D3D12Context::flushSceneAndWaitForLateWarp(const std::function<void()>& pollInputFn, double& outSceneWaitMs) {
    outSceneWaitMs = 0.0;
    if (!impl_ || !impl_->frameOpen || impl_->headless || impl_->usingWarpCommandList ||
        !impl_->warpCommandList || !impl_->sceneFence || !impl_->sceneFenceEvent) {
        return false;
    }
    auto& s = *impl_;
    if (FAILED(s.commandList->Close())) {
        s.synchronizationFailed = true;
        return false;
    }
    ID3D12CommandList* sceneLists[] = {s.commandList.Get()};
    s.commandQueue->ExecuteCommandLists(1, sceneLists);

    const uint64_t waitVal = ++s.nextSceneFenceValue;
    if (FAILED(s.commandQueue->Signal(s.sceneFence.Get(), waitVal))) {
        s.synchronizationFailed = true;
        return false;
    }

    LARGE_INTEGER qpf{}, t0{}, t1{};
    QueryPerformanceFrequency(&qpf);
    QueryPerformanceCounter(&t0);

    if (s.sceneFence->GetCompletedValue() < waitVal) {
        if (SUCCEEDED(s.sceneFence->SetEventOnCompletion(waitVal, s.sceneFenceEvent))) {
            const ULONGLONG deadline = GetTickCount64() + 250ULL;
            while (s.sceneFence->GetCompletedValue() < waitVal) {
                if (pollInputFn) pollInputFn();
                const DWORD res = WaitForSingleObject(s.sceneFenceEvent, 1);
                if (res == WAIT_OBJECT_0 || GetTickCount64() >= deadline) break;
            }
        }
    }
    if (pollInputFn) pollInputFn();

    QueryPerformanceCounter(&t1);
    outSceneWaitMs = (qpf.QuadPart > 0)
        ? (static_cast<double>(t1.QuadPart - t0.QuadPart) * 1000.0 / static_cast<double>(qpf.QuadPart))
        : 0.0;

    auto& warpAlloc = s.warpCommandAllocators[s.frameIndex];
    if (FAILED(warpAlloc->Reset()) || FAILED(s.warpCommandList->Reset(warpAlloc.Get(), nullptr))) {
        s.synchronizationFailed = true;
        return false;
    }
    s.usingWarpCommandList = true;
    s.lateWarpSubmittedThisFrame = true;
    s.frameGeneration.beginLateWarpRender();

    D3D12_CPU_DESCRIPTOR_HANDLE rtvHandle = s.rtvHeap->GetCPUDescriptorHandleForHeapStart();
    rtvHandle.ptr += static_cast<SIZE_T>(s.frameIndex) * s.rtvDescriptorSize;
    s.warpCommandList->OMSetRenderTargets(1, &rtvHandle, FALSE, nullptr);
    D3D12_VIEWPORT vp{0.0f, 0.0f, static_cast<float>(width_), static_cast<float>(height_), 0.0f, 1.0f};
    D3D12_RECT scissor{0, 0, static_cast<LONG>(width_), static_cast<LONG>(height_)};
    s.warpCommandList->RSSetViewports(1, &vp);
    s.warpCommandList->RSSetScissorRects(1, &scissor);
    return true;
}
FrameGenerationStats D3D12Context::frameGenerationStats() const noexcept {return impl_ ? impl_->frameGeneration.stats() : FrameGenerationStats{};}
bool D3D12Context::frameGenerationInputsNeeded() const noexcept {return impl_ && impl_->frameOpen && impl_->swapChain && impl_->frameGeneration.needsInputs();}
void D3D12Context::setFrameGenerationScene(const M1CameraState& camera,void* depth,void* motion,uint32_t w,uint32_t h,const float* jitter,bool reset) {
    if (!frameGenerationInputsNeeded() || !depth || !motion) return;
    auto& s = *impl_;
    auto* source = static_cast<ID3D12Resource*>(depth);
    auto& copy = s.fgDepthCopies[s.frameIndex];
    const auto sourceDesc = source->GetDesc();
    if (!copy || copy->GetDesc().Width != sourceDesc.Width || copy->GetDesc().Height != sourceDesc.Height ||
        copy->GetDesc().Format != sourceDesc.Format) {
        copy.Reset();
        auto desc = sourceDesc;
        desc.Flags = D3D12_RESOURCE_FLAG_NONE;
        D3D12_HEAP_PROPERTIES heap{}; heap.Type = D3D12_HEAP_TYPE_DEFAULT;
        if (FAILED(s.device->CreateCommittedResource(&heap, D3D12_HEAP_FLAG_NONE, &desc,
                D3D12_RESOURCE_STATE_COPY_DEST, nullptr, IID_PPV_ARGS(&copy)))) return;
    } else {
        D3D12_RESOURCE_BARRIER toCopy{};
        toCopy.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
        toCopy.Transition.pResource = copy.Get();
        toCopy.Transition.StateBefore = D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE;
        toCopy.Transition.StateAfter = D3D12_RESOURCE_STATE_COPY_DEST;
        toCopy.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
        s.commandList->ResourceBarrier(1, &toCopy);
    }
    D3D12_RESOURCE_BARRIER barriers[2]{};
    barriers[0].Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
    barriers[0].Transition.pResource = source;
    barriers[0].Transition.StateBefore = D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE;
    barriers[0].Transition.StateAfter = D3D12_RESOURCE_STATE_COPY_SOURCE;
    barriers[0].Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
    s.commandList->ResourceBarrier(1, barriers);
    s.commandList->CopyResource(copy.Get(), source);
    std::swap(barriers[0].Transition.StateBefore, barriers[0].Transition.StateAfter);
    barriers[1] = barriers[0];
    barriers[1].Transition.pResource = copy.Get();
    barriers[1].Transition.StateBefore = D3D12_RESOURCE_STATE_COPY_DEST;
    barriers[1].Transition.StateAfter = D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE;
    s.commandList->ResourceBarrier(2, barriers);
    s.frameGeneration.scene(camera,copy.Get(),static_cast<ID3D12Resource*>(motion),w,h,jitter,reset);
}
bool D3D12Context::bindFrameGenerationTargets() {
    if(!frameGenerationInputsNeeded() || !impl_->frameGeneration.hasScene()) return false;
    auto& s=*impl_;
    if(!s.fgHudless || !s.fgUiAlpha) {
        D3D12_DESCRIPTOR_HEAP_DESC hd{};hd.NumDescriptors=2;hd.Type=D3D12_DESCRIPTOR_HEAP_TYPE_RTV;
        if(!s.fgRtv && FAILED(s.device->CreateDescriptorHeap(&hd,IID_PPV_ARGS(&s.fgRtv)))) return false;
        D3D12_HEAP_PROPERTIES heap{};heap.Type=D3D12_HEAP_TYPE_DEFAULT;heap.CreationNodeMask=heap.VisibleNodeMask=1;
        auto tex=s.renderTargets[s.frameIndex]->GetDesc();tex.Flags=D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET;
        ComPtr<ID3D12Resource> hudless,alpha;
        if(FAILED(s.device->CreateCommittedResource(&heap,D3D12_HEAP_FLAG_NONE,&tex,D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE,nullptr,IID_PPV_ARGS(&hudless)))) return false;
        tex.Format=DXGI_FORMAT_R8_UNORM;
        if(FAILED(s.device->CreateCommittedResource(&heap,D3D12_HEAP_FLAG_NONE,&tex,D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE,nullptr,IID_PPV_ARGS(&alpha)))) return false;
        auto rtv=s.fgRtv->GetCPUDescriptorHandleForHeapStart();s.device->CreateRenderTargetView(hudless.Get(),nullptr,rtv);
        rtv.ptr+=s.rtvDescriptorSize;s.device->CreateRenderTargetView(alpha.Get(),nullptr,rtv);
        s.fgHudless=std::move(hudless);s.fgUiAlpha=std::move(alpha);
    }
    std::array<D3D12_RESOURCE_BARRIER,2> barriers{};
    for(size_t i=0;i<2;++i) {
        barriers[i].Type=D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
        barriers[i].Transition={i ? s.fgUiAlpha.Get() : s.fgHudless.Get(),D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES,D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE,D3D12_RESOURCE_STATE_RENDER_TARGET};
    }
    auto* cmd = s.activeCommandList();
    cmd->ResourceBarrier(2,barriers.data());
    std::array<D3D12_CPU_DESCRIPTOR_HANDLE,3> handles{};handles[0]=s.rtvHeap->GetCPUDescriptorHandleForHeapStart();
    handles[0].ptr+=SIZE_T(s.frameIndex)*s.rtvDescriptorSize;handles[1]=s.fgRtv->GetCPUDescriptorHandleForHeapStart();handles[2]=handles[1];handles[2].ptr+=s.rtvDescriptorSize;
    cmd->OMSetRenderTargets(3,handles.data(),FALSE,nullptr);s.fgTargetsBound=true;return true;
}
void D3D12Context::finishFrameGenerationInputs() {
    if(!impl_ || !impl_->fgTargetsBound) return;
    auto& s=*impl_;s.fgTargetsBound=false;
    std::array<D3D12_RESOURCE_BARRIER,2> barriers{};
    for(size_t i=0;i<2;++i) {
        barriers[i].Type=D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
        barriers[i].Transition={i ? s.fgUiAlpha.Get() : s.fgHudless.Get(),D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES,D3D12_RESOURCE_STATE_RENDER_TARGET,D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE};
    }
    auto* cmd = s.activeCommandList();
    cmd->ResourceBarrier(2,barriers.data());
    s.frameGeneration.tag(cmd,s.fgHudless.Get(),s.fgUiAlpha.Get());
}

void D3D12Context::writePassTimestamp(uint32_t passSlot) noexcept {
    if (!impl_ || !impl_->frameOpen || !impl_->timestampHeap) return;
    if (!((passSlot >= 1 && passSlot <= 3) || (passSlot >= 5 && passSlot <= 6))) return;
    auto* cmd = impl_->activeCommandList();
    if (!cmd) return;
    const UINT idx = impl_->frameIndex * kTimestampsPerFrame + passSlot;
    cmd->EndQuery(impl_->timestampHeap.Get(), D3D12_QUERY_TYPE_TIMESTAMP, idx);
    impl_->currentRecordedMask = static_cast<uint8_t>(impl_->currentRecordedMask | (1u << passSlot));
}

bool D3D12Context::endFrameAndPresent(bool vsync, double& outLastCompletedGpuMs) {
    outLastCompletedGpuMs = 0.0;
    if (!impl_ || !impl_->frameOpen) return false;
    impl_->frameOpen = false;
    const bool lateWarpFrame = impl_->usingWarpCommandList;
    auto* cmd = impl_->activeCommandList();
    impl_->usingWarpCommandList = false;

    D3D12_RESOURCE_BARRIER toPresent{};
    toPresent.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
    toPresent.Transition.pResource   = impl_->renderTargets[impl_->frameIndex].Get();
    toPresent.Transition.StateBefore = D3D12_RESOURCE_STATE_RENDER_TARGET;
    toPresent.Transition.StateAfter  = D3D12_RESOURCE_STATE_PRESENT;
    toPresent.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
    cmd->ResourceBarrier(1, &toPresent);

    impl_->frameRecordedMask[impl_->frameIndex] = impl_->currentRecordedMask;
    if (impl_->timestampHeap && impl_->timestampReadback) {
        const UINT baseIdx = impl_->frameIndex * kTimestampsPerFrame;
        // Record EndQuery for any unrecorded intermediate pass slots so ResolveQueryData(base, 7)
        // never triggers RESOLVE_QUERY_INVALID_QUERY_STATE under D3D12 debug validation.
        for (const UINT s : {1u, 2u, 3u, 5u, 6u}) {
            if ((impl_->currentRecordedMask & (1u << s)) == 0) {
                cmd->EndQuery(impl_->timestampHeap.Get(), D3D12_QUERY_TYPE_TIMESTAMP, baseIdx + s);
            }
        }
        cmd->EndQuery(impl_->timestampHeap.Get(), D3D12_QUERY_TYPE_TIMESTAMP, baseIdx + 4);
        cmd->ResolveQueryData(
            impl_->timestampHeap.Get(),
            D3D12_QUERY_TYPE_TIMESTAMP,
            baseIdx,
            kTimestampsPerFrame,
            impl_->timestampReadback.Get(),
            sizeof(uint64_t) * baseIdx);
    }

    if (FAILED(cmd->Close())) {
        impl_->synchronizationFailed = true;
        return false;
    }

    LARGE_INTEGER tSubmit0{}, t0{}, t1{}, qpf{};
    QueryPerformanceFrequency(&qpf);
    QueryPerformanceCounter(&tSubmit0);

    ID3D12CommandList* lists[] = {cmd};
    impl_->commandQueue->ExecuteCommandLists(1, lists);
    if (lateWarpFrame) impl_->frameGeneration.endLateWarpRender();

    QueryPerformanceCounter(&t0);

    const UINT syncInterval = vsync ? 1u : 0u;
    const UINT presentFlags = (!vsync && impl_->allowTearing) ? DXGI_PRESENT_ALLOW_TEARING : 0u;
    impl_->frameGeneration.beforePresent(lateWarpFrame);
    HRESULT hr = S_OK;
    {
        ActivityTagScope activity(impl_->activityTag, "Present");
        hr = impl_->swapChain->Present(syncInterval, presentFlags);
    }
    impl_->frameGeneration.afterPresent(hr==S_OK, lateWarpFrame);

    QueryPerformanceCounter(&t1);
    const double presentWallMs =
        (qpf.QuadPart > 0) ? (static_cast<double>(t1.QuadPart - t0.QuadPart) * 1000.0 / static_cast<double>(qpf.QuadPart)) : 0.0;
    impl_->lastWarpSubmitToPresentMs = lateWarpFrame && qpf.QuadPart > 0
        ? (static_cast<double>(t1.QuadPart - tSubmit0.QuadPart) * 1000.0 / static_cast<double>(qpf.QuadPart))
        : 0.0;
    if (presentWallMs > 34.0) {
        ++presentStallCount_;
    }

    if (hr == DXGI_ERROR_DEVICE_REMOVED || hr == DXGI_ERROR_DEVICE_RESET) {
        const HRESULT reason = impl_->device->GetDeviceRemovedReason();
        BOO_LOG_ERROR("D3D12", "DXGI Present reported device lost! GetDeviceRemovedReason=" + hrHex(reason));
        ComPtr<ID3D12DeviceRemovedExtendedData1> dred;
        if (SUCCEEDED(impl_->device.As(&dred))) {
            D3D12_DRED_AUTO_BREADCRUMBS_OUTPUT1 crumbs{};
            D3D12_DRED_PAGE_FAULT_OUTPUT1 fault{};
            if (SUCCEEDED(dred->GetAutoBreadcrumbsOutput1(&crumbs))) {
                uint32_t count = 0;
                for (auto* node = crumbs.pHeadAutoBreadcrumbNode; node && count < 64; node = node->pNext, ++count)
                    BOO_LOG_ERROR("DRED", "Command list progress " + std::to_string(node->pLastBreadcrumbValue ? *node->pLastBreadcrumbValue : 0) + "/" + std::to_string(node->BreadcrumbCount));
            }
            if (SUCCEEDED(dred->GetPageFaultAllocationOutput1(&fault)))
                BOO_LOG_ERROR("DRED", "Page-fault GPU VA: " + std::to_string(fault.PageFaultVA));
        }
        return false;
    }
    if (FAILED(hr)) {
        BOO_LOG_ERROR("D3D12", "SwapChain::Present failed (" + hrHex(hr) + ")");
        return false;
    }

    const uint64_t fenceVal = impl_->nextFenceValue++;
    if (FAILED(impl_->commandQueue->Signal(impl_->fence.Get(), fenceVal))) {
        impl_->synchronizationFailed = true;
        return false;
    }
    impl_->frameFenceValues[impl_->frameIndex] = fenceVal;
    impl_->occluded = (hr == DXGI_STATUS_OCCLUDED);
    ++presentCount_;

    outLastCompletedGpuMs = impl_->lastPassTimings.totalMs;
    return true;
}

bool D3D12Context::lastPresentationVisible() const noexcept {
    return impl_ && impl_->swapChain && presentCount_ > 0 && !impl_->occluded;
}

void D3D12Context::setActivityTag(std::atomic<const char*>* tag) noexcept {
    activityTag_ = tag;
    if (impl_) impl_->activityTag = tag;
}

bool D3D12Context::checkDeviceHealthy(std::string* outReason) const {
    if (!impl_ || !impl_->device) {
        if (outReason) *outReason = "D3D12 device not initialized";
        return false;
    }
    if (impl_->synchronizationFailed) {
        if (outReason) *outReason = "GPU synchronization failed";
        return false;
    }
    if (impl_->injectedDeviceLost) {
        if (outReason) *outReason = "Injected DXGI_ERROR_DEVICE_REMOVED lifecycle fault";
        return false;
    }
    const HRESULT reason = impl_->device->GetDeviceRemovedReason();
    if (FAILED(reason)) {
        if (outReason) *outReason = "Device removed (" + hrHex(reason) + ")";
        return false;
    }
    return true;
}

bool D3D12Context::integratedAdapter() const noexcept {
    if (!impl_ || !impl_->device || isWarp_) return false;
    D3D12_FEATURE_DATA_ARCHITECTURE architecture{};
    return SUCCEEDED(impl_->device->CheckFeatureSupport(D3D12_FEATURE_ARCHITECTURE, &architecture, sizeof(architecture))) &&
           architecture.UMA != FALSE;
}

D3D12Context::VideoMemoryInfo D3D12Context::queryLocalVideoMemory() const noexcept {
    if (!impl_ || !impl_->adapter3) return {};
    DXGI_QUERY_VIDEO_MEMORY_INFO memInfo{};
    if (SUCCEEDED(impl_->adapter3->QueryVideoMemoryInfo(0, DXGI_MEMORY_SEGMENT_GROUP_LOCAL, &memInfo))) {
        return {memInfo.CurrentUsage, memInfo.Budget};
    }
    return {};
}

void* D3D12Context::deviceRaw() const noexcept {
    return impl_ ? impl_->device.Get() : nullptr;
}
bool D3D12Context::ensureNgxRuntime(const std::filesystem::path& folder) {
    if (!impl_ || !impl_->device || isWarp_) return false;
    if (!impl_->directNgxInitialized) impl_->directNgxInitialized = initializeNgxDevice(impl_->device.Get(),folder);
    return impl_->directNgxInitialized;
}

void* D3D12Context::commandQueueRaw() const noexcept {
    return impl_ ? impl_->commandQueue.Get() : nullptr;
}

void* D3D12Context::commandListRaw() const noexcept {
    return impl_ ? impl_->activeCommandList() : nullptr;
}

uint32_t D3D12Context::backBufferDxgiFormat() const noexcept {
    return impl_ ? static_cast<uint32_t>(impl_->backBufferFormat) : static_cast<uint32_t>(DXGI_FORMAT_R8G8B8A8_UNORM);
}

uint32_t D3D12Context::swapchainChannelBits() const noexcept {
    if (impl_ && impl_->backBufferFormat == DXGI_FORMAT_R10G10B10A2_UNORM) {
        return 10u;
    }
    return 8u;
}

uint32_t D3D12Context::currentBackBufferIndex() const noexcept {
    return impl_ ? impl_->frameIndex : 0u;
}

uint32_t D3D12Context::debugErrorCount() const {
    if (!impl_ || !impl_->device) return 0;
    ComPtr<ID3D12InfoQueue> queue;
    if (FAILED(impl_->device.As(&queue))) return 0;
    uint32_t count = 0;
    for (UINT64 i = 0; i < queue->GetNumStoredMessagesAllowedByRetrievalFilter(); ++i) {
        SIZE_T size = 0;
        queue->GetMessage(i, nullptr, &size);
        std::vector<uint8_t> bytes(size);
        auto* msg = reinterpret_cast<D3D12_MESSAGE*>(bytes.data());
        if (SUCCEEDED(queue->GetMessage(i, msg, &size)) && msg->Severity <= D3D12_MESSAGE_SEVERITY_ERROR) {
            ++count;
            BOO_LOG_ERROR("D3D12Validation", msg->pDescription);
        }
    }
    return count;
}

uint32_t D3D12Context::debugWarningCount() const {
    if (!impl_ || !impl_->device) return 0;
    ComPtr<ID3D12InfoQueue> queue;
    if (FAILED(impl_->device.As(&queue))) return 0;
    uint32_t count = 0;
    for (UINT64 i = 0; i < queue->GetNumStoredMessagesAllowedByRetrievalFilter(); ++i) {
        SIZE_T size = 0;
        if (FAILED(queue->GetMessage(i, nullptr, &size)) || size < sizeof(D3D12_MESSAGE)) continue;
        std::vector<uint8_t> bytes(size);
        auto* msg = reinterpret_cast<D3D12_MESSAGE*>(bytes.data());
        if (SUCCEEDED(queue->GetMessage(i, msg, &size)) && msg->Severity == D3D12_MESSAGE_SEVERITY_WARNING) {
            ++count;
            BOO_LOG_WARN("D3D12Validation", msg->pDescription);
        }
    }
    return count;
}

bool D3D12Context::debugLayerActive() const noexcept {
    return impl_ && impl_->debugLayerEnabled;
}

GpuPassTimingsMs D3D12Context::lastPassTimings() const noexcept {
    return impl_ ? impl_->lastPassTimings : GpuPassTimingsMs{};
}

bool hasActiveExplicitPsdb(ID3D12Device* device) noexcept {
    return isExplicitPsdbDeviceActive(device);
}

HRESULT createRootSignatureForPsdb(
    ID3D12Device* device,
    UINT nodeMask,
    const void* blobWithRootSignature,
    SIZE_T blobLengthInBytes,
    REFIID riid,
    void** ppvRootSignature) noexcept {
    if (!device) return E_INVALIDARG;
    const HRESULT hr = device->CreateRootSignature(
        nodeMask, blobWithRootSignature, blobLengthInBytes, riid, ppvRootSignature);
    if (SUCCEEDED(hr) && ppvRootSignature && *ppvRootSignature &&
        blobWithRootSignature && blobLengthInBytes > 0 &&
        blobLengthInBytes <= static_cast<SIZE_T>(std::numeric_limits<UINT>::max())) {
        ComPtr<ID3D12RootSignature> rs;
        if (SUCCEEDED(static_cast<IUnknown*>(*ppvRootSignature)->QueryInterface(IID_PPV_ARGS(&rs))) && rs) {
            (void)rs->SetPrivateData(
                kPrivateGuidSerializedRootSig,
                static_cast<UINT>(blobLengthInBytes),
                blobWithRootSignature);
        }
    }
    return hr;
}

HRESULT createGraphicsPipelineStateWithSerializedRootSig(
    ID3D12Device* device,
    const D3D12_GRAPHICS_PIPELINE_STATE_DESC* desc,
    const void* serializedRootSig,
    SIZE_T serializedRootSigBytes,
    REFIID riid,
    void** ppvPipelineState) noexcept {
    if (!device || !desc) return E_INVALIDARG;
    const bool explicitPsdbActive = isExplicitPsdbDeviceActive(device);
#if defined(__ID3D12Device16_INTERFACE_DEFINED__) && defined(__ID3D12Device17_INTERFACE_DEFINED__)
    if (serializedRootSig && serializedRootSigBytes > 0 &&
        desc->DS.BytecodeLength == 0 &&
        desc->HS.BytecodeLength == 0 &&
        desc->GS.BytecodeLength == 0 &&
        desc->StreamOutput.NumEntries == 0 &&
        desc->CachedPSO.CachedBlobSizeInBytes == 0 &&
        explicitPsdbActive) {
        ComPtr<ID3D12Device2> dev2;
        if (SUCCEEDED(device->QueryInterface(IID_PPV_ARGS(&dev2))) && dev2) {
            struct GraphicsPsdbStream {
                PsdbStreamSubobject<D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_SERIALIZED_ROOT_SIGNATURE,
                                    D3D12_SERIALIZED_ROOT_SIGNATURE_DESC> rs;
                PsdbStreamSubobject<D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_FLAGS, D3D12_PIPELINE_STATE_FLAGS> flags;
                PsdbStreamSubobject<D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_NODE_MASK, UINT> nodeMask;
                PsdbStreamSubobject<D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_INPUT_LAYOUT, D3D12_INPUT_LAYOUT_DESC> inputLayout;
                PsdbStreamSubobject<D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_IB_STRIP_CUT_VALUE,
                                    D3D12_INDEX_BUFFER_STRIP_CUT_VALUE> ibStripCut;
                PsdbStreamSubobject<D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_PRIMITIVE_TOPOLOGY,
                                    D3D12_PRIMITIVE_TOPOLOGY_TYPE> topology;
                PsdbStreamSubobject<D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_VS, D3D12_SHADER_BYTECODE> vs;
                PsdbStreamSubobject<D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_PS, D3D12_SHADER_BYTECODE> ps;
                PsdbStreamSubobject<D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_BLEND, D3D12_BLEND_DESC> blend;
                PsdbStreamSubobject<D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_DEPTH_STENCIL, D3D12_DEPTH_STENCIL_DESC> depthStencil;
                PsdbStreamSubobject<D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_DEPTH_STENCIL_FORMAT, DXGI_FORMAT> dsvFormat;
                PsdbStreamSubobject<D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_RASTERIZER, D3D12_RASTERIZER_DESC> rasterizer;
                PsdbStreamSubobject<D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_RENDER_TARGET_FORMATS, D3D12_RT_FORMAT_ARRAY> rtvFormats;
                PsdbStreamSubobject<D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_SAMPLE_DESC, DXGI_SAMPLE_DESC> sampleDesc;
                PsdbStreamSubobject<D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_SAMPLE_MASK, UINT> sampleMask;
            } stream{};
            stream.rs.value = {serializedRootSig, serializedRootSigBytes};
            stream.flags.value = desc->Flags;
            stream.nodeMask.value = desc->NodeMask;
            stream.inputLayout.value = desc->InputLayout;
            stream.ibStripCut.value = desc->IBStripCutValue;
            stream.topology.value = desc->PrimitiveTopologyType;
            stream.vs.value = desc->VS;
            stream.ps.value = desc->PS;
            stream.blend.value = desc->BlendState;
            stream.depthStencil.value = desc->DepthStencilState;
            stream.dsvFormat.value = desc->DSVFormat;
            stream.rasterizer.value = desc->RasterizerState;
            stream.rtvFormats.value.NumRenderTargets = desc->NumRenderTargets;
            for (UINT i = 0; i < 8; ++i) {
                stream.rtvFormats.value.RTFormats[i] = desc->RTVFormats[i];
            }
            stream.sampleDesc.value = desc->SampleDesc;
            stream.sampleMask.value = desc->SampleMask;

            D3D12_PIPELINE_STATE_STREAM_DESC streamDesc{sizeof(stream), &stream};
            const HRESULT hr = gForcePsdbStreamRejectForTest.load(std::memory_order_relaxed)
                ? E_INVALIDARG
                : dev2->CreatePipelineState(&streamDesc, riid, ppvPipelineState);
            if (SUCCEEDED(hr) || !desc->pRootSignature) return hr;
        }
    }
#endif
    if (!desc->pRootSignature && explicitPsdbActive) {
        return E_INVALIDARG;
    }
    if (!desc->pRootSignature && serializedRootSig && serializedRootSigBytes > 0) {
        ComPtr<ID3D12RootSignature> tmpRs;
        const HRESULT rsHr = device->CreateRootSignature(
            desc->NodeMask, serializedRootSig, serializedRootSigBytes, IID_PPV_ARGS(&tmpRs));
        if (FAILED(rsHr)) return rsHr;
        D3D12_GRAPHICS_PIPELINE_STATE_DESC copy = *desc;
        copy.pRootSignature = tmpRs.Get();
        return device->CreateGraphicsPipelineState(&copy, riid, ppvPipelineState);
    }
    return device->CreateGraphicsPipelineState(desc, riid, ppvPipelineState);
}

HRESULT createComputePipelineStateWithSerializedRootSig(
    ID3D12Device* device,
    const D3D12_COMPUTE_PIPELINE_STATE_DESC* desc,
    const void* serializedRootSig,
    SIZE_T serializedRootSigBytes,
    REFIID riid,
    void** ppvPipelineState) noexcept {
    if (!device || !desc) return E_INVALIDARG;
    const bool explicitPsdbActive = isExplicitPsdbDeviceActive(device);
#if defined(__ID3D12Device16_INTERFACE_DEFINED__) && defined(__ID3D12Device17_INTERFACE_DEFINED__)
    if (serializedRootSig && serializedRootSigBytes > 0 &&
        desc->CachedPSO.CachedBlobSizeInBytes == 0 &&
        explicitPsdbActive) {
        ComPtr<ID3D12Device2> dev2;
        if (SUCCEEDED(device->QueryInterface(IID_PPV_ARGS(&dev2))) && dev2) {
            struct ComputePsdbStream {
                PsdbStreamSubobject<D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_SERIALIZED_ROOT_SIGNATURE,
                                    D3D12_SERIALIZED_ROOT_SIGNATURE_DESC> rs;
                PsdbStreamSubobject<D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_CS, D3D12_SHADER_BYTECODE> cs;
                PsdbStreamSubobject<D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_NODE_MASK, UINT> nodeMask;
                PsdbStreamSubobject<D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_FLAGS, D3D12_PIPELINE_STATE_FLAGS> flags;
            } stream{};
            stream.rs.value = {serializedRootSig, serializedRootSigBytes};
            stream.cs.value = desc->CS;
            stream.nodeMask.value = desc->NodeMask;
            stream.flags.value = desc->Flags;

            D3D12_PIPELINE_STATE_STREAM_DESC streamDesc{sizeof(stream), &stream};
            const HRESULT hr = gForcePsdbStreamRejectForTest.load(std::memory_order_relaxed)
                ? E_INVALIDARG
                : dev2->CreatePipelineState(&streamDesc, riid, ppvPipelineState);
            if (SUCCEEDED(hr) || !desc->pRootSignature) return hr;
        }
    }
#endif
    if (!desc->pRootSignature && explicitPsdbActive) {
        return E_INVALIDARG;
    }
    if (!desc->pRootSignature && serializedRootSig && serializedRootSigBytes > 0) {
        ComPtr<ID3D12RootSignature> tmpRs;
        const HRESULT rsHr = device->CreateRootSignature(
            desc->NodeMask, serializedRootSig, serializedRootSigBytes, IID_PPV_ARGS(&tmpRs));
        if (FAILED(rsHr)) return rsHr;
        D3D12_COMPUTE_PIPELINE_STATE_DESC copy = *desc;
        copy.pRootSignature = tmpRs.Get();
        return device->CreateComputePipelineState(&copy, riid, ppvPipelineState);
    }
    return device->CreateComputePipelineState(desc, riid, ppvPipelineState);
}

HRESULT createGraphicsPipelineStateForPsdb(
    ID3D12Device* device,
    const D3D12_GRAPHICS_PIPELINE_STATE_DESC* desc,
    REFIID riid,
    void** ppvPipelineState) noexcept {
    if (!device || !desc) return E_INVALIDARG;
#if defined(__ID3D12Device16_INTERFACE_DEFINED__) && defined(__ID3D12Device17_INTERFACE_DEFINED__)
    if (desc->pRootSignature && isExplicitPsdbDeviceActive(device)) {
        std::vector<uint8_t> rsBlob;
        if (readSerializedRootSigBlob(desc->pRootSignature, rsBlob)) {
            return createGraphicsPipelineStateWithSerializedRootSig(
                device, desc, rsBlob.data(), rsBlob.size(), riid, ppvPipelineState);
        }
    }
#endif
    return device->CreateGraphicsPipelineState(desc, riid, ppvPipelineState);
}

HRESULT createComputePipelineStateForPsdb(
    ID3D12Device* device,
    const D3D12_COMPUTE_PIPELINE_STATE_DESC* desc,
    REFIID riid,
    void** ppvPipelineState) noexcept {
    if (!device || !desc) return E_INVALIDARG;
#if defined(__ID3D12Device16_INTERFACE_DEFINED__) && defined(__ID3D12Device17_INTERFACE_DEFINED__)
    if (desc->pRootSignature && isExplicitPsdbDeviceActive(device)) {
        std::vector<uint8_t> rsBlob;
        if (readSerializedRootSigBlob(desc->pRootSignature, rsBlob)) {
            return createComputePipelineStateWithSerializedRootSig(
                device, desc, rsBlob.data(), rsBlob.size(), riid, ppvPipelineState);
        }
    }
#endif
    return device->CreateComputePipelineState(desc, riid, ppvPipelineState);
}

void setExplicitPsdbTestOverride(ID3D12Device* device, bool active, bool forceStreamReject) noexcept {
    gForcePsdbStreamRejectForTest.store(forceStreamReject, std::memory_order_relaxed);
    if (!device) return;
    if (active) {
        const uint8_t flag = 1;
        (void)device->SetPrivateData(kPrivateGuidExplicitPsdbActive, sizeof(flag), &flag);
    } else {
        (void)device->SetPrivateData(kPrivateGuidExplicitPsdbActive, 0, nullptr);
    }
}

} // namespace boo
