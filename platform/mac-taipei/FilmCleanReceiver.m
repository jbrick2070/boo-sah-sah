#import "FilmCleanProtocol.h"
#import <CommonCrypto/CommonDigest.h>

// A private sink per connection. All state changes run on the peer's queue.
// Production never maps pixels on the CPU. Verification hashes the same GPU
// read in shared storage, walking only the packed bytes of each row.
@interface BSSCleanReceiver : NSObject
- (void)accept:(xpc_object_t)message from:(xpc_connection_t)peer queue:(dispatch_queue_t)queue;
@end

@implementation BSSCleanReceiver {
    id<MTLCommandQueue> _commands;
    id<MTLTexture> _input;
    id<MTLBuffer> _read;
    NSUInteger _stride;
    uint64_t _generation, _sequence;
    BOOL _verify, _busy;
}

- (BOOL)open:(xpc_object_t)message {
    if (_input || xpc_dictionary_get_uint64(message, "format") != BSSCleanFormat) return NO;
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (!device || xpc_dictionary_get_uint64(message, "device") != device.registryID) return NO;
    xpc_object_t handle = xpc_dictionary_get_value(message, "surface");
    IOSurfaceRef surface = handle ? IOSurfaceLookupFromXPCObject(handle) : NULL;
    if (!surface) return NO;
    size_t width = IOSurfaceGetWidth(surface), height = IOSurfaceGetHeight(surface);
    if (width && height && width <= BSSCleanMaxDimension && height <= BSSCleanMaxDimension &&
        !IOSurfaceGetPixelFormat(surface) && !IOSurfaceGetPlaneCount(surface) &&
        IOSurfaceGetBytesPerElement(surface) == 4 && IOSurfaceGetBytesPerRow(surface) >= 4 * width &&
        IOSurfaceGetAllocSize(surface) / height >= IOSurfaceGetBytesPerRow(surface))
        _input = BSSCleanTexture(device, surface);
    CFRelease(surface);
    if (!_input) return NO;

    _verify = xpc_dictionary_get_bool(message, "verify");
    _generation = 1;
    _stride = (width * 4 + 255) & ~(NSUInteger)255;
    _commands = [device newCommandQueue];
    _read = [device newBufferWithLength:_stride * height
        options:(_verify ? MTLResourceStorageModeShared : MTLResourceStorageModePrivate)];
    return _commands && _read;
}

- (void)addDigest:(xpc_object_t)reply {
    _Static_assert(BSSCleanDigestBytes == CC_SHA256_DIGEST_LENGTH, "SHA-256 digest size");
    CC_SHA256_CTX context;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    const uint8_t *src = _read.contents;
    CC_SHA256_Init(&context);
    for (NSUInteger y = 0; y < _input.height; y++)
        CC_SHA256_Update(&context, src + y * _stride, (CC_LONG)(_input.width * 4));
    CC_SHA256_Final(digest, &context);
    xpc_dictionary_set_data(reply, "sha256", digest, sizeof digest);
}

- (void)accept:(xpc_object_t)message from:(xpc_connection_t)peer queue:(dispatch_queue_t)queue {
    uint64_t kind = xpc_dictionary_get_uint64(message, "kind");
    uint64_t generation = xpc_dictionary_get_uint64(message, "generation");
    if (kind == BSSCleanReset) {
        if (!_input || generation <= _generation) return xpc_connection_cancel(peer);
        _generation = generation;
        return;
    }
    xpc_object_t reply = xpc_dictionary_create_reply(message);
    if (!reply) return xpc_connection_cancel(peer);
    if (kind == BSSCleanOpen) {
        if ([self open:message]) {
            xpc_dictionary_set_uint64(reply, "width", _input.width);
            xpc_dictionary_set_uint64(reply, "height", _input.height);
        }
        return xpc_connection_send_message(peer, reply);
    }

    uint64_t sequence = xpc_dictionary_get_uint64(message, "sequence");
    uint64_t sample = xpc_dictionary_get_uint64(message, "sample");
    if (kind != BSSCleanFrame || !_read || _busy || generation != _generation || sequence <= _sequence)
        return xpc_connection_send_message(peer, reply);
    id<MTLCommandBuffer> cb = [_commands commandBuffer];
    id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
    if (!blit) return xpc_connection_send_message(peer, reply);
    _busy = YES;
    _sequence = sequence;
    blit.label = @"Read clean RGB10A2 output";
    [blit copyFromTexture:_input sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
        sourceSize:MTLSizeMake(_input.width, _input.height, 1) toBuffer:_read destinationOffset:0
        destinationBytesPerRow:_stride destinationBytesPerImage:_read.length];
    [blit endEncoding];
    [cb addCompletedHandler:^(id<MTLCommandBuffer> done) {
        BOOL ok = done.status == MTLCommandBufferStatusCompleted;
        dispatch_async(queue, ^{
            // ACK a superseded read to release the slot without exposing its pixels.
            if (ok) {
                xpc_dictionary_set_uint64(reply, "generation", generation);
                xpc_dictionary_set_uint64(reply, "sequence", sequence);
                xpc_dictionary_set_uint64(reply, "sample", sample);
                if (self->_verify && generation == self->_generation) [self addDigest:reply];
            }
            self->_busy = NO;
            xpc_connection_send_message(peer, reply);
        });
    }];
    [cb commit];
}

@end

static void acceptPeer(xpc_connection_t peer) {
    dispatch_queue_t queue = dispatch_queue_create("com.boosahsah.clean.receiver", DISPATCH_QUEUE_SERIAL);
    xpc_connection_set_target_queue(peer, queue);
    BSSCleanReceiver *receiver = [BSSCleanReceiver new];
    __weak xpc_connection_t owner = peer;
    xpc_connection_set_event_handler(peer, ^(xpc_object_t event) {
        @autoreleasepool {
            xpc_connection_t connection = owner;
            if (connection && xpc_get_type(event) == XPC_TYPE_DICTIONARY)
                [receiver accept:event from:connection queue:queue];
        }
    });
    xpc_connection_activate(peer);
}

int main(void) {
    @autoreleasepool { xpc_main(acceptPeer); }
}
