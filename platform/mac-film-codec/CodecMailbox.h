#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, CodecSubmitStatus) {
    CodecSubmitAccepted = 0,
    CodecSubmitBusy = 1,
    CodecSubmitInvalid = 2,
    CodecSubmitFailed = 3
};

// Immutable lease. Its texture must not be used after releasing the lease.
@interface CodecFrame : NSObject
@property(nonatomic, readonly) id<MTLTexture> texture;
@property(nonatomic, readonly) uint64_t sequence;
@property(nonatomic, readonly) uint64_t generation;
@property(nonatomic, readonly) double elapsedMilliseconds;
@property(nonatomic, readonly) double snapshotMilliseconds;
@property(nonatomic, readonly) double workerQueueMilliseconds;
@property(nonatomic, readonly) double workerMilliseconds;
@end

// All submission/acquisition/invalidation/release calls are made by the same
// render/control thread. GPU completion and the codec worker run elsewhere.
// Methods use try-lock and perform no waits; Metal encoding may incur driver work.
@interface CodecMailbox : NSObject
@property(nonatomic, readonly) uint64_t generation;
@property(nonatomic, readonly) BOOL encoderHardwareVerified;
@property(nonatomic, readonly) BOOL decoderHardwareVerified;
// Nonblocking diagnostic; nil means no recorded failure or temporary contention.
- (nullable NSError*)tryFailure;
- (nullable instancetype)initWithDevice:(id<MTLDevice>)device library:(id<MTLLibrary>)library
                            inputWidth:(NSUInteger)width inputHeight:(NSUInteger)height
                           pixelFormat:(MTLPixelFormat)format error:(NSError**)error;
// Source must be a 2D texture on this device, matching configured size/format.
// Appends its snapshot AFTER previous commands to an uncommitted command buffer;
// caller MUST commit that buffer and must not mutate source before the copy.
// Sequence numbers must increase across the entire mailbox lifetime.
- (CodecSubmitStatus)submitTexture:(id<MTLTexture>)texture commandBuffer:(id<MTLCommandBuffer>)commandBuffer sequence:(uint64_t)sequence;
// After encoding the lease's last GPU use earlier in this SAME uncommitted
// command buffer, atomically retire that lease and snapshot the next input.
// On acceptance the mailbox retains the old frame through command completion,
// then starts the worker. On rejection the caller still owns the lease and must
// release it normally. A lease invalidated by a seek cannot be replaced.
- (CodecSubmitStatus)replaceFrame:(CodecFrame*)frame withTexture:(id<MTLTexture>)texture commandBuffer:(id<MTLCommandBuffer>)commandBuffer sequence:(uint64_t)sequence;
// Nil means no ready current result. Rejects/discards any result older than the
// supplied minimum sequence or from a previous generation. This leases the slot.
- (nullable CodecFrame*)tryAcquireAtLeastSequence:(uint64_t)minimumSequence;
// Call before a seek, scene discontinuity, or disabling the effect. Old work is
// discarded as it completes; an existing lease must still be released normally.
- (uint64_t)invalidate;
// With a non-nil uncommitted GPU command buffer, releases only after GPU completion.
// Passing nil is valid ONLY when the frame has not been submitted to the GPU.
// Returns NO on contention, wrong lease, or an already committed command buffer;
// caller must retry. Caller MUST commit an accepted non-nil release buffer.
- (BOOL)releaseFrame:(CodecFrame*)frame afterCommandBuffer:(nullable id<MTLCommandBuffer>)commandBuffer;
// Register once, after encoding this lease's last use. No lock is taken on the
// caller thread. The command buffer must be uncommitted and must be committed.
// Only a currently leased frame from this mailbox may be passed; never release it twice.
- (BOOL)releaseFrameOnCompletion:(CodecFrame*)frame commandBuffer:(id<MTLCommandBuffer>)commandBuffer;
// Only for a frame never committed to GPU work; releases on the worker queue.
- (void)discardUnusedFrame:(CodecFrame*)frame;
@end
NS_ASSUME_NONNULL_END
