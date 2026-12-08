#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

// An incremental reusable Metal draw component. The current implementation
// covers the orchid and cathedral meshes with selected materials, not the full scene.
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
// Diagnostic bits: 1 = albedo, 2 = normal, 4 = ORMT. Use all three for the
// current incremental material; toggles allow independent render comparisons.
- (void)encode:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds aspect:(float)aspect
 materialOptions:(uint32_t)options sceneDistance:(id<MTLTexture> _Nullable)sceneDistance;
// Diagnostic scene bits: 1 = orchid, 2 = selected cathedral parts.
- (void)encode:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds aspect:(float)aspect
 materialOptions:(uint32_t)options sceneOptions:(uint32_t)sceneOptions sceneDistance:(id<MTLTexture> _Nullable)sceneDistance;
@property(nonatomic, readonly) NSUInteger triangleCount;
@property(nonatomic, readonly) NSUInteger cathedralTriangleCount;
@end
NS_ASSUME_NONNULL_END
