#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, CleanPublishStatus) {
    CleanPublishAccepted=0, CleanPublishBusy=1, CleanPublishInvalid=2, CleanPublishDisconnected=3
};
// Private, opt-in producer for its explicitly spawned receiver. Construct on a
// worker/control thread; submit is a try-lock operation and never waits for IPC.
@interface CleanFramePublisher : NSObject
@property(nonatomic,readonly) BOOL connected;
@property(nonatomic,readonly) BOOL receiverExited;
@property(nonatomic,readonly) uint64_t acknowledgedFrames;
@property(nonatomic,readonly) uint64_t generation;
@property(nonatomic,readonly,nullable) NSString* failureReason;
- (nullable instancetype)initWithDevice:(id<MTLDevice>)device width:(NSUInteger)width height:(NSUInteger)height receiverExecutable:(NSURL*)receiver receiverArguments:(NSArray<NSString*>*)arguments error:(NSError**)error;
// Appends a copy of completed earlier commands' BGRA8 clean canvas to this same
// uncommitted command buffer. Caller must commit it. One slot; busy means drop.
// Sequence must increase for the publisher lifetime. Source must be non-framebuffer-only.
- (CleanPublishStatus)publishTexture:(id<MTLTexture>)texture commandBuffer:(id<MTLCommandBuffer>)command sequence:(uint64_t)sequence filmSample:(int64_t)filmSample;
// Signals a generation change after prior receiver work is acknowledged. The
// receiver must clear its displayed frame on reset; no already displayed image can be retracted.
- (uint64_t)invalidate;
// Stops this publisher and its own child; never waits on the render thread.
- (void)stop;
@end
NS_ASSUME_NONNULL_END
