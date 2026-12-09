#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
NS_ASSUME_NONNULL_BEGIN
// One scratch focus surface per renderer, for submission on its serial Metal queue.
@interface BSSOriginalGlassPass : NSObject
- (nullable id<MTLTexture>)encodeCommand:(id<MTLCommandBuffer>)command
                                sceneHDR:(id<MTLTexture>)hdr
                           sceneDistance:(id<MTLTexture>)distance
                           hardwareDepth:(id<MTLTexture>)depth
                           snapshotColor:(id<MTLTexture>)snapshotColor
                        snapshotDistance:(id<MTLTexture>)snapshotDistance
                                    draw:(BOOL (^)(id<MTLRenderCommandEncoder>, NSError * _Nullable * _Nullable))draw
                                   error:(NSError **)error;
// Cropping applies only to sampled color/distance. The focus seed always covers the entire frame.
- (nullable id<MTLTexture>)encodeCommand:(id<MTLCommandBuffer>)command
                                sceneHDR:(id<MTLTexture>)hdr
                           sceneDistance:(id<MTLTexture>)distance
                           hardwareDepth:(id<MTLTexture>)depth
                           snapshotColor:(id<MTLTexture>)snapshotColor
                        snapshotDistance:(id<MTLTexture>)snapshotDistance
                             copyRegion:(MTLRegion)region
                                    draw:(BOOL (^)(id<MTLRenderCommandEncoder>, NSError * _Nullable * _Nullable))draw
                                   error:(NSError **)error;
@end
NS_ASSUME_NONNULL_END
