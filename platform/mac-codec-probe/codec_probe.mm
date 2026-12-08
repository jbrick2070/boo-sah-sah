#import <CoreFoundation/CoreFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <VideoToolbox/VideoToolbox.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <mutex>
#include <string>
#include <vector>

namespace {
constexpr int kWidth = 640, kHeight = 360, kFrames = 16, kFPS = 60;
struct State {
    std::mutex mutex;
    std::vector<CMSampleBufferRef> encoded;
    std::vector<CVPixelBufferRef> originals;
    std::vector<bool> seen = std::vector<bool>(kFrames, false);
    int errors = 0, decoded = 0;
    double squaredY = 0, squaredUV = 0;
    uint64_t countY = 0, countUV = 0;
};

void encodeCallback(void* context, void*, OSStatus status, VTEncodeInfoFlags flags, CMSampleBufferRef sample) {
    auto& s = *static_cast<State*>(context);
    std::lock_guard<std::mutex> lock(s.mutex);
    if (status != noErr || (flags & kVTEncodeInfo_FrameDropped) || !sample || !CMSampleBufferDataIsReady(sample)) {
        std::fprintf(stderr, "encode callback failed: status=%d flags=%u sample=%p\n", (int)status, (unsigned)flags, sample);
        ++s.errors; return;
    }
    CFRetain(sample);
    s.encoded.push_back(sample);
}

void decodeCallback(void* context, void*, OSStatus status, VTDecodeInfoFlags flags,
                    CVImageBufferRef image, CMTime pts, CMTime) {
    auto& s = *static_cast<State*>(context);
    std::lock_guard<std::mutex> lock(s.mutex);
    int index = CMTIME_IS_NUMERIC(pts) ? static_cast<int>(std::llround(CMTimeGetSeconds(pts) * kFPS)) : -1;
    if (status != noErr || (flags & kVTDecodeInfo_FrameDropped) || !image || index < 0 || index >= kFrames || s.seen[index]) {
        std::fprintf(stderr, "decode callback failed: status=%d flags=%u frame=%d image=%p\n", (int)status, (unsigned)flags, index, image);
        ++s.errors; return;
    }
    CVPixelBufferRef src = s.originals[index];
    CVPixelBufferRef dst = image;
    if (CVPixelBufferGetPixelFormatType(dst) != kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
        CVPixelBufferGetPlaneCount(dst) != 2 || CVPixelBufferGetWidth(dst) != kWidth || CVPixelBufferGetHeight(dst) != kHeight) {
        std::fprintf(stderr, "unexpected decoded pixel format or dimensions\n"); ++s.errors; return;
    }
    if (CVPixelBufferLockBaseAddress(src, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) { ++s.errors; return; }
    if (CVPixelBufferLockBaseAddress(dst, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) {
        CVPixelBufferUnlockBaseAddress(src, kCVPixelBufferLock_ReadOnly); ++s.errors; return;
    }
    for (int plane = 0; plane < 2; ++plane) {
        const auto* a = static_cast<const uint8_t*>(CVPixelBufferGetBaseAddressOfPlane(src, plane));
        const auto* b = static_cast<const uint8_t*>(CVPixelBufferGetBaseAddressOfPlane(dst, plane));
        const size_t as = CVPixelBufferGetBytesPerRowOfPlane(src, plane), bs = CVPixelBufferGetBytesPerRowOfPlane(dst, plane);
        const size_t rows = CVPixelBufferGetHeightOfPlane(src, plane);
        // For NV12 each chroma sample is an interleaved Cb,Cr pair.
        const size_t rowBytes = kWidth;
        for (size_t y = 0; y < rows; ++y) for (size_t x = 0; x < rowBytes; ++x) {
            double d = static_cast<int>(a[y * as + x]) - static_cast<int>(b[y * bs + x]);
            if (plane == 0) { s.squaredY += d * d; ++s.countY; }
            else { s.squaredUV += d * d; ++s.countUV; }
        }
    }
    CVPixelBufferUnlockBaseAddress(dst, kCVPixelBufferLock_ReadOnly);
    CVPixelBufferUnlockBaseAddress(src, kCVPixelBufferLock_ReadOnly);
    s.seen[index] = true; ++s.decoded;
}

bool check(OSStatus status, const char* what) {
    if (status == noErr) return true;
    std::fprintf(stderr, "%s failed: OSStatus %d\n", what, (int)status); return false;
}
bool hardware(VTSessionRef session, CFStringRef key, const char* label) {
    CFTypeRef value = nullptr;
    OSStatus status = VTSessionCopyProperty(session, key, kCFAllocatorDefault, &value);
    bool result = status == noErr && value && CFGetTypeID(value) == CFBooleanGetTypeID() && CFBooleanGetValue((CFBooleanRef)value);
    std::printf("%s hardware property: %s (OSStatus %d)\n", label, result ? "true" : "false or unavailable", (int)status);
    if (value) CFRelease(value);
    return result;
}
CVPixelBufferRef makeFrame(int frame) {
    CVPixelBufferRef pixel = nullptr;
    if (CVPixelBufferCreate(kCFAllocatorDefault, kWidth, kHeight, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nullptr, &pixel) != kCVReturnSuccess) return nullptr;
    if (CVPixelBufferLockBaseAddress(pixel, 0) != kCVReturnSuccess) { CFRelease(pixel); return nullptr; }
    auto* y = static_cast<uint8_t*>(CVPixelBufferGetBaseAddressOfPlane(pixel, 0));
    auto* uv = static_cast<uint8_t*>(CVPixelBufferGetBaseAddressOfPlane(pixel, 1));
    size_t ys = CVPixelBufferGetBytesPerRowOfPlane(pixel, 0), uvs = CVPixelBufferGetBytesPerRowOfPlane(pixel, 1);
    for (int row = 0; row < kHeight; ++row) for (int col = 0; col < kWidth; ++col)
        y[row * ys + col] = static_cast<uint8_t>(16 + ((col * 150 / kWidth + row * 35 / kHeight + frame * 2 + ((col / 80 + row / 60) % 2) * 20) % 220));
    for (int row = 0; row < kHeight / 2; ++row) for (int col = 0; col < kWidth; col += 2) {
        uv[row * uvs + col] = static_cast<uint8_t>(80 + (col * 70 / kWidth));
        uv[row * uvs + col + 1] = static_cast<uint8_t>(90 + (row * 70 / (kHeight / 2)));
    }
    CVPixelBufferUnlockBaseAddress(pixel, 0);
    return pixel;
}
}

int main(int argc, char** argv) {
    double minimumPSNR = 30;
    if (argc == 3 && std::string(argv[1]) == "--minimum-psnr") {
        char* end = nullptr;
        minimumPSNR = std::strtod(argv[2], &end);
        if (!end || end == argv[2] || *end || !std::isfinite(minimumPSNR) || minimumPSNR < 0) {
            std::fprintf(stderr, "Invalid minimum PSNR\n"); return 2;
        }
    } else if (argc != 1) {
        std::fprintf(stderr, "Usage: codec_probe [--minimum-psnr dB]\n"); return 2;
    }
    State state;
    VTCompressionSessionRef encoder = nullptr;
    VTDecompressionSessionRef decoder = nullptr;
    bool ok = true;
    CFDictionaryRef encoderSpec = (__bridge CFDictionaryRef)@{(__bridge NSString*)kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: @YES};
    ok = check(VTCompressionSessionCreate(kCFAllocatorDefault, kWidth, kHeight, kCMVideoCodecType_H264, encoderSpec, nullptr, nullptr, encodeCallback, &state, &encoder), "create hardware H.264 encoder");
    if (ok) {
        int bitrate = 8000000;
        CFNumberRef number = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &bitrate);
        ok = check(VTSessionSetProperty(encoder, kVTCompressionPropertyKey_AverageBitRate, number), "set bitrate") &&
             check(VTSessionSetProperty(encoder, kVTCompressionPropertyKey_RealTime, kCFBooleanTrue), "set realtime") &&
             check(VTSessionSetProperty(encoder, kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse), "disable reordering") &&
             check(VTCompressionSessionPrepareToEncodeFrames(encoder), "prepare encoder");
        CFRelease(number);
        ok = hardware(encoder, kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder, "Encoder") && ok;
    }
    const auto encodeStart = std::chrono::steady_clock::now();
    for (int i = 0; ok && i < kFrames; ++i) {
        CVPixelBufferRef frame = makeFrame(i);
        if (!frame) { std::fprintf(stderr, "frame allocation failed\n"); ok = false; break; }
        state.originals.push_back(frame);
        ok = check(VTCompressionSessionEncodeFrame(encoder, frame, CMTimeMake(i, kFPS), CMTimeMake(1, kFPS), nullptr, nullptr, nullptr), "encode frame");
    }
    if (encoder) ok = check(VTCompressionSessionCompleteFrames(encoder, kCMTimeInvalid), "flush encoder") && ok;
    const auto encodeEnd = std::chrono::steady_clock::now();
    if (ok && (state.errors || state.encoded.size() != kFrames)) {
        std::fprintf(stderr, "encoded frames=%zu expected=%d callback errors=%d\n", state.encoded.size(), kFrames, state.errors); ok = false;
    }
    if (ok) {
        CMFormatDescriptionRef format = CMSampleBufferGetFormatDescription(state.encoded[0]);
        CFDictionaryRef decoderSpec = (__bridge CFDictionaryRef)@{(__bridge NSString*)kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: @YES};
        CFDictionaryRef attrs = (__bridge CFDictionaryRef)@{(__bridge NSString*)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)};
        VTDecompressionOutputCallbackRecord callback{decodeCallback, &state};
        ok = check(VTDecompressionSessionCreate(kCFAllocatorDefault, format, decoderSpec, attrs, &callback, &decoder), "create hardware H.264 decoder");
        if (ok) ok = hardware(decoder, kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder, "Decoder");
    }
    const auto decodeStart = std::chrono::steady_clock::now();
    for (auto sample : state.encoded) {
        if (!ok) break;
        ok = check(VTDecompressionSessionDecodeFrame(decoder, sample, 0, nullptr, nullptr), "decode frame");
    }
    if (decoder) ok = check(VTDecompressionSessionWaitForAsynchronousFrames(decoder), "wait for decoder") && ok;
    const auto decodeEnd = std::chrono::steady_clock::now();
    if (ok && (state.errors || state.decoded != kFrames || state.countY == 0 || state.countUV == 0)) {
        std::fprintf(stderr, "decoded frames=%d expected=%d callback errors=%d\n", state.decoded, kFrames, state.errors); ok = false;
    }
    if (ok) {
        const auto psnr = [](double sum, uint64_t count) { return sum == 0 ? INFINITY : 10 * std::log10(255.0 * 255.0 * count / sum); };
        double y = psnr(state.squaredY, state.countY), uv = psnr(state.squaredUV, state.countUV);
        std::printf("H.264 NV12 round trip: %d/%d frames, %dx%d at %d fps, 8 Mbps\n", state.decoded, kFrames, kWidth, kHeight, kFPS);
        std::printf("PSNR: Y %.2f dB, interleaved CbCr %.2f dB (8-bit peak 255; threshold %.2f dB each)\n", y, uv, minimumPSNR);
        std::printf("Batch wall time: encode %.2f ms, decode and CPU comparison %.2f ms (not per-frame latency)\n",
                    std::chrono::duration<double, std::milli>(encodeEnd - encodeStart).count(),
                    std::chrono::duration<double, std::milli>(decodeEnd - decodeStart).count());
        if (y < minimumPSNR || uv < minimumPSNR) { std::fprintf(stderr, "fidelity below probe threshold\n"); ok = false; }
    }
    if (decoder) { VTDecompressionSessionInvalidate(decoder); CFRelease(decoder); }
    if (encoder) { VTCompressionSessionInvalidate(encoder); CFRelease(encoder); }
    for (auto sample : state.encoded) CFRelease(sample);
    for (auto frame : state.originals) CFRelease(frame);
    std::printf("Codec probe: %s\n", ok ? "PASS" : "FAIL");
    return ok ? 0 : 1;
}
