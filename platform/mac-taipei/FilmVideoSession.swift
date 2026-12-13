import Metal
import VideoToolbox

// Owned exclusively by the serial codec queue. Never wait for a codec on
// the draw thread or in a Metal completion handler.
final class FilmVideoSession {
    static let width = 1280, height = 720
    private let encoder: VTCompressionSession
    private var decoder: VTDecompressionSession?
    private let pool: CVPixelBufferPool
    private let cache: CVMetalTextureCache
    private let conversion: MTLComputePipelineState
    private var sequence: Int64 = 0

    // CVMetalTexture must outlive GPU access to its texture. Each output is
    // immutable, including while the next frame is being encoded or decoded.
    // GPU completions and sampled frames can outlive a stopped codec.
    // Release the Core Video mapping while its owning cache is still alive,
    // regardless of the destruction order of the completion's captures.
    final class Surface {
        private let cache: CVMetalTextureCache
        private var backing: CVMetalTexture?
        let texture: MTLTexture
        init(cache: CVMetalTextureCache, backing: CVMetalTexture, texture: MTLTexture) {
            self.cache = cache
            self.backing = backing
            self.texture = texture
        }
        deinit { withExtendedLifetime(cache) { backing = nil } }
    }

    struct Input {
        let pixel: CVPixelBuffer
        let y, uv: Surface
        let conversion: MTLComputePipelineState

        func record(_ command: MTLCommandBuffer, clean: MTLTexture) -> Bool {
            guard let enc = command.makeComputeCommandEncoder() else { return false }
            enc.label = "Film clean canvas to 720p NV12"
            enc.setComputePipelineState(conversion)
            enc.setTexture(clean, index: 0)
            enc.setTexture(y.texture, index: 1)
            enc.setTexture(uv.texture, index: 2)
            enc.dispatchThreads(MTLSize(width: uv.texture.width, height: uv.texture.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 16, height: 8, depth: 1))
            enc.endEncoding()
            return true
        }
    }

    struct Output {
        let pixel: CVPixelBuffer
        let rgb: Surface
        let bytes: Int
    }

    private static func check(_ status: OSStatus, _ step: String) throws {
        if status != noErr { throw PreviewError("Film codec \(step) failed (\(status)).") }
    }

    private static func requireHardware(_ session: VTSession, _ key: CFString) throws {
        var value: Unmanaged<CFTypeRef>?
        try check(VTSessionCopyProperty(session, key: key, allocator: nil, valueOut: &value), "hardware check")
        guard value?.takeRetainedValue() as? Bool == true else { throw PreviewError("Film codec hardware unverified: \(key)") }
    }

    private static let nv12: [CFString: Any] = [
        kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
        kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:] as NSDictionary
    ]

    init(function: MTLFunction) throws {
        conversion = try function.device.makeComputePipelineState(function: function)
        var cache: CVMetalTextureCache?
        try Self.check(CVMetalTextureCacheCreate(nil, nil, function.device, nil, &cache), "texture cache")
        var pool: CVPixelBufferPool?
        try Self.check(CVPixelBufferPoolCreate(nil, nil, Self.nv12 as CFDictionary, &pool), "input pool")
        guard let cache, let pool else { throw PreviewError("Missing film codec pixel storage.") }
        self.cache = cache
        self.pool = pool

        let spec = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary
        var session: VTCompressionSession?
        try Self.check(VTCompressionSessionCreate(allocator: nil, width: Int32(Self.width), height: Int32(Self.height),
            codecType: kCMVideoCodecType_H264, encoderSpecification: spec, imageBufferAttributes: Self.nv12 as CFDictionary,
            compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &session), "encoder creation")
        guard let session else { throw PreviewError("Missing film codec encoder.") }
        encoder = session
        let properties: [CFString: Any] = [
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_Baseline_AutoLevel,
            kVTCompressionPropertyKey_RealTime: true, kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_AverageBitRate: 950_000, kVTCompressionPropertyKey_ExpectedFrameRate: 60,
            kVTCompressionPropertyKey_MaxKeyFrameInterval: 30,
            kVTCompressionPropertyKey_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
            kVTCompressionPropertyKey_ColorPrimaries: kCVImageBufferColorPrimaries_ITU_R_709_2,
            kVTCompressionPropertyKey_TransferFunction: kCVImageBufferTransferFunction_ITU_R_709_2
        ]
        try Self.check(VTSessionSetProperties(session, propertyDictionary: properties as CFDictionary), "encoder settings")
        try Self.check(VTCompressionSessionPrepareToEncodeFrames(session), "encoder preparation")
    }

    deinit {
        if let decoder { VTDecompressionSessionInvalidate(decoder) }
        VTCompressionSessionInvalidate(encoder)
    }

    private func surface(_ buffer: CVPixelBuffer, _ format: MTLPixelFormat, _ plane: Int,
                         _ usage: MTLTextureUsage) throws -> Surface {
        let scale = plane == 0 ? 1 : 2
        let attrs = [kCVMetalTextureUsage: usage.rawValue] as CFDictionary
        var image: CVMetalTexture?
        try Self.check(CVMetalTextureCacheCreateTextureFromImage(nil, cache, buffer, attrs, format,
            Self.width / scale, Self.height / scale, plane, &image), "Metal texture")
        guard let image, let texture = CVMetalTextureGetTexture(image) else {
            throw PreviewError("Missing film codec Metal texture.")
        }
        return Surface(cache: cache, backing: image, texture: texture)
    }

    enum Skipped: Error { case frame }

    func nextInput() throws -> Input {
        // VideoToolbox may retain a submitted pixel buffer. Only the pool
        // can safely decide when that surface may be written again.
        var pixel: CVPixelBuffer?
        let limit = [kCVPixelBufferPoolAllocationThresholdKey: 4] as CFDictionary
        let status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, limit, &pixel)
        if status == kCVReturnWouldExceedAllocationThreshold { throw Skipped.frame }
        try Self.check(status, "input allocation")
        guard let pixel else { throw PreviewError("Missing film codec input.") }
        return try Input(pixel: pixel, y: surface(pixel, .r8Unorm, 0, .shaderWrite),
                         uv: surface(pixel, .rg8Unorm, 1, .shaderWrite), conversion: conversion)
    }

    private func makeDecoder(_ format: CMFormatDescription) throws -> VTDecompressionSession {
        let spec = [kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true] as CFDictionary
        var attrs = Self.nv12
        attrs[kCVPixelBufferPixelFormatTypeKey] = kCVPixelFormatType_32BGRA
        var session: VTDecompressionSession?
        try Self.check(VTDecompressionSessionCreate(allocator: nil, formatDescription: format,
            decoderSpecification: spec, imageBufferAttributes: attrs as CFDictionary, outputCallback: nil,
            decompressionSessionOut: &session), "decoder creation")
        guard let session else { throw PreviewError("Missing film codec decoder.") }
        return session
    }

    // The completion barriers below precede all reads of the callback results.
    private final class Reply<T> {
        var value: T?
        var status: OSStatus?
        func accept(_ status: OSStatus, _ value: T?) {
            self.status = status
            self.value = value
        }
        func get(_ step: String) throws -> T {
            guard let status else { throw PreviewError("Missing \(step) callback.") }
            try FilmVideoSession.check(status, step)
            guard let value else { throw Skipped.frame }
            return value
        }
    }

    func process(_ input: Input, keyFrame: Bool) throws -> Output {
        let encoded = Reply<CMSampleBuffer>()
        let pts = CMTime(value: sequence, timescale: 60)
        sequence += 1
        let options = keyFrame ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        try Self.check(VTCompressionSessionEncodeFrame(encoder, imageBuffer: input.pixel,
            presentationTimeStamp: pts, duration: CMTime(value: 1, timescale: 60),
            frameProperties: options, infoFlagsOut: nil) { status, flags, sample in
                encoded.accept(status, flags.contains(.frameDropped) ? nil : sample)
            }, "encode")
        try Self.check(VTCompressionSessionCompleteFrames(encoder, untilPresentationTimeStamp: pts), "encode drain")
        let sample = try encoded.get("encoded")
        guard CMSampleBufferDataIsReady(sample), sample.totalSampleSize > 0, sample.presentationTimeStamp == pts,
              let format = sample.formatDescription, format.mediaSubType == .h264 else {
            throw PreviewError("Invalid H.264 film sample.")
        }
        try Self.requireHardware(encoder, kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder)
        if decoder == nil { decoder = try makeDecoder(format) }
        guard let decoder else { throw PreviewError("Missing film codec decoder.") }
        let decoded = Reply<CVPixelBuffer>()
        try Self.check(VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample, flags: [],
            infoFlagsOut: nil) { status, flags, pixel, time, _ in
                decoded.accept(status, flags.contains(.frameDropped) || time != pts ? nil : pixel)
            }, "decode")
        try Self.check(VTDecompressionSessionWaitForAsynchronousFrames(decoder), "decode drain")
        let pixel = try decoded.get("decoded")
        try Self.requireHardware(decoder, kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder)
        guard CVPixelBufferGetPixelFormatType(pixel) == kCVPixelFormatType_32BGRA,
              CVPixelBufferGetWidth(pixel) == Self.width, CVPixelBufferGetHeight(pixel) == Self.height else {
            throw PreviewError("Unexpected film codec output format.")
        }
        return try Output(pixel: pixel, rgb: surface(pixel, .bgra8Unorm, 0, .shaderRead), bytes: sample.totalSampleSize)
    }
}
