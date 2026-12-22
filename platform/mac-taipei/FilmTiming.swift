import Foundation
import os

/// Start-up stages for `--profile`, `--profile-film` and timed runs (`--duration`). Recording is a clock read per
/// stage; nothing is printed on an ordinary launch and nothing here reaches the picture.
enum StartupTrace {
    private struct Stage { let name: String; let start, end: UInt64 }
    private static let stages = OSAllocatedUnfairLock(initialState: [Stage]())

    @discardableResult static func span<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
        let start = DispatchTime.now().uptimeNanoseconds
        defer { record(name, since: start) }
        return try body()
    }

    static func record(_ name: String, since start: UInt64) {
        let end = DispatchTime.now().uptimeNanoseconds
        stages.withLock { $0.append(Stage(name: name, start: start, end: end)) }
    }

    /// Time the kernel spent before `main` (exec, dyld), from the process start time.
    private static func beforeMain(_ launch: UInt64) -> Double {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return 0 }
        let started = Double(info.kp_proc.p_starttime.tv_sec) + Double(info.kp_proc.p_starttime.tv_usec) / 1e6
        let sinceMain = Double(DispatchTime.now().uptimeNanoseconds &- launch) / 1e9
        return max(0, Date().timeIntervalSince1970 - sinceMain - started) * 1000
    }

    /// One line per stage name: when it first began, how long it covered on the clock and how much work it summed.
    static func report(launch: UInt64, through label: String) {
        let now = DispatchTime.now().uptimeNanoseconds
        func ms(_ t: UInt64) -> Double { Double(t &- launch) / 1e6 }
        let all = stages.withLock { $0 }
        var order: [String] = []
        var groups: [String: [Stage]] = [:]
        for stage in all {
            if groups[stage.name] == nil { order.append(stage.name) }
            groups[stage.name, default: []].append(stage)
        }
        print(String(format: "startup | before main %.1f ms | %@ %.1f ms after main", beforeMain(launch), label, ms(now)))
        for name in order.sorted(by: { groups[$0]!.map(\.start).min()! < groups[$1]!.map(\.start).min()! }) {
            let group = groups[name]!
            let first = group.map(\.start).min()!, last = group.map(\.end).max()!
            let work = group.reduce(0.0) { $0 + Double($1.end - $1.start) / 1e6 }
            print(String(format: "startup | %8.1f ms | span %8.1f ms | work %8.1f ms | %3d x | %@",
                         ms(first), Double(last - first) / 1e6, work, group.count, name))
        }
        fflush(stdout)
    }
}

/// Set-up work that starts at once on another thread. `value()` waits for it and rethrows its error, so a failure is
/// reported exactly where the serial code would have reported it.
final class Background<Value>: @unchecked Sendable {
    private let done = DispatchGroup()
    private var result: Result<Value, Error>!   // written once, before `done` is left; read only after it

    init(_ work: @escaping () throws -> Value) {
        done.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            // Dispatch does not promise when it drains a worker thread's own pool; upload buffers are let go here.
            self.result = autoreleasepool { Result(catching: work) }
            self.done.leave()
        }
    }

    func value() throws -> Value {
        done.wait()
        return try result.get()
    }
}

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

/// Timed runs need a record for the whole film even when H hides the HUD.
/// Keep source time paired with its drawable. Callbacks may arrive out of order
/// and a skipped drawable can report zero even after successful GPU completion.
final class FilmPresentationAudit: Sendable {
    private struct Frame: Sendable {
        let film: Double
        var presented: Double?
    }
    private struct State: Sendable {
        var frames = [Frame]()
        var callbacks = 0
        var completed = 0
        var lastFilmTime = -1.0
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    func submit(film: Double) -> Int {
        state.withLock {
            $0.frames.append(Frame(film: film))
            return $0.frames.count - 1
        }
    }

    func complete() { state.withLock { $0.completed += 1 } }

    func present(_ ticket: Int, at seconds: Double) {
        state.withLock { s in
            guard s.frames[ticket].presented == nil else { return }
            let t = seconds.isFinite && seconds > 0 ? seconds : 0
            s.frames[ticket].presented = t
            s.callbacks += 1
            if t > 0 { s.lastFilmTime = max(s.lastFilmTime, s.frames[ticket].film) }
        }
    }

    var drained: Bool {
        state.withLock { $0.completed == $0.frames.count && $0.callbacks == $0.frames.count }
    }

    func reached(_ end: Double) -> Bool { state.withLock { $0.lastFilmTime >= end } }

    struct Report {
        let submitted, completed, missing, skipped, duplicates, distinct: Int
        let fps, maxGap, p95Gap, firstFilm, lastFilm, largestFilmGap: Double
        let rewound: Bool

        func issue(from start: Double, through end: Double?, requireEnd: Bool) -> String? {
            if completed != submitted || missing > 0 { return "Timed out waiting for Metal completions or presentation callbacks." }
            if distinct == 0 { return "No positive drawable presentation timestamp." }
            // Input simulations intentionally jump the playhead.
            if let end {
                if firstFilm - start >= 1 || end - lastFilm >= 1 || largestFilmGap >= 1 || rewound {
                    return "Presented film coverage was discontinuous or stopped early."
                }
                if requireEnd && lastFilm < end { return "The end frame was never presented." }
            }
            return nil
        }
    }

    func report() -> Report {
        let s = state.withLock { $0 }
        let shown = s.frames.filter { ($0.presented ?? 0) > 0 }.sorted {
            if $0.presented == $1.presented { return $0.film < $1.film }
            return $0.presented! < $1.presented!
        }
        var gaps = [Double](), filmGap = 0.0, rewound = false
        var last = 0.0, previousFilm = shown.first?.film ?? 0
        for frame in shown {
            guard let t = frame.presented, t != last else { continue }
            if last > 0 { gaps.append(t - last) }
            let delta = frame.film - previousFilm
            filmGap = max(filmGap, delta)
            if delta < -0.001 { rewound = true }
            previousFilm = frame.film
            last = t
        }
        gaps.sort()
        let span = last - (shown.first?.presented ?? 0)
        let distinct = shown.isEmpty ? 0 : gaps.count + 1
        return Report(submitted: s.frames.count, completed: s.completed, missing: s.frames.count - s.callbacks,
                      skipped: s.callbacks - shown.count, duplicates: shown.count - distinct, distinct: distinct,
                      fps: span > 0 ? Double(gaps.count) / span : 0, maxGap: gaps.last ?? 0,
                      p95Gap: gaps.isEmpty ? 0 : gaps[(gaps.count * 95 + 99) / 100 - 1],
                      firstFilm: shown.first?.film ?? 0, lastFilm: previousFilm, largestFilmGap: filmGap, rewound: rewound)
    }

    static func selfTest() -> Bool {
        let a = FilmPresentationAudit()
        func add(_ t: Double) -> Int { let ticket = a.submit(film: t); a.complete(); return ticket }
        func issue() -> String? { a.report().issue(from: 0, through: 1, requireEnd: true) }
        let start = add(0)
        guard !a.drained, issue() != nil else { return false }
        a.present(start, at: 0)
        guard a.drained, issue() != nil else { return false }
        let first = add(0), middle = add(0.5)
        a.present(middle, at: 5.5)
        a.present(first, at: 5)
        a.present(add(0.5), at: 5.5)
        a.present(add(1), at: .nan)
        guard issue() != nil, !a.reached(1) else { return false }
        a.present(add(1), at: 6)
        let r = a.report()
        guard issue() == nil, a.drained, a.reached(1), r.distinct == 3, r.skipped == 2, r.duplicates == 1,
              r.fps == 2, r.p95Gap == 0.5, r.maxGap == 0.5 else { return false }
        a.present(add(2.5), at: 7.5)
        guard a.report().issue(from: 0, through: 2.5, requireEnd: true) != nil else { return false }
        a.present(add(0), at: 8)
        return a.report().rewound
    }
}
