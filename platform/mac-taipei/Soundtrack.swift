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
    // Set whenever the song must be (re)started once the film is playing.
    private var needsStart = true
    private var timer: Timer?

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

    /// Drawing stops while the window is hidden, so the deck follows the clock on a timer.
    func startFollowing() {
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.apply() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Cycle order: the four songs, the film score, then the viewer's song if there is one.
    private var order: [Int] { [1, 2, 3, 4, 0] + (customURL == nil ? [] : [Self.customSlot]) }

    /// Plays the chosen file, looping. A file that cannot be played leaves the current track alone.
    func loadCustom(_ url: URL) throws {
        let song = try AVAudioPlayer(contentsOf: url)
        guard song.duration > 0.1, song.prepareToPlay() else {
            throw PreviewError("\(url.lastPathComponent) is not playable audio.")
        }
        customURL = url
        select(Self.customSlot)
    }

    func select(_ newSlot: Int) {
        let wrapped = order.contains(newSlot) ? newSlot : 0
        player?.delegate = nil
        player?.stop()
        player = nil
        slot = wrapped
        let file = wrapped == Self.customSlot ? customURL
            : wrapped > 0 ? audioDirectory.appendingPathComponent(Self.songFiles[wrapped - 1] + ".flac") : nil
        if let url = file {
            do {
                let song = try AVAudioPlayer(contentsOf: url)
                song.delegate = self
                if wrapped == Self.customSlot { song.numberOfLoops = -1 }
                song.volume = 0
                song.prepareToPlay()
                player = song
            } catch {
                fputs("Could not open \(url.lastPathComponent), using the film score: \(error)\n", stderr)
                slot = 0
            }
        }
        needsStart = true
        apply()
    }

    func next() { step(1) }
    func previous() { step(-1) }

    private func step(_ direction: Int) {
        let slots = order
        let here = slots.firstIndex(of: slot) ?? 0
        select(slots[(here + direction + slots.count) % slots.count])
    }

    func apply() {
        let state = filmState()
        let fade = Float(max(0, min(1, state.remaining / Self.fadeSeconds)))
        scorePlayer()?.volume = (muted || slot != 0) ? 0 : volume
        guard let player else { return }
        player.volume = muted ? 0 : fade * volume
        if state.playing {
            if needsStart { needsStart = !player.play() }
        } else if !needsStart {
            player.pause()
            needsStart = true
        }
    }

    // The album advances by itself and never drops into the generated score.
    func audioPlayerDidFinishPlaying(_ finished: AVAudioPlayer, successfully flag: Bool) {
        guard finished === player else { return }
        select(flag ? slot % Self.songFiles.count + 1 : 0)
    }

    func audioPlayerDecodeErrorDidOccur(_ failed: AVAudioPlayer, error: Error?) {
        guard failed === player else { return }
        fputs("Song stopped decoding, using the film score: \(String(describing: error))\n", stderr)
        select(0)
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
    deck.next()
    let afterMine = deck.slot
    deck.previous()
    let backToMine = deck.slot
    deck.previous()
    record("own song in the cycle", afterMine == 1 && backToMine == 5 && deck.slot == 0,
           "5>\(afterMine), back to \(backToMine), then \(deck.slot)")

    if failures > 0 { throw PreviewError("SOUNDTRACK FAIL (\(failures))") }
    print("SOUNDTRACK OK")
}
