import Foundation

// The full-film SIREN phase uses the active authored cue's deterministic
// seed, not the separate 60-second Taipei preview's cue seed.
struct FilmTensorCueSheet {
    private struct Sheet: Decodable {
        struct Cue: Decodable { let id: String; let start_sample: Int64; let end_sample: Int64 }
        let seed: UInt64; let sample_rate: Int64; let duration_samples: Int64; let edition: String; let scenes: [Cue]
    }
    private let cues: [(start: Int64, end: Int64, seed: UInt32)]
    private let duration: Int64

    init(url: URL) throws {
        let sheet = try JSONDecoder().decode(Sheet.self, from: Data(contentsOf: url))
        guard sheet.sample_rate == 48000, sheet.duration_samples == 360 * 48000,
              sheet.edition == "family", sheet.scenes.count == 7 else {
            throw NSError(domain: "FilmTensorCueSheet", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid Family film cue sheet"])
        }
        var end: Int64 = 0
        var rows: [(start: Int64, end: Int64, seed: UInt32)] = []
        for (index, cue) in sheet.scenes.enumerated() {
            guard !cue.id.isEmpty, cue.start_sample == end, cue.end_sample > cue.start_sample,
                  cue.end_sample <= sheet.duration_samples else {
                throw NSError(domain: "FilmTensorCueSheet", code: 2, userInfo: [NSLocalizedDescriptionKey: "Invalid film cue boundaries"])
            }
            // Identical unsigned overflow and UTF-8 byte processing to cue_seed.hpp.
            var hash = sheet.seed ^ (0x9E3779B97F4A7C15 &* UInt64(index + 1))
            for byte in cue.id.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001B3 }
            rows.append((cue.start_sample, cue.end_sample, UInt32(truncatingIfNeeded: hash)))
            end = cue.end_sample
        }
        guard end == sheet.duration_samples else {
            throw NSError(domain: "FilmTensorCueSheet", code: 3, userInfo: [NSLocalizedDescriptionKey: "Incomplete film cue sheet"])
        }
        self.cues = rows
        self.duration = sheet.duration_samples
    }

    func seed(sample: Int64) -> UInt32 {
        let position = min(max(sample, 0), duration - 1)
        return cues.first(where: { position >= $0.start && position < $0.end })!.seed
    }
}
