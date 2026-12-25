import CoreML
import Metal

/// The original 16 → 64 → 32 → (5 + 5) network. Device eligibility never
/// proves where an individual prediction executed.
final class MadameN {
    private let model: MLModel
    private let input: MLMultiArray
    private let provider: MLDictionaryFeatureProvider

    static func configuration() -> MLModelConfiguration {
        let config = MLModelConfiguration()
        config.computeUnits = .cpuAndNeuralEngine
        config.modelDisplayName = "Boo Sah Sah • Madame N"
        return config
    }

    init(url: URL) throws {
        model = try MLModel(contentsOf: url, configuration: Self.configuration())
        input = try MLMultiArray(shape: [16], dataType: .double)
        provider = try MLDictionaryFeatureProvider(dictionary: ["features": MLFeatureValue(multiArray: input)])
    }

    func predict(_ features: [Float]) throws -> [Float] {
        guard features.count == 16, features.allSatisfy(\.isFinite) else {
            throw PreviewError("Invalid Madame N features.")
        }
        for i in features.indices { input[i] = NSNumber(value: features[i]) }
        let prediction = try model.prediction(from: provider)
        guard let output = prediction.featureValue(for: "director_out")?.multiArrayValue,
              output.count == 10 else { throw PreviewError("Invalid Madame N output shape.") }
        let values = (0..<10).map { output[$0].floatValue }
        guard Self.valid(values) else { throw PreviewError("Invalid Madame N output values.") }
        return values
    }

    static func valid(_ values: [Float]) -> Bool {
        guard values.count == 10, values.allSatisfy(\.isFinite) else { return false }
        let probabilities = values.prefix(5)
        return probabilities.allSatisfy { (-0.01...1.01).contains($0) }
            && (0.95...1.05).contains(probabilities.reduce(0, +))
    }
}

/// Only the draw thread advances the baseline and applies the resulting
/// snapshot. Loading and inference share one serial queue and one reservation.
final class FilmDirector {
    struct Mood: Equatable {
        let bloom, iris, tension, spectral, cut: Float
        let category: Int
        let inferred: Bool
    }

    enum Status { case scripted, active, unavailable }
    private struct Sample {
        let seconds: Double
        let submitted: TimeInterval
        let output: [Float]
    }

    private let url: URL
    private let seed: UInt64
    private let worker: DispatchQueue
    private var model: MadameN? // worker only
    private let baseline = boo_director_create()
    private var previousTime: Double?
    private var previousEdition: FilmEdition?
    private var lastRequest = -Double.infinity
    private var lastCategoryChange = 0.0
    private var smoothed: Mood?
    var timeForGate: TimeInterval?

    private let lock = NSLock()
    private var pending = false
    private var epoch: UInt64 = 0
    private var latest: Sample?
    private var failure: String?
    private var consumed = false
    private var predictions = 0

    init(url: URL, seed: UInt64, worker: DispatchQueue = DispatchQueue(label: "boo.film.madame-n", qos: .userInitiated)) {
        self.url = url
        self.seed = seed
        self.worker = worker
    }

    deinit { boo_director_destroy(baseline) }

    var status: Status {
        guard baseline != nil else { return .unavailable }
        return lock.withLock { failure != nil ? .unavailable : (consumed ? .active : .scripted) }
    }
    var completed: Int { lock.withLock { predictions } }
    var isBusy: Bool { lock.withLock { pending } }

    func reset() {
        previousTime = nil
        smoothed = nil
        lastRequest = -Double.infinity
        lock.withLock {
            epoch &+= 1
            latest = nil
            consumed = false
        }
    }

    private func schedule(_ features: [Float], seconds: Double, now: TimeInterval) {
        guard now - lastRequest >= 0.2 else { return }
        let generation: UInt64? = lock.withLock {
            guard !pending, failure == nil else { return nil }
            pending = true
            return epoch
        }
        guard let generation else { return }
        lastRequest = now
        worker.async { [self] in
            autoreleasepool {
                defer { lock.withLock { pending = false } }
                do {
                    if model == nil { model = try MadameN(url: url) }
                    guard let model else { return }
                    let output = try model.predict(features)
                    lock.withLock {
                        guard generation == epoch else { return }
                        latest = Sample(seconds: seconds, submitted: now, output: output)
                        predictions += 1
                    }
                } catch {
                    lock.withLock {
                        guard generation == epoch else { return }
                        latest = nil
                        failure = String(describing: error)
                    }
                    fputs("Madame N using scripted fallback: \(error)\n", stderr)
                }
            }
        }
    }

    // Use only an earlier, completed prediction. A late worker never blocks
    // the draw thread, even across seeks, and cannot refill a retired epoch.
    func evaluate(seconds: Double, edition: FilmEdition, envelope: Float?, playing: Bool,
                  now: TimeInterval? = nil) -> Mood? {
        let now = now ?? timeForGate ?? ProcessInfo.processInfo.systemUptime
        let step = seconds - (previousTime ?? seconds)
        if previousEdition != edition || step < 0 || step > 0.25 { reset() }
        previousEdition = edition
        guard boo_director_eligible(seconds) else {
            if previousTime != nil { reset() }
            return nil
        }
        guard playing else { return smoothed }
        let initial = previousTime == nil
        let dt = initial || step <= 0 ? 1.0 / 60 : min(step, 0.1)
        var features = [Float](repeating: 0, count: 16)
        var category: UInt32 = 0
        guard boo_director_input(baseline, seconds, edition == .midnight ? 1 : 0, seed, initial,
                                 dt, envelope ?? -1, &features, &category) else {
            if !initial { reset() }
            return nil
        }
        previousTime = seconds
        if initial { lastCategoryChange = seconds }
        let sample = lock.withLock { latest }
        schedule(features, seconds: seconds, now: now)
        let raw = sample.flatMap {
            now - $0.submitted <= 1 && seconds >= $0.seconds && seconds - $0.seconds <= 1 ? $0.output : nil
        }
        // Exact scripted output until the first result. Once applied, ease
        // back to the moving baseline if the worker stalls or fails.
        guard raw != nil || smoothed != nil else { return nil }

        // Match AsyncDirectorController's five followers and 1.5 s category hold.
        let alpha = Float(1 - exp(-6 * dt))
        func follow(_ current: Float?, _ i: Int) -> Float {
            let start = current ?? features[10 + i]
            let target = min(1, max(0, raw?[5 + i] ?? features[10 + i]))
            return start + (target - start) * alpha
        }
        var selected = smoothed?.category ?? Int(category)
        let best = raw.map { scores in (1..<5).reduce(0) { scores[$1] > scores[$0] ? $1 : $0 } } ?? Int(category)
        if selected != best && seconds - lastCategoryChange >= 1.5 {
            selected = best
            lastCategoryChange = seconds
        }
        let mood = Mood(bloom: follow(smoothed?.bloom, 0), iris: follow(smoothed?.iris, 1),
                        tension: follow(smoothed?.tension, 2), spectral: follow(smoothed?.spectral, 3),
                        cut: follow(smoothed?.cut, 4), category: selected, inferred: raw != nil)
        smoothed = mood
        return mood
    }

    func observe(_ command: MTLCommandBuffer, applied: Bool) {
        let generation = lock.withLock { epoch }
        command.addCompletedHandler { [weak self] completed in
            guard let self else { return }
            let used = applied && completed.status == .completed
            self.lock.withLock { if self.epoch == generation { self.consumed = used } }
        }
    }
}
