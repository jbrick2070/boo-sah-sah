#import "CleanFramePublisher.h"
#import <IOSurface/IOSurface.h>
#include "CleanProtocol.h"
#include "CleanIO.hpp"
#include <atomic>
#include <memory>
#include <mutex>
#include <vector>
#include <string>
#include <mach/mach.h>
#include <spawn.h>
#include <fcntl.h>
#include <sys/wait.h>
#include <sys/socket.h>
#include <unistd.h>
extern char** environ;
namespace {
enum class State:int { starting,idle,copying,awaiting,broken,stopped };
bool setUnlessStopped(std::atomic<State>& state,State value) {
    State current=state.load();
    while(current!=State::stopped && current!=State::broken) if(state.compare_exchange_weak(current,value)) return true;
    return false;
}
struct ChildState { std::atomic<bool> exited{false}; };
std::mutex spawnLock; // Serializes this module's own task-wide port registration.
void releasePorts(mach_port_array_t ports,mach_msg_type_number_t n) {
    for(mach_msg_type_number_t i=0;i<n;++i) if(MACH_PORT_VALID(ports[i])) mach_port_deallocate(mach_task_self(),ports[i]);
    if(ports) vm_deallocate(mach_task_self(),reinterpret_cast<vm_address_t>(ports),n*sizeof(mach_port_t));
}
NSError* problem(NSString* s,NSInteger code) { return [NSError errorWithDomain:@"BooCleanOutput" code:code userInfo:@{NSLocalizedDescriptionKey:s}]; }
CleanMessage msg(CleanKind kind,uint64_t seq,uint64_t generation,int64_t sample,uint32_t width,uint32_t height) {
    return {kCleanMagic,kCleanVersion,uint32_t(kind),0,seq,generation,sample,width,height};
}
bool valid(const CleanMessage& m,CleanKind kind) { return m.magic==kCleanMagic && m.version==kCleanVersion && m.kind==kind; }
}
@implementation CleanFramePublisher {
    id<MTLDevice> _device; id<MTLTexture> _surfaceTexture;
    IOSurfaceRef _surface; NSLock* _lock; dispatch_queue_t _io;
    std::atomic<State> _state; std::atomic<uint64_t> _generation,_acks;
    std::shared_ptr<ChildState> _childState;
    int _socket; pid_t _child; uint64_t _lastSequence;
    NSString* _failure;
}
- (instancetype)initWithDevice:(id<MTLDevice>)device width:(NSUInteger)width height:(NSUInteger)height receiverExecutable:(NSURL*)receiver receiverArguments:(NSArray<NSString*>*)arguments error:(NSError**)error {
    if(!(self=[super init])) return nil;
    _socket=-1; _state.store(State::starting); _generation.store(1); _acks.store(0); _lock=[NSLock new];
    if(!device || !receiver.isFileURL || width==0 || height==0 || width>8192 || height>8192) { if(error) *error=problem(@"Invalid clean-output configuration",1); return nil; }
    _device=device; _io=dispatch_queue_create("org.boosahsah.clean-output.io",DISPATCH_QUEUE_SERIAL);
    size_t stride=IOSurfaceAlignProperty(kIOSurfaceBytesPerRow,width*4);
    NSDictionary* props=@{(__bridge NSString*)kIOSurfaceWidth:@(width),(__bridge NSString*)kIOSurfaceHeight:@(height),(__bridge NSString*)kIOSurfaceBytesPerElement:@4,(__bridge NSString*)kIOSurfaceBytesPerRow:@(stride),(__bridge NSString*)kIOSurfaceAllocSize:@(stride*height),(__bridge NSString*)kIOSurfacePixelFormat:@(0x42475241u)};
    _surface=IOSurfaceCreate((__bridge CFDictionaryRef)props);
    if(!_surface) { if(error) *error=problem(@"IOSurface allocation failed",2); return nil; }
    MTLTextureDescriptor* desc=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:width height:height mipmapped:NO];
    desc.storageMode=MTLStorageModeShared; desc.usage=MTLTextureUsageShaderRead|MTLTextureUsageShaderWrite;
    _surfaceTexture=[device newTextureWithDescriptor:desc iosurface:_surface plane:0];
    if(!_surfaceTexture) { if(error) *error=problem(@"IOSurface Metal texture creation failed",3); return nil; }
    int sockets[2]; if(socketpair(AF_UNIX,SOCK_STREAM,0,sockets)!=0) { if(error) *error=problem(@"Receiver socket creation failed",errno); return nil; }
    if(sockets[1]==kCleanSocketFD) {
        int moved=fcntl(sockets[1],F_DUPFD_CLOEXEC,kCleanSocketFD+1);
        if(moved<0) { close(sockets[0]); close(sockets[1]); if(error) *error=problem(@"Could not reserve receiver socket",errno); return nil; }
        close(sockets[1]); sockets[1]=moved;
    }
    int yes=1;
    if(fcntl(sockets[0],F_SETFD,FD_CLOEXEC)<0 || fcntl(sockets[1],F_SETFD,FD_CLOEXEC)<0 ||
       setsockopt(sockets[0],SOL_SOCKET,SO_NOSIGPIPE,&yes,sizeof(yes))<0 || setsockopt(sockets[1],SOL_SOCKET,SO_NOSIGPIPE,&yes,sizeof(yes))<0) {
        int code=errno; close(sockets[0]); close(sockets[1]); if(error) *error=problem(@"Could not secure receiver socket",code); return nil;
    }
    std::vector<std::string> strings; strings.emplace_back(receiver.fileSystemRepresentation); strings.emplace_back("--clean-receiver");
    for(NSString* arg in arguments) strings.emplace_back(arg.UTF8String);
    std::vector<char*> argv; for(auto& s:strings) argv.push_back(s.data()); argv.push_back(nullptr);
    int spawnResult=0; bool restored=false;
    {
        std::lock_guard<std::mutex> guard(spawnLock);
        mach_port_array_t saved=nullptr; mach_msg_type_number_t count=0;
        mach_port_t port=IOSurfaceCreateMachPort(_surface);
        kern_return_t lookup=mach_ports_lookup(mach_task_self(),&saved,&count);
        if(!MACH_PORT_VALID(port) || lookup!=KERN_SUCCESS || mach_ports_register(mach_task_self(),&port,1)!=KERN_SUCCESS) spawnResult=EINVAL;
        else {
            posix_spawn_file_actions_t actions; spawnResult=posix_spawn_file_actions_init(&actions);
            if(!spawnResult) {
                spawnResult=posix_spawn_file_actions_adddup2(&actions,sockets[1],kCleanSocketFD);
                if(!spawnResult) spawnResult=posix_spawn(&_child,receiver.fileSystemRepresentation,&actions,nullptr,argv.data(),environ);
                posix_spawn_file_actions_destroy(&actions);
            }
            restored=mach_ports_register(mach_task_self(),saved,count)==KERN_SUCCESS;
            if(!restored && spawnResult==0) spawnResult=EINVAL;
        }
        releasePorts(saved,count); if(MACH_PORT_VALID(port)) mach_port_deallocate(mach_task_self(),port);
    }
    close(sockets[1]);
    if(spawnResult) { close(sockets[0]); if(_child>0) { kill(_child,SIGTERM); waitpid(_child,nullptr,0); } if(error) *error=problem(@"Private receiver launch or Mach-port restoration failed",spawnResult); return nil; }
    _socket=sockets[0]; _childState=std::make_shared<ChildState>(); auto childState=_childState; pid_t child=_child;
    __weak CleanFramePublisher* weakSelf=self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{
        int status=0; while(waitpid(child,&status,0)<0 && errno==EINTR) {} childState->exited.store(true);
        CleanFramePublisher* owner=weakSelf;
        if(owner) { [owner->_lock lock]; if(setUnlessStopped(owner->_state,State::broken)) { owner->_failure=@"Receiver exited"; shutdown(owner->_socket,SHUT_RDWR); } [owner->_lock unlock]; }
    });
    dispatch_async(_io, ^{
        CleanMessage ready{}; bool ok=cleanTransfer(self->_socket,&ready,sizeof(ready),false,3000) && valid(ready,CleanReady) && ready.width==width && ready.height==height;
        [self->_lock lock];
        if(ok) setUnlessStopped(self->_state,State::idle);
        else { self->_failure=@"Receiver startup failed or timed out"; if(setUnlessStopped(self->_state,State::broken)) shutdown(self->_socket,SHUT_RDWR); }
        [self->_lock unlock];
    });
    return self;
}
- (void)dealloc { if(_socket>=0) { shutdown(_socket,SHUT_RDWR); close(_socket); } if(_surface) CFRelease(_surface); }
- (BOOL)connected { State s=_state.load(); return s==State::idle || s==State::copying || s==State::awaiting; }
- (BOOL)receiverExited { return _childState && _childState->exited.load(); }
- (uint64_t)acknowledgedFrames { return _acks.load(); }
- (uint64_t)generation { return _generation.load(); }
- (NSString*)failureReason { if(![_lock tryLock]) return nil; NSString* result=_failure; [_lock unlock]; return result; }
- (CleanPublishStatus)publishTexture:(id<MTLTexture>)texture commandBuffer:(id<MTLCommandBuffer>)cb sequence:(uint64_t)sequence filmSample:(int64_t)sample {
    if(!texture || !cb || texture.device!=_device || cb.commandQueue.device!=_device || cb.status!=MTLCommandBufferStatusNotEnqueued || texture.textureType!=MTLTextureType2D || texture.sampleCount!=1 || texture.framebufferOnly || texture.pixelFormat!=MTLPixelFormatBGRA8Unorm || texture.width!=_surfaceTexture.width || texture.height!=_surfaceTexture.height || !sequence) return CleanPublishInvalid;
    if(![_lock tryLock]) return CleanPublishBusy;
    State state=_state.load();
    if(state==State::stopped || state==State::broken) { [_lock unlock]; return CleanPublishDisconnected; }
    if(state!=State::idle) { [_lock unlock]; return CleanPublishBusy; }
    if(sequence<=_lastSequence) { [_lock unlock]; return CleanPublishInvalid; }
    State expected=State::idle;
    if(!_state.compare_exchange_strong(expected,State::copying)) { [_lock unlock]; return expected==State::stopped?CleanPublishDisconnected:CleanPublishBusy; }
    id<MTLBlitCommandEncoder> blit=[cb blitCommandEncoder]; if(!blit) { setUnlessStopped(_state,State::idle); [_lock unlock]; return CleanPublishInvalid; }
    uint64_t generation=_generation.load(); _lastSequence=sequence;
    [blit copyFromTexture:texture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(texture.width,texture.height,1) toTexture:_surfaceTexture destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0,0,0)]; [blit endEncoding];
    [cb addCompletedHandler:^(id<MTLCommandBuffer> completed) {
        [self->_lock lock];
        if(self->_state.load()==State::stopped || self->_state.load()==State::broken) { [self->_lock unlock]; return; }
        if(completed.status!=MTLCommandBufferStatusCompleted) { self->_failure=@"GPU clean-frame copy failed"; if(setUnlessStopped(self->_state,State::broken)) shutdown(self->_socket,SHUT_RDWR); [self->_lock unlock]; return; }
        if(generation!=self->_generation.load()) { setUnlessStopped(self->_state,State::idle); [self->_lock unlock]; return; }
        if(!setUnlessStopped(self->_state,State::awaiting)) { [self->_lock unlock]; return; }
        [self->_lock unlock];
        dispatch_async(self->_io, ^{
            [self->_lock lock];
            if(self->_state.load()==State::stopped || self->_state.load()==State::broken) { [self->_lock unlock]; return; }
            if(generation!=self->_generation.load()) { setUnlessStopped(self->_state,State::idle); [self->_lock unlock]; return; }
            [self->_lock unlock];
            CleanMessage frame=msg(CleanFrame,sequence,generation,sample,uint32_t(texture.width),uint32_t(texture.height)), ack{};
            bool ok=cleanTransfer(self->_socket,&frame,sizeof(frame),true,3000) && cleanTransfer(self->_socket,&ack,sizeof(ack),false,3000) && valid(ack,CleanAck) && ack.sequence==sequence && ack.generation==generation;
            [self->_lock lock];
            if(self->_state.load()!=State::stopped) {
                if(ok) { self->_acks.fetch_add(1); setUnlessStopped(self->_state,State::idle); }
                else { self->_failure=@"Receiver disconnected, failed, or did not acknowledge its GPU read"; if(setUnlessStopped(self->_state,State::broken)) shutdown(self->_socket,SHUT_RDWR); }
            }
            [self->_lock unlock];
        });
    }];
    [_lock unlock]; return CleanPublishAccepted;
}
- (uint64_t)invalidate {
    uint64_t generation=_generation.fetch_add(1)+1;
    dispatch_async(_io, ^{
        State state=self->_state.load(); if(state==State::stopped || state==State::broken) return;
        CleanMessage reset=msg(CleanReset,0,generation,0,uint32_t(self->_surfaceTexture.width),uint32_t(self->_surfaceTexture.height));
        if(!cleanTransfer(self->_socket,&reset,sizeof(reset),true,3000)) {
            [self->_lock lock]; self->_failure=@"Could not notify receiver of discontinuity"; if(setUnlessStopped(self->_state,State::broken)) shutdown(self->_socket,SHUT_RDWR); [self->_lock unlock];
        }
    });
    return generation;
}
- (void)stop { State prior=_state.exchange(State::stopped); if(prior!=State::stopped && _socket>=0) shutdown(_socket,SHUT_RDWR); }
@end
