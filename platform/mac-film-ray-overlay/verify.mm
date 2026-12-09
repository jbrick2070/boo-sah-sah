#import "../mac-film-original-graph/OriginalOpaqueRenderer.h"
#import "FilmRayPass.h"
#include "../mac-film-scene-constants/FilmSceneConstants.hpp"
#include "../mac-film-mesh/FilmCamera.hpp"
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <stdexcept>
#include <thread>
#include <vector>
@interface OriginalOpaqueRenderer (RayTest)
- (FilmRayPass *)newOriginalRayPassWithRasterDirectory:(NSURL *)raster
                                          rayDirectory:(NSURL *)ray
                                                 error:(NSError **)error;
- (id<MTLBuffer>)testCounter;
@end
namespace {
void ok(bool b, const char *s) {
    if (!b)
        throw std::runtime_error(s ? s : "Test failure");
}
std::pair<FilmLiveSceneResult, FilmSharedCameraSnapshot> demand(int seconds, uint64_t seq) {
    boo::FrameContext f{};
    f.samplePosition = 48000ll * seconds;
    auto c = macfilm::filmCamera(f.samplePosition);
    boo::mac::FilmSceneOptions o;
    o.width = 320;
    o.height = 180;
    std::string why;
    boo::mac::FilmSceneResult src;
    ok(boo::mac::buildFilmSceneConstants(f, c, o, src, why), why.c_str());
    FilmLiveSceneResult l{};
    l.valid = true;
    l.status = FilmLiveSceneReady;
    l.seeking = true;
    l.frame = f.samplePosition;
    l.timeline = seq;
    l.omissions = src.omissions;
    l.river = src.river;
    l.orbital = src.orbital;
    l.quality = uint32_t(f.qualityPreset);
    l.effectsDetail = f.effectsDetail;
    l.motionScale = f.motionScale;
    l.irisAngle = f.moodIrisAngle;
    l.bloom = f.moodBloomStrength;
    l.lightTension = f.moodIntensity;
    l.spectralShift = f.moodPaletteAccent;
    l.cutAccent = f.moodCutAccent;
    for (int i = 0; i < 3; i++) {
        l.camera.eye[i] = c.eye[i];
        l.camera.target[i] = c.target[i];
        l.camera.up[i] = c.up[i];
    }
    l.camera.fovYRadians = c.fovYRadians;
    l.camera.reveal = c.revealOpen01;
    l.camera.pulse = c.emissivePulse;
    l.camera.shotIndex = c.shotIndex;
    l.camera.focusWeight = c.focusWeight;
    l.camera.focusDistance = c.focusDistance;
    l.camera.rasterFocusDistance = c.rasterFocusDistance;
    l.camera.anamorphicWeight = c.anamorphicWeight;
    l.camera.insert = uint32_t(c.insert);
    memcpy(l.scene.bytes, &src.constants, sizeof(src.constants));
    FilmSharedCameraSnapshot shared{};
    auto checked = [FilmSharedCamera new];
    NSError *e = nil;
    ok([checked resolve:&l frame:l.frame timeline:seq width:320 height:180 out:&shared error:&e],
       e.localizedDescription.UTF8String);
    l.seeking = false;
    return {l, shared};
}
void done(id<MTLCommandBuffer> b) {
    [b commit];
    [b waitUntilCompleted];
    ok(b.status == MTLCommandBufferStatusCompleted, b.error.localizedDescription.UTF8String);
}
struct Image {
    std::vector<uint16_t> hdr;
    std::vector<float> dist, focus, z;
};
struct Before {
    std::array<id<MTLBuffer>, 4> b;
    Image image() const {
        size_t n = 320 * 180;
        Image a;
        a.hdr.resize(n * 4);
        a.dist.resize(n);
        a.focus.resize(n);
        a.z.resize(n);
        memcpy(a.hdr.data(), b[0].contents, n * 8);
        memcpy(a.dist.data(), b[1].contents, n * 4);
        memcpy(a.focus.data(), b[2].contents, n * 4);
        memcpy(a.z.data(), b[3].contents, n * 4);
        return a;
    }
};
struct Targets {
    id<MTLTexture> hdr, dist, focus, z;
    id<MTLDevice> d;
    id<MTLCommandQueue> q;
    Targets(id<MTLDevice> dev, id<MTLCommandQueue> queue) : d(dev), q(queue) {
        auto target = [&](MTLPixelFormat f, bool priv = false) {
            auto t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f
                                                                        width:320
                                                                       height:180
                                                                    mipmapped:NO];
            t.storageMode = priv ? MTLStorageModePrivate : MTLStorageModeShared;
            t.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
            return [d newTextureWithDescriptor:t];
        };
        hdr = target(MTLPixelFormatRGBA16Float);
        dist = target(MTLPixelFormatR32Float);
        focus = target(MTLPixelFormatR32Float);
        z = target(MTLPixelFormatDepth32Float, true);
    }
    void fallback(id<MTLCommandBuffer> cb, OriginalOpaqueRenderer *r, FilmLiveSceneResult &l,
                  FilmSharedCameraSnapshot &camera) {
        auto pass = [MTLRenderPassDescriptor renderPassDescriptor];
        for (int i : {0, 1, 7}) {
            auto a = pass.colorAttachments[i];
            a.texture = i == 0 ? hdr : i == 1 ? dist : focus;
            a.loadAction = MTLLoadActionClear;
            a.storeAction = MTLStoreActionStore;
            a.clearColor = i ? MTLClearColorMake(3200, 0, 0, 0) : MTLClearColorMake(.125, .25, .375, 1);
        }
        pass.depthAttachment.texture = z;
        pass.depthAttachment.loadAction = MTLLoadActionClear;
        pass.depthAttachment.storeAction = MTLStoreActionStore;
        pass.depthAttachment.clearDepth = 1;
        auto en = [cb renderCommandEncoderWithDescriptor:pass];
        NSError *err = nil;
        ok([r encode:en
                    seconds:float(double(l.frame) / 48000)
                      width:320
                     height:180
                tensorField:nil
                  liveScene:&l
               sharedCamera:&camera
                      error:&err],
           err.localizedDescription.UTF8String);
        [en endEncoding];
    }
    Before copy(id<MTLCommandBuffer> cb) {
        Before copy;
        auto bl = [cb blitCommandEncoder];
        std::array<id<MTLTexture>, 4> source{hdr, dist, focus, z};
        for (int i = 0; i < 4; i++) {
            size_t row = 320 * (i ? 4 : 8), size = row * 180;
            copy.b[i] = [d newBufferWithLength:size options:MTLResourceStorageModeShared];
            [bl copyFromTexture:source[i]
                             sourceSlice:0
                             sourceLevel:0
                            sourceOrigin:MTLOriginMake(0, 0, 0)
                              sourceSize:MTLSizeMake(320, 180, 1)
                                toBuffer:copy.b[i]
                       destinationOffset:0
                  destinationBytesPerRow:row
                destinationBytesPerImage:size];
        }
        [bl endEncoding];
        return copy;
    }
    Image pixels() {
        Image i;
        size_t n = 320 * 180;
        i.hdr.resize(n * 4);
        i.dist.resize(n);
        i.focus.resize(n);
        i.z.resize(n);
        auto rg = MTLRegionMake2D(0, 0, 320, 180);
        [hdr getBytes:i.hdr.data() bytesPerRow:320 * 8 fromRegion:rg mipmapLevel:0];
        [dist getBytes:i.dist.data() bytesPerRow:320 * 4 fromRegion:rg mipmapLevel:0];
        [focus getBytes:i.focus.data() bytesPerRow:320 * 4 fromRegion:rg mipmapLevel:0];
        auto buf = [d newBufferWithLength:n * 4 options:MTLResourceStorageModeShared];
        auto cb = [q commandBuffer];
        auto bl = [cb blitCommandEncoder];
        [bl copyFromTexture:z
                         sourceSlice:0
                         sourceLevel:0
                        sourceOrigin:MTLOriginMake(0, 0, 0)
                          sourceSize:MTLSizeMake(320, 180, 1)
                            toBuffer:buf
                   destinationOffset:0
              destinationBytesPerRow:320 * 4
            destinationBytesPerImage:n * 4];
        [bl endEncoding];
        done(cb);
        memcpy(i.z.data(), buf.contents, n * 4);
        return i;
    }
};
void compare(const Image &a, const Image &b, bool changes, size_t &changed) {
    ok(a.z == b.z && a.dist == b.dist && a.focus == b.focus,
       "RT overlay altered source depth/distance/focus");
    changed = 0;
    for (size_t i = 0; i < a.z.size(); i++) {
        bool delta = false;
        for (unsigned j = 0; j < 4; j++) {
            uint16_t w = b.hdr[i * 4 + j];
            ok((w & 0x7c00) != 0x7c00, "Nonfinite ray HDR");
            delta |= a.hdr[i * 4 + j] != w;
        }
        if (delta) {
            ok(a.z[i] < 1.f, "Ray pass changed uncovered sky");
            changed++;
        }
    }
    ok(changes ? changed > 8 : changed == 0, "Unexpected ray/fallback framebuffer delta");
}
} // namespace
int main(int argc, char **argv) {
    @autoreleasepool {
        try {
            ok(argc == 3, "verify <raster> <rays>");
            auto d = MTLCreateSystemDefaultDevice();
            auto q = [d newCommandQueue];
            NSError *err = nil;
            NSURL *raster = [NSURL fileURLWithPath:@(argv[1])],
                  *rays = [NSURL fileURLWithPath:@(argv[2])];
            auto original =
                [[OriginalOpaqueRenderer alloc] initWithDevice:d
                                                     assetRoot:[NSURL fileURLWithPath:@"assets"]
                                               shaderDirectory:raster
                                                         error:&err];
            ok(original, err.localizedDescription.UTF8String);
            auto overlay = [original newOriginalRayPassWithRasterDirectory:raster
                                                              rayDirectory:rays
                                                                     error:&err];
            ok(overlay, err.localizedDescription.UTF8String);
            Targets targets(d, q);
            for (int sec : {105, 175, 86, 250}) {
                @autoreleasepool {
                    original.sourceWetnessEnabled = (sec == 250);
                    overlay.sourceWetnessEnabled = original.sourceWetnessEnabled;
                    auto [l, c] = demand(sec, sec);
                    auto base = [q commandBuffer];
                    targets.fallback(base, original, l, c);
                    done(base);
                    auto baseline = targets.pixels();
                    auto apply = [&](BOOL partial, FilmSharedCameraSnapshot *camera, bool expect) {
                        auto cb = [q commandBuffer];
                        targets.fallback(cb, original, l, c);
                        auto before = targets.copy(cb);
                        auto did = [overlay encodeAfterSourceOpaque:cb
                                                             sample:l.frame
                                                           timeline:l.timeline
                                                               live:&l
                                                             camera:camera
                                                       allowPartial:partial
                                                                hdr:targets.hdr
                                                        storedDepth:targets.z
                                                             tensor:nil];
                        ok(bool(did) == expect, overlay.status.UTF8String);
                        done(cb);
                        baseline = before.image();
                    };
                    size_t changed = 0;
                    apply(NO, &c, false);
                    compare(baseline, targets.pixels(), false, changed);
                    auto end = std::chrono::steady_clock::now() + std::chrono::seconds(30);
                    while (![overlay prefetchSample:l.frame
                                           timeline:l.timeline
                                               live:&l
                                             camera:&c
                                       allowPartial:YES]) {
                        ok(std::chrono::steady_clock::now() < end, overlay.status.UTF8String);
                        std::this_thread::sleep_for(std::chrono::milliseconds(2));
                    }
                    apply(NO, &c, false);
                    compare(baseline, targets.pixels(), false, changed);
                    uint32_t *counts = (uint32_t *)original.testCounter.contents;
                    std::fill_n(counts, 3, 0);
                    apply(YES, &c, true);
                    auto ray = targets.pixels();
                    compare(baseline, ray, true, changed);
                    ok(counts[1] > 0, "Original fragment did not trace any rays");
                    printf("t=%d sourceOpaque=%lu snapshotBatches=%lu snapshotInstances=%lu "
                           "changedHDR=%zu sourceShaderQueries=%u depth/distance/focus=identical\n",
                           sec, original.opaquePacketCount, overlay.drawCount, overlay.instanceCount,
                           changed, counts[1]);
                    fflush(stdout);
                    auto bad = c;
                    bad.frame++;
                    apply(YES, &bad, false);
                    compare(baseline, targets.pixels(), false, changed);
                    apply(YES, &c, false);
                    compare(baseline, targets.pixels(), false, changed);
                }
            }
            puts("PASS missing coverage, stale source identity and invalidated scene preserve all "
                 "fallback pixels");
            return 0;
        } catch (const std::exception &e) {
            fprintf(stderr, "%s\n", e.what());
            return 1;
        }
    }
}
