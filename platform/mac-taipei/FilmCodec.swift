import Metal
import Foundation

/// The draw thread owns the route and selects at most one decoded image.
/// The worker owns VideoToolbox. A slow encode drops inputs, never queues draws.
final class FilmCodec {
    private struct Route: Equatable {
        let scene: String
        let width, height, outputWidth, outputHeight: Int
        let flags: UInt32
        let reducedFlash, reducedMotion: Bool
    }

    struct Frame {
        let output: FilmVideoSession.Output
        let sample: Int64
        let submitted: TimeInterval
        let workerMS: Double
    }

    enum Status { case idle, fallback, unavailable, hardware }
    private final class Slot {
        weak var pending: Ticket?
        var input: FilmVideoSession.Input?
    }
    private final class Ticket {
        let slot: Slot
        init(_ slot: Slot) { self.slot = slot }
    }
    private let function: MTLFunction?
    private let worker = DispatchQueue(label: "boo.film.h264", qos: .userInitiated)
    private var session: FilmVideoSession?   // worker only
    private var lastEncodedEpoch: UInt64?   // worker only

    // Only scalar and ownership changes under the lock, never a codec or Metal call.
    private let lock = NSLock()
    // While the worker processes one surface, the next draw can fill the
    // other. No additional recording is admitted until a slot retires.
    private let slots = [Slot(), Slot()]
    private var latest: Frame?
    private var epoch: UInt64 = 0
    private var failed: String?
    private var hardware = false

    private var route: Route?               // draw thread only
    private var active = false
    private var requested = false
    private var previousSample: Int64 = 0
    private(set) var selected: Frame?
    var playing = true
    var timeForGate: TimeInterval?

    init(function: MTLFunction?) { self.function = function }

    var sampledHardware: Bool { lock.withLock { hardware } }
    var failure: String? { lock.withLock { failed } }
    var pendingCount: Int { lock.withLock { slots.filter { $0.pending != nil }.count } }
    var isBusy: Bool { pendingCount != 0 }
    var status: Status {
        guard requested else { return .idle }
        return lock.withLock {
            if hardware { return .hardware }
            return failed == nil ? .fallback : .unavailable
        }
    }

    /// A seek or change in content invalidates outstanding results, but never
    /// authorizes a second writer to use the same input surface.
    func invalidate() {
        route = nil
        selected = nil
        lock.withLock {
            epoch &+= 1
            latest = nil
            hardware = false
        }
    }

    func stop() {
        guard active else { return }
        active = false
        invalidate()
        lock.withLock { for slot in slots { slot.input = nil } }
        worker.async {
            self.session = nil
            self.lastEncodedEpoch = nil
        }
    }

    /// Gate only. Force the worst ordering, where the worker has destroyed
    /// the codec session before the recorded draw gets a chance to run.
    func confirmStoppedForGate() -> Bool { worker.sync { session == nil } }

    private func submit(_ ticket: Ticket, generation: UInt64, prepared: FilmVideoSession.Input?,
                        sample: Int64, submitted: TimeInterval) {
        worker.async {
            autoreleasepool {
                let slot = ticket.slot
                defer { self.lock.withLock { if slot.pending === ticket { slot.pending = nil } } }
                do {
                    guard self.lock.withLock({ generation == self.epoch && self.failed == nil &&
                        (self.latest?.submitted ?? 0) <= submitted }) else { return }
                    if self.session == nil, let function = self.function {
                        self.session = try FilmVideoSession(function: function)
                    }
                    guard let session = self.session else { throw PreviewError("Missing filmCodec709 kernel.") }
                    var decoded: Frame?
                    if let prepared {
                        let start = ProcessInfo.processInfo.systemUptime
                        let result = try session.process(prepared, keyFrame: generation != self.lastEncodedEpoch)
                        self.lastEncodedEpoch = generation
                        decoded = Frame(output: result, sample: sample, submitted: submitted,
                            workerMS: (ProcessInfo.processInfo.systemUptime - start) * 1000)
                    }
                    let next = try session.nextInput()
                    self.lock.withLock {
                        if generation == self.epoch {
                            if let decoded { self.latest = decoded }
                            slot.input = next
                        } else if prepared != nil {
                            // Never write a submitted pixel buffer again, even after a seek.
                            slot.input = nil
                        }
                    }
                } catch {
                    self.lastEncodedEpoch = nil
                    let skipped = error is FilmVideoSession.Skipped
                    if !skipped { self.session = nil }
                    let report = self.lock.withLock {
                        slot.input = nil
                        self.latest = nil
                        guard generation == self.epoch, !skipped else { return false }
                        self.failed = String(describing: error)
                        return true
                    }
                    if report { fputs("Signal Hijack using shader fallback: \(error)\n", stderr) }
                }
            }
        }
    }

    func record(_ command: MTLCommandBuffer, clean: MTLTexture, constants: BooFilmPresentConstants,
                sample: Int64, scene: String, live: FilmLiveControls?) -> MTLTexture? {
        let flags = constants.hud_flags
        let full = flags & (1 << 12) != 0
        let inset = flags & (1 << 18) != 0 && constants.letterbox_rect.2 >= 640
        requested = full || inset
        guard playing, requested, clean.pixelFormat == .rgb10a2Unorm else {
            stop()
            return nil
        }
        active = true
        let size = constants.swapchain_and_canvas
        // MetalFX runs before the handoff. Auto can change internal resolution
        // while both the clean input and the destination keep the same size.
        let key = Route(scene: scene, width: clean.width, height: clean.height,
                        outputWidth: Int(size.0), outputHeight: Int(size.1), flags: flags,
                        reducedFlash: live?.reducedFlash ?? false,
                        reducedMotion: live?.reducedMotion ?? false)
        let maxGap = Int64(TaipeiSampleRate) / 10
        if route != key || sample < previousSample || sample - previousSample > maxGap {
            invalidate()
            route = key
        }
        previousSample = sample
        let now = timeForGate ?? ProcessInfo.processInfo.systemUptime
        lock.lock()
        let generation = epoch
        let available = failed == nil ? slots.first { $0.pending == nil } : nil
        let ticket = available.map(Ticket.init)
        let prepared = available?.input
        available?.pending = ticket
        let frame = latest
        lock.unlock()

        // The sole strong owner of a recorded ticket is the command, then
        // the worker. If a later HUD pass throws before commit, dropping the
        // command releases the reservation without handing pixels to VT.
        if let ticket {
            if let prepared {
                if prepared.record(command, clean: clean) {
                    command.addCompletedHandler { [self] completed in
                        guard completed.status == .completed else { return }
                        submit(ticket, generation: generation, prepared: prepared, sample: sample, submitted: now)
                    }
                }
            } else {
                submit(ticket, generation: generation, prepared: nil, sample: sample, submitted: now)
            }
        }

        selected = frame.flatMap {
            sample >= $0.sample && sample - $0.sample <= maxGap && now - $0.submitted <= 0.1 ? $0 : nil
        }
        // Keep the pixel buffer AND the CVMetalTexture alive through the last
        // read. Report actual consumption only after a successful GPU command.
        command.addCompletedHandler { [self, sampled = selected] completed in
            let drawn = completed.status == .completed && sampled != nil
            lock.withLock { if epoch == generation { hardware = drawn } }
            withExtendedLifetime(sampled) {}
        }
        return selected?.output.rgb.texture
    }
}
