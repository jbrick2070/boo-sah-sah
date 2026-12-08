#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
NS_ASSUME_NONNULL_BEGIN
// Incomplete path irradiance for the authored 48-second static snapshot.
@interface FilmPathIrradiance : NSObject
- (nullable instancetype)initWithDevice:(id<MTLDevice>)device queue:(id<MTLCommandQueue>)queue
                               library:(id<MTLLibrary>)library assetRoot:(NSURL*)assetRoot
                                 error:(NSError* _Nullable * _Nullable)error;
- (BOOL)supportsSeconds:(float)seconds;
// Unsupported time returns nil without error; supported output is path
// irradiance RGB with validity mask in alpha, not a composited scene.
// Call only serially on the
// queue passed to init; the component owns and reuses its returned texture.
- (nullable id<MTLTexture>)encode:(id<MTLCommandBuffer>)command dimensionsFrom:(id<MTLTexture>)dimensionsFrom
                   sceneDistance:(id<MTLTexture>)sceneDistance seconds:(float)seconds
                           frame:(uint32_t)frame error:(NSError* _Nullable * _Nullable)error;
// For the standalone verifier only: AS-based depth with a deliberately closer strip.
- (BOOL)encodeTestDepth:(id<MTLCommandBuffer>)command texture:(id<MTLTexture>)depth error:(NSError* _Nullable * _Nullable)error;
@end
NS_ASSUME_NONNULL_END
