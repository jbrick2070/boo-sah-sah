import AVFoundation
import Foundation

/// The four bundled songs (slots 1...4) and the generated film score (slot 0).
/// The score player is always the film clock and is silent while a song plays; this deck
/// follows the clock's play state, so songs run on through seeks and edition switches.
final class SoundtrackDeck: NSObject, AVAudioPlayerDelegate {
    static let songFiles = ["01_neon_orchid", "02_acid_lotus", "03_velvet_cipher", "04_glass_dragon"]
    static let songTitles = ["Neon Orchid", "Acid Lotus", "Velvet Cipher", "Glass Dragon"]
    static let fadeSeconds = 8.0

    private let audioDirectory: URL
    private(set) var slot = 0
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

    func select(_ newSlot: Int) {
        let count = Self.songFiles.count + 1
        let wrapped = ((newSlot % count) + count) % count
        player?.delegate = nil
        player?.stop()
        player = nil
        slot = wrapped
        if wrapped > 0 {
            let url = audioDirectory.appendingPathComponent(Self.songFiles[wrapped - 1] + ".flac")
            do {
                let song = try AVAudioPlayer(contentsOf: url)
                song.delegate = self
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

    func next() { select(slot + 1) }
    func previous() { select(slot - 1) }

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
        guard finished === player, flag else { return }
        select(slot % Self.songFiles.count + 1)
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

    let missing = SoundtrackDeck(resourcesURL: URL(fileURLWithPath: "/nonexistent"))
    missing.select(3)
    record("missing file falls back", missing.slot == 0 && missing.player == nil, "slot \(missing.slot)")

    if failures > 0 { throw PreviewError("SOUNDTRACK FAIL (\(failures))") }
    print("SOUNDTRACK OK")
}
