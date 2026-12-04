#pragma once

#include "boo/results_benchmark.hpp"
#include "boo/results_host_hardware.hpp"
#include <array>
#include <optional>
#include <string>

struct HWND__;

namespace boo {
class GamepadSession;

struct ResultsDialogContext {
    BenchmarkRequest adapter{}; // only the LUID is used; the user selects the mode
    uint32_t vendorId = 0, deviceId = 0;
    ResultsHostHardware hardware{};
    std::array<BenchmarkReason, 5> availability{
        BenchmarkReason::UnsupportedDevice, BenchmarkReason::UnsupportedDevice,
        BenchmarkReason::UnsupportedDevice, BenchmarkReason::UnsupportedDevice,
        BenchmarkReason::UnsupportedDevice};
    // A busy or unavailable viewer can open a card without starting a child.
    BenchmarkReason initialFailure = BenchmarkReason::None;
    bool closeOnly = false; // No film window exists after a fatal startup failure.
    struct Startup {
        std::optional<double> coldSeconds, warmSeconds;
        bool thisLaunchCold = false;
        bool measuredThisLaunch = false;
        bool shaderCacheKnown = false;
        uint32_t psdbHits = 0;
        uint32_t startupPipelines = 0;
    } startup;
    // Test-only: unshown CreateDesktopW desktops always report GetForegroundWindow() == nullptr.
    // Production code always keeps this false so locked/UAC desktops strictly block controller input.
    bool allowUnshownDesktopGamepadForTest = false;
    // Test-only: override the 50 ms Progress worker poll timer (0 = production 50 ms default; UINT32_MAX = disable timer).
    uint32_t progressPollIntervalMsForTest = 0;
    // Test-only: Win32 event signaled by the supervisor once GraphicsReset is stored in Shared::last.
    std::wstring resetStoredEventNameForTest;
};

// Modal native message loop: caller suspends film rendering and audio. Returns
// true if the viewer must close without submitting more work on its device.
bool openResultsDialog(HWND__* owner, const ResultsDialogContext& context, GamepadSession* gamepad = nullptr);

// Pure layout helpers shared with ResultsDialog & ConfirmDialog (unit-tested for handheld 720p/800p @ 150% DPI).
struct ClampedDialogBounds {
    int x = 0;
    int y = 0;
    int width = 0;
    int height = 0;
};

ClampedDialogBounds clampDialogToWorkArea(
    int workLeft, int workTop, int workRight, int workBottom,
    int preferredX, int preferredY, int desiredWidth, int desiredHeight) noexcept;

struct ExpandedDetailsHeights {
    int tableHeight = 0;
    int bodyHeight = 0;
};

ExpandedDetailsHeights computeExpandedDetailsHeights(
    int maxClientHeight,
    int detailsTopY,
    int noteAndGapHeight,
    int footerHeight,
    int lineGap,
    int defaultTableHeight,
    int minTableHeight,
    int defaultBodyHeight,
    int minBodyHeight) noexcept;

// Dark-themed, RTL-aware modal confirmation / status dialog controllable via Xbox controller,
// keyboard, and mouse. Returns true if the confirm action was selected, false on cancel/close.
bool openControllerConfirmDialog(
    HWND__* owner,
    const std::wstring& title,
    const std::wstring& message,
    const std::wstring& confirmLabel,
    const std::wstring& cancelLabel,
    bool defaultConfirm,
    GamepadSession* gamepad = nullptr,
    bool allowUnshownDesktopForTest = false);
} // namespace boo
