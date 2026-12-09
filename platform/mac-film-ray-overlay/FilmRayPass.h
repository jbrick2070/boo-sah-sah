#import "../mac-film-shared-camera/FilmSharedCamera.h"
#import <Metal/Metal.h>
NS_ASSUME_NONNULL_BEGIN
// Opt-in. Missing timing, source geometry, resources, or an exact ready build
// returns NO and does not touch the existing HDR/D32. A request requiring the
// entire film scene is always rejected by this partial packet implementation.
@interface FilmRayPass : NSObject
// Must mirror the corresponding original opaque renderer for both prefetch and draw.
@property(nonatomic) BOOL sourceWetnessEnabled;
@property(nonatomic, readonly) NSString *status;
@property(nonatomic, readonly) NSUInteger drawCount, instanceCount;
- (instancetype)init NS_UNAVAILABLE;
- (void)invalidate;
- (BOOL)prefetchSample:(uint64_t)sample
              timeline:(uint64_t)timeline
                  live:(const FilmLiveSceneResult *)live
                camera:(const FilmSharedCameraSnapshot *)camera
          allowPartial:(BOOL)allowPartial;
- (BOOL)encodeAfterSourceOpaque:(id<MTLCommandBuffer>)command
                         sample:(uint64_t)sample
                       timeline:(uint64_t)timeline
                           live:(const FilmLiveSceneResult *)live
                         camera:(const FilmSharedCameraSnapshot *)camera
                   allowPartial:(BOOL)allowPartial
                            hdr:(id<MTLTexture>)hdr
                    storedDepth:(id<MTLTexture>)depth
                         tensor:(nullable id<MTLTexture>)tensor;
@end
NS_ASSUME_NONNULL_END
