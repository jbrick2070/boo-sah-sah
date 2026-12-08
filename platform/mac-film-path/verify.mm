#import "FilmDiffusePath.h"
#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <stdexcept>
#include <string>
#include <vector>
namespace boo { void startupReading(const std::filesystem::path&) {} void startupAssetLoaded(const std::filesystem::path&) {} }
void require(bool v,const char* why) { if(!v) throw std::runtime_error(why); }
int run(const char* assets,const char* libPath,const char* noPathLib,const char* imagePath) {
    auto device=MTLCreateSystemDefaultDevice(); auto queue=[device newCommandQueue]; NSError* error=nil;
    auto library=[device newLibraryWithURL:[NSURL fileURLWithPath:[NSString stringWithUTF8String:libPath]] error:&error];
    require(device && queue && library,"Metal setup failed");
    auto missing=[device newLibraryWithURL:[NSURL fileURLWithPath:[NSString stringWithUTF8String:noPathLib]] error:&error];
    error=nil; auto fallback=[[FilmDiffusePath alloc] initWithDevice:device queue:queue library:missing assetRoot:[NSURL fileURLWithPath:[NSString stringWithUTF8String:assets]] error:&error];
    require(!fallback && error,"Missing path shader did not report fallback");
    error=nil; auto path=[[FilmDiffusePath alloc] initWithDevice:device queue:queue library:library assetRoot:[NSURL fileURLWithPath:[NSString stringWithUTF8String:assets]] error:&error];
    if(!path) { std::fprintf(stderr,"%s\n",error.localizedDescription.UTF8String); throw std::runtime_error("Path initialization failed"); }
    require([path supportsSeconds:48.f] && ![path supportsSeconds:47.99f] && ![path supportsSeconds:48.01f] && ![path supportsSeconds:NAN],"Path time gate incorrect");
    auto runFrame=[&](NSUInteger width,NSUInteger height,uint32_t frame,bool readback) -> std::pair<std::vector<uint16_t>,double> {
        auto td=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float width:width height:height mipmapped:NO];
        td.storageMode=MTLStorageModeShared; td.usage=MTLTextureUsageShaderRead;
        auto hdr=[device newTextureWithDescriptor:td];
        std::vector<_Float16> base(width*height*4); for(size_t i=0;i<width*height;++i) {base[4*i]=.25f;base[4*i+1]=.5f;base[4*i+2]=.75f;base[4*i+3]=.625f;}
        [hdr replaceRegion:MTLRegionMake2D(0,0,width,height) mipmapLevel:0 withBytes:base.data() bytesPerRow:width*8];
        td=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Float width:width height:height mipmapped:NO];
        td.storageMode=MTLStorageModePrivate; td.usage=MTLTextureUsageShaderRead|MTLTextureUsageShaderWrite;
        auto depth=[device newTextureWithDescriptor:td]; require(hdr && depth,"Fixture texture allocation failed");
        auto command=[queue commandBuffer]; require([path encodeTestDepth:command texture:depth error:&error],"Depth fixture failed");
        require([path encode:command sceneHDR:hdr sceneDistance:depth seconds:47.f frame:0 error:&error]==hdr,"Unsupported time was not passthrough");
        auto result=[path encode:command sceneHDR:hdr sceneDistance:depth seconds:48.f frame:frame error:&error];
        if(!result) { std::fprintf(stderr,"%s\n",error.localizedDescription.UTF8String); throw std::runtime_error("Path encode failed"); }
        require(result!=hdr,"Supported path did not produce component output");
        id<MTLBuffer> read=nil;
        if(readback) {
            read=[device newBufferWithLength:width*height*8 options:MTLResourceStorageModeShared]; auto blit=[command blitCommandEncoder];
            [blit copyFromTexture:result sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(width,height,1)
                        toBuffer:read destinationOffset:0 destinationBytesPerRow:width*8 destinationBytesPerImage:width*height*8]; [blit endEncoding];
        }
        [command commit]; [command waitUntilCompleted]; require(command.status==MTLCommandBufferStatusCompleted,"GPU execution failed");
        std::vector<uint16_t> data; if(readback) { auto p=(const uint16_t*)read.contents; data.assign(p,p+width*height*4); }
        return {std::move(data),(command.GPUEndTime-command.GPUStartTime)*1000};
    };
    auto frame=runFrame(320,180,0,true).first, repeat=runFrame(320,180,0,true).first, next=runFrame(320,180,1,true).first;
    require(frame==repeat,"Same frame was not repeatable"); size_t changed=0, temporal=0, protectedPixels=0; float maxGain=0;
    for(size_t y=0;y<180;++y) for(size_t x=0;x<320;++x) {
        size_t i=(y*320+x)*4; _Float16 rgb[4]; std::memcpy(rgb,&frame[i],8);
        require(std::isfinite(float(rgb[0])) && std::isfinite(float(rgb[1])) && std::isfinite(float(rgb[2])) && rgb[3]==(_Float16).625f,"Non-finite output or altered alpha");
        require(rgb[0]>=(_Float16).25f && rgb[1]>=(_Float16).5f && rgb[2]>=(_Float16).75f,"Existing HDR lighting decreased");
        bool different=rgb[0]!=(_Float16).25f || rgb[1]!=(_Float16).5f || rgb[2]!=(_Float16).75f;
        if(different) { ++changed; maxGain=std::max(maxGain,float(rgb[0])-.25f); }
        if(frame[i]!=next[i] || frame[i+1]!=next[i+1] || frame[i+2]!=next[i+2]) ++temporal;
        if(x<40) { require(!different,"Depth-occluded strip was modified"); ++protectedPixels; }
    }
    require(changed>100 && temporal>100,"Path did not produce varied visible output");
    std::printf("PASS missing-shader fallback, time gate, repeatability and retained HDR/alpha; %zu changed pixels, %zu temporally varied; %zu nearer-depth pixels unchanged; max red gain %.5f\n",changed,temporal,protectedPixels,maxGain);
    if(imagePath) {
        NSBitmapImageRep* image=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:nil pixelsWide:320 pixelsHigh:180 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:1280 bitsPerPixel:32];
        require(image && image.bitmapData,"Image allocation failed");
        for(size_t i=0;i<320*180;++i) {
            _Float16 value[4]; std::memcpy(value,&frame[i*4],8);
            for(size_t c=0;c<3;++c) image.bitmapData[i*4+c]=uint8_t(std::pow(std::clamp(float(value[c]),0.f,1.f),1.f/2.2f)*255);
            image.bitmapData[i*4+3]=255;
        }
        NSData* png=[image representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        require(png && [png writeToFile:[NSString stringWithUTF8String:imagePath] atomically:YES],"Image write failed");
        std::printf("Diagnostic HDR composite image: %s\n",imagePath);
    }
    if(const char* profile=std::getenv("BOO_FILM_PATH_PROFILE"); profile && std::string(profile)=="1") {
        std::vector<double> samples; for(uint32_t i=0;i<33;++i) { auto v=runFrame(2560,1440,i,false).second; if(i>=3) samples.push_back(v); }
        std::sort(samples.begin(),samples.end()); std::printf("1440p depth-fixture + path GPU median %.2f ms p95 %.2f ms max %.2f ms (30 frames)\n",samples[15],samples[28],samples.back());
    }
    return 0;
}
int main(int argc,char** argv) { @autoreleasepool { if(argc!=4 && argc!=5) return 2; try{return run(argv[1],argv[2],argv[3],argc==5?argv[4]:nullptr);} catch(const std::exception& e){std::fprintf(stderr,"FAIL: %s\n",e.what());return 1;} } }
