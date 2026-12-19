#pragma once

#include "boo/clock.hpp"
#include "boo/d3d12_psdb_helpers.hpp"
#include "boo/gamepad.hpp"
#include "boo/render.hpp"
#include "boo/results_card.hpp"
#include "boo/results_dialog.hpp"
#include "boo/results_export.hpp"
#include "boo/trilogy_renderer.hpp"
#include "boo/window.hpp"

#include <d3d12.h>
#include <wrl/client.h>
#include <array>
#include <cmath>
#include <filesystem>
#include <fstream>
#include <limits>
#include <memory>

namespace {

class ScriptedGamepadReader final : public boo::GamepadReader {
public:
    std::array<boo::GamepadRawSample, boo::kGamepadMaxSlots> slots{};

    bool readSlot(uint32_t slotIndex, boo::GamepadRawSample& outSample) noexcept override {
        if (slotIndex >= slots.size() || !slots[slotIndex].connected) {
            outSample = {};
            return false;
        }
        outSample = slots[slotIndex];
        return true;
    }
};

bool testGamepadSlotSelectionAndArbitration() {
    using namespace boo;
    auto reader = std::make_unique<ScriptedGamepadReader>();
    auto* fake = reader.get();
    GamepadSession session(std::move(reader));

    // Neutral slot 0 + slot 2 connected with A already held at connect -> held-at-connect cannot claim.
    fake->slots[0].connected = true;
    fake->slots[2].connected = true;
    fake->slots[2].buttons = GamepadButtons::A;

    auto f = session.poll(0, true);
    BOO_CHECK(!f.connected && session.activeSlot() == -1);

    // Next probe (>=250ms): slot 2 still holding A -> still cannot claim; slot 0 neutral -> does not starve slot 2.
    f = session.poll(300, true);
    BOO_CHECK(!f.connected && session.activeSlot() == -1);

    // Slot 2 releases A, then presses B freshly -> slot 2 claims ownership and delivers B!
    fake->slots[2].buttons = 0;
    f = session.poll(600, true);
    BOO_CHECK(!f.connected && session.activeSlot() == -1);

    fake->slots[2].buttons = GamepadButtons::B;
    f = session.poll(900, true);
    BOO_CHECK(f.connected && f.activeSlot == 2 && (f.buttonsPressed & GamepadButtons::B) != 0);

    // Ownership is sticky: slot 0 pressing X while slot 2 stays connected is ignored.
    fake->slots[0].buttons = GamepadButtons::X;
    fake->slots[2].buttons = 0;
    f = session.poll(916, true);
    BOO_CHECK(f.connected && f.activeSlot == 2 && f.buttonsPressed == 0);

    // Owner disconnects: immediately clears movement and requires fresh input from next owner.
    fake->slots[2].connected = false;
    fake->slots[1].connected = true;
    fake->slots[1].buttons = GamepadButtons::A;
    f = session.poll(932, true);
    BOO_CHECK(!f.connected && session.activeSlot() == -1 && f.leftX == 0.0f);

    // Baseline newly discovered slots (0 holding X, 1 holding A) -> neither claims on baseline.
    f = session.poll(1200, true);
    BOO_CHECK(!f.connected && session.activeSlot() == -1);

    // Same-sample fresh claim tie between slot 1 and slot 3 -> lowest slot (1) wins.
    fake->slots[3].connected = true;
    f = session.poll(1500, true); // baseline slot 3
    fake->slots[1].buttons = static_cast<uint16_t>(GamepadButtons::A | GamepadButtons::Y);
    fake->slots[3].buttons = GamepadButtons::Y;
    f = session.poll(1800, true);
    BOO_CHECK(f.connected && f.activeSlot == 1 && (f.buttonsPressed & GamepadButtons::Y) != 0);
    // Held-at-connect A on slot 1 stayed masked even on claim!
    BOO_CHECK((f.buttonsPressed & GamepadButtons::A) == 0 && (f.buttonsHeld & GamepadButtons::A) == 0);

    // Frame-cadence (16 ms) short first tap on an already-connected unowned pad must NOT be lost
    // to the 250 ms empty-slot discovery throttle!
    auto reader2 = std::make_unique<ScriptedGamepadReader>();
    auto* fake2 = reader2.get();
    GamepadSession session2(std::move(reader2));
    fake2->slots[1].connected = true;
    f = session2.poll(0, true); // discovers & baselines slot 1
    BOO_CHECK(!f.connected && session2.activeSlot() == -1);
    // 48 ms later (< 250 ms empty-slot throttle!), user taps A for 64 ms (4 frames @ 16 ms).
    fake2->slots[1].buttons = GamepadButtons::A;
    f = session2.poll(48, true);
    BOO_CHECK(f.connected && f.activeSlot == 1 && (f.buttonsPressed & GamepadButtons::A) != 0);
    fake2->slots[1].buttons = 0;
    f = session2.poll(112, true);
    BOO_CHECK(f.connected && (f.buttonsReleased & GamepadButtons::A) != 0);
    return true;
}

bool testGamepadAnalogNormalization() {
    using namespace boo;
    // Zero inside and at deadzones.
    auto s0 = normalizeGamepadStick(0, 0, kGamepadLeftStickDeadzone);
    auto sEdge = normalizeGamepadStick(kGamepadLeftStickDeadzone, 0, kGamepadLeftStickDeadzone);
    auto rEdge = normalizeGamepadStick(0, kGamepadRightStickDeadzone, kGamepadRightStickDeadzone);
    BOO_CHECK(s0.x == 0.0f && s0.y == 0.0f);
    BOO_CHECK(sEdge.x == 0.0f && sEdge.y == 0.0f);
    BOO_CHECK(rEdge.x == 0.0f && rEdge.y == 0.0f);

    // Monotonic rescaling just outside deadzone.
    auto s1 = normalizeGamepadStick(kGamepadLeftStickDeadzone + 100, 0, kGamepadLeftStickDeadzone);
    auto s2 = normalizeGamepadStick(kGamepadLeftStickDeadzone + 2000, 0, kGamepadLeftStickDeadzone);
    BOO_CHECK(s1.x > 0.0f && s2.x > s1.x && s2.x < 1.0f);

    // Cardinal extremes including -32768 without overflow.
    auto sMinX = normalizeGamepadStick((std::numeric_limits<int16_t>::min)(), 0, kGamepadLeftStickDeadzone);
    auto sMinY = normalizeGamepadStick(0, (std::numeric_limits<int16_t>::min)(), kGamepadRightStickDeadzone);
    BOO_CHECK(sMinX.x <= -0.999f && sMinX.x >= -1.0f && std::fabs(sMinX.y) < 1e-5f);
    BOO_CHECK(sMinY.y <= -0.999f && sMinY.y >= -1.0f && std::fabs(sMinY.x) < 1e-5f);

    // Diagonal magnitude capped at 1.0.
    auto sDiag = normalizeGamepadStick(32767, 32767, kGamepadLeftStickDeadzone);
    const float diagMag = std::hypot(sDiag.x, sDiag.y);
    BOO_CHECK(diagMag >= 0.999f && diagMag <= 1.0001f);

    // Independent trigger thresholds before subtraction.
    BOO_CHECK(normalizeGamepadTrigger(0) == 0.0f);
    BOO_CHECK(normalizeGamepadTrigger(kGamepadTriggerThreshold) == 0.0f);
    BOO_CHECK(normalizeGamepadTrigger(kGamepadTriggerThreshold + 1) > 0.0f);
    BOO_CHECK(std::fabs(normalizeGamepadTrigger(255) - 1.0f) < 1e-5f);
    // RT=30 (at threshold) and LT=0 must produce 0 lift; RT=255 and LT=30 must produce 1.0 lift.
    BOO_CHECK((normalizeGamepadTrigger(30) - normalizeGamepadTrigger(0)) == 0.0f);
    BOO_CHECK(std::fabs((normalizeGamepadTrigger(255) - normalizeGamepadTrigger(30)) - 1.0f) < 1e-5f);
    return true;
}

bool testGamepadFocusAndModalGenerations() {
    using namespace boo;
    auto reader = std::make_unique<ScriptedGamepadReader>();
    auto* fake = reader.get();
    GamepadSession session(std::move(reader));

    // Claim slot 0 cleanly.
    fake->slots[0].connected = true;
    (void)session.poll(0, true);
    fake->slots[0].buttons = GamepadButtons::A;
    auto f = session.poll(300, true);
    BOO_CHECK(f.connected && (f.buttonsPressed & GamepadButtons::A) != 0);

    // Simulate losing and regaining focus between polls via invalidateContext while A, B, Menu, stick, trigger are held.
    fake->slots[0].buttons = static_cast<uint16_t>(GamepadButtons::A | GamepadButtons::Menu);
    fake->slots[0].thumbLX = 30000;
    fake->slots[0].rightTrigger = 200;
    session.invalidateContext();

    // Baseline sample emits zero actions and zero analog motion.
    f = session.poll(316, true);
    BOO_CHECK(f.connected && f.buttonsPressed == 0 && f.buttonsReleased == 0 && f.buttonsHeld == 0);
    BOO_CHECK(f.leftX == 0.0f && f.rightTrigger == 0.0f && f.lift == 0.0f);

    // Fresh unrelated B works immediately while A and Menu stay masked!
    fake->slots[0].buttons = static_cast<uint16_t>(GamepadButtons::A | GamepadButtons::Menu | GamepadButtons::B);
    f = session.poll(332, true);
    BOO_CHECK((f.buttonsPressed & GamepadButtons::B) != 0);
    BOO_CHECK((f.buttonsPressed & GamepadButtons::A) == 0 && (f.buttonsHeld & GamepadButtons::A) == 0);

    // Releasing masked A emits NO release action.
    fake->slots[0].buttons = GamepadButtons::Menu;
    f = session.poll(348, true);
    BOO_CHECK((f.buttonsReleased & GamepadButtons::A) == 0);
    BOO_CHECK((f.buttonsReleased & GamepadButtons::B) != 0);

    // Fresh A after release works normally; neutralizing stick & trigger rearms them.
    fake->slots[0].buttons = static_cast<uint16_t>(GamepadButtons::Menu | GamepadButtons::A);
    fake->slots[0].thumbLX = 0;
    fake->slots[0].rightTrigger = 0;
    f = session.poll(364, true);
    BOO_CHECK((f.buttonsPressed & GamepadButtons::A) != 0 && f.leftX == 0.0f && f.rightTrigger == 0.0f);

    fake->slots[0].thumbLX = 25000;
    fake->slots[0].rightTrigger = 200;
    f = session.poll(380, true);
    BOO_CHECK(f.leftX > 0.5f && f.rightTrigger > 0.5f);
    return true;
}

bool testGamepadMenuHoldAndChords() {
    using namespace boo;
    auto reader = std::make_unique<ScriptedGamepadReader>();
    auto* fake = reader.get();
    GamepadSession session(std::move(reader));
    ViewerGamepadController ctrl;

    ViewerGamepadContext ctx{};
    ctx.hasFocus = true;
    ctx.windowInputGeneration = 1;
    ctx.paused = true;

    // Claim slot 0 cleanly.
    fake->slots[0].connected = true;
    (void)session.poll(0, true);
    fake->slots[0].buttons = GamepadButtons::A;
    (void)session.poll(300, true);
    fake->slots[0].buttons = 0;
    (void)ctrl.update(session.poll(316, true), 316, ctx);

    // 1) Release at 899 ms -> no chooser (short hint tap instead).
    fake->slots[0].buttons = GamepadButtons::Menu;
    fake->slots[0].packetNumber = 10;
    auto out = ctrl.update(session.poll(1000, true), 1000, ctx);
    BOO_CHECK(!out.requestRunFilmBenchmark);
    for (uint64_t t = 1100; t <= 1800; t += 100) {
        // Keep packetNumber unchanged to verify timer still advances on unchanged packets!
        out = ctrl.update(session.poll(t, true), t, ctx);
        BOO_CHECK(!out.requestRunFilmBenchmark);
    }
    fake->slots[0].buttons = 0;
    out = ctrl.update(session.poll(1899, true), 1899, ctx);
    BOO_CHECK(!out.requestRunFilmBenchmark && !out.transientNotice.empty());

    // 2) Hold to >= 900 ms with unchanged packetNumber -> notice on threshold, exactly 1 chooser request on release.
    fake->slots[0].buttons = GamepadButtons::Menu;
    fake->slots[0].packetNumber = 11;
    (void)ctrl.update(session.poll(2000, true), 2000, ctx);
    bool sawReleaseNotice = false;
    for (uint64_t t = 2100; t <= 3000; t += 100) {
        out = ctrl.update(session.poll(t, true), t, ctx);
        if (out.transientNotice.find("Release Menu") != std::string::npos) sawReleaseNotice = true;
        BOO_CHECK(!out.requestRunFilmBenchmark);
    }
    BOO_CHECK(sawReleaseNotice);
    fake->slots[0].buttons = 0;
    out = ctrl.update(session.poll(3050, true), 3050, ctx);
    BOO_CHECK(out.requestRunFilmBenchmark && out.benchmarkRequestGeneration == session.generation());

    // 3) Gap > 250 ms cancels hold.
    fake->slots[0].buttons = GamepadButtons::Menu;
    (void)ctrl.update(session.poll(4000, true), 4000, ctx);
    (void)ctrl.update(session.poll(4500, true), 4500, ctx); // 500 ms gap > 250 ms
    (void)ctrl.update(session.poll(4950, true), 4950, ctx);
    fake->slots[0].buttons = 0;
    out = ctrl.update(session.poll(5000, true), 5000, ctx);
    BOO_CHECK(!out.requestRunFilmBenchmark);

    // 4) Pausing mid-hold NEVER arms a hold that started during playback.
    ctx.paused = false;
    fake->slots[0].buttons = GamepadButtons::Menu;
    (void)ctrl.update(session.poll(6000, true), 6000, ctx);
    ctx.paused = true;
    for (uint64_t t = 6100; t <= 7100; t += 100) {
        (void)ctrl.update(session.poll(t, true), t, ctx);
    }
    fake->slots[0].buttons = 0;
    out = ctrl.update(session.poll(7150, true), 7150, ctx);
    BOO_CHECK(!out.requestRunFilmBenchmark);

    // 5) Competing button cancels hold; LB+RB and View+Menu NEVER request a benchmark.
    fake->slots[0].buttons = GamepadButtons::Menu;
    (void)ctrl.update(session.poll(8000, true), 8000, ctx);
    fake->slots[0].buttons = static_cast<uint16_t>(GamepadButtons::Menu | GamepadButtons::View);
    (void)ctrl.update(session.poll(8200, true), 8200, ctx);
    fake->slots[0].buttons = 0;
    out = ctrl.update(session.poll(9100, true), 9100, ctx);
    BOO_CHECK(!out.requestRunFilmBenchmark);

    fake->slots[0].buttons = static_cast<uint16_t>(GamepadButtons::LeftShoulder | GamepadButtons::RightShoulder);
    out = ctrl.update(session.poll(9200, true), 9200, ctx);
    BOO_CHECK(!out.requestRunFilmBenchmark);
    fake->slots[0].buttons = 0;
    (void)ctrl.update(session.poll(9250, true), 9250, ctx);

    // 6) Playback resuming before release cancels chooser request.
    ctx.paused = true;
    fake->slots[0].buttons = GamepadButtons::Menu;
    (void)ctrl.update(session.poll(10000, true), 10000, ctx);
    for (uint64_t t = 10100; t <= 11000; t += 100) {
        (void)ctrl.update(session.poll(t, true), t, ctx);
    }
    ctx.paused = false;
    fake->slots[0].buttons = 0;
    out = ctrl.update(session.poll(11050, true), 11050, ctx);
    BOO_CHECK(!out.requestRunFilmBenchmark);
    return true;
}

bool testGamepadViewerMapping() {
    using namespace boo;
    ViewerGamepadController ctrl;
    auto makeFrame = [](uint16_t pressed, uint16_t held = 0, uint64_t gen = 1) {
        GamepadFrame f{};
        f.connected = true;
        f.activeSlot = 0;
        f.generation = gen;
        f.buttonsPressed = pressed;
        f.buttonsHeld = static_cast<uint16_t>(pressed | held);
        f.anyIntentionalInput = (f.buttonsHeld != 0u);
        return f;
    };

    ViewerGamepadContext ctx{};
    ctx.hasFocus = true;
    ctx.windowInputGeneration = 1;

    // Film Ended: A -> Restart (Play Again).
    ctx.filmEnded = true;
    auto out = ctrl.update(makeFrame(GamepadButtons::A), 100, ctx);
    BOO_CHECK(out.commands.size() == 1 && out.commands[0] == TransportCommand::Restart);

    // Film Playing: A -> TogglePlayPause, X -> Captions, View -> Fullscreen, LB/RB -> Acts, D-Pad -> Seek/Vol.
    ctx.filmEnded = false;
    out = ctrl.update(makeFrame(GamepadButtons::A), 116, ctx);
    BOO_CHECK(out.commands.size() == 1 && out.commands[0] == TransportCommand::TogglePlayPause);
    out = ctrl.update(makeFrame(GamepadButtons::X), 132, ctx);
    BOO_CHECK(out.commands.size() == 1 && out.commands[0] == TransportCommand::ToggleCaptions);
    out = ctrl.update(makeFrame(GamepadButtons::View), 148, ctx);
    BOO_CHECK(out.commands.size() == 1 && out.commands[0] == TransportCommand::ToggleFullscreen);
    out = ctrl.update(makeFrame(GamepadButtons::LeftShoulder), 164, ctx);
    BOO_CHECK(out.commands.size() == 1 && out.commands[0] == TransportCommand::PrevAct);
    out = ctrl.update(makeFrame(GamepadButtons::RightShoulder), 180, ctx);
    BOO_CHECK(out.commands.size() == 1 && out.commands[0] == TransportCommand::NextAct);
    out = ctrl.update(makeFrame(GamepadButtons::DpadLeft), 196, ctx);
    BOO_CHECK(out.commands.size() == 1 && out.commands[0] == TransportCommand::SeekBack);
    out = ctrl.update(makeFrame(GamepadButtons::DpadUp), 212, ctx);
    BOO_CHECK(out.commands.size() == 1 && out.commands[0] == TransportCommand::VolumeUp);

    // B priority & one-layer dismissal: comparison -> explore -> fullscreen -> idle.
    ctx.comparisonActive = true;
    ctx.exploreActive = true;
    ctx.fullscreen = true;
    out = ctrl.update(makeFrame(static_cast<uint16_t>(GamepadButtons::B | GamepadButtons::A)), 228, ctx);
    BOO_CHECK(out.commands.size() == 1 && out.commands[0] == TransportCommand::CloseComparison);
    BOO_CHECK(!out.requestExploreExitPreservePause);

    ctx.comparisonActive = false;
    out = ctrl.update(makeFrame(GamepadButtons::B), 244, ctx);
    BOO_CHECK(out.commands.empty() && out.requestExploreExitPreservePause);

    ctx.exploreActive = false;
    out = ctrl.update(makeFrame(GamepadButtons::B), 260, ctx);
    BOO_CHECK(out.commands.size() == 1 && out.commands[0] == TransportCommand::LeaveFullscreen);

    ctx.fullscreen = false;
    out = ctrl.update(makeFrame(GamepadButtons::B), 276, ctx);
    BOO_CHECK(out.commands.empty() && !out.requestExploreExitPreservePause && out.requestExitConfirm);

    // Same-sample mode transition (Y+RB) must consume remaining mode-dependent buttons in BOTH directions!
    ctx.exploreActive = false;
    out = ctrl.update(makeFrame(static_cast<uint16_t>(GamepadButtons::Y | GamepadButtons::RightShoulder)), 284, ctx);
    BOO_CHECK(out.commands.size() == 1 && out.commands[0] == TransportCommand::ToggleExploreMode);

    ctx.exploreActive = true;
    ctx.paused = true;
    out = ctrl.update(makeFrame(static_cast<uint16_t>(GamepadButtons::Y | GamepadButtons::RightShoulder)), 292, ctx);
    BOO_CHECK(out.requestExploreExitPreservePause && out.commands.empty());

    // Mature a 900 ms Menu hold with normal frame cadence (<= 200 ms between samples so sample-gap
    // cancellation cannot interfere!), then verify:
    //  (a) control case: steady windowInputGeneration -> release fires requestRunFilmBenchmark;
    //  (b) generation-bump case: bumping windowInputGeneration right after hold matures cancels dispatch.
    ctx.exploreActive = false;
    ctx.paused = true;
    ctx.windowInputGeneration = 2;
    {
        ViewerGamepadController controlCtrl;
        auto r = controlCtrl.update(makeFrame(GamepadButtons::Menu, 0, 2), 300, ctx);
        BOO_CHECK(!r.requestRunFilmBenchmark);
        for (uint64_t t = 500; t <= 1250; t += 150) {
            r = controlCtrl.update(makeFrame(0, GamepadButtons::Menu, 2), t, ctx);
            BOO_CHECK(!r.requestRunFilmBenchmark);
        }
        auto rel = makeFrame(0, 0, 2);
        rel.buttonsReleased = GamepadButtons::Menu;
        r = controlCtrl.update(rel, 1266, ctx);
        BOO_CHECK(r.requestRunFilmBenchmark && r.benchmarkRequestGeneration == 2u);
    }
    {
        ViewerGamepadController genCtrl;
        auto r = genCtrl.update(makeFrame(GamepadButtons::Menu, 0, 2), 300, ctx);
        BOO_CHECK(!r.requestRunFilmBenchmark);
        for (uint64_t t = 500; t <= 1250; t += 150) {
            r = genCtrl.update(makeFrame(0, GamepadButtons::Menu, 2), t, ctx);
            BOO_CHECK(!r.requestRunFilmBenchmark);
        }
        // Hold is now matured (950 ms >= 900 ms) within normal sample cadence; bump window generation right before release!
        ctx.windowInputGeneration = 3;
        auto rel = makeFrame(0, 0, 2);
        rel.buttonsReleased = GamepadButtons::Menu;
        r = genCtrl.update(rel, 1266, ctx);
        BOO_CHECK(!r.requestRunFilmBenchmark);
    }

    ctx.exploreActive = true;
    ctx.paused = true;
    auto expFrame = makeFrame(static_cast<uint16_t>(GamepadButtons::RightThumb | GamepadButtons::X),
                              GamepadButtons::LeftThumb);
    expFrame.leftY = 0.75f;
    expFrame.rightX = -0.5f;
    expFrame.lift = 0.6f;
    out = ctrl.update(expFrame, 308, ctx);
    BOO_CHECK(out.boostHeld && out.requestResetFov && out.moveForward == 0.75f && out.lookYaw == -0.5f && out.moveUp == 0.6f);
    BOO_CHECK(out.commands.size() == 1 && out.commands[0] == TransportCommand::TogglePracticalLamps);

    // Verify NO button combination ever emits TriggerBenchSweep.
    for (uint16_t bit = 1; bit != 0; bit = static_cast<uint16_t>(bit << 1)) {
        if ((bit & GamepadButtons::SupportedMask) == 0u) continue;
        for (bool exp : {false, true}) {
            ctx.exploreActive = exp;
            auto r = ctrl.update(makeFrame(bit), 400, ctx);
            for (auto c : r.commands) {
                BOO_CHECK(c != TransportCommand::TriggerBenchSweep);
            }
        }
    }
    return true;
}

bool testGamepadDialogNavigationAndCloseSafety() {
    using namespace boo;
    auto reader = std::make_unique<ScriptedGamepadReader>();
    auto* fake = reader.get();
    GamepadSession session(std::move(reader));
    DialogGamepadController dlg;

    // Claim slot 0 cleanly.
    fake->slots[0].connected = true;
    (void)session.poll(0, true);
    fake->slots[0].buttons = GamepadButtons::A;
    (void)session.poll(300, true);
    fake->slots[0].buttons = 0;
    (void)dlg.update(session.poll(316, true), 316, true);

    // Repeat timing: initial step at t=1000, no repeat at t=1349, repeat at t=1350, next at t=1460 (one step, no catch-up burst).
    fake->slots[0].buttons = GamepadButtons::DpadDown;
    auto ev = dlg.update(session.poll(1000, true), 1000, true);
    BOO_CHECK(ev.navY == 1 && !ev.confirm && !ev.back);
    ev = dlg.update(session.poll(1349, true), 1349, true);
    BOO_CHECK(ev.navY == 0);
    ev = dlg.update(session.poll(1350, true), 1350, true);
    BOO_CHECK(ev.navY == 1);
    ev = dlg.update(session.poll(1459, true), 1459, true);
    BOO_CHECK(ev.navY == 0);
    ev = dlg.update(session.poll(2000, true), 2000, true); // Large gap -> still single step + resets nextRepeatMs to 2110.
    BOO_CHECK(ev.navY == 1);
    ev = dlg.update(session.poll(2050, true), 2050, true);
    BOO_CHECK(ev.navY == 0);

    // Neutralize D-pad + opposing stick.
    fake->slots[0].buttons = GamepadButtons::DpadDown;
    fake->slots[0].thumbLY = 30000; // Up opposes Down -> neutralized!
    ev = dlg.update(session.poll(2200, true), 2200, true);
    BOO_CHECK(ev.navY == 0);

    // Navigation step suppresses simultaneous A press!
    fake->slots[0].buttons = 0;
    fake->slots[0].thumbLY = 0;
    (void)dlg.update(session.poll(2250, true), 2250, true);
    fake->slots[0].buttons = static_cast<uint16_t>(GamepadButtons::DpadDown | GamepadButtons::A);
    ev = dlg.update(session.poll(2300, true), 2300, true);
    BOO_CHECK(ev.navY == 1 && !ev.confirm);

    // B held across Progress -> Card (invalidateContext) and Card -> Viewer (invalidateContext), then released:
    // neither second cancel nor viewer Back/fullscreen/Explore fires!
    fake->slots[0].buttons = GamepadButtons::B;
    ev = dlg.update(session.poll(2400, true), 2400, true);
    BOO_CHECK(ev.back); // Cancels Progress.

    // Transition Progress -> Card while B is still held!
    session.invalidateContext();
    dlg.reset();
    ev = dlg.update(session.poll(2416, true), 2416, true);
    BOO_CHECK(!ev.back); // Baseline suppresses still-held B on Card!
    ev = dlg.update(session.poll(2432, true), 2432, true);
    BOO_CHECK(!ev.back);

    // Release B, press B fresh to close Card -> Viewer while holding B across dialog close!
    fake->slots[0].buttons = 0;
    (void)dlg.update(session.poll(2448, true), 2448, true);
    fake->slots[0].buttons = GamepadButtons::B;
    ev = dlg.update(session.poll(2464, true), 2464, true);
    BOO_CHECK(ev.back);

    // Dialog closes and returns ownership to viewer with B still held!
    session.invalidateContext();
    ViewerGamepadController viewer;
    ViewerGamepadContext vctx{};
    vctx.hasFocus = true;
    vctx.fullscreen = true;
    vctx.exploreActive = true;
    vctx.windowInputGeneration = 2;

    auto vout = viewer.update(session.poll(2480, true), 2480, vctx);
    BOO_CHECK(vout.commands.empty() && !vout.requestExploreExitPreservePause);
    // Releasing B in the viewer must NOT fire Back/LeaveFullscreen/ExploreExit.
    fake->slots[0].buttons = 0;
    vout = viewer.update(session.poll(2496, true), 2496, vctx);
    BOO_CHECK(vout.commands.empty() && !vout.requestExploreExitPreservePause);

    // A held across Select -> Progress -> Card cannot activate Card action.
    fake->slots[0].buttons = GamepadButtons::A;
    session.invalidateContext();
    dlg.reset();
    ev = dlg.update(session.poll(2512, true), 2512, true);
    BOO_CHECK(!ev.confirm);
    ev = dlg.update(session.poll(2528, true), 2528, true);
    BOO_CHECK(!ev.confirm);

    // Child modal / picker suspends parent and requires fresh input on return.
    fake->slots[0].buttons = GamepadButtons::Y;
    ev = dlg.update(session.poll(2544, false), 2544, false); // suspended while picker owns focus
    BOO_CHECK(!ev.toggleDetails);
    ev = dlg.update(session.poll(2560, true), 2560, true); // return with Y still held -> baseline suppresses
    BOO_CHECK(!ev.toggleDetails);
    fake->slots[0].buttons = 0;
    (void)dlg.update(session.poll(2576, true), 2576, true);
    fake->slots[0].buttons = GamepadButtons::Y;
    ev = dlg.update(session.poll(2592, true), 2592, true);
    BOO_CHECK(ev.toggleDetails);
    return true;
}

bool testGamepadAtomicNonOverwritingExport() {
    using namespace boo;
    std::error_code ec;
    const auto tmpDir = std::filesystem::temp_directory_path(ec) / L"boo_gamepad_export_test";
    std::filesystem::remove_all(tmpDir, ec);

    ResultCard card{};
    card.title = L"Test Results";
    card.headings = {L"Measurement", L"This run", L"Reference"};
    card.rows.push_back({L"Typical GPU frame (ms)", {{{L"10.0", true}, {L"11.0", true}}}});
    card.note = L"Atomic export check";

    const auto first = writeUniqueResultsFileInDirectory(tmpDir, card, L"en-US", false, ResultsSaveKind::Text, BenchmarkMode::Raster);
    BOO_CHECK(!first.empty() && std::filesystem::is_regular_file(first));

    // Sentinel content to verify second save NEVER overwrites the existing first file!
    {
        std::ofstream sentinel(first, std::ios::binary | std::ios::trunc);
        sentinel << "DO_NOT_OVERWRITE_SENTINEL";
    }

    const auto second = writeUniqueResultsFileInDirectory(tmpDir, card, L"en-US", false, ResultsSaveKind::Text, BenchmarkMode::Raster);
    BOO_CHECK(!second.empty() && second != first && std::filesystem::is_regular_file(second));

    std::ifstream checkFirst(first, std::ios::binary);
    std::string firstBytes((std::istreambuf_iterator<char>(checkFirst)), {});
    BOO_CHECK(firstBytes == "DO_NOT_OVERWRITE_SENTINEL");

    std::filesystem::remove_all(tmpDir, ec);
    return true;
}

bool testGamepadPlaybackSuspendAndLoopPauseSafety() {
    using namespace boo;
    // Drive the actual production pauseTransportForModalOrSuspend / restoreTransportAfterModal
    // helpers (used by main.cpp for SystemSuspend, Exit prompt, and Benchmark modal).

    // 1. Looped playback: Suspend pauses Loop -> Paused; next tickFrame stays Paused (audio stays paused!).
    {
        TimelineClock clock;
        clock.configure(48000, 48000 * 60);
        clock.start(false, /*loopEnabled=*/true);
        BOO_CHECK(clock.state() == TransportState::Loop);
        BOO_CHECK(pauseTransportForModalOrSuspend(clock));
        BOO_CHECK(clock.state() == TransportState::Paused);
        const ClockSnapshot afterSuspend = clock.tickFrame();
        BOO_CHECK(afterSuspend.state == TransportState::Paused);
        BOO_CHECK(!isTransportActivelyPlaying(clock.state()));
    }

    // 2. Looped playback: Controller Exit prompt cancelled pauses Loop -> Paused, then restores Loop!
    {
        TimelineClock clock;
        clock.configure(48000, 48000 * 60);
        clock.start(false, /*loopEnabled=*/true);
        const bool wasPlaying = pauseTransportForModalOrSuspend(clock);
        BOO_CHECK(wasPlaying && clock.state() == TransportState::Paused);
        restoreTransportAfterModal(clock, wasPlaying, /*suspendedDuringModal=*/false);
        BOO_CHECK(clock.state() == TransportState::Loop);
    }

    // 3. Sleep arriving WHILE Exit/Benchmark modal is open MUST suppress playback restoration on Cancel!
    {
        TimelineClock clock;
        clock.configure(48000, 48000 * 60);
        clock.start(false, /*loopEnabled=*/true);
        const bool wasPlaying = pauseTransportForModalOrSuspend(clock);
        BOO_CHECK(wasPlaying && clock.state() == TransportState::Paused);
        restoreTransportAfterModal(clock, wasPlaying, /*suspendedDuringModal=*/true);
        BOO_CHECK(clock.state() == TransportState::Paused);
        BOO_CHECK(!isTransportActivelyPlaying(clock.state()));
    }

    // 4. Non-looped Playing: Exit cancel restores Playing; Suspend pauses to Paused.
    {
        TimelineClock clock;
        clock.configure(48000, 48000 * 60);
        clock.start(false, /*loopEnabled=*/false);
        BOO_CHECK(clock.state() == TransportState::Playing);
        const bool wasPlaying = pauseTransportForModalOrSuspend(clock);
        BOO_CHECK(wasPlaying && clock.state() == TransportState::Paused);
        restoreTransportAfterModal(clock, wasPlaying, /*suspendedDuringModal=*/false);
        BOO_CHECK(clock.state() == TransportState::Playing);
    }

    // 5. Ended state: MUST be preserved across both Suspend/Resume and Exit cancel (never restarts from 0).
    {
        TimelineClock clock;
        clock.configure(48000, 48000 * 10);
        clock.start(false, /*loopEnabled=*/false);
        clock.seekToSample(48000 * 10);
        (void)clock.tickFrame();
        BOO_CHECK(clock.state() == TransportState::Ended);
        const bool wasPlaying = pauseTransportForModalOrSuspend(clock);
        BOO_CHECK(!wasPlaying && clock.state() == TransportState::Ended);
        restoreTransportAfterModal(clock, wasPlaying, /*suspendedDuringModal=*/false);
        BOO_CHECK(clock.state() == TransportState::Ended);
    }

    // 6. Explore ambient audio: stays silent after suspend/resume until explicit user input.
    BOO_CHECK(shouldPlayExploreAmbient(/*exploreActive=*/true, /*heldBySuspend=*/false));
    BOO_CHECK(!shouldPlayExploreAmbient(/*exploreActive=*/true, /*heldBySuspend=*/true));
    BOO_CHECK(!shouldPlayExploreAmbient(/*exploreActive=*/false, /*heldBySuspend=*/false));
    BOO_CHECK(!shouldPlayExploreAmbient(/*exploreActive=*/false, /*heldBySuspend=*/true));
    return true;
}

bool testGamepadHandheldLayoutAndConfirmClamping() {
    using namespace boo;
    // Handheld 1280x720 @ 150% DPI (work area ~1280x660, frame ~48 px -> max client ~612 px)
    // and 1280x800 @ 150% DPI (work area ~1280x740, max client ~692 px), both single-row LTR and wrapped-row RTL.
    for (int maxClientH : {612, 692}) {
        for (int footerH : {64, 118}) { // single-row LTR vs wrapped two-row localized/RTL footer
            const int detailsTopY = 230;
            const int noteAndGapH = 52;
            const int lineGap = 8;
            const int defTableH = 260;
            const int minTableH = 110;
            const int defBodyH = 100;
            const int minBodyH = 55;
            const auto dh = computeExpandedDetailsHeights(
                maxClientH, detailsTopY, noteAndGapH, footerH, lineGap,
                defTableH, minTableH, defBodyH, minBodyH);
            const int totalBottom = detailsTopY + dh.tableHeight + lineGap + dh.bodyHeight + lineGap + noteAndGapH + footerH;
            BOO_CHECK(dh.tableHeight >= 1 && dh.bodyHeight >= 1);
            BOO_CHECK(totalBottom <= maxClientH);
        }
    }

    // Confirm dialog clamping on 720p (1280x660) and 800p (1280x740) when preferred pos is off-screen or oversized.
    {
        const auto c1 = clampDialogToWorkArea(0, 0, 1280, 660, -120, 600, 640, 320);
        BOO_CHECK(c1.x >= 0 && c1.y >= 0 && c1.x + c1.width <= 1280 && c1.y + c1.height <= 660);
        const auto c2 = clampDialogToWorkArea(100, 40, 1380, 780, 1200, 700, 1500, 900);
        BOO_CHECK(c2.x == 100 && c2.y == 40 && c2.width == 1280 && c2.height == 740);
    }
    return true;
}

bool testPsdbForcedStreamRejectionLegacyFallback() {
    using namespace boo;
    // Exercise the real production TrilogyMeshRenderer + M1TaipeiSliceEffect initialization on headless WARP
    // while explicit PSDB mode is active AND every serialized-root CreatePipelineState stream call is
    // forced to fail with E_INVALIDARG, verifying deferred root-signature + independent legacy retry.
    D3D12Context d3d;
    std::string err;
    BOO_CHECK(d3d.initialize(nullptr, 640, 360, /*forceWarp=*/true, /*enableDebugLayer=*/false, &err));

    auto* dev = static_cast<ID3D12Device*>(d3d.deviceRaw());
    BOO_CHECK(dev != nullptr);
    struct OverrideGuard {
        ID3D12Device* d = nullptr;
        void clear() noexcept {
            setExplicitPsdbTestOverride(d, false, false);
            d = nullptr;
        }
        ~OverrideGuard() { clear(); }
    } guard{dev};
    setExplicitPsdbTestOverride(dev, true, true);
    BOO_CHECK(hasActiveExplicitPsdb(dev));

    // 1. Direct helper contract: while explicit PSDB is active and stream rejects, null pRootSignature returns E_INVALIDARG
    //    without silently creating an early root signature.
    {
        D3D12_ROOT_SIGNATURE_DESC rsDesc{};
        Microsoft::WRL::ComPtr<ID3DBlob> rsBlob, rsErr;
        BOO_CHECK(SUCCEEDED(D3D12SerializeRootSignature(&rsDesc, D3D_ROOT_SIGNATURE_VERSION_1, &rsBlob, &rsErr)));
        D3D12_GRAPHICS_PIPELINE_STATE_DESC dummy{};
        Microsoft::WRL::ComPtr<ID3D12PipelineState> pso;
        const HRESULT hr = createGraphicsPipelineStateWithSerializedRootSig(
            dev, &dummy, rsBlob->GetBufferPointer(), rsBlob->GetBufferSize(), IID_PPV_ARGS(&pso));
        BOO_CHECK(FAILED(hr) && pso == nullptr);
    }

    // 2. Direct TrilogyMeshRenderer::initialize() under 100% forced stream rejection: proves Trilogy itself
    //    succeeds via deferred root signature + legacy CreateGraphicsPipelineState (cannot be masked by M1 fallback!).
    {
        TrilogyMeshRenderer trilogy(d3d);
        std::string triErr;
        BOO_CHECK(trilogy.initialize(/*injectMeshFailure=*/false, &triErr, ShowVisualMode::FullFilm360s));
        BOO_CHECK(d3d.waitForGpu("testPsdbForcedStreamRejectionLegacyFallback: trilogy"));
    }

    // 3. End-to-end production M1TaipeiSliceEffect + TrilogyMeshRenderer initialization AND live headless
    //    canvas + present/capture execution under 100% forced stream rejection!
    const auto presets = loadQualityPresets(resolveResourcePath("config/quality_presets.json"));
    QualityPresetSpec liteSpec = findQualityPresetSpec(presets, QualityPresetId::Lite);
    liteSpec.allowDxr = false;
    M1TaipeiSliceEffect fx(
        d3d, liteSpec, /*disableRT=*/true, /*simulateInitFailure=*/false,
        /*disableCUDA=*/true, /*disableTensor=*/true, /*disableCodec=*/true,
        /*enableCodecHijack=*/false, /*trilogy=*/true, /*injectMeshFailure=*/false,
        ShowVisualMode::FullFilm360s);
    const HardwareResult res = fx.probeAndInitialize();
    BOO_CHECK(res.status != BackendStatus::Faulted && res.health != HealthState::Faulted);

    FrameContext fctx{};
    fctx.sampleRate = 48000;
    fctx.samplePosition = 576000;
    fctx.filmTimeSeconds = 12.0;
    fctx.actIndex = 0;
    fctx.actProgress = 0.5f;
    fctx.dtSeconds = 1.0 / 60.0;
    fctx.edition = Edition::Family;
    fctx.qualityPreset = liteSpec.id;
    fctx.showOverlay = true;
    std::vector<uint8_t> canvasRgba;
    uint32_t cw = 0, ch = 0;
    std::string renderErr;
    const bool canvasOk = fx.renderHeadlessCanvasForTest(fctx, canvasRgba, cw, ch, &renderErr);
    if (!canvasOk) std::cerr << "  renderHeadlessCanvasForTest failed: " << renderErr << "\n";
    BOO_CHECK(canvasOk);
    BOO_CHECK(cw == liteSpec.renderWidth && ch == liteSpec.renderHeight && canvasRgba.size() == size_t(cw) * ch * 4u);

    HudTelemetrySnapshot hud{};
    hud.canvasWidth = liteSpec.renderWidth;
    hud.canvasHeight = liteSpec.renderHeight;
    hud.preset = liteSpec.id;
    hud.durationSeconds = 360.0;
    std::vector<uint8_t> presentedRgba;
    // Clean capture present (psoCaptureClean via the legacy fallback). Assert psoCaptureClean was actually
    // created via the legacy fallback path so showOverlay=false cannot silently fall back to psoCapture.
    // The full-HUD direct capture shader (psoCapture / m1_present_hud.cso) still triggers a d3d10warp heap
    // fault inside ExecuteCommandLists on headless WARP even with the unused hudCache draw removed and PSDB
    // override OFF; hardware tests cover it.
    BOO_CHECK(fx.hasCleanCapturePipelineForTest());
    fctx.showOverlay = false;
    BOO_CHECK(fx.renderHeadlessPresentedFrameForTest(fctx, hud, 640, 360, presentedRgba, &renderErr));
    BOO_CHECK(presentedRgba.size() == 640u * 360u * 4u);
    bool hasNonZeroRgb = false;
    for (size_t i = 0; i + 3 < presentedRgba.size(); i += 4) {
        if (presentedRgba[i] != 0 || presentedRgba[i + 1] != 0 || presentedRgba[i + 2] != 0) {
            hasNonZeroRgb = true;
            break;
        }
    }
    BOO_CHECK(hasNonZeroRgb);

    fx.shutdown();
    (void)d3d.waitForGpu("testPsdbForcedStreamRejectionLegacyFallback: m1");
    guard.clear();
    d3d.shutdown();
    return true;
}

bool testPresetBannerTimer() {
    boo::PresetBannerTimer timer{};
    BOO_CHECK(timer.alpha(10.0) == 0.0f);

    // Arm on Q press: hold starts on the first displayable frame (t = 12.0s).
    timer.arm();
    BOO_CHECK(timer.alpha(12.0) == 1.0f);
    BOO_CHECK(timer.alpha(15.49) == 1.0f); // full opacity through 3.5 s hold
    const float midFade = timer.alpha(15.75);
    BOO_CHECK(midFade > 0.45f && midFade < 0.55f); // halfway through 0.5 s fade
    BOO_CHECK(timer.alpha(16.0) == 0.0f);          // expired cleanly at 4.0 s
    BOO_CHECK(timer.alpha(20.0) == 0.0f);

    // Second Q press restarts the full 3.5 s hold immediately.
    timer.arm();
    BOO_CHECK(timer.alpha(20.5) == 1.0f);
    BOO_CHECK(timer.alpha(23.99) == 1.0f);
    BOO_CHECK(timer.alpha(24.50) == 0.0f);
    return true;
}

bool testCrc32Ieee() {
    auto referenceCrc32 = [](const uint8_t* data, size_t len) -> uint32_t {
        uint32_t crc = 0xFFFFFFFFu;
        for (size_t i = 0; i < len; ++i) {
            crc ^= data[i];
            for (int b = 0; b < 8; ++b) {
                crc = (crc & 1u) ? ((crc >> 1u) ^ 0xEDB88320u) : (crc >> 1u);
            }
        }
        return crc ^ 0xFFFFFFFFu;
    };

    BOO_CHECK(boo::computeCrc32Ieee(nullptr, 0) == 0x00000000u);
    const char* checkVec = "123456789";
    BOO_CHECK(boo::computeCrc32Ieee(reinterpret_cast<const uint8_t*>(checkVec), 9) == 0xCBF43926u);

    std::vector<uint8_t> buf(4105u);
    uint32_t rng = 0x13579BDFu;
    for (uint8_t& b : buf) {
        rng = rng * 1664525u + 1013904223u;
        b = static_cast<uint8_t>(rng >> 24u);
    }
    for (size_t len = 0; len <= 33; ++len) {
        BOO_CHECK(boo::computeCrc32Ieee(buf.data(), len) == referenceCrc32(buf.data(), len));
    }
    for (size_t off = 0; off < 8; ++off) {
        const size_t len = 4096u - off;
        BOO_CHECK(boo::computeCrc32Ieee(buf.data() + off, len) == referenceCrc32(buf.data() + off, len));
    }
    return true;
}

bool testQualityPresetShaderContract() {
    using boo::QualityPresetId;
    static_assert(static_cast<uint32_t>(QualityPresetId::Safe) == 0u);
    static_assert(static_cast<uint32_t>(QualityPresetId::Balanced) == 1u);
    static_assert(static_cast<uint32_t>(QualityPresetId::Showcase) == 2u);
    static_assert(static_cast<uint32_t>(QualityPresetId::Experimental4K) == 3u);
    static_assert(static_cast<uint32_t>(QualityPresetId::Lite) == 4u);

    const auto shaderPath = boo::resolveResourcePath("assets/shaders/m1_taipei_slice.hlsl");
    std::ifstream in(shaderPath, std::ios::binary);
    BOO_CHECK(in.good());
    const std::string src((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
    BOO_CHECK(src.find("const float3 edge   = presetId == 3u ? colAmber : colJade;") != std::string::npos);
    BOO_CHECK(src.find("if (presetId == 0u)      nameMask = sampleWord4(px, p1, sc1, 83u, 65u, 70u, 69u);") != std::string::npos);
    BOO_CHECK(src.find("else if (presetId == 1u) nameMask = sampleWord8(px, p1, sc1, 66u, 65u, 76u, 65u, 78u, 67u, 69u, 68u);") != std::string::npos);
    BOO_CHECK(src.find("else if (presetId == 2u) nameMask = sampleWord8(px, p1, sc1, 83u, 72u, 79u, 87u, 67u, 65u, 83u, 69u);") != std::string::npos);
    BOO_CHECK(src.find("else if (presetId == 3u) nameMask = sampleWord8(px, p1, sc1, 52u, 75u, 32u, 85u, 76u, 84u, 82u, 65u);") != std::string::npos);
    BOO_CHECK(src.find("else                     nameMask = sampleWord4(px, p1, sc1, 76u, 73u, 84u, 69u);") != std::string::npos);
    // Bit 25 carries non-fallback CPU director so it cannot collide with bit 20 (BOO_HAS_DLSS).
    BOO_CHECK(src.find("(gHudFlags & (1u << 25u)) != 0u;") != std::string::npos);
    return true;
}

bool testUnicodeDropExtensionCheck() {
    const std::filesystem::path cjkAudio(L"C:\\\u53f0\u5317\\\u862d\u82b1\\\u97f3\u8ecc.MP3");
    const std::filesystem::path cjkVideo(L"D:\\\u6771\u4eac\\\u6620\u50cf\\\u30c6\u30b9\u30c8.Mp4");
    const std::filesystem::path nonAsciiExt(L"C:\\test\\clip.\u97f3\u697d");
    const std::filesystem::path noExt(L"C:\\\u53f0\u5317\\README");

    BOO_CHECK(boo::lowercaseAsciiExtension(cjkAudio) == L".mp3");
    BOO_CHECK(boo::isAudioFileExtension(cjkAudio));
    BOO_CHECK(!boo::isVideoFileExtension(cjkAudio));

    BOO_CHECK(boo::lowercaseAsciiExtension(cjkVideo) == L".mp4");
    BOO_CHECK(boo::isVideoFileExtension(cjkVideo));
    BOO_CHECK(!boo::isAudioFileExtension(cjkVideo));

    BOO_CHECK(!boo::isAudioFileExtension(nonAsciiExt));
    BOO_CHECK(!boo::isVideoFileExtension(nonAsciiExt));
    BOO_CHECK(!boo::isAudioFileExtension(noExt));
    BOO_CHECK(!boo::isVideoFileExtension(noExt));
    return true;
}

} // namespace
