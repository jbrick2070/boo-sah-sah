#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
NS_ASSUME_NONNULL_BEGIN
// Experimental synchronous worker API. Never call from the render thread.
// Input must be a completed, unmodified .bgra8Unorm or .rgba8Unorm Metal texture.
// At most one call may run; a concurrent call fails instead of queueing frames.
// Returned 1280x720 BGRA texture is reused on the next call: caller must finish
// reading it before submitting another frame. On failure display the clean input.
@interface FilmCodec : NSObject
@property(nonatomic, readonly) BOOL encoderHardwareVerified;
@property(nonatomic, readonly) BOOL decoderHardwareVerified;
@property(nonatomic, readonly) double lastRoundTripMilliseconds;
- (nullable instancetype)initWithDevice:(id<MTLDevice>)device library:(id<MTLLibrary>)library error:(NSError**)error;
- (nullable id<MTLTexture>)processCompletedTexture:(nullable id<MTLTexture>)input error:(NSError**)error;
@end
NS_ASSUME_NONNULL_END
