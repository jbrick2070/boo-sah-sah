#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import "CodecMailbox.h"
#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <mutex>
#include <memory>
#include <thread>
#include <vector>
using Clock=std::chrono::steady_clock;
struct GpuSamples { std::mutex lock; std::vector<double> values; };
static void require(bool ok,NSString* m) { if(!ok) { std::fprintf(stderr,"FAIL: %s\n",m.UTF8String); std::exit(1); } }
static double percentile(std::vector<double> v,int p) { std::sort(v.begin(),v.end()); return v[(v.size()*p+99)/100-1]; }
static id<MTLTexture> texture(id<MTLDevice> dev,int width,int height) {
    MTLTextureDescriptor* d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:width height:height mipmapped:NO];
    d.usage=MTLTextureUsageShaderRead|MTLTextureUsageShaderWrite; d.storageMode=MTLStorageModePrivate; return [dev newTextureWithDescriptor:d];
}
static void compute(id<MTLCommandBuffer> cb,id<MTLComputePipelineState> p,id<MTLTexture> src,id<MTLTexture> dst) {
    id<MTLComputeCommandEncoder> e=[cb computeCommandEncoder]; [e setComputePipelineState:p]; [e setTexture:src atIndex:0]; [e setTexture:dst atIndex:1];
    [e dispatchThreads:MTLSizeMake(dst.width,dst.height,1) threadsPerThreadgroup:MTLSizeMake(16,8,1)]; [e endEncoding];
}
static void run(id<MTLDevice> device,id<MTLLibrary> library,bool replace,unsigned steps) {
    NSError* error=nil;
    CodecMailbox* box=[[CodecMailbox alloc] initWithDevice:device library:library inputWidth:1280 inputHeight:720 pixelFormat:MTLPixelFormatBGRA8Unorm error:&error];
    require(box!=nil,error.localizedDescription?:@"mailbox init");
    id<MTLCommandQueue> q=[device newCommandQueue];
    id<MTLTexture> scene=texture(device,2560,1440), scaled=texture(device,1280,720), cache=texture(device,1280,720), fallback=texture(device,1280,720), final=texture(device,2560,1440);
    id<MTLComputePipelineState> load=[device newComputePipelineStateWithFunction:[library newFunctionWithName:@"codecLoadedFixture"] error:&error];
    id<MTLComputePipelineState> scale=[device newComputePipelineStateWithFunction:[library newFunctionWithName:@"resample"] error:&error];
    id<MTLComputePipelineState> sub=[device newComputePipelineStateWithFunction:[library newFunctionWithName:@"codecSubstitute"] error:&error];
    require(q&&scene&&scaled&&cache&&fallback&&final&&load&&scale&&sub,@"loaded fixture setup");
    std::vector<double> snapshotTimes,queueTimes,workerTimes,readyTimes,cpuTimes; auto gpuStats=std::make_shared<GpuSamples>();
    uint64_t cached=0; int hardware=0,shader=0,accepted=0,busy=0,invalid=0; int maxAge=0;
    auto start=Clock::now(); constexpr int frames=150, warm=12; id<MTLCommandBuffer> last=nil;
    for(unsigned i=0;i<frames;++i) { @autoreleasepool {
        std::this_thread::sleep_until(start+std::chrono::microseconds(static_cast<int64_t>(i)*1000000/60));
        uint64_t seq=i+1, min=seq>2?seq-2:1;
        id<MTLCommandBuffer> cb=[q commandBuffer]; last=cb;
        id<MTLComputeCommandEncoder> e=[cb computeCommandEncoder]; [e setComputePipelineState:load]; [e setTexture:scene atIndex:0]; unsigned params[2]={i,steps}; [e setBytes:params length:sizeof(params) atIndex:0];
        [e dispatchThreads:MTLSizeMake(2560,1440,1) threadsPerThreadgroup:MTLSizeMake(16,8,1)]; [e endEncoding];
        CodecFrame* frame=[box tryAcquireAtLeastSequence:min]; bool useHardware=false;
        if(frame) {
            require(frame.generation==box.generation && frame.sequence>=min,@"stale frame acquired");
            id<MTLBlitCommandEncoder> b=[cb blitCommandEncoder];
            [b copyFromTexture:frame.texture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(1280,720,1) toTexture:cache destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0,0,0)]; [b endEncoding];
            cached=frame.sequence; useHardware=true;
            if(i>=warm) { snapshotTimes.push_back(frame.snapshotMilliseconds); queueTimes.push_back(frame.workerQueueMilliseconds); workerTimes.push_back(frame.workerMilliseconds); readyTimes.push_back(frame.elapsedMilliseconds); }
        } else if(cached && seq-cached<=2) useHardware=true;
        if(i>=warm) { if(useHardware) {++hardware;maxAge=std::max(maxAge,int(seq-cached));} else ++shader; }
        if(useHardware) compute(cb,scale,cache,final);
        else { compute(cb,sub,scene,fallback); compute(cb,scale,fallback,final); }
        // Match the player: old behavior submits only when no lease was acquired.
        bool doSubmit=!frame || replace;
        if(doSubmit) {
            compute(cb,scale,scene,scaled);
            auto t=Clock::now();
            CodecSubmitStatus status=frame?[box replaceFrame:frame withTexture:scaled commandBuffer:cb sequence:seq]:[box submitTexture:scaled commandBuffer:cb sequence:seq];
            double us=std::chrono::duration<double,std::micro>(Clock::now()-t).count(); if(i>=warm) cpuTimes.push_back(us);
            if(status==CodecSubmitAccepted) { if(i>=warm) ++accepted; frame=nil; }
            else { if(i>=warm) { if(status==CodecSubmitBusy) ++busy; else ++invalid; } }
        }
        if(frame) require([box releaseFrameOnCompletion:frame commandBuffer:cb],@"release lease");
        if(i>=warm) [cb addCompletedHandler:^(id<MTLCommandBuffer> done) { double ms=(done.GPUEndTime-done.GPUStartTime)*1000; if(done.status==MTLCommandBufferStatusCompleted && ms>0) {std::lock_guard<std::mutex> guard(gpuStats->lock); gpuStats->values.push_back(ms);} }];
        [cb commit];
    }}
    [last waitUntilCompleted];
    std::vector<double> gpuTimes; {std::lock_guard<std::mutex> guard(gpuStats->lock); gpuTimes=gpuStats->values;}
    require(![box tryFailure] && invalid==0 && hardware>0 && !readyTimes.empty() && gpuTimes.size()>100 && box.encoderHardwareVerified && box.decoderHardwareVerified,@"loaded trial failed or hardware unverified");
    std::printf("%s: %d post-warm frames, hardware %d, shader %d, accepted %d, busy %d, max age %d\n",replace?"replace lease":"original lease",frames-warm,hardware,shader,accepted,busy,maxAge);
    std::printf("GPU p50 %.2f p95 %.2f ms; input snapshot p95 %.2f ms, worker queue p95 %.2f ms, codec worker p95 %.2f ms, ready p95 %.2f ms; submit CPU p95 %.1f us\n",percentile(gpuTimes,50),percentile(gpuTimes,95),percentile(snapshotTimes,95),percentile(queueTimes,95),percentile(workerTimes,95),percentile(readyTimes,95),percentile(cpuTimes,95));
}
int main(int argc,const char** argv) { @autoreleasepool {
    require(argc==2 || argc==3,@"usage: benchmark_loaded <metallib> [steps]");
    unsigned steps=argc==3?unsigned(std::strtoul(argv[2],nullptr,10)):8;
    id<MTLDevice> d=MTLCreateSystemDefaultDevice(); NSError* error=nil;
    id<MTLLibrary> lib=[d newLibraryWithURL:[NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]]] error:&error]; require(lib!=nil,error.localizedDescription?:@"library");
    std::printf("Synthetic 2560x1440 graph, 1280x720 codec, paced 60 Hz, %u GPU load iterations\n",steps);
    run(d,lib,false,steps); run(d,lib,true,steps);
    std::puts("Synthetic GPU workload only; no real film, on-screen presentation, or full-film performance measured.");
} }
