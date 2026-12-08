#import "FilmPathIrradiance.h"
#import <simd/simd.h>
#include "../mac-film-mesh/FilmCamera.hpp"
#include "boo/bmesh.hpp"
#include "boo/btex.hpp"
#include <algorithm>
#include <array>
#include <cmath>
#include <filesystem>
#include <string>
#include <vector>

namespace {
struct alignas(16) Vec4 { float x,y,z,w; };
struct Params { vector_float4 eyeFov,rightAspect,up,forward; uint32_t width,height,temporalFrames,pathsPerFrame,frameOffset,sourceMode; };
NSError* fail(NSString* message) { return [NSError errorWithDomain:@"FilmPathIrradiance" code:1 userInfo:@{NSLocalizedDescriptionKey:message}]; }
id<MTLTexture> texture(id<MTLDevice> device,const std::filesystem::path& path,uint32_t dxgi,MTLPixelFormat format,uint32_t slices,NSError** error) {
    boo::Btex b; std::string why;
    if(!boo::loadBtex(path,b,&why) || b.proceduralFallback || b.dxgiFormat!=dxgi || b.arraySize<slices || b.mipCount<9) {
        if(error) *error=fail(@"Original path texture missing or incompatible"); return nil;
    }
    MTLTextureDescriptor* d=[MTLTextureDescriptor new]; d.textureType=MTLTextureType2DArray; d.pixelFormat=format;
    d.width=b.width; d.height=b.height; d.arrayLength=b.arraySize; d.mipmapLevelCount=b.mipCount;
    d.storageMode=MTLStorageModeShared; d.usage=MTLTextureUsageShaderRead;
    id<MTLTexture> result=[device newTextureWithDescriptor:d];
    if(!result) { if(error) *error=fail(@"Path texture allocation failed"); return nil; }
    for(uint32_t slice=0;slice<b.arraySize;++slice) for(uint32_t mip=0;mip<b.mipCount;++mip) {
        const auto& s=b.subresources[slice*b.mipCount+mip];
        [result replaceRegion:MTLRegionMake2D(0,0,s.width,s.height) mipmapLevel:mip slice:slice
                    withBytes:b.payload.data()+s.byteOffset bytesPerRow:s.rowBytes bytesPerImage:s.byteSize];
    }
    return result;
}
Params params(NSUInteger width,NSUInteger height,uint32_t frame) {
    auto camera=macfilm::filmCamera(48*48000); vector_float3 eye={camera.eye[0],camera.eye[1],camera.eye[2]};
    vector_float3 target={camera.target[0],camera.target[1],camera.target[2]}, up={camera.up[0],camera.up[1],camera.up[2]};
    auto f=simd_normalize(target-eye),r=simd_normalize(simd_cross(up,f)),u=simd_cross(f,r);
    Params p{}; p.eyeFov={eye.x,eye.y,eye.z,camera.fovYRadians}; p.rightAspect={r.x,r.y,r.z,float(width)/height};
    p.up={u.x,u.y,u.z,0}; p.forward={f.x,f.y,f.z,0};
    p.width=(uint32_t)width; p.height=(uint32_t)height; p.temporalFrames=1; p.pathsPerFrame=1; p.frameOffset=frame; p.sourceMode=1; return p;
}
}
@implementation FilmPathIrradiance {
    id<MTLDevice> _device; id<MTLComputePipelineState> _pipeline,_testDepth;
    id<MTLAccelerationStructure> _scene; id<MTLBuffer> _vertices,_indices,_uvs,_materials;
    id<MTLTexture> _albedo,_ormt,_environment,_output; id<MTLSamplerState> _materialSampler,_environmentSampler;
}
- (instancetype)initWithDevice:(id<MTLDevice>)device queue:(id<MTLCommandQueue>)queue library:(id<MTLLibrary>)library assetRoot:(NSURL*)root error:(NSError**)error {
    if(!(self=[super init])) return nil;
    if(!device.supportsRaytracing || !device.supportsBCTextureCompression || !queue || !library) {
        if(error) *error=fail(@"Diffuse path requires Metal ray tracing and BC textures"); return nil;
    }
    _device=device; auto base=std::filesystem::path(root.fileSystemRepresentation); boo::Bmesh orchid,cathedral; std::string why;
    if(!boo::loadBmesh(base/"meshes/glass_orchid_hero.bmesh",orchid,&why) || !boo::loadBmesh(base/"meshes/enamel_cathedral.bmesh",cathedral,&why)) {
        if(error) *error=fail([NSString stringWithUTF8String:why.c_str()]); return nil;
    }
    std::vector<Vec4> world; std::vector<std::array<float,2>> uv; std::vector<uint32_t> indices,materials;
    auto append=[&](const boo::Bmesh& mesh,const float* rows,bool cathedralOnly) {
        uint32_t start=(uint32_t)world.size();
        for(const auto& v:mesh.vertices) {
            const float* p=v.positionMaterial; world.push_back({rows[0]*p[0]+rows[1]*p[1]+rows[2]*p[2]+rows[3],rows[4]*p[0]+rows[5]*p[1]+rows[6]*p[2]+rows[7],rows[8]*p[0]+rows[9]*p[1]+rows[10]*p[2]+rows[11],0});
            uv.push_back({v.uvThicknessRoughness[0],v.uvThicknessRoughness[1]});
        }
        for(const auto& sub:mesh.submeshes) if(!cathedralOnly || (sub.part>=200u && sub.part<=215u))
            for(uint32_t i=0;i<sub.indexCount;++i) { indices.push_back(start+mesh.indices[sub.firstIndex+i]); if(i%3==0) materials.push_back(sub.material); }
    };
    float transform[12]; const float position[]{0.f,5.85f,5.5f}; boo::writeModelTransform(transform,position,-.1f,0,0,1.05f);
    append(orchid,transform,false); const float identity[]{1.f,0.f,0.f,0.f,0.f,1.f,0.f,0.f,0.f,0.f,1.f,0.f}; append(cathedral,identity,true);
    auto buffer=[&](const void* ptr,size_t n)->id<MTLBuffer> { return [device newBufferWithBytes:ptr length:n options:MTLResourceStorageModeShared]; };
    _vertices=buffer(world.data(),world.size()*sizeof(Vec4)); _indices=buffer(indices.data(),indices.size()*sizeof(uint32_t));
    _uvs=buffer(uv.data(),uv.size()*sizeof(uv[0])); _materials=buffer(materials.data(),materials.size()*sizeof(uint32_t));
    if(!_vertices || !_indices || !_uvs || !_materials) { if(error) *error=fail(@"Path geometry allocation failed"); return nil; }
    MTLAccelerationStructureTriangleGeometryDescriptor* tri=[MTLAccelerationStructureTriangleGeometryDescriptor descriptor];
    tri.vertexBuffer=_vertices; tri.vertexStride=sizeof(Vec4); tri.indexBuffer=_indices; tri.indexType=MTLIndexTypeUInt32; tri.triangleCount=indices.size()/3;
    MTLPrimitiveAccelerationStructureDescriptor* desc=[MTLPrimitiveAccelerationStructureDescriptor descriptor]; desc.geometryDescriptors=@[tri];
    auto size=[device accelerationStructureSizesWithDescriptor:desc]; _scene=[device newAccelerationStructureWithSize:size.accelerationStructureSize];
    id<MTLBuffer> scratch=[device newBufferWithLength:size.buildScratchBufferSize options:MTLResourceStorageModePrivate];
    id<MTLCommandBuffer> command=[queue commandBuffer]; id<MTLAccelerationStructureCommandEncoder> encoder=[command accelerationStructureCommandEncoder];
    if(!_scene || !scratch || !command || !encoder) { if(error) *error=fail(@"Path acceleration structure unavailable"); return nil; }
    [encoder buildAccelerationStructure:_scene descriptor:desc scratchBuffer:scratch scratchBufferOffset:0]; [encoder endEncoding]; [command commit]; [command waitUntilCompleted];
    if(command.status!=MTLCommandBufferStatusCompleted) { if(error) *error=fail(@"Path acceleration structure build failed"); return nil; }
    _albedo=texture(device,base/"textures/pbr_albedo_alpha.btex",99,MTLPixelFormatBC7_RGBAUnorm_sRGB,42,error);
    _ormt=texture(device,base/"textures/pbr_ormt.btex",98,MTLPixelFormatBC7_RGBAUnorm,42,error);
    _environment=texture(device,base/"textures/pbr_ibl_env.btex",10,MTLPixelFormatRGBA16Float,3,error);
    if(!_albedo || !_ormt || !_environment) return nil;
    auto function=[library newFunctionWithName:@"filmPathIrradiance"];
    _pipeline=function?[device newComputePipelineStateWithFunction:function error:error]:nil;
    if(!_pipeline) { if(error && !*error) *error=fail(@"Diffuse path shader missing"); return nil; }
    function=[library newFunctionWithName:@"filmPathTestDepth"];
    _testDepth=function?[device newComputePipelineStateWithFunction:function error:nil]:nil;
    MTLSamplerDescriptor* s=[MTLSamplerDescriptor new]; s.minFilter=MTLSamplerMinMagFilterLinear; s.magFilter=MTLSamplerMinMagFilterLinear;
    s.mipFilter=MTLSamplerMipFilterLinear; s.sAddressMode=MTLSamplerAddressModeRepeat; s.tAddressMode=MTLSamplerAddressModeRepeat;
    _materialSampler=[device newSamplerStateWithDescriptor:s]; s.tAddressMode=MTLSamplerAddressModeClampToEdge; _environmentSampler=[device newSamplerStateWithDescriptor:s];
    if(!_materialSampler || !_environmentSampler) { if(error) *error=fail(@"Path sampler unavailable"); return nil; }
    return self;
}
- (BOOL)supportsSeconds:(float)seconds { return std::isfinite(seconds) && std::abs(seconds-48.f)<.0001f; }
- (id<MTLTexture>)encode:(id<MTLCommandBuffer>)command dimensionsFrom:(id<MTLTexture>)hdr sceneDistance:(id<MTLTexture>)distance seconds:(float)seconds frame:(uint32_t)frame error:(NSError**)error {
    if(![self supportsSeconds:seconds]) return nil;
    if(!command || !hdr || !distance || hdr.pixelFormat!=MTLPixelFormatRGBA16Float || distance.pixelFormat!=MTLPixelFormatR32Float ||
       hdr.width!=distance.width || hdr.height!=distance.height || !(hdr.usage&MTLTextureUsageShaderRead) || !(distance.usage&MTLTextureUsageShaderRead)) {
        if(error) *error=fail(@"Diffuse path input textures are incompatible"); return nil;
    }
    if(!_output || _output.width!=hdr.width || _output.height!=hdr.height) {
        MTLTextureDescriptor* d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float width:hdr.width height:hdr.height mipmapped:NO];
        d.usage=MTLTextureUsageShaderRead|MTLTextureUsageShaderWrite; d.storageMode=MTLStorageModePrivate; _output=[_device newTextureWithDescriptor:d];
    }
    if(!_output || hdr==_output) { if(error) *error=fail(@"Diffuse path output unavailable or aliases input"); return nil; }
    Params p=params(hdr.width,hdr.height,frame); auto e=[command computeCommandEncoder];
    if(!e) { if(error) *error=fail(@"Diffuse path encoder unavailable"); return nil; }
    [e setComputePipelineState:_pipeline]; [e setAccelerationStructure:_scene atBufferIndex:0];
    [e setBuffer:_vertices offset:0 atIndex:1]; [e setBuffer:_indices offset:0 atIndex:2]; [e setBytes:&p length:sizeof(p) atIndex:5];
    [e setBuffer:_uvs offset:0 atIndex:6]; [e setBuffer:_materials offset:0 atIndex:7];
    [e setTexture:_albedo atIndex:0]; [e setTexture:_ormt atIndex:1]; [e setTexture:_environment atIndex:2];
    [e setTexture:hdr atIndex:3]; [e setTexture:distance atIndex:4]; [e setTexture:_output atIndex:5];
    [e setSamplerState:_materialSampler atIndex:0]; [e setSamplerState:_environmentSampler atIndex:1];
    [e dispatchThreads:MTLSizeMake(hdr.width,hdr.height,1) threadsPerThreadgroup:MTLSizeMake(8,8,1)]; [e endEncoding]; return _output;
}
- (BOOL)encodeTestDepth:(id<MTLCommandBuffer>)command texture:(id<MTLTexture>)depth error:(NSError**)error {
    if(!_testDepth || !command || depth.pixelFormat!=MTLPixelFormatR32Float || !(depth.usage&MTLTextureUsageShaderWrite)) {
        if(error) *error=fail(@"Verification depth fixture unavailable"); return NO;
    }
    Params p=params(depth.width,depth.height,0); auto e=[command computeCommandEncoder];
    if(!e) { if(error) *error=fail(@"Verification encoder unavailable"); return NO; }
    [e setComputePipelineState:_testDepth]; [e setAccelerationStructure:_scene atBufferIndex:0]; [e setBytes:&p length:sizeof(p) atIndex:1];
    [e setTexture:depth atIndex:0]; [e dispatchThreads:MTLSizeMake(depth.width,depth.height,1) threadsPerThreadgroup:MTLSizeMake(8,8,1)]; [e endEncoding]; return YES;
}
@end
