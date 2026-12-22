import Metal
import os

/// Receiver geometry for ray queries, built from the PRODUCTION film scene buffers.
///
/// Scope (geometry only; the atlas itself claims no lighting):
/// - One immutable BLAS per eligible source submesh (`meshId`). A background worker builds them all on its own
///   queue from a DEDICATED immutable copy of the vertex stream (`sceneStatic.vertices`; the live vertex buffer
///   is patched by the deform blit every frame) plus the production index buffer (written only during init), and
///   publishes the whole catalogue only after every build command reports `.completed`.
/// - Render-side `acquire()` is ready-only: it never waits and never blocks on the lock (contention == not ready).
/// - One TLAS per frame over the exact 112-byte instance table the raster path uploaded for this ring slot. The
///   Metal userID is the instance's index in that table, so `meshFirstIndices[table[userID].meshId] + 3 * primitive`
///   is the authored triangle. Material and flags are read from the same table row.
/// - Vertex-deformed geometry (wind banner, canopy cloth) has no immutable BLAS. Per frame, a deformed geometry is
///   included only when every vertex its indices use lies inside exactly one deform patch that THIS frame's blit
///   actually copied into the live vertex buffer (the restore-to-rest patch counts: it is the current pose), no other
///   copied patch overlaps those vertices, and the patch positions are finite. For those geometries the frame builds a
///   command-local BLAS from the LIVE vertex buffer, encoded after the patch blit and before the TLAS build, with the
///   same index range, triangle count and opacity as the immutable build. A deformed row with no such proof (no patch
///   this frame, partial/dropped/overlapping/nonfinite patch, seek gap) is DECLINED and its batch stays raster; the
///   rest or previous pose is never substituted. Any geometry whose indices touch a deformed geometry's vertices is
///   still declined (it would need the same dynamic source). Raster-only parts (horizon sectors, media facades, wakes,
///   capsules, pods, strobes) are declined too.
/// - Rigid per-part transforms (iris vanes, damper, parcel, birds, vehicles, city placements) are included.
final class FilmRayReceiverAtlas {
    struct Declined {
        /// `vertexDeformed` counts deformed rows WITHOUT a proven current-pose patch this frame (proven rows are included).
        var vertexDeformed = 0, rasterOnly = 0
        var invalidGeometry = 0, alphaMismatch = 0, nonfiniteTransform = 0
        var sharesDeformedVertex = 0
        var total: Int { vertexDeformed + rasterOnly + invalidGeometry + alphaMismatch + nonfiniteTransform + sharesDeformedVertex }
    }

    /// Why a frame could not use the ray scene. Callers fall back to raster for the whole frame.
    struct Unavailable: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    /// Immutable, published-after-completion set of bottom-level structures. Retained by every snapshot.
    final class Catalogue {
        let blas: [MTLAccelerationStructure?]   // by meshId; nil for ineligible geometry
        let builtCount: Int
        let vertexCopy: MTLBuffer               // the BLAS input (dedicated immutable copy)
        let buildSeconds: Double
        fileprivate init(blas: [MTLAccelerationStructure?], vertexCopy: MTLBuffer, buildSeconds: Double) {
            self.blas = blas
            self.builtCount = blas.reduce(0) { $0 + ($1 == nil ? 0 : 1) }
            self.vertexCopy = vertexCopy
            self.buildSeconds = buildSeconds
        }
    }

    enum Preparation {
        case idle, building
        case ready(Catalogue)
        case failed(String)
    }

    /// A deform patch the renderer actually blitted into the live vertex buffer this frame (vertex units).
    struct AppliedPatch {
        let firstVertex: Int
        let vertexCount: Int
        /// Every position component in the copied data is finite.
        let finite: Bool
        init(firstVertex: Int, vertexCount: Int, finite: Bool) {
            self.firstVertex = firstVertex; self.vertexCount = vertexCount; self.finite = finite
        }
    }

    /// One published frame. Retain until the command buffer using `scene` completes.
    struct Snapshot {
        let scene: MTLAccelerationStructure
        let catalogue: Catalogue
        let referenced: [MTLAccelerationStructure]
        let instanceTable: MTLBuffer
        let descriptorBuffer: MTLBuffer
        let scratch: MTLBuffer
        /// Command-local BLAS rebuilt this frame from the live vertex buffer, by meshId, with their scratch.
        /// Retained here so they outlive the command buffer; the immutable catalogue is never touched.
        let dynamicBLAS: [Int: MTLAccelerationStructure]
        let dynamicScratch: [MTLBuffer]
        let dynamicRows: Int
        /// Table indices (== Metal userID) that are in the TLAS, ascending.
        let included: [UInt32]
        /// `rowCovered[row]` is true when that table row is in the TLAS.
        let rowCovered: [Bool]
        let tableCount: Int
        let declined: Declined
        let cutouts: Int
        let maskTwo: Int
        let tlasBytes: Int
        /// Identity of the frame this TLAS was built for. A TLAS is only valid for exactly this table.
        let serial: UInt64
        let ringSlot: Int

        func matches(serial: UInt64, ringSlot: Int, table: MTLBuffer, rows: Int) -> Bool {
            self.serial == serial && self.ringSlot == ringSlot && instanceTable === table && tableCount == rows
        }
        func declareResidency(_ encoder: MTLComputeCommandEncoder) {
            for blas in referenced { encoder.useResource(blas, usage: .read) }
        }
        func declareResidency(_ encoder: MTLRenderCommandEncoder) {
            for blas in referenced { encoder.useResource(blas, usage: .read, stages: .fragment) }
        }
    }

    /// Mirrors the Windows ray routing (src/render/trilogy_renderer.cpp:2944-2950): the DRAW material of the instance
    /// selects mask 2 for glass-like materials, mask 1 otherwise; InstanceID is the table index; triangle culling off;
    /// raster-only parts are not in the TLAS.
    static func rayMask(material: UInt32) -> UInt32 {
        switch material {
        case 3, 4, 18, 21, 35, 40: return 2
        default: return 1
        }
    }
    /// Only these materials produce nonopaque candidates so the alpha texture can be sampled.
    static func isCutout(material: UInt32) -> Bool { material == 29 || material == 36 }

    private let device: MTLDevice
    /// Production buffers a ray fragment binds as `vertices`, `indices` and `meshFirstIndices`.
    let vertexBuffer: MTLBuffer
    let indexBuffer: MTLBuffer
    let firstIndicesBuffer: MTLBuffer
    private let firstIndices: [UInt32]
    private let geometry: [BooFilmGeometryInfo]
    /// Immutable BLAS input, copied from `sceneStatic.vertices` on the caller's thread when the atlas is created,
    /// so no worker ever reads the CPU array the scene object owns.
    private let vertexCopy: MTLBuffer
    private let vertexCount: Int
    /// Eligible == valid ranges, not deformed, not raster-only, shares no vertex with deformed geometry.
    private let eligible: [Bool]
    private let valid: [Bool]
    private let sharesDeformed: [Bool]
    /// Valid, deformed, not raster-only: candidates for a per-frame BLAS from the live vertex buffer.
    private let deformable: [Bool]
    /// For each deformable geometry, the coalesced half-open vertex intervals its indices use (ascending).
    private let deformedIntervals: [[Range<Int>]]
    private let state = OSAllocatedUnfairLock<Preparation>(initialState: .idle)
    private let settled = DispatchGroup()

    var eligibleCount: Int { eligible.reduce(0) { $0 + ($1 ? 1 : 0) } }
    var geometryCount: Int { geometry.count }

    init(device: MTLDevice, vertexBuffer: MTLBuffer, indexBuffer: MTLBuffer, firstIndicesBuffer: MTLBuffer,
         vertexCount: Int, indexCount: Int, firstIndices: [UInt32], geometry: [BooFilmGeometryInfo],
         cpuVertices: UnsafeRawPointer, cpuIndices: UnsafePointer<UInt32>) throws {
        guard device.supportsRaytracing else { throw PreviewError("This GPU does not support Metal ray tracing.") }
        guard firstIndices.count == geometry.count else { throw PreviewError("Geometry table does not match meshFirstIndices.") }
        self.device = device
        self.vertexBuffer = vertexBuffer
        self.indexBuffer = indexBuffer
        self.firstIndicesBuffer = firstIndicesBuffer
        self.firstIndices = firstIndices
        self.geometry = geometry
        guard let copy = device.makeBuffer(bytes: cpuVertices, length: vertexCount * 64, options: .storageModeShared) else {
            throw PreviewError("Could not allocate the immutable BLAS vertex copy.")
        }
        copy.label = "Receiver BLAS immutable vertices (64B)"
        self.vertexCopy = copy
        self.vertexCount = vertexCount
        // A geometry is usable only if its whole range lies in the index buffer and every index is in range.
        var ok = [Bool](repeating: false, count: geometry.count)
        for g in 0..<geometry.count {
            let first = Int(firstIndices[g]), count = Int(geometry[g].index_count)
            guard count > 0, count % 3 == 0, first + count <= indexCount else { continue }
            var inRange = true
            for i in first..<(first + count) where Int(cpuIndices[i]) >= vertexCount { inRange = false; break }
            ok[g] = inRange
        }
        self.valid = ok
        // Proof of serialized immutable input: every vertex a deform patch can rewrite belongs to a deformed
        // geometry. Anything that indexes one of those vertices is declined, so no eligible BLAS input can race
        // with the per-frame deform blit even if the live buffer were used.
        var deformedVertex = [Bool](repeating: false, count: vertexCount)
        for g in 0..<geometry.count where ok[g] && geometry[g].flags & UInt32(BOO_FILM_GEOMETRY_VERTEX_DEFORMED) != 0 {
            let first = Int(firstIndices[g])
            for i in first..<(first + Int(geometry[g].index_count)) { deformedVertex[Int(cpuIndices[i])] = true }
        }
        var shares = [Bool](repeating: false, count: geometry.count)
        var usable = ok
        for g in 0..<geometry.count where ok[g] {
            if geometry[g].flags & (UInt32(BOO_FILM_GEOMETRY_VERTEX_DEFORMED) | UInt32(BOO_FILM_GEOMETRY_RASTER_ONLY)) != 0 {
                usable[g] = false; continue
            }
            let first = Int(firstIndices[g])
            for i in first..<(first + Int(geometry[g].index_count)) where deformedVertex[Int(cpuIndices[i])] {
                shares[g] = true; usable[g] = false; break
            }
        }
        self.sharesDeformed = shares
        self.eligible = usable
        var candidates = [Bool](repeating: false, count: geometry.count)
        var intervals = [[Range<Int>]](repeating: [], count: geometry.count)
        for g in 0..<geometry.count where ok[g] {
            let flags = geometry[g].flags
            guard flags & UInt32(BOO_FILM_GEOMETRY_VERTEX_DEFORMED) != 0, flags & UInt32(BOO_FILM_GEOMETRY_RASTER_ONLY) == 0 else { continue }
            let first = Int(firstIndices[g])
            var used = Set<Int>()
            for i in first..<(first + Int(geometry[g].index_count)) { used.insert(Int(cpuIndices[i])) }
            var runs: [Range<Int>] = []
            for v in used.sorted() {
                if let last = runs.last, last.upperBound == v { runs[runs.count - 1] = last.lowerBound..<(v + 1) } else { runs.append(v..<(v + 1)) }
            }
            candidates[g] = !runs.isEmpty
            intervals[g] = runs
        }
        self.deformable = candidates
        self.deformedIntervals = intervals
    }

    // MARK: Preparation (worker) and acquisition (render thread)

    /// Starts the one-shot background build of every eligible BLAS. Safe to call repeatedly.
    func startPreparation() {
        let first = state.withLock { s -> Bool in
            guard case .idle = s else { return false }
            // Enter inside the same critical section as the transition, so any waiter that can observe
            // `.building` also observes a non-empty group.
            settled.enter()
            s = .building
            return true
        }
        guard first else { return }
        DispatchQueue.global(qos: .utility).async { [self] in
            let outcome: Preparation
            do { outcome = .ready(try StartupTrace.span("ray acceleration structures") { try buildCatalogue() }) } catch { outcome = .failed(String(describing: error)) }
            state.withLock { $0 = outcome }
            settled.leave()
        }
    }

    /// Render path: returns the published catalogue only if it is ready right now. Never waits; contention on
    /// the state lock counts as not ready.
    func acquire() -> Catalogue? {
        guard let result = state.withLockIfAvailable({ s -> Catalogue? in
            if case .ready(let catalogue) = s { return catalogue }
            return nil
        }) else { return nil }
        return result
    }

    var preparationDescription: String {
        state.withLock { s in
            switch s {
            case .idle: return "idle"
            case .building: return "building"
            case .ready(let c): return "ready(\(c.builtCount) BLAS in \(String(format: "%.2f", c.buildSeconds)) s)"
            case .failed(let why): return "failed(\(why))"
            }
        }
    }

    /// Diagnostic only (headless gates, never the draw path): blocks until preparation settles.
    func diagnosticWait(timeout: TimeInterval) throws -> Catalogue {
        startPreparation()
        guard settled.wait(timeout: .now() + timeout) == .success else {
            throw PreviewError("BLAS preparation did not finish within \(timeout) s.")
        }
        if let catalogue = acquire() { return catalogue }
        throw PreviewError("BLAS preparation ended without a catalogue: \(preparationDescription)")
    }

    private func buildCatalogue() throws -> Catalogue {
        let started = DispatchTime.now().uptimeNanoseconds
        guard let queue = device.makeCommandQueue() else { throw PreviewError("Could not allocate the BLAS worker queue.") }
        queue.label = "Receiver BLAS worker"
        var structures = [MTLAccelerationStructure?](repeating: nil, count: geometry.count)
        let wanted = (0..<geometry.count).filter { eligible[$0] }
        var start = 0
        while start < wanted.count {
            // Bounded batches: scratch is released after each completed build.
            var pending: [(Int, MTLAccelerationStructure, MTLAccelerationStructureDescriptor, MTLBuffer)] = []
            var scratchBytes = 0
            while start < wanted.count, pending.count < 16, scratchBytes < 16 << 20 {
                let g = wanted[start]; start += 1
                let tri = MTLAccelerationStructureTriangleGeometryDescriptor()
                tri.vertexBuffer = vertexCopy
                tri.vertexStride = 64
                tri.vertexFormat = .float3
                tri.indexBuffer = indexBuffer
                tri.indexBufferOffset = Int(firstIndices[g]) * 4
                tri.indexType = .uint32
                tri.triangleCount = Int(geometry[g].index_count) / 3
                tri.opaque = !Self.isCutout(material: geometry[g].material)
                let desc = MTLPrimitiveAccelerationStructureDescriptor()
                desc.geometryDescriptors = [tri]
                let sizes = device.accelerationStructureSizes(descriptor: desc)
                guard let structure = device.makeAccelerationStructure(size: sizes.accelerationStructureSize),
                      let scratch = device.makeBuffer(length: max(1, sizes.buildScratchBufferSize), options: .storageModePrivate) else {
                    throw PreviewError("Could not allocate a BLAS for geometry \(g).")
                }
                structure.label = "Receiver BLAS \(g)"
                scratchBytes += scratch.length
                pending.append((g, structure, desc, scratch))
            }
            guard let command = queue.makeCommandBuffer(), let encoder = command.makeAccelerationStructureCommandEncoder() else {
                throw PreviewError("Could not open the BLAS build encoder.")
            }
            for item in pending {
                encoder.build(accelerationStructure: item.1, descriptor: item.2, scratchBuffer: item.3, scratchBufferOffset: 0)
            }
            encoder.endEncoding()
            command.commit()
            command.waitUntilCompleted()   // worker thread only
            guard command.status == .completed else {
                throw PreviewError("BLAS build failed: \(String(describing: command.error))")
            }
            for item in pending { structures[item.0] = item.1 }
        }
        let seconds = Double(DispatchTime.now().uptimeNanoseconds - started) / 1e9
        return Catalogue(blas: structures, vertexCopy: vertexCopy, buildSeconds: seconds)
    }

    /// Deformed geometries whose every used vertex is inside one finite patch copied this frame and touched by no
    /// other copied patch. Empty when nothing was patched (rest/previous pose is never assumed).
    /// Gate diagnostic: every reason `encodeScene` would decline this table row, evaluated independently (the real loop stops
    /// at the first). Reads the table only; never changes routing.
    struct RowAttribution {
        let row: Int
        let meshId: Int
        let instanceMaterial: UInt32
        let geometryMaterial: UInt32?
        let geometryFlags: UInt32?
        let reasons: [String]
    }
    func attribution(row id: Int, instanceTable: MTLBuffer, patches: [AppliedPatch]) -> RowAttribution {
        let raw = instanceTable.contents().advanced(by: id * 112)
        let world = raw.assumingMemoryBound(to: Float.self)
        let words = raw.advanced(by: 96).assumingMemoryBound(to: UInt32.self)
        let meshId = Int(words[0]), material = words[1]
        var reasons: [String] = []
        guard meshId < geometry.count, valid[meshId] else {
            return RowAttribution(row: id, meshId: meshId, instanceMaterial: material, geometryMaterial: nil, geometryFlags: nil, reasons: ["invalidGeometry"])
        }
        let info = geometry[meshId]
        if info.flags & UInt32(BOO_FILM_GEOMETRY_VERTEX_DEFORMED) != 0 && !provenDeformed(patches).contains(meshId) { reasons.append("vertexDeformedWithoutCurrentPatch") }
        if info.flags & UInt32(BOO_FILM_GEOMETRY_RASTER_ONLY) != 0 { reasons.append("rasterOnly") }
        if sharesDeformed[meshId] { reasons.append("sharesDeformedVertex") }
        if Self.isCutout(material: material) != Self.isCutout(material: info.material) { reasons.append("alphaMismatch") }
        for i in 0..<12 where !world[i].isFinite { reasons.append("nonfiniteTransform"); break }
        return RowAttribution(row: id, meshId: meshId, instanceMaterial: material, geometryMaterial: info.material, geometryFlags: info.flags, reasons: reasons)
    }

    private func provenDeformed(_ patches: [AppliedPatch]) -> Set<Int> {
        guard !patches.isEmpty else { return [] }
        var result = Set<Int>()
        for g in 0..<geometry.count where deformable[g] {
            var all = true
            for run in deformedIntervals[g] {
                let owners = patches.filter { $0.vertexCount > 0 && $0.firstVertex < run.upperBound && run.lowerBound < $0.firstVertex + $0.vertexCount }
                guard owners.count == 1, let owner = owners.first, owner.finite,
                      owner.firstVertex <= run.lowerBound, run.upperBound <= owner.firstVertex + owner.vertexCount else { all = false; break }
            }
            if all { result.insert(g) }
        }
        return result
    }

    /// Encodes proven current-pose BLAS and this frame's TLAS over the published immutable catalogue without waiting.
    /// `instanceTable` must be shared storage holding `count` rows of the 112-byte InstanceData layout.
    /// Throws `Unavailable` (fail closed) when anything is missing or inconsistent.
    ///
    /// `patches` are the deform patches the caller blitted into the live vertex buffer EARLIER IN THIS SAME command
    /// buffer (pass `[]` when none, or when the live buffer is not being patched by this command). Deformed geometry
    /// proven current by them is rebuilt here into command-local BLAS before the TLAS build.
    func encodeScene(catalogue: Catalogue, instanceTable: MTLBuffer, count: Int, ringSlot: Int = 0, serial: UInt64 = 0,
                     patches: [AppliedPatch] = [], gateRasterRow: Int? = nil, command: MTLCommandBuffer) throws -> Snapshot {
        guard count > 0, count <= 0xFF_FFFF, instanceTable.storageMode == .shared, instanceTable.length >= count * 112 else {
            throw Unavailable("Receiver instance table must be shared storage with 1...16777215 rows.")
        }
        guard catalogue.blas.count == geometry.count else { throw Unavailable("Catalogue does not match the geometry table.") }
        let raw = instanceTable.contents()
        var declined = Declined()
        var descriptors: [MTLAccelerationStructureUserIDInstanceDescriptor] = []
        var included: [UInt32] = []
        var rowCovered = [Bool](repeating: false, count: count)
        var wantedGeometry: [Int] = []
        var wantedSlot = [Int: UInt32]()
        var cutouts = 0, maskTwo = 0
        let proven = provenDeformed(patches)
        var dynamicRows = 0

        for id in 0..<count {
            let row = raw.advanced(by: id * 112)
            let world = row.assumingMemoryBound(to: Float.self)
            let words = row.advanced(by: 96).assumingMemoryBound(to: UInt32.self)
            let meshId = Int(words[0]), material = words[1]
            guard meshId < geometry.count, valid[meshId] else { declined.invalidGeometry += 1; continue }
            let info = geometry[meshId]
            let isDeformed = info.flags & UInt32(BOO_FILM_GEOMETRY_VERTEX_DEFORMED) != 0
            if isDeformed && !proven.contains(meshId) { declined.vertexDeformed += 1; continue }
            if info.flags & UInt32(BOO_FILM_GEOMETRY_RASTER_ONLY) != 0 || id == gateRasterRow {
                declined.rasterOnly += 1
                continue
            }
            if sharesDeformed[meshId] { declined.sharesDeformedVertex += 1; continue }
            // Instances may override the submesh material (the raster path reads it from this same row), which only
            // changes the ray mask. The BLAS opacity flag is per geometry, so cutout-ness must agree.
            if Self.isCutout(material: material) != Self.isCutout(material: info.material) { declined.alphaMismatch += 1; continue }
            var finite = true
            for i in 0..<12 where !world[i].isFinite { finite = false }
            guard finite else { declined.nonfiniteTransform += 1; continue }
            if !isDeformed {
                guard eligible[meshId], catalogue.blas[meshId] != nil else {
                    throw Unavailable("Geometry \(meshId) used by table row \(id) has no published BLAS.")
                }
            }

            let slot: UInt32
            if let known = wantedSlot[meshId] { slot = known } else {
                slot = UInt32(wantedGeometry.count)
                wantedSlot[meshId] = slot
                wantedGeometry.append(meshId)
            }
            var d = MTLAccelerationStructureUserIDInstanceDescriptor()
            d.accelerationStructureIndex = slot
            d.options = .disableTriangleCulling
            d.mask = Self.rayMask(material: material)
            d.userID = UInt32(id)
            // Table rows are row-major 3x4; Metal wants four column vectors.
            func column(_ c: Int) -> MTLPackedFloat3 {
                MTLPackedFloat3Make(world[c], world[4 + c], world[8 + c])
            }
            d.transformationMatrix = MTLPackedFloat4x3(columns: (column(0), column(1), column(2), column(3)))
            descriptors.append(d)
            included.append(UInt32(id))
            if isDeformed { dynamicRows += 1 }
            rowCovered[id] = true
            if Self.isCutout(material: material) { cutouts += 1 }
            if d.mask == 2 { maskTwo += 1 }
        }
        guard !descriptors.isEmpty else { throw Unavailable("No receiver instances survived filtering.") }

        // Command-local BLAS for proven deformed geometry, from the LIVE vertex buffer. All allocation happens before any
        // encoder is opened so a failure leaves the command untouched and the caller falls back to raster.
        var dynamicBLAS = [Int: MTLAccelerationStructure]()
        var dynamicScratch: [MTLBuffer] = []
        var dynamicBuilds: [(MTLAccelerationStructure, MTLAccelerationStructureDescriptor, MTLBuffer)] = []
        for g in wantedGeometry where geometry[g].flags & UInt32(BOO_FILM_GEOMETRY_VERTEX_DEFORMED) != 0 {
            let tri = MTLAccelerationStructureTriangleGeometryDescriptor()
            tri.vertexBuffer = vertexBuffer          // live, patched by this command's deform blit
            tri.vertexBufferOffset = 0
            tri.vertexStride = 64
            tri.vertexFormat = .float3
            tri.indexBuffer = indexBuffer
            tri.indexBufferOffset = Int(firstIndices[g]) * 4
            tri.indexType = .uint32
            tri.triangleCount = Int(geometry[g].index_count) / 3
            tri.opaque = !Self.isCutout(material: geometry[g].material)
            let desc = MTLPrimitiveAccelerationStructureDescriptor()
            desc.geometryDescriptors = [tri]
            let sizes = device.accelerationStructureSizes(descriptor: desc)
            guard let structure = device.makeAccelerationStructure(size: sizes.accelerationStructureSize),
                  let scratch = device.makeBuffer(length: max(1, sizes.buildScratchBufferSize), options: .storageModePrivate) else {
                throw Unavailable("Could not allocate the current-pose BLAS for geometry \(g).")
            }
            structure.label = "Receiver current-pose BLAS \(g)"
            scratch.label = "Receiver current-pose BLAS scratch \(g)"
            dynamicBLAS[g] = structure
            dynamicScratch.append(scratch)
            dynamicBuilds.append((structure, desc, scratch))
        }
        let referenced = wantedGeometry.map { dynamicBLAS[$0] ?? catalogue.blas[$0]! }
        let stride = MemoryLayout<MTLAccelerationStructureUserIDInstanceDescriptor>.stride
        guard let descriptorBuffer = descriptors.withUnsafeBytes({
            device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
        }) else { throw Unavailable("Could not allocate the receiver instance descriptors.") }
        descriptorBuffer.label = "Receiver TLAS descriptors (\(stride) B)"

        let tlas = MTLInstanceAccelerationStructureDescriptor()
        tlas.instanceDescriptorType = .userID
        tlas.instanceDescriptorBuffer = descriptorBuffer
        tlas.instanceCount = descriptors.count
        tlas.instancedAccelerationStructures = referenced
        let sizes = device.accelerationStructureSizes(descriptor: tlas)
        guard let scene = device.makeAccelerationStructure(size: sizes.accelerationStructureSize),
              let scratch = device.makeBuffer(length: max(1, sizes.buildScratchBufferSize), options: .storageModePrivate) else {
            throw Unavailable("Could not allocate the receiver TLAS.")
        }
        // BLAS rebuilds end their own encoder first, so the TLAS build below sees finished bottom-level structures.
        if !dynamicBuilds.isEmpty {
            guard let blasEncoder = command.makeAccelerationStructureCommandEncoder() else {
                throw Unavailable("Could not encode the current-pose BLAS rebuild.")
            }
            blasEncoder.label = "Receiver current-pose BLAS rebuild"
            for item in dynamicBuilds {
                blasEncoder.build(accelerationStructure: item.0, descriptor: item.1, scratchBuffer: item.2, scratchBufferOffset: 0)
            }
            blasEncoder.endEncoding()
        }
        guard let encoder = command.makeAccelerationStructureCommandEncoder() else {
            throw Unavailable("Could not encode the receiver TLAS.")
        }
        scene.label = "Receiver TLAS"
        encoder.build(accelerationStructure: scene, descriptor: tlas, scratchBuffer: scratch, scratchBufferOffset: 0)
        encoder.endEncoding()
        return Snapshot(scene: scene, catalogue: catalogue, referenced: referenced, instanceTable: instanceTable,
                        descriptorBuffer: descriptorBuffer, scratch: scratch,
                        dynamicBLAS: dynamicBLAS, dynamicScratch: dynamicScratch, dynamicRows: dynamicRows, included: included, rowCovered: rowCovered,
                        tableCount: count, declined: declined, cutouts: cutouts, maskTwo: maskTwo,
                        tlasBytes: scene.size, serial: serial, ringSlot: ringSlot)
    }
}
