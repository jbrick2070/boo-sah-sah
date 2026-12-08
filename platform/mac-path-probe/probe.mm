#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include "boo/bmesh.hpp"
#include "boo/btex.hpp"
#include "boo/m1_scene.hpp"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <stdexcept>
#include <string>
#include <vector>

namespace boo { void startupReading(const std::filesystem::path&) {} void startupAssetLoaded(const std::filesystem::path&) {} }
namespace {
constexpr uint32_t width=160,height=90;
constexpr float pi=3.14159265358979323846f;
struct Vec3 { float x,y,z; };
struct alignas(16) Vec4 { float x,y,z,w; };
struct CameraRay { Vec4 origin,direction; };
struct PathOutput { Vec4 color; float primaryDistance,firstDistance; uint32_t flags,padding; };
struct PathParams { uint32_t width,height,temporalFrames,pathsPerFrame,frameOffset,sourceMode; };
static_assert(sizeof(Vec4)==16 && sizeof(PathOutput)==32 && sizeof(CameraRay)==32);
Vec3 operator+(Vec3 a,Vec3 b) { return {a.x+b.x,a.y+b.y,a.z+b.z}; }
Vec3 operator-(Vec3 a,Vec3 b) { return {a.x-b.x,a.y-b.y,a.z-b.z}; }
Vec3 operator*(Vec3 a,float s) { return {a.x*s,a.y*s,a.z*s}; }
Vec3 operator*(Vec3 a,Vec3 b) { return {a.x*b.x,a.y*b.y,a.z*b.z}; }
float dot(Vec3 a,Vec3 b) { return a.x*b.x+a.y*b.y+a.z*b.z; }
Vec3 cross(Vec3 a,Vec3 b) { return {a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x}; }
Vec3 norm(Vec3 a) { return a*(1.f/std::sqrt(dot(a,a))); }
Vec3 xyz(Vec4 a) { return {a.x,a.y,a.z}; }
Vec4 pack(Vec3 a) { return {a.x,a.y,a.z,0}; }
void require(bool ok,const char* reason) { if(!ok) throw std::runtime_error(reason); }

struct Hit { float distance=3200.f; uint32_t primitive=0; };
Hit cpuTrace(Vec3 origin,Vec3 direction,float minimum,const std::vector<Vec4>& vertices,const std::vector<uint32_t>& indices) {
    Hit closest;
    for(size_t i=0;i<indices.size();i+=3) {
        const Vec3 a=xyz(vertices[indices[i]]),b=xyz(vertices[indices[i+1]]),c=xyz(vertices[indices[i+2]]);
        const Vec3 e1=b-a,e2=c-a,p=cross(direction,e2); const float det=dot(e1,p);
        if(std::abs(det)<1e-9f) continue;
        const float inverse=1.f/det; const Vec3 t=origin-a; const float u=dot(t,p)*inverse;
        if(u<0.f || u>1.f) continue;
        const Vec3 q=cross(t,e1); const float v=dot(direction,q)*inverse;
        if(v<0.f || u+v>1.f) continue;
        const float d=dot(e2,q)*inverse;
        if(d>=minimum && d<closest.distance) { closest.distance=d; closest.primitive=uint32_t(i/3); }
    }
    return closest;
}
Vec3 cpuNormal(const Hit& h,Vec3 incoming,const std::vector<Vec4>& vertices,const std::vector<uint32_t>& indices) {
    const size_t i=size_t(h.primitive)*3;
    const Vec3 a=xyz(vertices[indices[i]]),b=xyz(vertices[indices[i+1]]),c=xyz(vertices[indices[i+2]]);
    Vec3 n=norm(cross(b-a,c-a)); if(dot(n,incoming)>0) n=n*(-1.f); return n;
}
float cpuRandom(uint32_t& state) {
    state=state*747796405u+2891336453u;
    const uint32_t word=((state>>((state>>28u)+4u))^state)*277803737u;
    return float((word^(word>>22u))>>8u)*(1.f/16777216.f);
}
Vec3 cpuDirection(Vec3 n,uint32_t& seed) {
    const float radius2=cpuRandom(seed),phi=2.f*pi*cpuRandom(seed);
    const Vec3 up=std::abs(n.y)<.94f ? Vec3{0,1,0} : Vec3{1,0,0};
    const Vec3 tangent=norm(cross(up,n)),bitangent=cross(n,tangent);
    return n*std::sqrt(1.f-radius2)+(tangent*std::cos(phi)+bitangent*std::sin(phi))*std::sqrt(radius2);
}
Vec3 cpuEnvironment(Vec3 d) { return Vec3{.10f,.14f,.22f}+Vec3{.20f,.25f,.36f}*std::max(d.y,0.f); }
PathOutput cpuOne(uint32_t pixel,const CameraRay& camera,const std::vector<Vec4>& vertices,const std::vector<uint32_t>& indices,
                  uint32_t temporalFrame=0,uint32_t pathIndex=0) {
    const Vec3 eye=xyz(camera.origin),dir=xyz(camera.direction); const Hit primary=cpuTrace(eye,dir,.001f,vertices,indices);
    if(primary.distance>=3200.f) { const Vec3 env=cpuEnvironment(dir); return {{env.x,env.y,env.z,1},-1,-1,0,0}; }
    const Vec3 n=cpuNormal(primary,dir,vertices,indices);
    const Vec3 origin=eye+dir*primary.distance+n*.010f;
    uint32_t seed=pixel^(temporalFrame*1597334677u)^(pathIndex*277803737u);
    const Vec3 bounce=cpuDirection(n,seed); const Hit hit=cpuTrace(origin,bounce,.008f,vertices,indices);
    uint32_t flags=1; float bounceDistance=-1; Vec3 value{};
    if(hit.distance>=3200.f) value=cpuEnvironment(bounce);
    else {
        flags|=2u; bounceDistance=hit.distance;
        const Vec3 position=origin+bounce*hit.distance, normal=cpuNormal(hit,bounce,vertices,indices),next=position+normal*.012f;
        const Vec3 rho=Vec3{.65f,.55f,.40f}*(.96f*(1.f-.20f)), key=norm(Vec3{.35f,.8f,-.4f}), keyRad{2.f,1.7f,1.4f};
        const float cosine=std::max(dot(normal,key),0.f);
        if(cosine>0.f) {
            flags|=8u; const bool blocked=cpuTrace(next,key,.016f,vertices,indices).distance<3200.f;
            if(blocked) flags|=4u; else value=value+rho*keyRad*(cosine/pi);
        }
        const Vec3 continuation=cpuDirection(normal,seed);
        const bool blocked=cpuTrace(next,continuation,.016f,vertices,indices).distance<3200.f;
        if(blocked) flags|=16u; else value=value+rho*cpuEnvironment(continuation);
    }
    return {{value.x,value.y,value.z,1},primary.distance,bounceDistance,flags,0};
}

void append(const boo::Bmesh& mesh,const float* rows,bool cathedral,std::vector<Vec4>& vertices,std::vector<uint32_t>& indices,std::vector<std::array<float,2>>& uvs,std::vector<uint32_t>& materials) {
    const uint32_t base=static_cast<uint32_t>(vertices.size());
    for(const auto& v:mesh.vertices) {
        const float* p=v.positionMaterial;
        uvs.push_back({v.uvThicknessRoughness[0],v.uvThicknessRoughness[1]});
        vertices.push_back({rows[0]*p[0]+rows[1]*p[1]+rows[2]*p[2]+rows[3],rows[4]*p[0]+rows[5]*p[1]+rows[6]*p[2]+rows[7],rows[8]*p[0]+rows[9]*p[1]+rows[10]*p[2]+rows[11],0});
    }
    for(const auto& sub:mesh.submeshes) {
        if(cathedral && (sub.part<200u || sub.part>215u)) continue;
        for(uint32_t i=0;i<sub.indexCount;++i) { indices.push_back(base+mesh.indices[sub.firstIndex+i]); if(i%3==0) materials.push_back(sub.material); }
    }
}
std::vector<CameraRay> cameraRays(uint32_t w=width,uint32_t h=height) {
    const auto c=boo::evaluateShowCamera(boo::ShowVisualMode::FullFilm360s,48*48000,48000);
    const Vec3 eye{c.eye[0],c.eye[1],c.eye[2]},forward=norm(Vec3{c.target[0],c.target[1],c.target[2]}-eye);
    const Vec3 right=norm(cross(Vec3{c.up[0],c.up[1],c.up[2]},forward)),up=cross(forward,right);
    const float half=std::tan(c.fovYRadians*.5f),aspect=float(w)/h;
    std::vector<CameraRay> result; result.reserve(size_t(w)*h);
    for(uint32_t y=0;y<h;++y) for(uint32_t x=0;x<w;++x) {
        const float nx=(float(x)+.5f)/w*2.f-1.f,ny=1.f-(float(y)+.5f)/h*2.f;
        result.push_back({pack(eye),pack(norm(forward+right*(nx*aspect*half)+up*(ny*half)))});
    }
    return result;
}

void savePng(const std::vector<PathOutput>& pixels,const std::string& path) {
    NSBitmapImageRep* image=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:nil pixelsWide:width pixelsHigh:height bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:width*4 bitsPerPixel:32];
    require(image && image.bitmapData,"Could not allocate path image");
    for(size_t i=0;i<pixels.size();++i) {
        const auto p=pixels[i].color;
        image.bitmapData[4*i]=uint8_t(std::pow(std::clamp(p.x,0.f,1.f),1.f/2.2f)*255);
        image.bitmapData[4*i+1]=uint8_t(std::pow(std::clamp(p.y,0.f,1.f),1.f/2.2f)*255);
        image.bitmapData[4*i+2]=uint8_t(std::pow(std::clamp(p.z,0.f,1.f),1.f/2.2f)*255); image.bitmapData[4*i+3]=255;
    }
    NSData* png=[image representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    require(png && [png writeToFile:[NSString stringWithUTF8String:path.c_str()] atomically:YES],"Could not write path image");
}

int run(const char* assetRoot,const char* libraryPath,const char* outputPath) {
    const std::filesystem::path root(assetRoot); boo::Bmesh orchid,cathedral; std::string error;
    if(!boo::loadBmesh(root/"meshes/glass_orchid_hero.bmesh",orchid,&error)) throw std::runtime_error(error);
    if(!boo::loadBmesh(root/"meshes/enamel_cathedral.bmesh",cathedral,&error)) throw std::runtime_error(error);
    std::vector<Vec4> vertices; std::vector<uint32_t> indices,materials; std::vector<std::array<float,2>> uvs;
    float model[12]; const float position[3]{0,5.85f,5.5f}; boo::writeModelTransform(model,position,-.10f,0,0,1.05f);
    append(orchid,model,false,vertices,indices,uvs,materials); const float identity[12]{1,0,0,0,0,1,0,0,0,0,1,0}; append(cathedral,identity,true,vertices,indices,uvs,materials);
    const auto rays=cameraRays(); id<MTLDevice> device=MTLCreateSystemDefaultDevice(); id<MTLCommandQueue> queue=[device newCommandQueue];
    require(device && queue && device.supportsRaytracing,"Metal ray tracing unavailable");
    id<MTLBuffer> vb=[device newBufferWithBytes:vertices.data() length:vertices.size()*sizeof(Vec4) options:MTLResourceStorageModeShared];
    id<MTLBuffer> uvBuffer=[device newBufferWithBytes:uvs.data() length:uvs.size()*sizeof(uvs[0]) options:MTLResourceStorageModeShared];
    id<MTLBuffer> materialBuffer=[device newBufferWithBytes:materials.data() length:materials.size()*sizeof(uint32_t) options:MTLResourceStorageModeShared];
    id<MTLBuffer> ib=[device newBufferWithBytes:indices.data() length:indices.size()*sizeof(uint32_t) options:MTLResourceStorageModeShared];
    id<MTLBuffer> rb=[device newBufferWithBytes:rays.data() length:rays.size()*sizeof(CameraRay) options:MTLResourceStorageModeShared];
    id<MTLBuffer> output=[device newBufferWithLength:rays.size()*sizeof(PathOutput) options:MTLResourceStorageModeShared];
    require(vb && ib && rb && output && uvBuffer && materialBuffer,"Could not allocate path buffers");
    auto loadTexture=[&](const char* filename,uint32_t format,MTLPixelFormat pixelFormat) -> id<MTLTexture> {
        boo::Btex source; std::string why;
        if(!boo::loadBtex(root/"textures"/filename,source,&why)) throw std::runtime_error(why);
        require(source.dxgiFormat==format && !source.proceduralFallback,"Unexpected original texture format or fallback");
        MTLTextureDescriptor* td=[MTLTextureDescriptor new]; td.textureType=MTLTextureType2DArray;
        td.pixelFormat=pixelFormat; td.width=source.width; td.height=source.height; td.arrayLength=source.arraySize;
        td.mipmapLevelCount=source.mipCount; td.storageMode=MTLStorageModeShared; td.usage=MTLTextureUsageShaderRead;
        id<MTLTexture> tex=[device newTextureWithDescriptor:td]; require(tex,"Original texture allocation failed");
        for(uint32_t slice=0;slice<source.arraySize;++slice) for(uint32_t mip=0;mip<source.mipCount;++mip) {
            const auto& sub=source.subresources[slice*source.mipCount+mip];
            [tex replaceRegion:MTLRegionMake2D(0,0,sub.width,sub.height) mipmapLevel:mip slice:slice
                    withBytes:source.payload.data()+sub.byteOffset bytesPerRow:sub.rowBytes bytesPerImage:sub.byteSize];
        }
        return tex;
    };
    id<MTLTexture> albedo=loadTexture("pbr_albedo_alpha.btex",99,MTLPixelFormatBC7_RGBAUnorm_sRGB);
    id<MTLTexture> ormt=loadTexture("pbr_ormt.btex",98,MTLPixelFormatBC7_RGBAUnorm);
    id<MTLTexture> environment=loadTexture("pbr_ibl_env.btex",10,MTLPixelFormatRGBA16Float);
    require(albedo.arrayLength>=42 && ormt.arrayLength>=42 && environment.arrayLength>=3 && environment.mipmapLevelCount>=9,"Original texture array layout mismatch");
    MTLSamplerDescriptor* sd=[MTLSamplerDescriptor new]; sd.minFilter=MTLSamplerMinMagFilterLinear;
    sd.magFilter=MTLSamplerMinMagFilterLinear; sd.mipFilter=MTLSamplerMipFilterLinear;
    sd.sAddressMode=MTLSamplerAddressModeRepeat; sd.tAddressMode=MTLSamplerAddressModeRepeat;
    id<MTLSamplerState> materialSampler=[device newSamplerStateWithDescriptor:sd];
    sd.tAddressMode=MTLSamplerAddressModeClampToEdge; id<MTLSamplerState> envSampler=[device newSamplerStateWithDescriptor:sd];
    require(materialSampler && envSampler,"Texture samplers unavailable");
    auto bindTextures=[&](id<MTLComputeCommandEncoder> encoder) {
        [encoder setBuffer:uvBuffer offset:0 atIndex:6]; [encoder setBuffer:materialBuffer offset:0 atIndex:7];
        [encoder setTexture:albedo atIndex:0]; [encoder setTexture:ormt atIndex:1]; [encoder setTexture:environment atIndex:2];
        [encoder setSamplerState:materialSampler atIndex:0]; [encoder setSamplerState:envSampler atIndex:1];
    };
    // Compare hardware BC7 filtered samples with independent scalar bilinear and
    // mip interpolation. Metal decodes BC7 texels; interpolation is CPU-side.
    struct TextureRequest { float u,v,lod; uint32_t material; };
    std::vector<TextureRequest> requests;
    for(size_t k=0;k<32;++k) {
        size_t tri=(k*7919u)%materials.size(); const auto uv=uvs[indices[tri*3]];
        requests.push_back({uv[0]+.137f,uv[1]-.219f,1.f+float(k%6)+.37f,std::min(materials[tri],41u)});
    }
    NSError* testError=nil;
    id<MTLLibrary> testLibrary=[device newLibraryWithURL:[NSURL fileURLWithPath:[NSString stringWithUTF8String:libraryPath]] error:&testError];
    id<MTLComputePipelineState> testPipeline=[device newComputePipelineStateWithFunction:[testLibrary newFunctionWithName:@"verifyMaterialSampling"] error:&testError];
    require(testPipeline,"Material sampling verification pipeline failed");
    id<MTLBuffer> requestsBuffer=[device newBufferWithBytes:requests.data() length:requests.size()*sizeof(TextureRequest) options:MTLResourceStorageModeShared];
    id<MTLBuffer> testOutput=[device newBufferWithLength:requests.size()*18*sizeof(Vec4) options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> testCommand=[queue commandBuffer]; id<MTLComputeCommandEncoder> te=[testCommand computeCommandEncoder];
    [te setComputePipelineState:testPipeline]; [te setBuffer:requestsBuffer offset:0 atIndex:0]; [te setBuffer:testOutput offset:0 atIndex:1];
    [te setTexture:albedo atIndex:0]; [te setTexture:ormt atIndex:1]; [te setSamplerState:materialSampler atIndex:0];
    [te dispatchThreads:MTLSizeMake(requests.size(),1,1) threadsPerThreadgroup:MTLSizeMake(32,1,1)];
    [te endEncoding]; [testCommand commit]; [testCommand waitUntilCompleted];
    require(testCommand.status==MTLCommandBufferStatusCompleted,"Material sampling verification command failed");
    const auto* decoded=static_cast<const Vec4*>(testOutput.contents); float materialError=0;
    for(size_t i=0;i<requests.size();++i) for(uint32_t texture=0;texture<2;++texture) {
        const auto& r=requests[i]; const uint32_t mip=uint32_t(std::floor(r.lod)); const Vec4* raw=decoded+i*18+texture*9;
        for(uint32_t channel=0;channel<3;++channel) {
            float filtered[2];
            for(uint32_t m=0;m<2;++m) {
                const float w=float(std::max(NSUInteger(1),albedo.width>>(mip+m))),h=float(std::max(NSUInteger(1),albedo.height>>(mip+m)));
                const float x=r.u*w-.5f,y=r.v*h-.5f,fx=x-std::floor(x),fy=y-std::floor(y);
                auto channelValue=[&](uint32_t j){ const Vec4& v=raw[1+m*4+j]; return channel==0?v.x:(channel==1?v.y:v.z); };
                filtered[m]=(channelValue(0)*(1-fx)+channelValue(1)*fx)*(1-fy)+(channelValue(2)*(1-fx)+channelValue(3)*fx)*fy;
            }
            const float expected=filtered[0]*(1.f-(r.lod-mip))+filtered[1]*(r.lod-mip);
            const float actual=channel==0?raw[0].x:(channel==1?raw[0].y:raw[0].z);
            materialError=std::max(materialError,std::abs(expected-actual));
        }
    }
    require(materialError<.005f,"Material sampling differs from scalar interpolation");
    std::printf("PASS %zu authored UV/material samples: Metal BC7 decode, CPU linear/mip interpolation, max error %.7f\n",requests.size(),materialError);
    MTLAccelerationStructureTriangleGeometryDescriptor* tri=[MTLAccelerationStructureTriangleGeometryDescriptor descriptor];
    tri.vertexBuffer=vb; tri.vertexStride=sizeof(Vec4); tri.indexBuffer=ib; tri.indexType=MTLIndexTypeUInt32; tri.triangleCount=indices.size()/3;
    MTLPrimitiveAccelerationStructureDescriptor* desc=[MTLPrimitiveAccelerationStructureDescriptor descriptor]; desc.geometryDescriptors=@[tri];
    const auto sizes=[device accelerationStructureSizesWithDescriptor:desc];
    id<MTLAccelerationStructure> as=[device newAccelerationStructureWithSize:sizes.accelerationStructureSize];
    id<MTLBuffer> scratch=[device newBufferWithLength:sizes.buildScratchBufferSize options:MTLResourceStorageModePrivate];
    id<MTLCommandBuffer> build=[queue commandBuffer]; id<MTLAccelerationStructureCommandEncoder> be=[build accelerationStructureCommandEncoder];
    require(as && scratch && build && be,"Could not build acceleration structure");
    [be buildAccelerationStructure:as descriptor:desc scratchBuffer:scratch scratchBufferOffset:0]; [be endEncoding]; [build commit]; [build waitUntilCompleted];
    require(build.status==MTLCommandBufferStatusCompleted,"Acceleration structure build failed");
    NSError* nsError=nil; id<MTLLibrary> library=[device newLibraryWithURL:[NSURL fileURLWithPath:[NSString stringWithUTF8String:libraryPath]] error:&nsError];
    id<MTLFunction> function=[library newFunctionWithName:@"diffusePath"];
    id<MTLComputePipelineState> pipeline=function?[device newComputePipelineStateWithFunction:function error:&nsError]:nil; require(pipeline,"Path compute pipeline failed");
    auto render=[&](uint32_t temporalFrames,bool readback,uint32_t frameOffset=0,uint32_t pathsPerFrame=1,bool sourceMode=false)->std::pair<std::vector<PathOutput>,double> {
        id<MTLCommandBuffer> command=[queue commandBuffer]; id<MTLComputeCommandEncoder> encoder=[command computeCommandEncoder];
        require(command && encoder,"Path command allocation failed"); const PathParams params{width,height,temporalFrames,pathsPerFrame,frameOffset,uint32_t(sourceMode)};
        [encoder setComputePipelineState:pipeline]; [encoder setAccelerationStructure:as atBufferIndex:0]; bindTextures(encoder);
        [encoder setBuffer:vb offset:0 atIndex:1]; [encoder setBuffer:ib offset:0 atIndex:2]; [encoder setBuffer:rb offset:0 atIndex:3];
        [encoder setBuffer:output offset:0 atIndex:4]; [encoder setBytes:&params length:sizeof(params) atIndex:5];
        [encoder dispatchThreads:MTLSizeMake(rays.size(),1,1) threadsPerThreadgroup:MTLSizeMake(32,1,1)];
        [encoder endEncoding]; [command commit]; [command waitUntilCompleted]; require(command.status==MTLCommandBufferStatusCompleted,"Path GPU command failed");
        std::vector<PathOutput> pixels;
        if(readback) { const auto* p=static_cast<const PathOutput*>(output.contents); pixels.assign(p,p+rays.size()); }
        return {std::move(pixels),(command.GPUEndTime-command.GPUStartTime)*1000};
    };
    auto one=render(1,true).first;
    std::array<size_t,3> categories{},seen{},checked{};
    for(const auto& p:one) { const size_t c=(p.flags&1u)==0 ? 0 : ((p.flags&2u)==0 ? 1 : 2); ++categories[c]; }
    require(std::all_of(categories.begin(),categories.end(),[](size_t n){return n>=16;}),"Insufficient primary/miss/bounce coverage");
    float maxError=0,maxDistance=0; size_t keyVisible=0,keyBlocked=0,continuationVisible=0,continuationBlocked=0;
    for(size_t i=0;i<one.size();++i) {
        const auto& gpu=one[i]; const size_t c=(gpu.flags&1u)==0 ? 0 : ((gpu.flags&2u)==0 ? 1 : 2),position=seen[c]++;
        if(checked[c]>=16 || position<(2*checked[c]+1)*categories[c]/32) continue;
        const auto cpu=cpuOne(uint32_t(i),rays[i],vertices,indices);
        if(cpu.flags!=gpu.flags) { std::fprintf(stderr,"Path flags mismatch pixel %zu CPU %u GPU %u\n",i,cpu.flags,gpu.flags); return 1; }
        if(cpu.flags&2u) {
            if(cpu.flags&8u) { if(cpu.flags&4u) ++keyBlocked; else ++keyVisible; }
            if(cpu.flags&16u) ++continuationBlocked; else ++continuationVisible;
        }
        if(cpu.primaryDistance>=0) maxDistance=std::max(maxDistance,std::abs(cpu.primaryDistance-gpu.primaryDistance));
        if(cpu.firstDistance>=0) maxDistance=std::max(maxDistance,std::abs(cpu.firstDistance-gpu.firstDistance));
        const std::array<float,3> a{cpu.color.x,cpu.color.y,cpu.color.z},b{gpu.color.x,gpu.color.y,gpu.color.z};
        for(size_t k=0;k<3;++k) { const float d=std::abs(a[k]-b[k]);
            if(!std::isfinite(d) || d>.003f) { std::fprintf(stderr,"Path mismatch pixel %zu channel %zu CPU %.7f GPU %.7f\n",i,k,a[k],b[k]); return 1; }
            maxError=std::max(maxError,d); }
        ++checked[c];
    }
    require(std::all_of(checked.begin(),checked.end(),[](size_t n){return n==16;}),"CPU reference sample incomplete");
    require(keyVisible && keyBlocked && continuationVisible && continuationBlocked,"CPU sample did not exercise visible and blocked secondary rays");
    require(maxDistance<.003f,"CPU/GPU path distance differs");
    const auto high=render(1,true,7,4).first, highRepeat=render(1,true,7,4).first;
    require(high.size()==highRepeat.size() && std::equal(high.begin(),high.end(),highRepeat.begin(),[](const PathOutput& a,const PathOutput& b) {
        return a.color.x==b.color.x && a.color.y==b.color.y && a.color.z==b.color.z &&
               a.primaryDistance==b.primaryDistance && a.firstDistance==b.firstDistance && a.flags==b.flags;
    }),"Repeated four-path frame is not deterministic");
    size_t checkedHigh=0,seenHit=0; const size_t hits=categories[1]+categories[2];
    for(size_t i=0;i<high.size();++i) {
        if(!(high[i].flags&1u)) continue;
        const size_t position=seenHit++;
        if(checkedHigh>=16 || position<(2*checkedHigh+1)*hits/32) continue;
        Vec3 expected{};
        for(uint32_t path=0;path<4;++path) {
            const auto sample=cpuOne(uint32_t(i),rays[i],vertices,indices,7,path);
            expected=expected+Vec3{sample.color.x,sample.color.y,sample.color.z}*.25f;
            if(path==0 && sample.flags!=high[i].flags) throw std::runtime_error("Four-path source seed flags differ from CPU");
        }
        const Vec3 actual{high[i].color.x,high[i].color.y,high[i].color.z};
        const float d=std::max({std::abs(expected.x-actual.x),std::abs(expected.y-actual.y),std::abs(expected.z-actual.z)});
        if(!std::isfinite(d) || d>.003f) throw std::runtime_error("Four-path GPU average differs from CPU");
        maxError=std::max(maxError,d); ++checkedHigh;
    }
    require(checkedHigh==16,"Four-path CPU reference coverage incomplete");
    const std::array<uint32_t,5> spp{1,4,16,64,256}; std::array<std::vector<PathOutput>,5> frames;
    frames[0]=render(1,true,0,1,true).first;
    const auto sourceRepeat=render(1,true,0,1,true).first;
    size_t changed=0, sourceHits=0;
    for(size_t i=0;i<frames[0].size();++i) {
        const auto& a=frames[0][i]; const auto& b=sourceRepeat[i];
        require(std::isfinite(a.color.x) && std::isfinite(a.color.y) && std::isfinite(a.color.z),"Source material path returned non-finite color");
        require(a.color.x==b.color.x && a.color.y==b.color.y && a.color.z==b.color.z,"Source material path is not deterministic");
        if(a.flags&2u) { ++sourceHits; if(std::abs(a.color.x-one[i].color.x)>.0001f || std::abs(a.color.y-one[i].color.y)>.0001f || std::abs(a.color.z-one[i].color.z)>.0001f) ++changed; }
    }
    require(sourceHits>100 && changed>100,"Source material paths did not exercise changed lighting");
    std::printf("PASS source-input frame deterministic and finite; %zu/%zu bounce-hit pixels differ from diagnostic input\n",changed,sourceHits);
    for(size_t i=1;i<spp.size();++i) frames[i]=render(spp[i],true,0,1,true).first;
    // Use disjoint temporal seeds for the reference rather than including the
    // low-sample estimates in the image they are compared against.
    // CPU independently samples the original uncompressed RGBA16F night layer.
    boo::Btex envCpu; std::string envError;
    if(!boo::loadBtex(root/"textures/pbr_ibl_env.btex",envCpu,&envError)) throw std::runtime_error(envError);
    auto cpuNight=[&](Vec3 dir) -> Vec3 {
        dir=norm(dir); const float u=std::atan2(dir.x,dir.z)/(2*pi)+.5f,v=std::acos(std::clamp(dir.y,-1.f,1.f))/pi;
        auto sample=[&](uint32_t mip) -> Vec3 {
            const auto& sub=envCpu.subresources[mip];
            const float x=u*sub.width-.5f,y=v*sub.height-.5f,fx=x-std::floor(x),fy=y-std::floor(y);
            const int ix=int(std::floor(x)),iy=int(std::floor(y));
            auto texel=[&](int dx,int dy) -> Vec3 {
                const int px=((ix+dx)%int(sub.width)+int(sub.width))%int(sub.width),py=std::clamp(iy+dy,0,int(sub.height)-1);
                const uint8_t* ptr=envCpu.payload.data()+sub.byteOffset+size_t(py)*sub.rowBytes+size_t(px)*8;
                _Float16 channels[4]; std::memcpy(channels,ptr,8); return {float(channels[0]),float(channels[1]),float(channels[2])};
            };
            return (texel(0,0)*(1-fx)+texel(1,0)*fx)*(1-fy)+(texel(0,1)*(1-fx)+texel(1,1)*fx)*fy;
        };
        return (sample(1)*.56f+sample(2)*.44f)*.55f;
    };
    size_t envChecked=0; float envMaxError=0;
    for(size_t i=0;i<frames[0].size() && envChecked<64;++i) if(!(frames[0][i].flags&1u)) {
        const Vec3 expected=cpuNight(xyz(rays[i].direction)); const auto actual=frames[0][i].color;
        envMaxError=std::max({envMaxError,std::abs(expected.x-actual.x),std::abs(expected.y-actual.y),std::abs(expected.z-actual.z)}); ++envChecked;
    }
    require(envChecked==64 && envMaxError<.003f,"Original night environment differs from CPU reference");
    std::printf("PASS %zu original HDR night environment samples vs scalar CPU sampler; max RGB error %.7f\n",envChecked,envMaxError);
    const auto reference=render(1024,true,4096,1,true).first;
    std::array<double,5> rms{}; size_t shaded=0;
    for(size_t i=0;i<reference.size();++i) {
        if(!(reference[i].flags&1u)) continue;
        ++shaded; const std::array<float,3> target{reference[i].color.x,reference[i].color.y,reference[i].color.z};
        for(size_t k=0;k<spp.size();++k) {
            const std::array<float,3> value{frames[k][i].color.x,frames[k][i].color.y,frames[k][i].color.z};
            for(size_t j=0;j<3;++j) { const double d=double(value[j])-target[j]; rms[k]+=d*d; }
        }
    }
    require(shaded>100,"Too few visible film geometry pixels");
    for(double& value:rms) value=std::sqrt(value/(shaded*3));
    for(size_t i=1;i<rms.size();++i) require(rms[i]<rms[i-1],"Path sampling did not converge toward the 1024-sample reference");
    savePng(reference,outputPath); savePng(frames[0],std::string(outputPath)+".one-sample.png");
    std::array<std::array<double,3>,2> timings{};
    for(size_t k=0;k<2;++k) {
        const uint32_t samples=k==0?1:4; for(int j=0;j<3;++j) (void)render(1,false,uint32_t(j),samples,true);
        std::vector<double> t; for(int j=0;j<30;++j) t.push_back(render(1,false,uint32_t(j+3),samples,true).second);
        std::sort(t.begin(),t.end()); timings[k]={t[15],t[28],t.back()};
    }
    std::printf("%s | 48s orchid + cathedral | %zu triangles | %zu visible pixels\n",device.name.UTF8String,indices.size()/3,shaded);
    std::printf("PASS 48 diagnostic CPU/GPU sample paths [%zu background,%zu first-bounce miss,%zu hit], max RGB error %.7f, max distance error %.7f\n",checked[0],checked[1],checked[2],maxError,maxDistance);
    std::printf("PASS %zu diagnostic four-path frame averages against CPU; repeated frame bit-identical\n",checkedHigh);
    std::printf("Secondary ray coverage: key visible %zu, blocked %zu; environment continuation visible %zu, blocked %zu\n",keyVisible,keyBlocked,continuationVisible,continuationBlocked);
    std::printf("RGB RMS vs independent 1024-sample temporal reference: 1 %.6f, 4 %.6f, 16 %.6f, 64 %.6f, 256 %.6f\n",rms[0],rms[1],rms[2],rms[3],rms[4]);
    std::printf("%ux%u isolated GPU 30-frame p95: 1 sample %.3f ms (max %.3f), 4 samples %.3f ms (max %.3f); output %s\n",width,height,timings[0][1],timings[0][2],timings[1][1],timings[1][2],outputPath);
    if(const char* flag=std::getenv("BOO_PATH_PROFILE_1440"); flag && std::string(flag)=="1") {
        constexpr uint32_t w=2560,h=1440;
        const auto fullRays=cameraRays(w,h);
        id<MTLBuffer> fullInput=[device newBufferWithBytes:fullRays.data() length:fullRays.size()*sizeof(CameraRay) options:MTLResourceStorageModeShared];
        id<MTLBuffer> fullOutput=[device newBufferWithLength:fullRays.size()*sizeof(PathOutput) options:MTLResourceStorageModeShared];
        require(fullInput && fullOutput,"Could not allocate 1440p path profile buffers");
        for(uint32_t samples : {1u,4u}) {
            std::vector<double> values;
            for(int frame=0;frame<33;++frame) {
                const PathParams params{w,h,1u,samples,uint32_t(frame),1u};
                id<MTLCommandBuffer> command=[queue commandBuffer]; id<MTLComputeCommandEncoder> encoder=[command computeCommandEncoder];
                require(command && encoder,"1440p path profile command unavailable");
                [encoder setComputePipelineState:pipeline]; [encoder setAccelerationStructure:as atBufferIndex:0]; bindTextures(encoder);
                [encoder setBuffer:vb offset:0 atIndex:1]; [encoder setBuffer:ib offset:0 atIndex:2]; [encoder setBuffer:fullInput offset:0 atIndex:3];
                [encoder setBuffer:fullOutput offset:0 atIndex:4]; [encoder setBytes:&params length:sizeof(params) atIndex:5];
                [encoder dispatchThreads:MTLSizeMake(fullRays.size(),1,1) threadsPerThreadgroup:MTLSizeMake(32,1,1)];
                [encoder endEncoding]; [command commit]; [command waitUntilCompleted];
                require(command.status==MTLCommandBufferStatusCompleted,"1440p path profile GPU command failed");
                if(frame>=3) values.push_back((command.GPUEndTime-command.GPUStartTime)*1000);
            }
            std::sort(values.begin(),values.end());
            std::printf("1440p isolated %u-sample path dispatch: 30 GPU frames median %.2f ms, p95 %.2f ms, max %.2f ms\n",samples,values[15],values[28],values.back());
        }
    }
    return 0;
}
}
int main(int argc,char** argv) { @autoreleasepool {
    if(argc!=4) { std::fprintf(stderr,"Usage: path-probe assets library output.png\n"); return 2; }
    try { return run(argv[1],argv[2],argv[3]); } catch(const std::exception& e) { std::fprintf(stderr,"Path probe failed: %s\n",e.what()); return 1; }
} }
