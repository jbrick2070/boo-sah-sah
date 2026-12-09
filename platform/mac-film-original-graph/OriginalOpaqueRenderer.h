#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import "../mac-film-live-scene/FilmLiveScene.h"
#import "../mac-film-shared-camera/FilmSharedCamera.h"
#ifdef BOO_ORIGINAL_RAY_OVERLAY
#import "../mac-film-ray-overlay/FilmRayPass.h"
#endif
NS_ASSUME_NONNULL_BEGIN
// Opt-in authored opaque overlay. Glass and cutouts remain in the fallback.
@interface OriginalOpaqueRenderer : NSObject
- (nullable instancetype)initWithDevice:(id<MTLDevice>)device assetRoot:(NSURL *)assetRoot shaderDirectory:(NSURL *)shaderDirectory error:(NSError **)error;
#ifdef BOO_ORIGINAL_RAY_OVERLAY
- (nullable FilmRayPass*)newOriginalRayPassWithRasterDirectory:(NSURL*)raster rayDirectory:(NSURL*)rays error:(NSError**)error
    NS_SWIFT_NAME(makeRayPass(raster:rays:));
#endif
+ (BOOL)supportsSeconds:(float)seconds;
+ (BOOL)supportsCitySeconds:(float)seconds;
- (void)setCanopyVertices:(nullable id<MTLBuffer>)vertices indices:(nullable id<MTLBuffer>)indices
             firstIndices:(nullable id<MTLBuffer>)firstIndices;
@property(nonatomic,readonly) NSUInteger cityPacketCount, cityBatchCount, citySkippedGlassCount, citySkippedCutoutCount;
// Draws source city over the existing fallback city using its shared depth.
- (BOOL)encodeCity:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds width:(NSUInteger)width height:(NSUInteger)height tensorField:(nullable id<MTLTexture>)field error:(NSError **)error;
- (BOOL)encodeCity:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds width:(NSUInteger)width height:(NSUInteger)height tensorField:(nullable id<MTLTexture>)field liveScene:(const FilmLiveSceneResult*)live sharedCamera:(const FilmSharedCameraSnapshot*)camera error:(NSError **)error;
// Exact-only cache; invalid/pending/seek requests synchronously retain the
// existing city renderer. The command owns the supplied render encoder.
@property(nonatomic,readonly) NSString* cityCacheStatus;
- (void)invalidateCityCache;
- (BOOL)encodeCityCached:(id<MTLRenderCommandEncoder>)encoder command:(id<MTLCommandBuffer>)command seconds:(float)seconds width:(NSUInteger)width height:(NSUInteger)height tensorField:(nullable id<MTLTexture>)field liveScene:(const FilmLiveSceneResult*)live sharedCamera:(const FilmSharedCameraSnapshot*)camera error:(NSError **)error;
@property(nonatomic,readonly) NSUInteger opaquePacketCount, skippedGlassCount, skippedCutoutCount, unresolvedCount, opaqueTaipeiPoolPacketCount, opaqueTaipeiDepthDrawCount;
@property(nonatomic,readonly) NSUInteger opaqueCanopyPoseDrawCount;
// Compares the loaded vertex streams once. The renderer retains only the matching draw identity.
- (void)certifyTaipeiDepthWithFallbackVertices:(NSData *)vertices NS_SWIFT_NAME(certifyTaipeiDepth(fallbackVertices:));
- (BOOL)canReplaceTaipeiDepthAtSeconds:(float)seconds;
// Graph opt-in: Windows wetness-v2 shader branch on non-Lite source draws.
// Direct diagnostic fixtures default to NO to preserve their recorded inputs.
@property(nonatomic) BOOL sourceWetnessEnabled;
@property(nonatomic,readonly) BOOL sourceWetnessActive;
// Optional source-derived practical city lights. Failure leaves flags off and
// the original zero buffer in use; active describes the latest source draw.
@property(nonatomic) BOOL sourcePracticalEnabled;
@property(nonatomic,readonly) BOOL sourcePracticalActive, sourcePracticalReady;
@property(nonatomic,readonly) NSString* sourcePracticalStatus;
// Optional source vessel, buoy, wake and traffic packets. Preparation is
// atomic; omitted ray-geometry count is reported separately.
@property(nonatomic) BOOL sourceCityMotionEnabled, failCityMotionForTesting;
@property(nonatomic,readonly) NSString* sourceCityMotionStatus;
@property(nonatomic,readonly) NSUInteger sourceCityMotionPackets, sourceCityMotionSolidPackets;
- (BOOL)encodeSourceCityMotion:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds width:(NSUInteger)width height:(NSUInteger)height tensorField:(nullable id<MTLTexture>)field error:(NSError**)error;
// Optional original, raster-only story-synced media facades.
@property(nonatomic) BOOL sourceFacadeEnabled;
@property(nonatomic,readonly) NSString* sourceFacadeStatus;
@property(nonatomic,readonly) NSUInteger sourceFacadePackets;
- (BOOL)encodeSourceFacades:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds width:(NSUInteger)width height:(NSUInteger)height error:(NSError**)error;
// Exact, source-validated reflecting pool only; no fallback should be omitted
// unless the corresponding opaque source draw subsequently succeeds.
- (BOOL)canReplaceTaipeiPoolAtSeconds:(float)seconds;
// Retains the original 105-second cross-device fixture only.
- (BOOL)encodeOrchidDiagnostic:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds width:(NSUInteger)width height:(NSUInteger)height error:(NSError **)error;
- (BOOL)encode:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds width:(NSUInteger)width height:(NSUInteger)height error:(NSError **)error;
// Passing nil retains the deterministic zero tensor.
- (BOOL)encode:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds width:(NSUInteger)width height:(NSUInteger)height tensorField:(nullable id<MTLTexture>)field error:(NSError **)error;
// Only succeeds when the supplied source camera equals every neutral camera
// used by the surrounding graph. Rejection occurs before any draw.
- (BOOL)encode:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds width:(NSUInteger)width height:(NSUInteger)height tensorField:(nullable id<MTLTexture>)field liveScene:(const FilmLiveSceneResult*)liveScene error:(NSError **)error;
- (BOOL)encode:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds width:(NSUInteger)width height:(NSUInteger)height tensorField:(nullable id<MTLTexture>)field liveScene:(const FilmLiveSceneResult*)liveScene sharedCamera:(nullable const FilmSharedCameraSnapshot*)camera error:(NSError **)error;
// Call on the renderer owner before playback. Once requested, preflight only
// adopts a completed pipeline or reports pending/failure without compiling.
- (void)prewarmOriginalGlass;
- (BOOL)prepareOriginalGlassWithError:(NSError **)error;
@property(nonatomic,readonly) NSUInteger originalGlassPacketCount;
- (nullable id<MTLTexture>)encodeOriginalGlass:(id<MTLCommandBuffer>)command seconds:(float)seconds
    sceneHDR:(id<MTLTexture>)hdr sceneDistance:(id<MTLTexture>)distance hardwareDepth:(id<MTLTexture>)depth
    snapshotColor:(id<MTLTexture>)colorCopy snapshotDistance:(id<MTLTexture>)distanceCopy
    dawnWindow:(BOOL)dawn tensorField:(nullable id<MTLTexture>)field error:(NSError **)error;
- (nullable id<MTLTexture>)encodeOriginalGlass:(id<MTLCommandBuffer>)command seconds:(float)seconds
    sceneHDR:(id<MTLTexture>)hdr sceneDistance:(id<MTLTexture>)distance hardwareDepth:(id<MTLTexture>)depth
    snapshotColor:(id<MTLTexture>)colorCopy snapshotDistance:(id<MTLTexture>)distanceCopy dawnWindow:(BOOL)dawn
    tensorField:(nullable id<MTLTexture>)field liveScene:(const FilmLiveSceneResult*)live sharedCamera:(const FilmSharedCameraSnapshot*)camera error:(NSError **)error;
// Preflight must succeed for the exact frame and size before the legacy opaque draw is omitted.
+ (BOOL)supportsExtendedGlassSeconds:(float)seconds;
- (BOOL)prepareExtendedGlass:(float)seconds width:(NSUInteger)width height:(NSUInteger)height error:(NSError **)error;
- (BOOL)prepareExtendedGlass:(float)seconds width:(NSUInteger)width height:(NSUInteger)height liveScene:(const FilmLiveSceneResult*)live sharedCamera:(const FilmSharedCameraSnapshot*)camera error:(NSError **)error;
@property(nonatomic,readonly) NSUInteger originalGlassCopiedPixels;
- (nullable id<MTLTexture>)encodeExtendedGlass:(id<MTLCommandBuffer>)command seconds:(float)seconds
    sceneHDR:(id<MTLTexture>)hdr sceneDistance:(id<MTLTexture>)distance hardwareDepth:(id<MTLTexture>)depth
    snapshotColor:(id<MTLTexture>)colorCopy snapshotDistance:(id<MTLTexture>)distanceCopy
    tensorField:(nullable id<MTLTexture>)field error:(NSError **)error;
- (nullable id<MTLTexture>)encodeExtendedGlass:(id<MTLCommandBuffer>)command seconds:(float)seconds
    sceneHDR:(id<MTLTexture>)hdr sceneDistance:(id<MTLTexture>)distance hardwareDepth:(id<MTLTexture>)depth
    snapshotColor:(id<MTLTexture>)colorCopy snapshotDistance:(id<MTLTexture>)distanceCopy
    tensorField:(nullable id<MTLTexture>)field liveScene:(const FilmLiveSceneResult*)live sharedCamera:(const FilmSharedCameraSnapshot*)camera error:(NSError **)error;
// Verification-only control for checking cropped snapshot safety.
@property(nonatomic) BOOL forceFullGlassCopyForTesting;
@end
NS_ASSUME_NONNULL_END
