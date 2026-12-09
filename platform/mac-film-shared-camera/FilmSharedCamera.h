#import <Foundation/Foundation.h>
#import "../mac-film-live-scene/FilmLiveScene.h"
NS_ASSUME_NONNULL_BEGIN
// Copy is specific to a single frame, timeline and viewport. Row layout is
// eye/FOV, right/aspect, up/film-time, forward/reveal, followed by extras.
typedef struct FilmSharedCameraSnapshot {
    uint64_t frame,timeline;
    uint64_t editionToken;
    uint32_t width,height;
    BOOL reducedFlash,midnight;
    float motionScale,irisAngle,audioLow;
    uint32_t quality,effectsDetail;
    FilmSourceCamera camera;
    float sceneWords[28];
    FilmShaderSceneBytes originalScene;
} FilmSharedCameraSnapshot;
@interface FilmSharedCamera : NSObject
- (void)beginSeek:(uint64_t)sequence;
- (void)invalidateTiming;
// Opt into rejecting stale results, even after switching back to an edition.
- (void)expectEditionToken:(uint64_t)token;
// Clears out on failure. Calls belong to a single owner thread.
- (BOOL)resolve:(const FilmLiveSceneResult*)live frame:(uint64_t)frame timeline:(uint64_t)timeline
          width:(uint32_t)width height:(uint32_t)height out:(FilmSharedCameraSnapshot*)out error:(NSError**)error;
@end
NS_ASSUME_NONNULL_END
