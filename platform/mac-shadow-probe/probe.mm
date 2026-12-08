#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include "boo/bmesh.hpp"
#include "boo/m1_scene.hpp"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <filesystem>
#include <limits>
#include <stdexcept>
#include <string>
#include <vector>

namespace boo {
void startupReading(const std::filesystem::path&) {}
void startupAssetLoaded(const std::filesystem::path&) {}
}

namespace {
constexpr uint32_t width=640, height=360;
struct Vec3 { float x,y,z; };
struct alignas(16) Vec4 { float x,y,z,w; };
struct Vertex { Vec4 position, normalMaterial; };
struct CameraRay { Vec4 origin, direction; };
struct PixelInfo { float distance; uint32_t kind,shadow,primitive; };
struct Params { uint32_t width,height,shadows,pad; Vec4 light; };
static_assert(sizeof(Vertex)==32 && sizeof(CameraRay)==32 && sizeof(PixelInfo)==16 && sizeof(Params)==32);
Vec3 operator+(Vec3 a,Vec3 b) { return {a.x+b.x,a.y+b.y,a.z+b.z}; }
Vec3 operator-(Vec3 a,Vec3 b) { return {a.x-b.x,a.y-b.y,a.z-b.z}; }
Vec3 operator*(Vec3 a,float s) { return {a.x*s,a.y*s,a.z*s}; }
float dot(Vec3 a,Vec3 b) { return a.x*b.x+a.y*b.y+a.z*b.z; }
Vec3 cross(Vec3 a,Vec3 b) { return {a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x}; }
Vec3 norm(Vec3 a) { return a*(1.f/std::sqrt(dot(a,a))); }
Vec3 xyz(Vec4 v) { return {v.x,v.y,v.z}; }
Vec4 pack(Vec3 v,float w=0) { return {v.x,v.y,v.z,w}; }
void require(bool ok,const char* error) { if(!ok) throw std::runtime_error(error); }

struct Hit { float distance; uint32_t primitive; };
// Brute-force CPU Möller–Trumbore, independent of Metal's traversal.
Hit cpuTrace(Vec3 origin,Vec3 direction,const std::vector<Vertex>& vertices,const std::vector<uint32_t>& indices) {
    float nearest=10000.f; uint32_t primitive=0;
    for(size_t i=0;i<indices.size();i+=3) {
        const Vec3 a=xyz(vertices[indices[i]].position),b=xyz(vertices[indices[i+1]].position),c=xyz(vertices[indices[i+2]].position);
        const Vec3 e1=b-a,e2=c-a,p=cross(direction,e2);
        const float determinant=dot(e1,p);
        if(std::abs(determinant)<1e-9f) continue;
        const float inv=1.f/determinant; const Vec3 t=origin-a;
        const float u=dot(t,p)*inv;
        if(u<0.f || u>1.f) continue;
        const Vec3 q=cross(t,e1); const float v=dot(direction,q)*inv;
        if(v<0.f || u+v>1.f) continue;
        const float distance=dot(e2,q)*inv;
        if(distance>=0.001f && distance<nearest) { nearest=distance; primitive=uint32_t(i/3); }
    }
    return {nearest,primitive};
}

std::vector<CameraRay> cameraRays() {
    const auto camera=boo::evaluateShowCamera(boo::ShowVisualMode::FullFilm360s,48*48000,48000);
    const Vec3 eye{camera.eye[0],camera.eye[1],camera.eye[2]};
    const Vec3 forward=norm(Vec3{camera.target[0],camera.target[1],camera.target[2]}-eye);
    const Vec3 right=norm(cross(Vec3{camera.up[0],camera.up[1],camera.up[2]},forward));
    const Vec3 up=cross(forward,right);
    const float fov=std::tan(camera.fovYRadians*.5f),aspect=float(width)/height;
    std::vector<CameraRay> rays; rays.reserve(width*height);
    for(uint32_t y=0;y<height;++y) for(uint32_t x=0;x<width;++x) {
        const float nx=(float(x)+.5f)/width*2.f-1.f;
        const float ny=1.f-(float(y)+.5f)/height*2.f;
        rays.push_back({pack(eye),pack(norm(forward+right*(nx*aspect*fov)+up*(ny*fov)))});
    }
    return rays;
}

void appendMesh(const boo::Bmesh& mesh,const float* rows,bool cathedral,
                std::vector<Vertex>& vertices,std::vector<uint32_t>& indices) {
    const uint32_t offset=static_cast<uint32_t>(vertices.size());
    for(const auto& v:mesh.vertices) {
        const float* p=v.positionMaterial; const float* n=v.normalPart;
        const Vec3 pos{rows[0]*p[0]+rows[1]*p[1]+rows[2]*p[2]+rows[3],
                       rows[4]*p[0]+rows[5]*p[1]+rows[6]*p[2]+rows[7],
                       rows[8]*p[0]+rows[9]*p[1]+rows[10]*p[2]+rows[11]};
        const Vec3 normal=norm(Vec3{rows[0]*n[0]+rows[1]*n[1]+rows[2]*n[2],
                                    rows[4]*n[0]+rows[5]*n[1]+rows[6]*n[2],
                                    rows[8]*n[0]+rows[9]*n[1]+rows[10]*n[2]});
        vertices.push_back({pack(pos),pack(normal,p[3])});
    }
    for(const auto& sub:mesh.submeshes) {
        // At 48s the full film selects cathedral mirror and enamel parts 200..215.
        if(cathedral && (sub.part<200u || sub.part>215u)) continue;
        for(uint32_t i=0;i<sub.indexCount;++i) indices.push_back(offset+mesh.indices[sub.firstIndex+i]);
    }
}

struct Frame { std::vector<uint8_t> pixels; std::vector<PixelInfo> info; double gpuMs; };

int run(const char* orchidPath,const char* cathedralPath,const char* libraryPath,const char* outputPath) {
    boo::Bmesh orchid,cathedral; std::string why;
    if(!boo::loadBmesh(orchidPath,orchid,&why)) throw std::runtime_error(why);
    if(!boo::loadBmesh(cathedralPath,cathedral,&why)) throw std::runtime_error(why);
    std::vector<Vertex> vertices; std::vector<uint32_t> indices;
    float model[12]; const float position[3]{0,5.85f,5.5f};
    boo::writeModelTransform(model,position,-0.10f,0,0,1.05f);
    appendMesh(orchid,model,false,vertices,indices);
    const float identity[12]{1,0,0,0,0,1,0,0,0,0,1,0};
    appendMesh(cathedral,identity,true,vertices,indices);
    require(!indices.empty() && indices.size()%3==0,"No valid geometry");
    const auto rays=cameraRays();
    const Vec3 light=norm(Vec3{0.55f,0.8f,-0.6f});
    id<MTLDevice> device=MTLCreateSystemDefaultDevice();
    require(device && device.supportsRaytracing,"Metal ray tracing unavailable");
    id<MTLCommandQueue> queue=[device newCommandQueue];
    id<MTLBuffer> vb=[device newBufferWithBytes:vertices.data() length:vertices.size()*sizeof(Vertex) options:MTLResourceStorageModeShared];
    id<MTLBuffer> ib=[device newBufferWithBytes:indices.data() length:indices.size()*sizeof(uint32_t) options:MTLResourceStorageModeShared];
    id<MTLBuffer> rb=[device newBufferWithBytes:rays.data() length:rays.size()*sizeof(CameraRay) options:MTLResourceStorageModeShared];
    id<MTLBuffer> metadata=[device newBufferWithLength:rays.size()*sizeof(PixelInfo) options:MTLResourceStorageModeShared];
    require(queue && vb && ib && rb && metadata,"Metal buffer allocation failed");
    MTLAccelerationStructureTriangleGeometryDescriptor* tri=[MTLAccelerationStructureTriangleGeometryDescriptor descriptor];
    tri.vertexBuffer=vb; tri.vertexStride=sizeof(Vertex); tri.indexBuffer=ib; tri.indexType=MTLIndexTypeUInt32; tri.triangleCount=indices.size()/3;
    MTLPrimitiveAccelerationStructureDescriptor* desc=[MTLPrimitiveAccelerationStructureDescriptor descriptor]; desc.geometryDescriptors=@[tri];
    const MTLAccelerationStructureSizes sizes=[device accelerationStructureSizesWithDescriptor:desc];
    id<MTLAccelerationStructure> as=[device newAccelerationStructureWithSize:sizes.accelerationStructureSize];
    id<MTLBuffer> scratch=[device newBufferWithLength:sizes.buildScratchBufferSize options:MTLResourceStorageModePrivate];
    id<MTLCommandBuffer> build=[queue commandBuffer]; id<MTLAccelerationStructureCommandEncoder> enc=[build accelerationStructureCommandEncoder];
    require(as && scratch && build && enc,"Acceleration structure allocation failed");
    [enc buildAccelerationStructure:as descriptor:desc scratchBuffer:scratch scratchBufferOffset:0]; [enc endEncoding]; [build commit]; [build waitUntilCompleted];
    require(build.status==MTLCommandBufferStatusCompleted,"Acceleration structure build failed");
    NSError* error=nil;
    id<MTLLibrary> library=[device newLibraryWithURL:[NSURL fileURLWithPath:[NSString stringWithUTF8String:libraryPath]] error:&error];
    id<MTLFunction> function=[library newFunctionWithName:@"renderShadow"];
    id<MTLComputePipelineState> pipeline=function ? [device newComputePipelineStateWithFunction:function error:&error] : nil;
    require(pipeline,"Shadow compute pipeline failed");
    auto frame=[&](bool shadows)->Frame {
        MTLTextureDescriptor* texDesc=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:width height:height mipmapped:NO];
        texDesc.storageMode=MTLStorageModeShared; texDesc.usage=MTLTextureUsageShaderWrite;
        id<MTLTexture> texture=[device newTextureWithDescriptor:texDesc];
        id<MTLCommandBuffer> command=[queue commandBuffer]; id<MTLComputeCommandEncoder> compute=[command computeCommandEncoder];
        require(texture && command && compute,"Shadow frame allocation failed");
        const Params params{width,height,shadows?1u:0u,0u,pack(light)};
        [compute setComputePipelineState:pipeline]; [compute setAccelerationStructure:as atBufferIndex:0];
        [compute setBuffer:vb offset:0 atIndex:1]; [compute setBuffer:ib offset:0 atIndex:2];
        [compute setBuffer:rb offset:0 atIndex:3]; [compute setBuffer:metadata offset:0 atIndex:4];
        [compute setBytes:&params length:sizeof(params) atIndex:5]; [compute setTexture:texture atIndex:0];
        [compute dispatchThreads:MTLSizeMake(rays.size(),1,1) threadsPerThreadgroup:MTLSizeMake(64,1,1)];
        [compute endEncoding]; [command commit]; [command waitUntilCompleted];
        require(command.status==MTLCommandBufferStatusCompleted,"Shadow render failed");
        Frame result{{},{},(command.GPUEndTime-command.GPUStartTime)*1000};
        result.pixels.resize(width*height*4); result.info.resize(rays.size());
        [texture getBytes:result.pixels.data() bytesPerRow:width*4 fromRegion:MTLRegionMake2D(0,0,width,height) mipmapLevel:0];
        std::copy_n(static_cast<const PixelInfo*>(metadata.contents),rays.size(),result.info.begin());
        return result;
    };
    const Frame unshadowed=frame(false), shadowed=frame(true);
    std::array<size_t,5> categories{}; size_t changed=0;
    for(size_t i=0;i<rays.size();++i) {
        const auto& v=shadowed.info[i];
        require(v.kind<=2 && v.shadow<=1,"Invalid GPU pixel metadata");
        const size_t category=v.kind==0 ? 0 : (v.kind==1 ? (v.shadow?2:1) : (v.shadow?4:3));
        ++categories[category];
        const size_t p=i*4;
        if(unshadowed.pixels[p]!=shadowed.pixels[p] || unshadowed.pixels[p+1]!=shadowed.pixels[p+1] || unshadowed.pixels[p+2]!=shadowed.pixels[p+2]) ++changed;
    }
    require(changed>50,"Shadows did not visibly change enough pixels");
    // Validate spatially distributed pixels in every category that the GPU rendered.
    std::array<size_t,5> checked{},seen{}; size_t total=0; float largest=0.f;
    for(size_t i=0;i<rays.size();++i) {
        const PixelInfo gpu=shadowed.info[i];
        const size_t category=gpu.kind==0 ? 0 : (gpu.kind==1 ? (gpu.shadow?2:1) : (gpu.shadow?4:3));
        const size_t position=seen[category]++;
        if(checked[category]>=16) continue;
        if(position < (2*checked[category]+1)*categories[category]/32) continue;
        const Vec3 origin=xyz(rays[i].origin), direction=xyz(rays[i].direction);
        const Hit hit=cpuTrace(origin,direction,vertices,indices);
        float distance=hit.distance; uint32_t kind=distance<10000.f?1u:0u;
        if(direction.y < -0.00001f) {
            const float ground=(2.64f-origin.y)/direction.y;
            if(ground>0.001f && ground<distance) { distance=ground; kind=2; }
        }
        if(kind!=gpu.kind) { std::fprintf(stderr,"Primary kind mismatch pixel %zu CPU %u GPU %u\n",i,kind,gpu.kind); return 1; }
        if(kind) {
            const float delta=std::abs(distance-gpu.distance);
            if(delta>std::max(.001f,distance*.0001f)) { std::fprintf(stderr,"Distance mismatch pixel %zu CPU %.7f GPU %.7f\n",i,distance,gpu.distance); return 1; }
            largest=std::max(largest,delta);
            const Vec3 point=origin+direction*distance;
            const bool blocked=cpuTrace(point+light*.002f,light,vertices,indices).distance<10000.f;
            if(uint32_t(blocked)!=gpu.shadow) { std::fprintf(stderr,"Shadow mismatch pixel %zu CPU %d GPU %u\n",i,blocked,gpu.shadow); return 1; }
        }
        ++checked[category]; ++total;
    }
    require(total==80 && std::all_of(checked.begin(),checked.end(),[](size_t n){return n==16;}),
            "Insufficient CPU/GPU hit/shadow coverage");
    NSBitmapImageRep* bitmap=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:nil pixelsWide:width pixelsHigh:height bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:width*4 bitsPerPixel:32];
    require(bitmap && bitmap.bitmapData,"Could not create image");
    std::copy(shadowed.pixels.begin(),shadowed.pixels.end(),bitmap.bitmapData);
    NSData* png=[bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    require(png && [png writeToFile:[NSString stringWithUTF8String:outputPath] atomically:YES],"Could not write PNG");
    std::printf("%s | 48s authored camera | orchid CRC %08x + cathedral CRC %08x | %zu selected triangles\n",device.name.UTF8String,orchid.sourcePayloadCrc,cathedral.sourcePayloadCrc,indices.size()/3);
    std::printf("GPU pixel categories: background %zu, mesh lit %zu, mesh shadow %zu, receiver lit %zu, receiver shadow %zu; %zu changed with shadows\n",categories[0],categories[1],categories[2],categories[3],categories[4],changed);
    std::printf("PASS %zu independent CPU/GPU primary and shadow checks [%zu,%zu,%zu,%zu,%zu]; max primary distance delta %.7f\n",total,checked[0],checked[1],checked[2],checked[3],checked[4],largest);
    std::printf("GPU acceleration build %.3f ms; 640x360 diagnostic frames: shadows off %.3f ms, on %.3f ms; image %s\n",(build.GPUEndTime-build.GPUStartTime)*1000,unshadowed.gpuMs,shadowed.gpuMs,outputPath);
    return 0;
}
}

int main(int argc,char** argv) {
    @autoreleasepool {
        if(argc!=5) { std::fprintf(stderr,"Usage: shadow-probe orchid cathedral library output.png\n"); return 2; }
        try { return run(argv[1],argv[2],argv[3],argv[4]); }
        catch(const std::exception& e) { std::fprintf(stderr,"Shadow probe failed: %s\n",e.what()); return 1; }
    }
}
