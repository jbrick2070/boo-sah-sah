#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <MetalKit/MetalKit.h>
#import "FilmCodec.h"
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <vector>
#include <atomic>
#include <barrier>
#include <thread>
static void require(bool ok,NSString* message) { if(!ok) { std::fprintf(stderr,"FAIL: %s\n",message.UTF8String); std::exit(1); } }
int main(int argc,const char** argv) { @autoreleasepool {
    require(argc==2 || argc==4,@"Usage: verify <metallib> [--image path]");
    NSError* error=nil; id<MTLDevice> device=MTLCreateSystemDefaultDevice();
    id<MTLLibrary> lib=[device newLibraryWithURL:[NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]]] error:&error];
    require(lib!=nil,error.localizedDescription?:@"no Metal library");
    FilmCodec* codec=[[FilmCodec alloc] initWithDevice:device library:lib error:&error];
    require(codec!=nil,error.localizedDescription?:@"codec init");
    id<MTLCommandQueue> queue=[device newCommandQueue];
    MTLTextureDescriptor* td=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:1280 height:720 mipmapped:NO];
    td.usage=MTLTextureUsageShaderRead|MTLTextureUsageShaderWrite; td.storageMode=MTLStorageModeShared;
    id<MTLTexture> clean=[device newTextureWithDescriptor:td];
    bool useImage=argc==4 && !std::strcmp(argv[2],"--image"); require(argc==2 || useImage,@"unknown option");
    id<MTLTexture> image=nil;
    if(useImage) {
        MTKTextureLoader* loader=[[MTKTextureLoader alloc] initWithDevice:device];
        image=[loader newTextureWithContentsOfURL:[NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[3]]] options:@{MTKTextureLoaderOptionSRGB:@NO} error:&error];
        require(image!=nil,error.localizedDescription?:@"cannot load image");
    }
    id<MTLFunction> function=[lib newFunctionWithName:useImage?@"resample":@"fixture"];
    id<MTLComputePipelineState> stage=[device newComputePipelineStateWithFunction:function error:&error];
    require(stage!=nil,error.localizedDescription?:@"fixture pipeline");
    std::vector<double> times; double squared=0; uint64_t samples=0;
    constexpr unsigned frames=24; std::vector<unsigned char> source(1280*720*4), decoded(source.size());
    for(unsigned i=0;i<frames;++i) {
        id<MTLCommandBuffer> cmd=[queue commandBuffer]; id<MTLComputeCommandEncoder> e=[cmd computeCommandEncoder];
        [e setComputePipelineState:stage];
        if(useImage) { [e setTexture:image atIndex:0]; [e setTexture:clean atIndex:1]; }
        else { [e setTexture:clean atIndex:0]; [e setBytes:&i length:sizeof(i) atIndex:0]; }
        [e dispatchThreads:MTLSizeMake(1280,720,1) threadsPerThreadgroup:MTLSizeMake(16,8,1)]; [e endEncoding]; [cmd commit]; [cmd waitUntilCompleted];
        require(cmd.status==MTLCommandBufferStatusCompleted,@"fixture GPU command");
        id<MTLTexture> result=[codec processCompletedTexture:clean error:&error];
        require(result!=nil,error.localizedDescription?:@"round trip failed");
        require(result.width==1280 && result.height==720 && codec.encoderHardwareVerified && codec.decoderHardwareVerified,@"unverified output/hardware");
        times.push_back(codec.lastRoundTripMilliseconds);
        [clean getBytes:source.data() bytesPerRow:1280*4 fromRegion:MTLRegionMake2D(0,0,1280,720) mipmapLevel:0];
        [result getBytes:decoded.data() bytesPerRow:1280*4 fromRegion:MTLRegionMake2D(0,0,1280,720) mipmapLevel:0];
        for(size_t j=0;j<source.size();j+=4) for(int c=0;c<3;++c) { double diff=int(source[j+c])-int(decoded[j+c]); squared+=diff*diff; ++samples; }
    }
    std::sort(times.begin(),times.end()); double psnr=10*std::log10(255.0*255.0*samples/squared);
    std::printf("GPU texture H.264: %u frames, 1280x720, 60 fps, 950 kbps, hardware encode/decode verified\n",frames);
    std::printf("RGB PSNR %.2f dB vs clean scaled input, round-trip wall ms p50 %.2f p95 %.2f max %.2f (includes blocking GPU+codec; fixture %s)\n",psnr,times[times.size()/2],times[(times.size()*95+99)/100-1],times.back(),useImage?"film capture":"GPU synthetic");
    require(std::isfinite(psnr) && psnr>=20,@"RGB quality below 20 dB fixture threshold");
    require([codec processCompletedTexture:nil error:&error]==nil && error!=nil,@"invalid input did not fail closed");
    id<MTLComputePipelineState> fallback=[device newComputePipelineStateWithFunction:[lib newFunctionWithName:@"codecSubstitute"] error:&error];
    id<MTLTexture> fallbackOut=[device newTextureWithDescriptor:td]; require(fallback && fallbackOut,@"fallback setup");
    id<MTLCommandBuffer> fb=[queue commandBuffer]; id<MTLComputeCommandEncoder> enc=[fb computeCommandEncoder];
    [enc setComputePipelineState:fallback]; [enc setTexture:clean atIndex:0]; [enc setTexture:fallbackOut atIndex:1];
    [enc dispatchThreads:MTLSizeMake(1280,720,1) threadsPerThreadgroup:MTLSizeMake(16,8,1)]; [enc endEncoding]; [fb commit]; [fb waitUntilCompleted];
    require(fb.status==MTLCommandBufferStatusCompleted,@"fallback GPU command");
    [fallbackOut getBytes:decoded.data() bytesPerRow:1280*4 fromRegion:MTLRegionMake2D(0,0,1280,720) mipmapLevel:0];
    auto sample=[&](double u,double v,int c) {
        double x=std::clamp(u*1280-.5,0.,1279.), y=std::clamp(v*720-.5,0.,719.);
        int x0=int(x), y0=int(y), x1=std::min(x0+1,1279), y1=std::min(y0+1,719); double a=x-x0,b=y-y0;
        auto at=[&](int xx,int yy){return source[(yy*1280+xx)*4+(2-c)]/255.;};
        return (1-b)*((1-a)*at(x0,y0)+a*at(x1,y0))+b*((1-a)*at(x0,y1)+a*at(x1,y1));
    };
    double maxError=0;
    for(int yy=11;yy<720;yy+=71) for(int xx=7;xx<1280;xx+=127) {
        double u=(xx+.5)/1280.,v=(yy+.5)/720.; double bu=(std::floor(u*160)+.5)/160,bv=(std::floor(v*90)+.5)/90;
        double cu=(std::floor(u*320)+.5)/320,cv=(std::floor(v*180)+.5)/180;
        double fine[3],blk[3],chr[3]; for(int c=0;c<3;++c) {fine[c]=sample(u,v,c);blk[c]=sample(bu,bv,c);chr[c]=sample(cu,cv,c);}
        auto luma=[](const double* a){return .2126*a[0]+.7152*a[1]+.0722*a[2];};
        double quant=std::floor((.42*luma(fine)+.58*luma(blk))*28+.5)/28.;
        for(int c=0;c<3;++c) { double expected=std::clamp(chr[c]*quant/std::max(luma(chr),.001),0.,1.); double actual=decoded[(yy*1280+xx)*4+(2-c)]/255.; maxError=std::max(maxError,std::abs(expected-actual)); }
    }
    require(maxError<.012,@"fallback formula mismatch");
    std::printf("Shader substitute: PASS; sampled CPU formula max absolute error %.6f (8-bit output)\n",maxError);
    std::barrier rendezvous(8); std::atomic<int> accepted{0},busy{0},other{0}; std::vector<std::thread> threads;
    for(int i=0;i<8;++i) threads.emplace_back([&]{ @autoreleasepool {
        rendezvous.arrive_and_wait(); NSError* e=nil;
        if([codec processCompletedTexture:clean error:&e]) ++accepted;
        else if(e && e.code==-2) ++busy; else ++other;
    }});
    for(auto& t:threads) t.join();
    require(accepted>=1 && busy>=1 && other==0,@"concurrent calls did not drop busy frames safely");
    std::printf("One-frame bound: %d accepted, %d busy/fallback, %d errors across simultaneous calls\n",accepted.load(),busy.load(),other.load());
    std::puts("Film codec GPU round trip: PASS; invalid input returns fallback signal");
} }
