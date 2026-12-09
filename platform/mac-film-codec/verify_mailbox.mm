#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import "CodecMailbox.h"
#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <vector>
@interface CodecMailbox (Verification)
- (void)forceNextWorkerFailureForTest;
@end

static void require(bool ok,NSString* message) { if(!ok) { std::fprintf(stderr,"FAIL: %s\n",message.UTF8String); std::exit(1); } }
int main(int argc,const char** argv) { @autoreleasepool {
    require(argc==2,@"usage: verify_mailbox <metallib>"); NSError* error=nil;
    id<MTLDevice> device=MTLCreateSystemDefaultDevice();
    id<MTLLibrary> lib=[device newLibraryWithURL:[NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]]] error:&error];
    require(lib!=nil,error.localizedDescription?:@"Metal library");
    CodecMailbox* box=[[CodecMailbox alloc] initWithDevice:device library:lib inputWidth:1280 inputHeight:720 pixelFormat:MTLPixelFormatBGRA8Unorm error:&error];
    require(box!=nil,error.localizedDescription?:@"mailbox init");
    id<MTLCommandQueue> queue=[device newCommandQueue];
    MTLTextureDescriptor* d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:1280 height:720 mipmapped:NO];
    d.usage=MTLTextureUsageShaderRead|MTLTextureUsageShaderWrite; d.storageMode=MTLStorageModeShared;
    id<MTLTexture> input=[device newTextureWithDescriptor:d], held=[device newTextureWithDescriptor:d];
    id<MTLComputePipelineState> fixture=[device newComputePipelineStateWithFunction:[lib newFunctionWithName:@"fixture"] error:&error];
    require(input && held && fixture,@"fixture setup");
    auto addFixture=[&](id<MTLCommandBuffer> cb,unsigned frame) { id<MTLComputeCommandEncoder> e=[cb computeCommandEncoder]; [e setComputePipelineState:fixture]; [e setTexture:input atIndex:0]; [e setBytes:&frame length:sizeof(frame) atIndex:0]; [e dispatchThreads:MTLSizeMake(1280,720,1) threadsPerThreadgroup:MTLSizeMake(16,8,1)]; [e endEncoding]; };
    auto acquire=[&](uint64_t minimum) -> CodecFrame* { for(int i=0;i<2500;++i) { CodecFrame* f=[box tryAcquireAtLeastSequence:minimum]; if(f) return f; [NSThread sleepForTimeInterval:.002]; } return nil; };
    id<MTLCommandBuffer> first=[queue commandBuffer]; addFixture(first,0);
    auto before=std::chrono::steady_clock::now();
    require([box submitTexture:input commandBuffer:first sequence:1]==CodecSubmitAccepted,@"initial submit");
    double submitUs=std::chrono::duration<double,std::micro>(std::chrono::steady_clock::now()-before).count();
    id<MTLCommandBuffer> rejected=[queue commandBuffer];
    require([box submitTexture:input commandBuffer:rejected sequence:2]==CodecSubmitBusy,@"second submit not dropped");
    require(![box tryAcquireAtLeastSequence:1],@"result before GPU copy");
    [first commit]; [first waitUntilCompleted]; require(first.status==MTLCommandBufferStatusCompleted,@"first GPU copy");
    std::vector<unsigned char> original(1280*720*4), changed(original.size()), result(original.size());
    [input getBytes:original.data() bytesPerRow:1280*4 fromRegion:MTLRegionMake2D(0,0,1280,720) mipmapLevel:0];
    id<MTLCommandBuffer> mutate=[queue commandBuffer]; addFixture(mutate,40); [mutate commit]; [mutate waitUntilCompleted];
    [input getBytes:changed.data() bytesPerRow:1280*4 fromRegion:MTLRegionMake2D(0,0,1280,720) mipmapLevel:0];
    CodecFrame* frame=acquire(1); require(frame && frame.sequence==1 && frame.generation==box.generation && box.encoderHardwareVerified && box.decoderHardwareVerified,@"missing first frame or hardware proof");
    [frame.texture getBytes:result.data() bytesPerRow:1280*4 fromRegion:MTLRegionMake2D(0,0,1280,720) mipmapLevel:0];
    double mseA=0,mseB=0; for(size_t i=0;i<result.size();i+=4) for(int c=0;c<3;++c) { double a=int(result[i+c])-int(original[i+c]), b=int(result[i+c])-int(changed[i+c]); mseA+=a*a; mseB+=b*b; }
    require(mseA>0 && mseB>mseA*4,@"output did not preserve submitted snapshot");
    id<MTLCommandBuffer> consume=[queue commandBuffer]; id<MTLBlitCommandEncoder> blit=[consume blitCommandEncoder];
    [blit copyFromTexture:frame.texture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(1280,720,1) toTexture:held destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0,0,0)]; [blit endEncoding];
    require([box replaceFrame:frame withTexture:input commandBuffer:consume sequence:2]==CodecSubmitAccepted,@"lease replacement submission");
    require([box submitTexture:input commandBuffer:rejected sequence:2]==CodecSubmitBusy,@"slot reused before consumer completion");
    [consume commit]; [consume waitUntilCompleted];
    [held getBytes:changed.data() bytesPerRow:1280*4 fromRegion:MTLRegionMake2D(0,0,1280,720) mipmapLevel:0];
    require(changed==result,@"leased texture changed before GPU consumer finished");
    auto submitEventually=[&](uint64_t seq) -> id<MTLCommandBuffer> {
        for(int i=0;i<2500;++i) { id<MTLCommandBuffer> cb=[queue commandBuffer]; CodecSubmitStatus s=[box submitTexture:input commandBuffer:cb sequence:seq];
            if(s==CodecSubmitAccepted) return cb; require(s==CodecSubmitBusy,@"unexpected submit status"); [NSThread sleepForTimeInterval:.002]; }
        return nil;
    };
    CodecFrame* secondFrame=acquire(2); require(secondFrame!=nil,@"second frame missing");
    require(secondFrame.sequence==2,@"replacement returned wrong sequence");
    double firstMs=frame.elapsedMilliseconds, secondMs=secondFrame.elapsedMilliseconds;
    require([box releaseFrame:secondFrame afterCommandBuffer:nil],@"discard unused frame");
    id<MTLCommandBuffer> stale=submitEventually(3); require(stale!=nil,@"submit stale candidate"); [stale commit]; [stale waitUntilCompleted];
    id<MTLCommandBuffer> invalidated=nil;
    for(int i=0;i<2500 && !invalidated;++i) {
        require(![box tryAcquireAtLeastSequence:4],@"minimum sequence accepted stale frame");
        id<MTLCommandBuffer> cb=[queue commandBuffer]; CodecSubmitStatus status=[box submitTexture:input commandBuffer:cb sequence:4];
        if(status==CodecSubmitAccepted) invalidated=cb; else { require(status==CodecSubmitBusy,@"stale candidate status"); [NSThread sleepForTimeInterval:.002]; }
    }
    require(invalidated!=nil,@"stale result was not discarded");
    uint64_t oldGeneration=box.generation, newGeneration=[box invalidate]; require(newGeneration==oldGeneration+1,@"generation increment");
    [invalidated commit]; [invalidated waitUntilCompleted];
    id<MTLCommandBuffer> after=submitEventually(5); require(after!=nil,@"invalidated copy did not drain"); [after commit];
    CodecFrame* fresh=acquire(5); require(fresh && fresh.sequence==5 && fresh.generation==newGeneration,@"stale generation returned");
    id<MTLCommandBuffer> replacing=[queue commandBuffer];
    id<MTLBlitCommandEncoder> oldUse=[replacing blitCommandEncoder];
    [oldUse copyFromTexture:fresh.texture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(1280,720,1) toTexture:held destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0,0,0)]; [oldUse endEncoding];
    require([box replaceFrame:fresh withTexture:input commandBuffer:replacing sequence:6]==CodecSubmitAccepted,@"replace before invalidation");
    uint64_t afterInvalidate=[box invalidate]; [replacing commit];
    id<MTLCommandBuffer> afterReplacement=submitEventually(7); require(afterReplacement!=nil,@"invalidated replacement did not drain"); [afterReplacement commit];
    CodecFrame* next=acquire(7); require(next && next.sequence==7 && next.generation==afterInvalidate,@"invalidated replacement exposed stale frame");
    uint64_t newest=[box invalidate];
    id<MTLCommandBuffer> attempt=[queue commandBuffer];
    require([box replaceFrame:next withTexture:input commandBuffer:attempt sequence:8]==CodecSubmitInvalid,@"invalidated lease accepted for replacement");
    require(next.generation!=newest && [box releaseFrame:next afterCommandBuffer:nil],@"invalidated lease release");
    require([box submitTexture:input commandBuffer:attempt sequence:7]==CodecSubmitInvalid,@"duplicate sequence accepted");
    [box forceNextWorkerFailureForTest];
    require([box submitTexture:input commandBuffer:attempt sequence:8]==CodecSubmitAccepted,@"submit injected failure");
    [attempt commit]; NSError* failure=nil;
    for(int i=0;i<2500 && !failure;++i) { failure=[box tryFailure]; [NSThread sleepForTimeInterval:.002]; }
    require(failure && failure.code==99 && ![box tryAcquireAtLeastSequence:8],@"injected failure not reported or stale result exposed");
    id<MTLCommandBuffer> failedRetry=[queue commandBuffer];
    require([box submitTexture:input commandBuffer:failedRetry sequence:9]==CodecSubmitFailed,@"failed mailbox did not fail closed");
    std::printf("Codec mailbox: PASS; same-buffer lease replacement, snapshot ownership, busy drops, GPU lease, stale sequence, invalidation, injected worker failure\n");
    std::printf("Render-thread submit %.2f us; sample submit-to-ready %.2f / %.2f ms (not a performance benchmark)\n",submitUs,firstMs,secondMs);
} }
