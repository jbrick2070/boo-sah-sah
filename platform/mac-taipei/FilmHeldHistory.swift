import CryptoKit
import Metal

/// History belongs to a stable evaluated picture, independent of which instance
/// ring slot and acceleration structure the current command happens to use.
struct FilmHeldHistory {
    static let limit = 4096

    struct Key: Equatable {
        let catalogue: ObjectIdentifier
        let scene: String
        let seconds: Double
        let edition: FilmEdition
        let outputWidth, outputHeight: Int
        let tensor, scaled: Bool
        let inputs: SHA256.Digest

        init(frame: BooFilmFrameView, scene: String, seconds: Double, edition: FilmEdition,
             outputWidth: Int, outputHeight: Int, tensor: Bool, scaled: Bool,
             snapshot: FilmRayReceiverAtlas.Snapshot, patches: [FilmRayReceiverAtlas.AppliedPatch],
             staged: MTLBuffer, rest: UnsafeRawPointer) {
            catalogue = ObjectIdentifier(snapshot.catalogue)
            self.scene = scene
            self.seconds = seconds
            self.edition = edition
            self.outputWidth = outputWidth
            self.outputHeight = outputHeight
            self.tensor = tensor
            self.scaled = scaled

            var hash = SHA256()
            func add<T>(_ value: T) {
                withUnsafeBytes(of: value) { hash.update(bufferPointer: $0) }
            }
            // Hash the actual input bytes before introducing this sample's
            // jitter. Don't include a Metal object address or C struct padding.
            add(frame.scene_constants)
            add(frame.draw_constants)
            add(frame.siren_params)
            add(snapshot.tableCount)
            hash.update(bufferPointer: UnsafeRawBufferPointer(start: snapshot.instanceTable.contents(),
                                                            count: snapshot.tableCount * 112))
            snapshot.included.withUnsafeBytes { hash.update(bufferPointer: $0) }
            func addBatches(_ first: UnsafePointer<BooFilmDrawBatch>?, _ count: UInt32) {
                add(count)
                guard let first else { return }
                for b in UnsafeBufferPointer(start: first, count: Int(count)) {
                    add(SIMD4(b.first, b.count, b.index_count, b.mesh_id))
                    let flags: UInt8 = (b.cutout ? 1 : 0) | (b.two_sided ? 2 : 0) | (b.media_facade ? 4 : 0)
                    add(flags | (b.primary_glass ? 8 : 0))
                }
            }
            addBatches(frame.batches, frame.batch_count)
            addBatches(frame.glass_batches, frame.glass_batch_count)
            // The first draw after leaving a cloth cue restores the rest
            // vertices once. The next draw has the same pose without a blit.
            // Include only differences from rest, plus the TLAS coverage above.
            var offset = 0
            for patch in patches {
                let bytes = patch.vertexCount * 64
                let source = staged.contents().advanced(by: offset)
                offset += bytes
                if memcmp(source, rest.advanced(by: patch.firstVertex * 64), bytes) == 0 { continue }
                add(patch.firstVertex)
                add(patch.vertexCount)
                hash.update(bufferPointer: UnsafeRawBufferPointer(start: source, count: bytes))
            }
            inputs = hash.finalize()
        }
    }

    private var key: Key?
    private var last: MTLCommandBuffer?
    private(set) var samples = 0

    // Never enqueue a stream of expensive samples ahead of UI/transport input.
    var canAdvance: Bool { samples > 0 && samples < Self.limit && last?.status == .completed }
    var pending: Bool {
        guard let status = last?.status else { return false }
        return status == .committed || status == .scheduled || status == .enqueued
    }

    func prior(for next: Key, command: MTLCommandBuffer) -> Int {
        guard key == next, let last, last.commandQueue === command.commandQueue,
              last.status == .completed else { return 0 }
        return min(samples, Self.limit - 1)
    }

    mutating func record(_ next: Key, prior: Int, command: MTLCommandBuffer) {
        key = next
        last = command
        samples = prior + 1
    }
}
