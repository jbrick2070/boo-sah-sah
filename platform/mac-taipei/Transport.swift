import AVFoundation
import Foundation

enum FilmEdition: String, Equatable {
    case family
    case midnight

    init?(cliValue: String) {
        switch cliValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "family":
            self = .family
        case "midnight":
            self = .midnight
        default:
            return nil
        }
    }

    var displayName: String {
        switch self {
        case .family:
            return "Family"
        case .midnight:
            return "Midnight"
        }
    }
}

protocol AudioPlayhead: AnyObject {
    var currentTime: TimeInterval { get set }
    var duration: TimeInterval { get }
    var isPlaying: Bool { get }
    @discardableResult func play() -> Bool
    func pause()
    @discardableResult func prepareToPlay() -> Bool
}

extension AVAudioPlayer: AudioPlayhead {}

final class SimulatedAudioPlayhead: AudioPlayhead {
    var currentTime: TimeInterval
    let duration: TimeInterval
    private(set) var isPlaying: Bool

    init(duration: TimeInterval, initialTime: TimeInterval = 0, isPlaying: Bool = true) {
        self.duration = max(0, duration)
        self.currentTime = min(self.duration, max(0, initialTime))
        self.isPlaying = isPlaying
    }

    @discardableResult
    func play() -> Bool {
        isPlaying = true
        return true
    }

    func pause() {
        isPlaying = false
    }

    @discardableResult
    func prepareToPlay() -> Bool {
        true
    }

    func advance(by deltaSeconds: TimeInterval) {
        guard isPlaying, deltaSeconds > 0 else { return }
        currentTime = min(duration, currentTime + deltaSeconds)
    }
}

final class FilmTransportClock {
    let playhead: AudioPlayhead
    let sampleRate: Int32
    let durationSamples: Int64
    let durationSeconds: Double

    init(playhead: AudioPlayhead, sampleRate: Int32, durationSamples: Int64) {
        self.playhead = playhead
        self.sampleRate = sampleRate > 0 ? sampleRate : Int32(TaipeiSampleRate)
        self.durationSamples = durationSamples > 0
            ? durationSamples
            : Int64(360) * Int64(self.sampleRate)
        self.durationSeconds = Double(self.durationSamples) / Double(self.sampleRate)
    }

    var isPlaying: Bool { playhead.isPlaying }
    var isPaused: Bool { !playhead.isPlaying }

    /// Master film time read directly from the audio playhead, clamped to 0...durationSeconds.
    var currentSeconds: Double {
        let t = playhead.currentTime
        guard t.isFinite else { return 0.0 }
        return min(durationSeconds, max(0.0, t))
    }

    var currentSample: Int64 {
        let raw = Int64((currentSeconds * Double(sampleRate)).rounded(.down))
        return min(durationSamples, max(0, raw))
    }

    @discardableResult
    func togglePlayPause() -> Bool {
        if playhead.isPlaying {
            playhead.pause()
        } else {
            playhead.prepareToPlay()
            _ = playhead.play()
        }
        return playhead.isPlaying
    }

    func pause() {
        if playhead.isPlaying {
            playhead.pause()
        }
    }

    @discardableResult
    func resume() -> Bool {
        if !playhead.isPlaying {
            playhead.prepareToPlay()
            return playhead.play()
        }
        return true
    }

    @discardableResult
    func seek(to targetSeconds: Double) -> Double {
        let finiteTarget = targetSeconds.isFinite ? targetSeconds : 0.0
        let clamped = min(durationSeconds, max(0.0, finiteTarget))
        let wasPlaying = playhead.isPlaying
        if wasPlaying {
            playhead.pause()
        }
        // Keep AVAudioPlayer within its valid seekable range while preserving exact 0..360 clamp.
        if playhead is AVAudioPlayer, playhead.duration > 0, clamped >= playhead.duration {
            playhead.currentTime = max(0.0, playhead.duration - (1.0 / Double(sampleRate)))
        } else {
            playhead.currentTime = clamped
        }
        playhead.prepareToPlay()
        if wasPlaying {
            _ = playhead.play()
        }
        return currentSeconds
    }

    @discardableResult
    func seek(by deltaSeconds: Double) -> Double {
        seek(to: currentSeconds + deltaSeconds)
    }

    /// Jumps to the start of 1-based scene N (1...sceneCount) from the loaded cue timeline.
    @discardableResult
    func jumpToScene(_ oneBasedIndex: Int) -> Double? {
        let count = Int(boo_timeline_scene_count())
        guard oneBasedIndex >= 1, oneBasedIndex <= count else { return nil }
        let scene = boo_timeline_scene(Int32(oneBasedIndex - 1))
        let startSeconds = Double(scene.start_sample) / Double(sampleRate)
        return seek(to: startSeconds)
    }
}

func runTransportSelfTest() throws {
    let info = boo_timeline_info()
    let sampleRate = info.sample_rate > 0 ? info.sample_rate : Int32(TaipeiSampleRate)
    let durationSamples = info.duration_samples > 0
        ? info.duration_samples
        : Int64(360) * Int64(sampleRate)
    let durationSeconds = Double(durationSamples) / Double(sampleRate)

    let playhead = SimulatedAudioPlayhead(duration: durationSeconds, initialTime: 10.0, isPlaying: true)
    let clock = FilmTransportClock(playhead: playhead, sampleRate: sampleRate, durationSamples: durationSamples)

    var allPassed = true
    func record(_ name: String, _ passed: Bool, _ detail: String) {
        print("\(passed ? "PASS" : "FAIL") | \(name) | \(detail)")
        if !passed { allPassed = false }
    }

    // 1. seek(+5) from 10.0s -> 15.0s while playing
    let afterPlus5 = clock.seek(by: 5.0)
    let okPlus5 = abs(afterPlus5 - 15.0) < 1e-6
        && abs(playhead.currentTime - 15.0) < 1e-6
        && clock.isPlaying
    record("seek(+5)", okPlus5, String(format: "t=%.2fs playhead=%.2fs playing=%@",
                                       afterPlus5, playhead.currentTime, clock.isPlaying ? "true" : "false"))

    // 2. seek(-30 clamped) from 15.0s -> 0.0s
    let afterMinus30 = clock.seek(by: -30.0)
    let okMinus30 = abs(afterMinus30 - 0.0) < 1e-6
        && abs(playhead.currentTime - 0.0) < 1e-6
        && clock.isPlaying
    record("seek(-30 clamped)", okMinus30, String(format: "t=%.2fs playhead=%.2fs playing=%@",
                                                  afterMinus30, playhead.currentTime, clock.isPlaying ? "true" : "false"))

    // 3. seek(+400 clamped) -> 360.0s upper bound
    let afterUpper = clock.seek(by: 400.0)
    let okUpper = abs(afterUpper - durationSeconds) < 1e-6
        && abs(playhead.currentTime - durationSeconds) < 1e-6
        && clock.isPlaying
    record("seek(+400 clamped)", okUpper, String(format: "t=%.2fs playhead=%.2fs max=%.2fs",
                                                 afterUpper, playhead.currentTime, durationSeconds))

    // 4. jump(5) -> scene 5 start in film_360s.json (particle_mutiny @ 195.0s)
    let scene5 = boo_timeline_scene(4)
    let expectedScene5 = Double(scene5.start_sample) / Double(sampleRate)
    let scene5Id = scene5.id.map { String(cString: $0) } ?? ""
    let afterJump5 = clock.jumpToScene(5)
    let resolvedIdx = boo_timeline_scene_at(clock.currentSample)
    let okJump5 = afterJump5 != nil
        && abs((afterJump5 ?? -1) - expectedScene5) < 1e-6
        && abs(playhead.currentTime - expectedScene5) < 1e-6
        && resolvedIdx == 4
    record("jump(5)", okJump5, String(format: "t=%.2fs expected=%.2fs scene=%@ idx=%d",
                                      afterJump5 ?? -1, expectedScene5, scene5Id, resolvedIdx + 1))

    // 5. pause/resume: audio playhead holds while paused, seeks cleanly while paused, advances on resume
    let pausedNow = !clock.togglePlayPause()
    playhead.advance(by: 3.0)
    let heldSeconds = clock.currentSeconds
    let seekWhilePaused = clock.seek(by: 5.0)
    let stillPaused = clock.isPaused
    let resumedNow = clock.togglePlayPause()
    playhead.advance(by: 2.5)
    let afterResumeSeconds = clock.currentSeconds
    let okPauseResume = pausedNow
        && abs(heldSeconds - expectedScene5) < 1e-6
        && abs(seekWhilePaused - (expectedScene5 + 5.0)) < 1e-6
        && stillPaused
        && resumedNow
        && abs(afterResumeSeconds - (expectedScene5 + 7.5)) < 1e-6
    record("pause/resume", okPauseResume, String(
        format: "held=%.2fs paused_seek=%.2fs resumed=%.2fs playing=%@",
        heldSeconds, seekWhilePaused, afterResumeSeconds, clock.isPlaying ? "true" : "false"))

    if allPassed {
        print("TRANSPORT OK")
    } else {
        throw PreviewError("TRANSPORT FAIL")
    }
}
