#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, CleanPublishStatus) {
    CleanPublishAccepted=0, CleanPublishBusy=1, CleanPublishInvalid=2, CleanPublishDisconnected=3
};
// Private, opt-in producer for a bundled XPC receiver. Construct on a control
// thread; submission uses a try-lock and never waits for IPC or GPU completion.
@interface CleanFramePublisher : NSObject
@property(nonatomic,readonly) BOOL connected;
@property(nonatomic,readonly) int receiverPID;
@property(nonatomic,readonly) uint64_t acknowledgedFrames;
@property(nonatomic,readonly) uint64_t generation;
@property(nonatomic,readonly,nullable) NSString* failureReason;
- (nullable instancetype)initWithDevice:(id<MTLDevice>)device width:(NSUInteger)width height:(NSUInteger)height serviceName:(NSString*)serviceName receiverConfiguration:(NSDictionary<NSString*,id>*)configuration error:(NSError**)error;
// Copies the BGRA8 clean canvas after earlier commands into this uncommitted
// command buffer. Caller must commit it. One slot; busy means drop.
- (CleanPublishStatus)publishTexture:(id<MTLTexture>)texture commandBuffer:(id<MTLCommandBuffer>)command sequence:(uint64_t)sequence filmSample:(int64_t)filmSample;
// Sends a generation reset. Receiver must clear its displayed frame; an already
// displayed image cannot be retracted before it receives the reset.
- (uint64_t)invalidate;
// Invalidates the private XPC connection without waiting on the render thread.
- (void)stop;
@end
NS_ASSUME_NONNULL_END
