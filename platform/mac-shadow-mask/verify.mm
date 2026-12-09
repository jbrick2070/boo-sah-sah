#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import "FilmShadowMask.h"
#import "../mac-film-mesh/FilmMeshRenderer.h"
#include "../mac-film-mesh/FilmCamera.hpp"
#include "../mac-film-mesh/OrchidPlanters.hpp"
#include "../mac-film-mesh/CathedralScene.hpp"
#include "boo/bmesh.hpp"
#include "boo/m1_scene.hpp"
#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <filesystem>
#include <limits>
#include <stdexcept>
#include <string>
#include <vector>

namespace boo { void startupReading(const std::filesystem::path&) {} void startupAssetLoaded(const std::filesystem::path&) {} }
namespace {
constexpr uint32_t width=320,height=180;
struct Vec3 { float x,y,z; };
struct alignas(16) Vec4 { float x,y,z,w; };
Vec3 operator+(Vec3 a,Vec3 b) { return {a.x+b.x,a.y+b.y,a.z+b.z}; }
Vec3 operator-(Vec3 a,Vec3 b) { return {a.x-b.x,a.y-b.y,a.z-b.z}; }
Vec3 operator*(Vec3 a,float s) { return {a.x*s,a.y*s,a.z*s}; }
float dot(Vec3 a,Vec3 b) { return a.x*b.x+a.y*b.y+a.z*b.z; }
Vec3 cross(Vec3 a,Vec3 b) { return {a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x}; }
Vec3 norm(Vec3 a) { return a*(1.f/std::sqrt(dot(a,a))); }
void require(bool condition,const char* reason) { if(!condition) throw std::runtime_error(reason); }

// Independent scalar triangle intersection for the visibility reference.
float closestHit(Vec3 origin,Vec3 direction,const std::vector<Vec4>& vertices,const std::vector<uint32_t>& indices) {
    float nearest=10000.f;
    for(size_t i=0;i<indices.size();i+=3) {
        const auto a0=vertices[indices[i]],b0=vertices[indices[i+1]],c0=vertices[indices[i+2]];
        const Vec3 a{a0.x,a0.y,a0.z},b{b0.x,b0.y,b0.z},c{c0.x,c0.y,c0.z};
        const Vec3 e1=b-a,e2=c-a,p=cross(direction,e2);
        const float det=dot(e1,p);
        if(std::abs(det)<1e-9f) continue;
        const float inverse=1.f/det; const Vec3 t=origin-a;
        const float u=dot(t,p)*inverse; if(u<0.f || u>1.f) continue;
        const Vec3 q=cross(t,e1); const float v=dot(direction,q)*inverse;
        if(v<0.f || u+v>1.f) continue;
        const float distance=dot(e2,q)*inverse;
        if(distance>=0.001f && distance<nearest) nearest=distance;
    }
    return nearest;
}

void appendPart(const boo::Bmesh& mesh,const boo::BmeshSubmesh& part,const float* rows,std::vector<Vec4>& vertices,std::vector<uint32_t>& indices) {
    for(uint32_t i=0;i<part.indexCount;++i) {
        const float* p=mesh.vertices[mesh.indices[part.firstIndex+i]].positionMaterial;
        indices.push_back(static_cast<uint32_t>(vertices.size()));
        vertices.push_back({rows[0]*p[0]+rows[1]*p[1]+rows[2]*p[2]+rows[3],
                            rows[4]*p[0]+rows[5]*p[1]+rows[6]*p[2]+rows[7],
                            rows[8]*p[0]+rows[9]*p[1]+rows[10]*p[2]+rows[11],0});
    }
}

int run(const char* assetRoot,const char* libraryPath,const char* outputPath) {
    const std::filesystem::path base(assetRoot);
    boo::Bmesh orchid,cathedral; std::string why;
    if(!boo::loadBmesh(base/"meshes/glass_orchid_hero.bmesh",orchid,&why)) throw std::runtime_error(why);
    if(!boo::loadBmesh(base/"meshes/enamel_cathedral.bmesh",cathedral,&why)) throw std::runtime_error(why);
    std::vector<Vec4> vertices; std::vector<uint32_t> indices;
    float model[12];
    const auto snapshotCamera=macfilm::filmCamera(48*48000);
    for(const auto& part:orchid.submeshes) {
        macfilm::heroOrchidTransform(part.part,48.f,snapshotCamera.revealOpen01,model); appendPart(orchid,part,model,vertices,indices);
        for(uint32_t plant=0;plant<2;++plant) {
            macfilm::planterOrchidTransform(part.part,48.f,plant,model); appendPart(orchid,part,model,vertices,indices);
        }
    }
    for(const auto& part:cathedral.submeshes) if(macfilm::cathedralPartActive(part.part,48.f)) {
        const float position[]{0,macfilm::cathedralPartY(part.part,48.f),0};
        boo::writeModelTransform(model,position,0,0,0,1); appendPart(cathedral,part,model,vertices,indices);
    }
    id<MTLDevice> device=MTLCreateSystemDefaultDevice(); id<MTLCommandQueue> queue=[device newCommandQueue];
    require(device && queue && device.supportsRaytracing,"Ray-tracing Metal device unavailable");
    NSError* error=nil;
    id<MTLLibrary> library=[device newLibraryWithURL:[NSURL fileURLWithPath:[NSString stringWithUTF8String:libraryPath]] error:&error];
    require(library,"Could not load Metal library");
    NSURL* assets=[NSURL fileURLWithPath:[NSString stringWithUTF8String:assetRoot]];
    FilmMeshRenderer* mesh=[[FilmMeshRenderer alloc] initWithDevice:device library:library assetRoot:assets
                                                       colorFormat:MTLPixelFormatRGBA16Float sceneOcclusion:YES error:&error];
    require(mesh,"FilmMeshRenderer initialization failed");
    id<MTLBuffer> vb=[device newBufferWithBytes:vertices.data() length:vertices.size()*sizeof(Vec4) options:MTLResourceStorageModeShared];
    id<MTLBuffer> ib=[device newBufferWithBytes:indices.data() length:indices.size()*sizeof(uint32_t) options:MTLResourceStorageModeShared];
    require(vb && ib,"Could not allocate geometry buffers");
    const auto start=std::chrono::steady_clock::now();
    FilmShadowMask* pass=[[FilmShadowMask alloc] initWithDevice:device queue:queue library:library vertices:vb
                                                  vertexStride:sizeof(Vec4) indices:ib triangleCount:indices.size()/3 error:&error];
    const double buildWall=std::chrono::duration<double,std::milli>(std::chrono::steady_clock::now()-start).count();
    require(pass,"Shadow component initialization failed");
    auto texture=[&](MTLPixelFormat format,MTLTextureUsage usage,MTLStorageMode storage)->id<MTLTexture> {
        MTLTextureDescriptor* d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:width height:height mipmapped:NO];
        d.storageMode=storage; d.usage=usage;
        id<MTLTexture> t=[device newTextureWithDescriptor:d]; require(t,"Texture allocation failed"); return t;
    };
    id<MTLTexture> background=texture(MTLPixelFormatR32Float,MTLTextureUsageShaderRead,MTLStorageModeShared);
    id<MTLTexture> sceneDistance=texture(MTLPixelFormatR32Float,MTLTextureUsageRenderTarget|MTLTextureUsageShaderRead,MTLStorageModeShared);
    id<MTLTexture> color=texture(MTLPixelFormatRGBA16Float,MTLTextureUsageRenderTarget,MTLStorageModePrivate);
    id<MTLTexture> depth=texture(MTLPixelFormatDepth32Float,MTLTextureUsageRenderTarget,MTLStorageModePrivate);
    id<MTLTexture> mask=texture(MTLPixelFormatR32Float,MTLTextureUsageShaderWrite|MTLTextureUsageShaderRead,MTLStorageModeShared);
    std::vector<float> far(width*height,1000.f);
    [background replaceRegion:MTLRegionMake2D(0,0,width,height) mipmapLevel:0 withBytes:far.data() bytesPerRow:width*sizeof(float)];
    MTLRenderPassDescriptor* rp=[MTLRenderPassDescriptor renderPassDescriptor];
    rp.colorAttachments[0].texture=color; rp.colorAttachments[0].loadAction=MTLLoadActionClear; rp.colorAttachments[0].storeAction=MTLStoreActionStore;
    rp.colorAttachments[1].texture=sceneDistance; rp.colorAttachments[1].loadAction=MTLLoadActionClear; rp.colorAttachments[1].storeAction=MTLStoreActionStore;
    rp.colorAttachments[1].clearColor=MTLClearColorMake(1000,0,0,0);
    rp.depthAttachment.texture=depth; rp.depthAttachment.loadAction=MTLLoadActionClear; rp.depthAttachment.clearDepth=1;
    id<MTLCommandBuffer> render=[queue commandBuffer]; id<MTLRenderCommandEncoder> re=[render renderCommandEncoderWithDescriptor:rp];
    require(render && re,"Film depth pass allocation failed");
    [mesh encode:re seconds:48.f aspect:float(width)/height materialOptions:7 sceneOptions:3 sceneDistance:background];
    [re endEncoding]; [render commit]; [render waitUntilCompleted];
    require(render.status==MTLCommandBufferStatusCompleted,"Actual film mesh depth render failed");
    const auto sourceCamera=macfilm::filmCamera(48*48000);
    const Vec3 eye{sourceCamera.eye[0],sourceCamera.eye[1],sourceCamera.eye[2]};
    const Vec3 forward=norm(Vec3{sourceCamera.target[0],sourceCamera.target[1],sourceCamera.target[2]}-eye);
    const Vec3 right=norm(cross(Vec3{sourceCamera.up[0],sourceCamera.up[1],sourceCamera.up[2]},forward));
    const Vec3 up=cross(forward,right), light=norm(Vec3{.35f,.8f,-.4f});
    FilmShadowCamera camera{};
    camera.eyeFov={eye.x,eye.y,eye.z,sourceCamera.fovYRadians}; camera.rightAspect={right.x,right.y,right.z,float(width)/height};
    camera.up={up.x,up.y,up.z,0}; camera.forward={forward.x,forward.y,forward.z,0}; camera.lightBias={light.x,light.y,light.z,.005f};
    camera.farDistance=999.f; camera.width=width; camera.height=height;
    FilmShadowCamera badCamera=camera; badCamera.lightBias.w=0.f;
    require(![pass encode:[queue commandBuffer] distance:sceneDistance mask:mask camera:badCamera error:&error],
            "Zero bias camera was not rejected");
    require(![pass encode:[queue commandBuffer] distance:sceneDistance mask:sceneDistance camera:camera error:&error],
            "Aliased input/output texture was not rejected");
    auto runMask=[&]()->double {
        id<MTLCommandBuffer> command=[queue commandBuffer];
        require(command && [pass encode:command distance:sceneDistance mask:mask camera:camera error:&error],"Mask pass encoding failed");
        [command commit]; [command waitUntilCompleted]; require(command.status==MTLCommandBufferStatusCompleted,"Mask command failed");
        return (command.GPUEndTime-command.GPUStartTime)*1000;
    };
    const double first=runMask();
    std::vector<float> distances(width*height),visibility(width*height);
    [sceneDistance getBytes:distances.data() bytesPerRow:width*sizeof(float) fromRegion:MTLRegionMake2D(0,0,width,height) mipmapLevel:0];
    [mask getBytes:visibility.data() bytesPerRow:width*sizeof(float) fromRegion:MTLRegionMake2D(0,0,width,height) mipmapLevel:0];
    std::array<size_t,3> categories{};
    for(size_t i=0;i<distances.size();++i) {
        require(std::isfinite(distances[i]) && (visibility[i]==0.f || visibility[i]==1.f),"Invalid depth or mask output");
        const size_t kind=distances[i]>=camera.farDistance ? 0 : (visibility[i]==0.f ? 2 : 1);
        if(kind==0) require(visibility[i]==1.f,"Background must be visible");
        ++categories[kind];
    }
    require(categories[0]>32 && categories[1]>32 && categories[2]>32,"Insufficient background/lit/shadow pixels");
    std::array<size_t,3> seen{},checked{}; float maxDepthDelta=0.f;
    const float fov=std::tan(camera.eyeFov.w*.5f);
    for(size_t i=0;i<distances.size();++i) {
        const size_t kind=distances[i]>=camera.farDistance ? 0 : (visibility[i]==0.f ? 2 : 1);
        const size_t seenIndex=seen[kind]++;
        if(checked[kind]>=32 || seenIndex<(2*checked[kind]+1)*categories[kind]/64) continue;
        if(kind) {
            const uint32_t x=i%width,y=i/width;
            const float nx=(float(x)+.5f)/width*2.f-1.f,ny=1.f-(float(y)+.5f)/height*2.f;
            const Vec3 direction=norm(forward+right*(nx*camera.rightAspect.w*fov)+up*(ny*fov));
            const float primary=closestHit(eye,direction,vertices,indices);
            const float delta=std::abs(primary-distances[i]);
            if(primary>=10000.f || delta>std::max(.003f,distances[i]*.0002f)) {
                std::fprintf(stderr,"Depth reconstruction mismatch at %u,%u CPU %.7f GPU %.7f\n",x,y,primary,distances[i]); return 1;
            }
            maxDepthDelta=std::max(maxDepthDelta,delta);
            const Vec3 point=eye+direction*distances[i];
            const bool cpuBlocked=closestHit(point+light*camera.lightBias.w,light,vertices,indices)<10000.f;
            if(cpuBlocked!=(visibility[i]==0.f)) {
                std::fprintf(stderr,"Visibility mismatch at %u,%u depth %.7f CPU %d GPU %.0f\n",x,y,distances[i],cpuBlocked,visibility[i]); return 1;
            }
        }
        ++checked[kind];
    }
    require(std::all_of(checked.begin(),checked.end(),[](size_t count){return count==32;}),"Reference sample coverage incomplete");
    id<MTLTexture> invalidDepth=texture(MTLPixelFormatR32Float,MTLTextureUsageShaderRead,MTLStorageModeShared);
    std::vector<float> invalid(width*height,1000.f);
    invalid[0]=std::numeric_limits<float>::quiet_NaN(); invalid[1]=-1.f; invalid[2]=0.f; invalid[3]=std::numeric_limits<float>::infinity();
    [invalidDepth replaceRegion:MTLRegionMake2D(0,0,width,height) mipmapLevel:0 withBytes:invalid.data() bytesPerRow:width*sizeof(float)];
    id<MTLCommandBuffer> invalidCommand=[queue commandBuffer];
    require([pass encode:invalidCommand distance:invalidDepth mask:mask camera:camera error:&error],"Invalid-depth mask encoding failed");
    [invalidCommand commit]; [invalidCommand waitUntilCompleted];
    require(invalidCommand.status==MTLCommandBufferStatusCompleted,"Invalid-depth mask command failed");
    std::vector<float> neutral(width*height);
    [mask getBytes:neutral.data() bytesPerRow:width*sizeof(float) fromRegion:MTLRegionMake2D(0,0,width,height) mipmapLevel:0];
    require(std::all_of(neutral.begin(),neutral.end(),[](float v){return v==1.f;}),"Invalid or far depth did not produce a neutral mask");
    for(int i=0;i<3;++i) (void)runMask();
    std::vector<double> times; for(int i=0;i<30;++i) times.push_back(runMask());
    std::sort(times.begin(),times.end());
    NSBitmapImageRep* image=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:nil pixelsWide:width pixelsHigh:height bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:width*4 bitsPerPixel:32];
    require(image && image.bitmapData,"Could not allocate mask image");
    for(size_t i=0;i<distances.size();++i) {
        const bool backgroundPixel=distances[i]>=camera.farDistance, lit=visibility[i]>0;
        image.bitmapData[i*4+0]=backgroundPixel ? 12 : (lit ? 235 : 45);
        image.bitmapData[i*4+1]=backgroundPixel ? 16 : (lit ? 218 : 75);
        image.bitmapData[i*4+2]=backgroundPixel ? 24 : (lit ? 155 : 155);
        image.bitmapData[i*4+3]=255;
    }
    NSData* png=[image representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    require(png && [png writeToFile:[NSString stringWithUTF8String:outputPath] atomically:YES],"Could not write mask image");
    std::printf("%s | actual FilmMeshRenderer 48s distance MRT | %zu original triangles\n",device.name.UTF8String,indices.size()/3);
    std::printf("PASS 96 stratified pixels: %zu background, %zu lit, %zu shadow; GPU counts %zu/%zu/%zu; max reconstructed depth error %.7f; invalid inputs and depth handled\n",checked[0],checked[1],checked[2],categories[0],categories[1],categories[2],maxDepthDelta);
    std::printf("AS setup wall %.3f ms; %ux%u mask first %.3f ms, 30 warmed GPU samples median %.3f p95 %.3f max %.3f ms; %s\n",buildWall,width,height,first,times[15],times[28],times.back(),outputPath);
    return 0;
}
}

int main(int argc,char** argv) {
    @autoreleasepool {
        if(argc!=4) { std::fprintf(stderr,"Usage: verify assets library output.png\n"); return 2; }
        try { return run(argv[1],argv[2],argv[3]); }
        catch(const std::exception& e) { std::fprintf(stderr,"Shadow mask verification failed: %s\n",e.what()); return 1; }
    }
}
