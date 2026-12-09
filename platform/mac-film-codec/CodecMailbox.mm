#import "CodecMailbox.h"
#import "FilmCodec.h"
#include <atomic>
#include <chrono>

namespace {
enum class State { idle, copying, processing, ready, leased, releasing, failed };
using Clock=std::chrono::steady_clock;
}
@interface CodecFrame ()
- (instancetype)initWithTexture:(id<MTLTexture>)texture sequence:(uint64_t)sequence generation:(uint64_t)generation elapsed:(double)elapsed snapshot:(double)snapshot queue:(double)queue worker:(double)worker;
@end
@implementation CodecFrame
- (instancetype)initWithTexture:(id<MTLTexture>)texture sequence:(uint64_t)sequence generation:(uint64_t)generation elapsed:(double)elapsed snapshot:(double)snapshot queue:(double)queue worker:(double)worker {
    if((self=[super init])) { _texture=texture; _sequence=sequence; _generation=generation; _elapsedMilliseconds=elapsed; _snapshotMilliseconds=snapshot; _workerQueueMilliseconds=queue; _workerMilliseconds=worker; }
    return self;
}
@end

@interface CodecMailbox ()
- (CodecSubmitStatus)submitTexture:(id<MTLTexture>)texture commandBuffer:(id<MTLCommandBuffer>)commandBuffer sequence:(uint64_t)sequence replacing:(nullable CodecFrame*)oldFrame;
@end

@implementation CodecMailbox {
    id<MTLDevice> _device;
    id<MTLTexture> _staging;
    FilmCodec* _codec;
    NSLock* _lock;
    dispatch_queue_t _worker;
    std::atomic<uint64_t> _generation;
    State _state;
    uint64_t _lastSequence, _workGeneration, _workSequence;
    Clock::time_point _workStart;
    Clock::time_point _snapshotDone;
    CodecFrame* _frame;
    NSError* _failure;
#ifdef BOO_CODEC_VERIFY
    std::atomic<bool> _testFail;
#endif
}
- (instancetype)initWithDevice:(id<MTLDevice>)device library:(id<MTLLibrary>)library inputWidth:(NSUInteger)width inputHeight:(NSUInteger)height pixelFormat:(MTLPixelFormat)format error:(NSError**)error {
    if(!(self=[super init])) return nil;
    if(!device || width==0 || height==0 || (format!=MTLPixelFormatBGRA8Unorm && format!=MTLPixelFormatRGBA8Unorm)) {
        if(error) *error=[NSError errorWithDomain:@"BooCodecMailbox" code:1 userInfo:@{NSLocalizedDescriptionKey:@"Unsupported mailbox input configuration"}]; return nil;
    }
    _device=device; _lock=[NSLock new]; _generation.store(1); _state=State::idle;
#ifdef BOO_CODEC_VERIFY
    _testFail.store(false);
#endif
    _worker=dispatch_queue_create("org.boosahsah.codec.worker",DISPATCH_QUEUE_SERIAL);
    MTLTextureDescriptor* d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:width height:height mipmapped:NO];
    d.storageMode=MTLStorageModePrivate; d.usage=MTLTextureUsageShaderRead;
    _staging=[device newTextureWithDescriptor:d];
    if(!_staging) { if(error) *error=[NSError errorWithDomain:@"BooCodecMailbox" code:2 userInfo:@{NSLocalizedDescriptionKey:@"Could not allocate codec staging texture"}]; return nil; }
    _codec=[[FilmCodec alloc] initWithDevice:device library:library error:error];
    if(!_codec) return nil;
    return self;
}
- (uint64_t)generation { return _generation.load(std::memory_order_acquire); }
- (BOOL)encoderHardwareVerified { return _codec.encoderHardwareVerified; }
- (BOOL)decoderHardwareVerified { return _codec.decoderHardwareVerified; }
- (NSError*)tryFailure {
    if(![_lock tryLock]) return nil; NSError* result=_failure; [_lock unlock]; return result;
}
- (CodecSubmitStatus)submitTexture:(id<MTLTexture>)texture commandBuffer:(id<MTLCommandBuffer>)cb sequence:(uint64_t)sequence {
    return [self submitTexture:texture commandBuffer:cb sequence:sequence replacing:nil];
}
- (CodecSubmitStatus)replaceFrame:(CodecFrame*)frame withTexture:(id<MTLTexture>)texture commandBuffer:(id<MTLCommandBuffer>)cb sequence:(uint64_t)sequence {
    if(!frame) return CodecSubmitInvalid;
    return [self submitTexture:texture commandBuffer:cb sequence:sequence replacing:frame];
}
- (CodecSubmitStatus)submitTexture:(id<MTLTexture>)texture commandBuffer:(id<MTLCommandBuffer>)cb sequence:(uint64_t)sequence replacing:(CodecFrame*)oldFrame {
    if(!texture || !cb || texture.device!=_device || cb.commandQueue.device!=_device ||
       cb.status!=MTLCommandBufferStatusNotEnqueued || texture.textureType!=MTLTextureType2D || texture.sampleCount!=1 ||
       texture.width!=_staging.width || texture.height!=_staging.height || texture.pixelFormat!=_staging.pixelFormat || texture.framebufferOnly || !sequence) return CodecSubmitInvalid;
    if(![_lock tryLock]) return CodecSubmitBusy;
    uint64_t epoch=_generation.load(std::memory_order_acquire);
    if(_state==State::ready && _workGeneration!=epoch) { _frame=nil; _state=State::idle; }
    if(_state==State::failed) { [_lock unlock]; return CodecSubmitFailed; }
    if(oldFrame) {
        if(_state!=State::leased || _frame!=oldFrame) { [_lock unlock]; return CodecSubmitBusy; }
        if(oldFrame.generation!=epoch) { [_lock unlock]; return CodecSubmitInvalid; }
    } else if(_state!=State::idle) { [_lock unlock]; return CodecSubmitBusy; }
    if(sequence<=_lastSequence) { [_lock unlock]; return CodecSubmitInvalid; }
    id<MTLBlitCommandEncoder> encoder=[cb blitCommandEncoder];
    if(!encoder) { [_lock unlock]; return CodecSubmitInvalid; }
    _state=State::copying; _lastSequence=sequence; _workSequence=sequence; _workGeneration=epoch; _workStart=Clock::now();
    [encoder copyFromTexture:texture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
                    sourceSize:MTLSizeMake(texture.width,texture.height,1) toTexture:_staging destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0,0,0)];
    [encoder endEncoding];
    [cb addCompletedHandler:^(id<MTLCommandBuffer> completed) {
        [self->_lock lock];
        if(oldFrame && self->_frame==oldFrame) self->_frame=nil;
        if(completed.status!=MTLCommandBufferStatusCompleted) {
            self->_failure=completed.error?:[NSError errorWithDomain:@"BooCodecMailbox" code:3 userInfo:@{NSLocalizedDescriptionKey:@"GPU snapshot failed"}];
            self->_state=State::failed; [self->_lock unlock]; return;
        }
        if(self->_workGeneration!=self->_generation.load(std::memory_order_acquire)) { self->_state=State::idle; [self->_lock unlock]; return; }
        self->_snapshotDone=Clock::now(); self->_state=State::processing; [self->_lock unlock];
        dispatch_async(self->_worker, ^{ @autoreleasepool {
            auto workerStart=Clock::now();
            NSError* error=nil;
            id<MTLTexture> result=nil;
#ifdef BOO_CODEC_VERIFY
            if(self->_testFail.exchange(false)) error=[NSError errorWithDomain:@"BooCodecMailboxTest" code:99 userInfo:nil];
            else
#endif
                result=[self->_codec processCompletedTexture:self->_staging error:&error];
            [self->_lock lock];
            if(!result) { self->_failure=error?:[NSError errorWithDomain:@"BooCodecMailbox" code:4 userInfo:@{NSLocalizedDescriptionKey:@"Codec worker failed"}]; self->_state=State::failed; }
            else if(self->_workGeneration!=self->_generation.load(std::memory_order_acquire)) { self->_state=State::idle; }
            else {
                auto finished=Clock::now();
                auto ms=[](auto duration) { return std::chrono::duration<double,std::milli>(duration).count(); };
                self->_frame=[[CodecFrame alloc] initWithTexture:result sequence:self->_workSequence generation:self->_workGeneration elapsed:ms(finished-self->_workStart) snapshot:ms(self->_snapshotDone-self->_workStart) queue:ms(workerStart-self->_snapshotDone) worker:ms(finished-workerStart)];
                self->_state=State::ready;
            }
            [self->_lock unlock];
        }});
    }];
    [_lock unlock]; return CodecSubmitAccepted;
}
- (CodecFrame*)tryAcquireAtLeastSequence:(uint64_t)minimumSequence {
    if(![_lock tryLock]) return nil;
    CodecFrame* frame=nil;
    if(_state==State::ready) {
        if(_workGeneration!=_generation.load(std::memory_order_acquire) || _workSequence<minimumSequence) { _frame=nil; _state=State::idle; }
        else { frame=_frame; _state=State::leased; }
    }
    [_lock unlock]; return frame;
}
- (uint64_t)invalidate {
    uint64_t generation=_generation.fetch_add(1,std::memory_order_acq_rel)+1;
    if([_lock tryLock]) { if(_state==State::ready) { _frame=nil; _state=State::idle; } [_lock unlock]; }
    return generation;
}
- (BOOL)releaseFrame:(CodecFrame*)frame afterCommandBuffer:(id<MTLCommandBuffer>)cb {
    if(cb && (cb.status!=MTLCommandBufferStatusNotEnqueued || cb.commandQueue.device!=_device)) return NO;
    if(![_lock tryLock]) return NO;
    if(_state!=State::leased || frame!=_frame) { [_lock unlock]; return NO; }
    if(!cb) { _frame=nil; _state=State::idle; [_lock unlock]; return YES; }
    _state=State::releasing;
    [cb addCompletedHandler:^(id<MTLCommandBuffer>) { [self->_lock lock]; self->_frame=nil; self->_state=State::idle; [self->_lock unlock]; }];
    [_lock unlock]; return YES;
}
- (BOOL)releaseFrameOnCompletion:(CodecFrame*)frame commandBuffer:(id<MTLCommandBuffer>)cb {
    if(!frame || !cb || cb.status!=MTLCommandBufferStatusNotEnqueued || cb.commandQueue.device!=_device) return NO;
    [cb addCompletedHandler:^(id<MTLCommandBuffer>) {
        [self->_lock lock];
        if(self->_state==State::leased && self->_frame==frame) { self->_frame=nil; self->_state=State::idle; }
        [self->_lock unlock];
    }];
    return YES;
}
- (void)discardUnusedFrame:(CodecFrame*)frame {
    if(!frame) return;
    dispatch_async(_worker, ^{
        [self->_lock lock];
        if(self->_state==State::leased && self->_frame==frame) { self->_frame=nil; self->_state=State::idle; }
        [self->_lock unlock];
    });
}
#ifdef BOO_CODEC_VERIFY
- (void)forceNextWorkerFailureForTest { _testFail.store(true); }
#endif
@end
