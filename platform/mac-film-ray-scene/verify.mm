#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include "RayScene.h"
#import "../mac-film-mesh/FilmMeshRenderer.h"
#include "../mac-film-mesh/FilmCamera.hpp"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <filesystem>
#include <limits>
#include <stdexcept>
#include <vector>
namespace boo { void startupReading(const std::filesystem::path&) {} void startupAssetLoaded(const std::filesystem::path&) {} }
using macfilm::rays::Snapshot;
using macfilm::rays::Vertex;
namespace {
struct V3 { float x,y,z; };
struct alignas(16) Ray { Vertex origin,direction; };
struct Hit { float distance; uint32_t primitive,actor,part,material; };
V3 operator+(V3 a,V3 b){return {a.x+b.x,a.y+b.y,a.z+b.z};}
V3 operator-(V3 a,V3 b){return {a.x-b.x,a.y-b.y,a.z-b.z};}
V3 operator*(V3 a,float b){return {a.x*b,a.y*b,a.z*b};}
float dot(V3 a,V3 b){return a.x*b.x+a.y*b.y+a.z*b.z;}
V3 cross(V3 a,V3 b){return {a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x};}
V3 norm(V3 a){return a*(1/std::sqrt(dot(a,a)));}
V3 unpack(Vertex p){return {p.x,p.y,p.z};}
Vertex pack(V3 p){return {p.x,p.y,p.z,0};}
void require(bool ok,const char* message){if(!ok) throw std::runtime_error(message);}
float intersect(const Ray& r,const Vertex* v) {
    auto a=unpack(v[0]), e1=unpack(v[1])-a,e2=unpack(v[2])-a,d=unpack(r.direction);
    auto p=cross(d,e2); float det=dot(e1,p); if(std::abs(det)<1e-9f) return -1;
    float inv=1.f/det; auto q0=unpack(r.origin)-a; float u=dot(q0,p)*inv;
    if(u<0 || u>1) return -1; auto q=cross(q0,e1); float w=dot(d,q)*inv;
    if(w<0 || u+w>1) return -1; float t=dot(e2,q)*inv;
    return t>=.001f && t<=10000.f ? t : -1;
}
Hit cpu(const Ray& ray,const Snapshot& s) {
    float best=std::numeric_limits<float>::infinity(); uint32_t id=0xffffffffu;
    for(size_t i=0;i<s.primitives.size();++i) { float t=intersect(ray,&s.vertices[i*3]); if(t>=0 && t<best) { best=t; id=(uint32_t)i; } }
    return {std::isfinite(best) ? best : -1,id,0,0,0};
}
std::vector<Ray> makeRays(const Snapshot& s,float seconds) {
    auto c=macfilm::filmCamera((int64_t)(seconds*48000));
    V3 eye{c.eye[0],c.eye[1],c.eye[2]},target{c.target[0],c.target[1],c.target[2]},up{c.up[0],c.up[1],c.up[2]};
    V3 f=norm(target-eye),right=norm(cross(up,f)); up=cross(f,right); float scale=std::tan(c.fovYRadians*.5f);
    std::vector<Ray> rays;
    for(int y=0;y<7;++y) for(int x=0;x<11;++x) {
        int px=(2*x+1)*320/22,py=(2*y+1)*180/14;
        float nx=(float(px)+.5f)/320.f*2.f-1.f,ny=1.f-(float(py)+.5f)/180.f*2.f;
        rays.push_back({pack(eye),pack(norm(f+right*(nx*16.f/9.f*scale)+up*(ny*scale)))});
    }
    // Close aimed rays independently exercise every actor, even when one is
    // outside the current camera frame. They are actual intersections, not AABB hits.
    for(uint32_t actor=0;actor<4;++actor) {
        std::vector<size_t> candidates;
        for(size_t i=0;i<s.primitives.size();++i) if(s.primitives[i].actor==actor) candidates.push_back(i);
        require(!candidates.empty(),"Actor missing from snapshot");
        for(size_t j=0;j<8;++j) {
            size_t base=j*candidates.size()/8;
            for(size_t k=0;k<candidates.size();++k) {
                size_t index=candidates[(base+k)%candidates.size()]; auto* v=&s.vertices[index*3];
                auto a=unpack(v[0]),b=unpack(v[1]),c=unpack(v[2]); auto n=cross(b-a,c-a);
                if(dot(n,n)<1e-8f) continue;
                n=norm(n); auto center=(a+b+c)*(1.f/3.f);
                rays.push_back({pack(center+n*.03f),pack(n*(-1.f))}); break;
            }
        }
    }
    return rays;
}
void testTime(macfilm::rays::SceneSource& source,id<MTLDevice> device,id<MTLCommandQueue> queue,id<MTLComputePipelineState> pipeline, FilmMeshRenderer* mesh,float seconds) {
    Snapshot s; std::string why; require(source.snapshot(seconds,s,why),why.c_str());
    std::array<size_t,4> counts{};
    for(auto p:s.primitives) { require(p.actor<4,"Invalid actor metadata"); ++counts[p.actor]; }
    for(auto count:counts) require(count>100,"Actor lacks geometry");
    NSError* error=nil; BooFilmRayScene* scene=[[BooFilmRayScene alloc] initWithDevice:device queue:queue snapshot:s error:&error];
    if(!scene) throw std::runtime_error(error.localizedDescription.UTF8String ?: "Ray scene build failed");
    require(scene.triangleCount==s.primitives.size(),"Triangle metadata count mismatch");
    auto rays=makeRays(s,seconds); std::vector<Hit> expected; expected.reserve(rays.size());
    for(const auto& r:rays) expected.push_back(cpu(r,s));
    auto in=[device newBufferWithBytes:rays.data() length:rays.size()*sizeof(Ray) options:MTLResourceStorageModeShared];
    auto out=[device newBufferWithLength:rays.size()*sizeof(Hit) options:MTLResourceStorageModeShared];
    auto cmd=[queue commandBuffer]; auto enc=[cmd computeCommandEncoder]; require(in&&out&&cmd&&enc,"Ray command setup failed");
    [enc setComputePipelineState:pipeline]; [enc setAccelerationStructure:scene.acceleration atBufferIndex:0];
    [enc setBuffer:in offset:0 atIndex:1]; [enc setBuffer:out offset:0 atIndex:2]; [enc setBuffer:scene.primitives offset:0 atIndex:3];
    [enc dispatchThreads:MTLSizeMake(rays.size(),1,1) threadsPerThreadgroup:MTLSizeMake(32,1,1)];
    [enc endEncoding]; [cmd commit]; [cmd waitUntilCompleted]; require(cmd.status==MTLCommandBufferStatusCompleted,"GPU trace failed");
    auto actual=(const Hit*)out.contents; size_t hits=0,misses=0; float maxError=0; std::array<size_t,4> hitActors{};
    for(size_t i=0;i<rays.size();++i) {
        if(expected[i].distance<0) { require(actual[i].distance==-1 && actual[i].primitive==0xffffffffu,"CPU/GPU miss disagreement"); ++misses; continue; }
        require(actual[i].primitive<s.primitives.size(),"GPU primitive index out of bounds");
        float delta=std::abs(actual[i].distance-expected[i].distance), tolerance=std::max(.001f,expected[i].distance*.0001f);
        if(!std::isfinite(actual[i].distance)||delta>tolerance) { std::fprintf(stderr,"%.3fs ray %zu: CPU %.8f GPU %.8f\n",seconds,i,expected[i].distance,actual[i].distance); throw std::runtime_error("CPU/GPU distance disagreement"); }
        const auto metadata=s.primitives[actual[i].primitive];
        require(actual[i].actor==metadata.actor && actual[i].part==metadata.part && actual[i].material==metadata.material,"GPU primitive metadata mismatch");
        const float candidate=intersect(rays[i],&s.vertices[actual[i].primitive*3]);
        require(candidate>=0 && std::abs(candidate-actual[i].distance)<=tolerance,"GPU primitive metadata does not refer to hit triangle");
        ++hits; ++hitActors[s.primitives[actual[i].primitive].actor]; maxError=std::max(maxError,delta);
    }
    // Independently compare 77 camera rays to the actual subset mesh renderer's
    // linear-distance MRT. This verifies the snapshot transforms/visibility
    // against the live raster component, not just against its own CPU vertices.
    auto tex=[&](MTLPixelFormat format,MTLTextureUsage usage,MTLStorageMode storage) {
        auto d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:320 height:180 mipmapped:NO];
        d.storageMode=storage; d.usage=usage; return [device newTextureWithDescriptor:d];
    };
    auto background=tex(MTLPixelFormatR32Float,MTLTextureUsageShaderRead,MTLStorageModeShared);
    auto distance=tex(MTLPixelFormatR32Float,MTLTextureUsageRenderTarget|MTLTextureUsageShaderRead,MTLStorageModeShared);
    auto color=tex(MTLPixelFormatRGBA16Float,MTLTextureUsageRenderTarget,MTLStorageModePrivate);
    auto depth=tex(MTLPixelFormatDepth32Float,MTLTextureUsageRenderTarget,MTLStorageModePrivate);
    require(background&&distance&&color&&depth,"Raster comparison textures unavailable");
    std::vector<float> far(320*180,1000.f),raster(320*180);
    [background replaceRegion:MTLRegionMake2D(0,0,320,180) mipmapLevel:0 withBytes:far.data() bytesPerRow:320*sizeof(float)];
    auto pass=[MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture=color; pass.colorAttachments[0].loadAction=MTLLoadActionClear; pass.colorAttachments[0].storeAction=MTLStoreActionStore;
    pass.colorAttachments[1].texture=distance; pass.colorAttachments[1].loadAction=MTLLoadActionClear; pass.colorAttachments[1].storeAction=MTLStoreActionStore;
    pass.colorAttachments[1].clearColor=MTLClearColorMake(1000,0,0,0);
    pass.depthAttachment.texture=depth; pass.depthAttachment.loadAction=MTLLoadActionClear; pass.depthAttachment.clearDepth=1;
    auto rc=[queue commandBuffer]; auto re=[rc renderCommandEncoderWithDescriptor:pass]; require(rc&&re,"Raster comparison encoder unavailable");
    [mesh encode:re seconds:seconds aspect:320.f/180.f materialOptions:7 sceneOptions:3 sceneDistance:background];
    [re endEncoding]; [rc commit]; [rc waitUntilCompleted]; require(rc.status==MTLCommandBufferStatusCompleted,"Raster comparison render failed");
    [distance getBytes:raster.data() bytesPerRow:320*sizeof(float) fromRegion:MTLRegionMake2D(0,0,320,180) mipmapLevel:0];
    float largestRasterDelta=0; size_t rasterHits=0,rasterMisses=0;
    for(int y=0;y<7;++y) for(int x=0;x<11;++x) {
        auto i=y*11+x,px=(2*x+1)*320/22,py=(2*y+1)*180/14; float d=raster[py*320+px];
        if(actual[i].distance<0) { require(d>=999.f,"Raster has a hit where ray missed"); ++rasterMisses; }
        else {
            float delta=std::abs(actual[i].distance-d);
            if(delta>std::max(.003f,d*.0002f)) { std::fprintf(stderr,"%.1fs raster %d,%d GPU ray %.7f raster %.7f\n",seconds,px,py,actual[i].distance,d); throw std::runtime_error("Raster depth mismatch"); }
            largestRasterDelta=std::max(largestRasterDelta,delta); ++rasterHits;
        }
    }
    require(rasterHits>5 && rasterMisses>5,"Insufficient raster depth coverage");
    std::printf("%.3fs: actual raster depth agrees at %zu hit and %zu background samples; max error %.8f\n",seconds,rasterHits,rasterMisses,largestRasterDelta);
    require(hits>20 && misses>5,"Insufficient hit/miss coverage");
    for(auto count:hitActors) require(count>0,"No hit from one actor");
    std::printf("%.3fs: %zu triangles [%zu,%zu,%zu,%zu], %zu rays: %zu hits/%zu misses, actor hits [%zu,%zu,%zu,%zu], max CPU/GPU error %.8f\n",seconds,s.primitives.size(),counts[0],counts[1],counts[2],counts[3],rays.size(),hits,misses,hitActors[0],hitActors[1],hitActors[2],hitActors[3],maxError);
}
}
int main(int argc,char** argv) { @autoreleasepool { try {
    require(argc==3,"Usage: verify assets shader.metallib");
    macfilm::rays::SceneSource source(argv[1]); Snapshot s,a,b; std::string error;
    require(source.snapshot(196.f,s,error) && !s.vertices.empty(),"Initial valid snapshot unavailable");
    for(float t:{-1.f,89.999f,245.f,300.f,std::numeric_limits<float>::quiet_NaN()}) {
        require(!source.snapshot(t,s,error) && !error.empty() && s.vertices.empty() && s.primitives.empty(),"Unsupported snapshot retained geometry");
    }
    for(float t:{90.f,99.999f,100.f,149.999f,150.f,196.f,244.999f}) require(source.snapshot(t,s,error),"Supported boundary rejected");
    require(source.snapshot(196,a,error)&&source.snapshot(197,b,error),"Motion snapshots failed");
    require(a.primitives.size()==b.primitives.size(),"Unexpected actor topology change");
    std::array<size_t,4> moved{};
    for(size_t i=0;i<a.primitives.size();++i) if(a.primitives[i].actor<4 &&
        (a.vertices[3*i].x!=b.vertices[3*i].x || a.vertices[3*i].y!=b.vertices[3*i].y || a.vertices[3*i].z!=b.vertices[3*i].z)) ++moved[a.primitives[i].actor];
    require(moved[0]>100 && moved[1]>100 && moved[2]>100,"Actor motion did not update the snapshot as expected");
    std::printf("Snapshot route/boundaries and clearing passed; 196->197 changed triangles [%zu,%zu,%zu,%zu]\n",moved[0],moved[1],moved[2],moved[3]);
    id<MTLDevice> device=MTLCreateSystemDefaultDevice(); require(device&&device.supportsRaytracing,"Metal ray tracing unavailable");
    auto queue=[device newCommandQueue]; NSError* ns=nil;
    auto library=[device newLibraryWithURL:[NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[2]]] error:&ns];
    auto fn=[library newFunctionWithName:@"traceFilmSnapshot"]; auto pipe=fn?[device newComputePipelineStateWithFunction:fn error:&ns]:nil;
    require(queue&&pipe,"Missing Metal ray pipeline");
    Snapshot empty; require(![[BooFilmRayScene alloc] initWithDevice:device queue:queue snapshot:empty error:&ns],"Empty snapshot accepted");
    auto mesh=[[FilmMeshRenderer alloc] initWithDevice:device library:library assetRoot:[NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]]] colorFormat:MTLPixelFormatRGBA16Float sceneOcclusion:YES error:&ns];
    require(mesh,"Film mesh renderer unavailable for raster comparison");
    for(float t:{105.f,196.f}) testTime(source,device,queue,pipe,mesh,t);
    std::printf("%s | PASS: animated actor and cathedral scene snapshots intersect on GPU and CPU\n",device.name.UTF8String); return 0;
} catch(const std::exception& e){std::fprintf(stderr,"Ray scene verification failed: %s\n",e.what());return 1;} } }
