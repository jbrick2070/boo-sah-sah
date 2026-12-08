#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import "CityMetalRenderer.h"
#include <cstdio>
#include <cstring>
#include <cmath>
#include <filesystem>
#include <vector>
namespace boo { void startupReading(const std::filesystem::path&) {} void startupAssetLoaded(const std::filesystem::path&) {} }
struct Capture { std::vector<unsigned char> pixels; NSUInteger visible,instances,batches; double gpuMs; };
static Capture capture(id<MTLDevice> device,id<MTLCommandQueue> queue,CityMetalRenderer* renderer,float seconds,uint32_t kit) {
    constexpr NSUInteger w=640,h=360;
    MTLTextureDescriptor* cd=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm_sRGB width:w height:h mipmapped:NO];
    cd.storageMode=MTLStorageModeShared; cd.usage=MTLTextureUsageRenderTarget;
    MTLTextureDescriptor* dd=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float width:w height:h mipmapped:NO];
    dd.storageMode=MTLStorageModePrivate; dd.usage=MTLTextureUsageRenderTarget;
    id<MTLTexture> color=[device newTextureWithDescriptor:cd],depth=[device newTextureWithDescriptor:dd];
    MTLRenderPassDescriptor* pass=[MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture=color; pass.colorAttachments[0].loadAction=MTLLoadActionClear; pass.colorAttachments[0].storeAction=MTLStoreActionStore;
    pass.colorAttachments[0].clearColor=MTLClearColorMake(.015,.02,.03,1);
    pass.depthAttachment.texture=depth; pass.depthAttachment.loadAction=MTLLoadActionClear; pass.depthAttachment.clearDepth=1; pass.depthAttachment.storeAction=MTLStoreActionDontCare;
    id<MTLCommandBuffer> command=[queue commandBuffer]; id<MTLRenderCommandEncoder> encoder=[command renderCommandEncoderWithDescriptor:pass];
    if(!color || !depth || !command || !encoder) { std::fprintf(stderr,"render setup failed\n"); std::exit(1); }
    [renderer encode:encoder seconds:seconds kit:kit aspect:float(w)/h];
    Capture result; result.visible=renderer.lastVisiblePlacements; result.instances=renderer.lastInstances; result.batches=renderer.lastBatches;
    [encoder endEncoding]; [command commit]; [command waitUntilCompleted];
    if(command.status!=MTLCommandBufferStatusCompleted) { std::fprintf(stderr,"GPU command failed: %s\n",command.error.localizedDescription.UTF8String); std::exit(1); }
    result.pixels.resize(w*h*4); result.gpuMs=(command.GPUEndTime-command.GPUStartTime)*1000;
    [color getBytes:result.pixels.data() bytesPerRow:w*4 fromRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0]; return result;
}
static bool save(const Capture& capture,NSString* path) {
    NSBitmapImageRep* image=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:nil pixelsWide:640 pixelsHigh:360 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:640*4 bitsPerPixel:32];
    if(!image || !image.bitmapData) return false;
    std::memcpy(image.bitmapData,capture.pixels.data(),capture.pixels.size());
    NSData* png=[image representationUsingType:NSBitmapImageFileTypePNG properties:@{}]; return png && [png writeToFile:path atomically:YES];
}
int main(int argc,const char* argv[]) { @autoreleasepool {
    if(argc!=4) { std::fprintf(stderr,"Usage: city-verify <assets> <metallib> <output.png>\n"); return 1; }
    id<MTLDevice> device=MTLCreateSystemDefaultDevice(); id<MTLCommandQueue> queue=[device newCommandQueue]; NSError* error=nil;
    id<MTLLibrary> library=[device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[2])] error:&error];
    CityMetalRenderer* renderer=[[CityMetalRenderer alloc] initWithDevice:device library:library assetRoot:[NSURL fileURLWithPath:@(argv[1])] colorFormat:MTLPixelFormatRGBA8Unorm_sRGB error:&error];
    if(!renderer || !queue) { std::fprintf(stderr,"initialization failed: %s\n",error.localizedDescription.UTF8String); return 1; }
    const float rows[12]{2,0,-1,3,0,4,0,-2,1,0,2,5};
    id<MTLBuffer> transform=[device newBufferWithBytes:rows length:sizeof(rows) options:MTLResourceStorageModeShared];
    id<MTLBuffer> output=[device newBufferWithLength:4*sizeof(float) options:MTLResourceStorageModeShared];
    id<MTLComputePipelineState> test=[device newComputePipelineStateWithFunction:[library newFunctionWithName:@"cityTransformReference"] error:&error];
    id<MTLCommandBuffer> command=[queue commandBuffer]; id<MTLComputeCommandEncoder> encoder=[command computeCommandEncoder];
    if(!transform || !output || !test || !encoder) { std::fprintf(stderr,"transform test setup failed\n"); return 1; }
    [encoder setComputePipelineState:test]; [encoder setBuffer:transform offset:0 atIndex:0]; [encoder setBuffer:output offset:0 atIndex:1];
    [encoder dispatchThreads:MTLSizeMake(1,1,1) threadsPerThreadgroup:MTLSizeMake(1,1,1)]; [encoder endEncoding]; [command commit]; [command waitUntilCompleted];
    const float* result=static_cast<const float*>(output.contents); const float expected[4]{3,-.8f,6,1};
    for(int i=0;i<4;++i) if(command.status!=MTLCommandBufferStatusCompleted || !std::isfinite(result[i]) || std::abs(result[i]-expected[i])>1e-5f) {
        std::fprintf(stderr,"GPU instance transform mismatch at %d\n",i); return 1;
    }
    const auto taipei=capture(device,queue,renderer,12,2),repeat=capture(device,queue,renderer,12,2);
    const auto shenzhen=capture(device,queue,renderer,250,1),shanghai=capture(device,queue,renderer,86,0);
    if(taipei.pixels!=repeat.pixels || shanghai.visible || shanghai.instances || shanghai.batches) { std::fprintf(stderr,"determinism or Shanghai baseline failed\n"); return 1; }
    size_t taipeiPixels=0,shenzhenPixels=0,shanghaiPixels=0;
    for(size_t i=0;i<taipei.pixels.size();i+=4) {
        if(std::memcmp(&taipei.pixels[i],shanghai.pixels.data(),3)) ++taipeiPixels;
        if(std::memcmp(&shenzhen.pixels[i],shanghai.pixels.data(),3)) ++shenzhenPixels;
        if(std::memcmp(&shanghai.pixels[i],shanghai.pixels.data(),3)) ++shanghaiPixels;
    }
    if(taipeiPixels<100 || shenzhenPixels<100 || shanghaiPixels || !taipei.batches || !shenzhen.batches) {
        std::fprintf(stderr,"unexpected city output Taipei=%zu Shenzhen=%zu Shanghai=%zu\n",taipeiPixels,shenzhenPixels,shanghaiPixels); return 1;
    }
    NSString* outputPath=@(argv[3]); NSString* shenzhenPath=[outputPath stringByAppendingString:@".shenzhen.png"];
    if(!save(taipei,outputPath) || !save(shenzhen,shenzhenPath)) { std::fprintf(stderr,"PNG write failed\n"); return 1; }
    std::printf("Taipei 12s: %lu visible placements, %lu submesh instances in %lu batches, %zu pixels, GPU %.2f ms\n",(unsigned long)taipei.visible,(unsigned long)taipei.instances,(unsigned long)taipei.batches,taipeiPixels,taipei.gpuMs);
    std::printf("Shenzhen 250s: %lu visible placements, %lu submesh instances in %lu batches, %zu pixels, GPU %.2f ms\n",(unsigned long)shenzhen.visible,(unsigned long)shenzhen.instances,(unsigned long)shenzhen.batches,shenzhenPixels,shenzhen.gpuMs);
    std::printf("Shanghai: no generated modules as in the source; repeat and GPU transform reference passed\nCaptures: %s and %s\n",argv[3],shenzhenPath.UTF8String);
    return 0;
} }
