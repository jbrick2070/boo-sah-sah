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

    var scoreFileName: String {
        "TaipeiScore-\(rawValue).wav"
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
        if currentTime >= duration {
            isPlaying = false
        }
    }
}

private final class AudioPlayerDelegateBridge: NSObject, AVAudioPlayerDelegate {
    weak var owner: FilmTransportClock?

    init(owner: FilmTransportClock) {
        self.owner = owner
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        owner?.handleAudioPlayerDidFinish(player, successfully: flag)
    }
}

final class FilmTransportClock {
    private(set) var playhead: AudioPlayhead
    let sampleRate: Int32
    let durationSamples: Int64
    let durationSeconds: Double
    private var reachedEnd = false
    private var lastJumpSample: Int64?
    private var playbackDesired = false
    // Last position seen while audibly playing, used to tell a natural end from an interruption.
    private var lastSeenSeconds = 0.0
    private var lastSeenUptime = 0.0
    // Drawing may stop while the window is hidden, so keep the position fresh without it.
    private var positionTimer: Timer?
    private var playerDelegate: AudioPlayerDelegateBridge?
    /// Set by the live player only: gates and reports drive the clock with no picture to keep on screen.
    var keepsDisplayAwake = false
    private var displayActivity: NSObjectProtocol?

    init(playhead: AudioPlayhead, sampleRate: Int32, durationSamples: Int64) {
        self.playhead = playhead
        self.sampleRate = sampleRate > 0 ? sampleRate : Int32(TaipeiSampleRate)
        self.durationSamples = durationSamples > 0
            ? durationSamples
            : Int64(360) * Int64(self.sampleRate)
        self.durationSeconds = Double(self.durationSamples) / Double(self.sampleRate)
        self.playbackDesired = playhead.isPlaying
        let eps = 0.5 / Double(self.sampleRate)
        self.reachedEnd = !playhead.isPlaying && self.durationSeconds > 0 && playhead.currentTime >= self.durationSeconds - eps
        attachDelegateIfNeeded(for: playhead)
        if playhead.isPlaying { notePosition() }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.syncEndStateIfNeeded()
            self?.updateDisplayWake()
        }
        RunLoop.main.add(timer, forMode: .common)
        positionTimer = timer
    }

    deinit {
        positionTimer?.invalidate()
        detachDelegateIfNeeded(from: playhead)
        if let displayActivity { ProcessInfo.processInfo.endActivity(displayActivity) }
    }

    /// The display idle timer must not blank a playing film. This follows the audio itself, so every way of
    /// starting or stopping is covered and one activity is never begun or ended twice.
    private func updateDisplayWake() {
        let wanted = keepsDisplayAwake && playhead.isPlaying
        if wanted, displayActivity == nil {
            displayActivity = ProcessInfo.processInfo.beginActivity(
                options: [.idleDisplaySleepDisabled, .idleSystemSleepDisabled], reason: "Film playback")
        } else if !wanted, let activity = displayActivity {
            ProcessInfo.processInfo.endActivity(activity)
            displayActivity = nil
        }
    }

    private func attachDelegateIfNeeded(for target: AudioPlayhead) {
        guard let player = target as? AVAudioPlayer else { return }
        let bridge = playerDelegate ?? AudioPlayerDelegateBridge(owner: self)
        playerDelegate = bridge
        player.delegate = bridge
    }

    private func detachDelegateIfNeeded(from target: AudioPlayhead) {
        guard let player = target as? AVAudioPlayer,
              let bridge = playerDelegate,
              player.delegate === bridge else { return }
        player.delegate = nil
    }

    fileprivate func handleAudioPlayerDidFinish(_ player: AVAudioPlayer, successfully flag: Bool) {
        guard let currentPlayer = playhead as? AVAudioPlayer, currentPlayer === player else { return }
        playbackDesired = false
        if flag {
            reachedEnd = true
        }
    }

    private func notePosition() {
        lastSeenSeconds = playhead.currentTime
        lastSeenUptime = ProcessInfo.processInfo.systemUptime
    }

    /// Within half a sample of the end counts as the end.
    private var endThreshold: Double { max(0.0, durationSeconds - 0.5 / Double(sampleRate)) }

    private func syncEndStateIfNeeded() {
        if playhead.isPlaying {
            notePosition()
            return
        }
        guard playbackDesired else { return }
        playbackDesired = false
        // AVAudioPlayer rewinds to 0 when it finishes, often before it reports the end. The last position seen,
        // carried forward, then tells the end from any other stop. Any other stop can read a few ms early.
        let now = playhead.currentTime
        let projected = lastSeenSeconds + (ProcessInfo.processInfo.systemUptime - lastSeenUptime)
        if now >= endThreshold || (now < 0.05 && projected >= durationSeconds - 0.5) {
            reachedEnd = true
        } else if now < lastSeenSeconds {
            // Stopped by something else (output device change, interruption): stay paused where it was.
            playhead.currentTime = lastSeenSeconds
        }
    }

    var isAtEnd: Bool {
        syncEndStateIfNeeded()
        if reachedEnd { return true }
        return !playhead.isPlaying && durationSeconds > 0 && playhead.currentTime >= endThreshold
    }

    var isPlaying: Bool {
        syncEndStateIfNeeded()
        return playhead.isPlaying
    }

    var isPaused: Bool { !isPlaying }

    /// Master film time read directly from the audio playhead, clamped to 0...durationSeconds.
    var currentSeconds: Double {
        syncEndStateIfNeeded()
        if reachedEnd { return durationSeconds }
        let t = playhead.currentTime
        guard t.isFinite else { return 0.0 }
        return min(durationSeconds, max(0.0, t))
    }

    var currentSample: Int64 {
        let raw = Int64((currentSeconds * Double(sampleRate)).rounded())
        return min(durationSamples, max(0, raw))
    }

    @discardableResult
    func togglePlayPause() -> Bool {
        syncEndStateIfNeeded()
        if playhead.isPlaying {
            playbackDesired = false
            playhead.pause()
            return false
        }
        return resume()
    }

    func pause() {
        syncEndStateIfNeeded()
        playbackDesired = false
        if playhead.isPlaying {
            playhead.pause()
        }
        updateDisplayWake() // At once: a quit or a render failure does not wait for the timer.
    }

    @discardableResult
    func resume() -> Bool {
        syncEndStateIfNeeded()
        if playhead.isPlaying {
            playbackDesired = true
            return true
        }
        if isAtEnd {
            reachedEnd = false
            lastJumpSample = nil
            playhead.currentTime = 0.0
        }
        playhead.prepareToPlay()
        let started = playhead.play()
        playbackDesired = started
        if started { notePosition() }
        return started
    }

    @discardableResult
    func seek(to targetSeconds: Double) -> Double {
        syncEndStateIfNeeded()
        lastJumpSample = nil
        let finiteTarget = targetSeconds.isFinite ? targetSeconds : 0.0
        let clamped = min(durationSeconds, max(0.0, finiteTarget))
        let wasPlaying = playhead.isPlaying
        if wasPlaying {
            playbackDesired = false
            playhead.pause()
        }
        if durationSeconds > 0 && clamped >= endThreshold {
            // Film plays once and stops at the end on its last frame (no loop wrap).
            reachedEnd = true
            playbackDesired = false
            if playhead is AVAudioPlayer, playhead.duration > 0 {
                playhead.currentTime = max(0.0, playhead.duration - (1.0 / Double(sampleRate)))
            } else {
                playhead.currentTime = durationSeconds
            }
            playhead.prepareToPlay()
            return durationSeconds
        }
        reachedEnd = false
        playhead.currentTime = clamped
        playhead.prepareToPlay()
        if wasPlaying {
            playbackDesired = playhead.play()
            if playbackDesired { notePosition() }
        } else {
            playbackDesired = false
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
        let position = seek(to: startSeconds)
        lastJumpSample = scene.start_sample
        return position
    }

    /// Start of the next (+1) or previous (-1) act, wrapping at both ends.
    @discardableResult
    func jumpAct(_ direction: Int) -> Double? {
        let count = Int(boo_timeline_scene_count())
        guard count > 0 else { return nil }
        var sample = currentSample
        // A player can report a hair before the boundary it was just sent to.
        if let lastJumpSample, sample < lastJumpSample, lastJumpSample - sample <= Int64(sampleRate) / 100 {
            sample = lastJumpSample
        }
        let found = Int(boo_timeline_scene_at(sample))
        let current = found < 0 ? count - 1 : min(found, count - 1)
        let target = (current + (direction < 0 ? count - 1 : 1)) % count
        return jumpToScene(target + 1)
    }

    /// Back to the start; a finished film plays again.
    func restart() {
        let wasAtEnd = isAtEnd
        seek(to: 0)
        if wasAtEnd { resume() }
    }

    /// One 60 Hz frame while paused, never onto the very end.
    @discardableResult
    func stepFrame(_ direction: Int) -> Bool {
        guard !isPlaying else { return false }
        let frame = Int64(sampleRate) / 60
        let current = currentSample
        let target = direction < 0 ? max(0, current - frame) : min(current + frame, durationSamples - frame)
        guard direction < 0 ? target < current : target > current else { return false }
        seek(to: Double(target) / Double(sampleRate))
        return true
    }

    /// Swaps the active audio playhead (e.g. Family <-> Midnight score) at the same film time,
    /// preserving play/pause state and end-of-film stop semantics.
    func replacePlayhead(_ newPlayhead: AudioPlayhead) {
        syncEndStateIfNeeded()
        let wasPlaying = playhead.isPlaying
        let wasAtEnd = isAtEnd
        let savedSeconds = currentSeconds

        detachDelegateIfNeeded(from: playhead)
        if let oldPlayer = playhead as? AVAudioPlayer {
            oldPlayer.stop()
        } else {
            playhead.pause()
        }
        playbackDesired = false

        playhead = newPlayhead
        attachDelegateIfNeeded(for: newPlayhead)

        if wasAtEnd {
            reachedEnd = true
            playbackDesired = false
            if newPlayhead is AVAudioPlayer, newPlayhead.duration > 0 {
                newPlayhead.currentTime = max(0.0, newPlayhead.duration - (1.0 / Double(sampleRate)))
            } else {
                newPlayhead.currentTime = durationSeconds
            }
            newPlayhead.prepareToPlay()
        } else {
            reachedEnd = false
            newPlayhead.currentTime = savedSeconds
            newPlayhead.prepareToPlay()
            if wasPlaying {
                playbackDesired = newPlayhead.play()
                if playbackDesired { notePosition() }
            } else {
                playbackDesired = false
            }
        }
    }
}

private func writeSilentPcm16StereoWav(to url: URL, sampleRate: Int, durationSeconds: Int) throws {
    let channels = 2
    let bitsPerSample = 16
    let bytesPerFrame = channels * (bitsPerSample / 8)
    let frameCount = sampleRate * durationSeconds
    let dataSize = frameCount * bytesPerFrame
    let riffSize = 36 + dataSize

    var data = Data()
    data.reserveCapacity(44 + dataSize)
    func appendASCII(_ s: String) { data.append(contentsOf: s.utf8) }
    func appendU32(_ v: UInt32) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
    func appendU16(_ v: UInt16) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    appendASCII("RIFF")
    appendU32(UInt32(riffSize))
    appendASCII("WAVE")
    appendASCII("fmt ")
    appendU32(16)
    appendU16(1) // PCM
    appendU16(UInt16(channels))
    appendU32(UInt32(sampleRate))
    appendU32(UInt32(sampleRate * bytesPerFrame))
    appendU16(UInt16(bytesPerFrame))
    appendU16(UInt16(bitsPerSample))
    appendASCII("data")
    appendU32(UInt32(dataSize))
    data.append(Data(count: dataSize))
    try data.write(to: url)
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

    // 3. seek(+400 clamped) -> 360.0s upper bound and stops at end (does not wrap)
    let afterUpper = clock.seek(by: 400.0)
    let okUpper = abs(afterUpper - durationSeconds) < 1e-6
        && abs(playhead.currentTime - durationSeconds) < 1e-6
        && clock.isPaused
        && clock.isAtEnd
    record("seek(+400 clamped)", okUpper, String(format: "t=%.2fs playhead=%.2fs max=%.2fs paused=%@",
                                                 afterUpper, playhead.currentTime, durationSeconds,
                                                 clock.isPaused ? "true" : "false"))

    // 3b. Space (togglePlayPause) after end restarts from 0.0s
    let restartedFromEnd = clock.togglePlayPause()
    let afterRestart = clock.currentSeconds
    let okRestartFromEnd = restartedFromEnd
        && clock.isPlaying
        && abs(afterRestart - 0.0) < 1e-6
        && abs(playhead.currentTime - 0.0) < 1e-6
    record("space after end", okRestartFromEnd, String(format: "t=%.2fs playhead=%.2fs playing=%@",
                                                       afterRestart, playhead.currentTime,
                                                       clock.isPlaying ? "true" : "false"))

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

    // 5b. A stop the app did not ask for (device change, interruption) keeps the position, also just before the end
    // and also if the player then reads 0 or a little less. A rewind to 0 just before the end is how it finishes.
    for (stop, reads, ends) in [(180.0, 180.0, false), (180.0, 0, false),
                                (359.75, 359.75, false), (359.75, 359.74, false), (359.975, 359.975, false),
                                (359.75, 0, true)] {
        let interruptedHead = SimulatedAudioPlayhead(duration: durationSeconds)
        let interruptedClock = FilmTransportClock(playhead: interruptedHead,
                                                  sampleRate: sampleRate,
                                                  durationSamples: Int64(durationSeconds) * Int64(sampleRate))
        _ = interruptedClock.resume()
        interruptedHead.advance(by: stop)
        _ = interruptedClock.currentSeconds
        interruptedHead.pause()
        interruptedHead.currentTime = reads
        let heldAt = interruptedClock.currentSeconds
        let okInterrupted = abs(heldAt - (ends ? durationSeconds : stop)) < 1e-6 && interruptedClock.isPaused
            && interruptedClock.isAtEnd == ends
        let resumedOk = interruptedClock.togglePlayPause()
            && abs(interruptedClock.currentSeconds - (ends ? 0 : stop)) < 1e-6
        record("interrupted at \(stop) s, player reads \(reads)", okInterrupted && resumedOk, String(
            format: "held=%.2fs ok=%@ resumed=%@", heldAt,
            okInterrupted ? "true" : "false", resumedOk ? "true" : "false"))
    }
    // Started at 0 and never looked at again: a player that reads 0 after the film's length has finished, and one
    // that reads 0 long before that was stopped.
    for (length, ends) in [(0.7, true), (60.0, false)] {
        let unseenHead = SimulatedAudioPlayhead(duration: length)
        let unseenClock = FilmTransportClock(playhead: unseenHead, sampleRate: sampleRate,
                                             durationSamples: Int64(length * Double(sampleRate)))
        _ = unseenClock.resume()
        Thread.sleep(forTimeInterval: 0.3) // The last half second counts as the end.
        unseenHead.pause()
        unseenHead.currentTime = 0
        record("reads 0 unseen, \(length) s long", unseenClock.isAtEnd == ends,
               String(format: "t=%.2fs", unseenClock.currentSeconds))
    }

    // 5c. Acts wrap in both directions, restart and paused frame steps.
    let actHead = SimulatedAudioPlayhead(duration: durationSeconds, initialTime: 10.0)
    let actClock = FilmTransportClock(playhead: actHead, sampleRate: sampleRate, durationSamples: durationSamples)
    let sceneCount = Int(boo_timeline_scene_count())
    let starts = (0..<sceneCount).map { Double(boo_timeline_scene(Int32($0)).start_sample) / Double(sampleRate) }
    var forward: [Double] = []
    for _ in 0..<sceneCount { forward.append(actClock.jumpAct(1) ?? -1) }
    let back = actClock.jumpAct(-1) ?? -1
    record("next/previous act", forward == Array(starts.dropFirst()) + [starts[0]] && back == starts[sceneCount - 1],
           String(format: "%d acts, previous from act 1 = %.0fs", sceneCount, back))
    let stepWhilePlaying = actClock.stepFrame(1)
    let backWhilePlaying = actClock.stepFrame(-1)
    record("refuse steps while playing", !stepWhilePlaying && !backWhilePlaying && actClock.isPlaying
        && actClock.currentSeconds == back, "sample \(actClock.currentSample)")
    actClock.pause()
    let before = actClock.currentSeconds
    let stepped = actClock.stepFrame(1)
    let afterStep = actClock.currentSeconds
    actClock.stepFrame(-1)
    record("frame step", stepped && abs(afterStep - before - 1.0 / 60.0) < 1e-6
        && abs(actClock.currentSeconds - before) < 1e-6 && actClock.isPaused,
           String(format: "%.4f > %.4f > %.4f", before, afterStep, actClock.currentSeconds))
    actClock.seek(to: 44.995)
    let nearNext = actClock.jumpAct(1)
    // Simulate the playhead reporting an early position without another seek.
    let early = 45 - 400 / Double(sampleRate)
    actHead.currentTime = early
    let afterJump = actClock.jumpAct(1)
    actClock.seek(to: 44.995)
    let nearPrevious = actClock.jumpAct(-1)
    record("paused act boundary", nearNext == 45 && nearPrevious == starts[sceneCount - 1] && afterJump == 100 && actClock.isPaused,
           "next \(nearNext ?? -1), previous \(nearPrevious ?? -1), next after jump \(afterJump ?? -1)")
    actClock.jumpToScene(2)
    actClock.seek(to: early)
    record("seek clears act jump", actClock.jumpAct(1) == 45, "sample \(actClock.currentSample)")
    actClock.seek(to: 99.995)
    record("previous just before act 3", actClock.jumpAct(-1) == 0, "sample \(actClock.currentSample)")
    actClock.seek(to: 0)
    record("frame step before start", !actClock.stepFrame(-1) && actClock.currentSample == 0,
           "sample \(actClock.currentSample)")
    // Forward and back over many frames lands on the sample it left.
    actClock.seek(to: 256.05)
    let stepStart = actClock.currentSample
    var exact = stepStart == 12_290_400
    for n in 1...600 {
        actClock.stepFrame(1)
        exact = exact && actClock.currentSample == stepStart + Int64(n) * 800
    }
    for _ in 1...600 { actClock.stepFrame(-1) }
    record("600 frame steps and back", exact && actClock.currentSample == stepStart, "sample \(actClock.currentSample)")
    let frame = Int64(sampleRate) / 60
    actClock.seek(to: Double(durationSamples - 2 * frame) / Double(sampleRate))
    record("step onto last frame", actClock.stepFrame(1) && actClock.currentSample == durationSamples - frame
        && !actClock.isAtEnd, "sample \(actClock.currentSample)")
    for position in [Double(durationSamples - frame) / Double(sampleRate), durationSeconds - 0.001, durationSeconds] {
        actClock.seek(to: position)
        let sample = actClock.currentSample
        let moved = actClock.stepFrame(1)
        let unchanged = actClock.currentSample == sample && actClock.isAtEnd == (position == durationSeconds)
        let backed = actClock.stepFrame(-1)
        record("frame step near end", !moved && unchanged && backed && actClock.currentSample == sample - frame
            && !actClock.isAtEnd, "from \(sample), forward \(moved), back to \(actClock.currentSample)")
    }
    actClock.seek(to: Double(durationSamples - 1) / Double(sampleRate))
    record("resume from last sample", actClock.resume() && actClock.currentSample == durationSamples - 1,
           "sample \(actClock.currentSample)")
    actClock.pause()
    actClock.restart()
    let restartPaused = actClock.isPaused && actClock.currentSeconds == 0
    actClock.seek(to: durationSeconds)
    actClock.restart()
    record("restart", restartPaused && actClock.isPlaying && actClock.currentSeconds == 0,
           "paused stays paused; finished film plays again")

    // 6-10. Real AVAudioPlayer branch tests using a generated 2 s silent 48 kHz WAV
    let avClipSeconds = 2
    let avClipDuration = Double(avClipSeconds)
    let tempWavURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("taipei-transport-selftest-\(UUID().uuidString).wav")
    defer { try? FileManager.default.removeItem(at: tempWavURL) }
    try writeSilentPcm16StereoWav(to: tempWavURL, sampleRate: Int(sampleRate), durationSeconds: avClipSeconds)

    let avPlayer = try AVAudioPlayer(contentsOf: tempWavURL)
    avPlayer.numberOfLoops = 0
    avPlayer.volume = 0
    guard abs(avPlayer.duration - avClipDuration) < 0.01, avPlayer.prepareToPlay() else {
        throw PreviewError("Failed to prepare 2 s silent WAV for AVAudioPlayer self-test.")
    }
    let avClock = FilmTransportClock(
        playhead: avPlayer,
        sampleRate: sampleRate,
        durationSamples: Int64(avClipSeconds) * Int64(sampleRate)
    )

    // 6. AVAudioPlayer seek past end clamps to 2.0s and stops playing (no wrap to 0)
    let avStarted = avClock.resume()
    let avAfterPastEnd = avClock.seek(by: 5.0)
    RunLoop.main.run(until: Date().addingTimeInterval(0.08))
    let avAfterWait = avClock.currentSeconds
    let okAvSeekPastEnd = avStarted
        && abs(avAfterPastEnd - avClipDuration) < 1e-6
        && abs(avAfterWait - avClipDuration) < 1e-6
        && avClock.isPaused
        && !avPlayer.isPlaying
        && avClock.isAtEnd
    record("avplayer seek past end", okAvSeekPastEnd, String(
        format: "seek=%.2fs after_wait=%.2fs paused=%@ player_playing=%@",
        avAfterPastEnd, avAfterWait, avClock.isPaused ? "true" : "false",
        avPlayer.isPlaying ? "true" : "false"))

    // 7. AVAudioPlayer Space after end restarts cleanly from 0.0s
    let avRestarted = avClock.togglePlayPause()
    let avRestartImmediate = avClock.currentSeconds
    RunLoop.main.run(until: Date().addingTimeInterval(0.08))
    let avRestartAfterWait = avClock.currentSeconds
    let okAvSpaceRestart = avRestarted
        && avClock.isPlaying
        && avPlayer.isPlaying
        && avRestartImmediate < 0.25
        && avRestartAfterWait >= 0.0
        && avRestartAfterWait < 0.5
    record("avplayer space after end", okAvSpaceRestart, String(
        format: "t0=%.3fs t1=%.3fs playing=%@",
        avRestartImmediate, avRestartAfterWait, avClock.isPlaying ? "true" : "false"))

    // 8. AVAudioPlayer natural end of playback stops at 2.0s (does not wrap to 0)
    _ = avClock.seek(to: 1.85)
    let deadline = Date().addingTimeInterval(0.6)
    while avClock.isPlaying && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    let avNaturalEndSec = avClock.currentSeconds
    let okAvNaturalEnd = avClock.isPaused
        && !avPlayer.isPlaying
        && avClock.isAtEnd
        && abs(avNaturalEndSec - avClipDuration) < 1e-3
    record("avplayer natural end", okAvNaturalEnd, String(
        format: "t=%.3fs paused=%@ at_end=%@",
        avNaturalEndSec, avClock.isPaused ? "true" : "false", avClock.isAtEnd ? "true" : "false"))

    // 9. AVAudioPlayer seek backwards from the end moves back cleanly and Space resumes from there
    let avBack = avClock.seek(by: -0.5)
    let avBackPaused = avClock.isPaused && !avPlayer.isPlaying
    let avResumedFromBack = avClock.togglePlayPause()
    let avMidTime = avClock.currentSeconds
    let okAvSeekBack = abs(avBack - 1.5) < 0.02
        && avBackPaused
        && avResumedFromBack
        && avClock.isPlaying
        && avMidTime >= 1.4 && avMidTime < 1.9
    record("avplayer seek back from end", okAvSeekBack, String(
        format: "back=%.3fs resumed=%.3fs playing=%@",
        avBack, avMidTime, avClock.isPlaying ? "true" : "false"))

    // 10. AVAudioPlayer replacePlayhead preserves film time and playing state
    _ = avClock.seek(to: 0.75)
    let avPlayer2 = try AVAudioPlayer(contentsOf: tempWavURL)
    avPlayer2.numberOfLoops = 0
    avPlayer2.volume = 0
    guard avPlayer2.prepareToPlay() else {
        throw PreviewError("Failed to prepare second AVAudioPlayer for replacePlayhead self-test.")
    }
    avClock.replacePlayhead(avPlayer2)
    let swappedTime = avClock.currentSeconds
    let okAvSwap = !avPlayer.isPlaying
        && avPlayer2.isPlaying
        && avClock.isPlaying
        && abs(swappedTime - 0.75) < 0.1
    record("avplayer replacePlayhead", okAvSwap, String(
        format: "t=%.3fs old_playing=%@ new_playing=%@",
        swappedTime, avPlayer.isPlaying ? "true" : "false", avPlayer2.isPlaying ? "true" : "false"))
    avClock.pause()
    avPlayer2.stop()

    if allPassed {
        print("TRANSPORT OK")
    } else {
        throw PreviewError("TRANSPORT FAIL")
    }
}
