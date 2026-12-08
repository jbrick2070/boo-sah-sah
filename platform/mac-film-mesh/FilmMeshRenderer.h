#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

// An incremental reusable Metal draw component. The current implementation
// covers the static orchid mesh and its authored albedo, not the full scene.
NS_ASSUME_NONNULL_BEGIN
@interface FilmMeshRenderer : NSObject
- (nullable instancetype)initWithDevice:(id<MTLDevice>)device
                                library:(id<MTLLibrary>)library
                              assetRoot:(NSURL*)assetRoot
                            colorFormat:(MTLPixelFormat)colorFormat
                                  error:(NSError* _Nullable * _Nullable)error;
- (nullable instancetype)initWithDevice:(id<MTLDevice>)device
                                library:(id<MTLLibrary>)library
                              assetRoot:(NSURL*)assetRoot
                            colorFormat:(MTLPixelFormat)colorFormat
                         sceneOcclusion:(BOOL)sceneOcclusion
                                  error:(NSError* _Nullable * _Nullable)error;
- (void)encode:(id<MTLRenderCommandEncoder>)encoder
       seconds:(float)seconds aspect:(float)aspect textured:(BOOL)textured;
- (void)encode:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds aspect:(float)aspect
      textured:(BOOL)textured sceneDistance:(id<MTLTexture> _Nullable)sceneDistance;
@property(nonatomic, readonly) NSUInteger triangleCount;
@end
NS_ASSUME_NONNULL_END
