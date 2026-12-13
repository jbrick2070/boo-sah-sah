import Foundation
import os

/// One counter per playback revision. Keep old callbacks on the old counter.
/// Totals cover the revision. Display rates use the most recent two seconds.
final class FilmInterpolationTiming: Sendable {
    struct Stats: Sendable {
        var nativeShown = 0, generatedShown = 0, duplicates = 0, skipped = 0
        var generatedRecent = 0
        var submitted = 0, generatedSubmitted = 0, completed = 0, rendered = 0
        var displayFPS = 0.0, renderFPS = 0.0, p95GapMS = 0.0
    }

    private struct Display: Sendable {
        let time: Double
        var generated: Bool
    }

    private struct State: Sendable {
        var totals = Stats()
        // Two seconds at 240 Hz plus headroom for late callbacks.
        var history: [Display] = []
        var retiredThrough = 0.0

        mutating func present(_ time: Double, generated: Bool) {
            guard time.isFinite, time > 0 else { totals.skipped += 1; return }
            // A callback older than the retained evidence cannot prove a new display.
            guard time > retiredThrough else { totals.duplicates += 1; return }
            var i = history.count
            while i > 0 && history[i - 1].time > time { i -= 1 }
            if i > 0 && history[i - 1].time == time {
                totals.duplicates += 1
                // If the driver reports both at one instant, only credit the
                // source image, regardless of callback order.
                if history[i - 1].generated && !generated {
                    history[i - 1].generated = false
                    totals.generatedShown -= 1
                    totals.nativeShown += 1
                }
                return
            }
            history.insert(Display(time: time, generated: generated), at: i)
            if generated { totals.generatedShown += 1 } else { totals.nativeShown += 1 }
            if history.count > 512 { retiredThrough = history.removeFirst().time }
        }

        func snapshot(at now: Double) -> Stats {
            var stats = totals
            let shown = history.filter { $0.time >= now - 2 && $0.time <= now }
            stats.generatedRecent = shown.count { $0.generated && $0.time > now - 0.5 }
            func rate(_ frames: [Display]) -> Double {
                guard let first = frames.first, let last = frames.last,
                      last.time > first.time, now - last.time < 0.5 else { return 0 }
                return min(Double(frames.count - 1) / (last.time - first.time),
                           Double(frames.count) / (now - first.time))
            }
            stats.displayFPS = rate(shown)
            // Source cadence is measured at the screen. A successful GPU
            // completion alone cannot establish a displayed frame.
            stats.renderFPS = rate(shown.filter { !$0.generated })
            if stats.displayFPS > 0 {
                let gaps = zip(shown, shown.dropFirst()).map { $1.time - $0.time }.sorted()
                stats.p95GapMS = 1000 * gaps[(gaps.count * 95 + 99) / 100 - 1]
            }
            return stats
        }
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func submit(generated: Bool) {
        state.withLock {
            $0.totals.submitted += 1
            if generated { $0.totals.generatedSubmitted += 1 }
        }
    }

    func complete(rendered: Bool) {
        state.withLock {
            $0.totals.completed += 1
            if rendered { $0.totals.rendered += 1 }
        }
    }

    func present(_ seconds: Double, generated: Bool) {
        state.withLock { $0.present(seconds, generated: generated) }
    }

    func snapshot() -> Stats {
        let current = state.withLock { $0 }
        return current.snapshot(at: ProcessInfo.processInfo.systemUptime)
    }

    static func selfTest() -> Bool {
        let probe = FilmInterpolationTiming()
        let start = 10.0, end = start + 1.0 / 60
        for (time, generated) in [(end, true), (start, false), (end, false),
                                  (start + 1.0 / 120, true), (start, true), (0, true), (.nan, true)] {
            probe.submit(generated: generated)
            probe.complete(rendered: !generated)
            probe.present(time, generated: generated)
        }
        let copy = probe.state.withLock { $0 }
        let s = copy.snapshot(at: end)
        guard s.submitted == 7, s.completed == 7, s.rendered == 2, s.generatedSubmitted == 5,
              s.nativeShown == 2, s.generatedShown == 1, s.generatedRecent == 1,
              copy.snapshot(at: end + 0.5).generatedRecent == 0, s.duplicates == 2, s.skipped == 2,
              abs(s.displayFPS - 120) < 0.001, abs(s.renderFPS - 60) < 0.001,
              abs(s.p95GapMS - 1000 / 120) < 0.001, copy.snapshot(at: end + 1).displayFPS == 0
        else { return false }
        var rolling = State()
        for i in 0..<600 { rolling.present(start + Double(i) / 120, generated: i % 2 == 1) }
        rolling.present(start, generated: true)
        return rolling.history.count == 512 && rolling.totals.generatedShown == 300 &&
            rolling.totals.nativeShown == 300 && rolling.totals.duplicates == 1
    }
}
