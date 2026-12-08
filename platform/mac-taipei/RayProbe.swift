import Metal

func verifyRayTracing(device: MTLDevice, queue: MTLCommandQueue, library: MTLLibrary) throws -> Float {
    guard let function = library.makeFunction(name: "verifyTaipeiRayTracing") else {
        throw PreviewError("The Metal library is missing the ray tracing probe.")
    }
    let pipeline = try device.makeComputePipelineState(function: function)
    let vertices: [SIMD3<Float>] = [
        SIMD3(-1, -1, 2), SIMD3(1, -1, 2), SIMD3(0, 1, 2),
    ]
    let vertexBuffer = vertices.withUnsafeBytes {
        device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
    }
    guard let vertexBuffer,
          let distances = device.makeBuffer(length: 2 * MemoryLayout<Float>.stride, options: .storageModeShared) else {
        throw PreviewError("Could not allocate the ray tracing probe data.")
    }
    let triangle = MTLAccelerationStructureTriangleGeometryDescriptor()
    triangle.vertexBuffer = vertexBuffer
    triangle.vertexStride = MemoryLayout<SIMD3<Float>>.stride
    triangle.triangleCount = 1
    let descriptor = MTLPrimitiveAccelerationStructureDescriptor()
    descriptor.geometryDescriptors = [triangle]
    let sizes = device.accelerationStructureSizes(descriptor: descriptor)
    guard let acceleration = device.makeAccelerationStructure(size: sizes.accelerationStructureSize),
          let scratch = device.makeBuffer(length: sizes.buildScratchBufferSize, options: .storageModePrivate),
          let command = queue.makeCommandBuffer(),
          let builder = command.makeAccelerationStructureCommandEncoder() else {
        throw PreviewError("Could not create the ray tracing acceleration structure.")
    }
    builder.build(accelerationStructure: acceleration, descriptor: descriptor, scratchBuffer: scratch,
                  scratchBufferOffset: 0)
    builder.endEncoding()
    guard let rays = command.makeComputeCommandEncoder() else {
        throw PreviewError("Could not start the ray tracing probe.")
    }
    rays.setComputePipelineState(pipeline)
    rays.setAccelerationStructure(acceleration, bufferIndex: 0)
    rays.setBuffer(distances, offset: 0, index: 1)
    rays.dispatchThreads(MTLSize(width: 2, height: 1, depth: 1),
                         threadsPerThreadgroup: MTLSize(width: 2, height: 1, depth: 1))
    rays.endEncoding()
    command.commit()
    command.waitUntilCompleted()
    guard command.status == .completed else {
        throw PreviewError("Ray tracing submission failed: \(String(describing: command.error))")
    }
    let result = distances.contents().assumingMemoryBound(to: Float.self)
    guard abs(result[0] - 2) < 0.001, result[1] == -1 else {
        throw PreviewError("Ray tracing returned an unexpected hit distance or miss result.")
    }
    return result[0]
}
