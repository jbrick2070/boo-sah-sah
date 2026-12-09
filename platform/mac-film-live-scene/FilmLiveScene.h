#import <Foundation/Foundation.h>
#import "../mac-film-audio/FilmAudioBands.h"
NS_ASSUME_NONNULL_BEGIN
// Byte-exact original shader Scene cbuffer. Copy all 160 bytes to a GPU buffer.
typedef struct FilmShaderSceneBytes { uint8_t bytes[160]; } FilmShaderSceneBytes;
typedef struct FilmSourceCamera {
    float eye[3],target[3],up[3],fovYRadians,reveal,pulse;
    uint32_t shotIndex;
    float focusDistance,focusWeight,rasterFocusDistance,anamorphicWeight;
    uint32_t insert;
} FilmSourceCamera;
typedef NS_ENUM(uint32_t, FilmLiveSceneStatus) { FilmLiveSceneWaiting=0, FilmLiveSceneReady=1, FilmLiveSceneInvalidInput=2, FilmLiveSceneRejected=3 };
typedef struct FilmLiveSceneResult {
    FilmLiveSceneStatus status;
    BOOL valid,liveBands,modelSample,seeking,river,orbital;
    uint64_t frame,timeline;
    // Edition bit and generation. Legacy callers have generation zero.
    uint64_t editionToken;
    BOOL reducedFlash,midnight;
    float motionScale;
    uint32_t quality,effectsDetail;
    float irisAngle,lightTension,spectralShift,bloom,cutAccent;
    float low,mid,high,beat,level;
    uint32_t omissions;
    FilmSourceCamera camera;
    FilmShaderSceneBytes scene;
} FilmLiveSceneResult;
// Quality: 0 Safe, 1 Balanced, 2 Showcase, 3 Experimental4K, 4 Lite.
@interface FilmLiveScene : NSObject
- (nullable instancetype)initWithCuePath:(NSString*)cuePath modelPath:(NSString*)modelPath error:(NSError**)error;
- (void)beginSeek:(uint64_t)sequence;
- (void)invalidateTiming;
// Opt into an edition-generation guard. The low bit must match `midnight`.
- (void)expectEditionToken:(uint64_t)token;
- (FilmLiveSceneResult)updateFrame:(uint64_t)frame timelineSequence:(uint64_t)sequence
    timingValid:(BOOL)timingValid dtSeconds:(double)dt paused:(BOOL)paused muted:(BOOL)muted
    reducedFlash:(BOOL)reducedFlash midnight:(BOOL)midnight hasBands:(BOOL)hasBands bands:(FilmAudioBandSnapshot)bands
    width:(uint32_t)width height:(uint32_t)height motionScale:(float)motionScale quality:(uint32_t)quality
    effectsDetail:(uint32_t)effectsDetail scalarTensor:(BOOL)scalarTensor;
@end
NS_ASSUME_NONNULL_END
