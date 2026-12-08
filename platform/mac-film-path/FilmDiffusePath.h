#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
NS_ASSUME_NONNULL_BEGIN
// Partial, additive path preview for the authored 48-second static snapshot.
// This does not implement the original renderer's replacement of diffuse IBL.
@interface FilmDiffusePath : NSObject
- (nullable instancetype)initWithDevice:(id<MTLDevice>)device queue:(id<MTLCommandQueue>)queue
                               library:(id<MTLLibrary>)library assetRoot:(NSURL*)assetRoot
                                 error:(NSError* _Nullable * _Nullable)error;
- (BOOL)supportsSeconds:(float)seconds;
// Unsupported time returns the original texture. Call only serially on the
// queue passed to init; the component owns and reuses its returned texture.
- (nullable id<MTLTexture>)encode:(id<MTLCommandBuffer>)command sceneHDR:(id<MTLTexture>)sceneHDR
                   sceneDistance:(id<MTLTexture>)sceneDistance seconds:(float)seconds
                           frame:(uint32_t)frame error:(NSError* _Nullable * _Nullable)error;
// For the standalone verifier only: AS-based depth with a deliberately closer strip.
- (BOOL)encodeTestDepth:(id<MTLCommandBuffer>)command texture:(id<MTLTexture>)depth error:(NSError* _Nullable * _Nullable)error;
@end
NS_ASSUME_NONNULL_END
