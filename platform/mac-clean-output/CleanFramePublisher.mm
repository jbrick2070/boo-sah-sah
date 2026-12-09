#import "CleanFramePublisher.h"
#import <IOSurface/IOSurface.h>
#import <xpc/xpc.h>
#include <atomic>
namespace {
enum class State:int { starting,idle,copying,awaiting,broken,stopped };
bool transition(std::atomic<State>& s,State target) {
    State v=s.load(); while(v!=State::stopped && v!=State::broken) if(s.compare_exchange_weak(v,target)) return true; return false;
}
NSError* problem(NSString* message,NSInteger code) { return [NSError errorWithDomain:@"BooCleanOutput" code:code userInfo:@{NSLocalizedDescriptionKey:message}]; }
}
@implementation CleanFramePublisher {
    id<MTLDevice> _device; id<MTLTexture> _surfaceTexture;
    IOSurfaceRef _surface; NSLock* _lock; dispatch_queue_t _io; xpc_connection_t _connection;
    std::atomic<State> _state; std::atomic<uint64_t> _generation,_acks,_ticket;
    std::atomic<int> _receiverPID;
    uint64_t _lastSequence; NSString* _failure;
}
- (instancetype)initWithDevice:(id<MTLDevice>)device width:(NSUInteger)width height:(NSUInteger)height serviceName:(NSString*)serviceName receiverConfiguration:(NSDictionary<NSString*,id>*)configuration error:(NSError**)error {
    if(!(self=[super init])) return nil;
    _state.store(State::starting); _generation.store(1); _acks.store(0); _ticket.store(0); _receiverPID.store(0); _lock=[NSLock new];
    if(!device || !serviceName.length || width==0 || height==0 || width>8192 || height>8192) { if(error) *error=problem(@"Invalid clean-output configuration",1); return nil; }
    _device=device; _io=dispatch_queue_create("org.boosahsah.clean-output.xpc",DISPATCH_QUEUE_SERIAL);
    size_t stride=IOSurfaceAlignProperty(kIOSurfaceBytesPerRow,width*4);
    NSDictionary* props=@{(__bridge NSString*)kIOSurfaceWidth:@(width),(__bridge NSString*)kIOSurfaceHeight:@(height),(__bridge NSString*)kIOSurfaceBytesPerElement:@4,(__bridge NSString*)kIOSurfaceBytesPerRow:@(stride),(__bridge NSString*)kIOSurfaceAllocSize:@(stride*height),(__bridge NSString*)kIOSurfacePixelFormat:@(0x42475241u)};
    _surface=IOSurfaceCreate((__bridge CFDictionaryRef)props);
    if(!_surface) { if(error) *error=problem(@"IOSurface allocation failed",2); return nil; }
    MTLTextureDescriptor* d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:width height:height mipmapped:NO]; d.storageMode=MTLStorageModeShared; d.usage=MTLTextureUsageShaderRead|MTLTextureUsageShaderWrite;
    _surfaceTexture=[device newTextureWithDescriptor:d iosurface:_surface plane:0];
    if(!_surfaceTexture) { if(error) *error=problem(@"IOSurface Metal texture creation failed",3); return nil; }
    _connection=xpc_connection_create(serviceName.UTF8String,_io);
    if(!_connection) { if(error) *error=problem(@"Could not create XPC connection",4); return nil; }
    __weak CleanFramePublisher* weakSelf=self;
    xpc_connection_set_event_handler(_connection,^(xpc_object_t event) {
        CleanFramePublisher* owner=weakSelf; if(!owner || xpc_get_type(event)!=XPC_TYPE_ERROR) return;
        [owner->_lock lock];
        if(transition(owner->_state,State::broken)) { owner->_failure=@"XPC receiver disconnected or was interrupted"; xpc_connection_cancel(owner->_connection); }
        [owner->_lock unlock];
    });
    xpc_connection_activate(_connection);
    xpc_object_t hello=xpc_dictionary_create(nullptr,nullptr,0); xpc_dictionary_set_string(hello,"kind","open");
    xpc_dictionary_set_uint64(hello,"version",1); xpc_dictionary_set_uint64(hello,"width",width); xpc_dictionary_set_uint64(hello,"height",height);
    xpc_object_t surface=IOSurfaceCreateXPCObject(_surface);
    if(!surface) { if(error) *error=problem(@"Could not create IOSurface XPC object",5); xpc_connection_cancel(_connection); return nil; }
    xpc_dictionary_set_value(hello,"surface",surface);
    // Only used by the private verification service. Normal callers pass @{}.
    NSString* dump=[configuration[@"dumpDir"] isKindOfClass:NSString.class]?configuration[@"dumpDir"]:nil;
    NSNumber* stall=[configuration[@"stallMs"] isKindOfClass:NSNumber.class]?configuration[@"stallMs"]:nil;
    NSNumber* disconnect=[configuration[@"disconnectBeforeAck"] isKindOfClass:NSNumber.class]?configuration[@"disconnectBeforeAck"]:nil;
    if(dump) xpc_dictionary_set_string(hello,"dumpDir",dump.fileSystemRepresentation);
    if(stall) xpc_dictionary_set_uint64(hello,"stallMs",stall.unsignedLongLongValue);
    if(disconnect) xpc_dictionary_set_bool(hello,"disconnectBeforeAck",disconnect.boolValue);
    uint64_t ticket=_ticket.fetch_add(1)+1;
    xpc_connection_send_message_with_reply(_connection,hello,_io,^(xpc_object_t reply) {
        CleanFramePublisher* owner=weakSelf; if(!owner) return;
        bool ok=xpc_get_type(reply)==XPC_TYPE_DICTIONARY && xpc_dictionary_get_bool(reply,"ok") && xpc_dictionary_get_uint64(reply,"width")==width && xpc_dictionary_get_uint64(reply,"height")==height;
        [owner->_lock lock];
        if(owner->_ticket.load()==ticket && owner->_state.load()==State::starting) {
            if(ok) { owner->_receiverPID.store((int)xpc_dictionary_get_int64(reply,"pid")); transition(owner->_state,State::idle); }
            else if(transition(owner->_state,State::broken)) { owner->_failure=@"XPC receiver setup failed"; xpc_connection_cancel(owner->_connection); }
        }
        [owner->_lock unlock];
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC),_io,^{
        CleanFramePublisher* owner=weakSelf; if(!owner) return;
        [owner->_lock lock]; if(owner->_ticket.load()==ticket && owner->_state.load()==State::starting && transition(owner->_state,State::broken)) { owner->_failure=@"XPC receiver setup timed out"; xpc_connection_cancel(owner->_connection); } [owner->_lock unlock];
    });
    return self;
}
- (void)dealloc { if(_connection) xpc_connection_cancel(_connection); if(_surface) CFRelease(_surface); }
- (BOOL)connected { State s=_state.load(); return s==State::idle || s==State::copying || s==State::awaiting; }
- (int)receiverPID { return _receiverPID.load(); }
- (uint64_t)acknowledgedFrames { return _acks.load(); }
- (uint64_t)generation { return _generation.load(); }
- (NSString*)failureReason { if(![_lock tryLock]) return nil; NSString* reason=_failure; [_lock unlock]; return reason; }
- (CleanPublishStatus)publishTexture:(id<MTLTexture>)texture commandBuffer:(id<MTLCommandBuffer>)cb sequence:(uint64_t)sequence filmSample:(int64_t)sample {
    if(!texture || !cb || texture.device!=_device || cb.commandQueue.device!=_device || cb.status!=MTLCommandBufferStatusNotEnqueued || texture.textureType!=MTLTextureType2D || texture.sampleCount!=1 || texture.framebufferOnly || texture.pixelFormat!=MTLPixelFormatBGRA8Unorm || texture.width!=_surfaceTexture.width || texture.height!=_surfaceTexture.height || !sequence) return CleanPublishInvalid;
    if(![_lock tryLock]) return CleanPublishBusy;
    State state=_state.load();
    if(state==State::stopped || state==State::broken) { [_lock unlock]; return CleanPublishDisconnected; }
    if(state!=State::idle) { [_lock unlock]; return CleanPublishBusy; }
    if(sequence<=_lastSequence) { [_lock unlock]; return CleanPublishInvalid; }
    State expected=State::idle;
    if(!_state.compare_exchange_strong(expected,State::copying)) { [_lock unlock]; return expected==State::stopped||expected==State::broken?CleanPublishDisconnected:CleanPublishBusy; }
    id<MTLBlitCommandEncoder> blit=[cb blitCommandEncoder]; if(!blit) { transition(_state,State::idle); [_lock unlock]; return CleanPublishInvalid; }
    uint64_t gen=_generation.load(); _lastSequence=sequence;
    [blit copyFromTexture:texture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(texture.width,texture.height,1) toTexture:_surfaceTexture destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0,0,0)]; [blit endEncoding];
    [cb addCompletedHandler:^(id<MTLCommandBuffer> done) {
        [self->_lock lock];
        if(self->_state.load()==State::stopped || self->_state.load()==State::broken) { [self->_lock unlock]; return; }
        if(done.status!=MTLCommandBufferStatusCompleted) { if(transition(self->_state,State::broken)) { self->_failure=@"GPU clean-frame copy failed"; xpc_connection_cancel(self->_connection); } [self->_lock unlock]; return; }
        if(gen!=self->_generation.load()) { transition(self->_state,State::idle); [self->_lock unlock]; return; }
        if(!transition(self->_state,State::awaiting)) { [self->_lock unlock]; return; }
        uint64_t ticket=self->_ticket.fetch_add(1)+1; [self->_lock unlock];
        dispatch_async(self->_io,^{
            [self->_lock lock];
            if(self->_state.load()!=State::awaiting || self->_ticket.load()!=ticket) { [self->_lock unlock]; return; }
            if(gen!=self->_generation.load()) { transition(self->_state,State::idle); [self->_lock unlock]; return; }
            [self->_lock unlock];
            xpc_object_t frame=xpc_dictionary_create(nullptr,nullptr,0); xpc_dictionary_set_string(frame,"kind","frame");
            xpc_dictionary_set_uint64(frame,"version",1); xpc_dictionary_set_uint64(frame,"sequence",sequence); xpc_dictionary_set_uint64(frame,"generation",gen); xpc_dictionary_set_int64(frame,"filmSample",sample);
            __weak CleanFramePublisher* weak=self;
            xpc_connection_send_message_with_reply(self->_connection,frame,self->_io,^(xpc_object_t reply) {
                CleanFramePublisher* owner=weak; if(!owner) return;
                bool ok=xpc_get_type(reply)==XPC_TYPE_DICTIONARY && xpc_dictionary_get_bool(reply,"ok") && xpc_dictionary_get_uint64(reply,"sequence")==sequence && xpc_dictionary_get_uint64(reply,"generation")==gen;
                [owner->_lock lock];
                if(owner->_state.load()==State::awaiting && owner->_ticket.load()==ticket) {
                    if(ok) { owner->_acks.fetch_add(1); transition(owner->_state,State::idle); }
                    else if(transition(owner->_state,State::broken)) { owner->_failure=@"XPC receiver failed to acknowledge its GPU read"; xpc_connection_cancel(owner->_connection); }
                }
                [owner->_lock unlock];
            });
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC),self->_io,^{
                CleanFramePublisher* owner=weak; if(!owner) return;
                [owner->_lock lock]; if(owner->_state.load()==State::awaiting && owner->_ticket.load()==ticket && transition(owner->_state,State::broken)) { owner->_failure=@"XPC receiver GPU acknowledgment timed out"; xpc_connection_cancel(owner->_connection); } [owner->_lock unlock];
            });
        });
    }];
    [_lock unlock]; return CleanPublishAccepted;
}
- (uint64_t)invalidate {
    uint64_t gen=_generation.fetch_add(1)+1;
    dispatch_async(_io,^{
        State state=self->_state.load(); if(state==State::stopped || state==State::broken) return;
        xpc_object_t reset=xpc_dictionary_create(nullptr,nullptr,0); xpc_dictionary_set_string(reset,"kind","reset"); xpc_dictionary_set_uint64(reset,"version",1); xpc_dictionary_set_uint64(reset,"generation",gen);
        xpc_connection_send_message(self->_connection,reset);
    });
    return gen;
}
- (void)stop { State prior=_state.exchange(State::stopped); if(prior!=State::stopped && _connection) xpc_connection_cancel(_connection); }
@end
