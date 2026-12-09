#include "../mac-film-shared-camera/CameraInterop.hpp"
#include <optional>
#import "RotorWashRenderer.h"
#include "RotorWash.hpp"
#include "../mac-film-particles/ParticleTimeline.hpp"
namespace { NSError* errorFor(NSString* reason){return [NSError errorWithDomain:@"RotorWashRenderer" code:1 userInfo:@{NSLocalizedDescriptionKey:reason}];} }
@implementation RotorWashRenderer {
    boo::CueSheet _cues;
    id<MTLComputePipelineState> _compute;
    id<MTLRenderPipelineState> _draw;
    id<MTLBuffer> _particles;
}
- (instancetype)initWithDevice:(id<MTLDevice>)device library:(id<MTLLibrary>)library cueSheet:(NSURL*)cueSheet error:(NSError**)error {
    if(!(self=[super init]))return nil;
    boo::ValidationReport report;
    if(!boo::loadCueSheetFromFile(cueSheet.fileSystemRepresentation,_cues,report)||!boo::validateCueSheet(_cues,true).valid){
        if(error)*error=errorFor(@"Invalid original film cue sheet");return nil;
    }
    auto cs=[library newFunctionWithName:@"authoredParticles"],vs=[library newFunctionWithName:@"filmRotorWashVertex"],ps=[library newFunctionWithName:@"filmParticleFragment"];
    if(!cs||!vs||!ps){if(error)*error=errorFor(@"Rotor wash shader functions missing");return nil;}
    _compute=[device newComputePipelineStateWithFunction:cs error:error];
    MTLRenderPipelineDescriptor* pd=[MTLRenderPipelineDescriptor new];pd.vertexFunction=vs;pd.fragmentFunction=ps;
    auto c=pd.colorAttachments[0];c.pixelFormat=MTLPixelFormatRGBA16Float;c.blendingEnabled=YES;
    c.sourceRGBBlendFactor=MTLBlendFactorOne;c.destinationRGBBlendFactor=MTLBlendFactorOne;c.rgbBlendOperation=MTLBlendOperationAdd;
    c.sourceAlphaBlendFactor=MTLBlendFactorOne;c.destinationAlphaBlendFactor=MTLBlendFactorZero;c.alphaBlendOperation=MTLBlendOperationAdd;
    _draw=[device newRenderPipelineStateWithDescriptor:pd error:error];
    _particles=[device newBufferWithLength:65536u*32u options:MTLResourceStorageModePrivate];
    if(!_compute||!_draw||!_particles){if(error && !*error)*error=errorFor(@"Could not allocate rotor wash resources");return nil;}
    return self;
}
- (RotorWashEncodeResult)encode:(id<MTLCommandBuffer>)command hdr:(id<MTLTexture>)hdr distance:(id<MTLTexture>)distance sample:(int64_t)sample {
    return [self encode:command hdr:hdr distance:distance sample:sample sharedCamera:nil];
}
- (RotorWashEncodeResult)encode:(id<MTLCommandBuffer>)command hdr:(id<MTLTexture>)hdr distance:(id<MTLTexture>)distance sample:(int64_t)sample sharedCamera:(const FilmSharedCameraSnapshot*)snapshot {
    if(snapshot && (snapshot->frame!=uint64_t(sample) || !hdr || snapshot->width!=hdr.width || snapshot->height!=hdr.height)) return RotorWashEncodeFailed;
    if(!hdr||!distance||hdr.pixelFormat!=MTLPixelFormatRGBA16Float||distance.pixelFormat!=MTLPixelFormatR32Float||
       hdr.width!=distance.width||hdr.height!=distance.height||!(hdr.usage&MTLTextureUsageRenderTarget)||!(distance.usage&MTLTextureUsageShaderRead))return RotorWashEncodeFailed;
    const auto wash=snapshot?macfilm::rotor::evaluate(sample,_cues.sampleRate,snapshot->motionScale,snapshot->audioLow,snapshot->reducedFlash):macfilm::rotor::evaluate(sample,_cues.sampleRate);
    if(wash.axisMotion[3]<=0)return RotorWashEncodeSkipped;
    const auto shared=snapshot?std::optional<boo::M1CameraState>(macfilm::shared::camera(*snapshot)):std::nullopt;
    const auto frame=macfilm::particles::evaluate(_cues,sample,(uint32_t)hdr.width,(uint32_t)hdr.height,snapshot?snapshot->effectsDetail:1,100000,snapshot?snapshot->midnight:false,shared?&*shared:nullptr);
    id<MTLComputeCommandEncoder> compute=[command computeCommandEncoder];if(!compute)return RotorWashEncodeFailed;
    [compute setComputePipelineState:_compute];[compute setBuffer:_particles offset:0 atIndex:0];[compute setBytes:&frame.sim length:sizeof(frame.sim) atIndex:1];
    [compute dispatchThreads:MTLSizeMake(frame.sim.count,1,1) threadsPerThreadgroup:MTLSizeMake(64,1,1)];[compute endEncoding];
    MTLRenderPassDescriptor* pass=[MTLRenderPassDescriptor renderPassDescriptor];pass.colorAttachments[0].texture=hdr;
    pass.colorAttachments[0].loadAction=MTLLoadActionLoad;pass.colorAttachments[0].storeAction=MTLStoreActionStore;
    id<MTLRenderCommandEncoder> draw=[command renderCommandEncoderWithDescriptor:pass];if(!draw)return RotorWashEncodeFailed;
    [draw setRenderPipelineState:_draw];[draw setCullMode:MTLCullModeNone];[draw setVertexBuffer:_particles offset:0 atIndex:0];
    [draw setVertexBytes:&frame.scene length:sizeof(frame.scene) atIndex:1];[draw setVertexBytes:&wash length:sizeof(wash) atIndex:2];
    [draw setFragmentBytes:&frame.scene length:sizeof(frame.scene) atIndex:1];[draw setFragmentTexture:distance atIndex:0];
    [draw drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6 instanceCount:1440];[draw endEncoding];
    return RotorWashEncodeDrawn;
}
@end
