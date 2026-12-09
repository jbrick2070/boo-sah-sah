import Foundation

// An isolated policy, not connected to the player. Every drawable remains in
// the audit; this only protects the first film sample and user pause intent.
struct StartupGate {
    enum State { case waiting, released, cancelled }
    private(set) var state: State = .waiting
    private(set) var wantsPlayback = true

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
    mutating func cancel() { if state == .waiting { state = .cancelled } }
}
