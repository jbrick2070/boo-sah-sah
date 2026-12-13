#import "FilmCleanOutput.h"
#import "FilmCleanProtocol.h"
#import <stdatomic.h>

@interface BSSCleanPublisher ()
@property (atomic, readwrite, nullable, copy) NSString *failureReason;
@property (atomic, readwrite) uint64_t generation, receivedCount, lastSequence, lastSample, lastGeneration;
@property (atomic, readwrite, nullable, copy) NSData *lastDigest;
@end

static const char kService[] = "com.boosahsah.taipei-preview.parity.clean";
typedef enum { Starting, Ready, Busy, Retired } CleanState;

@implementation BSSCleanPublisher {
    // Setup, XPC messages, replies and the single deadline timer run on _io.
    // Only the render owner claims Ready -> Busy. The IOSurface-backed texture
    // stays immutable after setup and is never replaced on timeout or failure.
    dispatch_queue_t _io;
    dispatch_source_t _timer;
    xpc_connection_t _peer;
    id<MTLTexture> _output;
    _Atomic(CleanState) _state;
    uint64_t _submitted;
    BOOL _verify;
}

- (instancetype)initWithDevice:(id<MTLDevice>)device width:(NSInteger)width
                        height:(NSInteger)height verify:(BOOL)verify {
    if (!(self = [super init])) return nil;
    _generation = 1;
    _verify = verify;
    if (width < 1 || height < 1 || width > BSSCleanMaxDimension || height > BSSCleanMaxDimension) {
        [self retire:@"Invalid clean output dimensions"];
        return self;
    }

    _io = dispatch_queue_create("com.boosahsah.clean.publisher", DISPATCH_QUEUE_SERIAL);
    // The signed HUD app embeds its receiver under its own bundle ID.
    // A preview, including the isolated sandbox test, keeps the preview service.
    NSBundle *app = NSBundle.mainBundle;
    id service = app.infoDictionary[@"BooCleanService"];
    if (service && (![service isKindOfClass:NSString.class] ||
                    ![service isEqualToString:[app.bundleIdentifier stringByAppendingString:@".clean"]])) {
        [self retire:@"Invalid bundled clean receiver identifier"];
        return self;
    }
    _peer = xpc_connection_create(service ? [service UTF8String] : kService, _io);
    if (!_peer) {
        [self retire:@"Cannot create clean receiver connection"];
        return self;
    }
    __weak BSSCleanPublisher *owner = self;
    _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _io);
    dispatch_source_set_event_handler(_timer, ^{
        [owner retire:@"Clean receiver setup or GPU acknowledgement timed out"];
    });
    dispatch_activate(_timer);
    xpc_connection_set_event_handler(_peer, ^(xpc_object_t event) {
        if (xpc_get_type(event) == XPC_TYPE_ERROR)
            [owner retire:@"Clean receiver unavailable or disconnected"];
    });
    xpc_connection_activate(_peer);
    dispatch_async(_io, ^{ [self open:device width:width height:height]; });
    return self;
}

- (void)dealloc {
    if (_peer) xpc_connection_cancel(_peer);
    if (_timer) dispatch_source_cancel(_timer);
}

- (BOOL)ready { return _state == Ready; }
- (BOOL)busy { return _state == Busy; }
- (BOOL)connected { CleanState state = _state; return state == Ready || state == Busy; }

- (void)retire:(NSString *)failure {
    @synchronized (self) {
        if (_state == Retired) return;
        self.failureReason = failure;
        _state = Retired;
    }
    if (_peer) xpc_connection_cancel(_peer);
    if (_timer) dispatch_source_cancel(_timer);
}

- (void)stop { [self retire:nil]; }

- (void)armTimer {
    dispatch_source_set_timer(_timer, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC),
                              DISPATCH_TIME_FOREVER, 0);
}

- (void)releaseSlot {
    dispatch_source_set_timer(_timer, DISPATCH_TIME_FOREVER, DISPATCH_TIME_FOREVER, 0);
    @synchronized (self) {
        if (_state != Retired) _state = Ready;
    }
}

- (void)open:(id<MTLDevice>)device width:(NSUInteger)width height:(NSUInteger)height {
    if (_state != Starting) return;
    size_t stride = IOSurfaceAlignProperty(kIOSurfaceBytesPerRow, 4 * width);
    NSDictionary *properties = @{
        (id)kIOSurfaceWidth: @(width), (id)kIOSurfaceHeight: @(height),
        (id)kIOSurfaceBytesPerElement: @4, (id)kIOSurfaceBytesPerRow: @(stride)
    };
    IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)properties);
    if (!surface) return [self retire:@"Cannot allocate clean IOSurface"];
    _output = BSSCleanTexture(device, surface);
    xpc_object_t handle = IOSurfaceCreateXPCObject(surface);
    CFRelease(surface);
    if (!_output || !handle) return [self retire:@"Cannot share RGB10A2 Metal texture"];
    if (_state == Retired) return;

    xpc_object_t open = xpc_dictionary_create_empty();
    xpc_dictionary_set_uint64(open, "kind", BSSCleanOpen);
    xpc_dictionary_set_uint64(open, "format", BSSCleanFormat);
    xpc_dictionary_set_uint64(open, "device", device.registryID);
    xpc_dictionary_set_value(open, "surface", handle);
    xpc_dictionary_set_bool(open, "verify", _verify);
    [self armTimer];
    __weak BSSCleanPublisher *owner = self;
    xpc_connection_send_message_with_reply(_peer, open, _io, ^(xpc_object_t reply) {
        if (xpc_get_type(reply) != XPC_TYPE_DICTIONARY ||
            xpc_dictionary_get_uint64(reply, "width") != width ||
            xpc_dictionary_get_uint64(reply, "height") != height)
            return [owner retire:@"Clean receiver unavailable or rejected RGB10A2 texture"];
        [owner releaseSlot];
    });
}

- (BOOL)publishTexture:(id<MTLTexture>)texture commandBuffer:(id<MTLCommandBuffer>)cb
              sequence:(uint64_t)sequence sample:(uint64_t)sample {
    if (!self.ready) return NO;
    if (sequence <= _submitted || texture.device != _output.device ||
        cb.commandQueue.device != _output.device || cb.status != MTLCommandBufferStatusNotEnqueued ||
        texture.textureType != MTLTextureType2D || texture.sampleCount != 1 || texture.framebufferOnly ||
        texture.pixelFormat != BSSCleanFormat || texture.width != _output.width ||
        texture.height != _output.height) {
        // Distinguish a permanently incompatible input from a dropped frame.
        // The latter can retry once when a paused player observes Ready.
        [self retire:@"Invalid clean source, command or sequence"];
        return NO;
    }
    CleanState expected = Ready;
    if (!atomic_compare_exchange_strong(&_state, &expected, Busy)) return NO;
    uint64_t generation = _generation;
    id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
    if (!blit) {
        [self retire:@"Cannot encode clean Metal copy"];
        return NO;
    }
    _submitted = sequence;
    blit.label = @"Clean RGB10A2 output";
    [blit copyFromTexture:texture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
               sourceSize:MTLSizeMake(texture.width, texture.height, 1) toTexture:_output
         destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
    [blit endEncoding];
    dispatch_async(_io, ^{ [self armTimer]; });
    // Keep the surface alive even if stop() arrives before the GPU finishes.
    [cb addCompletedHandler:^(id<MTLCommandBuffer> done) {
        BOOL ok = done.status == MTLCommandBufferStatusCompleted;
        dispatch_async(self->_io, ^{
            if (!ok) return [self retire:@"Clean producer GPU failed"];
            if (!self.busy) return;
            if (self.generation != generation) return [self releaseSlot];
            [self sendSequence:sequence sample:sample generation:generation];
        });
    }];
    return YES;
}

- (void)sendSequence:(uint64_t)sequence sample:(uint64_t)sample generation:(uint64_t)generation {
    xpc_object_t frame = xpc_dictionary_create_empty();
    xpc_dictionary_set_uint64(frame, "kind", BSSCleanFrame);
    xpc_dictionary_set_uint64(frame, "sequence", sequence);
    xpc_dictionary_set_uint64(frame, "sample", sample);
    xpc_dictionary_set_uint64(frame, "generation", generation);
    __weak BSSCleanPublisher *owner = self;
    xpc_connection_send_message_with_reply(_peer, frame, _io, ^(xpc_object_t reply) {
        BSSCleanPublisher *publisher = owner;
        if (!publisher.busy) return;
        if (xpc_get_type(reply) != XPC_TYPE_DICTIONARY ||
            xpc_dictionary_get_uint64(reply, "sequence") != sequence ||
            xpc_dictionary_get_uint64(reply, "sample") != sample ||
            xpc_dictionary_get_uint64(reply, "generation") != generation)
            return [publisher retire:@"Clean receiver GPU read or acknowledgement failed"];
        @synchronized (publisher) {
            if (publisher.busy && generation == publisher.generation) {
                if (publisher->_verify) {
                    size_t length = 0;
                    const void *bytes = xpc_dictionary_get_data(reply, "sha256", &length);
                    if (!bytes || length != BSSCleanDigestBytes)
                        return [publisher retire:@"Missing clean receiver digest"];
                    publisher.lastDigest = [NSData dataWithBytes:bytes length:length];
                }
                publisher.lastGeneration = generation;
                publisher.lastSequence = sequence;
                publisher.lastSample = sample;
                publisher.receivedCount++;
            }
        }
        [publisher releaseSlot];
    });
}

- (void)invalidate {
    @synchronized (self) {
        if (_state == Retired) return;
        uint64_t generation = self.generation + 1;
        self.generation = generation;
        self.lastSequence = self.lastSample = self.lastGeneration = 0;
        self.lastDigest = nil;
        // Keep the slot busy through an old-generation receiver GPU read.
        // The serial queue delivers reset before any new-generation frame.
        dispatch_async(_io, ^{
            if (self->_state == Retired) return;
            xpc_object_t reset = xpc_dictionary_create_empty();
            xpc_dictionary_set_uint64(reset, "kind", BSSCleanReset);
            xpc_dictionary_set_uint64(reset, "generation", generation);
            xpc_connection_send_message(self->_peer, reset);
        });
    }
}

@end
