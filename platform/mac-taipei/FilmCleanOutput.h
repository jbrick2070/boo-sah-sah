#pragma once
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

NS_ASSUME_NONNULL_BEGIN

/// Private, fixed-size RGB10A2 output. Call publish, invalidate and stop on one
/// serial render owner. Setup and receiver work are asynchronous. Status reads
/// are thread-safe, with ready, connected and busy available without locking.
@interface BSSCleanPublisher : NSObject
- (instancetype)init NS_UNAVAILABLE;
- (instancetype)initWithDevice:(id<MTLDevice>)device width:(NSInteger)width
                        height:(NSInteger)height verify:(BOOL)verify NS_DESIGNATED_INITIALIZER;

/// Encode after the last clean-canvas write and commit this same command buffer.
/// Returns NO without waiting for a slot. Accepted sequences must increase from
/// a nonzero value across seeks. Hold the source until GPU completion when
/// using command buffers that do not retain resources.
- (BOOL)publishTexture:(id<MTLTexture>)texture commandBuffer:(id<MTLCommandBuffer>)commandBuffer
              sequence:(uint64_t)sequence sample:(uint64_t)sample
    NS_SWIFT_NAME(publish(texture:commandBuffer:sequence:sample:));
/// Clear the last result now and exclude in-flight work from the new generation.
- (void)invalidate;
/// Retire the surface permanently. Use a new publisher after a resize or failure.
- (void)stop;

@property (readonly) BOOL connected;
@property (readonly) BOOL ready;
@property (readonly) BOOL busy;
@property (readonly, nullable) NSString *failureReason;
@property (readonly) uint64_t generation;
@property (readonly) uint64_t receivedCount;
@property (readonly) uint64_t lastSequence;
@property (readonly) uint64_t lastSample;
@property (readonly) uint64_t lastGeneration;
/// Verification only. SHA-256 of the receiver GPU read, excluding row padding.
@property (readonly, nullable) NSData *lastDigest;
@end

NS_ASSUME_NONNULL_END
