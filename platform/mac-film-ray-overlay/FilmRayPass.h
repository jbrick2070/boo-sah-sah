#import "../mac-film-shared-camera/FilmSharedCamera.h"
#import <Metal/Metal.h>
NS_ASSUME_NONNULL_BEGIN
// Owns only the GPU counter buffer. The caller owns the Metal command.
@interface FilmPathEvidence : NSObject
- (instancetype)init NS_UNAVAILABLE;
// -1 means wrong command, incomplete or failed; 0 means not observed; 1 means observed.
- (NSInteger)fourPathMarkerForCommand:(id<MTLCommandBuffer>)command NS_SWIFT_NAME(fourPathMarker(for:));
- (NSUInteger)queryCountForCommand:(id<MTLCommandBuffer>)command;
@end
// Opt-in. Missing timing, source geometry, resources, or an exact ready build
// returns NO and does not touch the existing HDR/D32. A request requiring the
// entire film scene is always rejected by this partial packet implementation.
@interface FilmRayPass : NSObject
// Must mirror the corresponding original opaque renderer for both prefetch and draw.
@property(nonatomic) BOOL sourceWetnessEnabled;
// Zero disables city primary shading; otherwise the exact same-frame raster packet count is required.
@property(nonatomic) NSUInteger sourceCityRasterCount;
@property(nonatomic, readonly) NSUInteger cityDrawCount, cityInstanceCount;
@property(nonatomic, readonly) NSString *status;
@property(nonatomic, readonly) BOOL includesCityMotion;
@property(nonatomic, readonly) NSUInteger drawCount, instanceCount;
- (instancetype)init NS_UNAVAILABLE;
- (void)invalidate;
@property(nonatomic,readonly,nullable) FilmPathEvidence *lastPathEvidence;
// Reconfiguration invalidates any old exact-scene publication. Levels are
// Off, Low, Medium, High (0...3); the player uses a spatial sample and seed zero.
- (BOOL)configurePathLevel:(NSUInteger)level varySeed:(BOOL)vary seed:(uint32_t)seed;
- (BOOL)prefetchSample:(uint64_t)sample
              timeline:(uint64_t)timeline
                  live:(const FilmLiveSceneResult *)live
                camera:(const FilmSharedCameraSnapshot *)camera
          allowPartial:(BOOL)allowPartial;
- (BOOL)primeCurrentSample:(uint64_t)sample
              timeline:(uint64_t)timeline
                  live:(const FilmLiveSceneResult *)live
                camera:(const FilmSharedCameraSnapshot *)camera
          allowPartial:(BOOL)allowPartial;
- (BOOL)enableSourceSplit;
- (BOOL)encodeAfterSourceOpaque:(id<MTLCommandBuffer>)command
                         sample:(uint64_t)sample
                       timeline:(uint64_t)timeline
                           live:(const FilmLiveSceneResult *)live
                         camera:(const FilmSharedCameraSnapshot *)camera
                   allowPartial:(BOOL)allowPartial
                            hdr:(id<MTLTexture>)hdr
                    storedDepth:(id<MTLTexture>)depth
                         tensor:(nullable id<MTLTexture>)tensor;
- (BOOL)encodeAfterSourceOpaque:(id<MTLCommandBuffer>)command
                         sample:(uint64_t)sample
                       timeline:(uint64_t)timeline
                           live:(const FilmLiveSceneResult *)live
                         camera:(const FilmSharedCameraSnapshot *)camera
                   allowPartial:(BOOL)allowPartial
                            hdr:(id<MTLTexture>)hdr
                    storedDepth:(id<MTLTexture>)depth
                         tensor:(nullable id<MTLTexture>)tensor
                    splitGuides:(nullable NSArray<id<MTLTexture>> *)guides;
@end
NS_ASSUME_NONNULL_END
