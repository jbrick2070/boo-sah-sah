#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <simd/simd.h>

// Camera basis and distances match the experimental film mesh pass. The
// direction in lightBias.xyz must be normalized; w is the world-space bias.
typedef struct {
    vector_float4 eyeFov, rightAspect, up, forward, lightBias;
    float farDistance;
    uint32_t width, height, padding;
} FilmShadowCamera;

NS_ASSUME_NONNULL_BEGIN
// Diagnostic primitive-AS-backed visibility mask. Geometry is a world-space
// snapshot: rebuild this object whenever transforms, visibility, or vertices
// change. Output R32Float is 0 for blocked, 1 for visible or background.
@interface FilmShadowMask : NSObject
- (nullable instancetype)initWithDevice:(id<MTLDevice>)device
                                 queue:(id<MTLCommandQueue>)queue
                               library:(id<MTLLibrary>)library
                              vertices:(id<MTLBuffer>)vertices
                          vertexStride:(NSUInteger)vertexStride
                               indices:(id<MTLBuffer>)indices
                         triangleCount:(NSUInteger)triangleCount
                                 error:(NSError* _Nullable * _Nullable)error;
- (BOOL)encode:(id<MTLCommandBuffer>)command
      distance:(id<MTLTexture>)distance
          mask:(id<MTLTexture>)mask
        camera:(FilmShadowCamera)camera
         error:(NSError* _Nullable * _Nullable)error;
@end
NS_ASSUME_NONNULL_END
