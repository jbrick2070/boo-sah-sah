import Metal

/// Receiver geometry for ray queries, built from the PRODUCTION film scene buffers.
///
/// Scope (geometry only; no lighting or shading is claimed):
/// - One immutable BLAS per source submesh (`meshId`), built lazily over the shared 64-byte vertex stream
///   and the scene's own index buffer starting at `meshFirstIndices[meshId]`.
/// - One TLAS per frame over the exact 112-byte instance table the raster path uploads. The Metal userID is the
///   instance's index in that table, so `meshFirstIndices[table[userID].meshId] + 3 * primitive` is the
///   authored triangle. Material and flags are read from the same table row.
/// - Vertex-deformed geometry (wind banner, canopy cloth) is DECLINED. The BLAS cache is only valid for
///   vertices that never change; deforming cloth would need per-frame refit and is out of this batch's scope.
///   Raster-only parts (horizon sectors, media facades, wakes, capsules, pods, strobes) are declined too.
/// - Rigid per-part transforms (iris vanes, damper, parcel, birds, vehicles, city placements) are included.
final class FilmRayReceiverAtlas {
    struct Declined {
        var vertexDeformed = 0, rasterOnly = 0
        var invalidGeometry = 0, alphaMismatch = 0, nonfiniteTransform = 0
        var total: Int { vertexDeformed + rasterOnly + invalidGeometry + alphaMismatch + nonfiniteTransform }
    }

    /// One published frame. Retain until the command buffer using `scene` completes.
    struct Snapshot {
        let scene: MTLAccelerationStructure
        let referenced: [MTLAccelerationStructure]
        let instanceTable: MTLBuffer
        let descriptorBuffer: MTLBuffer
        let scratch: MTLBuffer
        /// Table indices (== Metal userID) that are in the TLAS, ascending.
        let included: [UInt32]
        let tableCount: Int
        let declined: Declined
        let cutouts: Int
        let maskTwo: Int
        let newBLAS: Int
        let tlasBytes: Int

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
    private let queue: MTLCommandQueue
    /// Production buffers a ray fragment binds as `vertices`, `indices` and `meshFirstIndices`.
    let vertexBuffer: MTLBuffer
    let indexBuffer: MTLBuffer
    let firstIndicesBuffer: MTLBuffer
    private let firstIndices: [UInt32]
    private let geometry: [BooFilmGeometryInfo]
    private var valid: [Bool]
    private var blas: [MTLAccelerationStructure?]

    init(device: MTLDevice, queue: MTLCommandQueue, vertexBuffer: MTLBuffer, indexBuffer: MTLBuffer, firstIndicesBuffer: MTLBuffer,
         vertexCount: Int, indexCount: Int, firstIndices: [UInt32], geometry: [BooFilmGeometryInfo],
         cpuIndices: UnsafePointer<UInt32>) throws {
        guard device.supportsRaytracing else { throw PreviewError("This GPU does not support Metal ray tracing.") }
        guard firstIndices.count == geometry.count else { throw PreviewError("Geometry table does not match meshFirstIndices.") }
        self.device = device
        self.queue = queue
        self.vertexBuffer = vertexBuffer
        self.indexBuffer = indexBuffer
        self.firstIndicesBuffer = firstIndicesBuffer
        self.firstIndices = firstIndices
        self.geometry = geometry
        self.blas = Array(repeating: nil, count: geometry.count)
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
    }

    var builtBLASCount: Int { blas.reduce(0) { $0 + ($1 == nil ? 0 : 1) } }

    private func ensureBLAS(_ wanted: [Int]) throws -> Int {
        let missing = wanted.filter { blas[$0] == nil }
        var built = 0
        var start = 0
        while start < missing.count {
            // Bounded batches: scratch is released after each completed build.
            var pending: [(Int, MTLAccelerationStructure, MTLAccelerationStructureDescriptor, MTLBuffer)] = []
            var scratchBytes = 0
            while start < missing.count, pending.count < 16, scratchBytes < 16 << 20 {
                let g = missing[start]; start += 1
                let tri = MTLAccelerationStructureTriangleGeometryDescriptor()
                tri.vertexBuffer = vertexBuffer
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
            command.waitUntilCompleted()
            guard command.status == .completed else {
                throw PreviewError("BLAS build failed: \(String(describing: command.error))")
            }
            for item in pending { blas[item.0] = item.1 }
            built += pending.count
        }
        return built
    }

    /// Builds missing BLAS (blocking; use a preparation worker) and encodes this frame's TLAS into `command`.
    /// `instanceTable` must be shared storage holding `count` rows of the 112-byte InstanceData layout.
    func encodeScene(instanceTable: MTLBuffer, count: Int, command: MTLCommandBuffer) throws -> Snapshot {
        guard count > 0, count <= 0xFF_FFFF, instanceTable.storageMode == .shared, instanceTable.length >= count * 112 else {
            throw PreviewError("Receiver instance table must be shared storage with 1...16777215 rows.")
        }
        let raw = instanceTable.contents()
        var declined = Declined()
        var descriptors: [MTLAccelerationStructureUserIDInstanceDescriptor] = []
        var included: [UInt32] = []
        var wantedGeometry: [Int] = []
        var wantedSlot = [Int: UInt32]()
        var cutouts = 0, maskTwo = 0

        for id in 0..<count {
            let row = raw.advanced(by: id * 112)
            let world = row.assumingMemoryBound(to: Float.self)
            let words = row.advanced(by: 96).assumingMemoryBound(to: UInt32.self)
            let meshId = Int(words[0]), material = words[1]
            guard meshId < geometry.count, valid[meshId] else { declined.invalidGeometry += 1; continue }
            let info = geometry[meshId]
            if info.flags & UInt32(BOO_FILM_GEOMETRY_VERTEX_DEFORMED) != 0 { declined.vertexDeformed += 1; continue }
            if info.flags & UInt32(BOO_FILM_GEOMETRY_RASTER_ONLY) != 0 { declined.rasterOnly += 1; continue }
            // Instances may override the submesh material (the raster path reads it from this same row), which only
            // changes the ray mask. The BLAS opacity flag is per geometry, so cutout-ness must agree.
            if Self.isCutout(material: material) != Self.isCutout(material: info.material) { declined.alphaMismatch += 1; continue }
            var finite = true
            for i in 0..<12 where !world[i].isFinite { finite = false }
            guard finite else { declined.nonfiniteTransform += 1; continue }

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
            if Self.isCutout(material: material) { cutouts += 1 }
            if d.mask == 2 { maskTwo += 1 }
        }
        guard !descriptors.isEmpty else { throw PreviewError("No receiver instances survived filtering.") }

        let newBLAS = try ensureBLAS(wantedGeometry)
        let referenced = wantedGeometry.map { blas[$0]! }
        let stride = MemoryLayout<MTLAccelerationStructureUserIDInstanceDescriptor>.stride
        guard let descriptorBuffer = descriptors.withUnsafeBytes({
            device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
        }) else { throw PreviewError("Could not allocate the receiver instance descriptors.") }
        descriptorBuffer.label = "Receiver TLAS descriptors (\(stride) B)"

        let tlas = MTLInstanceAccelerationStructureDescriptor()
        tlas.instanceDescriptorType = .userID
        tlas.instanceDescriptorBuffer = descriptorBuffer
        tlas.instanceCount = descriptors.count
        tlas.instancedAccelerationStructures = referenced
        let sizes = device.accelerationStructureSizes(descriptor: tlas)
        guard let scene = device.makeAccelerationStructure(size: sizes.accelerationStructureSize),
              let scratch = device.makeBuffer(length: max(1, sizes.buildScratchBufferSize), options: .storageModePrivate),
              let encoder = command.makeAccelerationStructureCommandEncoder() else {
            throw PreviewError("Could not allocate or encode the receiver TLAS.")
        }
        scene.label = "Receiver TLAS"
        encoder.build(accelerationStructure: scene, descriptor: tlas, scratchBuffer: scratch, scratchBufferOffset: 0)
        encoder.endEncoding()
        return Snapshot(scene: scene, referenced: referenced, instanceTable: instanceTable,
                        descriptorBuffer: descriptorBuffer, scratch: scratch, included: included,
                        tableCount: count, declined: declined, cutouts: cutouts, maskTwo: maskTwo,
                        newBLAS: newBLAS, tlasBytes: scene.size)
    }
}
