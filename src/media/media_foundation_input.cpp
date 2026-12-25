#include "boo/media_input.hpp"
#include "boo/logging.hpp"

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <mferror.h>
#include <propvarutil.h>
#include <wrl/client.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstring>
#include <deque>
#include <mutex>
#include <thread>
#include <vector>

namespace boo {

namespace {

using Microsoft::WRL::ComPtr;

using PFN_MFCreateSourceReaderFromURL = HRESULT(STDAPICALLTYPE*)(
    LPCWSTR pwszURL,
    IMFAttributes* pAttributes,
    IMFSourceReader** ppSourceReader);

using PFN_MFCreateSourceReaderFromMediaSource = HRESULT(STDAPICALLTYPE*)(
    IMFMediaSource* pMediaSource,
    IMFAttributes* pAttributes,
    IMFSourceReader** ppSourceReader);

constexpr uint64_t kMaxLocalFileBytes = 4ULL * 1024ULL * 1024ULL * 1024ULL; // 4 GB safety cap
constexpr uint32_t kMinDimension = 16u;
constexpr uint32_t kMaxDimension = 4096u;

std::wstring pathToWide(const std::filesystem::path& p) {
    return p.wstring();
}

struct CropMap16x9 {
    uint32_t cropX = 0;
    uint32_t cropY = 0;
    uint32_t cropW = 1;
    uint32_t cropH = 1;
};

CropMap16x9 computeAspectCoverCrop(uint32_t srcW, uint32_t srcH, uint32_t dstW, uint32_t dstH) noexcept {
    CropMap16x9 c{};
    c.cropW = std::max(1u, srcW);
    c.cropH = std::max(1u, srcH);
    const uint64_t lhs = static_cast<uint64_t>(srcW) * dstH;
    const uint64_t rhs = static_cast<uint64_t>(dstW) * srcH;
    if (lhs > rhs) {
        // Source is wider than 16:9 -> center-crop horizontally
        c.cropW = std::clamp<uint32_t>(static_cast<uint32_t>((static_cast<uint64_t>(srcH) * dstW) / dstH), 1u, srcW);
        c.cropX = (srcW - c.cropW) / 2u;
    } else if (lhs < rhs) {
        // Source is taller than 16:9 -> center-crop vertically
        c.cropH = std::clamp<uint32_t>(static_cast<uint32_t>((static_cast<uint64_t>(srcW) * dstH) / dstW), 1u, srcH);
        c.cropY = (srcH - c.cropH) / 2u;
    }
    return c;
}

// Safely resamples top-down or bottom-up BGRA8/BGRX8 (MFVideoFormat_RGB32) into bounded 1280x720 BT.709 limited-range NV12.
void resampleRgb32ToNv12(
    const uint8_t* row0Ptr,
    ptrdiff_t rowPitchBytes,
    uint32_t srcW,
    uint32_t srcH,
    uint8_t* dstNv12) noexcept {
    constexpr uint32_t dstW = MediaIngestSource::kTargetWidth;
    constexpr uint32_t dstH = MediaIngestSource::kTargetHeight;
    const CropMap16x9 crop = computeAspectCoverCrop(srcW, srcH, dstW, dstH);

    uint8_t* yPlane  = dstNv12;
    uint8_t* uvPlane = dstNv12 + static_cast<size_t>(dstW) * dstH;

    // Precompute source X indices
    uint32_t xMap[dstW];
    for (uint32_t dx = 0; dx < dstW; ++dx) {
        const uint32_t sx = crop.cropX + static_cast<uint32_t>((static_cast<uint64_t>(dx) * crop.cropW) / dstW);
        xMap[dx] = std::min(sx, srcW - 1u);
    }

    for (uint32_t dy = 0; dy < dstH; dy += 2u) {
        const uint32_t sy0 = std::min(crop.cropY + static_cast<uint32_t>((static_cast<uint64_t>(dy) * crop.cropH) / dstH), srcH - 1u);
        const uint32_t sy1 = std::min(crop.cropY + static_cast<uint32_t>((static_cast<uint64_t>(dy + 1u) * crop.cropH) / dstH), srcH - 1u);

        const uint8_t* srcRow0 = row0Ptr + static_cast<ptrdiff_t>(sy0) * rowPitchBytes;
        const uint8_t* srcRow1 = row0Ptr + static_cast<ptrdiff_t>(sy1) * rowPitchBytes;
        uint8_t* dstY0 = yPlane + static_cast<size_t>(dy) * dstW;
        uint8_t* dstY1 = yPlane + static_cast<size_t>(dy + 1u) * dstW;
        uint8_t* dstUv = uvPlane + static_cast<size_t>(dy / 2u) * dstW;

        for (uint32_t dx = 0; dx < dstW; dx += 2u) {
            const uint32_t sx0 = xMap[dx] * 4u;
            const uint32_t sx1 = xMap[dx + 1u] * 4u;

            const int b00 = srcRow0[sx0 + 0u], g00 = srcRow0[sx0 + 1u], r00 = srcRow0[sx0 + 2u];
            const int b01 = srcRow0[sx1 + 0u], g01 = srcRow0[sx1 + 1u], r01 = srcRow0[sx1 + 2u];
            const int b10 = srcRow1[sx0 + 0u], g10 = srcRow1[sx0 + 1u], r10 = srcRow1[sx0 + 2u];
            const int b11 = srcRow1[sx1 + 0u], g11 = srcRow1[sx1 + 1u], r11 = srcRow1[sx1 + 2u];

            // BT.709 studio-swing Y in [16..235], UV in [16..240]
            dstY0[dx + 0u] = static_cast<uint8_t>(std::clamp(((47 * r00 + 157 * g00 + 16 * b00 + 128) >> 8) + 16, 16, 235));
            dstY0[dx + 1u] = static_cast<uint8_t>(std::clamp(((47 * r01 + 157 * g01 + 16 * b01 + 128) >> 8) + 16, 16, 235));
            dstY1[dx + 0u] = static_cast<uint8_t>(std::clamp(((47 * r10 + 157 * g10 + 16 * b10 + 128) >> 8) + 16, 16, 235));
            dstY1[dx + 1u] = static_cast<uint8_t>(std::clamp(((47 * r11 + 157 * g11 + 16 * b11 + 128) >> 8) + 16, 16, 235));

            const int rAvg = (r00 + r01 + r10 + r11 + 2) >> 2;
            const int gAvg = (g00 + g01 + g10 + g11 + 2) >> 2;
            const int bAvg = (b00 + b01 + b10 + b11 + 2) >> 2;

            const int u = ((-26 * rAvg - 87 * gAvg + 112 * bAvg + 128) >> 8) + 128;
            const int v = ((112 * rAvg - 102 * gAvg - 10 * bAvg + 128) >> 8) + 128;
            dstUv[dx + 0u] = static_cast<uint8_t>(std::clamp(u, 16, 240));
            dstUv[dx + 1u] = static_cast<uint8_t>(std::clamp(v, 16, 240));
        }
    }
}

// Safely resamples contiguous or pitched NV12 into bounded 1280x720 NV12.
void resampleNv12ToNv12(
    const uint8_t* srcYBase,
    const uint8_t* srcUvBase,
    size_t srcPitch,
    uint32_t srcW,
    uint32_t srcH,
    uint8_t* dstNv12) noexcept {
    constexpr uint32_t dstW = MediaIngestSource::kTargetWidth;
    constexpr uint32_t dstH = MediaIngestSource::kTargetHeight;
    if (srcW == dstW && srcH == dstH && srcPitch == dstW) {
        std::memcpy(dstNv12, srcYBase, static_cast<size_t>(dstW) * dstH);
        std::memcpy(dstNv12 + static_cast<size_t>(dstW) * dstH, srcUvBase, static_cast<size_t>(dstW) * (dstH / 2u));
        return;
    }

    const CropMap16x9 crop = computeAspectCoverCrop(srcW, srcH, dstW, dstH);
    uint8_t* dstY  = dstNv12;
    uint8_t* dstUv = dstNv12 + static_cast<size_t>(dstW) * dstH;

    uint32_t xMap[dstW];
    for (uint32_t dx = 0; dx < dstW; ++dx) {
        const uint32_t sx = crop.cropX + static_cast<uint32_t>((static_cast<uint64_t>(dx) * crop.cropW) / dstW);
        xMap[dx] = std::min(sx, srcW - 1u);
    }

    for (uint32_t dy = 0; dy < dstH; ++dy) {
        const uint32_t sy = std::min(crop.cropY + static_cast<uint32_t>((static_cast<uint64_t>(dy) * crop.cropH) / dstH), srcH - 1u);
        const uint8_t* sRow = srcYBase + static_cast<size_t>(sy) * srcPitch;
        uint8_t* dRow = dstY + static_cast<size_t>(dy) * dstW;
        for (uint32_t dx = 0; dx < dstW; ++dx) {
            dRow[dx] = sRow[xMap[dx]];
        }
    }

    const uint32_t uvH = std::max(1u, srcH / 2u);
    const uint32_t uvW = std::max(1u, srcW / 2u);
    for (uint32_t dy = 0; dy < dstH / 2u; ++dy) {
        const uint32_t sy = std::min((crop.cropY / 2u) + static_cast<uint32_t>((static_cast<uint64_t>(dy) * (crop.cropH / 2u)) / (dstH / 2u)), uvH - 1u);
        const uint8_t* sUvRow = srcUvBase + static_cast<size_t>(sy) * srcPitch;
        uint8_t* dUvRow = dstUv + static_cast<size_t>(dy) * dstW;
        for (uint32_t dx = 0; dx < dstW / 2u; ++dx) {
            const uint32_t sxUv = std::min(xMap[dx * 2u] / 2u, uvW - 1u);
            dUvRow[dx * 2u + 0u] = sUvRow[sxUv * 2u + 0u];
            dUvRow[dx * 2u + 1u] = sUvRow[sxUv * 2u + 1u];
        }
    }
}

bool decodeSampleIntoNv12(
    IMFSample* sample,
    bool sourceIsRgb32,
    uint32_t srcW,
    uint32_t srcH,
    INT32 defaultStride,
    std::vector<uint8_t>& outNv12) noexcept {
    if (!sample || srcW < kMinDimension || srcH < kMinDimension || srcW > kMaxDimension || srcH > kMaxDimension) {
        return false;
    }

    ComPtr<IMFMediaBuffer> mediaBuf;
    if (FAILED(sample->ConvertToContiguousBuffer(&mediaBuf)) || !mediaBuf) {
        return false;
    }

    outNv12.resize(MediaIngestSource::kNv12ByteSize);

    // Prefer IMF2DBuffer::Lock2D when supported so hardware surfaces & bottom-up pitches are exact
    ComPtr<IMF2DBuffer> buf2d;
    if (sourceIsRgb32 && SUCCEEDED(mediaBuf.As(&buf2d)) && buf2d) {
        BYTE* scanline0 = nullptr;
        LONG pitch = 0;
        if (SUCCEEDED(buf2d->Lock2D(&scanline0, &pitch))) {
            if (!scanline0 || std::abs(static_cast<int64_t>(pitch)) < static_cast<int64_t>(srcW) * 4) {
                buf2d->Unlock2D();
                return false;
            }
            resampleRgb32ToNv12(scanline0, static_cast<ptrdiff_t>(pitch), srcW, srcH, outNv12.data());
            buf2d->Unlock2D();
            return true;
        }
    }

    BYTE* rawPtr = nullptr;
    DWORD maxLen = 0;
    DWORD curLen = 0;
    if (FAILED(mediaBuf->Lock(&rawPtr, &maxLen, &curLen))) return false;
    if (!rawPtr) {
        mediaBuf->Unlock();
        return false;
    }

    bool ok = false;
    if (sourceIsRgb32) {
        const ptrdiff_t stride = (defaultStride != 0)
            ? static_cast<ptrdiff_t>(defaultStride)
            : static_cast<ptrdiff_t>(srcW) * 4;
        const size_t absStride = static_cast<size_t>(std::abs(stride));
        const size_t neededBytes = absStride * static_cast<size_t>(srcH);
        if (absStride >= static_cast<size_t>(srcW) * 4u && static_cast<size_t>(curLen) >= neededBytes) {
            const uint8_t* row0 = (stride >= 0)
                ? rawPtr
                : (rawPtr + static_cast<size_t>(srcH - 1u) * absStride);
            resampleRgb32ToNv12(row0, stride, srcW, srcH, outNv12.data());
            ok = true;
        }
    } else {
        const size_t pitch = (defaultStride > 0) ? static_cast<size_t>(defaultStride) : static_cast<size_t>(srcW);
        const uint32_t alignedH16 = (srcH + 15u) & ~15u;
        const size_t minNeeded = pitch * static_cast<size_t>(srcH) + pitch * static_cast<size_t>(srcH / 2u);
        if (pitch >= srcW && static_cast<size_t>(curLen) >= minNeeded) {
            const size_t alignedTotal = pitch * static_cast<size_t>(alignedH16) + pitch * static_cast<size_t>(srcH / 2u);
            const size_t uvOffset = (static_cast<size_t>(curLen) >= alignedTotal)
                ? (pitch * static_cast<size_t>(alignedH16))
                : (pitch * static_cast<size_t>(srcH));
            resampleNv12ToNv12(rawPtr, rawPtr + uvOffset, pitch, srcW, srcH, outNv12.data());
            ok = true;
        }
    }

    mediaBuf->Unlock();
    return ok;
}

// Pin the current module once so any timed-out Media Foundation worker thread left in
// the process-lifetime reaper registry can never execute into unloaded code pages.
void ensureCurrentModulePinned() noexcept {
    static std::once_flag once;
    std::call_once(once, []() {
        HMODULE pinned = nullptr;
        (void)GetModuleHandleExW(
            GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_PIN,
            reinterpret_cast<LPCWSTR>(&ensureCurrentModulePinned),
            &pinned);
    });
}

// Keep mfreadwrite.dll loaded for the process lifetime so an asynchronous reaper thread
// releasing COM reader/source pointers during shutdown can never outlive the DLL.
HMODULE loadMfReadWritePinned() noexcept {
    static HMODULE sMod = []() noexcept -> HMODULE {
        return LoadLibraryExW(L"mfreadwrite.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
    }();
    return sMod;
}

struct MediaOwnerState;
struct OpenSession;

// Process-lifetime reaper & off-UI-thread canceller for retired/timed-out sessions.
// Deliberately immortal so a still-blocked joinable std::thread is never destroyed at exit.
class SessionReaperRegistry {
public:
    static SessionReaperRegistry& instance() noexcept {
        static auto* reg = new SessionReaperRegistry();
        return *reg;
    }

    void retireAndCancel(std::shared_ptr<OpenSession> session) noexcept;
    void notifySessionDone() noexcept;
    void reapCompletedNonBlocking() noexcept;

private:
    SessionReaperRegistry() = default;
    void ensureReaperThreadStartedLocked() noexcept;
    void reaperLoop() noexcept;

    std::mutex mtx_;
    std::condition_variable cv_;
    std::deque<std::shared_ptr<OpenSession>> cancelQueue_;
    std::vector<std::shared_ptr<OpenSession>> retired_;
    std::thread reaperThread_;
    bool threadStarted_ = false;
};

struct MediaOwnerState {
    mutable std::mutex mtx;
    uint64_t currentGeneration = 0;
    std::shared_ptr<OpenSession> activeSession;
    std::vector<std::weak_ptr<OpenSession>> trackedSessions;

    std::atomic<bool> active{false};
    std::atomic<bool> liveCamera{false};
    std::atomic<uint8_t> sourceMode{static_cast<uint8_t>(MediaSourceMode::None)};
    std::atomic<uint64_t> frameSeq{0};

    std::vector<uint8_t> latestNv12;
    std::chrono::steady_clock::time_point lastAcquisition{};
    std::string diagCode = "MEDIA_IDLE_OPT_IN";
    std::string reason = "Media ingest idle (strictly opt-in via --media-input or --camera-input).";

    void setStatusLocked(const char* code, std::string msg) {
        diagCode = code ? code : "MEDIA_STATUS";
        reason = std::move(msg);
    }
};

struct OpenSession : std::enable_shared_from_this<OpenSession> {
    uint64_t generation = 0;
    MediaSourceMode requestedMode = MediaSourceMode::None;
    std::filesystem::path filePath;
    std::string sourceLabel;
    std::shared_ptr<MediaIngestSource::TestSessionBackend> testBackend;
    std::weak_ptr<MediaOwnerState> owner;

    std::atomic<bool> stopRequested{false};
    std::atomic<bool> done{false};

    std::mutex initMtx;
    std::condition_variable initCv;
    bool initDone = false;
    bool initSucceeded = false;

    std::mutex doneMtx;
    std::condition_variable doneCv;
    bool doneFlag = false;

    std::mutex cancelMtx;
    ComPtr<IMFActivate> activeActivate;
    ComPtr<IMFMediaSource> cameraMediaSource;
    ComPtr<IMFSourceReader> reader;

    std::mutex joinMtx;
    std::thread worker; // Never detached; joined only after done == true.

    void markDone() noexcept {
        done.store(true, std::memory_order_release);
        {
            std::lock_guard<std::mutex> lk(doneMtx);
            doneFlag = true;
        }
        doneCv.notify_all();
        SessionReaperRegistry::instance().notifySessionDone();
    }

    void joinIfDone() noexcept {
        if (!done.load(std::memory_order_acquire)) return;
        std::lock_guard<std::mutex> lk(joinMtx);
        if (worker.joinable() && worker.get_id() != std::this_thread::get_id()) {
            worker.join();
        }
    }

    bool waitUntilDone(std::chrono::steady_clock::time_point deadline) noexcept {
        std::unique_lock<std::mutex> lk(doneMtx);
        const bool finished = doneCv.wait_until(lk, deadline, [this]() { return doneFlag; });
        lk.unlock();
        if (finished) joinIfDone();
        return finished;
    }

    void issueCancelOffUiThread() noexcept {
        ComPtr<IMFSourceReader> localReader;
        ComPtr<IMFMediaSource> localSource;
        ComPtr<IMFActivate> localActivate;
        std::shared_ptr<MediaIngestSource::TestSessionBackend> localTest;
        {
            std::lock_guard<std::mutex> lk(cancelMtx);
            localReader = reader;
            localSource = cameraMediaSource;
            localActivate = activeActivate;
            localTest = testBackend;
        }
        if (localTest) {
            localTest->cancel();
        }
        if (localReader) {
            (void)localReader->Flush(static_cast<DWORD>(MF_SOURCE_READER_ALL_STREAMS));
        }
        if (localSource) {
            (void)localSource->Shutdown();
        } else if (localActivate) {
            (void)localActivate->ShutdownObject();
        }
    }

    void signalInitResult(bool succeeded, const char* code, std::string msg) noexcept {
        if (auto st = owner.lock()) {
            std::lock_guard<std::mutex> lk(st->mtx);
            if (st->currentGeneration == generation && !stopRequested.load(std::memory_order_acquire)) {
                st->setStatusLocked(code, std::move(msg));
            }
        }
        {
            std::lock_guard<std::mutex> lk(initMtx);
            initSucceeded = succeeded;
            initDone = true;
        }
        initCv.notify_all();
    }

    void runWorkerLoop() noexcept {
        ensureCurrentModulePinned();

        if (testBackend) {
            runTestBackendLoop();
            markDone();
            return;
        }

        const HRESULT hrCo = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
        const bool needCoUninit = SUCCEEDED(hrCo);

        bool mfStarted = false;
        ComPtr<IMFActivate> localCameraActivate;
        ComPtr<IMFMediaSource> localCameraSource;
        ComPtr<IMFSourceReader> localReader;
        ComPtr<IMFAttributes> readerAttrs;

        auto cleanupAll = [&]() noexcept {
            {
                std::lock_guard<std::mutex> lk(cancelMtx);
                reader.Reset();
                cameraMediaSource.Reset();
                activeActivate.Reset();
            }
            localReader.Reset();
            if (localCameraSource) {
                localCameraSource->Shutdown();
                localCameraSource.Reset();
            }
            if (localCameraActivate) {
                (void)localCameraActivate->ShutdownObject();
                localCameraActivate.Reset();
            }
            readerAttrs.Reset();
            if (mfStarted) {
                MFShutdown();
                mfStarted = false;
            }
            if (needCoUninit) {
                CoUninitialize();
            }
            if (auto st = owner.lock()) {
                std::lock_guard<std::mutex> lk(st->mtx);
                if (st->currentGeneration == generation) {
                    st->active.store(false, std::memory_order_release);
                    st->liveCamera.store(false, std::memory_order_release);
                    st->sourceMode.store(static_cast<uint8_t>(MediaSourceMode::None), std::memory_order_release);
                }
            }
        };

        try {
            // Even a metadata query can block on a slow volume. Keep it on the worker.
            if (requestedMode == MediaSourceMode::LocalVideoFile) {
                std::error_code ec;
                if (filePath.empty() || !std::filesystem::is_regular_file(filePath, ec)) {
                    signalInitResult(false, "MEDIA_FILE_NOT_FOUND",
                                     "Opt-in media file not found; falling back cleanly to procedural Signal Hijack.");
                    cleanupAll();
                    markDone();
                    return;
                }
                const auto bytes = std::filesystem::file_size(filePath, ec);
                if (ec || bytes == 0 || bytes > kMaxLocalFileBytes) {
                    signalInitResult(false, "MEDIA_FILE_SIZE_REJECTED",
                                     "Opt-in media file rejected by size bounds (0 < size <= 4 GB).");
                    cleanupAll();
                    markDone();
                    return;
                }
            }
            HMODULE hMfRw = loadMfReadWritePinned();
            if (!hMfRw) {
                signalInitResult(false, "MFREADWRITE_UNAVAILABLE",
                                 "Windows Media Foundation mfreadwrite.dll unavailable (e.g. Windows N without Media Feature Pack).");
                cleanupAll();
                markDone();
                return;
            }

            const auto pfnReaderFromUrl = reinterpret_cast<PFN_MFCreateSourceReaderFromURL>(
                GetProcAddress(hMfRw, "MFCreateSourceReaderFromURL"));
            const auto pfnReaderFromSource = reinterpret_cast<PFN_MFCreateSourceReaderFromMediaSource>(
                GetProcAddress(hMfRw, "MFCreateSourceReaderFromMediaSource"));
            if (!pfnReaderFromUrl || !pfnReaderFromSource) {
                signalInitResult(false, "MFREADWRITE_ENTRY_MISSING", "mfreadwrite.dll missing MFCreateSourceReader entry points.");
                cleanupAll();
                markDone();
                return;
            }

            if (FAILED(MFStartup(MF_VERSION, MFSTARTUP_LITE))) {
                signalInitResult(false, "MF_STARTUP_FAILED", "MFStartup failed while opening opt-in media source.");
                cleanupAll();
                markDone();
                return;
            }
            mfStarted = true;

            if (FAILED(MFCreateAttributes(&readerAttrs, 2)) || !readerAttrs) {
                signalInitResult(false, "MF_ATTR_FAILED", "Failed to create Media Foundation source reader attributes.");
                cleanupAll();
                markDone();
                return;
            }
            readerAttrs->SetUINT32(MF_SOURCE_READER_ENABLE_VIDEO_PROCESSING, TRUE);
            readerAttrs->SetUINT32(MF_READWRITE_DISABLE_CONVERTERS, FALSE);

            if (requestedMode == MediaSourceMode::LocalVideoFile) {
                const std::wstring wideUrl = pathToWide(filePath);
                const HRESULT hrOpen = pfnReaderFromUrl(wideUrl.c_str(), readerAttrs.Get(), &localReader);
                if (FAILED(hrOpen) || !localReader) {
                    signalInitResult(false, "MEDIA_UNSUPPORTED_OR_CORRUPT",
                                     "Media Foundation rejected '" + sourceLabel +
                                         "' (unsupported container/codec or corrupt header); falling back to procedural Signal Hijack.");
                    cleanupAll();
                    markDone();
                    return;
                }
            } else {
                if (stopRequested.load(std::memory_order_acquire)) {
                    signalInitResult(false, "MEDIA_CANCELLED", "Media activation cancelled before enumerating devices.");
                    cleanupAll();
                    markDone();
                    return;
                }
                ComPtr<IMFAttributes> devAttrs;
                if (FAILED(MFCreateAttributes(&devAttrs, 1)) ||
                    FAILED(devAttrs->SetGUID(MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE, MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE_VIDCAP_GUID))) {
                    devAttrs.Reset();
                    signalInitResult(false, "CAMERA_ENUM_ATTR_FAILED", "Failed to configure video-only UVC capture enumeration.");
                    cleanupAll();
                    markDone();
                    return;
                }
                IMFActivate** devices = nullptr;
                UINT32 deviceCount = 0;
                const HRESULT hrEnum = MFEnumDeviceSources(devAttrs.Get(), &devices, &deviceCount);
                devAttrs.Reset();
                if (FAILED(hrEnum) || deviceCount == 0 || !devices) {
                    if (devices) CoTaskMemFree(devices);
                    signalInitResult(false, "CAMERA_UNAVAILABLE",
                                     "No UVC video capture camera available or OS camera privacy access disabled; continuing procedural Signal Hijack.");
                    cleanupAll();
                    markDone();
                    return;
                }
                localCameraActivate = devices[0];
                for (UINT32 i = 0; i < deviceCount; ++i) {
                    if (devices[i]) devices[i]->Release();
                }
                CoTaskMemFree(devices);
                {
                    std::lock_guard<std::mutex> lk(cancelMtx);
                    activeActivate = localCameraActivate;
                }
                if (stopRequested.load(std::memory_order_acquire)) {
                    signalInitResult(false, "MEDIA_CANCELLED", "Media activation cancelled before opening device.");
                    cleanupAll();
                    markDone();
                    return;
                }
                const HRESULT hrAct = localCameraActivate->ActivateObject(IID_PPV_ARGS(&localCameraSource));
                {
                    std::lock_guard<std::mutex> lk(cancelMtx);
                    activeActivate.Reset();
                    cameraMediaSource = localCameraSource;
                }
                if (stopRequested.load(std::memory_order_acquire)) {
                    signalInitResult(false, "MEDIA_CANCELLED", "Media activation cancelled; releasing capture device.");
                    cleanupAll();
                    markDone();
                    return;
                }

                if (FAILED(hrAct) || !localCameraSource ||
                    FAILED(pfnReaderFromSource(localCameraSource.Get(), readerAttrs.Get(), &localReader)) || !localReader) {
                    signalInitResult(false, "CAMERA_ACTIVATE_FAILED",
                                     "Failed to open UVC video capture device (in use or denied); continuing procedural Signal Hijack.");
                    cleanupAll();
                    markDone();
                    return;
                }
            }

            {
                std::lock_guard<std::mutex> lk(cancelMtx);
                reader = localReader;
            }
            if (stopRequested.load(std::memory_order_acquire)) {
                signalInitResult(false, "MEDIA_CANCELLED", "Media open cancelled before stream selection.");
                cleanupAll();
                markDone();
                return;
            }

            // Strictly deselect ALL audio/metadata streams; select ONLY first video stream (SPEC_v4 Section 11)
            if (FAILED(localReader->SetStreamSelection(static_cast<DWORD>(MF_SOURCE_READER_ALL_STREAMS), FALSE)) ||
                FAILED(localReader->SetStreamSelection(static_cast<DWORD>(MF_SOURCE_READER_FIRST_VIDEO_STREAM), TRUE))) {
                signalInitResult(false, "MEDIA_NO_VIDEO_STREAM",
                                 "No decodable video stream found in '" + sourceLabel + "'.");
                cleanupAll();
                markDone();
                return;
            }

            const auto selectFormat = [&](const GUID& format) {
                ComPtr<IMFMediaType> type;
                return SUCCEEDED(MFCreateMediaType(&type)) && type &&
                       SUCCEEDED(type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video)) &&
                       SUCCEEDED(type->SetGUID(MF_MT_SUBTYPE, format)) &&
                       SUCCEEDED(localReader->SetCurrentMediaType(
                           static_cast<DWORD>(MF_SOURCE_READER_FIRST_VIDEO_STREAM), nullptr, type.Get()));
            };
            const bool sourceIsRgb32 = selectFormat(MFVideoFormat_RGB32);
            if (!sourceIsRgb32 && !selectFormat(MFVideoFormat_NV12)) {
                signalInitResult(false, "MEDIA_FORMAT_UNSUPPORTED",
                                 "Unsupported video pixel format in '" + sourceLabel + "'.");
                cleanupAll();
                markDone();
                return;
            }

            uint32_t srcW = 0;
            uint32_t srcH = 0;
            INT32 defaultStride = 0;
            auto refreshMediaDimensions = [&]() -> bool {
                ComPtr<IMFMediaType> curType;
                if (FAILED(localReader->GetCurrentMediaType(static_cast<DWORD>(MF_SOURCE_READER_FIRST_VIDEO_STREAM), &curType)) || !curType) {
                    return false;
                }
                GUID format{};
                if (FAILED(curType->GetGUID(MF_MT_SUBTYPE, &format)) ||
                    format != (sourceIsRgb32 ? MFVideoFormat_RGB32 : MFVideoFormat_NV12)) return false;
                UINT32 w = 0, h = 0;
                if (FAILED(MFGetAttributeSize(curType.Get(), MF_MT_FRAME_SIZE, &w, &h))) {
                    return false;
                }
                if (w < kMinDimension || h < kMinDimension || w > kMaxDimension || h > kMaxDimension) {
                    return false;
                }
                srcW = w;
                srcH = h;
                UINT32 rawStride = 0;
                if (SUCCEEDED(curType->GetUINT32(MF_MT_DEFAULT_STRIDE, &rawStride))) {
                    defaultStride = static_cast<INT32>(rawStride);
                } else {
                    defaultStride = sourceIsRgb32 ? static_cast<INT32>(srcW * 4u) : static_cast<INT32>(srcW);
                }
                return true;
            };

            if (!refreshMediaDimensions()) {
                signalInitResult(false, "MEDIA_DIMENSIONS_REJECTED",
                                 "Rejected invalid or out-of-bounds frame dimensions (valid: 16..4096) in '" + sourceLabel + "'.");
                cleanupAll();
                markDone();
                return;
            }

            // Decode and validate 1st video frame before reporting active
            std::vector<uint8_t> stagingNv12;
            bool gotInitialFrame = false;
            std::chrono::steady_clock::time_point acquiredAt{};
            LONGLONG previousPts = 0;
            LONGLONG previousDuration = 333333;
            for (int attempt = 0; attempt < 24 && !stopRequested.load(std::memory_order_acquire); ++attempt) {
                DWORD streamIdx = 0;
                DWORD flags = 0;
                LONGLONG ts = 0;
                ComPtr<IMFSample> sample;
                const HRESULT hrRead = localReader->ReadSample(
                    static_cast<DWORD>(MF_SOURCE_READER_FIRST_VIDEO_STREAM),
                    0, &streamIdx, &flags, &ts, &sample);
                acquiredAt = std::chrono::steady_clock::now();
                if (FAILED(hrRead) || (flags & MF_SOURCE_READERF_ERROR) != 0 ||
                    (requestedMode == MediaSourceMode::LiveCamera && (flags & MF_SOURCE_READERF_ENDOFSTREAM) != 0)) {
                    break;
                }
                if ((flags & MF_SOURCE_READERF_CURRENTMEDIATYPECHANGED) != 0) {
                    if (!refreshMediaDimensions()) break;
                }
                if (sample && decodeSampleIntoNv12(sample.Get(), sourceIsRgb32, srcW, srcH, defaultStride, stagingNv12)) {
                    gotInitialFrame = true;
                    previousPts = ts;
                    (void)sample->GetSampleDuration(&previousDuration);
                    break;
                }
                if ((flags & MF_SOURCE_READERF_ENDOFSTREAM) != 0) {
                    break;
                }
            }

            if (!gotInitialFrame || stopRequested.load(std::memory_order_acquire)) {
                signalInitResult(false, "MEDIA_DECODE_FAILED",
                                 "Failed to decode a valid video frame from '" + sourceLabel +
                                     "'; falling back cleanly to procedural Signal Hijack.");
                cleanupAll();
                markDone();
                return;
            }

            bool publishedInitial = false;
            if (auto st = owner.lock()) {
                std::lock_guard<std::mutex> lk(st->mtx);
                if (st->currentGeneration == generation && !stopRequested.load(std::memory_order_acquire)) {
                    st->latestNv12 = stagingNv12;
                    st->lastAcquisition = acquiredAt;
                    st->frameSeq.store(1ULL, std::memory_order_release);
                    st->sourceMode.store(static_cast<uint8_t>(requestedMode), std::memory_order_release);
                    st->liveCamera.store(requestedMode == MediaSourceMode::LiveCamera, std::memory_order_release);
                    st->active.store(true, std::memory_order_release);
                    st->setStatusLocked(
                        (requestedMode == MediaSourceMode::LiveCamera) ? "MEDIA_LIVE_CAMERA_ACTIVE" : "MEDIA_LOCAL_FILE_ACTIVE",
                        (requestedMode == MediaSourceMode::LiveCamera)
                            ? ("Opt-in UVC camera active (" + std::to_string(srcW) + "x" + std::to_string(srcH) +
                               " -> 1280x720 NV12, LIVE CAMERA indicator illuminated).")
                            : ("Opt-in local video active (" +
                               std::to_string(srcW) + "x" + std::to_string(srcH) + " -> 1280x720 NV12)."));
                    publishedInitial = true;
                }
            }
            {
                std::lock_guard<std::mutex> lk(initMtx);
                initSucceeded = publishedInitial;
                initDone = true;
            }
            initCv.notify_all();
            if (!publishedInitial) {
                cleanupAll();
                markDone();
                return;
            }

            // MF timestamps are in 100 ns units. Keep file playback on its source
            // timeline, skipping excess frames before resampling. Cameras are live.
            constexpr auto kFramePeriod = std::chrono::nanoseconds(33333300);
            auto due = std::chrono::steady_clock::now();
            auto lastPublished = due;
            bool rewound = false;
            uint32_t consecutiveErrors = 0;
            while (!stopRequested.load(std::memory_order_acquire)) {
                const auto tickStart = std::chrono::steady_clock::now();

                DWORD streamIdx = 0;
                DWORD flags = 0;
                LONGLONG ts = 0;
                ComPtr<IMFSample> sample;
                const HRESULT hrRead = localReader->ReadSample(
                    static_cast<DWORD>(MF_SOURCE_READER_FIRST_VIDEO_STREAM),
                    0, &streamIdx, &flags, &ts, &sample);

                acquiredAt = std::chrono::steady_clock::now();
                if (stopRequested.load(std::memory_order_acquire)) break;
                if (requestedMode == MediaSourceMode::LiveCamera && (flags & MF_SOURCE_READERF_ENDOFSTREAM) != 0) {
                    break; // Live capture cannot rewind. Revoke before any blocking cleanup.
                }

                if (FAILED(hrRead) || (flags & MF_SOURCE_READERF_ERROR) != 0) {
                    if (++consecutiveErrors >= 4u) {
                        if (auto st = owner.lock()) {
                            std::lock_guard<std::mutex> lk(st->mtx);
                            if (st->currentGeneration == generation) {
                                st->setStatusLocked(
                                    "MEDIA_RUNTIME_STREAM_LOST",
                                    "Media stream interrupted on '" + sourceLabel + "'; reverting to procedural Signal Hijack.");
                            }
                        }
                        break;
                    }
                    std::this_thread::sleep_for(std::chrono::milliseconds(15));
                    continue;
                }
                consecutiveErrors = 0;

                if ((flags & MF_SOURCE_READERF_CURRENTMEDIATYPECHANGED) != 0) {
                    if (!refreshMediaDimensions()) {
                        break;
                    }
                }

                const bool file = requestedMode == MediaSourceMode::LocalVideoFile;
                if ((flags & MF_SOURCE_READERF_ENDOFSTREAM) != 0 && file && !sample) {
                    if (rewound) break; // Repeated EOF after seek must not spin.
                    PROPVARIANT varZero;
                    PropVariantInit(&varZero);
                    varZero.vt = VT_I8;
                    varZero.hVal.QuadPart = 0;
                    const HRESULT seek = localReader->SetCurrentPosition(GUID_NULL, varZero);
                    PropVariantClear(&varZero);
                    if (FAILED(seek)) break;
                    rewound = true;
                    continue;
                }

                if (file && sample) {
                    // Subtract unsigned to avoid signed overflow on malformed timestamps.
                    const uint64_t delta = !rewound && ts > previousPts
                        ? static_cast<uint64_t>(ts) - static_cast<uint64_t>(previousPts)
                        : static_cast<uint64_t>(previousDuration);
                    previousPts = ts;
                    rewound = false;
                    if (FAILED(sample->GetSampleDuration(&previousDuration))) previousDuration = 333333;
                    due += delta > 0 && delta <= 100000000ULL
                        ? std::chrono::nanoseconds(100LL * static_cast<int64_t>(delta)) : kFramePeriod;
                    if (due - lastPublished < kFramePeriod) continue;
                    // Don't burst through a backlog after a suspended machine or a slow seek.
                    if (tickStart - due > std::chrono::milliseconds(200)) due = tickStart;
                    else if (tickStart - due > kFramePeriod) continue;
                }
                if (sample && decodeSampleIntoNv12(sample.Get(), sourceIsRgb32, srcW, srcH, defaultStride, stagingNv12)) {
                    if (file) {
                        std::unique_lock<std::mutex> lk(initMtx);
                        if (initCv.wait_until(lk, due, [this] { return stopRequested.load(std::memory_order_acquire); })) break;
                        lastPublished = due;
                    }
                    if (auto st = owner.lock()) {
                        std::lock_guard<std::mutex> lk(st->mtx);
                        if (st->currentGeneration == generation && !stopRequested.load(std::memory_order_acquire)) {
                            st->latestNv12 = stagingNv12;
                            st->lastAcquisition = acquiredAt;
                            st->frameSeq.fetch_add(1ULL, std::memory_order_release);
                        } else {
                            break;
                        }
                    } else {
                        break;
                    }
                }

                const auto elapsed = std::chrono::steady_clock::now() - tickStart;
                if ((!file || !sample) && elapsed < kFramePeriod && !stopRequested.load(std::memory_order_acquire)) {
                    std::this_thread::sleep_for(kFramePeriod - elapsed);
                }
            }
        } catch (...) {
            if (!initDone) {
                signalInitResult(false, "MEDIA_EXCEPTION_CAUGHT", "Caught unexpected exception inside media boundary; continuing safely.");
            }
        }

        // Retire the published image before Flush/Shutdown can block in a driver.
        if (auto st = owner.lock()) {
            std::lock_guard<std::mutex> lk(st->mtx);
            if (st->currentGeneration == generation && st->active.load(std::memory_order_acquire)) {
                st->active.store(false, std::memory_order_release);
                st->liveCamera.store(false, std::memory_order_release);
                st->sourceMode.store(static_cast<uint8_t>(MediaSourceMode::None), std::memory_order_release);
                st->latestNv12.clear();
                st->setStatusLocked("MEDIA_RUNTIME_STREAM_LOST", "Capture stream ended or disconnected.");
            }
        }
        cleanupAll();
        markDone();
    }

    void runTestBackendLoop() noexcept {
        try {
            if (!testBackend->activate(requestedMode, filePath, stopRequested) ||
                stopRequested.load(std::memory_order_acquire)) {
                signalInitResult(false, "MEDIA_TEST_ACTIVATE_FAILED", "Fake media source failed or cancelled during activation.");
                return;
            }
            std::vector<uint8_t> stagingNv12;
            if (!testBackend->readFrame(0u, stagingNv12, stopRequested) ||
                stagingNv12.size() != MediaIngestSource::kNv12ByteSize ||
                stopRequested.load(std::memory_order_acquire)) {
                signalInitResult(false, "MEDIA_DECODE_FAILED", "Fake media source failed or cancelled on initial frame.");
                return;
            }

            bool publishedInitial = false;
            if (auto st = owner.lock()) {
                std::lock_guard<std::mutex> lk(st->mtx);
                if (st->currentGeneration == generation && !stopRequested.load(std::memory_order_acquire)) {
                    st->latestNv12 = stagingNv12;
                    st->lastAcquisition = std::chrono::steady_clock::now();
                    st->frameSeq.store(1ULL, std::memory_order_release);
                    st->sourceMode.store(static_cast<uint8_t>(requestedMode), std::memory_order_release);
                    st->liveCamera.store(requestedMode == MediaSourceMode::LiveCamera, std::memory_order_release);
                    st->active.store(true, std::memory_order_release);
                    st->setStatusLocked(
                        (requestedMode == MediaSourceMode::LiveCamera) ? "MEDIA_LIVE_CAMERA_ACTIVE" : "MEDIA_LOCAL_FILE_ACTIVE",
                        "Opt-in test media active (1280x720 NV12).");
                    publishedInitial = true;
                }
            }
            {
                std::lock_guard<std::mutex> lk(initMtx);
                initSucceeded = publishedInitial;
                initDone = true;
            }
            initCv.notify_all();
            if (!publishedInitial) return;

            uint32_t frameIdx = 1u;
            while (!stopRequested.load(std::memory_order_acquire)) {
                if (!testBackend->readFrame(frameIdx++, stagingNv12, stopRequested)) {
                    break;
                }
                if (stopRequested.load(std::memory_order_acquire)) break;
                if (stagingNv12.size() == MediaIngestSource::kNv12ByteSize) {
                    if (auto st = owner.lock()) {
                        std::lock_guard<std::mutex> lk(st->mtx);
                        if (st->currentGeneration == generation && !stopRequested.load(std::memory_order_acquire)) {
                            st->latestNv12 = stagingNv12;
                            st->lastAcquisition = std::chrono::steady_clock::now();
                            st->frameSeq.fetch_add(1ULL, std::memory_order_release);
                        } else {
                            break;
                        }
                    } else {
                        break;
                    }
                }
            }
        } catch (...) {
            if (!initDone) {
                signalInitResult(false, "MEDIA_EXCEPTION_CAUGHT", "Caught exception inside fake media backend.");
            }
        }
        if (auto st = owner.lock()) {
            std::lock_guard<std::mutex> lk(st->mtx);
            if (st->currentGeneration == generation) {
                st->active.store(false, std::memory_order_release);
                st->liveCamera.store(false, std::memory_order_release);
                st->sourceMode.store(static_cast<uint8_t>(MediaSourceMode::None), std::memory_order_release);
            }
        }
    }
};

void SessionReaperRegistry::ensureReaperThreadStartedLocked() noexcept {
    if (threadStarted_) return;
    ensureCurrentModulePinned();
    try {
        reaperThread_ = std::thread([this]() { reaperLoop(); });
        threadStarted_ = true;
    } catch (...) {
        threadStarted_ = false;
    }
}

void SessionReaperRegistry::retireAndCancel(std::shared_ptr<OpenSession> session) noexcept {
    if (!session) return;
    {
        std::lock_guard<std::mutex> lk(session->initMtx);
        session->stopRequested.store(true, std::memory_order_release);
    }
    session->initCv.notify_all();
    {
        std::lock_guard<std::mutex> lk(mtx_);
        ensureReaperThreadStartedLocked();
        if (std::find(retired_.begin(), retired_.end(), session) == retired_.end()) {
            retired_.push_back(session);
        }
        cancelQueue_.push_back(std::move(session));
    }
    cv_.notify_all();
}

void SessionReaperRegistry::notifySessionDone() noexcept {
    {
        std::lock_guard<std::mutex> lk(mtx_);
    }
    cv_.notify_all();
}

void SessionReaperRegistry::reapCompletedNonBlocking() noexcept {
    std::vector<std::shared_ptr<OpenSession>> readyToJoin;
    {
        std::lock_guard<std::mutex> lk(mtx_);
        auto it = retired_.begin();
        while (it != retired_.end()) {
            if (!(*it) || (*it)->done.load(std::memory_order_acquire)) {
                if (*it) readyToJoin.push_back(std::move(*it));
                it = retired_.erase(it);
            } else {
                ++it;
            }
        }
    }
    for (auto& s : readyToJoin) {
        s->joinIfDone();
    }
}

void SessionReaperRegistry::reaperLoop() noexcept {
    // Media Foundation Flush/Shutdown require an initialized COM apartment on this thread.
    const HRESULT comHr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    struct ReaperComGuard {
        bool active = false;
        ~ReaperComGuard() { if (active) CoUninitialize(); }
    } comGuard{SUCCEEDED(comHr)};
    for (;;) {
        std::shared_ptr<OpenSession> toCancel;
        std::vector<std::shared_ptr<OpenSession>> readyToJoin;
        {
            std::unique_lock<std::mutex> lk(mtx_);
            cv_.wait(lk, [this]() {
                if (!cancelQueue_.empty()) return true;
                for (const auto& s : retired_) {
                    if (!s || s->done.load(std::memory_order_acquire)) return true;
                }
                return false;
            });
            if (!cancelQueue_.empty()) {
                toCancel = std::move(cancelQueue_.front());
                cancelQueue_.pop_front();
            }
            auto it = retired_.begin();
            while (it != retired_.end()) {
                if (!(*it) || (*it)->done.load(std::memory_order_acquire)) {
                    if (*it) readyToJoin.push_back(std::move(*it));
                    it = retired_.erase(it);
                } else {
                    ++it;
                }
            }
        }
        if (toCancel) {
            toCancel->issueCancelOffUiThread();
            if (toCancel->done.load(std::memory_order_acquire)) {
                toCancel->joinIfDone();
            }
        }
        for (auto& s : readyToJoin) {
            s->joinIfDone();
        }
    }
}

} // namespace

struct MediaIngestSource::Impl {
    std::shared_ptr<MediaOwnerState> state = std::make_shared<MediaOwnerState>();
    MediaIngestSource::TestBackendFactory testBackendFactory = nullptr;
    uint32_t cameraOpenTimeoutMs = MediaIngestSource::kCameraOpenTimeoutMs;
    uint32_t fileOpenTimeoutMs = MediaIngestSource::kFileOpenTimeoutMs;
    uint32_t shutdownWaitMs = MediaIngestSource::kDefaultShutdownWaitMs;

    // Only the opening thread owns these. The worker reports completion via initMtx.
    std::shared_ptr<OpenSession> pendingOpen;
    std::chrono::steady_clock::time_point openDeadline{};

    uint32_t openTimeoutMs(MediaSourceMode mode) const noexcept {
        return mode == MediaSourceMode::LocalVideoFile ? fileOpenTimeoutMs : cameraOpenTimeoutMs;
    }

    size_t reapAndCountLiveSessionsLocked() noexcept {
        SessionReaperRegistry::instance().reapCompletedNonBlocking();
        size_t live = 0;
        auto it = state->trackedSessions.begin();
        while (it != state->trackedSessions.end()) {
            auto sp = it->lock();
            if (!sp) {
                it = state->trackedSessions.erase(it);
            } else if (sp->done.load(std::memory_order_acquire)) {
                sp->joinIfDone();
                it = state->trackedSessions.erase(it);
            } else {
                ++live;
                ++it;
            }
        }
        return live;
    }

    // Revokes the active generation immediately (<50 ms) and retires the prior session off-thread.
    void revokeCurrentSession(const char* idleCode, std::string idleReason) noexcept {
        pendingOpen.reset();
        std::shared_ptr<OpenSession> prev;
        {
            std::lock_guard<std::mutex> lk(state->mtx);
            ++state->currentGeneration;
            prev = std::move(state->activeSession);
            state->frameSeq.store(0ULL, std::memory_order_release);
            state->active.store(false, std::memory_order_release);
            state->liveCamera.store(false, std::memory_order_release);
            state->sourceMode.store(static_cast<uint8_t>(MediaSourceMode::None), std::memory_order_release);
            state->latestNv12.clear();
            if (idleCode) {
                state->setStatusLocked(idleCode, std::move(idleReason));
            }
        }
        if (prev) {
            SessionReaperRegistry::instance().retireAndCancel(std::move(prev));
        }
        SessionReaperRegistry::instance().reapCompletedNonBlocking();
    }

    void stopAllWithBoundedWait() noexcept {
        revokeCurrentSession(
            "MEDIA_IDLE_OPT_IN",
            "Media ingest idle (strictly opt-in via --media-input or --camera-input).");

        std::vector<std::shared_ptr<OpenSession>> pending;
        {
            std::lock_guard<std::mutex> lk(state->mtx);
            for (const auto& wp : state->trackedSessions) {
                if (auto sp = wp.lock()) {
                    pending.push_back(std::move(sp));
                }
            }
        }

        const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(shutdownWaitMs);
        size_t stillBlocked = 0;
        for (auto& s : pending) {
            if (!s->done.load(std::memory_order_acquire)) {
                SessionReaperRegistry::instance().retireAndCancel(s);
                if (!s->waitUntilDone(deadline)) {
                    ++stillBlocked;
                }
            } else {
                s->joinIfDone();
            }
        }

        {
            std::lock_guard<std::mutex> lk(state->mtx);
            (void)reapAndCountLiveSessionsLocked();
        }
        if (stillBlocked > 0) {
            BOO_LOG_WARN(
                "Media",
                "Media shutdown timed out with " + std::to_string(stillBlocked) +
                    " blocked session(s); retained in process-lifetime reaper registry.");
        }
    }

    bool startSource(MediaSourceMode requestedMode, const std::filesystem::path& filePath, bool injectFailure,
                     bool asynchronous = false) noexcept {
        // 1. Immediately revoke prior generation's frames, status, and camera eligibility (<50 ms)
        //    and move any prior session to off-thread cancellation + reaping.
        revokeCurrentSession(nullptr, {});

        const std::string sourceLabel = (requestedMode == MediaSourceMode::LocalVideoFile)
            ? "selected video file" : "UVC_DEFAULT_CAMERA";

        if (injectFailure) {
            std::lock_guard<std::mutex> lk(state->mtx);
            state->latestNv12.clear();
            state->setStatusLocked(
                "MEDIA_FAULT_INJECTED",
                "Simulated media/camera ingest fault (--inject-media-fail) for '" + sourceLabel +
                    "'; falling back cleanly to procedural Signal Hijack.");
            return false;
        }

        auto session = std::make_shared<OpenSession>();
        session->requestedMode = requestedMode;
        session->filePath = filePath;
        session->sourceLabel = sourceLabel;
        session->owner = state;
        if (testBackendFactory) {
            session->testBackend = testBackendFactory();
        }

        {
            std::lock_guard<std::mutex> lk(state->mtx);
            const size_t liveCount = reapAndCountLiveSessionsLocked();
            if (liveCount >= MediaIngestSource::kMaxLiveSessions) {
                state->setStatusLocked(
                    "MEDIA_SESSION_BUSY",
                    "Media ingest busy (" + std::to_string(liveCount) +
                        " sessions still shutting down); falling back cleanly to procedural Signal Hijack.");
                return false;
            }
            session->generation = ++state->currentGeneration;
            state->setStatusLocked("MEDIA_OPEN_PENDING", "Opening " + sourceLabel + ".");
            state->activeSession = session;
            state->trackedSessions.push_back(session);
        }

        try {
            std::lock_guard<std::mutex> jlk(session->joinMtx);
            session->worker = std::thread([session]() {
                session->runWorkerLoop();
            });
        } catch (...) {
            session->markDone();
            revokeCurrentSession("MEDIA_THREAD_FAILED", "Failed to launch background Media Foundation ingest worker.");
            return false;
        }

        pendingOpen = std::move(session);
        openDeadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(openTimeoutMs(requestedMode));
        return asynchronous || finishOpen(true) == OpenResult::Active;
    }

    OpenResult finishOpen(bool wait) noexcept {
        if (!pendingOpen) return OpenResult::Idle;
        auto session = pendingOpen;
        std::unique_lock<std::mutex> lk(session->initMtx);
        if (wait) {
            session->initCv.wait_until(lk, openDeadline, [&]() { return session->initDone; });
        }
        if (!session->initDone && std::chrono::steady_clock::now() < openDeadline) {
            return OpenResult::Pending;
        }
        const bool timedOut = !session->initDone;
        const bool opened = session->initSucceeded;
        lk.unlock();
        pendingOpen.reset();
        if (timedOut) {
            revokeCurrentSession("MEDIA_OPEN_TIMEOUT",
                "Timed out opening the " + session->sourceLabel + "; reverting to procedural Signal Hijack.");
            return OpenResult::Failed;
        }
        if (!opened || !state->active.load(std::memory_order_acquire)) {
            revokeCurrentSession(nullptr, {}); // Keep the worker's diagnostic.
            return OpenResult::Failed;
        }
        return OpenResult::Active;
    }
};

MediaIngestSource::MediaIngestSource()
    : impl_(std::make_unique<Impl>()) {}

MediaIngestSource::~MediaIngestSource() {
    shutdown();
}

bool MediaIngestSource::openLocalFile(const std::filesystem::path& filePath, bool injectFailure) noexcept {
    return impl_ && impl_->startSource(MediaSourceMode::LocalVideoFile, filePath, injectFailure);
}

bool MediaIngestSource::openLiveCamera(bool injectFailure) noexcept {
    return impl_ && impl_->startSource(MediaSourceMode::LiveCamera, {}, injectFailure);
}

bool MediaIngestSource::beginOpenLocalFile(const std::filesystem::path& filePath, bool injectFailure) noexcept {
    return impl_ && impl_->startSource(MediaSourceMode::LocalVideoFile, filePath, injectFailure, true);
}

bool MediaIngestSource::beginOpenLiveCamera(bool injectFailure) noexcept {
    return impl_ && impl_->startSource(MediaSourceMode::LiveCamera, {}, injectFailure, true);
}

MediaIngestSource::OpenResult MediaIngestSource::pollOpen() noexcept {
    return impl_ ? impl_->finishOpen(false) : OpenResult::Idle;
}

bool MediaIngestSource::expireStalledCamera(std::chrono::steady_clock::time_point now) noexcept {
    if (!impl_ || !impl_->state->liveCamera.load(std::memory_order_acquire)) return false;
    {
        std::lock_guard<std::mutex> lk(impl_->state->mtx);
        if (!impl_->state->liveCamera.load(std::memory_order_acquire) ||
            now - impl_->state->lastAcquisition < std::chrono::seconds(2)) return false;
    }
    impl_->revokeCurrentSession("CAMERA_STALLED", "Camera stopped after two seconds without a fresh frame.");
    return true;
}

void MediaIngestSource::cancelSource() noexcept {
    if (!impl_) return;
    const bool wasOpen = impl_->pendingOpen || impl_->state->active.load(std::memory_order_acquire);
    // Keep a terminal timeout/EOF diagnostic even when the owner also clears the renderer.
    impl_->revokeCurrentSession(wasOpen ? "MEDIA_IDLE_OPT_IN" : nullptr, "Media ingest cancelled.");
}

void MediaIngestSource::shutdown() noexcept {
    if (!impl_) return;
    impl_->stopAllWithBoundedWait();
}

bool MediaIngestSource::isActive() const noexcept {
    SessionReaperRegistry::instance().reapCompletedNonBlocking();
    return impl_ && impl_->state->active.load(std::memory_order_acquire);
}

bool MediaIngestSource::isLiveCameraActive() const noexcept {
    SessionReaperRegistry::instance().reapCompletedNonBlocking();
    return impl_ && impl_->state->liveCamera.load(std::memory_order_acquire);
}

MediaSourceMode MediaIngestSource::mode() const noexcept {
    return impl_ ? static_cast<MediaSourceMode>(impl_->state->sourceMode.load(std::memory_order_acquire)) : MediaSourceMode::None;
}

bool MediaIngestSource::copyLatestNv12Frame(std::vector<uint8_t>& outNv12, uint64_t& outFrameSeq) const noexcept {
    SessionReaperRegistry::instance().reapCompletedNonBlocking();
    if (!impl_ || !impl_->state->active.load(std::memory_order_acquire)) {
        return false;
    }
    std::lock_guard<std::mutex> lk(impl_->state->mtx);
    if (!impl_->state->active.load(std::memory_order_acquire) || impl_->state->latestNv12.size() != kNv12ByteSize) {
        return false;
    }
    outNv12 = impl_->state->latestNv12;
    outFrameSeq = impl_->state->frameSeq.load(std::memory_order_acquire);
    return true;
}

uint64_t MediaIngestSource::decodedFrameCount() const noexcept {
    return impl_ ? impl_->state->frameSeq.load(std::memory_order_acquire) : 0ULL;
}

std::string MediaIngestSource::diagnosticCode() const noexcept {
    if (!impl_) return "MEDIA_UNINITIALIZED";
    SessionReaperRegistry::instance().reapCompletedNonBlocking();
    std::lock_guard<std::mutex> lk(impl_->state->mtx);
    return impl_->state->diagCode;
}

std::string MediaIngestSource::statusReason() const noexcept {
    if (!impl_) return {};
    SessionReaperRegistry::instance().reapCompletedNonBlocking();
    std::lock_guard<std::mutex> lk(impl_->state->mtx);
    return impl_->state->reason;
}

void MediaIngestSource::setTestBackendFactoryForTest(TestBackendFactory factory) noexcept {
    if (!impl_) return;
    impl_->testBackendFactory = factory;
}

void MediaIngestSource::setTimeoutsForTest(uint32_t openTimeoutMs, uint32_t shutdownWaitMs) noexcept {
    if (!impl_) return;
    impl_->cameraOpenTimeoutMs = impl_->fileOpenTimeoutMs = std::max<uint32_t>(10u, openTimeoutMs);
    impl_->shutdownWaitMs = std::max<uint32_t>(10u, shutdownWaitMs);
}

uint32_t MediaIngestSource::openTimeoutForTest(MediaSourceMode mode) const noexcept {
    return impl_ ? impl_->openTimeoutMs(mode) : 0u;
}

size_t MediaIngestSource::liveSessionCountForTest() const noexcept {
    if (!impl_) return 0u;
    std::lock_guard<std::mutex> lk(impl_->state->mtx);
    return impl_->reapAndCountLiveSessionsLocked();
}

} // namespace boo
