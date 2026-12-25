#pragma once

#include <atomic>
#include <chrono>
#include <cstddef>
#include <cstdint>
#include <filesystem>
#include <memory>
#include <string>
#include <vector>

namespace boo {

enum class MediaSourceMode : uint8_t {
    None = 0,
    LocalVideoFile = 1,
    LiveCamera = 2
};

// Milestone M9 Opt-In Media Foundation Video & UVC Camera Ingest (SPEC_v4 Sections 3.1, 5.1-5.3, 11):
//   - Strictly opt-in: default state opens zero local files and zero camera devices.
//   - Audio/microphone streams are unconditionally deselected; zero audio or pixel data is ever logged or saved.
//   - Dynamically loads inbox `mfreadwrite.dll` via LoadLibraryExW(LOAD_LIBRARY_SEARCH_SYSTEM32)
//     so `boo_sah_sah.exe` gains zero extra static DLL imports.
//   - Validates source dimensions [16..4096] and buffer lengths before reading, resampling into
//     a bounded 1280x720 BT.709 NV12 staging ring (1,382,400 bytes) on a non-blocking <=30 fps worker thread.
class MediaIngestSource {
public:
    static constexpr uint32_t kTargetWidth  = 1280;
    static constexpr uint32_t kTargetHeight = 720;
    static constexpr size_t   kNv12ByteSize = static_cast<size_t>(kTargetWidth) * kTargetHeight * 3u / 2u;
    static constexpr size_t   kMaxLiveSessions = 4u;
    static constexpr uint32_t kCameraOpenTimeoutMs = 3500u;
    // A sleeping disk, a network folder or a busy PC can hold up a good file for many seconds. The film plays on.
    static constexpr uint32_t kFileOpenTimeoutMs = 30000u;
    static constexpr uint32_t kDefaultShutdownWaitMs = 2000u;

    // Optional test seam to simulate blocked Media Foundation activation/reads deterministically.
    struct TestSessionBackend {
        virtual ~TestSessionBackend() = default;
        virtual bool activate(MediaSourceMode mode, const std::filesystem::path& filePath,
                              const std::atomic<bool>& stopRequested) = 0;
        virtual bool readFrame(uint32_t frameIndex, std::vector<uint8_t>& outNv12,
                               const std::atomic<bool>& stopRequested) = 0;
        virtual void cancel() noexcept = 0;
    };
    using TestBackendFactory = std::shared_ptr<TestSessionBackend>(*)();

    MediaIngestSource();
    ~MediaIngestSource();

    MediaIngestSource(const MediaIngestSource&) = delete;
    MediaIngestSource& operator=(const MediaIngestSource&) = delete;

    bool openLocalFile(const std::filesystem::path& filePath, bool injectFailure = false) noexcept;
    bool openLiveCamera(bool injectFailure = false) noexcept;
    // Owner-thread API. A queued request replaces the previous generation immediately.
    // Poll from the frame loop until Active/Failed. Cancellation never waits for a driver.
    enum class OpenResult { Idle, Pending, Active, Failed };
    bool beginOpenLocalFile(const std::filesystem::path& filePath, bool injectFailure = false) noexcept;
    bool beginOpenLiveCamera(bool injectFailure = false) noexcept;
    OpenResult pollOpen() noexcept;
    // Check independently of ReadSample, which may block indefinitely on a disconnected device.
    bool expireStalledCamera(std::chrono::steady_clock::time_point now = std::chrono::steady_clock::now()) noexcept;
    void cancelSource() noexcept;
    void shutdown() noexcept;

    bool isActive() const noexcept;
    bool isLiveCameraActive() const noexcept;
    MediaSourceMode mode() const noexcept;

    // Non-blocking copy of the latest decoded 1280x720 NV12 frame if available.
    // Returns true when a valid frame is present in `outNv12` (resized to `kNv12ByteSize`).
    bool copyLatestNv12Frame(std::vector<uint8_t>& outNv12, uint64_t& outFrameSeq) const noexcept;

    uint64_t decodedFrameCount() const noexcept;
    std::string diagnosticCode() const noexcept;
    std::string statusReason() const noexcept; // Describes the source without its filename or path.

    // Test-only hooks for deterministic blocking-source & reaper verification.
    void setTestBackendFactoryForTest(TestBackendFactory factory) noexcept;
    void setTimeoutsForTest(uint32_t openTimeoutMs, uint32_t shutdownWaitMs) noexcept; // For files and cameras alike.
    uint32_t openTimeoutForTest(MediaSourceMode mode) const noexcept;
    size_t liveSessionCountForTest() const noexcept;

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

// Wide-path ASCII extension helpers so drag-and-drop handles non-ANSI/Unicode paths without throwing.
inline std::wstring lowercaseAsciiExtension(const std::filesystem::path& p) {
    std::wstring ext = p.extension().wstring();
    for (wchar_t& ch : ext) {
        if (ch >= L'A' && ch <= L'Z') ch = static_cast<wchar_t>(ch - L'A' + L'a');
    }
    return ext;
}

inline bool isAudioFileExtension(const std::filesystem::path& p) {
    const std::wstring ext = lowercaseAsciiExtension(p);
    return ext == L".mp3" || ext == L".wav" || ext == L".flac" ||
           ext == L".m4a" || ext == L".aac" || ext == L".ogg" || ext == L".wma";
}

inline bool isVideoFileExtension(const std::filesystem::path& p) {
    const std::wstring ext = lowercaseAsciiExtension(p);
    return ext == L".mp4" || ext == L".mov" || ext == L".mkv" || ext == L".avi" || ext == L".webm";
}

} // namespace boo
