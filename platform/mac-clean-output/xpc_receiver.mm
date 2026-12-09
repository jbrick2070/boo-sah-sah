#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <xpc/xpc.h>
#include <cstring>
#include <unistd.h>

@interface CleanReceiver : NSObject
- (void)handle:(xpc_object_t)message peer:(xpc_connection_t)peer queue:(dispatch_queue_t)queue;
@end
@implementation CleanReceiver {
    IOSurfaceRef _surface; id<MTLDevice> _device; id<MTLCommandQueue> _queue;
    id<MTLTexture> _texture; id<MTLBuffer> _readback;
    NSUInteger _width,_height,_stride; uint64_t _generation,_lastSequence;
    BOOL _busy,_disconnectBeforeAck; unsigned _stallMs; NSString* _dump;
}
- (void)dealloc { if(_surface) CFRelease(_surface); }
- (void)reply:(xpc_object_t)message peer:(xpc_connection_t)peer ok:(BOOL)ok sequence:(uint64_t)sequence generation:(uint64_t)generation {
    xpc_object_t result=xpc_dictionary_create_reply(message); if(!result) return;
    xpc_dictionary_set_bool(result,"ok",ok); xpc_dictionary_set_uint64(result,"width",_width); xpc_dictionary_set_uint64(result,"height",_height);
    xpc_dictionary_set_uint64(result,"sequence",sequence); xpc_dictionary_set_uint64(result,"generation",generation); xpc_dictionary_set_int64(result,"pid",getpid());
    xpc_connection_send_message(peer,result);
}
- (void)handle:(xpc_object_t)message peer:(xpc_connection_t)peer queue:(dispatch_queue_t)dispatchQueue {
    if(xpc_get_type(message)!=XPC_TYPE_DICTIONARY) return;
    const char* kind=xpc_dictionary_get_string(message,"kind");
    if(!kind || xpc_dictionary_get_uint64(message,"version")!=1) { [self reply:message peer:peer ok:NO sequence:0 generation:0]; return; }
    if(!std::strcmp(kind,"open")) {
        if(_surface) { [self reply:message peer:peer ok:NO sequence:0 generation:0]; return; }
        xpc_object_t transferred=xpc_dictionary_get_value(message,"surface");
        _surface=transferred?IOSurfaceLookupFromXPCObject(transferred):nullptr;
        if(!_surface) { [self reply:message peer:peer ok:NO sequence:0 generation:0]; return; }
        _width=IOSurfaceGetWidth(_surface); _height=IOSurfaceGetHeight(_surface);
        if(!_width || !_height || _width>8192 || _height>8192 || IOSurfaceGetPixelFormat(_surface)!=0x42475241u || _width!=xpc_dictionary_get_uint64(message,"width") || _height!=xpc_dictionary_get_uint64(message,"height")) { [self reply:message peer:peer ok:NO sequence:0 generation:0]; return; }
        _device=MTLCreateSystemDefaultDevice(); _queue=[_device newCommandQueue];
        MTLTextureDescriptor* d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:_width height:_height mipmapped:NO]; d.storageMode=MTLStorageModeShared; d.usage=MTLTextureUsageShaderRead;
        _texture=[_device newTextureWithDescriptor:d iosurface:_surface plane:0];
        _stride=(_width*4+255)&~NSUInteger(255); _readback=[_device newBufferWithLength:_stride*_height options:MTLResourceStorageModeShared];
#ifdef BOO_CLEAN_VERIFY
        const char* path=xpc_dictionary_get_string(message,"dumpDir"); if(path) _dump=[NSString stringWithUTF8String:path];
        _stallMs=(unsigned)MIN(xpc_dictionary_get_uint64(message,"stallMs"),5000); _disconnectBeforeAck=xpc_dictionary_get_bool(message,"disconnectBeforeAck");
#endif
        _generation=1;
        [self reply:message peer:peer ok:(_device&&_queue&&_texture&&_readback) sequence:0 generation:1]; return;
    }
    if(!std::strcmp(kind,"reset")) {
        uint64_t gen=xpc_dictionary_get_uint64(message,"generation"); if(gen<=_generation) { xpc_connection_cancel(peer); return; }
        _generation=gen;
        if(_dump) { NSString* marker=[_dump stringByAppendingPathComponent:[NSString stringWithFormat:@"reset_%llu",gen]]; [@"reset" writeToFile:marker atomically:YES encoding:NSUTF8StringEncoding error:nil]; }
        return;
    }
    if(std::strcmp(kind,"frame") || !_surface || !_texture || _busy) { [self reply:message peer:peer ok:NO sequence:0 generation:0]; return; }
    uint64_t seq=xpc_dictionary_get_uint64(message,"sequence"), gen=xpc_dictionary_get_uint64(message,"generation");
    int64_t sample=xpc_dictionary_get_int64(message,"filmSample");
    if(!seq || seq<=_lastSequence || gen!=_generation) { [self reply:message peer:peer ok:NO sequence:seq generation:gen]; return; }
    _lastSequence=seq; _busy=YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,int64_t(_stallMs)*NSEC_PER_MSEC),dispatchQueue,^{
        id<MTLCommandBuffer> cb=[self->_queue commandBuffer]; id<MTLBlitCommandEncoder> b=[cb blitCommandEncoder];
        if(!cb || !b) { self->_busy=NO; [self reply:message peer:peer ok:NO sequence:seq generation:gen]; return; }
        [b copyFromTexture:self->_texture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(self->_width,self->_height,1) toBuffer:self->_readback destinationOffset:0 destinationBytesPerRow:self->_stride destinationBytesPerImage:self->_stride*self->_height]; [b endEncoding];
        [cb addCompletedHandler:^(id<MTLCommandBuffer> done) {
            dispatch_async(dispatchQueue,^{
                BOOL ok=done.status==MTLCommandBufferStatusCompleted;
                // A reset may arrive while the GPU is reading. Do not expose old-generation pixels.
                if(ok && gen==self->_generation && self->_dump) {
                    NSMutableData* packed=[NSMutableData dataWithLength:self->_width*self->_height*4];
                    for(NSUInteger y=0;y<self->_height;++y) std::memcpy(static_cast<uint8_t*>(packed.mutableBytes)+y*self->_width*4,static_cast<const uint8_t*>(self->_readback.contents)+y*self->_stride,self->_width*4);
                    NSString* name=[NSString stringWithFormat:@"frame_%llu_%llu_%lld.bgra",seq,gen,sample]; NSError* error=nil;
                    ok=[packed writeToFile:[self->_dump stringByAppendingPathComponent:name] options:NSDataWritingAtomic error:&error];
                }
                self->_busy=NO;
                if(self->_disconnectBeforeAck) _exit(0);
                [self reply:message peer:peer ok:ok sequence:seq generation:gen];
            });
        }];
        [cb commit];
    });
}
@end
static void onPeer(xpc_connection_t peer) {
    dispatch_queue_t queue=dispatch_queue_create("org.boosahsah.clean-output.receiver",DISPATCH_QUEUE_SERIAL);
    xpc_connection_set_target_queue(peer,queue);
    CleanReceiver* receiver=[CleanReceiver new];
    __weak xpc_connection_t weakPeer=peer;
    xpc_connection_set_event_handler(peer,^(xpc_object_t message) {
        xpc_connection_t connection=weakPeer;
        if(connection && xpc_get_type(message)==XPC_TYPE_DICTIONARY) [receiver handle:message peer:connection queue:queue];
    });
    xpc_connection_activate(peer);
}
int main(void) { @autoreleasepool { xpc_main(onPeer); } }
