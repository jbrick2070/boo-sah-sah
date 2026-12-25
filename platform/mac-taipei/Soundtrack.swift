import AVFoundation
import Foundation

/// The four bundled songs (slots 1...4), the generated film score (slot 0) and one
/// song of the viewer's own (slot 5).
/// The score player is always the film clock and is silent while a song plays; this deck
/// follows the clock's play state, so songs run on through seeks and edition switches.
final class SoundtrackDeck: NSObject, AVAudioPlayerDelegate {
    static let songFiles = ["01_neon_orchid", "02_acid_lotus", "03_velvet_cipher", "04_glass_dragon"]
    static let songTitles = ["Neon Orchid", "Acid Lotus", "Velvet Cipher", "Glass Dragon"]
    static let fadeSeconds = 8.0
    static let customSlot = 5

    private let audioDirectory: URL
    private(set) var slot = 0
    // Read access lasts until the app quits; the file is not copied or remembered.
    private(set) var customURL: URL?
    private(set) var player: AVAudioPlayer?
    /// The viewer's song exactly as `loadCustom` validated and prepared it; selecting it again reuses this player.
    private(set) var customPlayer: AVAudioPlayer?
    /// Next album song, opened and prepared off the main thread so the song change itself does no disk work.
    private(set) var prefetchedSlot: Int?
    private(set) var prefetchedPlayer: AVAudioPlayer?
    private var prefetchToken = 0
    private var prefetchInFlight: Int?
    // Set whenever the song must be (re)started once the film is playing.
    private var needsStart = true
    private var timer: Timer?

    private static let prefetchQueue = DispatchQueue(label: "boo.soundtrack.prefetch", qos: .utility)
    private static let releaseQueue = DispatchQueue(label: "boo.soundtrack.release", qos: .utility)

    var muted = false { didSet { apply() } }
    /// App volume only; the Mac's own volume is never changed.
    var volume: Float = 1 { didSet { apply() } }
    var filmState: () -> (playing: Bool, remaining: Double) = { (false, 0) }
    var scorePlayer: () -> AVAudioPlayer? = { nil }

    init(resourcesURL: URL) {
        audioDirectory = resourcesURL.appendingPathComponent("assets/audio")
        super.init()
    }

    deinit {
        timer?.invalidate()
    }

    /// The transport calls `apply()` right after every action; this timer is only a backup (hidden window,
    /// device changes) and drives the end-of-film fade.
    func startFollowing() {
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.apply() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Cycle order: the four songs, the film score, then the viewer's song if there is one.
    private var order: [Int] { [1, 2, 3, 4, 0] + (customPlayer == nil ? [] : [Self.customSlot]) }

    private func bundledURL(_ slot: Int) -> URL {
        audioDirectory.appendingPathComponent(Self.songFiles[slot - 1] + ".flac")
    }

    /// Validates and prepares the chosen file, then plays it, looping. A file that cannot be played
    /// leaves the current track (and the previous custom song) alone.
    func loadCustom(_ url: URL) throws {
        let song = try AVAudioPlayer(contentsOf: url)
        guard song.duration > 0.1, song.prepareToPlay() else {
            throw PreviewError("\(url.lastPathComponent) is not playable audio.")
        }
        song.numberOfLoops = -1
        let previousCustom = customPlayer
        // When the old custom song is playing, `install` retires (and releases) it; do not release it twice.
        let retiredByInstall = previousCustom != nil && previousCustom === player
        customPlayer = song
        customURL = url
        if select(Self.customSlot), let previousCustom, previousCustom !== song, !retiredByInstall {
            previousCustom.delegate = nil
            Self.release(previousCustom)
        }
    }

    /// Switches to `newSlot`. The new player is built before the old one is touched, so a song that cannot
    /// be opened leaves the current selection playing. Returns whether the switch happened.
    @discardableResult
    func select(_ newSlot: Int) -> Bool {
        let wrapped = order.contains(newSlot) ? newSlot : 0
        var song: AVAudioPlayer?
        if wrapped == Self.customSlot {
            guard let custom = customPlayer else { return false }
            if custom !== player { custom.currentTime = 0 }
            song = custom
        } else if wrapped > 0 {
            if prefetchedSlot == wrapped, let ready = prefetchedPlayer {
                prefetchedSlot = nil
                prefetchedPlayer = nil
                song = ready
            } else {
                let url = bundledURL(wrapped)
                do {
                    let opened = try AVAudioPlayer(contentsOf: url)
                    guard opened.prepareToPlay() else {
                        fputs("Could not prepare \(url.lastPathComponent), keeping the current track\n", stderr)
                        return false
                    }
                    song = opened
                } catch {
                    fputs("Could not open \(url.lastPathComponent), keeping the current track: \(error)\n", stderr)
                    return false
                }
            }
        }
        install(song, slot: wrapped)
        return true
    }

    private func install(_ song: AVAudioPlayer?, slot wrapped: Int) {
        let old = player
        old?.delegate = nil
        player = song
        slot = wrapped
        if let song {
            song.delegate = self
            song.numberOfLoops = wrapped == Self.customSlot ? -1 : 0
            song.volume = 0
        }
        if let old, old !== song { retire(old) }
        needsStart = true
        schedulePrefetch()
        apply()
    }

    private func fallBackToScore(_ reason: String) {
        fputs("\(reason), using the film score\n", stderr)
        select(0)
    }

    /// Silences a replaced player at once; stopping and freeing it happens off the main thread.
    /// The cached custom player is only stopped, never freed.
    private func retire(_ old: AVAudioPlayer) {
        old.delegate = nil
        old.volume = 0
        if old === customPlayer {
            old.stop()
        } else {
            Self.release(old)
        }
    }

    private static func release(_ old: AVAudioPlayer) {
        releaseQueue.async { old.stop() }
    }

    /// Keeps exactly one album song ahead of the current one ready (none while the score or own song plays).
    private func schedulePrefetch() {
        guard slot >= 1, slot <= Self.songFiles.count else {
            prefetchToken += 1
            prefetchInFlight = nil
            clearPrefetched()
            return
        }
        let target = slot % Self.songFiles.count + 1
        if prefetchedSlot == target || prefetchInFlight == target { return }
        clearPrefetched()
        prefetchToken += 1
        let token = prefetchToken
        prefetchInFlight = target
        let url = bundledURL(target)
        Self.prefetchQueue.async { [weak self] in
            var ready: AVAudioPlayer?
            if let opened = try? AVAudioPlayer(contentsOf: url), opened.prepareToPlay() { ready = opened }
            DispatchQueue.main.async {
                guard let self, self.prefetchToken == token else {
                    if let ready { Self.release(ready) }
                    return
                }
                self.prefetchInFlight = nil
                if let ready {
                    self.prefetchedSlot = target
                    self.prefetchedPlayer = ready
                }
            }
        }
    }

    private func clearPrefetched() {
        if let stale = prefetchedPlayer { Self.release(stale) }
        prefetchedSlot = nil
        prefetchedPlayer = nil
    }

    /// File and play position of the song that is audible, or nil while the film score is.
    var audibleSong: (url: URL, time: TimeInterval)? {
        guard let player else { return nil }
        if slot == Self.customSlot, let customURL { return (customURL, player.currentTime) }
        guard (1...Self.songFiles.count).contains(slot) else { return nil }
        return (bundledURL(slot), player.currentTime)
    }

    @discardableResult func next() -> Bool { step(1) }
    @discardableResult func previous() -> Bool { step(-1) }

    private func step(_ direction: Int) -> Bool {
        let slots = order
        let here = slots.firstIndex(of: slot) ?? 0
        return select(slots[(here + direction + slots.count) % slots.count])
    }

    func apply() {
        let state = filmState()
        let fade = Float(max(0, min(1, state.remaining / Self.fadeSeconds)))
        let level = volume.isFinite ? max(0, min(1, volume)) : 1
        scorePlayer()?.volume = (muted || slot != 0) ? 0 : level
        guard let player else { return }
        player.volume = muted ? 0 : fade * level
        if state.playing {
            if needsStart {
                if player.play() {
                    needsStart = false
                } else {
                    // One fallback, not a retry every tick.
                    fallBackToScore("Could not play \(Self.songTitle(slot))")
                }
            }
        } else if !needsStart {
            player.pause()
            needsStart = true
        }
    }

    private static func songTitle(_ slot: Int) -> String {
        slot == customSlot ? "your song" : (1...songTitles.count).contains(slot) ? songTitles[slot - 1] : "slot \(slot)"
    }

    // The album advances by itself and never drops into the generated score.
    func audioPlayerDidFinishPlaying(_ finished: AVAudioPlayer, successfully flag: Bool) {
        guard finished === player else { return }
        if flag, select(slot % Self.songFiles.count + 1) { return }
        fallBackToScore("Song ended without a next one")
    }

    func audioPlayerDecodeErrorDidOccur(_ failed: AVAudioPlayer, error: Error?) {
        guard failed === player else { return }
        fallBackToScore("Song stopped decoding (\(String(describing: error)))")
    }
}

// MARK: - Measured audio drive (live playback only)

/// Smoothed, auto-levelled drive signals in [0,1], quantized to the 8 bits the shaders receive.
struct LiveAudioState: Equatable {
    var low: Float = 0
    var mid: Float = 0
    var high: Float = 0
    var beat: Float = 0
    var level: Float = 0
}

/// Low / mid / high / overall RMS of one audio file in 1/60 s blocks, measured from its decoded samples.
final class AudioBandTrack {
    static let blocksPerSecond = 60.0
    let low: [Float]
    let mid: [Float]
    let high: [Float]
    let level: [Float]

    init(low: [Float], mid: [Float], high: [Float], level: [Float]) {
        self.low = low; self.mid = mid; self.high = high; self.level = level
    }

    var duration: Double { Double(level.count) / Self.blocksPerSecond }

    func sample(at seconds: Double) -> (low: Float, mid: Float, high: Float, level: Float)? {
        guard !level.isEmpty, seconds.isFinite, seconds >= 0 else { return nil }
        let index = Int(seconds * Self.blocksPerSecond + 1e-6) // A sample's time can fall a hair short of its block.
        guard index < level.count else { return nil }
        return (low[index], mid[index], high[index], level[index])
    }
}

/// Decodes each file once on a background queue (low < 200 Hz, mid 200 Hz - 4 kHz, high > 4 kHz, 12 dB/octave).
/// Until a file's analysis is ready `track(for:)` returns nil and the drive holds at rest; nothing is invented.
final class AudioBandAnalyzer {
    private let queue = DispatchQueue(label: "boo.audio.bands", qos: .utility)
    private let customQueue = DispatchQueue(label: "boo.audio.bands.custom", qos: .utility)
    private var tracks: [String: AudioBandTrack] = [:]
    private var pending: [String: CancelFlag] = [:]
    private var failed: Set<String> = []
    /// Capped (viewer-supplied) files, oldest first; only the newest few stay cached.
    private var cappedKeys: [String] = []
    private static let cappedKeep = 2

    final class CancelFlag {
        private let lock = NSLock()
        private var value = false
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
        func cancel() { lock.lock(); value = true; lock.unlock() }
    }

    func invalidate(_ url: URL) {
        let key = url.path
        pending.removeValue(forKey: key)?.cancel()
        tracks[key] = nil
        failed.remove(key)
        cappedKeys.removeAll { $0 == key }
    }

    /// Main thread only. `maxSeconds` bounds the analysed length (viewer-supplied files); bundled songs pass nil.
    /// A newer capped request cancels older pending capped work and evicts old capped tracks.
    func track(for url: URL, maxSeconds: Double? = nil) -> AudioBandTrack? {
        let key = url.path
        if let ready = tracks[key] { return ready }
        if pending[key] != nil || failed.contains(key) { return nil }
        let flag = CancelFlag()
        if maxSeconds != nil {
            for other in cappedKeys where other != key && pending[other] != nil {
                pending[other]?.cancel()
                tracks[other] = nil
            }
            cappedKeys.removeAll { $0 == key }
            cappedKeys.append(key)
            while cappedKeys.count > Self.cappedKeep {
                let old = cappedKeys.removeFirst()
                pending[old]?.cancel()
                tracks[old] = nil
                failed.remove(old)
            }
        }
        pending[key] = flag
        let workQueue = maxSeconds == nil ? queue : customQueue
        workQueue.async { [weak self] in
            let result = Self.analyze(url, maxSeconds: maxSeconds, isCancelled: { flag.isCancelled }, onPrefix: { prefix in
                DispatchQueue.main.async {
                    guard let self, self.pending[key] === flag, !flag.isCancelled else { return }
                    self.tracks[key] = prefix
                }
            })
            DispatchQueue.main.async {
                guard let self, self.pending[key] === flag else { return }
                self.pending[key] = nil
                if flag.isCancelled { return }
                if let result { self.tracks[key] = result }
                else if self.tracks[key] == nil { self.failed.insert(key) }
            }
        }
        return nil
    }

    private struct Biquad {
        var b0 = 0.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
        var z1 = 0.0, z2 = 0.0

        init(highpass: Bool, cutoff: Double, rate: Double) {
            let w = 2 * Double.pi * min(cutoff, rate * 0.45) / rate
            let alpha = sin(w) / (2 * 0.70710678)
            let c = cos(w)
            let a0 = 1 + alpha
            if highpass {
                b0 = (1 + c) / 2 / a0; b1 = -(1 + c) / a0; b2 = b0
            } else {
                b0 = (1 - c) / 2 / a0; b1 = (1 - c) / a0; b2 = b0
            }
            a1 = -2 * c / a0
            a2 = (1 - alpha) / a0
        }

        mutating func process(_ x: Double) -> Double {
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            return y
        }
    }

    static func analyze(_ url: URL, maxSeconds: Double? = nil, isCancelled: () -> Bool = { false },
                        prefixSeconds: Double = 360, onPrefix: ((AudioBandTrack) -> Void)? = nil) -> AudioBandTrack? {
        guard !isCancelled(), let file = try? AVAudioFile(forReading: url), file.length > 0 else { return nil }
        let format = file.processingFormat
        let rate = format.sampleRate
        let channels = Int(format.channelCount)
        guard rate > 8000, channels > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16384) else { return nil }
        // Each block ends on its own time in the file. A fixed length drifts wherever 1/60 s is no whole number of
        // samples: by 360 s a 22,050 Hz song was read 490 ms late.
        func blockEnd(_ block: Int) -> Int64 { Int64((Double(block + 1) * rate / AudioBandTrack.blocksPerSecond).rounded()) }
        var lowpassLow = Biquad(highpass: false, cutoff: 200, rate: rate)
        var highpassMid = Biquad(highpass: true, cutoff: 200, rate: rate)
        var lowpassMid = Biquad(highpass: false, cutoff: 4000, rate: rate)
        var highpassHigh = Biquad(highpass: true, cutoff: 4000, rate: rate)
        var low: [Float] = [], mid: [Float] = [], high: [Float] = [], level: [Float] = []
        var frameLimit = file.length
        if let maxSeconds, maxSeconds.isFinite, maxSeconds > 0 {
            frameLimit = min(frameLimit, AVAudioFramePosition((maxSeconds * rate).rounded(.up)))
        }
        // Finish a whole block before reading any of the tail, which may fail to decode.
        var prefixEnd = frameLimit
        if onPrefix != nil, prefixSeconds > 0, prefixSeconds < Double(frameLimit) / rate {
            let prefixBlocks = Int((prefixSeconds * AudioBandTrack.blocksPerSecond).rounded(.up))
            prefixEnd = min(frameLimit, blockEnd(prefixBlocks - 1))
        }
        let blocks = Int(Double(frameLimit) / rate * AudioBandTrack.blocksPerSecond) + 1
        low.reserveCapacity(blocks); mid.reserveCapacity(blocks); high.reserveCapacity(blocks); level.reserveCapacity(blocks)
        var sums = (low: 0.0, mid: 0.0, high: 0.0, all: 0.0)
        var count = 0
        var position: Int64 = 0
        var end = blockEnd(0)
        func flush() {
            let n = Double(max(1, count))
            low.append(Float((sums.low / n).squareRoot()))
            mid.append(Float((sums.mid / n).squareRoot()))
            high.append(Float((sums.high / n).squareRoot()))
            level.append(Float((sums.all / n).squareRoot()))
            sums = (0, 0, 0, 0)
            count = 0
        }
        while position < frameLimit {
            if isCancelled() { return nil }
            let limit = position < prefixEnd ? prefixEnd : frameLimit
            let want = AVAudioFrameCount(min(16384, limit - position))
            do { try file.read(into: buffer, frameCount: want) } catch { break } // Damaged: keep what could be read.
            let frames = Int(buffer.frameLength)
            if frames == 0 { break }
            guard let data = buffer.floatChannelData else { return nil }
            for i in 0..<frames {
                var x = 0.0
                for c in 0..<channels { x += Double(data[c][i]) }
                x /= Double(channels)
                let l = lowpassLow.process(x)
                let m = lowpassMid.process(highpassMid.process(x))
                let h = highpassHigh.process(x)
                sums.low += l * l; sums.mid += m * m; sums.high += h * h; sums.all += x * x
                count += 1
                position += 1
                if position == end { flush(); end = blockEnd(level.count) }
            }
            if position == prefixEnd && position < frameLimit {
                guard !isCancelled() else { return nil }
                onPrefix?(AudioBandTrack(low: low, mid: mid, high: high, level: level))
            }
        }
        if isCancelled() { return nil }
        if count > 0 { flush() }
        return level.isEmpty ? nil : AudioBandTrack(low: low, mid: mid, high: high, level: level)
    }
}

/// Port of boo::AudioReactiveFollower (src/audio/audio_reactive.cpp): per-band auto-gain, fast-attack /
/// slower-release smoothing, and a rate-limited low-band beat envelope. Reduced flash drops the beat and
/// halves and slows the bands.
struct AudioReactiveFollower {
    static let minBeatInterval = 0.36
    static let beatDecaySeconds: Float = 0.20

    private(set) var state = LiveAudioState()
    private var peak: [Float] = [0.25, 0.25, 0.25]
    private var lowAverage: Float = 0
    private var previousLow: Float = 0
    private var sinceBeat = 1.0

    private static func clamp01(_ v: Float) -> Float { min(1, max(0, v.isFinite ? v : 0)) }
    private static func onePole(_ dt: Float, _ tau: Float) -> Float { 1 - exp(-dt / max(tau, 1e-4)) }
    private static func follow(_ current: Float, _ target: Float, _ dt: Float, _ attack: Float, _ release: Float) -> Float {
        current + (target - current) * onePole(dt, target > current ? attack : release)
    }

    mutating func update(low: Float, mid: Float, high: Float, rms: Float, dt rawDt: Double,
                         reducedFlash: Bool, hold: Bool) -> LiveAudioState {
        let dt = Float(min(0.1, max(0, rawDt)))
        guard dt > 0 else { return state }
        let raw = [hold ? 0 : Self.clamp01(low), hold ? 0 : Self.clamp01(mid), hold ? 0 : Self.clamp01(high)]
        let level = hold ? 0 : Self.clamp01(rms)
        var norm: [Float] = [0, 0, 0]
        let peakDecay = exp(-dt / 6)
        for b in 0..<3 {
            if !hold { peak[b] = max(raw[b], max(0.08, peak[b] * peakDecay)) }
            norm[b] = Self.clamp01(raw[b] / peak[b])
        }
        sinceBeat += Double(dt)
        lowAverage += (norm[0] - lowAverage) * Self.onePole(dt, 0.40)
        let rise = norm[0] - previousLow
        previousLow = norm[0]
        let onset = norm[0] - lowAverage * 1.08 - 0.04
        var beat = state.beat * exp(-dt / Self.beatDecaySeconds)
        if !reducedFlash, !hold, onset > 0, rise > 0, sinceBeat >= Self.minBeatInterval {
            beat = max(beat, Self.clamp01(0.30 + onset * 2.8))
            sinceBeat = 0
        }
        if reducedFlash { beat = 0 }
        let scale: Float = reducedFlash ? 0.5 : 1
        let slow: Float = reducedFlash ? 3 : 1
        state.low = Self.follow(state.low, norm[0] * scale, dt, 0.045 * slow, 0.18 * slow)
        state.mid = Self.follow(state.mid, norm[1] * scale, dt, 0.038 * slow, 0.14 * slow)
        state.high = Self.follow(state.high, norm[2] * scale, dt, 0.028 * slow, 0.11 * slow)
        state.level = Self.follow(state.level, level * scale, dt, 0.050 * slow, 0.30 * slow)
        state.beat = Self.clamp01(beat)
        return state
    }
}

/// Turns the measured bands of the audible file into the follower's drive signals once per drawn frame.
/// Held at rest while paused, muted, seeking, or before the file's analysis is ready.
final class LiveAudioDrive {
    #if BOO_FILM_DIRECTOR
    // Gain independent, before follower smoothing and quantization.
    private(set) var directorEnvelope: Float?
    #endif
    private let analyzer = AudioBandAnalyzer()
    private var follower = AudioReactiveFollower()
    private var lastTime: Double?
    private var lastUptime: Double?

    private static func quantized(_ v: Float) -> Float { (min(1, max(0, v)) * 255).rounded() / 255 }

    func invalidateAnalysis(for url: URL) { analyzer.invalidate(url) }

    func update(source: (url: URL, time: Double), playing: Bool, muted: Bool, reducedFlash: Bool,
                customMaxSeconds: Double? = nil) -> LiveAudioState {
        let now = ProcessInfo.processInfo.systemUptime
        let dt = lastUptime.map { now - $0 } ?? 0
        lastUptime = now
        var hold = !playing || muted
        var bands: (low: Float, mid: Float, high: Float, level: Float) = (0, 0, 0, 0)
        #if BOO_FILM_DIRECTOR
        directorEnvelope = nil
        #endif
        if let track = analyzer.track(for: source.url, maxSeconds: customMaxSeconds), let measured = track.sample(at: source.time) {
            bands = measured
            #if BOO_FILM_DIRECTOR
            directorEnvelope = min(1, measured.level * 2.2)
            #endif
            if let last = lastTime, abs(source.time - last - dt) > 0.35 { hold = true } // a seek or loop jump
        } else {
            hold = true
        }
        lastTime = source.time
        let raw = follower.update(low: bands.low, mid: bands.mid, high: bands.high, rms: bands.level,
                                  dt: dt, reducedFlash: reducedFlash, hold: hold)
        return LiveAudioState(low: Self.quantized(raw.low), mid: Self.quantized(raw.mid), high: Self.quantized(raw.high),
                              beat: Self.quantized(raw.beat), level: Self.quantized(raw.level))
    }
}

/// Silent checks of the deck (volume is 0 whenever a player is running).
func runSoundtrackSelfTest(resourcesURL: URL) throws {
    var failures = 0
    func record(_ name: String, _ passed: Bool, _ detail: String) {
        if !passed { failures += 1 }
        print("\(passed ? "PASS" : "FAIL") | \(name) | \(detail)")
    }
    var playing = false
    var remaining = 300.0
    let deck = SoundtrackDeck(resourcesURL: resourcesURL)
    deck.muted = true
    deck.filmState = { (playing, remaining) }
    let scoreURL = resourcesURL.appendingPathComponent("TaipeiScore-family.wav")
    let score = try AVAudioPlayer(contentsOf: scoreURL)
    deck.scorePlayer = { score }

    for slot in 1...SoundtrackDeck.songFiles.count {
        deck.select(slot)
        let duration = deck.player?.duration ?? 0
        record("song \(slot) loads", deck.slot == slot && duration > 200 && duration < 260,
               String(format: "%@ %.1fs", SoundtrackDeck.songTitles[slot - 1], duration))
    }
    deck.next()
    let afterLast = deck.slot
    deck.next()
    let afterScore = deck.slot
    deck.previous()
    deck.previous()
    record("cycle order", afterLast == 0 && afterScore == 1 && deck.slot == 4,
           "4>\(afterLast)>\(afterScore), back to \(deck.slot)")

    deck.select(2)
    playing = true
    deck.apply()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.6))
    let advanced = deck.player?.currentTime ?? 0
    record("follows play", deck.player?.isPlaying == true && advanced > 0.2 && deck.player?.volume == 0,
           String(format: "at %.2fs, volume %.1f", advanced, deck.player?.volume ?? -1))
    playing = false
    deck.apply()
    let held = deck.player?.currentTime ?? 0
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
    record("follows pause", deck.player?.isPlaying == false && abs((deck.player?.currentTime ?? 0) - held) < 0.05,
           String(format: "held %.2fs", held))
    playing = true
    deck.apply()
    record("resumes in place", deck.player?.isPlaying == true && (deck.player?.currentTime ?? 0) >= held - 0.05,
           String(format: "from %.2fs", held))

    playing = false
    remaining = 4.0
    deck.muted = false
    let half = deck.player?.volume ?? -1
    record("end fade", abs(half - 0.5) < 0.01, String(format: "volume %.2f with 4s left", half))
    record("score silent under a song", score.volume == 0, "score volume \(score.volume)")
    deck.select(0)
    record("score slot", deck.player == nil && score.volume == 1, "score volume \(score.volume)")
    deck.muted = true
    record("mute covers score", score.volume == 0, "score volume \(score.volume)")

    deck.muted = false
    deck.volume = 0.4
    let scoreLevel = score.volume
    deck.select(1)
    remaining = 300
    deck.apply()
    record("app volume", abs(scoreLevel - 0.4) < 0.001 && abs((deck.player?.volume ?? -1) - 0.4) < 0.001,
           String(format: "score %.2f, song %.2f", scoreLevel, deck.player?.volume ?? -1))
    deck.muted = true

    deck.select(4)
    deck.audioPlayerDidFinishPlaying(deck.player!, successfully: true)
    record("album wraps", deck.slot == 1, "after song 4: \(deck.slot)")
    deck.audioPlayerDidFinishPlaying(deck.player!, successfully: false)
    record("failed song falls back", deck.slot == 0 && deck.player == nil, "slot \(deck.slot)")
    deck.select(1)
    deck.audioPlayerDecodeErrorDidOccur(deck.player!, error: nil)
    record("decode error falls back", deck.slot == 0 && deck.player == nil, "slot \(deck.slot)")
    let keys = [TaipeiView.commandCharacter(typed: "N", keyCode: 45),
                TaipeiView.commandCharacter(typed: "т", keyCode: 45),
                TaipeiView.commandCharacter(typed: "w", keyCode: 6)]
    record("keys on other layouts", keys == ["n", "n", "w"], keys.joined(separator: " "))

    let missing = SoundtrackDeck(resourcesURL: URL(fileURLWithPath: "/nonexistent"))
    missing.select(3)
    record("missing file falls back", missing.slot == 0 && missing.player == nil, "slot \(missing.slot)")

    let mine = resourcesURL.appendingPathComponent("assets/audio/02_acid_lotus.flac")
    let broken = FileManager.default.temporaryDirectory.appendingPathComponent("boo-not-audio-\(UUID().uuidString).mp3")
    try Data("not audio".utf8).write(to: broken)
    defer { try? FileManager.default.removeItem(at: broken) }
    deck.select(3)
    let rejected = (try? deck.loadCustom(broken)) == nil
    record("bad file rejected", rejected && deck.slot == 3 && deck.customURL == nil, "still slot \(deck.slot)")
    try deck.loadCustom(mine)
    record("own song loads and loops", deck.slot == SoundtrackDeck.customSlot && deck.player?.numberOfLoops == -1,
           "slot \(deck.slot)")
    let validated = deck.customPlayer
    record("own song keeps its prepared player", validated != nil && deck.player === validated, "same object")
    deck.select(2)
    deck.select(SoundtrackDeck.customSlot)
    record("own song reused, not reopened", deck.player === validated && deck.customPlayer === validated, "same object")
    _ = try? deck.loadCustom(broken)
    record("bad file keeps own song", deck.customPlayer === validated && deck.player === validated, "slot \(deck.slot)")
    deck.next()
    let afterMine = deck.slot
    deck.previous()
    let backToMine = deck.slot
    deck.previous()
    record("own song in the cycle", afterMine == 1 && backToMine == 5 && deck.slot == 0,
           "5>\(afterMine), back to \(backToMine), then \(deck.slot)")

    // Prefetch: the next album song is warm before the current one ends, and the change reuses it.
    // The work is low priority and a busy Mac may start it long after; the wait ends as soon as it is ready.
    deck.select(1)
    let deadline = Date(timeIntervalSinceNow: 60)
    while deck.prefetchedSlot != 2, Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
    let warm = deck.prefetchedPlayer
    record("prefetches the next song", deck.prefetchedSlot == 2 && warm != nil && warm !== deck.player,
           "slot \(deck.prefetchedSlot ?? -1)")
    deck.audioPlayerDidFinishPlaying(deck.player!, successfully: true)
    record("advance reuses the prefetched player", deck.slot == 2 && deck.player === warm && deck.prefetchedPlayer == nil,
           "slot \(deck.slot)")
    deck.select(0)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
    record("no prefetch under the score", deck.prefetchedPlayer == nil && deck.prefetchedSlot == nil, "cleared")

    // Let AVAudioPlayer reach the file's real end against an independent film
    // playhead. Only the alternate song player runs, muted throughout.
    let filmHead = SimulatedAudioPlayhead(duration: 360, initialTime: 227.98, isPlaying: true)
    let filmClock = FilmTransportClock(playhead: filmHead, sampleRate: 48_000, durationSamples: 17_280_000)
    deck.filmState = { (filmClock.isPlaying, filmClock.durationSeconds - filmClock.currentSeconds) }
    deck.select(1)
    if let retired = deck.player {
        filmHead.advance(by: 0.02)
        let handoffSample = filmClock.currentSample
        retired.currentTime = retired.duration - 0.10
        let endDeadline = Date(timeIntervalSinceNow: 4)
        while deck.player === retired && Date() < endDeadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        let successor = deck.player
        record("muted rollover at 228 seconds",
               handoffSample == 10_944_000 && filmClock.currentSample == handoffSample &&
                   deck.slot == 2 && successor !== retired && successor?.volume == 0 && successor?.isPlaying == true,
               "sample \(handoffSample), slot \(deck.slot)")
        deck.audioPlayerDidFinishPlaying(retired, successfully: true)
        deck.audioPlayerDecodeErrorDidOccur(retired, error: nil)
        let sought = filmClock.seek(by: 5)
        deck.apply()
        let replacement = SimulatedAudioPlayhead(duration: 360, isPlaying: false)
        filmClock.replacePlayhead(replacement)
        deck.apply()
        record("stale callbacks, seek and score replacement preserve muted song",
               successor != nil && deck.player === successor && deck.slot == 2 &&
                   successor?.volume == 0 && filmClock.isPlaying && abs(filmClock.currentSeconds - sought) < 0.001,
               "film \(filmClock.currentSeconds)s, slot \(deck.slot)")
    } else {
        record("mute and rollover", false, "first song unavailable")
    }
    deck.select(0)

    // A song that cannot be opened leaves the current selection (and the mute state) alone.
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent("boo-deck-\(UUID().uuidString)")
    let tempAudio = temp.appendingPathComponent("assets/audio")
    try FileManager.default.createDirectory(at: tempAudio, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temp) }
    try FileManager.default.createSymbolicLink(
        at: tempAudio.appendingPathComponent(SoundtrackDeck.songFiles[0] + ".flac"),
        withDestinationURL: resourcesURL.appendingPathComponent("assets/audio/\(SoundtrackDeck.songFiles[0]).flac"))
    let partial = SoundtrackDeck(resourcesURL: temp)
    partial.muted = true
    partial.select(1)
    let kept = partial.player
    let switched = partial.select(2)
    record("failed select keeps the song", !switched && partial.slot == 1 && partial.player === kept && partial.muted,
           "slot \(partial.slot)")

    // Every block edge of the film reads its own block.
    let ramp = (0..<21_600).map(Float.init)
    let edges = AudioBandTrack(low: ramp, mid: ramp, high: ramp, level: ramp)
    let early = ramp.indices.filter { edges.sample(at: Double($0 * 800) / 48_000)?.level != ramp[$0] }.count
    record("bands at block edges", early == 0, "\(early) of \(ramp.count) read another block")

    // Measured bands: 100 Hz for the first second, 8 kHz for the second.
    let tone = FileManager.default.temporaryDirectory.appendingPathComponent("boo-tone-\(UUID().uuidString).wav")
    defer { try? FileManager.default.removeItem(at: tone) }
    do {
        let rate = 48000.0
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let frames = AVAudioFrameCount(rate * 2)
        let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        pcm.frameLength = frames
        let out = pcm.floatChannelData![0]
        for i in 0..<Int(frames) {
            let t = Double(i) / rate
            out[i] = Float(0.5 * sin(2 * Double.pi * (t < 1 ? 100 : 8000) * t))
        }
        let file = try AVAudioFile(forWriting: tone, settings: format.settings)
        try file.write(from: pcm)
    }
    var prefixes = [AudioBandTrack]()
    let full = AudioBandAnalyzer.analyze(tone, prefixSeconds: 1, onPrefix: { prefixes.append($0) })
    if let track = full, let a = track.sample(at: 0.5), let c = track.sample(at: 1.5) {
        record("bands measure the file", a.low > 4 * a.high && c.high > 4 * c.low && abs(track.duration - 2) < 0.05,
               String(format: "0.5s low %.2f high %.2f | 1.5s low %.2f high %.2f", a.low, a.high, c.low, c.high))
    } else {
        record("bands measure the file", false, "analysis failed")
    }
    if let prefix = prefixes.first, let full {
        record("one prefix before the full track", prefixes.count == 1 && prefix.duration == 1 && full.duration == 2,
               "\(prefix.duration)s then \(full.duration)s")
        record("prefix matches every block", prefix.low.elementsEqual(full.low.prefix(60)) &&
               prefix.mid.elementsEqual(full.mid.prefix(60)) && prefix.high.elementsEqual(full.high.prefix(60)) &&
               prefix.level.elementsEqual(full.level.prefix(60)), "first second of all four bands")
    } else {
        record("one prefix before the full track", false, "missing prefix or full track")
    }
    var shortPrefix = false
    let short = AudioBandAnalyzer.analyze(tone, prefixSeconds: 2, onPrefix: { _ in shortPrefix = true })
    record("no prefix for a short song", !shortPrefix && short?.duration == 2, "two-second song and prefix")
    let flag = AudioBandAnalyzer.CancelFlag()
    let cancelled = AudioBandAnalyzer.analyze(tone, isCancelled: { flag.isCancelled }, prefixSeconds: 1,
                                              onPrefix: { _ in flag.cancel() })
    record("cancel after the prefix", flag.isCancelled && cancelled == nil, "no full track")
    // A damaged song keeps everything that could be read, whether it is longer or shorter than the prefix. Reading the
    // end of such a FLAC fails with an error (macOS 27); if another system just ends it early, the checks still hold.
    let cut = FileManager.default.temporaryDirectory.appendingPathComponent("boo-cut-\(UUID().uuidString).flac")
    defer { try? FileManager.default.removeItem(at: cut) }
    try autoreleasepool {
        let input = try AVAudioFile(forReading: tone)
        let pcm = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: AVAudioFrameCount(input.length))!
        try input.read(into: pcm)
        let output = try AVAudioFile(forWriting: cut, settings: [
            AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: input.processingFormat.sampleRate, AVNumberOfChannelsKey: 1])
        try output.write(from: pcm)
    }
    let bytes = try Data(contentsOf: cut)
    try bytes.prefix(bytes.count * 3 / 4).write(to: cut)
    // How much of it can be read, in the same portions as the analysis: up to the prefix, then to the end. A portion
    // that fails is lost.
    func readable(prefix: Double) throws -> (frames: Int64, failed: Bool) {
        let input = try AVAudioFile(forReading: cut)
        let pcm = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 16384)!
        let part = min(input.length, Int64((prefix * input.processingFormat.sampleRate).rounded()))
        var frames: Int64 = 0
        while frames < input.length {
            let limit = frames < part ? part : input.length
            do { try input.read(into: pcm, frameCount: AVAudioFrameCount(min(16384, limit - frames))) } catch { return (frames, true) }
            if pcm.frameLength == 0 { break }
            frames += Int64(pcm.frameLength)
        }
        return (frames, false)
    }
    for (prefix, early) in [(0.5, 1), (1.95, 0), (360.0, 0)] {
        var starts = 0
        let track = AudioBandAnalyzer.analyze(cut, prefixSeconds: prefix, onPrefix: { _ in starts += 1 })
        let (frames, failed) = try readable(prefix: prefix)
        let read = track?.duration ?? 0, blocks = Int((Double(frames) / 800).rounded(.up))
        record("a damaged song keeps what was read, prefix \(prefix) s",
               starts == early && read > 0.6 && read < 1.9 && track?.level.count == blocks,
               String(format: "%.2f of 2 s, %d of %d blocks, %@", read, track?.level.count ?? 0, blocks,
                      failed ? "read error" : "ended early"))
    }
    // The measured bands must still be in time after a minute, whatever the file's sample rate.
    for rate in [22_050.0, 32_000, 44_100, 48_000] {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("boo-drift-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let frames = AVAudioFrameCount(rate * 61)
        let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        pcm.frameLength = frames
        let out = pcm.floatChannelData![0]
        for i in 0..<Int(frames) {
            let t = Double(i) / rate
            out[i] = Float(0.5 * sin(2 * Double.pi * (t < 60 ? 100 : 8000) * t))
        }
        try autoreleasepool {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: pcm)
        }
        let track = AudioBandAnalyzer.analyze(url)
        let before = track?.sample(at: 60 - 0.025), after = track?.sample(at: 60 + 0.025)
        let ok = before.map { $0.low > 4 * $0.high } == true && after.map { $0.high > 4 * $0.low } == true
        record("bands stay in time at \(Int(rate)) Hz", ok && abs((track?.duration ?? 0) - 61) < 0.02,
               String(format: "duration %.3f s", track?.duration ?? 0))
    }
    var follower = AudioReactiveFollower()
    var loudest: Float = 0
    for frame in 0..<120 {
        let pulse: Float = frame % 30 < 3 ? 0.8 : 0.1
        loudest = max(loudest, follower.update(low: pulse, mid: 0.2, high: 0.1, rms: 0.3, dt: 1.0 / 60, reducedFlash: false, hold: false).beat)
    }
    var calm = AudioReactiveFollower()
    var calmBeat: Float = 0
    for frame in 0..<120 {
        let pulse: Float = frame % 30 < 3 ? 0.8 : 0.1
        calmBeat = max(calmBeat, calm.update(low: pulse, mid: 0.2, high: 0.1, rms: 0.3, dt: 1.0 / 60, reducedFlash: true, hold: false).beat)
    }
    var holdFollower = AudioReactiveFollower()
    let rest = holdFollower.update(low: 0.9, mid: 0.9, high: 0.9, rms: 0.9, dt: 1.0 / 60, reducedFlash: false, hold: true)
    record("audio drive honours flash and hold", loudest > 0.3 && calmBeat == 0 && rest.low == 0 && rest.beat == 0,
           String(format: "beat %.2f, reduced flash %.2f, held low %.2f", loudest, calmBeat, rest.low))

    if failures > 0 { throw PreviewError("SOUNDTRACK FAIL (\(failures))") }
    print("SOUNDTRACK OK")
}
