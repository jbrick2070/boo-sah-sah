#include "../mac-film-shared-camera/CameraInterop.hpp"
#include <optional>
#import "FilmParticleRenderer.h"
#include "ParticleTimeline.hpp"
#include <string>
namespace { NSError* fail(NSString* message) { return [NSError errorWithDomain:@"FilmParticleRenderer" code:1 userInfo:@{NSLocalizedDescriptionKey:message}]; } }
@implementation FilmParticleRenderer {
    boo::CueSheet _cues;
    id<MTLComputePipelineState> _compute;
    id<MTLRenderPipelineState> _draw;
    id<MTLBuffer> _particles;
    NSUInteger _lastParticleCount;
}
- (instancetype)initWithDevice:(id<MTLDevice>)device library:(id<MTLLibrary>)library cueSheet:(NSURL*)cueSheet error:(NSError**)error {
    if (!(self=[super init])) return nil;
    boo::ValidationReport report;
    if (!boo::loadCueSheetFromFile(cueSheet.fileSystemRepresentation,_cues,report) || !boo::validateCueSheet(_cues,true).valid) {
        if (error) *error=fail(@"Invalid original full-film cue sheet"); return nil;
    }
    id<MTLFunction> compute=[library newFunctionWithName:@"authoredParticles"];
    id<MTLFunction> vertex=[library newFunctionWithName:@"filmParticleVertex"], fragment=[library newFunctionWithName:@"filmParticleFragment"];
    if (!compute || !vertex || !fragment) { if(error)*error=fail(@"Film particle shader functions are missing");return nil; }
    _compute=[device newComputePipelineStateWithFunction:compute error:error];
    MTLRenderPipelineDescriptor* pd=[MTLRenderPipelineDescriptor new]; pd.vertexFunction=vertex;pd.fragmentFunction=fragment;
    auto color=pd.colorAttachments[0]; color.pixelFormat=MTLPixelFormatRGBA16Float;color.blendingEnabled=YES;
    color.sourceRGBBlendFactor=MTLBlendFactorOne;color.destinationRGBBlendFactor=MTLBlendFactorOne;color.rgbBlendOperation=MTLBlendOperationAdd;
    color.sourceAlphaBlendFactor=MTLBlendFactorOne;color.destinationAlphaBlendFactor=MTLBlendFactorZero;color.alphaBlendOperation=MTLBlendOperationAdd;
    _draw=[device newRenderPipelineStateWithDescriptor:pd error:error];
    _particles=[device newBufferWithLength:262144u*32u options:MTLResourceStorageModePrivate];
    if (!_compute || !_draw || !_particles) { if(error && !*error)*error=fail(@"Could not allocate particle resources"); return nil; }
    return self;
}
- (NSUInteger)lastParticleCount { return _lastParticleCount; }
- (FilmParticleEncodeResult)encode:(id<MTLCommandBuffer>)command hdr:(id<MTLTexture>)hdr distance:(id<MTLTexture>)distance sample:(int64_t)sample {
    return [self encode:command hdr:hdr distance:distance sample:sample sharedCamera:nil];
}
- (FilmParticleEncodeResult)encode:(id<MTLCommandBuffer>)command hdr:(id<MTLTexture>)hdr distance:(id<MTLTexture>)distance sample:(int64_t)sample sharedCamera:(const FilmSharedCameraSnapshot*)snapshot {
    if(snapshot && (snapshot->frame!=uint64_t(sample) || !hdr || snapshot->width!=hdr.width || snapshot->height!=hdr.height)) return FilmParticleEncodeFailed;
    _lastParticleCount=0;
    if (!hdr || !distance || hdr.pixelFormat!=MTLPixelFormatRGBA16Float || distance.pixelFormat!=MTLPixelFormatR32Float ||
        hdr.width!=distance.width || hdr.height!=distance.height ||
        !(hdr.usage&MTLTextureUsageRenderTarget) || !(distance.usage&MTLTextureUsageShaderRead)) return FilmParticleEncodeFailed;
    const auto shared=snapshot?std::optional<boo::M1CameraState>(macfilm::shared::camera(*snapshot)):std::nullopt;
    const auto frame=macfilm::particles::evaluate(_cues,sample,(uint32_t)hdr.width,(uint32_t)hdr.height,snapshot?snapshot->effectsDetail:1,100000,snapshot?snapshot->midnight:false,shared?&*shared:nullptr);
    if (!frame.drawable) return FilmParticleEncodeSkipped;
    id<MTLComputeCommandEncoder> compute=[command computeCommandEncoder]; if(!compute) return FilmParticleEncodeFailed;
    [compute setComputePipelineState:_compute]; [compute setBuffer:_particles offset:0 atIndex:0];
    [compute setBytes:&frame.sim length:sizeof(frame.sim) atIndex:1];
    [compute dispatchThreads:MTLSizeMake(frame.sim.count,1,1) threadsPerThreadgroup:MTLSizeMake(64,1,1)]; [compute endEncoding];
    MTLRenderPassDescriptor* pass=[MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture=hdr;pass.colorAttachments[0].loadAction=MTLLoadActionLoad;pass.colorAttachments[0].storeAction=MTLStoreActionStore;
    id<MTLRenderCommandEncoder> draw=[command renderCommandEncoderWithDescriptor:pass];if(!draw)return FilmParticleEncodeFailed;
    [draw setRenderPipelineState:_draw];[draw setCullMode:MTLCullModeNone];
    [draw setVertexBuffer:_particles offset:0 atIndex:0];[draw setVertexBytes:&frame.scene length:sizeof(frame.scene) atIndex:1];
    [draw setFragmentBytes:&frame.scene length:sizeof(frame.scene) atIndex:1];[draw setFragmentTexture:distance atIndex:0];
    [draw drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6 instanceCount:frame.sim.count];[draw endEncoding];
    _lastParticleCount=frame.sim.count;return FilmParticleEncodeDrawn;
}
@end
