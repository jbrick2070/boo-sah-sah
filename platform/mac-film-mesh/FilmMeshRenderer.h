#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import "../mac-film-shared-camera/FilmSharedCamera.h"

// An incremental reusable Metal draw component. The current implementation
// covers selected film meshes and materials, not the full scene.
NS_ASSUME_NONNULL_BEGIN
@interface FilmMeshRenderer : NSObject
// Owner-thread per-frame value; nil restores the normal film camera.
- (BOOL)setSharedCamera:(nullable const FilmSharedCameraSnapshot*)camera seconds:(float)seconds width:(NSUInteger)width height:(NSUInteger)height;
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
// Diagnostic scene bits: 1 = orchid, 2 = cathedral, 4 = Taipei and basin,
// 8 = Shenzhen kit, 16 = hide its aircraft, 32 = Shanghai kit,
// 64 = hide Shanghai helicopter, 128 = microbial sanctuary, 256 = dawn alcove,
// 512 = disable generated city modules, 1024 = defer dawn material-40 window,
// 2048 = hide the parcel case, winch line and dock; 4096 = defer orchid glass,
// 16384 = hide planter orchids in the opaque diagnostic pass,
// 32768 = omit only the preflighted extended refractive assembly for this cue,
// 131072 = omit Taipei part 1 material 7 after source pool validation,
// 524288 = omit the certified Taipei part 7 material 1 fallback draw.
- (void)encode:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds aspect:(float)aspect
 materialOptions:(uint32_t)options sceneOptions:(uint32_t)sceneOptions sceneDistance:(id<MTLTexture> _Nullable)sceneDistance;
@property(nonatomic, readonly) BOOL orchidGlassAvailable;
// True only for the known Taipei mesh with one reflecting-pool submesh.
@property(nonatomic, readonly) BOOL taipeiPoolReplaceable;
// Called once at graph construction to certify the exact vertices used by part 7.
- (nullable NSData *)taipeiDepthVertices;
- (void)encodeOrchidGlass:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds aspect:(float)aspect
               sceneColor:(id<MTLTexture>)color sceneDistance:(id<MTLTexture>)distance;
// Call after opaque meshes and sky with snapshots of their HDR and distance.
- (void)encodeDawnWindow:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds aspect:(float)aspect
             sceneColor:(id<MTLTexture>)color sceneDistance:(id<MTLTexture>)distance;
@property(nonatomic, readonly) NSUInteger dawnWindowSubmeshCount;
@property(nonatomic, readonly) id<MTLTexture> environmentTexture;
@property(nonatomic, readonly) BOOL environmentUsesFallback;
@property(nonatomic, readonly) NSUInteger cityPlacementCount, cityVisiblePlacements, cityDrawInstances, cityBatchCount;
@property(nonatomic, readonly) NSUInteger taipeiOriginalIndexCount, taipeiCompactedIndexCount;
@property(nonatomic, readonly) NSUInteger shenzhenOriginalIndexCount, shenzhenCompactedIndexCount;
@property(nonatomic, readonly) NSUInteger triangleCount;
@property(nonatomic, readonly) NSUInteger cathedralTriangleCount;
@property(nonatomic, readonly) NSUInteger taipeiTriangleCount;
@property(nonatomic, readonly) NSUInteger surveyedBasinTriangleCount;
@property(nonatomic, readonly) NSUInteger replacedGroundSubmeshCount;
@property(nonatomic, readonly) NSUInteger shenzhenTriangleCount;
@property(nonatomic, readonly) NSUInteger shanghaiTriangleCount;
@property(nonatomic, readonly) NSUInteger shanghaiPoliceTriangleCount;
@property(nonatomic, readonly) NSUInteger microbialTriangleCount;
@property(nonatomic, readonly) NSUInteger dawnTriangleCount;
@property(nonatomic, readonly) BOOL usesBakedIris, usesBakedParcel;
// Per-frame cloth buffers retained by the render command. The source raster
// pass can consume the same canopy binding as the fallback mesh pass.
@property(nonatomic) BOOL keepsStaticCanopy;
@property(nonatomic, readonly, nullable) id<MTLBuffer> canopyVertices, canopyIndices, canopyFirstIndices;
@property(nonatomic, readonly) NSString *bakedClothStatus;
@end
NS_ASSUME_NONNULL_END
