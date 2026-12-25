#pragma once

#include "boo/media_input.hpp"
#include "boo/window.hpp"

#include <algorithm>
#include <chrono>
#include <filesystem>
#include <utility>
#include <vector>

namespace boo {

// The opt-in camera as the player sees it: off, requested, opening or live.
//
// The player promises that a red label is on screen for as long as the camera runs and that one key stops it.
// Both need the main loop, so anything that blocks the loop has to stop the camera first. A stop also refuses
// every start until endFrame(): a W that was already waiting meant "stop" and must never reopen the camera.
//
// Window thread only. A video file uses the same source but is not a camera, and stop() leaves it alone.
class CameraSession {
public:
    explicit CameraSession(MediaIngestSource& source) noexcept : source_(source) {}

    // The capture device was asked for: it is opening or live.
    bool enabled() const noexcept { return enabled_; }
    // Waiting for the label to be presented once before the device is opened.
    bool requested() const noexcept { return requested_; }
    bool engaged() const noexcept { return requested_ || enabled_ || source_.isLiveCameraActive(); }
    bool startAllowed() const noexcept { return !startRefused_; }
    // A camera or a video file is still opening.
    bool opening() const noexcept { return opening_; }

    void request() noexcept {
        if (!startRefused_) requested_ = true;
    }

    bool openCamera(bool injectFailure) noexcept {
        requested_ = false;
        opening_ = !startRefused_ && source_.beginOpenLiveCamera(injectFailure);
        if (!opening_) startRefused_ = true;
        enabled_ = opening_;
        return opening_;
    }

    // Replaces a camera that was requested, opening or live.
    bool openFile(const std::filesystem::path& path, bool injectFailure) noexcept {
        if (requested_ || enabled_) startRefused_ = true;
        requested_ = false;
        enabled_ = false;
        opening_ = source_.beginOpenLocalFile(path, injectFailure);
        return opening_;
    }

    MediaIngestSource::OpenResult pollOpen() noexcept {
        if (!opening_) return MediaIngestSource::OpenResult::Idle;
        const auto result = source_.pollOpen();
        opening_ = result == MediaIngestSource::OpenResult::Pending;
        if (!opening_ && result != MediaIngestSource::OpenResult::Active && enabled_) {
            enabled_ = false;
            startRefused_ = true;
        }
        return result;
    }

    // True once if the camera's stream has ended or stalled. The caller then stops the session.
    bool lostStream(std::chrono::steady_clock::time_point now = std::chrono::steady_clock::now()) noexcept {
        return enabled_ && !opening_ && (source_.expireStalledCamera(now) || !source_.isLiveCameraActive());
    }

    // Returns whether there was a camera to stop. The device is released on another thread, so this never waits.
    bool stop() noexcept {
        if (!engaged()) return false;
        startRefused_ = true;
        requested_ = false;
        if (enabled_ || source_.isLiveCameraActive()) {
            source_.cancelSource();
            opening_ = false;
        }
        enabled_ = false;
        return true;
    }

    // Input that was waiting when the camera stopped has been handled.
    void endFrame() noexcept { startRefused_ = false; }

private:
    MediaIngestSource& source_;
    bool requested_ = false;
    bool enabled_ = false;
    bool opening_ = false;
    bool startRefused_ = false;
};

// Dialogs waiting for a frame that is fit to stay on screen behind them. A dialog blocks the frame loop, so what the
// window shows when it opens stays there: the last camera picture, whatever stopped the camera, or the loading screen.
class DialogsAfterCleanFrame {
public:
    bool cleanFrameShown() const noexcept { return clean_; }

    // Returns whether the dialog has to wait. Asking for the same one again changes nothing.
    bool hold(TransportCommand dialog) {
        if (clean_) return false;
        if (std::find(waiting_.begin(), waiting_.end(), dialog) == waiting_.end()) waiting_.push_back(dialog);
        return true;
    }

    // A frame reached the window. Returns the dialogs that can open now, in the order they were asked for.
    std::vector<TransportCommand> presented(bool withCamera, bool visible = true) {
        if (visible) cameraShownVisibly_ = withCamera;
        // An occluded present leaves the window dirty only if the last visible frame showed the camera.
        clean_ = !withCamera && (visible || !cameraShownVisibly_);
        return clean_ ? std::exchange(waiting_, {}) : std::vector<TransportCommand>{};
    }

private:
    std::vector<TransportCommand> waiting_;
    bool clean_ = false;
    bool cameraShownVisibly_ = false;
};

} // namespace boo
