#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

NS_ASSUME_NONNULL_BEGIN
// Opt-in partial shadows for static orchid/cathedral geometry at 45 <= t < 82.
// Other scene objects remain visible but cannot cast or receive these shadows.
@interface FilmRayShadowRenderer : NSObject
- (nullable instancetype)initWithDevice:(id<MTLDevice>)device queue:(id<MTLCommandQueue>)queue
                               library:(id<MTLLibrary>)library assetRoot:(NSURL*)assetRoot
                                 error:(NSError* _Nullable * _Nullable)error;
- (BOOL)supportsSeconds:(float)seconds;
// For unsupported times, returns original unchanged. For supported times,
// returns a component-owned HDR texture; encode subsequent passes on the same
// queue after this command buffer. Inputs must be separate matching textures.
- (nullable id<MTLTexture>)encode:(id<MTLCommandBuffer>)command
                        sceneHDR:(id<MTLTexture>)sceneHDR
                   sceneDistance:(id<MTLTexture>)sceneDistance
                         seconds:(float)seconds
                           error:(NSError* _Nullable * _Nullable)error;
@end
NS_ASSUME_NONNULL_END
