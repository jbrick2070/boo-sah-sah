#include "boo/gamepad.hpp"

#include <windows.h>

#include <algorithm>
#include <cmath>

namespace boo {
namespace {

struct RawXInputGamepad {
    WORD wButtons;
    BYTE bLeftTrigger;
    BYTE bRightTrigger;
    SHORT sThumbLX;
    SHORT sThumbLY;
    SHORT sThumbRX;
    SHORT sThumbRY;
};

struct RawXInputState {
    DWORD dwPacketNumber;
    RawXInputGamepad Gamepad;
};

static_assert(sizeof(RawXInputState) == 16, "RawXInputState must match Win32 XINPUT_STATE ABI");

class SystemXInputReader final : public GamepadReader {
public:
    using PfnGetState = DWORD(WINAPI*)(DWORD, RawXInputState*);

    SystemXInputReader() noexcept {
        tryLoad(L"xinput1_4.dll");
        if (!getState_) {
            tryLoad(L"xinput9_1_0.dll");
        }
    }

    ~SystemXInputReader() noexcept override {
        if (module_) {
            FreeLibrary(module_);
            module_ = nullptr;
        }
        getState_ = nullptr;
    }

    SystemXInputReader(const SystemXInputReader&) = delete;
    SystemXInputReader& operator=(const SystemXInputReader&) = delete;

    bool readSlot(uint32_t slotIndex, GamepadRawSample& outSample) noexcept override {
        outSample = {};
        if (!getState_ || slotIndex >= kGamepadMaxSlots) return false;
        RawXInputState st{};
        if (getState_(slotIndex, &st) != ERROR_SUCCESS) return false;
        outSample.connected = true;
        outSample.packetNumber = st.dwPacketNumber;
        outSample.buttons = static_cast<uint16_t>(st.Gamepad.wButtons & GamepadButtons::SupportedMask);
        outSample.leftTrigger = st.Gamepad.bLeftTrigger;
        outSample.rightTrigger = st.Gamepad.bRightTrigger;
        outSample.thumbLX = st.Gamepad.sThumbLX;
        outSample.thumbLY = st.Gamepad.sThumbLY;
        outSample.thumbRX = st.Gamepad.sThumbRX;
        outSample.thumbRY = st.Gamepad.sThumbRY;
        return true;
    }

private:
    void tryLoad(const wchar_t* dllName) noexcept {
        HMODULE mod = LoadLibraryExW(dllName, nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
        if (!mod) return;
        auto fn = reinterpret_cast<PfnGetState>(GetProcAddress(mod, "XInputGetState"));
        if (!fn) {
            FreeLibrary(mod);
            return;
        }
        module_ = mod;
        getState_ = fn;
    }

    HMODULE module_ = nullptr;
    PfnGetState getState_ = nullptr;
};

constexpr bool stickOutsideDeadzone(int16_t x, int16_t y, int16_t dz) noexcept {
    const double dx = static_cast<double>(x);
    const double dy = static_cast<double>(y);
    const double d = static_cast<double>(dz);
    return (dx * dx + dy * dy) > (d * d);
}

bool isBenchmarkEligible(const ViewerGamepadContext& ctx) noexcept {
    return ctx.hasFocus &&
           !ctx.exploreActive &&
           !ctx.comparisonActive &&
           (ctx.paused || ctx.filmEnded) &&
           ctx.graphicsAvailable &&
           !ctx.benchSweepRunning &&
           !ctx.modalActive;
}

} // namespace

GamepadStick2D normalizeGamepadStick(int16_t rawX, int16_t rawY, int16_t deadzone) noexcept {
    const double fx = static_cast<double>(rawX);
    const double fy = static_cast<double>(rawY);
    const double mag = std::hypot(fx, fy);
    const double dz = static_cast<double>((std::max)(static_cast<int16_t>(0), deadzone));
    if (mag <= dz) return {};
    constexpr double kMaxAxis = 32767.0;
    const double span = (std::max)(1.0, kMaxAxis - dz);
    const double normalizedMag = std::clamp((mag - dz) / span, 0.0, 1.0);
    const double scale = normalizedMag / mag;
    GamepadStick2D out{};
    out.x = static_cast<float>(fx * scale);
    out.y = static_cast<float>(fy * scale);
    const float outMag = std::hypot(out.x, out.y);
    if (outMag > 1.0f) {
        out.x /= outMag;
        out.y /= outMag;
    }
    return out;
}

float normalizeGamepadTrigger(uint8_t rawTrigger, uint8_t threshold) noexcept {
    if (rawTrigger <= threshold) return 0.0f;
    const float span = static_cast<float>(255u - threshold);
    if (span <= 0.0f) return 1.0f;
    return std::clamp(static_cast<float>(rawTrigger - threshold) / span, 0.0f, 1.0f);
}

std::unique_ptr<GamepadReader> createSystemXInputReader() noexcept {
    return std::make_unique<SystemXInputReader>();
}

GamepadSession::GamepadSession(std::unique_ptr<GamepadReader> reader) noexcept
    : reader_(reader ? std::move(reader) : createSystemXInputReader()) {}

void GamepadSession::invalidateContext() noexcept {
    ++generation_;
    needsBaseline_ = true;
    prevUnmaskedHeld_ = 0;
    maskedButtons_ = 0;
    maskLeftStick_ = false;
    maskRightStick_ = false;
    maskLeftTrigger_ = false;
    maskRightTrigger_ = false;
    for (auto& c : candidates_) {
        c = {};
    }
    hasProbeTime_ = false;
}

void GamepadSession::clearOwnerState(bool bumpGeneration) noexcept {
    if (bumpGeneration) ++generation_;
    activeSlot_ = -1;
    needsBaseline_ = true;
    prevUnmaskedHeld_ = 0;
    maskedButtons_ = 0;
    maskLeftStick_ = false;
    maskRightStick_ = false;
    maskLeftTrigger_ = false;
    maskRightTrigger_ = false;
    for (auto& c : candidates_) {
        c = {};
    }
    hasProbeTime_ = false;
}

void GamepadSession::baselineCurrentState(const GamepadRawSample& sample) noexcept {
    const uint16_t rawButtons = static_cast<uint16_t>(sample.buttons & GamepadButtons::SupportedMask);
    maskedButtons_ = rawButtons;
    prevUnmaskedHeld_ = 0;
    maskLeftStick_ = stickOutsideDeadzone(sample.thumbLX, sample.thumbLY, kGamepadLeftStickDeadzone);
    maskRightStick_ = stickOutsideDeadzone(sample.thumbRX, sample.thumbRY, kGamepadRightStickDeadzone);
    maskLeftTrigger_ = sample.leftTrigger > kGamepadTriggerThreshold;
    maskRightTrigger_ = sample.rightTrigger > kGamepadTriggerThreshold;
    needsBaseline_ = false;
}

GamepadFrame GamepadSession::poll(uint64_t nowMs, bool surfaceActive) noexcept {
    GamepadFrame frame{};
    frame.generation = generation_;

    if (!surfaceActive) {
        if (surfaceWasActive_) {
            surfaceWasActive_ = false;
            invalidateContext();
            frame.generation = generation_;
        }
        return frame;
    }

    if (!surfaceWasActive_) {
        surfaceWasActive_ = true;
        invalidateContext();
        frame.generation = generation_;
    }

    if (!reader_) return frame;

    GamepadRawSample sample{};
    if (activeSlot_ >= 0) {
        if (!reader_->readSlot(static_cast<uint32_t>(activeSlot_), sample) || !sample.connected) {
            // Owner disconnected: clear immediately, invalidate candidates, and require fresh input.
            clearOwnerState(true);
            frame.generation = generation_;
            return frame;
        }
    } else {
        // Poll known connected candidates every tick so short first taps are never missed;
        // throttle probes of empty/unknown slots to 250 ms.
        const bool probeEmptySlots =
            !hasProbeTime_ || (nowMs < lastEmptyProbeMs_) || ((nowMs - lastEmptyProbeMs_) >= 250u);
        if (probeEmptySlots) {
            lastEmptyProbeMs_ = nowMs;
            hasProbeTime_ = true;
        }

        int claimedSlot = -1;
        GamepadRawSample claimedSample{};
        for (uint32_t slot = 0; slot < kGamepadMaxSlots; ++slot) {
            auto& cand = candidates_[slot];
            if (!cand.seenConnected && !probeEmptySlots) {
                continue;
            }
            GamepadRawSample s{};
            if (!reader_->readSlot(slot, s) || !s.connected) {
                cand = {};
                continue;
            }
            const uint16_t rawButtons = static_cast<uint16_t>(s.buttons & GamepadButtons::SupportedMask);
            const bool ls = stickOutsideDeadzone(s.thumbLX, s.thumbLY, kGamepadLeftStickDeadzone);
            const bool rs = stickOutsideDeadzone(s.thumbRX, s.thumbRY, kGamepadRightStickDeadzone);
            const bool lt = s.leftTrigger > kGamepadTriggerThreshold;
            const bool rt = s.rightTrigger > kGamepadTriggerThreshold;

            if (!cand.seenConnected) {
                // Baseline newly observed controller: held-at-connect inputs cannot claim ownership.
                cand.seenConnected = true;
                cand.baselineButtons = rawButtons;
                cand.baselineLeftStick = ls;
                cand.baselineRightStick = rs;
                cand.baselineLeftTrigger = lt;
                cand.baselineRightTrigger = rt;
                continue;
            }

            // Clear baselines as held inputs release/neutralize.
            cand.baselineButtons = static_cast<uint16_t>(cand.baselineButtons & rawButtons);
            if (!ls) cand.baselineLeftStick = false;
            if (!rs) cand.baselineRightStick = false;
            if (!lt) cand.baselineLeftTrigger = false;
            if (!rt) cand.baselineRightTrigger = false;

            const uint16_t freshButtons = static_cast<uint16_t>(rawButtons & ~cand.baselineButtons);
            const bool freshAnalog =
                (ls && !cand.baselineLeftStick) ||
                (rs && !cand.baselineRightStick) ||
                (lt && !cand.baselineLeftTrigger) ||
                (rt && !cand.baselineRightTrigger);

            if ((freshButtons != 0u || freshAnalog) && claimedSlot < 0) {
                claimedSlot = static_cast<int>(slot);
                claimedSample = s;
                // Transfer candidate baseline masks so only fresh inputs are delivered on claim!
                maskedButtons_ = cand.baselineButtons;
                maskLeftStick_ = cand.baselineLeftStick;
                maskRightStick_ = cand.baselineRightStick;
                maskLeftTrigger_ = cand.baselineLeftTrigger;
                maskRightTrigger_ = cand.baselineRightTrigger;
                prevUnmaskedHeld_ = 0;
                needsBaseline_ = false;
            }
        }

        if (claimedSlot < 0) {
            return frame;
        }
        activeSlot_ = claimedSlot;
        sample = claimedSample;
    }

    frame.connected = true;
    frame.activeSlot = activeSlot_;

    if (needsBaseline_) {
        baselineCurrentState(sample);
        frame.generation = generation_;
        return frame;
    }

    const uint16_t rawButtons = static_cast<uint16_t>(sample.buttons & GamepadButtons::SupportedMask);
    // Unmask any button that has been released since baseline.
    maskedButtons_ = static_cast<uint16_t>(maskedButtons_ & rawButtons);
    const uint16_t unmaskedHeld = static_cast<uint16_t>(rawButtons & ~maskedButtons_);

    frame.buttonsHeld = unmaskedHeld;
    frame.buttonsPressed = static_cast<uint16_t>(unmaskedHeld & ~prevUnmaskedHeld_);
    frame.buttonsReleased = static_cast<uint16_t>(prevUnmaskedHeld_ & ~unmaskedHeld);
    prevUnmaskedHeld_ = unmaskedHeld;

    const GamepadStick2D ls = normalizeGamepadStick(sample.thumbLX, sample.thumbLY, kGamepadLeftStickDeadzone);
    const GamepadStick2D rs = normalizeGamepadStick(sample.thumbRX, sample.thumbRY, kGamepadRightStickDeadzone);
    const float lt = normalizeGamepadTrigger(sample.leftTrigger);
    const float rt = normalizeGamepadTrigger(sample.rightTrigger);

    if (ls.x == 0.0f && ls.y == 0.0f) maskLeftStick_ = false;
    if (rs.x == 0.0f && rs.y == 0.0f) maskRightStick_ = false;
    if (lt == 0.0f) maskLeftTrigger_ = false;
    if (rt == 0.0f) maskRightTrigger_ = false;

    if (!maskLeftStick_) {
        frame.leftX = ls.x;
        frame.leftY = ls.y;
    }
    if (!maskRightStick_) {
        frame.rightX = rs.x;
        frame.rightY = rs.y;
    }
    if (!maskLeftTrigger_) frame.leftTrigger = lt;
    if (!maskRightTrigger_) frame.rightTrigger = rt;
    frame.lift = frame.rightTrigger - frame.leftTrigger;

    frame.anyIntentionalInput =
        (frame.buttonsHeld != 0u) ||
        (frame.buttonsPressed != 0u) ||
        (frame.leftX != 0.0f) || (frame.leftY != 0.0f) ||
        (frame.rightX != 0.0f) || (frame.rightY != 0.0f) ||
        (frame.leftTrigger != 0.0f) || (frame.rightTrigger != 0.0f);
    frame.generation = generation_;
    return frame;
}

void ViewerGamepadController::resetForContextChange() noexcept {
    cancelMenuHold(false);
    menuTapOnly_ = false;
    menuHoldCancelled_ = false;
}

void ViewerGamepadController::cancelMenuHold(bool requireRelease) noexcept {
    menuHoldActive_ = false;
    menuHoldReached_ = false;
    menuHoldNoticeSent_ = false;
    menuHoldStartMs_ = 0;
    menuHoldLastSampleMs_ = 0;
    menuHoldGeneration_ = 0;
    if (requireRelease) menuHoldCancelled_ = true;
}

ViewerGamepadOutput ViewerGamepadController::update(
    const GamepadFrame& frame,
    uint64_t nowMs,
    const ViewerGamepadContext& ctx) {
    ViewerGamepadOutput out{};

    const bool contextChanged =
        (ctx.windowInputGeneration != lastWindowGeneration_) ||
        (frame.generation != lastSessionGeneration_) ||
        (hasPrevMode_ && ctx.exploreActive != prevExploreActive_);
    if (contextChanged) {
        const bool menuStillDown = (frame.buttonsHeld & GamepadButtons::Menu) != 0u;
        cancelMenuHold(menuStillDown);
        menuTapOnly_ = false;
        lastWindowGeneration_ = ctx.windowInputGeneration;
        lastSessionGeneration_ = frame.generation;
        prevExploreActive_ = ctx.exploreActive;
        hasPrevMode_ = true;
    }

    if (!ctx.hasFocus || ctx.modalActive || !frame.connected) {
        cancelMenuHold(false);
        menuTapOnly_ = false;
        menuHoldCancelled_ = false;
        return out;
    }

    out.anyActivity = frame.anyIntentionalInput;

    const bool menuHeld = (frame.buttonsHeld & GamepadButtons::Menu) != 0u;
    const bool menuPressed = (frame.buttonsPressed & GamepadButtons::Menu) != 0u;
    const bool menuReleased = (frame.buttonsReleased & GamepadButtons::Menu) != 0u;
    const uint16_t nonMenuHeld = static_cast<uint16_t>(frame.buttonsHeld & ~GamepadButtons::Menu);
    const uint16_t nonMenuPressed = static_cast<uint16_t>(frame.buttonsPressed & ~GamepadButtons::Menu);
    const bool anyAnalogDeflected =
        (frame.leftX != 0.0f) || (frame.leftY != 0.0f) ||
        (frame.rightX != 0.0f) || (frame.rightY != 0.0f) ||
        (frame.leftTrigger != 0.0f) || (frame.rightTrigger != 0.0f);
    const bool eligible = isBenchmarkEligible(ctx);

    // Menu hold-and-release benchmark gesture (900 ms, paused/ended Film only).
    if (menuPressed) {
        menuHoldCancelled_ = false;
        menuTapOnly_ = false;
        if (eligible && nonMenuHeld == 0u && !anyAnalogDeflected) {
            menuHoldActive_ = true;
            menuHoldReached_ = false;
            menuHoldNoticeSent_ = false;
            menuHoldStartMs_ = nowMs;
            menuHoldLastSampleMs_ = nowMs;
            menuHoldGeneration_ = frame.generation;
        } else {
            cancelMenuHold(false);
            menuTapOnly_ = (nonMenuHeld == 0u);
        }
    } else if (menuHeld && menuHoldActive_) {
        const bool gapExceeded =
            (nowMs < menuHoldLastSampleMs_) || ((nowMs - menuHoldLastSampleMs_) > kMaxHoldSampleGapMs);
        if (!eligible || nonMenuHeld != 0u || anyAnalogDeflected || gapExceeded ||
            menuHoldGeneration_ != frame.generation) {
            cancelMenuHold(true);
        } else {
            menuHoldLastSampleMs_ = nowMs;
            if (nowMs >= menuHoldStartMs_ && (nowMs - menuHoldStartMs_) >= kBenchmarkHoldMs) {
                menuHoldReached_ = true;
                if (!menuHoldNoticeSent_) {
                    menuHoldNoticeSent_ = true;
                    out.transientNotice = "Release Menu to choose a test";
                }
            }
        }
    } else if (menuHeld && menuTapOnly_) {
        if (nonMenuHeld != 0u || anyAnalogDeflected) {
            menuTapOnly_ = false;
            menuHoldCancelled_ = true;
        }
    }

    if (menuReleased) {
        const bool gapExceeded =
            (nowMs < menuHoldLastSampleMs_) || ((nowMs - menuHoldLastSampleMs_) > kMaxHoldSampleGapMs);
        if (menuHoldActive_ && menuHoldReached_ && eligible && !gapExceeded &&
            nonMenuHeld == 0u && !anyAnalogDeflected && menuHoldGeneration_ == frame.generation) {
            out.requestRunFilmBenchmark = true;
            out.benchmarkRequestGeneration = frame.generation;
            cancelMenuHold(false);
            menuTapOnly_ = false;
            menuHoldCancelled_ = false;
            return out;
        }
        const bool showHint = (menuHoldActive_ || menuTapOnly_) && !menuHoldCancelled_ && nonMenuHeld == 0u;
        cancelMenuHold(false);
        menuTapOnly_ = false;
        menuHoldCancelled_ = false;
        if (showHint) {
            if (ctx.exploreActive) {
                out.transientNotice =
                    "Xbox Explore: LS Move · RS Look · LT/RT Lift · L3 Boost · R3 FOV · LB AOV · RB Marbles · D-Pad Presets · B Back";
            } else if (ctx.paused || ctx.filmEnded) {
                out.transientNotice =
                    "Xbox: Hold Menu for 1 s and release for Run benchmark · A Play · Y Explore · View Fullscreen";
            } else {
                out.transientNotice =
                    "Xbox: A Play/Pause · LB/RB Acts · D-Pad Seek/Vol · Y Explore · View Fullscreen · Pause, then hold Menu for Run benchmark";
            }
        }
    }

    // B has highest priority among discrete actions on a sample, dismissing one layer per press
    // (or prompting to exit when already in windowed Film with no comparison open).
    if (nonMenuPressed & GamepadButtons::B) {
        if (ctx.comparisonActive) {
            out.commands.push_back(TransportCommand::CloseComparison);
        } else if (ctx.exploreActive) {
            out.requestExploreExitPreservePause = true;
        } else if (ctx.fullscreen) {
            out.commands.push_back(TransportCommand::LeaveFullscreen);
        } else {
            out.requestExitConfirm = true;
        }
        return out;
    }

    // Mode transition (Y) consumes remaining mode-dependent actions on the same sample
    // so chords like Y+RB never cross Film and Explore.
    if (nonMenuPressed & GamepadButtons::Y) {
        if (ctx.exploreActive) {
            out.requestExploreExitPreservePause = true;
        } else {
            out.commands.push_back(TransportCommand::ToggleExploreMode);
        }
        return out;
    }

    if (nonMenuPressed & GamepadButtons::A) {
        if (!ctx.exploreActive && ctx.filmEnded) {
            out.commands.push_back(TransportCommand::Restart);
        } else {
            out.commands.push_back(TransportCommand::TogglePlayPause);
        }
    }
    if (nonMenuPressed & GamepadButtons::X) {
        out.commands.push_back(ctx.exploreActive ? TransportCommand::TogglePracticalLamps
                                                 : TransportCommand::ToggleCaptions);
    }
    if (nonMenuPressed & GamepadButtons::View) {
        out.commands.push_back(TransportCommand::ToggleFullscreen);
    }

    if (ctx.exploreActive) {
        if (nonMenuPressed & GamepadButtons::DpadLeft)  out.commands.push_back(TransportCommand::PrevAct);
        if (nonMenuPressed & GamepadButtons::DpadRight) out.commands.push_back(TransportCommand::NextAct);
        if (nonMenuPressed & GamepadButtons::DpadUp)    out.commands.push_back(TransportCommand::ToggleRtxSplitWipe);
        if (nonMenuPressed & GamepadButtons::DpadDown)  out.commands.push_back(TransportCommand::ClearMarbles);
        if (nonMenuPressed & GamepadButtons::LeftShoulder)  out.commands.push_back(TransportCommand::CycleAovMode);
        if (nonMenuPressed & GamepadButtons::RightShoulder) out.commands.push_back(TransportCommand::SpawnMarbles);
        if (nonMenuPressed & GamepadButtons::RightThumb)    out.requestResetFov = true;

        out.moveRight   = frame.leftX;
        out.moveForward = frame.leftY;
        out.moveUp      = frame.lift;
        out.lookYaw     = frame.rightX;
        out.lookPitch   = frame.rightY;
        out.boostHeld   = (frame.buttonsHeld & GamepadButtons::LeftThumb) != 0u;
    } else {
        if (nonMenuPressed & GamepadButtons::DpadLeft)  out.commands.push_back(TransportCommand::SeekBack);
        if (nonMenuPressed & GamepadButtons::DpadRight) out.commands.push_back(TransportCommand::SeekForward);
        if (nonMenuPressed & GamepadButtons::DpadUp)    out.commands.push_back(TransportCommand::VolumeUp);
        if (nonMenuPressed & GamepadButtons::DpadDown)  out.commands.push_back(TransportCommand::VolumeDown);
        if (nonMenuPressed & GamepadButtons::LeftShoulder)  out.commands.push_back(TransportCommand::PrevAct);
        if (nonMenuPressed & GamepadButtons::RightShoulder) out.commands.push_back(TransportCommand::NextAct);
    }

    return out;
}

void DialogGamepadController::reset() noexcept {
    stickDirX_ = 0;
    stickDirY_ = 0;
    heldNavX_ = 0;
    heldNavY_ = 0;
    nextRepeatMs_ = 0;
}

DialogGamepadEvent DialogGamepadController::update(
    const GamepadFrame& frame,
    uint64_t nowMs,
    bool interactive) noexcept {
    DialogGamepadEvent ev{};
    if (frame.generation != lastGeneration_) {
        reset();
        lastGeneration_ = frame.generation;
    }
    if (!interactive || !frame.connected) {
        reset();
        return ev;
    }

    // B has first priority.
    if (frame.buttonsPressed & GamepadButtons::B) {
        ev.back = true;
        return ev;
    }

    // Dominant-axis stick direction with engage (0.55) and release (0.35) hysteresis.
    const float ax = std::abs(frame.leftX);
    const float ay = std::abs(frame.leftY);
    if (stickDirX_ != 0) {
        const float signedVal = (stickDirX_ > 0) ? frame.leftX : -frame.leftX;
        if (signedVal < kStickRelease) stickDirX_ = 0;
    }
    if (stickDirY_ != 0) {
        // Note: stick Y+ is Up -> navY = -1; stick Y- is Down -> navY = +1.
        const float signedVal = (stickDirY_ < 0) ? frame.leftY : -frame.leftY;
        if (signedVal < kStickRelease) stickDirY_ = 0;
    }
    if (stickDirX_ == 0 && stickDirY_ == 0) {
        if (ax >= kStickEngage && ax >= ay) {
            stickDirX_ = (frame.leftX > 0.0f) ? 1 : -1;
        } else if (ay >= kStickEngage && ay > ax) {
            stickDirY_ = (frame.leftY > 0.0f) ? -1 : 1;
        }
    }

    // D-pad directions (opposing directions neutralize).
    const int dpadX = ((frame.buttonsHeld & GamepadButtons::DpadRight) ? 1 : 0) -
                      ((frame.buttonsHeld & GamepadButtons::DpadLeft) ? 1 : 0);
    const int dpadY = ((frame.buttonsHeld & GamepadButtons::DpadDown) ? 1 : 0) -
                      ((frame.buttonsHeld & GamepadButtons::DpadUp) ? 1 : 0);

    // Combine D-pad and stick: matching collapses to one step, opposing neutralizes.
    auto combineAxis = [](int a, int b) noexcept -> int {
        if (a != 0 && b != 0) return (a == b) ? a : 0;
        return a != 0 ? a : b;
    };
    int curX = combineAxis(dpadX, stickDirX_);
    int curY = combineAxis(dpadY, stickDirY_);
    // Prefer vertical if both axes active simultaneously for deterministic single-axis steps.
    if (curX != 0 && curY != 0) curX = 0;

    if (curX == 0 && curY == 0) {
        heldNavX_ = 0;
        heldNavY_ = 0;
        nextRepeatMs_ = 0;
    } else if (curX != heldNavX_ || curY != heldNavY_) {
        heldNavX_ = curX;
        heldNavY_ = curY;
        ev.navX = curX;
        ev.navY = curY;
        nextRepeatMs_ = nowMs + kRepeatDelayMs;
    } else if (nowMs >= nextRepeatMs_) {
        ev.navX = curX;
        ev.navY = curY;
        // One step per tick, no catch-up burst.
        nextRepeatMs_ = nowMs + kRepeatIntervalMs;
    }

    // Navigation consumes simultaneous A so moving focus cannot also confirm/start a test.
    const bool navigated = (ev.navX != 0 || ev.navY != 0);
    if (!navigated && (frame.buttonsPressed & GamepadButtons::A)) {
        ev.confirm = true;
    }
    if (frame.buttonsPressed & GamepadButtons::Y) {
        ev.toggleDetails = true;
    }
    return ev;
}

} // namespace boo
