#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import "../mac-film-shared-camera/FilmSharedCamera.h"
NS_ASSUME_NONNULL_BEGIN
typedef NS_ENUM(NSInteger, FilmParticleEncodeResult) {
    FilmParticleEncodeSkipped = 0,
    FilmParticleEncodeDrawn = 1,
    FilmParticleEncodeFailed = 2,
};
// Experimental full-film particle layer. Use one serial Metal command queue.
@interface FilmParticleRenderer : NSObject
- (nullable instancetype)initWithDevice:(id<MTLDevice>)device library:(id<MTLLibrary>)library cueSheet:(NSURL*)cueSheet error:(NSError* _Nullable * _Nullable)error;
// HDR is loaded and additively updated. Distance is the scene's linear ray
// distance in world units. Shanghai, Shenzhen rotor wash and orbital skip.
- (FilmParticleEncodeResult)encode:(id<MTLCommandBuffer>)command hdr:(id<MTLTexture>)hdr distance:(id<MTLTexture>)distance sample:(int64_t)sample;
- (FilmParticleEncodeResult)encode:(id<MTLCommandBuffer>)command hdr:(id<MTLTexture>)hdr distance:(id<MTLTexture>)distance sample:(int64_t)sample sharedCamera:(nullable const FilmSharedCameraSnapshot*)camera;
@property(nonatomic, readonly) NSUInteger lastParticleCount;
@end
NS_ASSUME_NONNULL_END
