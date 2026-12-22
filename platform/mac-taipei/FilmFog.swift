import Foundation
import Metal

/// Stateless fog from froxel_fog.hlsl. A and B are scratch, never history.
/// The mesh uses the far-field handoff only after the complete volume is encoded.
final class FilmFog {
    static let w = 96, h = 54, d = 48
    static let grid = "96×54×48"
    static let bit: UInt32 = 1 << 25

    static func supported(_ device: MTLDevice, _ root: URL) -> Bool {
        device.supportsRaytracing && device.supportsRaytracingFromRender &&
        ["fog.metallib", "ray-materials/boo-ray-materials.metallib", "ray-materials/conversion.json"]
            .allSatisfy { FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path) }
    }

    struct Report {
        let queries, shadows, practicals, clouds: UInt32
        let harbor: Bool
        var detail: String { harbor ? FilmFog.grid : "\(queries) RT" }
    }
    struct Sample {
        let counts: MTLBuffer
        let harbor: Bool
        func afterCompletion() -> Report {
            let p = counts.contents().assumingMemoryBound(to: UInt32.self)
            return Report(queries: p[0], shadows: p[1], practicals: p[2], clouds: p[3], harbor: harbor)
        }
    }

    struct Prepared {
        let constants: FilmFogConstants
        let volume, output: MTLTexture
        let sample: Sample
        let composite: MTLComputePipelineState

        func finish(_ cmd: MTLCommandBuffer, hdr: MTLTexture, depth: MTLTexture) throws -> MTLTexture {
            // The scene's near haze is already excluded. If the driver cannot
            // encode the last dispatch, never present a half-rendered frame.
            guard let enc = cmd.makeComputeCommandEncoder() else {
                throw PreviewError("Could not composite the fog volume")
            }
            enc.label = "Froxel fog · composite"
            enc.setComputePipelineState(composite)
            var cb = constants
            enc.setBytes(&cb, length: MemoryLayout<FilmFogConstants>.stride, index: 0)
            enc.setTexture(volume, index: 0)
            enc.setTexture(depth, index: 1)
            enc.setTexture(hdr, index: 2)
            enc.setTexture(output, index: 3)
            enc.dispatchThreadgroups(MTLSize(width: (hdr.width+7)/8, height: (hdr.height+7)/8, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
            enc.endEncoding()
            return output
        }
    }

    private let inject, filter, integrate, composite: MTLComputePipelineState
    private var a, b, output: MTLTexture?
    var volumesAllocated: Bool { a != nil && b != nil }
    var forceAllocationFailure = false  // gate only
    var captureForGate = false
    private(set) var gateInput: MTLTexture?
    private(set) var gateConstants: FilmFogConstants?

    init(device: MTLDevice, resources: URL) throws {
        guard device.supportsRaytracing, MemoryLayout<FilmFogConstants>.stride == 256 else {
            throw PreviewError("Unsupported fog ray queries or constants layout")
        }
        let lib = try device.makeLibrary(URL: resources.appendingPathComponent("fog.metallib"))
        func pipeline(_ name: String, threads: Int) throws -> MTLComputePipelineState {
            let fn: MTLFunction
            if name == "fogInject" {
                let constants = MTLFunctionConstantValues()
                var count = true
                constants.setConstantValue(&count, type: .bool, index: 0)
                fn = try lib.makeFunction(name: name, constantValues: constants)
            } else if let f = lib.makeFunction(name: name) {
                fn = f
            } else { throw PreviewError("Missing \(name)") }
            let pso = try StartupTrace.span("pipeline \(name)") { try device.makeComputePipelineState(function: fn) }
            guard pso.maxTotalThreadsPerThreadgroup >= threads else {
                throw PreviewError("Unsupported threadgroup for \(name)")
            }
            return pso
        }
        inject = try pipeline("fogInject", threads: 192)
        filter = try pipeline("fogFilter", threads: 192)
        integrate = try pipeline("fogIntegrate", threads: 48)
        composite = try pipeline("fogComposite", threads: 64)
    }

    func releaseTextures() {
        a = nil
        b = nil
        output = nil
        gateInput = nil
        gateConstants = nil
    }

    private func allocate(_ device: MTLDevice, _ width: Int, _ height: Int) -> Bool {
        guard !forceAllocationFailure else { return false }
        if output?.width == width, output?.height == height, volumesAllocated { return true }
        output = nil
        let volume = MTLTextureDescriptor()
        volume.textureType = .type3D
        volume.width = Self.w
        volume.height = Self.h
        volume.depth = Self.d
        volume.pixelFormat = .rgba16Float
        volume.storageMode = .private
        volume.usage = [.shaderRead, .shaderWrite]
        let image = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width,
                                                            height: height, mipmapped: false)
        image.storageMode = .private
        image.usage = [.shaderRead, .shaderWrite, .renderTarget]
        let extra = device.heapTextureSizeAndAlign(descriptor: image).size +
            (volumesAllocated ? 0 : 2 * device.heapTextureSizeAndAlign(descriptor: volume).size)
        let budget = device.recommendedMaxWorkingSetSize
        guard budget == 0 || UInt64(device.currentAllocatedSize + extra) <= budget else { return false }
        guard let first = a ?? device.makeTexture(descriptor: volume),
              let second = b ?? device.makeTexture(descriptor: volume),
              let color = device.makeTexture(descriptor: image) else { return false }
        first.label = "Froxel fog · integrated"
        second.label = "Froxel fog · filtered"
        color.label = "Froxel fog · scene HDR"
        a = first
        b = second
        output = color
        return true
    }

    func prepare(_ cmd: MTLCommandBuffer, frame: BooFilmFrameView, scene: FilmRayReceiverAtlas.Snapshot,
                 hdr: MTLTexture, lights: MTLBuffer, cells: MTLBuffer) -> Prepared? {
        var zero = SIMD4<UInt32>.zero
        guard allocate(hdr.device, hdr.width, hdr.height), let a, let b, let output,
              let counts = hdr.device.makeBuffer(bytes: &zero, length: 16, options: .storageModeShared) else { return nil }
        var cb = FilmFogConstants(frame)
        let groups = MTLSize(width: Self.w / 8, height: Self.h / 6, depth: Self.d / 4)
        let tile = MTLSize(width: 8, height: 6, depth: 4)
        guard let enc = cmd.makeComputeCommandEncoder() else { return nil }
        enc.label = "Froxel fog · inject"
        enc.setComputePipelineState(inject)
        enc.setBytes(&cb, length: MemoryLayout<FilmFogConstants>.stride, index: 0)
        enc.setAccelerationStructure(scene.scene, bufferIndex: 1)
        scene.declareResidency(enc)
        enc.setBuffer(lights, offset: 0, index: 2)
        enc.setBuffer(cells, offset: 0, index: 3)
        enc.setBuffer(counts, offset: 0, index: 4)
        enc.setTexture(a, index: 0)
        enc.dispatchThreadgroups(groups, threadsPerThreadgroup: tile)
        enc.endEncoding()

        // Tracked texture dependencies between encoders order the three
        // separable filters and the front-to-back integration on the film queue.
        for i in 0..<3 {
            guard let pass = cmd.makeComputeCommandEncoder() else { return nil }
            pass.label = "Froxel fog · filter \(i)"
            pass.setComputePipelineState(filter)
            pass.setBytes(&cb, length: MemoryLayout<FilmFogConstants>.stride, index: 0)
            var axis = UInt32(i)
            pass.setBytes(&axis, length: 4, index: 1)
            pass.setTexture(i == 1 ? b : a, index: 0)
            pass.setTexture(i == 1 ? a : b, index: 1)
            pass.dispatchThreadgroups(groups, threadsPerThreadgroup: tile)
            pass.endEncoding()
        }
        guard let pass = cmd.makeComputeCommandEncoder() else { return nil }
        pass.label = "Froxel fog · integrate"
        pass.setComputePipelineState(integrate)
        pass.setBytes(&cb, length: MemoryLayout<FilmFogConstants>.stride, index: 0)
        pass.setTexture(b, index: 0)
        pass.setTexture(a, index: 1)
        pass.dispatchThreadgroups(MTLSize(width: groups.width, height: groups.height, depth: 1),
                                  threadsPerThreadgroup: MTLSize(width: 8, height: 6, depth: 1))
        pass.endEncoding()
        if captureForGate { gateInput = hdr; gateConstants = cb }
        let sample = Sample(counts: counts, harbor: cb.options.x & 2 != 0)
        return Prepared(constants: cb, volume: a, output: output, sample: sample, composite: composite)
    }

    /// Gate only. Playback reads four counters per completed fog frame.
    func gateReadback(on queue: MTLCommandQueue) throws -> (hdr: [UInt16], integrated: [UInt16], filtered: [UInt16]) {
        guard captureForGate, let gateInput, let a, let b, let cmd = queue.makeCommandBuffer(),
              let blit = cmd.makeBlitCommandEncoder() else { throw PreviewError("Missing fog gate resources") }
        func copy(_ texture: MTLTexture) throws -> MTLBuffer {
            let slice = texture.width * texture.height * 8
            guard let data = queue.device.makeBuffer(length: slice * texture.depth, options: .storageModeShared) else {
                throw PreviewError("No fog gate readback buffer")
            }
            blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                      sourceSize: MTLSize(width: texture.width, height: texture.height, depth: texture.depth),
                      to: data, destinationOffset: 0, destinationBytesPerRow: texture.width * 8,
                      destinationBytesPerImage: slice)
            return data
        }
        let hdr = try copy(gateInput), integrated = try copy(a), filtered = try copy(b)
        blit.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        guard cmd.status == .completed else { throw PreviewError("Fog gate readback failed") }
        func halfBits(_ b: MTLBuffer) -> [UInt16] {
            Array(UnsafeBufferPointer(start: b.contents().assumingMemoryBound(to: UInt16.self), count: b.length/2))
        }
        return (halfBits(hdr), halfBits(integrated), halfBits(filtered))
    }
}
