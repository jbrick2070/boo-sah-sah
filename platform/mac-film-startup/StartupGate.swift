import Foundation

// Every drawable remains in the audit; this only protects the first film
// sample and the user's pause/seek intent before the first presentation.
struct StartupGate {
    enum State { case waiting, released, cancelled }
    private(set) var state: State = .waiting
    private(set) var wantsPlayback = true
    private var deferredFrame: UInt64?

    // During startup callers keep the film clock paused and output silent.
    // Once released, the owner routes future play/pause normally.
    mutating func toggleBeforePresentation() {
        guard state == .waiting else { return }
        wantsPlayback.toggle()
    }
    // A zero, negative or non-finite timestamp never proves presentation.
    // The Boolean result tells the caller to restore output and set the actual
    // transport pause from wantsPlayback, exactly once on its owner thread.
    mutating func observePresentedTime(_ timestamp: Double) -> Bool {
        guard state == .waiting, timestamp.isFinite, timestamp > 0 else { return false }
        state = .released
        return true
    }
    // Returns true when the caller must defer the seek; latest request wins.
    mutating func deferSeek(_ frame: UInt64) -> Bool {
        guard state == .waiting else { return false }
        deferredFrame=frame;return true
    }
    mutating func takeDeferredSeek() -> UInt64? {
        guard state == .released else { return nil }
        defer { deferredFrame=nil }
        return deferredFrame
    }
    mutating func cancel() { deferredFrame=nil;state = .cancelled }
}
