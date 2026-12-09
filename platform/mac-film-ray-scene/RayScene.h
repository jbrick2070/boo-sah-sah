#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include "SceneSnapshot.hpp"
NS_ASSUME_NONNULL_BEGIN
// An immutable, synchronously built snapshot. Build off the render/audio thread;
// retain this object while any encoded GPU work uses its buffers or structure.
@interface BooFilmRayScene : NSObject
- (nullable instancetype)initWithDevice:(id<MTLDevice>)device queue:(id<MTLCommandQueue>)queue
                               snapshot:(const macfilm::rays::Snapshot&)snapshot
                                  error:(NSError* _Nullable * _Nullable)error;
@property(nonatomic,readonly) id<MTLAccelerationStructure> acceleration;
@property(nonatomic,readonly) id<MTLBuffer> vertices;
@property(nonatomic,readonly) id<MTLBuffer> primitives;
@property(nonatomic,readonly) NSUInteger triangleCount;
@end
NS_ASSUME_NONNULL_END
