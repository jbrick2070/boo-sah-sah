import Metal

/// Owned by the film draw thread. The receiver uses the producer's packed
/// RGB10A2 layout and reads only the canvas chosen for this frame.
final class FilmCleanFeed {
    struct Status {
        let width, height: Int
        let received: UInt64
        let failure: String?
        let connected, active: Bool
    }

    private struct Route: Equatable {
        let width, height: Int
        let scene: String
        let edition: FilmEdition
        let scaled, reducedFlash, reducedMotion: Bool
    }

    private let verify: Bool
    private var route: Route?
    private var sample: UInt64 = 0
    private var sequence: UInt64 = 0
    private var skipped = false
    private(set) var publisher: BSSCleanPublisher?

    init(verify: Bool = false) { self.verify = verify }
    deinit { publisher?.stop() }

    var status: Status {
        let peer = publisher
        let connected = peer?.connected == true
        let delivered = peer?.lastSample ?? 0
        // An ACK from the preceding shot, or a slow/stalled reader, cannot
        // make the new shot appear live. A held frame stays valid indefinitely.
        let active = connected && route != nil && (peer?.lastSequence ?? 0) != 0
            && delivered <= sample && sample - delivered <= UInt64(TaipeiSampleRate) / 4
        return Status(width: route?.width ?? 0, height: route?.height ?? 0,
                      received: peer?.receivedCount ?? 0, failure: peer?.failureReason,
                      connected: connected, active: active)
    }

    // When playback is paused during XPC setup or an older GPU read, submit
    // the held picture once when the slot becomes free. Never poll by drawing.
    var needsHeldFrame: Bool { skipped && publisher?.ready == true }

    func invalidate() {
        publisher?.invalidate()
        skipped = false
    }

    func stop() {
        publisher?.stop()
        publisher = nil
        route = nil
        skipped = false
    }

    func record(_ command: MTLCommandBuffer, clean: MTLTexture, seconds: Float, scene: String,
                edition: FilmEdition, scaled: Bool, live: FilmLiveControls?) {
        let current = Route(width: clean.width, height: clean.height, scene: scene, edition: edition,
                            scaled: scaled, reducedFlash: live?.reducedFlash == true,
                            reducedMotion: live?.reducedMotion == true)
        let position = UInt64(max(0, Double(seconds) * Double(TaipeiSampleRate)).rounded(.down))
        if current.width != route?.width || current.height != route?.height {
            stop()
            publisher = BSSCleanPublisher(device: clean.device, width: current.width,
                                          height: current.height, verify: verify)
        } else if current != route || position < sample || position - sample > UInt64(TaipeiSampleRate) / 2 {
            invalidate()
        }
        route = current
        sample = position
        sequence &+= 1
        skipped = publisher?.publish(texture: clean, commandBuffer: command,
                                     sequence: sequence, sample: sample) != true
    }
}
