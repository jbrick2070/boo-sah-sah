#include "boo/gamepad.hpp"
#include "boo/results_dialog.hpp"
#include "boo/results_worker.hpp"
#include "boo/ui_text.hpp"
#include "../../src/app/results_dialog_ids.h"
#include <windows.h>
#include <atomic>
#include <limits>
#include <string_view>
#include <thread>

namespace boo {
// The fixture submits a failure snapshot across the production IPC boundary; it never opens a D3D device.
void runResultsBenchmark(const BenchmarkRequest& request, BenchmarkReporter& reporter) {
    BenchmarkSnapshot snap{};
    snap.mode = request.mode;
    snap.stage = BenchmarkStage::Measuring;
    snap.warmupCount = kResultsWarmupCount;
    snap.measuredCount = 9;
    if (!reporter.publish(snap)) return;
    if (request.luidLow == 2) {
        snap.protocol = 1u;
        snap.outcome=ResultsOutcome::Completed;
        snap.stage=BenchmarkStage::Finished;
        snap.width=snap.inputWidth=1280;
        snap.height=snap.inputHeight=720;
        snap.power=BenchmarkPower::Mains;
        snap.measuredCount=kResultsMeasuredCount;
        snap.medianMs=9.4;
        snap.worstMs=11.6;
        snap.evidence={BenchmarkEvidence::FilmGpu,BenchmarkEvidence::RasterGpu,BenchmarkEvidence::HlslGpu,
            BenchmarkEvidence::Unknown,BenchmarkEvidence::ScriptedCpu,BenchmarkEvidence::Off,BenchmarkEvidence::Off};
        reporter.finish(snap);
        return;
    }
    snap.reason = BenchmarkReason::GraphicsReset;
    snap.outcome = ResultsOutcome::Interrupted;
    snap.stage = BenchmarkStage::Finishing;
    if (!reporter.publish(snap)) return;
    if (request.luidLow == 1 || request.luidLow == 3) Sleep(INFINITE); // A removed device's teardown may never return.
    snap.stage = BenchmarkStage::Finished;
    reporter.publish(snap);
}
} // namespace boo

namespace {

// Scripted fake GamepadReader driven by elapsed poll ticks to verify the real Win32 ResultsDialog
// timer-driven gamepad path (visible focus ring, RTL confirmation modal, and held-B handoff).
class FixtureGamepadReader final : public boo::GamepadReader {
public:
    std::atomic<uint16_t> buttons{0};
    std::atomic<uint32_t> polls{0};

    bool readSlot(uint32_t slotIndex, boo::GamepadRawSample& outSample) noexcept override {
        if (slotIndex != 0) {
            outSample = {};
            return false;
        }
        outSample = {};
        outSample.connected = true;
        outSample.packetNumber = ++polls;
        outSample.buttons = buttons.load(std::memory_order_relaxed);
        return true;
    }
};

} // namespace

int main(int argc, char** argv) {
    if (int child = boo::runResultsWorkerIfRequested(argc, argv); child >= 0) return child;
    if (argc < 3 || std::string_view(argv[1]) != "--no-activate" || std::string_view(argv[2]) != "--mute") return 2;
    const std::string_view modeArg = (argc >= 4) ? std::string_view(argv[3]) : std::string_view{};
    const bool gamepadSmoke = (modeArg == "--gamepad-smoke" || modeArg == "--gamepad-smoke-rtl");
    const bool confirmScrollSmoke = (modeArg == "--confirm-scroll-smoke" || modeArg == "--confirm-scroll-smoke-rtl");
    const std::string lang = (modeArg == "--gamepad-smoke-rtl" || modeArg == "--confirm-scroll-smoke-rtl") ? "ar-SA" : "en-US";
    if (!boo::UiStrings::instance().load(L"assets/strings", lang)) return 4;

    if (confirmScrollSmoke) {
        auto reader = std::make_unique<FixtureGamepadReader>();
        auto* fake = reader.get();
        boo::GamepadSession session(std::move(reader));
        (void)session.poll(0, true);
        fake->buttons.store(boo::GamepadButtons::A, std::memory_order_relaxed);
        (void)session.poll(16, true);
        fake->buttons.store(0, std::memory_order_relaxed);
        (void)session.poll(32, true);

        const std::wstring dpiDoneEvName = L"Local\\BooConfirmDpiDone_" + std::to_wstring(GetCurrentProcessId());
        const std::wstring scrollDoneEvName = L"Local\\BooConfirmScrollDone_" + std::to_wstring(GetCurrentProcessId());
        std::atomic<bool> stopDriver{false};
        std::thread driver([&] {
            auto tap = [&](uint16_t btn, DWORD holdMs = 55, DWORD gapMs = 110) {
                if (stopDriver.load()) return;
                fake->buttons.store(btn, std::memory_order_relaxed);
                Sleep(holdMs);
                fake->buttons.store(0, std::memory_order_relaxed);
                Sleep(gapMs);
            };
            // Wait until the harness delivers WM_DPICHANGED so the dialog has reflowed and overflowed.
            if (HANDLE dpiEv = OpenEventW(SYNCHRONIZE, FALSE, dpiDoneEvName.c_str())) {
                WaitForSingleObject(dpiEv, 4000);
                CloseHandle(dpiEv);
            } else {
                Sleep(300);
            }
            // Scroll overflowing message text down with D-Pad Down twice without changing button focus.
            tap(boo::GamepadButtons::DpadDown);
            tap(boo::GamepadButtons::DpadDown);
            tap(boo::GamepadButtons::DpadDown);
            if (HANDLE scEv = OpenEventW(EVENT_MODIFY_STATE, FALSE, scrollDoneEvName.c_str())) {
                SetEvent(scEv);
                CloseHandle(scEv);
            }
            Sleep(350); // Let harness inspect EM_GETFIRSTVISIBLELINE and focused button before B closes it.
            tap(boo::GamepadButtons::B);
        });

        std::wstring longMsg;
        for (int i = 1; i <= 40; ++i) {
            longMsg += L"Line " + std::to_wstring(i) + L": Overflowing controller confirmation message for DPI reflow check.\r\n";
        }
        const bool confirmed = boo::openControllerConfirmDialog(
            nullptr, L"BOO SAH SAH", longMsg, L"Confirm", L"Cancel", false, &session,
            /*allowUnshownDesktopGamepadForTest=*/true);
        stopDriver.store(true);
        driver.join();
        return (!confirmed && fake->polls.load() > 5) ? 0 : 8;
    }

    if (gamepadSmoke) {
        auto reader = std::make_unique<FixtureGamepadReader>();
        auto* fake = reader.get();
        boo::GamepadSession session(std::move(reader));

        // Claim slot 0 cleanly before opening the dialog.
        (void)session.poll(0, true);
        fake->buttons.store(boo::GamepadButtons::A, std::memory_order_relaxed);
        (void)session.poll(16, true);
        fake->buttons.store(0, std::memory_order_relaxed);
        (void)session.poll(32, true);

        // Background driver posts scripted controller inputs via WM_TIMER polling on the real Win32 dialog:
        // Select (D-Pad Down -> clears UISF_HIDEFOCUS, A -> starts synthetic run) ->
        // Card (Y expands Details, Y collapses Details, D-Pad navigates to Report -> A opens dark confirm modal ->
        // B cancels confirm modal -> hold B continuously to close Card without leaking to viewer).
        const bool isRtl = (modeArg == "--gamepad-smoke-rtl");
        const DWORD uiThreadId = GetCurrentThreadId();
        std::atomic<bool> stopDriver{false};
        std::thread driver([&] {
            auto focusedCtrlId = [&]() -> int {
                GUITHREADINFO gti{sizeof(gti)};
                if (!GetGUIThreadInfo(uiThreadId, &gti) || !gti.hwndFocus) return 0;
                return GetDlgCtrlID(gti.hwndFocus);
            };
            auto tap = [&](uint16_t btn, DWORD holdMs = 55, DWORD gapMs = 110) {
                if (stopDriver.load()) return;
                fake->buttons.store(btn, std::memory_order_relaxed);
                Sleep(holdMs);
                fake->buttons.store(0, std::memory_order_relaxed);
                Sleep(gapMs);
            };
            Sleep(380); // Allow test harness to seed UISF_HIDEFOCUS before first gamepad navigation
            tap(boo::GamepadButtons::DpadDown); // Moves focus from Raster to IDOK and clears UISF_HIDEFOCUS
            tap(boo::GamepadButtons::A);        // Starts synthetic completed run
            // Wait for worker completion -> Card page (focus moves to IDC_RESULTS_DETAILS).
            for (int i = 0; i < 60 && !stopDriver.load() && focusedCtrlId() != IDC_RESULTS_DETAILS; ++i) Sleep(30);
            Sleep(80);
            tap(boo::GamepadButtons::Y);        // Expand Details
            tap(boo::GamepadButtons::Y);        // Collapse Details (focus returns to Details)
            // Navigate visually across Card action buttons with D-Pad until IDC_RESULTS_REPORT is focused.
            const uint16_t stepBtn = isRtl ? boo::GamepadButtons::DpadLeft : boo::GamepadButtons::DpadRight;
            for (int i = 0; i < 6 && !stopDriver.load() && focusedCtrlId() != IDC_RESULTS_REPORT; ++i) {
                tap(stepBtn);
            }
            tap(boo::GamepadButtons::A);        // Opens openControllerConfirmDialog (Cancel default-focused)
            Sleep(180);
            // Verify directional Left/Right inside confirmation modal (repeated Left stays on left button, never flips).
            tap(boo::GamepadButtons::DpadLeft);
            tap(boo::GamepadButtons::DpadLeft);
            tap(boo::GamepadButtons::DpadRight);
            tap(boo::GamepadButtons::B);        // Cancels confirm modal cleanly without opening a browser
            Sleep(260);                         // Leave parent Card open long enough for harness to assert Card survived!
            // Hold B continuously to close Card and keep it held across openResultsDialog return!
            fake->buttons.store(boo::GamepadButtons::B, std::memory_order_relaxed);
            for (int i = 0; i < 80 && !stopDriver.load(); ++i) Sleep(25);
        });

        boo::ResultsDialogContext context{};
        context.hardware = {boo::ResultsCpuModel::AMD, boo::ResultsNpuModel::AmdRyzenAI};
        context.adapter.luidLow = 2; // Synthetic completed run
        context.availability[0] = boo::BenchmarkReason::None;
        context.allowUnshownDesktopGamepadForTest = true;
        const bool closeViewer = boo::openResultsDialog(nullptr, context, &session);
        stopDriver.store(true);
        driver.join();

        // Keep B held right after openResultsDialog returns, then release: viewer MUST receive zero B press/release!
        fake->buttons.store(boo::GamepadButtons::B, std::memory_order_relaxed);
        const auto afterCloseHeld = session.poll(GetTickCount64(), true);
        fake->buttons.store(0, std::memory_order_relaxed);
        const auto afterCloseReleased = session.poll(GetTickCount64() + 16, true);
        const bool heldBSuppressed =
            (afterCloseHeld.buttonsPressed == 0) &&
            (afterCloseHeld.buttonsHeld == 0) &&
            (afterCloseReleased.buttonsPressed == 0) &&
            (afterCloseReleased.buttonsReleased == 0);
        if (closeViewer) return 5;
        if (!heldBSuppressed) return 6;
        if (fake->polls.load() <= 10) return 7;
        return 0;
    }

    boo::ResultsDialogContext context;
    context.hardware={boo::ResultsCpuModel::IntelCoreUltra9_275HX,boo::ResultsNpuModel::IntelAiBoost};
    const bool comparison = (modeArg == "--comparison");
    const bool suspendAfterReset = (modeArg == "--suspend-after-reset");
    if (comparison) context.hardware={boo::ResultsCpuModel::AMD,boo::ResultsNpuModel::AmdRyzenAI};
    context.adapter.luidLow = comparison ? 2 : (suspendAfterReset ? 3 : (modeArg == "--stall-cleanup" ? 1 : 0));
    if (suspendAfterReset) {
        context.adapter.luidHigh = static_cast<int32_t>(GetCurrentProcessId());
        // Disable the regular Progress poll timer completely so ONLY WM_POWERBROADCAST(PBT_APMSUSPEND)
        // can transition Progress -> Close after the supervisor stores GraphicsReset.
        context.progressPollIntervalMsForTest = (std::numeric_limits<uint32_t>::max)();
        context.resetStoredEventNameForTest = L"Local\\BooSuspendResetReady_" + std::to_wstring(GetCurrentProcessId());
    }
    context.availability[0] = boo::BenchmarkReason::None;
    const bool closeViewer = boo::openResultsDialog(nullptr, context);
    if (closeViewer != !comparison) return 3;
    if (modeArg == "--notify-reset-exit") {
        const auto name = L"Local\\BooResetExit_" + std::to_wstring(GetCurrentProcessId());
        HANDLE event = OpenEventW(EVENT_MODIFY_STATE, FALSE, name.c_str());
        if (!event) return 8;
        const BOOL sent = SetEvent(event);
        CloseHandle(event);
        if (!sent) return 9;
    }
    return 0;
}
