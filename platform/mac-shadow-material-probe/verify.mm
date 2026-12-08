#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import "../mac-shadow-mask/FilmShadowMask.h"
#import "../mac-film-mesh/FilmMeshRenderer.h"
#include "../mac-film-mesh/CathedralScene.hpp"
#include "../mac-film-mesh/FilmCamera.hpp"
#include "boo/bmesh.hpp"
#include "boo/btex.hpp"
#include "boo/m1_scene.hpp"
#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <filesystem>
#include <stdexcept>
#include <string>
#include <vector>

namespace boo { void startupReading(const std::filesystem::path&) {} void startupAssetLoaded(const std::filesystem::path&) {} }
namespace {
constexpr uint32_t width=320,height=180;
struct Vec3 { float x,y,z; };
struct alignas(16) Vec4 { float x,y,z,w; };
struct Uniforms { float rows[28]; uint32_t materialOptions,padding[3]; };
static_assert(sizeof(Vec4)==16 && sizeof(Uniforms)==128);
Vec3 operator+(Vec3 a,Vec3 b) { return {a.x+b.x,a.y+b.y,a.z+b.z}; }
Vec3 operator-(Vec3 a,Vec3 b) { return {a.x-b.x,a.y-b.y,a.z-b.z}; }
Vec3 operator*(Vec3 a,float s) { return {a.x*s,a.y*s,a.z*s}; }
float dot(Vec3 a,Vec3 b) { return a.x*b.x+a.y*b.y+a.z*b.z; }
Vec3 cross(Vec3 a,Vec3 b) { return {a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x}; }
Vec3 norm(Vec3 a) { return a*(1.f/std::sqrt(dot(a,a))); }
void require(bool ok,const char* why) { if(!ok) throw std::runtime_error(why); }

// Independent scalar ray-triangle reference for the animated scene snapshot.
float cpuClosest(Vec3 origin,Vec3 direction,const std::vector<Vec4>& vertices,const std::vector<uint32_t>& indices) {
    float nearest=10000.f;
    for(size_t i=0;i<indices.size();i+=3) {
        const auto av=vertices[indices[i]],bv=vertices[indices[i+1]],cv=vertices[indices[i+2]];
        const Vec3 a{av.x,av.y,av.z},b{bv.x,bv.y,bv.z},c{cv.x,cv.y,cv.z};
        const Vec3 e1=b-a,e2=c-a,p=cross(direction,e2); const float det=dot(e1,p);
        if(std::abs(det)<1e-9f) continue;
        const float inverse=1.f/det; const Vec3 t=origin-a; const float u=dot(t,p)*inverse;
        if(u<0.f || u>1.f) continue;
        const Vec3 q=cross(t,e1); const float v=dot(direction,q)*inverse;
        if(v<0.f || u+v>1.f) continue;
        const float distance=dot(e2,q)*inverse;
        if(distance>=.001f && distance<nearest) nearest=distance;
    }
    return nearest;
}

id<MTLTexture> materialTexture(id<MTLDevice> device,const std::filesystem::path& path,
                               uint32_t expected,MTLPixelFormat format) {
    boo::Btex source; std::string why;
    if(!boo::loadBtex(path,source,&why)) throw std::runtime_error(why);
    require(source.dxgiFormat==expected && source.arraySize>=42,"Unexpected film texture format");
    MTLTextureDescriptor* desc=[MTLTextureDescriptor new];
    desc.textureType=MTLTextureType2DArray; desc.pixelFormat=format; desc.width=source.width; desc.height=source.height;
    desc.arrayLength=source.arraySize; desc.mipmapLevelCount=source.mipCount;
    desc.storageMode=MTLStorageModeShared; desc.usage=MTLTextureUsageShaderRead;
    id<MTLTexture> texture=[device newTextureWithDescriptor:desc]; require(texture,"Could not allocate material texture");
    for(uint32_t slice=0;slice<source.arraySize;++slice) for(uint32_t mip=0;mip<source.mipCount;++mip) {
        const auto& sub=source.subresources[slice*source.mipCount+mip];
        [texture replaceRegion:MTLRegionMake2D(0,0,sub.width,sub.height) mipmapLevel:mip slice:slice
                    withBytes:source.payload.data()+sub.byteOffset bytesPerRow:sub.rowBytes bytesPerImage:sub.byteSize];
    }
    return texture;
}

id<MTLTexture> target(id<MTLDevice> device,MTLPixelFormat format,MTLTextureUsage usage,MTLStorageMode storage=MTLStorageModeShared) {
    MTLTextureDescriptor* d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:width height:height mipmapped:NO];
    d.storageMode=storage; d.usage=usage;
    id<MTLTexture> result=[device newTextureWithDescriptor:d]; require(result,"Could not allocate render target"); return result;
}

struct Camera { FilmShadowCamera shadow; Uniforms uniforms; };
Camera makeCamera(float seconds) {
    const auto camera=macfilm::filmCamera(static_cast<int64_t>(seconds*48000));
    const Vec3 eye{camera.eye[0],camera.eye[1],camera.eye[2]};
    const Vec3 forward=norm(Vec3{camera.target[0],camera.target[1],camera.target[2]}-eye);
    const Vec3 right=norm(cross(Vec3{camera.up[0],camera.up[1],camera.up[2]},forward));
    const Vec3 up=cross(forward,right),light=norm(Vec3{.35f,.8f,-.4f});
    Camera result{};
    result.shadow.eyeFov={eye.x,eye.y,eye.z,camera.fovYRadians};
    result.shadow.rightAspect={right.x,right.y,right.z,float(width)/height};
    result.shadow.up={up.x,up.y,up.z,0}; result.shadow.forward={forward.x,forward.y,forward.z,0};
    result.shadow.lightBias={light.x,light.y,light.z,.005f}; result.shadow.farDistance=999.f;
    result.shadow.width=width; result.shadow.height=height;
    const float e[3]{eye.x,eye.y,eye.z},r[3]{right.x,right.y,right.z},u[3]{up.x,up.y,up.z},f[3]{forward.x,forward.y,forward.z};
    for(int i=0;i<3;++i) { result.uniforms.rows[12+i]=e[i]; result.uniforms.rows[16+i]=r[i];
        result.uniforms.rows[20+i]=u[i]; result.uniforms.rows[24+i]=f[i]; }
    result.uniforms.rows[15]=camera.fovYRadians; result.uniforms.rows[19]=float(width)/height;
    result.uniforms.materialOptions=7;
    return result;
}

struct WorldGeometry { std::vector<Vec4> vertices; std::vector<uint32_t> indices; size_t ribbons=0; };
WorldGeometry worldGeometry(const boo::Bmesh& orchid,const boo::Bmesh& cathedral,float seconds) {
    WorldGeometry world;
    const uint32_t offset=static_cast<uint32_t>(orchid.vertices.size());
    world.vertices.resize(orchid.vertices.size()+cathedral.vertices.size());
    const float position[3]{0,5.85f,5.5f}; float rows[12]; boo::writeModelTransform(rows,position,-.10f,0,0,1.05f);
    for(size_t i=0;i<orchid.vertices.size();++i) {
        const float* p=orchid.vertices[i].positionMaterial;
        world.vertices[i]={rows[0]*p[0]+rows[1]*p[1]+rows[2]*p[2]+rows[3],rows[4]*p[0]+rows[5]*p[1]+rows[6]*p[2]+rows[7],rows[8]*p[0]+rows[9]*p[1]+rows[10]*p[2]+rows[11],0};
    }
    world.indices=orchid.indices;
    for(const auto& sub:cathedral.submeshes) {
        if(!macfilm::cathedralPartActive(sub.part,seconds)) continue;
        const float y=macfilm::cathedralPartY(sub.part,seconds);
        for(uint32_t i=sub.firstVertex;i<sub.firstVertex+sub.vertexCount;++i) {
            const float* p=cathedral.vertices[i].positionMaterial;
            world.vertices[offset+i]={p[0],p[1]+y,p[2],0};
        }
        for(uint32_t i=0;i<sub.indexCount;++i) world.indices.push_back(offset+cathedral.indices[sub.firstIndex+i]);
        if(sub.part>=216 && sub.part<=219) world.ribbons+=sub.indexCount/3;
    }
    return world;
}

struct FrameResult { size_t shadowPixels=0,changed=0,emissionPixels=0; float maxBaselineError=0,maxCompositeError=0,maxDepthError=0; double baselineSquared=0,gbufferMs=0,maskMs=0,composeMs=0,asBuildMs=0,combinedMedian=0,combinedP95=0,combinedMax=0; };

int run(const char* root,const char* libraryPath,const char* imagePath) {
    const std::filesystem::path base(root); std::string why; boo::Bmesh orchid,cathedral;
    if(!boo::loadBmesh(base/"meshes/glass_orchid_hero.bmesh",orchid,&why)) throw std::runtime_error(why);
    if(!boo::loadBmesh(base/"meshes/enamel_cathedral.bmesh",cathedral,&why)) throw std::runtime_error(why);
    id<MTLDevice> device=MTLCreateSystemDefaultDevice(); id<MTLCommandQueue> queue=[device newCommandQueue];
    require(device && queue && device.supportsRaytracing && device.supportsBCTextureCompression,"Required Metal features unavailable");
    NSError* error=nil;
    id<MTLLibrary> library=[device newLibraryWithURL:[NSURL fileURLWithPath:[NSString stringWithUTF8String:libraryPath]] error:&error]; require(library,"Metal library unavailable");
    NSURL* assets=[NSURL fileURLWithPath:[NSString stringWithUTF8String:root]];
    FilmMeshRenderer* reference=[[FilmMeshRenderer alloc] initWithDevice:device library:library assetRoot:assets colorFormat:MTLPixelFormatRGBA32Float sceneOcclusion:YES error:&error];
    require(reference,"FilmMeshRenderer setup failed");
    id<MTLTexture> albedo=materialTexture(device,base/"textures/pbr_albedo_alpha.btex",99,MTLPixelFormatBC7_RGBAUnorm_sRGB);
    id<MTLTexture> normals=materialTexture(device,base/"textures/pbr_normal.btex",83,MTLPixelFormatBC5_RGUnorm);
    id<MTLTexture> ormt=materialTexture(device,base/"textures/pbr_ormt.btex",98,MTLPixelFormatBC7_RGBAUnorm);
    MTLSamplerDescriptor* sd=[MTLSamplerDescriptor new]; sd.minFilter=MTLSamplerMinMagFilterLinear; sd.magFilter=MTLSamplerMinMagFilterLinear;
    sd.mipFilter=MTLSamplerMipFilterLinear; sd.sAddressMode=MTLSamplerAddressModeRepeat; sd.tAddressMode=MTLSamplerAddressModeRepeat;
    id<MTLSamplerState> sampler=[device newSamplerStateWithDescriptor:sd];
    MTLRenderPipelineDescriptor* pd=[MTLRenderPipelineDescriptor new];
    pd.vertexFunction=[library newFunctionWithName:@"filmMeshVertex"]; pd.fragmentFunction=[library newFunctionWithName:@"splitFilmLighting"];
    pd.colorAttachments[0].pixelFormat=MTLPixelFormatRGBA32Float; pd.colorAttachments[1].pixelFormat=MTLPixelFormatRGBA32Float;
    pd.colorAttachments[2].pixelFormat=MTLPixelFormatR32Float; pd.depthAttachmentPixelFormat=MTLPixelFormatDepth32Float;
    id<MTLRenderPipelineState> split=[device newRenderPipelineStateWithDescriptor:pd error:&error];
    id<MTLFunction> composeFn=[library newFunctionWithName:@"composeDirectShadow"];
    id<MTLComputePipelineState> compose=composeFn?[device newComputePipelineStateWithFunction:composeFn error:&error]:nil;
    MTLDepthStencilDescriptor* dd=[MTLDepthStencilDescriptor new]; dd.depthCompareFunction=MTLCompareFunctionLess; dd.depthWriteEnabled=YES;
    id<MTLDepthStencilState> depthState=[device newDepthStencilStateWithDescriptor:dd];
    require(sampler && split && compose && depthState,"Could not initialize split lighting pipelines");
    id<MTLBuffer> ov=[device newBufferWithBytes:orchid.vertices.data() length:orchid.vertices.size()*sizeof(boo::BmeshVertex) options:MTLResourceStorageModeShared];
    id<MTLBuffer> oi=[device newBufferWithBytes:orchid.indices.data() length:orchid.indices.size()*sizeof(uint32_t) options:MTLResourceStorageModeShared];
    id<MTLBuffer> cv=[device newBufferWithBytes:cathedral.vertices.data() length:cathedral.vertices.size()*sizeof(boo::BmeshVertex) options:MTLResourceStorageModeShared];
    id<MTLBuffer> ci=[device newBufferWithBytes:cathedral.indices.data() length:cathedral.indices.size()*sizeof(uint32_t) options:MTLResourceStorageModeShared];
    require(ov && oi && cv && ci,"Geometry allocation failed");
    id<MTLTexture> background=target(device,MTLPixelFormatR32Float,MTLTextureUsageShaderRead);
    std::vector<float> far(width*height,1000.f); [background replaceRegion:MTLRegionMake2D(0,0,width,height) mipmapLevel:0 withBytes:far.data() bytesPerRow:width*sizeof(float)];
    id<MTLTexture> emission=target(device,MTLPixelFormatRGBA32Float,MTLTextureUsageShaderRead);
    // Synthetic emissive signal proves the compositor keeps emission independent.
    const Vec4 emissionPixel{.011f,.019f,.023f,1.f}; std::vector<Vec4> emissions(width*height,emissionPixel);
    [emission replaceRegion:MTLRegionMake2D(0,0,width,height) mipmapLevel:0 withBytes:emissions.data() bytesPerRow:width*sizeof(Vec4)];

    auto verifyFrame=[&](float seconds,bool save)->FrameResult {
        FrameResult result;
        Camera camera=makeCamera(seconds);
        const WorldGeometry world=worldGeometry(orchid,cathedral,seconds);
        require(world.ribbons>0,"No animated cathedral ribbon geometry in test");
        id<MTLBuffer> positions=[device newBufferWithBytes:world.vertices.data() length:world.vertices.size()*sizeof(Vec4) options:MTLResourceStorageModeShared];
        id<MTLBuffer> indices=[device newBufferWithBytes:world.indices.data() length:world.indices.size()*sizeof(uint32_t) options:MTLResourceStorageModeShared];
        const auto start=std::chrono::steady_clock::now();
        FilmShadowMask* shadow=[[FilmShadowMask alloc] initWithDevice:device queue:queue library:library vertices:positions vertexStride:sizeof(Vec4) indices:indices triangleCount:world.indices.size()/3 error:&error];
        result.asBuildMs=std::chrono::duration<double,std::milli>(std::chrono::steady_clock::now()-start).count(); require(shadow,"Shadow AS setup failed");
        id<MTLTexture> baseColor=target(device,MTLPixelFormatRGBA32Float,MTLTextureUsageRenderTarget);
        id<MTLTexture> baseDistance=target(device,MTLPixelFormatR32Float,MTLTextureUsageRenderTarget);
        id<MTLTexture> referenceDepth=target(device,MTLPixelFormatDepth32Float,MTLTextureUsageRenderTarget,MTLStorageModePrivate);
        MTLRenderPassDescriptor* refPass=[MTLRenderPassDescriptor renderPassDescriptor];
        refPass.colorAttachments[0].texture=baseColor; refPass.colorAttachments[0].loadAction=MTLLoadActionClear; refPass.colorAttachments[0].storeAction=MTLStoreActionStore;
        refPass.colorAttachments[1].texture=baseDistance; refPass.colorAttachments[1].loadAction=MTLLoadActionClear; refPass.colorAttachments[1].storeAction=MTLStoreActionStore; refPass.colorAttachments[1].clearColor=MTLClearColorMake(1000,0,0,0);
        refPass.depthAttachment.texture=referenceDepth; refPass.depthAttachment.loadAction=MTLLoadActionClear; refPass.depthAttachment.clearDepth=1;
        id<MTLCommandBuffer> baseCmd=[queue commandBuffer]; id<MTLRenderCommandEncoder> ref=[baseCmd renderCommandEncoderWithDescriptor:refPass];
        [reference encode:ref seconds:seconds aspect:float(width)/height materialOptions:7 sceneOptions:3 sceneDistance:background];
        [ref endEncoding]; [baseCmd commit]; [baseCmd waitUntilCompleted]; require(baseCmd.status==MTLCommandBufferStatusCompleted,"Reference renderer failed");
        id<MTLTexture> ambient=target(device,MTLPixelFormatRGBA32Float,MTLTextureUsageRenderTarget|MTLTextureUsageShaderRead);
        id<MTLTexture> direct=target(device,MTLPixelFormatRGBA32Float,MTLTextureUsageRenderTarget|MTLTextureUsageShaderRead);
        id<MTLTexture> distances=target(device,MTLPixelFormatR32Float,MTLTextureUsageRenderTarget|MTLTextureUsageShaderRead);
        id<MTLTexture> z=target(device,MTLPixelFormatDepth32Float,MTLTextureUsageRenderTarget,MTLStorageModePrivate);
        MTLRenderPassDescriptor* gp=[MTLRenderPassDescriptor renderPassDescriptor];
        gp.colorAttachments[0].texture=ambient; gp.colorAttachments[0].loadAction=MTLLoadActionClear; gp.colorAttachments[0].storeAction=MTLStoreActionStore;
        gp.colorAttachments[1].texture=direct; gp.colorAttachments[1].loadAction=MTLLoadActionClear; gp.colorAttachments[1].storeAction=MTLStoreActionStore;
        gp.colorAttachments[2].texture=distances; gp.colorAttachments[2].loadAction=MTLLoadActionClear; gp.colorAttachments[2].storeAction=MTLStoreActionStore; gp.colorAttachments[2].clearColor=MTLClearColorMake(1000,0,0,0);
        gp.depthAttachment.texture=z; gp.depthAttachment.loadAction=MTLLoadActionClear; gp.depthAttachment.clearDepth=1;
        auto encodeSplit=[&](id<MTLCommandBuffer> command) {
            id<MTLRenderCommandEncoder> g=[command renderCommandEncoderWithDescriptor:gp]; require(g,"Split-light encoder unavailable");
            [g setRenderPipelineState:split]; [g setDepthStencilState:depthState]; [g setCullMode:MTLCullModeNone];
            [g setFragmentTexture:albedo atIndex:0]; [g setFragmentTexture:background atIndex:1]; [g setFragmentTexture:normals atIndex:2]; [g setFragmentTexture:ormt atIndex:3]; [g setFragmentSamplerState:sampler atIndex:0];
            const float orchidPos[3]{0,5.85f,5.5f}; boo::writeModelTransform(camera.uniforms.rows,orchidPos,-.10f,0,0,1.05f);
            [g setVertexBuffer:ov offset:0 atIndex:0]; [g setVertexBytes:&camera.uniforms length:sizeof(Uniforms) atIndex:1]; [g setFragmentBytes:&camera.uniforms length:sizeof(Uniforms) atIndex:1];
            [g drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:orchid.indices.size() indexType:MTLIndexTypeUInt32 indexBuffer:oi indexBufferOffset:0];
            [g setVertexBuffer:cv offset:0 atIndex:0];
            for(const auto& sub:cathedral.submeshes) {
                if(!macfilm::cathedralPartActive(sub.part,seconds)) continue;
                const float pos[3]{0,macfilm::cathedralPartY(sub.part,seconds),0}; boo::writeModelTransform(camera.uniforms.rows,pos,0,0,0,1);
                [g setVertexBytes:&camera.uniforms length:sizeof(Uniforms) atIndex:1]; [g setFragmentBytes:&camera.uniforms length:sizeof(Uniforms) atIndex:1];
                [g drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:sub.indexCount indexType:MTLIndexTypeUInt32 indexBuffer:ci indexBufferOffset:sub.firstIndex*sizeof(uint32_t)];
            }
            [g endEncoding];
        };
        id<MTLCommandBuffer> gcmd=[queue commandBuffer]; encodeSplit(gcmd);
        [gcmd commit]; [gcmd waitUntilCompleted]; require(gcmd.status==MTLCommandBufferStatusCompleted,"Split-light geometry pass failed");
        result.gbufferMs=(gcmd.GPUEndTime-gcmd.GPUStartTime)*1000;
        id<MTLTexture> mask=target(device,MTLPixelFormatR32Float,MTLTextureUsageShaderRead|MTLTextureUsageShaderWrite);
        id<MTLCommandBuffer> maskCmd=[queue commandBuffer]; require([shadow encode:maskCmd distance:distances mask:mask camera:camera.shadow error:&error],"Shadow mask encoding failed");
        [maskCmd commit]; [maskCmd waitUntilCompleted]; require(maskCmd.status==MTLCommandBufferStatusCompleted,"Shadow mask command failed"); result.maskMs=(maskCmd.GPUEndTime-maskCmd.GPUStartTime)*1000;
        id<MTLTexture> composed=target(device,MTLPixelFormatRGBA32Float,MTLTextureUsageShaderWrite);
        auto encodeCompose=[&](id<MTLCommandBuffer> command) {
            id<MTLComputeCommandEncoder> c=[command computeCommandEncoder]; require(c,"Composition encoder unavailable");
            [c setComputePipelineState:compose]; [c setTexture:ambient atIndex:0]; [c setTexture:direct atIndex:1]; [c setTexture:emission atIndex:2]; [c setTexture:mask atIndex:3]; [c setTexture:composed atIndex:4];
            [c dispatchThreads:MTLSizeMake(width,height,1) threadsPerThreadgroup:MTLSizeMake(8,8,1)]; [c endEncoding];
        };
        id<MTLCommandBuffer> ccmd=[queue commandBuffer]; encodeCompose(ccmd); [ccmd commit]; [ccmd waitUntilCompleted];
        require(ccmd.status==MTLCommandBufferStatusCompleted,"Composition failed"); result.composeMs=(ccmd.GPUEndTime-ccmd.GPUStartTime)*1000;
        std::vector<Vec4> basePixels(width*height),ambientPixels(width*height),directPixels(width*height),composedPixels(width*height);
        std::vector<float> masks(width*height),depths(width*height),referenceDistances(width*height);
        auto read=[&](id<MTLTexture> t,void* p,size_t row) { [t getBytes:p bytesPerRow:row fromRegion:MTLRegionMake2D(0,0,width,height) mipmapLevel:0]; };
        read(baseColor,basePixels.data(),width*sizeof(Vec4)); read(ambient,ambientPixels.data(),width*sizeof(Vec4));
        read(direct,directPixels.data(),width*sizeof(Vec4)); read(composed,composedPixels.data(),width*sizeof(Vec4));
        read(mask,masks.data(),width*sizeof(float)); read(distances,depths.data(),width*sizeof(float)); read(baseDistance,referenceDistances.data(),width*sizeof(float));
        for(size_t i=0;i<basePixels.size();++i) {
            require(masks[i]==0.f || masks[i]==1.f,"Invalid shadow mask value");
            if(std::abs(depths[i]-referenceDistances[i])>.001f) throw std::runtime_error("Split pass distance differs from actual renderer");
            const std::array<float,3> b{basePixels[i].x,basePixels[i].y,basePixels[i].z},a{ambientPixels[i].x,ambientPixels[i].y,ambientPixels[i].z};
            const std::array<float,3> d{directPixels[i].x,directPixels[i].y,directPixels[i].z},e{emissionPixel.x,emissionPixel.y,emissionPixel.z},out{composedPixels[i].x,composedPixels[i].y,composedPixels[i].z};
            if(depths[i]<999.f && masks[i]==0.f) ++result.shadowPixels;
            bool meaningful=false;
            for(size_t channel=0;channel<3;++channel) {
                const float baselineError=std::abs(b[channel]-(a[channel]+d[channel]));
                const float composeError=std::abs(out[channel]-(a[channel]+e[channel]+masks[i]*d[channel]));
                if(!std::isfinite(baselineError) || !std::isfinite(composeError) || composeError>.0002f) {
                    std::fprintf(stderr,"Pixel %zu channel %zu reference %.6f split %.6f output %.6f expected %.6f\n",i,channel,b[channel],a[channel]+d[channel],out[channel],a[channel]+e[channel]+masks[i]*d[channel]);
                    throw std::runtime_error("Split or shadow composition mismatch");
                }
                result.maxBaselineError=std::max(result.maxBaselineError,baselineError); result.maxCompositeError=std::max(result.maxCompositeError,composeError);
                result.baselineSquared+=double(baselineError)*baselineError;
                if(masks[i]==0.f && depths[i]<999.f && d[channel]>.0001f) meaningful=true;
                if(masks[i]==0.f && depths[i]<999.f && out[channel]>=a[channel]+e[channel]-.0002f) ++result.emissionPixels;
            }
            if(meaningful) ++result.changed;
        }
        const double baselineRms=std::sqrt(result.baselineSquared/(basePixels.size()*3));
        if(result.maxBaselineError>.02f || baselineRms>.0002) {
            std::fprintf(stderr,"Split baseline error: max %.7f, RMS %.7f\n",result.maxBaselineError,baselineRms);
            throw std::runtime_error("Split-light baseline differs from actual renderer");
        }
        require(result.shadowPixels>100 && result.changed>50 && result.emissionPixels>100,"Insufficient visible direct-shadow/emission coverage");
        std::array<size_t,2> categoryCounts{},seen{},checked{};
        for(size_t i=0;i<depths.size();++i) if(depths[i]<999.f) ++categoryCounts[masks[i]==0.f?1:0];
        const Vec3 eye{camera.shadow.eyeFov.x,camera.shadow.eyeFov.y,camera.shadow.eyeFov.z};
        const Vec3 right{camera.shadow.rightAspect.x,camera.shadow.rightAspect.y,camera.shadow.rightAspect.z};
        const Vec3 up{camera.shadow.up.x,camera.shadow.up.y,camera.shadow.up.z};
        const Vec3 forward{camera.shadow.forward.x,camera.shadow.forward.y,camera.shadow.forward.z};
        const Vec3 light{camera.shadow.lightBias.x,camera.shadow.lightBias.y,camera.shadow.lightBias.z};
        const float fov=std::tan(camera.shadow.eyeFov.w*.5f);
        for(size_t i=0;i<depths.size();++i) {
            if(depths[i]>=999.f) continue;
            const size_t group=masks[i]==0.f?1:0, seenIndex=seen[group]++;
            if(checked[group]>=16 || seenIndex<(2*checked[group]+1)*categoryCounts[group]/32) continue;
            const uint32_t x=i%width,y=i/width;
            const float nx=(float(x)+.5f)/width*2.f-1.f, ny=1.f-(float(y)+.5f)/height*2.f;
            const Vec3 direction=norm(forward+right*(nx*camera.shadow.rightAspect.w*fov)+up*(ny*fov));
            const float primary=cpuClosest(eye,direction,world.vertices,world.indices), delta=std::abs(primary-depths[i]);
            if(primary>=10000.f || delta>std::max(.003f,depths[i]*.0002f)) throw std::runtime_error("Animated geometry differs from raster depth");
            result.maxDepthError=std::max(result.maxDepthError,delta);
            const Vec3 point=eye+direction*depths[i];
            const bool blocked=cpuClosest(point+light*camera.shadow.lightBias.w,light,world.vertices,world.indices)<10000.f;
            if(blocked!=(masks[i]==0.f)) throw std::runtime_error("Animated scene shadow differs from CPU intersection");
            ++checked[group];
        }
        require(checked[0]==16 && checked[1]==16,"Insufficient animated-scene reference rays");
        std::vector<double> combined;
        for(int sample=0;sample<33;++sample) {
            id<MTLCommandBuffer> command=[queue commandBuffer]; require(command,"Combined command unavailable");
            encodeSplit(command); require([shadow encode:command distance:distances mask:mask camera:camera.shadow error:&error],"Combined shadow mask encoding failed");
            encodeCompose(command); [command commit]; [command waitUntilCompleted];
            require(command.status==MTLCommandBufferStatusCompleted,"Combined pass failed");
            if(sample>=3) combined.push_back((command.GPUEndTime-command.GPUStartTime)*1000);
        }
        std::sort(combined.begin(),combined.end()); result.combinedMedian=combined[15]; result.combinedP95=combined[28]; result.combinedMax=combined.back();
        if(save) {
            NSBitmapImageRep* image=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:nil pixelsWide:width pixelsHigh:height bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:width*4 bitsPerPixel:32];
            require(image && image.bitmapData,"Could not allocate image");
            for(size_t i=0;i<composedPixels.size();++i) { const auto p=composedPixels[i];
                image.bitmapData[4*i]=uint8_t(std::pow(std::clamp(p.x,0.f,1.f),1.f/2.2f)*255);
                image.bitmapData[4*i+1]=uint8_t(std::pow(std::clamp(p.y,0.f,1.f),1.f/2.2f)*255);
                image.bitmapData[4*i+2]=uint8_t(std::pow(std::clamp(p.z,0.f,1.f),1.f/2.2f)*255); image.bitmapData[4*i+3]=255; }
            NSData* png=[image representationUsingType:NSBitmapImageFileTypePNG properties:@{}]; require(png && [png writeToFile:[NSString stringWithUTF8String:imagePath] atomically:YES],"Image write failed");
        }
        std::printf("%.0fs | %zu triangles incl %zu ribbon | shadow %zu pixels, direct removed in %zu | baseline max %.7f RMS %.7f, CPU compose max %.7f\n",seconds,world.indices.size()/3,world.ribbons,result.shadowPixels,result.changed,result.maxBaselineError,baselineRms,result.maxCompositeError);
        std::printf("  32 independent CPU primary and shadow rays passed; max raster-depth error %.7f\n",result.maxDepthError);
        std::printf("  GPU %ux%u split %.3f ms, mask %.3f ms, composite %.3f ms; AS rebuild %.3f ms wall (single diagnostic runs)\n",width,height,result.gbufferMs,result.maskMs,result.composeMs,result.asBuildMs);
        std::printf("  GPU split+mask+compose (static snapshot), 30 warmed samples median %.3f p95 %.3f max %.3f ms\n",result.combinedMedian,result.combinedP95,result.combinedMax);
        return result;
    };
    const float dy=std::abs(macfilm::cathedralPartY(216,130.f)-macfilm::cathedralPartY(216,131.f));
    require(dy>1e-5f,"Ribbon transforms did not change between tested times");
    const auto first=verifyFrame(130.f,true), second=verifyFrame(131.f,false);
    std::printf("PASS animated ribbon part 216 moves %.6f units between snapshots; ambient and synthetic emission retained in %zu/%zu shadowed color components; image %s\n",dy,first.emissionPixels,second.emissionPixels,imagePath);
    return 0;
}
}
int main(int argc,char** argv) {
    @autoreleasepool { if(argc!=4) { std::fprintf(stderr,"Usage: verify assets library output.png\n"); return 2; }
        try { return run(argv[1],argv[2],argv[3]); } catch(const std::exception& e) { std::fprintf(stderr,"Direct-shadow verification failed: %s\n",e.what()); return 1; } }
}
