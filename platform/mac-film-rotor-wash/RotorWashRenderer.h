#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import "../mac-film-shared-camera/FilmSharedCamera.h"
NS_ASSUME_NONNULL_BEGIN
typedef NS_ENUM(NSInteger, RotorWashEncodeResult) { RotorWashEncodeSkipped=0,RotorWashEncodeDrawn=1,RotorWashEncodeFailed=2 };
// Isolated Shenzhen rotor wash; encode on one serial Metal command queue.
@interface RotorWashRenderer : NSObject
- (nullable instancetype)initWithDevice:(id<MTLDevice>)device library:(id<MTLLibrary>)library cueSheet:(NSURL*)cueSheet error:(NSError* _Nullable * _Nullable)error;
- (RotorWashEncodeResult)encode:(id<MTLCommandBuffer>)command hdr:(id<MTLTexture>)hdr distance:(id<MTLTexture>)distance sample:(int64_t)sample;
- (RotorWashEncodeResult)encode:(id<MTLCommandBuffer>)command hdr:(id<MTLTexture>)hdr distance:(id<MTLTexture>)distance sample:(int64_t)sample sharedCamera:(nullable const FilmSharedCameraSnapshot*)camera;
@end
NS_ASSUME_NONNULL_END
