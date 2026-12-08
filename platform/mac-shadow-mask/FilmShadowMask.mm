#import "FilmShadowMask.h"
#include <cmath>

namespace {
NSError* shadowError(NSString* message) {
    return [NSError errorWithDomain:@"FilmShadowMask" code:1 userInfo:@{NSLocalizedDescriptionKey:message}];
}
}

@implementation FilmShadowMask {
    id<MTLComputePipelineState> _pipeline;
    id<MTLAccelerationStructure> _acceleration;
}
- (instancetype)initWithDevice:(id<MTLDevice>)device queue:(id<MTLCommandQueue>)queue
                       library:(id<MTLLibrary>)library vertices:(id<MTLBuffer>)vertices
                  vertexStride:(NSUInteger)vertexStride indices:(id<MTLBuffer>)indices
                 triangleCount:(NSUInteger)triangleCount error:(NSError**)error {
    self=[super init]; if(!self) return nil;
    if(!device.supportsRaytracing || vertexStride<12 || vertexStride%4 || vertices.length<12 || triangleCount==0 ||
       triangleCount>indices.length/(3*sizeof(uint32_t))) {
        if(error) *error=shadowError(@"Ray tracing unsupported or invalid geometry buffer"); return nil;
    }
    id<MTLFunction> function=[library newFunctionWithName:@"filmShadowMask"];
    if(!function) { if(error) *error=shadowError(@"Missing filmShadowMask kernel"); return nil; }
    _pipeline=[device newComputePipelineStateWithFunction:function error:error];
    if(!_pipeline) return nil;
    MTLAccelerationStructureTriangleGeometryDescriptor* geometry=[MTLAccelerationStructureTriangleGeometryDescriptor descriptor];
    geometry.vertexBuffer=vertices; geometry.vertexStride=vertexStride; geometry.indexBuffer=indices;
    geometry.indexType=MTLIndexTypeUInt32; geometry.triangleCount=triangleCount;
    MTLPrimitiveAccelerationStructureDescriptor* descriptor=[MTLPrimitiveAccelerationStructureDescriptor descriptor];
    descriptor.geometryDescriptors=@[geometry];
    const MTLAccelerationStructureSizes sizes=[device accelerationStructureSizesWithDescriptor:descriptor];
    _acceleration=[device newAccelerationStructureWithSize:sizes.accelerationStructureSize];
    id<MTLBuffer> scratch=[device newBufferWithLength:sizes.buildScratchBufferSize options:MTLResourceStorageModePrivate];
    id<MTLCommandBuffer> command=[queue commandBuffer];
    id<MTLAccelerationStructureCommandEncoder> encoder=[command accelerationStructureCommandEncoder];
    if(!_acceleration || !scratch || !command || !encoder) {
        if(error) *error=shadowError(@"Could not allocate shadow acceleration structure"); return nil;
    }
    [encoder buildAccelerationStructure:_acceleration descriptor:descriptor scratchBuffer:scratch scratchBufferOffset:0];
    [encoder endEncoding]; [command commit]; [command waitUntilCompleted];
    if(command.status!=MTLCommandBufferStatusCompleted) {
        if(error) *error=command.error ?: shadowError(@"Shadow acceleration structure build failed"); return nil;
    }
    return self;
}
- (BOOL)encode:(id<MTLCommandBuffer>)command distance:(id<MTLTexture>)distance
          mask:(id<MTLTexture>)mask camera:(FilmShadowCamera)camera error:(NSError**)error {
    const float lightLength2=camera.lightBias.x*camera.lightBias.x+camera.lightBias.y*camera.lightBias.y+camera.lightBias.z*camera.lightBias.z;
    if(distance==mask || distance.pixelFormat!=MTLPixelFormatR32Float || mask.pixelFormat!=MTLPixelFormatR32Float ||
       distance.width!=camera.width || distance.height!=camera.height ||
       mask.width!=camera.width || mask.height!=camera.height || camera.width==0 || camera.height==0 ||
       !std::isfinite(camera.farDistance) || camera.farDistance<=0 ||
       !std::isfinite(camera.eyeFov.w) || camera.eyeFov.w<=0 || camera.eyeFov.w>=3.14f ||
       !std::isfinite(camera.rightAspect.w) || camera.rightAspect.w<=0 ||
       !std::isfinite(camera.lightBias.w) || camera.lightBias.w<=0 ||
       !std::isfinite(lightLength2) || std::abs(lightLength2-1.f)>.001f ||
       (distance.usage & MTLTextureUsageShaderRead)==0 || (mask.usage & MTLTextureUsageShaderWrite)==0) {
        if(error) *error=shadowError(@"Shadow textures, camera, or light are invalid"); return NO;
    }
    id<MTLComputeCommandEncoder> encoder=[command computeCommandEncoder];
    if(!encoder) { if(error) *error=shadowError(@"Could not start shadow mask pass"); return NO; }
    [encoder setComputePipelineState:_pipeline]; [encoder setAccelerationStructure:_acceleration atBufferIndex:0];
    [encoder setBytes:&camera length:sizeof(camera) atIndex:1];
    [encoder setTexture:distance atIndex:0]; [encoder setTexture:mask atIndex:1];
    [encoder dispatchThreads:MTLSizeMake(camera.width,camera.height,1) threadsPerThreadgroup:MTLSizeMake(8,8,1)];
    [encoder endEncoding]; return YES;
}
@end
