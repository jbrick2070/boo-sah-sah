import Foundation

enum FilmPlaybackVolume {
    // Windows adjusts by five percentage points and clamps to the unit range.
    static func adjusting(_ value: Float, direction: Int) -> Float {
        guard value.isFinite else { return 0 }
        return min(1, max(0, value + (direction < 0 ? -0.05 : 0.05)))
    }
}

struct NavigationSeekState {
    private(set) var pending: (frame: UInt64, timeline: UInt64)?
    func frame(presented: UInt64) -> UInt64 { pending?.frame ?? presented }
    mutating func requested(frame: UInt64, timeline: UInt64) { pending = (frame, timeline) }
    mutating func acknowledged(timeline: UInt64) {
        if pending?.timeline == timeline { pending = nil }
    }
}

// Source: film_360s.json and findSceneIndexAtSample in src/core/cues.cpp.
// Film positions are 48 kHz samples, independent of the soundtrack position.
struct FilmNavigation {
    struct Scene: Decodable {
        let startSample: UInt64
        let endSample: UInt64
        enum CodingKeys: String, CodingKey { case startSample = "start_sample", endSample = "end_sample" }
    }
    struct Sheet: Decodable {
        let sampleRate: UInt64
        let duration: UInt64
        let scenes: [Scene]
        enum CodingKeys: String, CodingKey { case sampleRate = "sample_rate", duration = "duration_samples", scenes }
    }
    enum InvalidCueSheet: Error { case unsupported }
    let sheet: Sheet
    init(data: Data) throws {
        let sheet = try JSONDecoder().decode(Sheet.self, from: data)
        guard sheet.sampleRate == 48_000, sheet.duration == 360 * 48_000,
              sheet.scenes.count == 7, sheet.scenes.first?.startSample == 0,
              sheet.scenes.last?.endSample == sheet.duration else { throw InvalidCueSheet.unsupported }
        for (index, scene) in sheet.scenes.enumerated() {
            guard scene.startSample < scene.endSample,
                  index == 0 || sheet.scenes[index - 1].endSample == scene.startSample
            else { throw InvalidCueSheet.unsupported }
        }
        self.sheet = sheet
    }
    init(url: URL) throws { try self.init(data: Data(contentsOf: url)) }
    func actTarget(frame: UInt64, direction: Int) -> UInt64 {
        let frame = min(frame, sheet.duration)
        let current = sheet.scenes.firstIndex { frame >= $0.startSample && frame < $0.endSample } ?? sheet.scenes.count - 1
        let next = direction < 0 ? (current + sheet.scenes.count - 1) % sheet.scenes.count : (current + 1) % sheet.scenes.count
        return sheet.scenes[next].startSample
    }
    func offsetTarget(frame: UInt64, samples: Int64) -> UInt64 {
        let start = Int64(min(frame, sheet.duration - 1))
        // Input is internal bounded control constants; clamping prevents the seek
        // from entering the ended state before the actual one-shot end is presented.
        return UInt64(max(0, min(Int64(sheet.duration - 1), start + samples)))
    }
    func stepTarget(frame: UInt64, direction: Int, paused: Bool) -> UInt64? {
        guard paused else { return nil }
        return offsetTarget(frame: frame, samples: direction < 0 ? -800 : 800)
    }
}
