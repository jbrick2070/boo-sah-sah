#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
NS_ASSUME_NONNULL_BEGIN
// Isolated, opt-in opaque-shader diagnostic. It is not the film glass pass.
@interface OriginalOpaqueRenderer : NSObject
- (nullable instancetype)initWithDevice:(id<MTLDevice>)device assetRoot:(NSURL *)assetRoot shaderDirectory:(NSURL *)shaderDirectory error:(NSError **)error;
- (BOOL)encode:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds width:(NSUInteger)width height:(NSUInteger)height error:(NSError **)error;
@end
NS_ASSUME_NONNULL_END
