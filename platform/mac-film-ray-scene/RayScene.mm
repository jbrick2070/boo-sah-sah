#import "RayScene.h"
namespace {
NSError* fail(NSString* message) { return [NSError errorWithDomain:@"BooFilmRayScene" code:1 userInfo:@{NSLocalizedDescriptionKey:message}]; }
}
@implementation BooFilmRayScene {
    id<MTLAccelerationStructure> _acceleration;
    id<MTLBuffer> _vertices,_primitives;
    NSUInteger _triangleCount;
}
- (instancetype)initWithDevice:(id<MTLDevice>)device queue:(id<MTLCommandQueue>)queue snapshot:(const macfilm::rays::Snapshot&)scene error:(NSError**)error {
    if(!(self=[super init])) return nil;
    if(!device || !device.supportsRaytracing || !queue || queue.device!=device || scene.vertices.empty() || scene.vertices.size()!=scene.primitives.size()*3) {
        if(error) *error=fail(@"Invalid ray snapshot, queue or unsupported device"); return nil;
    }
    _triangleCount=scene.primitives.size();
    _vertices=[device newBufferWithBytes:scene.vertices.data() length:scene.vertices.size()*sizeof(scene.vertices[0]) options:MTLResourceStorageModeShared];
    _primitives=[device newBufferWithBytes:scene.primitives.data() length:scene.primitives.size()*sizeof(scene.primitives[0]) options:MTLResourceStorageModeShared];
    if(!_vertices || !_primitives) { if(error) *error=fail(@"Ray snapshot buffer allocation failed"); return nil; }
    auto tri=[MTLAccelerationStructureTriangleGeometryDescriptor descriptor];
    tri.vertexBuffer=_vertices; tri.vertexStride=sizeof(scene.vertices[0]); tri.triangleCount=_triangleCount;
    auto descriptor=[MTLPrimitiveAccelerationStructureDescriptor descriptor]; descriptor.geometryDescriptors=@[tri];
    auto sizes=[device accelerationStructureSizesWithDescriptor:descriptor];
    _acceleration=[device newAccelerationStructureWithSize:sizes.accelerationStructureSize];
    id<MTLBuffer> scratch=[device newBufferWithLength:sizes.buildScratchBufferSize options:MTLResourceStorageModePrivate];
    id<MTLCommandBuffer> cmd=[queue commandBuffer]; id<MTLAccelerationStructureCommandEncoder> encoder=[cmd accelerationStructureCommandEncoder];
    if(!_acceleration || !scratch || !cmd || !encoder) { if(error) *error=fail(@"Ray acceleration structure allocation failed"); return nil; }
    [encoder buildAccelerationStructure:_acceleration descriptor:descriptor scratchBuffer:scratch scratchBufferOffset:0];
    [encoder endEncoding]; [cmd commit]; [cmd waitUntilCompleted];
    if(cmd.status!=MTLCommandBufferStatusCompleted) { if(error) *error=cmd.error ?: fail(@"Ray acceleration structure build failed"); return nil; }
    return self;
}
- (id<MTLAccelerationStructure>)acceleration { return _acceleration; }
- (id<MTLBuffer>)vertices { return _vertices; }
- (id<MTLBuffer>)primitives { return _primitives; }
- (NSUInteger)triangleCount { return _triangleCount; }
@end
