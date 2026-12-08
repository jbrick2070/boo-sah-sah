#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import "FilmRayShadowRenderer.h"
#import "../mac-film-mesh/FilmMeshRenderer.h"
#include <algorithm>
#include <bit>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <filesystem>
#include <stdexcept>
#include <string>
#include <vector>

namespace boo { void startupReading(const std::filesystem::path&) {} void startupAssetLoaded(const std::filesystem::path&) {} }
namespace {
void require(bool ok,const char* why) { if(!ok) throw std::runtime_error(why); }
float halfFloat(uint16_t x) { return float(std::bit_cast<_Float16>(x)); }
uint16_t halfBits(float x) { return std::bit_cast<uint16_t>(static_cast<_Float16>(x)); }

struct Frame { std::vector<uint16_t> pixels; double gpuMs=0; };
struct Test {
    id<MTLDevice> device;
    id<MTLCommandQueue> queue;
    FilmMeshRenderer* mesh;
    FilmRayShadowRenderer* shadow;
    double setupMs;

    Test(const char* root,const char* libraryPath) {
        device=MTLCreateSystemDefaultDevice(); queue=[device newCommandQueue]; require(device && queue,"No Metal device");
        NSError* error=nil;
        id<MTLLibrary> library=[device newLibraryWithURL:[NSURL fileURLWithPath:[NSString stringWithUTF8String:libraryPath]] error:&error];
        require(library,"No test Metal library");
        NSURL* assets=[NSURL fileURLWithPath:[NSString stringWithUTF8String:root]];
        mesh=[[FilmMeshRenderer alloc] initWithDevice:device library:library assetRoot:assets colorFormat:MTLPixelFormatRGBA16Float sceneOcclusion:YES error:&error];
        require(mesh,"Could not initialize existing film mesh renderer");
        const auto start=std::chrono::steady_clock::now();
        shadow=[[FilmRayShadowRenderer alloc] initWithDevice:device queue:queue library:library assetRoot:assets error:&error];
        setupMs=std::chrono::duration<double,std::milli>(std::chrono::steady_clock::now()-start).count();
        if(!shadow) { std::fprintf(stderr,"Shadow setup: %s\n",error.localizedDescription.UTF8String ?: "unknown error"); throw std::runtime_error("Could not initialize partial ray shadows"); }
        require(![shadow supportsSeconds:44.999f] && [shadow supportsSeconds:45.f] && [shadow supportsSeconds:81.999f] && ![shadow supportsSeconds:82.f],"Shadow interval boundaries incorrect");
    }
    id<MTLTexture> texture(NSUInteger w,NSUInteger h,MTLPixelFormat format,MTLTextureUsage usage,MTLStorageMode storage) {
        MTLTextureDescriptor* d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:w height:h mipmapped:NO]; d.storageMode=storage; d.usage=usage;
        id<MTLTexture> t=[device newTextureWithDescriptor:d]; require(t,"Texture allocation failed"); return t;
    }
    Frame frame(uint32_t width,uint32_t height,float seconds,bool enabled,bool capture) {
        id<MTLTexture> color=texture(width,height,MTLPixelFormatRGBA16Float,MTLTextureUsageRenderTarget|MTLTextureUsageShaderRead,MTLStorageModeShared);
        id<MTLTexture> distance=texture(width,height,MTLPixelFormatR32Float,MTLTextureUsageRenderTarget|MTLTextureUsageShaderRead,MTLStorageModeShared);
        id<MTLTexture> background=texture(width,height,MTLPixelFormatR32Float,MTLTextureUsageShaderRead,MTLStorageModeShared);
        id<MTLTexture> depth=texture(width,height,MTLPixelFormatDepth32Float,MTLTextureUsageRenderTarget,MTLStorageModePrivate);
        std::vector<float> far(width*height,1000.f); [background replaceRegion:MTLRegionMake2D(0,0,width,height) mipmapLevel:0 withBytes:far.data() bytesPerRow:width*sizeof(float)];
        MTLRenderPassDescriptor* p=[MTLRenderPassDescriptor renderPassDescriptor];
        p.colorAttachments[0].texture=color; p.colorAttachments[0].loadAction=MTLLoadActionClear; p.colorAttachments[0].storeAction=MTLStoreActionStore; p.colorAttachments[0].clearColor=MTLClearColorMake(.03,.04,.06,1);
        p.colorAttachments[1].texture=distance; p.colorAttachments[1].loadAction=MTLLoadActionClear; p.colorAttachments[1].storeAction=MTLStoreActionStore; p.colorAttachments[1].clearColor=MTLClearColorMake(1000,0,0,0);
        p.depthAttachment.texture=depth; p.depthAttachment.loadAction=MTLLoadActionClear; p.depthAttachment.clearDepth=1;
        id<MTLCommandBuffer> cmd=[queue commandBuffer]; id<MTLRenderCommandEncoder> enc=[cmd renderCommandEncoderWithDescriptor:p];
        require(cmd && enc,"Could not start baseline mesh pass");
        [mesh encode:enc seconds:seconds aspect:float(width)/height materialOptions:7 sceneOptions:3 sceneDistance:background]; [enc endEncoding];
        id<MTLTexture> output=color; NSError* error=nil;
        if(enabled) output=[shadow encode:cmd sceneHDR:color sceneDistance:distance seconds:seconds error:&error];
        if(!output) { std::fprintf(stderr,"Shadow encode: %s\n",error.localizedDescription.UTF8String ?: "unknown error"); throw std::runtime_error("Shadow encoding failed"); }
        if(enabled && (seconds<45.f || seconds>=82.f)) require(output==color,"Unsupported frame must use the original HDR texture");
        const size_t row=width*4*sizeof(uint16_t),length=row*height;
        id<MTLBuffer> readback=nil;
        if(capture) {
            readback=[device newBufferWithLength:length options:MTLResourceStorageModeShared]; id<MTLBlitCommandEncoder> blit=[cmd blitCommandEncoder];
            require(readback && blit,"Readback allocation failed");
            [blit copyFromTexture:output sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(width,height,1) toBuffer:readback destinationOffset:0 destinationBytesPerRow:row destinationBytesPerImage:length];
            [blit endEncoding];
        }
        [cmd commit]; [cmd waitUntilCompleted]; require(cmd.status==MTLCommandBufferStatusCompleted,"Metal test frame failed");
        Frame frame; frame.gpuMs=(cmd.GPUEndTime-cmd.GPUStartTime)*1000;
        if(capture) { const auto* p=static_cast<const uint16_t*>(readback.contents); frame.pixels.assign(p,p+width*height*4); }
        return frame;
    }
    void blockedTest() {
        constexpr uint32_t w=320,h=180; const size_t row=w*4*sizeof(uint16_t),length=row*h;
        id<MTLTexture> color=texture(w,h,MTLPixelFormatRGBA16Float,MTLTextureUsageShaderRead,MTLStorageModeShared);
        id<MTLTexture> near=texture(w,h,MTLPixelFormatR32Float,MTLTextureUsageShaderRead,MTLStorageModeShared);
        std::vector<uint16_t> original(w*h*4); std::vector<float> close(w*h,.05f);
        for(size_t i=0;i<w*h;++i) { original[4*i]=halfBits(.2f); original[4*i+1]=halfBits(.3f); original[4*i+2]=halfBits(.4f); original[4*i+3]=halfBits(.7f); }
        [color replaceRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0 withBytes:original.data() bytesPerRow:row];
        [near replaceRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0 withBytes:close.data() bytesPerRow:w*sizeof(float)];
        id<MTLCommandBuffer> cmd=[queue commandBuffer]; NSError* error=nil;
        id<MTLTexture> output=[shadow encode:cmd sceneHDR:color sceneDistance:near seconds:48.f error:&error]; require(output && output!=color,"Blocked test did not encode");
        id<MTLBuffer> b=[device newBufferWithLength:length options:MTLResourceStorageModeShared]; id<MTLBlitCommandEncoder> copy=[cmd blitCommandEncoder];
        [copy copyFromTexture:output sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(w,h,1) toBuffer:b destinationOffset:0 destinationBytesPerRow:row destinationBytesPerImage:length]; [copy endEncoding];
        [cmd commit]; [cmd waitUntilCompleted]; require(cmd.status==MTLCommandBufferStatusCompleted,"Blocked test command failed");
        const auto* result=static_cast<const uint16_t*>(b.contents);
        require(std::equal(original.begin(),original.end(),result),"Occluded selected meshes changed foreground HDR pixels");
    }
};
}

int main(int argc,char** argv) {
    @autoreleasepool {
        if(argc!=4) { std::fprintf(stderr,"Usage: verify assets library output.png\n"); return 2; }
        try {
            Test test(argv[1],argv[2]); test.blockedTest();
            (void)test.frame(320,180,44.999f,true,false); (void)test.frame(320,180,82.f,true,false);
            for(float seconds : {45.f,55.f,70.f,81.5f}) {
                const auto a=test.frame(320,180,seconds,false,true), b=test.frame(320,180,seconds,true,true);
                size_t changed=0;
                for(size_t i=0;i<a.pixels.size();i+=4) {
                    if(a.pixels[i]!=b.pixels[i] || a.pixels[i+1]!=b.pixels[i+1] || a.pixels[i+2]!=b.pixels[i+2]) ++changed;
                }
                require(changed>20,"No visible partial shadows at an interior or boundary sample");
            }
            const Frame base=test.frame(640,360,48.f,false,true), shaded=test.frame(640,360,48.f,true,true);
            require(base.pixels.size()==shaded.pixels.size(),"Capture sizes differ");
            size_t changed=0,brightened=0; float maxDelta=0;
            for(size_t i=0;i<base.pixels.size();i+=4) {
                bool differs=false;
                for(size_t c=0;c<3;++c) {
                    const float before=halfFloat(base.pixels[i+c]),after=halfFloat(shaded.pixels[i+c]);
                    require(std::isfinite(before) && std::isfinite(after),"Nonfinite HDR value");
                    const float delta=after-before; maxDelta=std::max(maxDelta,std::abs(delta));
                    if(std::abs(delta)>.001f) differs=true;
                    if(delta>.01f) ++brightened;
                }
                if(differs) ++changed;
                require(base.pixels[i+3]==shaded.pixels[i+3],"Shadow pass changed scene alpha");
            }
            require(changed>100 && brightened==0,"Partial shadows did not darken visible pixels correctly");
            NSBitmapImageRep* image=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:nil pixelsWide:640 pixelsHigh:360 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:640*4 bitsPerPixel:32];
            require(image && image.bitmapData,"Image allocation failed");
            for(size_t i=0;i<640*360;++i) { for(size_t c=0;c<3;++c) image.bitmapData[i*4+c]=uint8_t(std::pow(std::clamp(halfFloat(shaded.pixels[i*4+c]),0.f,1.f),1.f/2.2f)*255); image.bitmapData[i*4+3]=255; }
            NSData* png=[image representationUsingType:NSBitmapImageFileTypePNG properties:@{}]; require(png && [png writeToFile:[NSString stringWithUTF8String:argv[3]] atomically:YES],"Image write failed");
            std::vector<double> times;
            for(int i=0;i<33;++i) { const auto sample=test.frame(640,360,48.f,true,false); if(i>=3) times.push_back(sample.gpuMs); }
            std::sort(times.begin(),times.end());
            std::printf("%s | existing mesh + partial ray shadows at 48s: %zu changed pixels, max HDR channel delta %.6f; %zu meaningful brightenings\n",test.device.name.UTF8String,changed,maxDelta,brightened);
            std::printf("PASS interval boundaries, original alpha, and exact foreground-occluder preservation; AS/material setup %.3f ms wall\n",test.setupMs);
            std::printf("640x360 mesh+shadow GPU (no background/bloom/display): 30 warmed frames median %.3f p95 %.3f max %.3f ms; image %s\n",times[15],times[28],times.back(),argv[3]);
            return 0;
        } catch(const std::exception& e) { std::fprintf(stderr,"Partial ray shadow verification failed: %s\n",e.what()); return 1; }
    }
}
