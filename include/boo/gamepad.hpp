#pragma once

#include "boo/window.hpp"

#include <array>
#include <cstdint>
#include <memory>
#include <string>
#include <vector>

namespace boo {

namespace GamepadButtons {
constexpr uint16_t DpadUp        = 0x0001u;
constexpr uint16_t DpadDown      = 0x0002u;
constexpr uint16_t DpadLeft      = 0x0004u;
constexpr uint16_t DpadRight     = 0x0008u;
constexpr uint16_t Menu          = 0x0010u; // XINPUT_GAMEPAD_START
constexpr uint16_t View          = 0x0020u; // XINPUT_GAMEPAD_BACK
constexpr uint16_t LeftThumb     = 0x0040u; // L3
constexpr uint16_t RightThumb    = 0x0080u; // R3
constexpr uint16_t LeftShoulder  = 0x0100u; // LB
constexpr uint16_t RightShoulder = 0x0200u; // RB
constexpr uint16_t A             = 0x1000u;
constexpr uint16_t B             = 0x2000u;
constexpr uint16_t X             = 0x4000u;
constexpr uint16_t Y             = 0x8000u;
constexpr uint16_t SupportedMask = 0xF3FFu;
} // namespace GamepadButtons

constexpr int16_t kGamepadLeftStickDeadzone  = 7849;
constexpr int16_t kGamepadRightStickDeadzone = 8689;
constexpr uint8_t kGamepadTriggerThreshold   = 30;
constexpr uint32_t kGamepadMaxSlots          = 4;

struct GamepadRawSample {
    bool connected = false;
    uint32_t packetNumber = 0;
    uint16_t buttons = 0;
    uint8_t leftTrigger = 0;
    uint8_t rightTrigger = 0;
    int16_t thumbLX = 0;
    int16_t thumbLY = 0;
    int16_t thumbRX = 0;
    int16_t thumbRY = 0;
};

struct GamepadStick2D {
    float x = 0.0f;
    float y = 0.0f;
};

// Radial deadzone normalization with -32768 safety and unit-circle magnitude clamp.
GamepadStick2D normalizeGamepadStick(int16_t rawX, int16_t rawY, int16_t deadzone) noexcept;
// Independent trigger threshold rescaled to [0, 1].
float normalizeGamepadTrigger(uint8_t rawTrigger, uint8_t threshold = kGamepadTriggerThreshold) noexcept;

// Abstract polling interface so deterministic unit and dialog tests can inject scripted samples.
class GamepadReader {
public:
    virtual ~GamepadReader() = default;
    virtual bool readSlot(uint32_t slotIndex, GamepadRawSample& outSample) noexcept = 0;
};

// Dynamically loaded System32 XInput reader (xinput1_4.dll -> xinput9_1_0.dll).
// Preserves the zero-static-SDK PE import gate (no xinput*.lib linked).
std::unique_ptr<GamepadReader> createSystemXInputReader() noexcept;

struct GamepadFrame {
    bool connected = false;
    int activeSlot = -1;
    uint64_t generation = 0;
    uint16_t buttonsHeld = 0;
    uint16_t buttonsPressed = 0;
    uint16_t buttonsReleased = 0;
    float leftX = 0.0f;
    float leftY = 0.0f;
    float rightX = 0.0f;
    float rightY = 0.0f;
    float leftTrigger = 0.0f;
    float rightTrigger = 0.0f;
    float lift = 0.0f; // rightTrigger - leftTrigger
    bool anyIntentionalInput = false;
};

// Shared UI-thread controller session across the viewer and modal ResultsDialog.
// Enforces multi-slot 0..3 sticky arbitration, 250 ms empty-slot probe throttling,
// disconnect cleanup, and generation-tracked context transitions with per-button/axis masking.
class GamepadSession {
public:
    explicit GamepadSession(std::unique_ptr<GamepadReader> reader = nullptr) noexcept;

    uint64_t generation() const noexcept { return generation_; }
    int activeSlot() const noexcept { return activeSlot_; }

    // Invalidates the current input context (focus change, modal entry/exit, page change).
    // The next valid sample baselines held buttons and deflected axes so none fire until rearmed.
    void invalidateContext() noexcept;

    // Polls hardware (or fake reader) and returns sanitized edges and axes for the active owner.
    GamepadFrame poll(uint64_t nowMs, bool surfaceActive) noexcept;

private:
    struct SlotCandidate {
        bool seenConnected = false;
        uint16_t baselineButtons = 0;
        bool baselineLeftStick = false;
        bool baselineRightStick = false;
        bool baselineLeftTrigger = false;
        bool baselineRightTrigger = false;
    };

    void clearOwnerState(bool bumpGeneration) noexcept;
    void baselineCurrentState(const GamepadRawSample& sample) noexcept;

    std::unique_ptr<GamepadReader> reader_;
    uint64_t generation_ = 1;
    int activeSlot_ = -1;
    bool surfaceWasActive_ = false;
    bool needsBaseline_ = true;
    uint16_t prevUnmaskedHeld_ = 0;
    uint16_t maskedButtons_ = 0;
    bool maskLeftStick_ = false;
    bool maskRightStick_ = false;
    bool maskLeftTrigger_ = false;
    bool maskRightTrigger_ = false;
    bool hasProbeTime_ = false;
    uint64_t lastEmptyProbeMs_ = 0;
    std::array<SlotCandidate, kGamepadMaxSlots> candidates_{};
};

struct ViewerGamepadContext {
    bool hasFocus = false;
    uint64_t windowInputGeneration = 0;
    bool exploreActive = false;
    bool comparisonActive = false;
    bool fullscreen = false;
    bool paused = false;
    bool filmEnded = false;
    bool graphicsAvailable = true;
    bool benchSweepRunning = false;
    bool modalActive = false;
};

struct ViewerGamepadOutput {
    std::vector<TransportCommand> commands;
    bool requestExploreExitPreservePause = false;
    bool requestExitConfirm = false;
    bool requestResetFov = false;
    bool requestRunFilmBenchmark = false;
    uint64_t benchmarkRequestGeneration = 0;
    std::string transientNotice;
    float moveRight = 0.0f;
    float moveForward = 0.0f;
    float moveUp = 0.0f;
    float lookYaw = 0.0f;
    float lookPitch = 0.0f;
    bool boostHeld = false;
    bool anyActivity = false;
};

// Mode-aware Film + Explore viewer input mapper with safe 900 ms Menu hold-and-release
// benchmark trigger (only when Film is paused or ended).
class ViewerGamepadController {
public:
    static constexpr uint64_t kBenchmarkHoldMs = 900;
    static constexpr uint64_t kMaxHoldSampleGapMs = 250;

    void resetForContextChange() noexcept;
    ViewerGamepadOutput update(const GamepadFrame& frame, uint64_t nowMs, const ViewerGamepadContext& ctx);

private:
    void cancelMenuHold(bool requireRelease) noexcept;

    uint64_t lastWindowGeneration_ = 0;
    uint64_t lastSessionGeneration_ = 0;
    bool hasPrevMode_ = false;
    bool prevExploreActive_ = false;

    bool menuHoldActive_ = false;
    bool menuHoldReached_ = false;
    bool menuHoldNoticeSent_ = false;
    bool menuTapOnly_ = false;
    bool menuHoldCancelled_ = false;
    uint64_t menuHoldStartMs_ = 0;
    uint64_t menuHoldLastSampleMs_ = 0;
    uint64_t menuHoldGeneration_ = 0;
};

struct DialogGamepadEvent {
    bool back = false;          // B fresh edge (highest priority)
    bool confirm = false;       // A fresh edge (suppressed when back or nav fires)
    bool toggleDetails = false; // Y fresh edge (suppressed when back fires)
    int navX = 0;               // -1 left, +1 right
    int navY = 0;               // -1 up, +1 down
};

// Modal ResultsDialog gamepad navigation & repeat controller.
class DialogGamepadController {
public:
    static constexpr float kStickEngage = 0.55f;
    static constexpr float kStickRelease = 0.35f;
    static constexpr uint64_t kRepeatDelayMs = 350;
    static constexpr uint64_t kRepeatIntervalMs = 110;

    void reset() noexcept;
    DialogGamepadEvent update(const GamepadFrame& frame, uint64_t nowMs, bool interactive) noexcept;

private:
    int stickDirX_ = 0;
    int stickDirY_ = 0;
    int heldNavX_ = 0;
    int heldNavY_ = 0;
    uint64_t nextRepeatMs_ = 0;
    uint64_t lastGeneration_ = 0;
};

} // namespace boo
