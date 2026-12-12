import Foundation
import os

/// HUD samples only. Metal's drawable callbacks can arrive on a different
/// thread, out of order, and can report a skipped presentation (time zero).
final class FilmTiming: Sendable {
    struct Stats: Sendable {
        let renderFPS, displayFPS: Double?
        let cpuMS, gpuMS, gpuP95: Double?
    }

    private struct Frame: Sendable {
        let time, cpu, gpu: Double
    }

    // Enough for two seconds at 240 Hz. Recording only replaces existing slots.
    private struct Ring<Element: Sendable>: Sendable {
        private(set) var values: [Element]
        private var next = 0
        private(set) var count = 0

        init(_ empty: Element) { values = Array(repeating: empty, count: 512) }

        mutating func add(_ element: Element) {
            values[next] = element
            next = (next + 1) % values.count
            count = min(count + 1, values.count)
        }

        mutating func clear() { next = 0; count = 0 }
    }

    private struct Window: Sendable {
        var frames = Ring(Frame(time: 0, cpu: 0, gpu: 0))
        var presentations = Ring(0.0)
        var since = 0.0

        mutating func reset(at now: Double) {
            frames.clear()
            presentations.clear()
            since = now
        }

        // The usual (N - 1) / span, capped by the observed rate if new
        // callbacks stop. Never substitute completion times for display times.
        private func rate(_ n: Int, _ first: Double, _ last: Double, _ now: Double) -> Double? {
            guard n > 1, last > first else { return nil }
            return min(Double(n - 1) / (last - first), Double(n) / (now - first))
        }

        func snapshot(at now: Double) -> Stats {
            let start = max(since, now - 2)
            var cpu = [Double](), gpu = [Double](), shown = [Double]()
            var first = now, last = 0.0, count = 0
            for frame in frames.values.prefix(frames.count) where (start...now).contains(frame.time) {
                if frame.cpu.isFinite && frame.cpu > 0 { cpu.append(frame.cpu) }
                if frame.gpu.isFinite && frame.gpu > 0 { gpu.append(frame.gpu) }
                first = min(first, frame.time)
                last = max(last, frame.time)
                count += 1
            }
            for t in presentations.values.prefix(presentations.count) where (start...now).contains(t) {
                shown.append(t)
            }
            shown.sort()
            var previous = 0.0, distinct = 0
            for t in shown where t != previous {
                previous = t
                distinct += 1
            }
            cpu.sort()
            gpu.sort()
            func median(_ values: [Double]) -> Double? {
                guard !values.isEmpty else { return nil }
                return (values[(values.count - 1) / 2] + values[values.count / 2]) / 2
            }
            return Stats(renderFPS: rate(count, first, last, now),
                         displayFPS: rate(distinct, shown.first ?? now, previous, now),
                         cpuMS: median(cpu), gpuMS: median(gpu),
                         gpuP95: gpu.isEmpty ? nil : gpu[(gpu.count * 95 + 99) / 100 - 1])
        }
    }

    private let window = OSAllocatedUnfairLock(initialState: Window())

    func reset() {
        window.withLock { $0.reset(at: ProcessInfo.processInfo.systemUptime) }
    }

    func record(cpuMS: Double, gpuMS: Double) {
        window.withLock {
            $0.frames.add(Frame(time: ProcessInfo.processInfo.systemUptime, cpu: cpuMS, gpu: gpuMS))
        }
    }

    func present(_ seconds: Double) {
        guard seconds > 0, seconds.isFinite else { return }
        window.withLock { $0.presentations.add(seconds) }
    }

    func snapshot() -> Stats {
        window.withLock { $0.snapshot(at: ProcessInfo.processInfo.systemUptime) }
    }

    static func selfTest() -> Bool {
        let timing = FilmTiming()
        timing.window.withLock { w in
            for i in 1...20 {
                w.frames.add(Frame(time: 100 + Double(i) / 10, cpu: Double(i), gpu: Double(i * 2)))
            }
        }
        timing.present(0)
        timing.present(.nan)
        let initial = timing.window.withLock { $0.snapshot(at: 102) }
        guard abs((initial.renderFPS ?? 0) - 10) < 0.001, initial.displayFPS == nil,
              initial.cpuMS == 10.5, initial.gpuMS == 21, initial.gpuP95 == 38 else { return false }
        for t in [102.0, 101, 101, 101.5] { timing.present(t) }
        guard timing.window.withLock({ $0.snapshot(at: 102) }).displayFPS == 2 else { return false }
        return timing.window.withLock { w in
            let expired = w.snapshot(at: 105)
            guard expired.renderFPS == nil, expired.displayFPS == nil, expired.gpuP95 == nil else { return false }
            w.reset(at: 106)
            w.presentations.add(105.9) // Late callback from before reset
            w.presentations.add(106.1)
            for i in 0..<600 {
                w.frames.add(Frame(time: 106 + Double(i) / 500, cpu: .nan, gpu: 0))
            }
            let end = w.snapshot(at: 107.2)
            return end.renderFPS != nil && end.displayFPS == nil && end.cpuMS == nil
                && end.gpuMS == nil && end.gpuP95 == nil && w.frames.count == 512
        }
    }
}
