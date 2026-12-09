#import "FilmRayShadowRenderer.h"
#import "../mac-shadow-mask/FilmShadowMask.h"
#include "../mac-film-mesh/CathedralScene.hpp"
#include "../mac-film-mesh/FilmCamera.hpp"
#include "../mac-film-mesh/OrchidPlanters.hpp"
#include "boo/bmesh.hpp"
#include "boo/btex.hpp"
#include "boo/m1_scene.hpp"
#include <algorithm>
#include <cmath>
#include <filesystem>
#include <string>
#include <vector>

namespace {
struct alignas(16) Vec4 { float x,y,z,w; };
struct Uniforms { float rows[28]; uint32_t materialOptions,padding[3]; };
static_assert(sizeof(Vec4)==16 && sizeof(Uniforms)==128);
NSError* failed(NSString* message) { return [NSError errorWithDomain:@"FilmRayShadow" code:1 userInfo:@{NSLocalizedDescriptionKey:message}]; }
void normalize(float* v) { const float n=std::sqrt(v[0]*v[0]+v[1]*v[1]+v[2]*v[2]); for(int i=0;i<3;++i) v[i]/=n; }
id<MTLTexture> material(id<MTLDevice> device,const std::filesystem::path& path,uint32_t dxgi,MTLPixelFormat format,NSError** error) {
    boo::Btex source; std::string why;
    if(!boo::loadBtex(path,source,&why) || source.dxgiFormat!=dxgi || source.arraySize<42) {
        if(error) *error=failed(@"Could not load original material texture"); return nil;
    }
    MTLTextureDescriptor* d=[MTLTextureDescriptor new]; d.textureType=MTLTextureType2DArray; d.pixelFormat=format;
    d.width=source.width; d.height=source.height; d.arrayLength=source.arraySize; d.mipmapLevelCount=source.mipCount;
    d.storageMode=MTLStorageModeShared; d.usage=MTLTextureUsageShaderRead;
    id<MTLTexture> texture=[device newTextureWithDescriptor:d];
    if(!texture) { if(error) *error=failed(@"Could not allocate original material texture"); return nil; }
    for(uint32_t slice=0;slice<source.arraySize;++slice) for(uint32_t mip=0;mip<source.mipCount;++mip) {
        const auto& sub=source.subresources[slice*source.mipCount+mip];
        [texture replaceRegion:MTLRegionMake2D(0,0,sub.width,sub.height) mipmapLevel:mip slice:slice
                    withBytes:source.payload.data()+sub.byteOffset bytesPerRow:sub.rowBytes bytesPerImage:sub.byteSize];
    }
    return texture;
}
}

@implementation FilmRayShadowRenderer {
    id<MTLDevice> _device;
    id<MTLRenderPipelineState> _split;
    id<MTLComputePipelineState> _merge;
    id<MTLDepthStencilState> _depthState;
    id<MTLSamplerState> _sampler;
    id<MTLBuffer> _orchidVertices,_orchidIndices,_cathedralVertices,_cathedralIndices;
    id<MTLTexture> _albedo,_normals,_ormt;
    NSUInteger _orchidIndexCount;
    std::vector<boo::BmeshSubmesh> _cathedralParts;
    FilmShadowMask* _shadow;
    id<MTLTexture> _ambient,_direct,_distance,_depth,_mask,_output;
}

- (instancetype)initWithDevice:(id<MTLDevice>)device queue:(id<MTLCommandQueue>)queue
                       library:(id<MTLLibrary>)library assetRoot:(NSURL*)assetRoot error:(NSError**)error {
    if(!(self=[super init])) return nil;
    if(!device.supportsRaytracing || !device.supportsBCTextureCompression) {
        if(error) *error=failed(@"Partial scene ray shadows require Metal ray tracing and BC textures"); return nil;
    }
    // The existing ray mask and split-light prepass use a single static hero
    // snapshot. Do not expose them once the raster hero has moving blades.
    float first[12],later[12];
    auto c0=macfilm::filmCamera(45LL*48000), c1=macfilm::filmCamera(61LL*48000);
    macfilm::heroOrchidTransform(10,45.f,c0.revealOpen01,first);
    macfilm::heroOrchidTransform(10,61.f,c1.revealOpen01,later);
    if (!std::equal(first,first+12,later)) {
        if(error) *error=failed(@"Animated orchid geometry needs an updated ray-shadow acceleration structure"); return nil;
    }
    _device=device; const std::filesystem::path base(assetRoot.fileSystemRepresentation);
    boo::Bmesh orchid,cathedral; std::string why;
    if(!boo::loadBmesh(base/"meshes/glass_orchid_hero.bmesh",orchid,&why) ||
       !boo::loadBmesh(base/"meshes/enamel_cathedral.bmesh",cathedral,&why)) {
        if(error) *error=failed([NSString stringWithUTF8String:why.c_str()]); return nil;
    }
    _orchidVertices=[device newBufferWithBytes:orchid.vertices.data() length:orchid.vertices.size()*sizeof(boo::BmeshVertex) options:MTLResourceStorageModeShared];
    _orchidIndices=[device newBufferWithBytes:orchid.indices.data() length:orchid.indices.size()*sizeof(uint32_t) options:MTLResourceStorageModeShared];
    _cathedralVertices=[device newBufferWithBytes:cathedral.vertices.data() length:cathedral.vertices.size()*sizeof(boo::BmeshVertex) options:MTLResourceStorageModeShared];
    _cathedralIndices=[device newBufferWithBytes:cathedral.indices.data() length:cathedral.indices.size()*sizeof(uint32_t) options:MTLResourceStorageModeShared];
    _orchidIndexCount=orchid.indices.size(); _cathedralParts=cathedral.submeshes;
    _albedo=material(device,base/"textures/pbr_albedo_alpha.btex",99,MTLPixelFormatBC7_RGBAUnorm_sRGB,error);
    _normals=material(device,base/"textures/pbr_normal.btex",83,MTLPixelFormatBC5_RGUnorm,error);
    _ormt=material(device,base/"textures/pbr_ormt.btex",98,MTLPixelFormatBC7_RGBAUnorm,error);
    if(!_orchidVertices || !_orchidIndices || !_cathedralVertices || !_cathedralIndices || !_albedo || !_normals || !_ormt) {
        if(error && !*error) *error=failed(@"Could not allocate partial shadow geometry or textures"); return nil;
    }
    MTLRenderPipelineDescriptor* pd=[MTLRenderPipelineDescriptor new];
    pd.vertexFunction=[library newFunctionWithName:@"filmMeshVertex"]; pd.fragmentFunction=[library newFunctionWithName:@"splitFilmLighting"];
    pd.colorAttachments[0].pixelFormat=MTLPixelFormatRGBA16Float; pd.colorAttachments[1].pixelFormat=MTLPixelFormatRGBA16Float;
    pd.colorAttachments[2].pixelFormat=MTLPixelFormatR32Float; pd.depthAttachmentPixelFormat=MTLPixelFormatDepth32Float;
    if(!pd.vertexFunction || !pd.fragmentFunction) { if(error) *error=failed(@"Split-light shader missing"); return nil; }
    _split=[device newRenderPipelineStateWithDescriptor:pd error:error];
    id<MTLFunction> merge=[library newFunctionWithName:@"mergeFilmRayShadow"];
    _merge=merge ? [device newComputePipelineStateWithFunction:merge error:error] : nil;
    MTLDepthStencilDescriptor* dd=[MTLDepthStencilDescriptor new]; dd.depthCompareFunction=MTLCompareFunctionLess; dd.depthWriteEnabled=YES;
    _depthState=[device newDepthStencilStateWithDescriptor:dd];
    MTLSamplerDescriptor* sd=[MTLSamplerDescriptor new]; sd.minFilter=MTLSamplerMinMagFilterLinear; sd.magFilter=MTLSamplerMinMagFilterLinear;
    sd.mipFilter=MTLSamplerMipFilterLinear; sd.sAddressMode=MTLSamplerAddressModeRepeat; sd.tAddressMode=MTLSamplerAddressModeRepeat;
    _sampler=[device newSamplerStateWithDescriptor:sd];
    if(!_split || !_merge || !_depthState || !_sampler) { if(error && !*error) *error=failed(@"Partial shadow pipelines unavailable"); return nil; }
    // Both assets have fixed visibility and transforms for 45 <= t < 82.
    std::vector<Vec4> world; std::vector<uint32_t> indices;
    world.reserve(orchid.vertices.size()+cathedral.vertices.size());
    float rows[12]; const float position[3]{0,5.85f,5.5f}; boo::writeModelTransform(rows,position,-.10f,0,0,1.05f);
    for(const auto& v:orchid.vertices) {
        const float* p=v.positionMaterial;
        world.push_back({rows[0]*p[0]+rows[1]*p[1]+rows[2]*p[2]+rows[3],rows[4]*p[0]+rows[5]*p[1]+rows[6]*p[2]+rows[7],rows[8]*p[0]+rows[9]*p[1]+rows[10]*p[2]+rows[11],0});
    }
    const uint32_t baseVertex=static_cast<uint32_t>(world.size());
    for(const auto& v:cathedral.vertices) world.push_back({v.positionMaterial[0],v.positionMaterial[1],v.positionMaterial[2],0});
    indices=orchid.indices;
    for(const auto& part:cathedral.submeshes) {
        const bool active=macfilm::cathedralPartActive(part.part,45.f);
        if(active!=macfilm::cathedralPartActive(part.part,61.f) || active!=macfilm::cathedralPartActive(part.part,81.999f) ||
           (active && (macfilm::cathedralPartY(part.part,45.f)!=0.f || macfilm::cathedralPartY(part.part,61.f)!=0.f || macfilm::cathedralPartY(part.part,81.999f)!=0.f))) {
            if(error) *error=failed(@"Cathedral geometry is no longer static throughout the partial shadow interval"); return nil;
        }
        if(!active) continue;
        for(uint32_t i=0;i<part.indexCount;++i) indices.push_back(baseVertex+cathedral.indices[part.firstIndex+i]);
    }
    id<MTLBuffer> positions=[device newBufferWithBytes:world.data() length:world.size()*sizeof(Vec4) options:MTLResourceStorageModeShared];
    id<MTLBuffer> indexBuffer=[device newBufferWithBytes:indices.data() length:indices.size()*sizeof(uint32_t) options:MTLResourceStorageModeShared];
    if(!positions || !indexBuffer) { if(error) *error=failed(@"Could not allocate ray-shadow geometry"); return nil; }
    _shadow=[[FilmShadowMask alloc] initWithDevice:device queue:queue library:library vertices:positions vertexStride:sizeof(Vec4)
                                           indices:indexBuffer triangleCount:indices.size()/3 error:error];
    if(!_shadow) return nil;
    return self;
}

- (BOOL)supportsSeconds:(float)seconds { return std::isfinite(seconds) && seconds>=45.f && seconds<82.f; }

- (BOOL)allocateWidth:(NSUInteger)width height:(NSUInteger)height error:(NSError**)error {
    if(_output && _output.width==width && _output.height==height) return YES;
    auto make=[&](MTLPixelFormat format,MTLTextureUsage usage)->id<MTLTexture> {
        MTLTextureDescriptor* d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:width height:height mipmapped:NO];
        d.storageMode=MTLStorageModePrivate; d.usage=usage; return [_device newTextureWithDescriptor:d];
    };
    _ambient=make(MTLPixelFormatRGBA16Float,MTLTextureUsageRenderTarget|MTLTextureUsageShaderRead);
    _direct=make(MTLPixelFormatRGBA16Float,MTLTextureUsageRenderTarget|MTLTextureUsageShaderRead);
    _distance=make(MTLPixelFormatR32Float,MTLTextureUsageRenderTarget|MTLTextureUsageShaderRead);
    _depth=make(MTLPixelFormatDepth32Float,MTLTextureUsageRenderTarget);
    _mask=make(MTLPixelFormatR32Float,MTLTextureUsageShaderWrite|MTLTextureUsageShaderRead);
    _output=make(MTLPixelFormatRGBA16Float,MTLTextureUsageShaderWrite|MTLTextureUsageShaderRead);
    if(!_ambient || !_direct || !_distance || !_depth || !_mask || !_output) {
        _output=nil; if(error) *error=failed(@"Could not allocate partial shadow render targets"); return NO;
    }
    return YES;
}

- (id<MTLTexture>)encode:(id<MTLCommandBuffer>)command sceneHDR:(id<MTLTexture>)sceneHDR
           sceneDistance:(id<MTLTexture>)sceneDistance seconds:(float)seconds error:(NSError**)error {
    if(![self supportsSeconds:seconds]) return sceneHDR;
    if(sceneHDR.pixelFormat!=MTLPixelFormatRGBA16Float || sceneDistance.pixelFormat!=MTLPixelFormatR32Float ||
       sceneHDR.width!=sceneDistance.width || sceneHDR.height!=sceneDistance.height ||
       !(sceneHDR.usage&MTLTextureUsageShaderRead) || !(sceneDistance.usage&MTLTextureUsageShaderRead)) {
        if(error) *error=failed(@"Partial shadow scene inputs have incompatible format or size"); return nil;
    }
    const NSUInteger width=sceneHDR.width,height=sceneHDR.height;
    if(![self allocateWidth:width height:height error:error]) return nil;
    const auto camera=macfilm::filmCamera(static_cast<int64_t>(seconds*48000));
    const float eye[3]{camera.eye[0],camera.eye[1],camera.eye[2]};
    float f[3]{camera.target[0]-eye[0],camera.target[1]-eye[1],camera.target[2]-eye[2]}; normalize(f);
    float r[3]{camera.up[1]*f[2]-camera.up[2]*f[1],camera.up[2]*f[0]-camera.up[0]*f[2],camera.up[0]*f[1]-camera.up[1]*f[0]}; normalize(r);
    const float u[3]{f[1]*r[2]-f[2]*r[1],f[2]*r[0]-f[0]*r[2],f[0]*r[1]-f[1]*r[0]};
    float l[3]{.35f,.8f,-.4f}; normalize(l);
    Uniforms uniforms{}; uniforms.materialOptions=7;
    for(int i=0;i<3;++i) { uniforms.rows[12+i]=eye[i]; uniforms.rows[16+i]=r[i]; uniforms.rows[20+i]=u[i]; uniforms.rows[24+i]=f[i]; }
    uniforms.rows[15]=camera.fovYRadians; uniforms.rows[19]=float(width)/height;
    MTLRenderPassDescriptor* pass=[MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture=_ambient; pass.colorAttachments[0].loadAction=MTLLoadActionClear; pass.colorAttachments[0].storeAction=MTLStoreActionStore;
    pass.colorAttachments[1].texture=_direct; pass.colorAttachments[1].loadAction=MTLLoadActionClear; pass.colorAttachments[1].storeAction=MTLStoreActionStore;
    pass.colorAttachments[0].clearColor=MTLClearColorMake(0,0,0,0); pass.colorAttachments[1].clearColor=MTLClearColorMake(0,0,0,0);
    pass.colorAttachments[2].texture=_distance; pass.colorAttachments[2].loadAction=MTLLoadActionClear; pass.colorAttachments[2].storeAction=MTLStoreActionStore;
    pass.colorAttachments[2].clearColor=MTLClearColorMake(1000,0,0,0);
    pass.depthAttachment.texture=_depth; pass.depthAttachment.loadAction=MTLLoadActionClear; pass.depthAttachment.clearDepth=1;
    id<MTLRenderCommandEncoder> g=[command renderCommandEncoderWithDescriptor:pass];
    if(!g) { if(error) *error=failed(@"Could not create partial shadow prepass"); return nil; }
    [g setRenderPipelineState:_split]; [g setDepthStencilState:_depthState]; [g setCullMode:MTLCullModeNone];
    [g setFragmentTexture:_albedo atIndex:0]; [g setFragmentTexture:sceneDistance atIndex:1]; [g setFragmentTexture:_normals atIndex:2]; [g setFragmentTexture:_ormt atIndex:3]; [g setFragmentSamplerState:_sampler atIndex:0];
    const float orchidPos[3]{0,5.85f,5.5f}; boo::writeModelTransform(uniforms.rows,orchidPos,-.10f,0,0,1.05f);
    [g setVertexBuffer:_orchidVertices offset:0 atIndex:0]; [g setVertexBytes:&uniforms length:sizeof(uniforms) atIndex:1]; [g setFragmentBytes:&uniforms length:sizeof(uniforms) atIndex:1];
    [g drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:_orchidIndexCount indexType:MTLIndexTypeUInt32 indexBuffer:_orchidIndices indexBufferOffset:0];
    [g setVertexBuffer:_cathedralVertices offset:0 atIndex:0];
    for(const auto& part:_cathedralParts) if(macfilm::cathedralPartActive(part.part,seconds)) {
        const float origin[3]{0,0,0}; boo::writeModelTransform(uniforms.rows,origin,0,0,0,1);
        [g setVertexBytes:&uniforms length:sizeof(uniforms) atIndex:1]; [g setFragmentBytes:&uniforms length:sizeof(uniforms) atIndex:1];
        [g drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:part.indexCount indexType:MTLIndexTypeUInt32 indexBuffer:_cathedralIndices indexBufferOffset:part.firstIndex*sizeof(uint32_t)];
    }
    [g endEncoding];
    FilmShadowCamera sc{};
    sc.eyeFov={eye[0],eye[1],eye[2],camera.fovYRadians}; sc.rightAspect={r[0],r[1],r[2],float(width)/height};
    sc.up={u[0],u[1],u[2],0}; sc.forward={f[0],f[1],f[2],0}; sc.lightBias={l[0],l[1],l[2],.005f};
    sc.width=(uint32_t)width; sc.height=(uint32_t)height; sc.farDistance=999.f;
    if(![_shadow encode:command distance:_distance mask:_mask camera:sc error:error]) return nil;
    id<MTLComputeCommandEncoder> merge=[command computeCommandEncoder];
    if(!merge) { if(error) *error=failed(@"Could not create partial shadow composite"); return nil; }
    [merge setComputePipelineState:_merge]; [merge setTexture:sceneHDR atIndex:0]; [merge setTexture:_ambient atIndex:1];
    [merge setTexture:_direct atIndex:2]; [merge setTexture:_mask atIndex:3]; [merge setTexture:_output atIndex:4];
    [merge dispatchThreads:MTLSizeMake(width,height,1) threadsPerThreadgroup:MTLSizeMake(8,8,1)]; [merge endEncoding];
    return _output;
}
@end
