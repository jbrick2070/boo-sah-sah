#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
NS_ASSUME_NONNULL_BEGIN
// Isolated diagnostic renderer for generated city modules; not yet wired into
// the film graph or the original material/scene-occlusion pipeline.
@interface CityMetalRenderer : NSObject
- (nullable instancetype)initWithDevice:(id<MTLDevice>)device library:(id<MTLLibrary>)library
                             assetRoot:(NSURL*)assetRoot colorFormat:(MTLPixelFormat)format
                                 error:(NSError* _Nullable * _Nullable)error;
- (void)encode:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds kit:(uint32_t)kit aspect:(float)aspect;
@property(nonatomic,readonly) NSUInteger lastVisiblePlacements;
@property(nonatomic,readonly) NSUInteger lastInstances;
@property(nonatomic,readonly) NSUInteger lastBatches;
@end
NS_ASSUME_NONNULL_END
