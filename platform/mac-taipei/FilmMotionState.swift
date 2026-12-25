import Metal
import simd

extension BooFilmFrameView {
    /// 60 fps frame number, as src/render/trilogy_renderer.cpp counts it. Taken from film_time, a float, some frames
    /// came out one too low: 256.05 s gave 15,362.
    var frameNumber: UInt32 { UInt32(clamping: max(0, film_sample) * 60 / Int64(TaipeiSampleRate)) }
    var exactSeconds: Double { Double(film_sample) / Double(TaipeiSampleRate) }
}

/// The scene bridge lends pointers only until the next evaluation. Own the last
/// submitted camera, world rows and animated local positions independently.
final class FilmMotionState {
    struct Frame {
        var previous: BooFilmSceneConstants
        let previousTransforms, previousDeforms: MTLBuffer
        let reset: Bool
        let seconds: Float // film time since the previous frame, 0 after a reset
        let matched, deformed: Int
    }

    private struct World {
        // First 48 bytes of InstanceData. Zero rows signal a newly visible actor.
        var x, y, z: SIMD4<Float>
        static let missing = World(x: .zero, y: .zero, z: .zero)
    }

    /// Follows a frame's command without keeping it alive: a frame that is recorded and then dropped must give
    /// back what it reserved, such as a codec surface.
    private final class Submission {
        let queue: MTLCommandQueue
        private weak var command: MTLCommandBuffer?
        private let lock = NSLock()
        private var finished: MTLCommandBufferStatus?

        init(_ command: MTLCommandBuffer) {
            queue = command.commandQueue
            self.command = command
            command.addCompletedHandler { [self] done in lock.withLock { finished = done.status } }
        }

        /// `.notEnqueued` for a frame that was dropped.
        var status: MTLCommandBufferStatus {
            let live = command // read first: Metal keeps a committed command until its handlers have run
            return lock.withLock { finished } ?? live?.status ?? .notEnqueued
        }
    }

    private struct Slot {
        let submission: Submission
        let transforms, deforms: MTLBuffer
    }

    private var slots: [Int: Slot] = [:]
    private var last: Submission?
    private var scene = BooFilmSceneConstants()
    private var shot: UInt32 = 0
    private var time = 0.0
    private var indices: [UInt64: Int] = [:], incoming: [UInt64: Int] = [:]
    private var worlds: [World] = []
    private var positions: [UInt32: [SIMD4<UInt32>]] = [:]

    func reset() {
        last = nil
        slots.removeAll()
        indices.removeAll()
        incoming.removeAll()
        worlds.removeAll()
        positions.removeAll()
    }

    private func continuous(_ view: BooFilmFrameView, command: MTLCommandBuffer) -> Bool {
        let now = view.scene_constants
        guard let last, last.queue === command.commandQueue else { return false }
        let status = last.status
        guard status != .notEnqueued, status != .error,
              !view.is_orbital, shot == view.motion_shot,
              scene.width == now.width, scene.height == now.height else { return false }
        // Windows trilogy_renderer.cpp uses film sample time, even during the
        // river insert where the scene's local clock is different.
        let dt = view.exactSeconds - time
        func vector(_ t: (Float, Float, Float)) -> SIMD3<Float> { SIMD3(t.0, t.1, t.2) }
        let shift = vector(now.eye) - vector(scene.eye)
        return dt > 0 && dt <= 0.5 && simd_length_squared(shift) <= 36 &&
            simd_dot(vector(now.forward), vector(scene.forward)) >= 0.75 &&
            abs(now.fov - scene.fov) <= 0.22
    }

    // Buffer 6 contains a uint4 count, then one uint4(first, count, offset, 0)
    // per current patch, then previous local float4 positions. All offsets are
    // absolute in 16-byte units. An absent range gets offset zero for rejection.
    private func deformPacket(_ view: BooFilmFrameView, reuse: Bool) throws -> [SIMD4<UInt32>] {
        let count = Int(view.deform_patch_count)
        guard count <= 8 else { throw PreviewError("Too many film motion patches") }
        var packet = [SIMD4<UInt32>](repeating: .zero, count: count + 1)
        packet[0].x = view.deform_patch_count
        var fresh: [UInt32: [SIMD4<UInt32>]] = [:]
        var tuple = view.deform_patches
        try withUnsafePointer(to: &tuple) { ptr in
            let patches = UnsafeRawPointer(ptr).assumingMemoryBound(to: BooFilmDeformPatch.self)
            for i in 0..<count {
                let patch = patches[i], first = patch.first_vertex, n = Int(patch.vertex_count)
                guard let source = patch.vertices, n > 0 else { throw PreviewError("Invalid film motion patch") }
                packet[i + 1] = SIMD4(first, patch.vertex_count, 0, 0)
                if reuse, let prior = positions[first], prior.count == n {
                    packet[i + 1].z = UInt32(packet.count)
                    packet.append(contentsOf: prior)
                }
                // Preserve XYZ exactly, replacing the material lane with 1.0.
                var current = [SIMD4<UInt32>]()
                current.reserveCapacity(n)
                for vertex in 0..<n {
                    var p = source.loadUnaligned(fromByteOffset: vertex * 64, as: SIMD4<UInt32>.self)
                    p.w = Float(1).bitPattern
                    current.append(p)
                }
                fresh[first] = current
            }
        }
        positions = fresh
        return packet
    }

    func advance(_ view: BooFilmFrameView, command: MTLCommandBuffer, ringSlot: Int) throws -> Frame {
        var saved = false
        defer { if !saved { reset() } }
        let reuse = continuous(view, command: command)
        let seconds = reuse ? Float(view.exactSeconds - time) : 0
        var previous = reuse ? scene : view.scene_constants
        if !reuse { previous.width = 0 }
        let count = Int(view.instance_count)
        guard view.instance_stride == 112, count == 0 || (view.instances != nil && view.motion_keys != nil)
        else { throw PreviewError("Missing film motion identities") }

        let packet = try deformPacket(view, reuse: reuse)
        var slot = slots[ringSlot]
        if let old = slot {
            let status = old.submission.status
            if old.submission.queue.device !== command.device || (status != .completed && status != .error) { slot = nil }
        }
        func upload(_ old: MTLBuffer?, _ bytes: Int, _ label: String) throws -> MTLBuffer {
            if let old, old.length >= bytes { return old }
            guard let buffer = command.device.makeBuffer(length: bytes, options: .storageModeShared)
            else { throw PreviewError("Cannot allocate film motion \(label)") }
            buffer.label = "Film motion \(label) [\(ringSlot)]"
            return buffer
        }
        let transforms = try upload(slot?.transforms, max(1, count) * 48, "transforms")
        let deforms = try upload(slot?.deforms, packet.count * 16, "deforms")
        packet.withUnsafeBytes { deforms.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }

        let output = transforms.contents().assumingMemoryBound(to: World.self)
        var matched = 0
        incoming.removeAll(keepingCapacity: true)
        incoming.reserveCapacity(count)
        output[0] = .missing
        if let keys = view.motion_keys, let instances = view.instances {
            // Reject ambiguous keys in both frames. Never substitute a row
            // from a different actor when the draw table compacts.
            for i in 0..<count {
                if incoming.updateValue(i, forKey: keys[i]) != nil { incoming[keys[i]] = -1 }
            }
            for i in 0..<count {
                let key = keys[i]
                if reuse, incoming[key] == i, let prior = indices[key], prior >= 0 {
                    output[i] = worlds[prior]
                    matched += 1
                } else {
                    output[i] = .missing
                }
            }
            worlds.removeAll(keepingCapacity: true)
            worlds.reserveCapacity(count)
            for i in 0..<count { worlds.append(instances.loadUnaligned(fromByteOffset: i * 112, as: World.self)) }
        }
        swap(&indices, &incoming)
        let submission = Submission(command)
        slots[ringSlot] = Slot(submission: submission, transforms: transforms, deforms: deforms)
        scene = view.scene_constants
        time = view.exactSeconds
        shot = view.motion_shot
        last = submission
        saved = true
        return Frame(previous: previous, previousTransforms: transforms, previousDeforms: deforms,
                     reset: !reuse, seconds: seconds, matched: matched, deformed: packet.count - Int(view.deform_patch_count) - 1)
    }
}
