#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import "FilmMeshRenderer.h"
#include <algorithm>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <vector>

namespace boo {
// The standalone test harness has no startup progress UI.
void startupReading(const std::filesystem::path&) {}
void startupAssetLoaded(const std::filesystem::path&) {}
}
struct Capture { std::vector<unsigned char> pixels; double gpuMs; };
static Capture capture(id<MTLDevice> device, id<MTLCommandQueue> queue, FilmMeshRenderer* renderer, float seconds, bool textured) {
    constexpr NSUInteger w=640,h=360;
    MTLTextureDescriptor* cd=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm_sRGB width:w height:h mipmapped:NO];
    cd.storageMode=MTLStorageModeShared; cd.usage=MTLTextureUsageRenderTarget;
    MTLTextureDescriptor* dd=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float width:w height:h mipmapped:NO];
    dd.storageMode=MTLStorageModePrivate; dd.usage=MTLTextureUsageRenderTarget;
    id<MTLTexture> color=[device newTextureWithDescriptor:cd], depth=[device newTextureWithDescriptor:dd];
    id<MTLCommandBuffer> cmd=[queue commandBuffer];
    MTLRenderPassDescriptor* pass=[MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture=color; pass.colorAttachments[0].loadAction=MTLLoadActionClear;
    pass.colorAttachments[0].storeAction=MTLStoreActionStore; pass.colorAttachments[0].clearColor=MTLClearColorMake(.015,.02,.03,1);
    pass.depthAttachment.texture=depth; pass.depthAttachment.loadAction=MTLLoadActionClear;
    pass.depthAttachment.storeAction=MTLStoreActionDontCare; pass.depthAttachment.clearDepth=1;
    id<MTLRenderCommandEncoder> encoder=[cmd renderCommandEncoderWithDescriptor:pass];
    if (!color || !depth || !cmd || !encoder) { std::fprintf(stderr,"render setup failed\n"); std::exit(1); }
    [renderer encode:encoder seconds:seconds aspect:float(w)/float(h) textured:textured];
    [encoder endEncoding]; [cmd commit]; [cmd waitUntilCompleted];
    if (cmd.status!=MTLCommandBufferStatusCompleted) { std::fprintf(stderr,"Metal failed: %s\n",cmd.error.localizedDescription.UTF8String); std::exit(1); }
    Capture result; result.pixels.resize(w*h*4); result.gpuMs=(cmd.GPUEndTime-cmd.GPUStartTime)*1000;
    [color getBytes:result.pixels.data() bytesPerRow:w*4 fromRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0];
    return result;
}
int main(int argc, const char* argv[]) { @autoreleasepool {
    if (argc != 4) { std::fprintf(stderr,"Usage: verify <assets> <metallib> <png>\n"); return 1; }
    id<MTLDevice> device=MTLCreateSystemDefaultDevice(); id<MTLCommandQueue> queue=[device newCommandQueue];
    NSError* error=nil;
    id<MTLLibrary> lib=[device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[2])] error:&error];
    FilmMeshRenderer* renderer=[[FilmMeshRenderer alloc] initWithDevice:device library:lib assetRoot:[NSURL fileURLWithPath:@(argv[1])]
        colorFormat:MTLPixelFormatRGBA8Unorm_sRGB error:&error];
    if (!renderer || !queue) { std::fprintf(stderr,"renderer initialization failed: %s\n",error.localizedDescription.UTF8String); return 1; }
    const auto textured=capture(device,queue,renderer,48,true), repeat=capture(device,queue,renderer,48,true);
    const auto plain=capture(device,queue,renderer,48,false), later=capture(device,queue,renderer,72,true), hidden=capture(device,queue,renderer,250,true);
    if (textured.pixels!=repeat.pixels) { std::fprintf(stderr,"repeated capture differs\n"); return 1; }
    size_t drawn=0, different=0, moved=0, hiddenDrawn=0;
    for (size_t i=0;i<textured.pixels.size();i+=4) {
        if (std::memcmp(&textured.pixels[i],textured.pixels.data(),3)) ++drawn;
        if (std::memcmp(&textured.pixels[i],&plain.pixels[i],3)) ++different;
        if (std::memcmp(&textured.pixels[i],&later.pixels[i],3)) ++moved;
        if (std::memcmp(&hidden.pixels[i],hidden.pixels.data(),3)) ++hiddenDrawn;
    }
    if (drawn<500 || different<500 || moved<500 || hiddenDrawn!=0) {
        std::fprintf(stderr,"unexpected output: drawn=%zu textured=%zu moved=%zu hidden=%zu\n",drawn,different,moved,hiddenDrawn); return 1;
    }
    NSBitmapImageRep* image=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:nil pixelsWide:640 pixelsHigh:360 bitsPerSample:8 samplesPerPixel:4
        hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:640*4 bitsPerPixel:32];
    std::memcpy(image.bitmapData,textured.pixels.data(),textured.pixels.size());
    NSData* png=[image representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    if (![png writeToFile:@(argv[3]) atomically:YES]) { std::fprintf(stderr,"PNG write failed\n"); return 1; }
    std::printf("%s | %lu original triangles | 48s: %zu visible pixels, %zu changed by original albedo, 72s: %zu changed by camera\n",
        device.name.UTF8String,(unsigned long)renderer.triangleCount,drawn,different,moved);
    std::printf("Repeat capture identical; 250s orchid correctly omitted; diagnostic draw %.2f ms GPU\nCapture: %s\n",textured.gpuMs,argv[3]);
    return 0;
} }
