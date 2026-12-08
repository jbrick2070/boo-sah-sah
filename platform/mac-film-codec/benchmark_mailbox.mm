#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import "CodecMailbox.h"
#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <thread>
#include <vector>
using Clock=std::chrono::steady_clock;
static void require(bool ok,NSString* m) { if(!ok) { std::fprintf(stderr,"FAIL: %s\n",m.UTF8String); std::exit(1); } }
static double p95(std::vector<double> v) { std::sort(v.begin(),v.end()); return v[(v.size()*95+99)/100-1]; }
int main(int argc,const char** argv) { @autoreleasepool {
    require(argc==2,@"usage: benchmark_mailbox <metallib>"); NSError* error=nil;
    id<MTLDevice> device=MTLCreateSystemDefaultDevice();
    id<MTLLibrary> library=[device newLibraryWithURL:[NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]]] error:&error];
    CodecMailbox* box=[[CodecMailbox alloc] initWithDevice:device library:library inputWidth:1280 inputHeight:720 pixelFormat:MTLPixelFormatBGRA8Unorm error:&error];
    require(box!=nil,error.localizedDescription?:@"codec mailbox init");
    id<MTLCommandQueue> q=[device newCommandQueue];
    MTLTextureDescriptor* d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:1280 height:720 mipmapped:NO]; d.usage=MTLTextureUsageShaderRead|MTLTextureUsageShaderWrite; d.storageMode=MTLStorageModePrivate;
    id<MTLTexture> source=[device newTextureWithDescriptor:d];
    id<MTLComputePipelineState> fixture=[device newComputePipelineStateWithFunction:[library newFunctionWithName:@"fixture"] error:&error];
    require(q && source && fixture,@"fixture setup");
    std::vector<double> submitTimes,readyTimes; int accepted=0,busy=0,delivered=0,maxAge=0;
    auto start=Clock::now(); constexpr int frames=180;
    for(unsigned i=0;i<frames;++i) { @autoreleasepool {
        auto deadline=start+std::chrono::microseconds(static_cast<int64_t>(i)*1000000/60); std::this_thread::sleep_until(deadline);
        uint64_t current=i+1, min=current>2?current-2:1;
        CodecFrame* result=[box tryAcquireAtLeastSequence:min];
        if(result) {
            require(result.generation==box.generation && result.sequence>=min,@"stale delivery");
            maxAge=std::max(maxAge,int(current-result.sequence)); readyTimes.push_back(result.elapsedMilliseconds); ++delivered;
            require([box releaseFrame:result afterCommandBuffer:nil],@"release benchmark result");
        }
        id<MTLCommandBuffer> cb=[q commandBuffer]; id<MTLComputeCommandEncoder> e=[cb computeCommandEncoder];
        [e setComputePipelineState:fixture]; [e setTexture:source atIndex:0]; [e setBytes:&i length:sizeof(i) atIndex:0];
        [e dispatchThreads:MTLSizeMake(1280,720,1) threadsPerThreadgroup:MTLSizeMake(16,8,1)]; [e endEncoding];
        auto submittedAt=Clock::now(); CodecSubmitStatus status=[box submitTexture:source commandBuffer:cb sequence:current];
        submitTimes.push_back(std::chrono::duration<double,std::micro>(Clock::now()-submittedAt).count());
        if(status==CodecSubmitAccepted) { ++accepted; [cb commit]; }
        else if(status==CodecSubmitBusy) ++busy;
        else { NSError* failure=[box tryFailure]; require(false,failure.localizedDescription?:@"mailbox submission failed"); }
    }}
    for(int i=0;i<500;++i) { CodecFrame* result=[box tryAcquireAtLeastSequence:frames-2]; if(result) { ++delivered; maxAge=std::max(maxAge,int(frames-result.sequence)); readyTimes.push_back(result.elapsedMilliseconds); [box releaseFrame:result afterCommandBuffer:nil]; break; } [NSThread sleepForTimeInterval:.002]; }
    require(accepted>0 && delivered>0 && accepted+busy==frames && ![box tryFailure] && box.encoderHardwareVerified && box.decoderHardwareVerified,@"no hardware frames delivered or mailbox failure");
    std::sort(readyTimes.begin(),readyTimes.end()); std::sort(submitTimes.begin(),submitTimes.end());
    std::printf("Mailbox paced fixture: %d attempts at 60 Hz; accepted %d, busy %d, delivered %d, max acquired age %d ticks\n",frames,accepted,busy,delivered,maxAge);
    std::printf("Submit CPU us p50 %.2f p95 %.2f max %.2f; submit-to-ready ms p50 %.2f p95 %.2f max %.2f (%zu samples)\n",submitTimes[submitTimes.size()/2],p95(submitTimes),submitTimes.back(),readyTimes[readyTimes.size()/2],p95(readyTimes),readyTimes.back(),readyTimes.size());
    std::puts("Unloaded synthetic scheduling only; no film rendering, presentation or A/V synchronization measured.");
} }
