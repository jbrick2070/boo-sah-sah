#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import "FilmMeshRenderer.h"
#include "CathedralScene.hpp"
#include "TaipeiScene.hpp"
#include "ShenzhenScene.hpp"
#include "ShanghaiScene.hpp"
#include "SanctuaryScene.hpp"
#include "ParcelScene.hpp"
#include "OrchidPlanters.hpp"
#include "boo/btex.hpp"
#include <algorithm>
#include <array>
#include <cstdio>
#include <cstring>
#include <cmath>
#include <chrono>
#include <filesystem>
#include <vector>

namespace boo {
// The standalone test harness has no startup progress UI.
void startupReading(const std::filesystem::path&) {}
void startupAssetLoaded(const std::filesystem::path&) {}
}
struct Capture { std::vector<unsigned char> pixels; double gpuMs, encodeMs; };
struct MaterialSamplePoint { uint32_t x,y,slice,mip; };
// CPU reference for one unsigned BC4 channel in a BC5 block. GPU decoders may
// round interpolated values to 8-bit precision, so the check permits one code.
static float bc4(const uint8_t* block, unsigned index) {
    const float a=block[0],b=block[1];
    uint64_t bits=0; for (int i=0;i<6;++i) bits|=uint64_t(block[2+i])<<(8*i);
    const unsigned code=(bits>>(3*index))&7u;
    if (code==0) return a/255.f;
    if (code==1) return b/255.f;
    if (a>b) return ((8-code)*a+(code-1)*b)/(7*255.f);
    if (code<6) return ((6-code)*a+(code-1)*b)/(5*255.f);
    return code==6 ? 0.f : 1.f;
}
static bool checkBC5(id<MTLDevice> device,id<MTLCommandQueue> queue,id<MTLLibrary> library,const char* root) {
    boo::Btex source; std::string error;
    if (!boo::loadBtex(std::filesystem::path(root)/"textures/pbr_normal.btex",source,&error) || source.dxgiFormat!=83) {
        std::fprintf(stderr,"BC5 source failed: %s\n",error.c_str()); return false;
    }
    MTLTextureDescriptor* td=[MTLTextureDescriptor new]; td.textureType=MTLTextureType2DArray;
    td.pixelFormat=MTLPixelFormatBC5_RGUnorm; td.width=source.width; td.height=source.height;
    td.arrayLength=source.arraySize; td.mipmapLevelCount=source.mipCount; td.storageMode=MTLStorageModeShared; td.usage=MTLTextureUsageShaderRead;
    id<MTLTexture> tex=[device newTextureWithDescriptor:td];
    if (!tex) return false;
    std::vector<MaterialSamplePoint> points; std::vector<std::array<float,2>> expected;
    for (uint32_t slice=0;slice<source.arraySize;++slice) for (uint32_t mip=0;mip<source.mipCount;++mip) {
        const auto& sub=source.subresources[slice*source.mipCount+mip];
        const auto* src=source.payload.data()+sub.byteOffset;
        [tex replaceRegion:MTLRegionMake2D(0,0,sub.width,sub.height) mipmapLevel:mip slice:slice
                 withBytes:src bytesPerRow:sub.rowBytes bytesPerImage:sub.byteSize];
        for (const auto& xy : {std::array<uint32_t,2>{0,0},std::array<uint32_t,2>{sub.width/2,sub.height/2}}) {
            const auto x=xy[0],y=xy[1]; const auto* block=src+(y/4)*sub.rowBytes+(x/4)*16;
            const unsigned index=(y%4)*4+x%4;
            points.push_back({x,y,slice,mip}); expected.push_back({bc4(block,index),bc4(block+8,index)});
        }
    }
    NSError* err=nil; id<MTLFunction> function=[library newFunctionWithName:@"filmSampleNormal"];
    id<MTLComputePipelineState> state=[device newComputePipelineStateWithFunction:function error:&err];
    id<MTLBuffer> in=[device newBufferWithBytes:points.data() length:points.size()*sizeof(MaterialSamplePoint) options:MTLResourceStorageModeShared];
    id<MTLBuffer> out=[device newBufferWithLength:points.size()*4*sizeof(float) options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> command=[queue commandBuffer]; id<MTLComputeCommandEncoder> enc=[command computeCommandEncoder];
    if (!state || !in || !out || !enc) return false;
    [enc setComputePipelineState:state]; [enc setTexture:tex atIndex:0]; [enc setBuffer:in offset:0 atIndex:0]; [enc setBuffer:out offset:0 atIndex:1];
    [enc dispatchThreads:MTLSizeMake(points.size(),1,1) threadsPerThreadgroup:MTLSizeMake(std::min<size_t>(32,points.size()),1,1)];
    [enc endEncoding]; [command commit]; [command waitUntilCompleted];
    if (command.status!=MTLCommandBufferStatusCompleted) return false;
    const float* actual=static_cast<const float*>(out.contents); float maxError=0;
    for (size_t i=0;i<points.size();++i) for (int c=0;c<2;++c) {
        if (!std::isfinite(actual[i*4+c])) return false;
        maxError=std::max(maxError,std::abs(actual[i*4+c]-expected[i][c]));
    }
    std::printf("BC5 original normal texture: %zu GPU samples vs CPU decode, max error %.6f\n",points.size(),maxError);
    return maxError<=1.f/255.f+1e-5f;
}
static bool checkGlassRefraction(id<MTLDevice> device,id<MTLCommandQueue> queue,id<MTLLibrary> library) {
    NSError* error=nil;
    id<MTLComputePipelineState> sample=[device newComputePipelineStateWithFunction:[library newFunctionWithName:@"filmGlassSampleReference"] error:&error];
    id<MTLComputePipelineState> shift=[device newComputePipelineStateWithFunction:[library newFunctionWithName:@"filmGlassShiftReference"] error:&error];
    MTLTextureDescriptor* td=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:4 height:4 mipmapped:NO];
    td.storageMode=MTLStorageModeShared; td.usage=MTLTextureUsageShaderRead;
    id<MTLTexture> color=[device newTextureWithDescriptor:td]; td.pixelFormat=MTLPixelFormatR32Float;
    id<MTLTexture> depth=[device newTextureWithDescriptor:td];
    id<MTLBuffer> sampleOut=[device newBufferWithLength:8*4*sizeof(float) options:MTLResourceStorageModeShared];
    id<MTLBuffer> shiftOut=[device newBufferWithLength:4*4*sizeof(float) options:MTLResourceStorageModeShared];
    if (!sample || !shift || !color || !depth || !sampleOut || !shiftOut) return false;
    float rgba[64], distances[16];
    for(int y=0;y<4;++y) for(int x=0;x<4;++x) { int i=y*4+x; rgba[4*i]=.1f*x; rgba[4*i+1]=.1f*y; rgba[4*i+2]=.1f*(x+y); rgba[4*i+3]=1; distances[i]=20; }
    distances[10]=1;
    [color replaceRegion:MTLRegionMake2D(0,0,4,4) mipmapLevel:0 withBytes:rgba bytesPerRow:4*4*sizeof(float)];
    auto run=[&]() -> bool {
        [depth replaceRegion:MTLRegionMake2D(0,0,4,4) mipmapLevel:0 withBytes:distances bytesPerRow:4*sizeof(float)];
        id<MTLCommandBuffer> cmd=[queue commandBuffer]; id<MTLComputeCommandEncoder> enc=[cmd computeCommandEncoder];
        [enc setComputePipelineState:sample]; [enc setTexture:color atIndex:0]; [enc setTexture:depth atIndex:1]; [enc setBuffer:sampleOut offset:0 atIndex:0];
        [enc dispatchThreads:MTLSizeMake(8,1,1) threadsPerThreadgroup:MTLSizeMake(8,1,1)]; [enc endEncoding];
        enc=[cmd computeCommandEncoder]; [enc setComputePipelineState:shift]; [enc setBuffer:shiftOut offset:0 atIndex:0];
        [enc dispatchThreads:MTLSizeMake(4,1,1) threadsPerThreadgroup:MTLSizeMake(4,1,1)]; [enc endEncoding]; [cmd commit]; [cmd waitUntilCompleted];
        return cmd.status==MTLCommandBufferStatusCompleted;
    };
    if(!run()) return false;
    const float expected[8][4]{{0,0,0,1},{0,0,0,0},{0,0,0,0},{.1f,0,.1f,1},{.1f,0,.1f,1},{0,0,0,0},{.05f,.05f,.1f,1},{.1f,0,.1f,1}};
    const float* samples=static_cast<const float*>(sampleOut.contents);
    for(int i=0;i<8;++i) for(int c=0;c<4;++c) if (!std::isfinite(samples[4*i+c]) || std::abs(samples[4*i+c]-expected[i][c])>2e-5f) {
        std::fprintf(stderr,"Glass sample case %d component %d: %.8f expected %.8f\n",i,c,samples[4*i+c],expected[i][c]); return false;
    }
    // Scalar reference results calculated independently from source projection.
    const float shifts[4][4]{{.507545039f,.5f,0,1},{.875150130f,.5f,0,1},{.07123820f,.07017919f,0,1},{0,0,0,0}};
    const float* projected=static_cast<const float*>(shiftOut.contents);
    for(int i=0;i<4;++i) for(int c=0;c<4;++c) if (!std::isfinite(projected[4*i+c]) || std::abs(projected[4*i+c]-shifts[i][c])>2e-5f) {
        std::fprintf(stderr,"Glass projection case %d component %d: %.8f expected %.8f\n",i,c,projected[4*i+c],shifts[i][c]); return false;
    }
    distances[10]=9.98f; if (!run() || static_cast<const float*>(sampleOut.contents)[7]!=1.f) { std::fprintf(stderr,"Glass depth bias rejected valid sample\n"); return false; }
    distances[10]=9.97f; if (!run() || static_cast<const float*>(sampleOut.contents)[7]!=0.f) { std::fprintf(stderr,"Glass depth bias accepted foreground sample\n"); return false; }
    std::printf("Glass projection, 0.1 displacement cap, four-tap rejection, bias and shifted/base fallback matched independent references\n");
    return true;
}
static Capture capture(id<MTLDevice> device, id<MTLCommandQueue> queue, FilmMeshRenderer* renderer, float seconds, uint32_t materialOptions, uint32_t sceneOptions=431) {
    constexpr NSUInteger w=640,h=360;
    MTLTextureDescriptor* cd=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm_sRGB width:w height:h mipmapped:NO];
    cd.storageMode=MTLStorageModeShared; cd.usage=MTLTextureUsageRenderTarget;
    MTLTextureDescriptor* dd=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float width:w height:h mipmapped:NO];
    dd.storageMode=MTLStorageModePrivate; dd.usage=MTLTextureUsageRenderTarget;
    id<MTLTexture> color=[device newTextureWithDescriptor:cd], depth=[device newTextureWithDescriptor:dd];
    id<MTLCommandBuffer> cmd=[queue commandBuffer];
    MTLRenderPassDescriptor* pass=[MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture=color; pass.colorAttachments[0].loadAction=MTLLoadActionClear;
    pass.colorAttachments[0].storeAction=MTLStoreActionStore; pass.colorAttachments[0].clearColor=MTLClearColorMake(.015,.02,.03,1);
    pass.depthAttachment.texture=depth; pass.depthAttachment.loadAction=MTLLoadActionClear;
    pass.depthAttachment.storeAction=MTLStoreActionDontCare; pass.depthAttachment.clearDepth=1;
    id<MTLRenderCommandEncoder> encoder=[cmd renderCommandEncoderWithDescriptor:pass];
    if (!color || !depth || !cmd || !encoder) { std::fprintf(stderr,"render setup failed\n"); std::exit(1); }
    auto encodeStart=std::chrono::steady_clock::now();
    [renderer encode:encoder seconds:seconds aspect:float(w)/float(h) materialOptions:materialOptions sceneOptions:sceneOptions sceneDistance:nil];
    const auto encodeElapsed=std::chrono::steady_clock::now()-encodeStart;
    [encoder endEncoding]; [cmd commit]; [cmd waitUntilCompleted];
    if (cmd.status!=MTLCommandBufferStatusCompleted) { std::fprintf(stderr,"Metal failed: %s\n",cmd.error.localizedDescription.UTF8String); std::exit(1); }
    Capture result; result.pixels.resize(w*h*4); result.gpuMs=(cmd.GPUEndTime-cmd.GPUStartTime)*1000; result.encodeMs=std::chrono::duration<double,std::milli>(encodeElapsed).count();
    [color getBytes:result.pixels.data() bytesPerRow:w*4 fromRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0];
    return result;
}
int main(int argc, const char* argv[]) { @autoreleasepool {
    if (argc != 4) { std::fprintf(stderr,"Usage: verify <assets> <metallib> <png>\n"); return 1; }
    id<MTLDevice> device=MTLCreateSystemDefaultDevice(); id<MTLCommandQueue> queue=[device newCommandQueue];
    NSError* error=nil;
    id<MTLLibrary> lib=[device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[2])] error:&error];
    FilmMeshRenderer* renderer=[[FilmMeshRenderer alloc] initWithDevice:device library:lib assetRoot:[NSURL fileURLWithPath:@(argv[1])]
        colorFormat:MTLPixelFormatRGBA8Unorm_sRGB error:&error];
    if (!renderer || !queue) { std::fprintf(stderr,"renderer initialization failed: %s\n",error.localizedDescription.UTF8String); return 1; }
    if (renderer.replacedGroundSubmeshCount!=2 || renderer.surveyedBasinTriangleCount!=43200) {
        std::fprintf(stderr,"Expected two legacy ground submeshes replaced by 43,200 surveyed basin triangles\n"); return 1;
    }
    for (const auto& c : {std::array<float,2>{0,1},{81.999f,1},{82,0},{89.999f,0},{90,1},
                           {244.999f,1},{245,0},{274.999f,0},{275,1},{295,0},{301,1},
                           {338.499f,1},{338.5f,0}}) {
        if (macfilm::planterOrchidsActive(c[0])!=bool(c[1])) { std::fprintf(stderr,"Planter visibility mismatch at %.3f\n",c[0]); return 1; }
    }
    for (uint32_t plant=0;plant<2;++plant) {
        float rows[12],moved[12],blade[12];
        macfilm::planterOrchidTransform(1,196,plant,rows);
        macfilm::planterOrchidTransform(1,196.5f,plant,moved);
        macfilm::planterOrchidTransform(11,196,plant,blade);
        float rootY=rows[7]; for(int i=0;i<3;++i) rootY+=rows[4+i]*macfilm::planterRoot[i];
        float windDelta=0,bladeDelta=0;
        for(int i=0;i<12;++i) { windDelta=std::max(windDelta,std::abs(rows[i]-moved[i])); bladeDelta=std::max(bladeDelta,std::abs(rows[i]-blade[i])); }
        if(std::abs(rootY-2.86f)>1e-4f || windDelta<1e-4f || bladeDelta<1e-4f) {
            std::fprintf(stderr,"Planter root or moving blade mismatch for plant %u\n",plant); return 1;
        }
    }
    std::printf("Planter cue boundaries, anchored roots, wind and per-part motion verified\n");
    struct SceneCase { uint32_t part; float t; bool active; float y; };
    // Explicit expected values from the Windows full-film selection and transform.
    const SceneCase cases[]{
        {210,30.49f,false,-4.5f},{210,30.5f,true,-4.5f},{210,38.f,true,0.f},
        {200,44.99f,false,0.f},{200,45.f,true,0.f},{200,99.99f,true,0.f},{200,100.f,false,0.f},
        {216,99.99f,false,0.f},{216,100.f,true,0.f},{216,149.99f,true,0.f},{216,150.f,false,0.f},
        {210,244.99f,true,0.f},{210,245.f,false,0.f},{210,275.f,true,0.f},
        {200,335.5f,true,0.f},{200,337.f,true,-3.1f},{200,338.5f,false,-6.2f},
        {210,335.5f,true,0.f},{210,338.5f,true,-4.5f},{210,341.8f,false,-9.f},
    };
    for (const auto& c : cases) {
        if (macfilm::cathedralPartActive(c.part,c.t)!=c.active) { std::fprintf(stderr,"cathedral activation mismatch at %.2f part %u\n",c.t,c.part); return 1; }
        if (c.part<216 && std::abs(macfilm::cathedralPartY(c.part,c.t)-c.y)>1e-3f) {
            std::fprintf(stderr,"cathedral transform mismatch at %.2f part %u\n",c.t,c.part); return 1;
        }
    }
    // Independently evaluated from the authored formula at 120 seconds.
    if (std::abs(macfilm::cathedralPartY(218,120.f)-(-.082190675f))>1e-5f) { std::fprintf(stderr,"ribbon translation mismatch\n"); return 1; }
    struct TaipeiCase { uint32_t part; float t; bool active; };
    const TaipeiCase taipeiCases[]{ {0,0,true},{8,244.99f,true},{0,245,false},{3,274.99f,false},
        {6,275,true},{1,338.49f,true},{1,338.5f,false},{3,338.5f,true},{6,360,true},{8,360,false} };
    for (const auto& c : taipeiCases) if (macfilm::taipeiPartActive(c.part,c.t)!=c.active) {
        std::fprintf(stderr,"Taipei activation mismatch at %.2f part %u\n",c.t,c.part); return 1;
    }
    for (const auto& c : {std::array<float,5>{0,18.5f,0,60,.08f},
                           std::array<float,5>{338.5f,25.75f,-4.8f,63,.072f},
                           std::array<float,5>{341.5f,33,-9.6f,66,.064f}}) {
        const auto p=macfilm::taipeiPlacement(c[0]);
        if (std::abs(p.x-c[1])>1e-4f || std::abs(p.y-c[2])>1e-4f || std::abs(p.z-c[3])>1e-4f || std::abs(p.scale-c[4])>1e-5f) {
            std::fprintf(stderr,"Taipei placement mismatch at %.2f\n",c[0]); return 1;
        }
    }
    if (macfilm::shenzhenActive(244.999f) || !macfilm::shenzhenActive(245) || !macfilm::shenzhenActive(274.999f) || macfilm::shenzhenActive(275)) {
        std::fprintf(stderr,"Shenzhen act boundaries mismatch\n"); return 1;
    }
    float body[12]; macfilm::shenzhenPartTransform(100,245.f,body);
    if (std::abs(body[3]-3.4f)>1e-5f || std::abs(body[7]-9.6f)>1e-5f || std::abs(body[11]-18.2f)>1e-5f) {
        std::fprintf(stderr,"Shenzhen airframe origin mismatch\n"); return 1;
    }
    macfilm::shenzhenPartTransform(100,250.f,body);
    for (uint32_t rotor=0;rotor<6;++rotor) for (uint32_t part : {110u+rotor,120u+rotor}) {
        float rows[12]; macfilm::shenzhenPartTransform(part,250.f,rows);
        for (int axis=0;axis<3;++axis) {
            float a=body[axis*4+3],b=rows[axis*4+3];
            for (int col=0;col<3;++col) { a+=body[axis*4+col]*boo::kEvtolRotorPivots[rotor][col]; b+=rows[axis*4+col]*boo::kEvtolRotorPivots[rotor][col]; }
            if (std::abs(a-b)>2e-4f) { std::fprintf(stderr,"rotor pivot mismatch part %u\n",part); return 1; }
        }
    }
    float rotorA[12],rotorB[12];
    macfilm::shenzhenPartTransform(120,250.f,rotorA); macfilm::shenzhenPartTransform(120,250.05f,rotorB);
    if (std::abs(rotorA[0]-rotorB[0])<.01f) { std::fprintf(stderr,"rotor did not rotate\n"); return 1; }
    constexpr int64_t sr=48000;
    if (macfilm::orbitalActive(295*sr-1) || !macfilm::orbitalActive(295*sr) || !macfilm::orbitalActive(301*sr-1) || macfilm::orbitalActive(301*sr)) {
        std::fprintf(stderr,"orbital cutaway boundaries mismatch\n"); return 1;
    }
    if (macfilm::shanghaiActive(82*sr-1) || !macfilm::shanghaiActive(82*sr) || !macfilm::shanghaiActive(90*sr-1) || macfilm::shanghaiActive(90*sr)) {
        std::fprintf(stderr,"Shanghai insert boundaries mismatch\n"); return 1;
    }
    const auto riverCamera=macfilm::filmCamera(86*sr), riverReference=boo::evaluateShanghaiRiverCamera(50*sr,sr,false,1.f);
    for (int axis=0;axis<3;++axis) if (riverCamera.eye[axis]!=riverReference.eye[axis] || riverCamera.target[axis]!=riverReference.target[axis]) {
        std::fprintf(stderr,"Shanghai authored camera was not selected\n"); return 1;
    }
    float policeBody[12]; macfilm::shanghaiPoliceTransform(boo::kShanghaiPoliceCabin,86,policeBody);
    if (std::abs(policeBody[3]-2.f)>1e-5f || std::abs(policeBody[7]-19.7f)>1e-5f || std::abs(policeBody[11]-57.f)>1e-5f) {
        std::fprintf(stderr,"Shanghai helicopter position mismatch\n"); return 1;
    }
    for (const uint32_t part : {boo::kShanghaiPoliceRotor,boo::kShanghaiPoliceFan}) {
        float rows[12]; macfilm::shanghaiPoliceTransform(part,86,rows);
        const auto& hub=part==boo::kShanghaiPoliceRotor ? boo::kShanghaiMainHub : boo::kShanghaiTailHub;
        for (int axis=0;axis<3;++axis) {
            float expected=policeBody[axis*4+3];
            for (int col=0;col<3;++col) expected+=policeBody[axis*4+col]*hub[col];
            if (std::abs(expected-rows[axis*4+3])>1e-4f) { std::fprintf(stderr,"Shanghai police rotor hub mismatch\n"); return 1; }
        }
    }
    float policeRotorA[12],policeRotorB[12];
    macfilm::shanghaiPoliceTransform(boo::kShanghaiPoliceRotor,86,policeRotorA);
    macfilm::shanghaiPoliceTransform(boo::kShanghaiPoliceRotor,86.05f,policeRotorB);
    if (std::abs(policeRotorA[0]-policeRotorB[0])<.01f && std::abs(policeRotorA[2]-policeRotorB[2])<.01f) {
        std::fprintf(stderr,"Shanghai police main rotor did not rotate\n"); return 1;
    }
    struct SanctuaryCase { uint32_t part; float t; bool active; };
    const SanctuaryCase microbialCases[]{ {220,149.99f,false},{220,150,true},{227,194.99f,true},{220,195,false},
        {220,274.99f,false},{220,275,true},{227,338.49f,true},{220,338.5f,false} };
    for (const auto& c : microbialCases) if (macfilm::microbialActive(c.part,c.t)!=c.active) {
        std::fprintf(stderr,"microbial activation mismatch at %.2f\n",c.t); return 1;
    }
    if (macfilm::dawnActive(230,335.49f) || !macfilm::dawnActive(230,335.5f) || !macfilm::dawnActive(238,360) || macfilm::dawnActive(230,360.01f)) {
        std::fprintf(stderr,"dawn activation mismatch\n"); return 1;
    }
    for (const auto& c : {std::array<float,2>{335.5f,-4.8f},std::array<float,2>{338.5f,-2.4f},std::array<float,2>{341.5f,0.f}}) {
        float rows[12]; macfilm::dawnTransform(c[0],rows);
        if (std::abs(rows[7]-c[1])>1e-4f) { std::fprintf(stderr,"dawn transform mismatch\n"); return 1; }
    }
    boo::BakedPhysics iris;
    std::string irisError;
    if (!renderer.usesBakedIris || !boo::loadBakedPhysics(std::filesystem::path(argv[1])/"physics/iris_mechanism.bphys",iris,&irisError) || iris.tracks.size()!=4) {
        std::fprintf(stderr,"iris baked tracks were not loaded: %s\n",irisError.c_str()); return 1;
    }
    const auto* vane=iris.find("iris_vane_0");
    if (!vane) { std::fprintf(stderr,"iris vane missing\n"); return 1; }
    const auto baked=vane->sample(.5f);
    if (std::abs(baked.position[0]-2.41870689f)>1e-5f || std::abs(baked.rotation[1]-(-.089136198f))>1e-5f) {
        std::fprintf(stderr,"iris baked reference mismatch\n"); return 1;
    }
    float irisRows[12],unbakedRows[12],baseRows[12];
    macfilm::microbialTransform(220,175,iris,irisRows);
    const boo::BakedPhysics empty;
    macfilm::microbialTransform(220,175,empty,unbakedRows);
    const float origin[3]{0,5.75f,5.5f};
    boo::writeModelTransform(baseRows,origin,.018f*std::sin(175.f*.4f),0,.04f*std::sin(175.f*.32f),1);
    for (int axis=0;axis<3;++axis) {
        float expectedPivot=baseRows[axis*4+3],actualPivot=irisRows[axis*4+3];
        for (int col=0;col<3;++col) { expectedPivot+=baseRows[axis*4+col]*baked.position[col]; actualPivot+=irisRows[axis*4+col]*baked.position[col]; }
        if (std::abs(expectedPivot-actualPivot)>1e-4f) { std::fprintf(stderr,"iris vane pivot mismatch\n"); return 1; }
    }
    if (std::abs(irisRows[0]-unbakedRows[0])<.001f && std::abs(irisRows[2]-unbakedRows[2])<.001f) {
        std::fprintf(stderr,"baked vane did not change transform\n"); return 1;
    }
    for (const auto& c : {std::array<float,2>{0,1}, {244.99f,1}, {245,0}, {274.99f,0}, {275,1}, {335.49f,1}, {335.5f,0}}) {
        if (macfilm::parcelActive(c[0])!=bool(c[1])) { std::fprintf(stderr,"Parcel visibility mismatch at %.2f\n",c[0]); return 1; }
    }
    boo::BakedPhysics parcel; std::string parcelError;
    if (!renderer.usesBakedParcel || !boo::loadBakedPhysics(std::filesystem::path(argv[1])/"physics/parcel_winch.bphys",parcel,&parcelError)) {
        std::fprintf(stderr,"Parcel baked track missing: %s\n",parcelError.c_str()); return 1;
    }
    const auto* parcelTrack=parcel.find("parcel_case");
    if (!parcelTrack || !parcelTrack->covers(170.f)) { std::fprintf(stderr,"Parcel delivery track does not cover 170s\n"); return 1; }
    for (float t : {169.f,170.f,172.f,175.f,177.f}) {
        float caseRows[12],lineRows[12]; macfilm::parcelTransform(boo::kParcelCase,t,parcel,caseRows); macfilm::parcelTransform(boo::kParcelLine,t,parcel,lineRows);
        if (parcelTrack->covers(t)) {
            const auto pose=parcelTrack->sample(t);
            for (int axis=0;axis<3;++axis) {
                if (std::abs(caseRows[axis*4+3]-pose.position[axis])>1e-5f) { std::fprintf(stderr,"Parcel case track mismatch\n"); return 1; }
                const float latch=caseRows[axis*4+3]+caseRows[axis*4+1]*.26f;
                const float lineEnd=lineRows[axis*4+3]-lineRows[axis*4+1];
                if (std::abs(latch-lineEnd)>1e-4f) { std::fprintf(stderr,"Parcel line misses case latch\n"); return 1; }
            }
        }
    }
    float fallback[12]; const boo::BakedPhysics noParcelTrack;
    macfilm::parcelTransform(boo::kParcelCase,170.f,noParcelTrack,fallback);
    const auto authored=boo::sanctuaryParcelPose(170.f,1.f);
    for (int i=0;i<3;++i) if (std::abs(fallback[i*4+3]-authored.center[i])>1e-5f) { std::fprintf(stderr,"Parcel fallback mismatch\n"); return 1; }
    if (!checkGlassRefraction(device,queue,lib)) { std::fprintf(stderr,"Glass refraction reference failed\n"); return 1; }
    if (!checkBC5(device,queue,lib,argv[1])) { std::fprintf(stderr,"BC5 CPU/GPU comparison failed\n"); return 1; }
    id<MTLFunction> reference=[lib newFunctionWithName:@"filmMaterialReference"];
    id<MTLComputePipelineState> compute=[device newComputePipelineStateWithFunction:reference error:&error];
    id<MTLBuffer> result=[device newBufferWithLength:8*sizeof(float) options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> referenceCmd=[queue commandBuffer]; id<MTLComputeCommandEncoder> referenceEncoder=[referenceCmd computeCommandEncoder];
    if (!compute || !result || !referenceEncoder) { std::fprintf(stderr,"material reference setup failed\n"); return 1; }
    [referenceEncoder setComputePipelineState:compute]; [referenceEncoder setBuffer:result offset:0 atIndex:0];
    [referenceEncoder dispatchThreads:MTLSizeMake(2,1,1) threadsPerThreadgroup:MTLSizeMake(2,1,1)];
    [referenceEncoder endEncoding]; [referenceCmd commit]; [referenceCmd waitUntilCompleted];
    const float expected[8]{.431034483f,-.431034483f,.792728547f,1,.172912126f,.096915127f,.040912242f,1};
    const float* actual=static_cast<const float*>(result.contents);
    for (int i=0;i<8;++i) if (referenceCmd.status!=MTLCommandBufferStatusCompleted || !std::isfinite(actual[i]) || std::abs(actual[i]-expected[i])>1e-5f) {
        std::fprintf(stderr,"material reference mismatch at %d: %.8f vs %.8f\n",i,actual[i],expected[i]); return 1;
    }
    id<MTLComputePipelineState> glassState=[device newComputePipelineStateWithFunction:[lib newFunctionWithName:@"filmOrchidGlassReference"] error:&error];
    id<MTLBuffer> glassResult=[device newBufferWithLength:8*sizeof(float) options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> glassCmd=[queue commandBuffer]; id<MTLComputeCommandEncoder> glassEncoder=[glassCmd computeCommandEncoder];
    if (!glassState || !glassResult || !glassEncoder) { std::fprintf(stderr,"Orchid glass reference setup failed\n"); return 1; }
    [glassEncoder setComputePipelineState:glassState]; [glassEncoder setBuffer:glassResult offset:0 atIndex:0];
    [glassEncoder dispatchThreads:MTLSizeMake(2,1,1) threadsPerThreadgroup:MTLSizeMake(2,1,1)]; [glassEncoder endEncoding]; [glassCmd commit]; [glassCmd waitUntilCompleted];
    const float glassExpected[8]{.70070818f,.56720607f,.39356689f,1,.45521352f,.51425446f,.32876841f,1};
    const float* glassActual=static_cast<const float*>(glassResult.contents);
    for (int i=0;i<8;++i) if (glassCmd.status!=MTLCommandBufferStatusCompleted || !std::isfinite(glassActual[i]) || std::abs(glassActual[i]-glassExpected[i])>1e-5f) { std::fprintf(stderr,"Orchid glass source equation mismatch %d: %.8f\n",i,glassActual[i]); return 1; }
    std::printf("Orchid crystal/celadon equations matched independent CPU values\n");
    id<MTLComputePipelineState> cityNormalState=[device newComputePipelineStateWithFunction:[lib newFunctionWithName:@"filmCityNormalReference"] error:&error];
    id<MTLBuffer> cityNormal=[device newBufferWithLength:4*sizeof(float) options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> normalCmd=[queue commandBuffer]; id<MTLComputeCommandEncoder> normalEnc=[normalCmd computeCommandEncoder];
    if (!cityNormalState || !cityNormal || !normalEnc) { std::fprintf(stderr,"City normal setup failed\n"); return 1; }
    [normalEnc setComputePipelineState:cityNormalState]; [normalEnc setBuffer:cityNormal offset:0 atIndex:0];
    [normalEnc dispatchThreads:MTLSizeMake(1,1,1) threadsPerThreadgroup:MTLSizeMake(1,1,1)]; [normalEnc endEncoding]; [normalCmd commit]; [normalCmd waitUntilCompleted];
    const float cityExpected[3]{.21821789f,.43643578f,.87287156f}; const float* cityActual=static_cast<const float*>(cityNormal.contents);
    for(int i=0;i<3;++i) if (normalCmd.status!=MTLCommandBufferStatusCompleted || !std::isfinite(cityActual[i]) || std::abs(cityActual[i]-cityExpected[i])>1e-5f) { std::fprintf(stderr,"City nonuniform normal mismatch\n"); return 1; }
    if (renderer.cityPlacementCount!=4984 || renderer.taipeiCompactedIndexCount>=renderer.taipeiOriginalIndexCount || renderer.shenzhenCompactedIndexCount>=renderer.shenzhenOriginalIndexCount) {
        std::fprintf(stderr,"City placement or compaction mismatch\n"); return 1;
    }
    auto taipeiCity=capture(device,queue,renderer,12,7,4);
    const NSUInteger tv=renderer.cityVisiblePlacements,td=renderer.cityDrawInstances,tb=renderer.cityBatchCount;
    auto taipeiBase=capture(device,queue,renderer,12,7,4|512);
    if (renderer.cityVisiblePlacements!=0) return 1;
    auto shenzhenCity=capture(device,queue,renderer,250,7,8);
    const NSUInteger sv=renderer.cityVisiblePlacements,sd=renderer.cityDrawInstances,sb=renderer.cityBatchCount;
    auto shenzhenBase=capture(device,queue,renderer,250,7,8|512);
    (void)capture(device,queue,renderer,86,7,431);
    if (renderer.cityVisiblePlacements!=0) { std::fprintf(stderr,"City selected during Shanghai\n"); return 1; }
    (void)capture(device,queue,renderer,298,7,431);
    if (renderer.cityVisiblePlacements!=0) { std::fprintf(stderr,"City selected during orbit\n"); return 1; }
    size_t taipeiCityPixels=0,shenzhenCityPixels=0;
    for(size_t i=0;i<taipeiCity.pixels.size();i+=4) {
        if (std::memcmp(&taipeiCity.pixels[i],&taipeiBase.pixels[i],3)) ++taipeiCityPixels;
        if (std::memcmp(&shenzhenCity.pixels[i],&shenzhenBase.pixels[i],3)) ++shenzhenCityPixels;
    }
    std::printf("City Taipei 12s: %lu placements, %lu draw instances, %lu batches, %zu changed pixels; Shenzhen 250s: %lu/%lu/%lu, %zu pixels\n",(unsigned long)tv,(unsigned long)td,(unsigned long)tb,taipeiCityPixels,(unsigned long)sv,(unsigned long)sd,(unsigned long)sb,shenzhenCityPixels);
    std::printf("City test mesh encode CPU: Taipei %.3f ms, Shenzhen %.3f ms (single captures)\n",taipeiCity.encodeMs,shenzhenCity.encodeMs);
    if (tv!=980 || td!=1553 || sv!=431 || sd!=954 || !tb || !sb || taipeiCityPixels<100 || shenzhenCityPixels<100) { std::fprintf(stderr,"City geometry coverage failed\n"); return 1; }
    const auto textured=capture(device,queue,renderer,48,7), repeat=capture(device,queue,renderer,48,7);
    const auto plain=capture(device,queue,renderer,48,0), noNormal=capture(device,queue,renderer,48,5);
    const auto noOrmt=capture(device,queue,renderer,48,3), later=capture(device,queue,renderer,72,7), hidden=capture(device,queue,renderer,250,7,7);
    const auto planters=capture(device,queue,renderer,196,7,1), noPlanters=capture(device,queue,renderer,196,7,1|16384);
    size_t planterPixels=0;
    for(size_t i=0;i<planters.pixels.size();i+=4) if(std::memcmp(&planters.pixels[i],&noPlanters.pixels[i],3)) ++planterPixels;
    std::printf("Planter orchid mesh at 196s: %zu changed pixels against hero alone\n",planterPixels);
    if(planterPixels<20) { std::fprintf(stderr,"Planter orchid geometry did not contribute at 196s\n"); return 1; }
    const auto orchidOnly=capture(device,queue,renderer,48,7,1), cathedralOnly=capture(device,queue,renderer,48,7,2);
    const auto withoutTaipei=capture(device,queue,renderer,48,7,3), taipeiOnly=capture(device,queue,renderer,10,7,4);
    const auto shenzhen=capture(device,queue,renderer,250,7,8), shenzhenStatic=capture(device,queue,renderer,250,7,24);
    const auto shenzhenBefore=capture(device,queue,renderer,244.99f,7,8), shenzhenAfter=capture(device,queue,renderer,275.f,7,8);
    const auto shanghai=capture(device,queue,renderer,86,7,32), shanghaiStatic=capture(device,queue,renderer,86,7,96);
    const auto shanghaiBefore=capture(device,queue,renderer,81.99f,7,32), shanghaiAfter=capture(device,queue,renderer,90.f,7,32);
    const auto nonShanghaiDuring=capture(device,queue,renderer,86,7,15);
    const auto microbial=capture(device,queue,renderer,175,7,128), microbialScene=capture(device,queue,renderer,175,7,431);
    const auto withoutMicrobial=capture(device,queue,renderer,175,7,303);
    const auto noParcel=capture(device,queue,renderer,175,7,431|2048);
    const auto dawn=capture(device,queue,renderer,350,7,256), dawnScene=capture(device,queue,renderer,350,7,431);
    const auto withoutDawn=capture(device,queue,renderer,350,7,175);
    const auto orbitalMeshes=capture(device,queue,renderer,298,7,431);
    size_t repeatDiff=0; for(size_t i=0;i<textured.pixels.size();i+=4) if (std::memcmp(&textured.pixels[i],&repeat.pixels[i],3)) ++repeatDiff;
    std::printf("Repeated city capture differing pixels: %zu\n",repeatDiff);
    if (repeatDiff>100) { std::fprintf(stderr,"repeated capture differs excessively\n"); return 1; }
    size_t drawn=0, different=0, moved=0, hiddenDrawn=0, normalChanged=0, ormtChanged=0, cathedralChanged=0, cathedralDrawn=0, taipeiChanged=0, taipeiDrawn=0;
    size_t shenzhenDrawn=0, aircraftChanged=0, shenzhenOutside=0;
    size_t shanghaiDrawn=0, helicopterChanged=0, shanghaiOutside=0, nonShanghaiDrawn=0;
    size_t microbialDrawn=0,microbialChanged=0,dawnDrawn=0,dawnChanged=0,orbitalMeshDrawn=0,parcelChanged=0;
    for (size_t i=0;i<textured.pixels.size();i+=4) {
        if (std::memcmp(&textured.pixels[i],textured.pixels.data(),3)) ++drawn;
        if (std::memcmp(&textured.pixels[i],&plain.pixels[i],3)) ++different;
        if (std::memcmp(&textured.pixels[i],&later.pixels[i],3)) ++moved;
        if (std::memcmp(&textured.pixels[i],&noNormal.pixels[i],3)) ++normalChanged;
        if (std::memcmp(&textured.pixels[i],&noOrmt.pixels[i],3)) ++ormtChanged;
        if (std::memcmp(&hidden.pixels[i],hidden.pixels.data(),3)) ++hiddenDrawn;
        if (std::memcmp(&withoutTaipei.pixels[i],&orchidOnly.pixels[i],3)) ++cathedralChanged;
        if (std::memcmp(&cathedralOnly.pixels[i],cathedralOnly.pixels.data(),3)) ++cathedralDrawn;
        if (std::memcmp(&textured.pixels[i],&withoutTaipei.pixels[i],3)) ++taipeiChanged;
        if (std::memcmp(&taipeiOnly.pixels[i],taipeiOnly.pixels.data(),3)) ++taipeiDrawn;
        if (std::memcmp(&shenzhen.pixels[i],hidden.pixels.data(),3)) ++shenzhenDrawn;
        if (std::memcmp(&shenzhen.pixels[i],&shenzhenStatic.pixels[i],3)) ++aircraftChanged;
        if (std::memcmp(&shenzhenBefore.pixels[i],shenzhenBefore.pixels.data(),3) || std::memcmp(&shenzhenAfter.pixels[i],shenzhenAfter.pixels.data(),3)) ++shenzhenOutside;
        if (std::memcmp(&shanghai.pixels[i],hidden.pixels.data(),3)) ++shanghaiDrawn;
        if (std::memcmp(&shanghai.pixels[i],&shanghaiStatic.pixels[i],3)) ++helicopterChanged;
        if (std::memcmp(&shanghaiBefore.pixels[i],shanghaiBefore.pixels.data(),3) || std::memcmp(&shanghaiAfter.pixels[i],shanghaiAfter.pixels.data(),3)) ++shanghaiOutside;
        if (std::memcmp(&nonShanghaiDuring.pixels[i],nonShanghaiDuring.pixels.data(),3)) ++nonShanghaiDrawn;
        if (std::memcmp(&microbial.pixels[i],hidden.pixels.data(),3)) ++microbialDrawn;
        if (std::memcmp(&microbialScene.pixels[i],&withoutMicrobial.pixels[i],3)) ++microbialChanged;
        if (std::memcmp(&microbialScene.pixels[i],&noParcel.pixels[i],3)) ++parcelChanged;
        if (std::memcmp(&dawn.pixels[i],hidden.pixels.data(),3)) ++dawnDrawn;
        if (std::memcmp(&dawnScene.pixels[i],&withoutDawn.pixels[i],3)) ++dawnChanged;
        if (std::memcmp(&orbitalMeshes.pixels[i],hidden.pixels.data(),3)) ++orbitalMeshDrawn;
    }
    std::printf("Parcel 175s: %zu changed scene pixels; authored visibility, baked pose, line latch and fallback checked\n",parcelChanged);
    if (parcelChanged<50) { std::fprintf(stderr,"Parcel not visible in scene\n"); return 1; }
    if (drawn<500 || different<500 || moved<500 || normalChanged<100 || ormtChanged<100 || cathedralChanged<100 || cathedralDrawn<100 || taipeiDrawn<100 || hiddenDrawn!=0 || shenzhenDrawn<500 || aircraftChanged<100 || shenzhenOutside!=0 || shanghaiDrawn<500 || helicopterChanged<20 || shanghaiOutside!=0 || nonShanghaiDrawn!=0 || microbialDrawn<100 || microbialChanged<100 || dawnDrawn<100 || dawnChanged<100 || orbitalMeshDrawn!=0) {
        std::fprintf(stderr,"Orbital interval drew %zu ordinary-mesh pixels\n",orbitalMeshDrawn);
        std::fprintf(stderr,"Sanctuary drawn=%zu changed=%zu dawn drawn=%zu changed=%zu\n",microbialDrawn,microbialChanged,dawnDrawn,dawnChanged);
        std::fprintf(stderr,"Shanghai drawn=%zu police=%zu outside=%zu other=%zu\n",shanghaiDrawn,helicopterChanged,shanghaiOutside,nonShanghaiDrawn);
        std::fprintf(stderr,"Shenzhen drawn=%zu aircraft=%zu outside=%zu\n",shenzhenDrawn,aircraftChanged,shenzhenOutside);
        std::fprintf(stderr,"unexpected output: drawn=%zu textured=%zu moved=%zu normal=%zu ormt=%zu cathedral=%zu/%zu taipei=%zu/%zu hidden=%zu\n",drawn,different,moved,normalChanged,ormtChanged,cathedralDrawn,cathedralChanged,taipeiDrawn,taipeiChanged,hiddenDrawn); return 1;
    }
    NSBitmapImageRep* image=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:nil pixelsWide:640 pixelsHigh:360 bitsPerSample:8 samplesPerPixel:4
        hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:640*4 bitsPerPixel:32];
    if (std::getenv("BOO_CAPTURE_HERO")) for(float time : {30.f,45.f,48.f,105.f,196.f,350.f}) {
        const auto hero=capture(device,queue,renderer,time,7,1|16384);
        std::memcpy(image.bitmapData,hero.pixels.data(),hero.pixels.size());
        NSData* heroPng=[image representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        const std::string path=std::string(argv[3])+".hero-"+std::to_string((int)time)+".png";
        if (![heroPng writeToFile:@(path.c_str()) atomically:YES]) { std::fprintf(stderr,"hero PNG write failed\n"); return 1; }
    }
    std::memcpy(image.bitmapData,dawn.pixels.data(),dawn.pixels.size());
    NSData* png=[image representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    if (![png writeToFile:@(argv[3]) atomically:YES]) { std::fprintf(stderr,"PNG write failed\n"); return 1; }
    std::memcpy(image.bitmapData,microbial.pixels.data(),microbial.pixels.size());
    NSData* microbialPng=[image representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    const std::string microbialPath=std::string(argv[3])+".microbial.png";
    if (![microbialPng writeToFile:@(microbialPath.c_str()) atomically:YES]) { std::fprintf(stderr,"microbial PNG write failed\n"); return 1; }
    std::printf("%s | %lu orchid triangles | 48s: %zu visible pixels, %zu changed by material maps, 72s: %zu changed by camera\n",
        device.name.UTF8String,(unsigned long)renderer.triangleCount,drawn,different,moved);
    std::printf("Normal map changed %zu pixels; ORMT changed %zu; normal and GGX GPU calculations matched CPU reference (1e-5)\n",normalChanged,ormtChanged);
    std::printf("Cathedral: %lu original triangles, %zu standalone pixels, %zu changed in combined scene; act and transform boundary checks passed\n",(unsigned long)renderer.cathedralTriangleCount,cathedralDrawn,cathedralChanged);
    std::printf("Taipei and basin: %lu source triangles, %lu surveyed basin triangles replace %lu ground submeshes; %zu standalone pixels at 10s, %zu changed at 48s; act and placement checks passed\n",(unsigned long)renderer.taipeiTriangleCount,(unsigned long)renderer.surveyedBasinTriangleCount,(unsigned long)renderer.replacedGroundSubmeshCount,taipeiDrawn,taipeiChanged);
    std::printf("Shenzhen: %lu source triangles, %zu visible pixels at 250s, aircraft changes %zu pixels; act boundaries and rotor pivots passed\n",(unsigned long)renderer.shenzhenTriangleCount,shenzhenDrawn,aircraftChanged);
    std::printf("Shanghai: %lu source triangles, %lu generated police triangles, %zu visible pixels at 86s, helicopter changes %zu pixels; camera, bounds and rotor hubs passed\n",(unsigned long)renderer.shanghaiTriangleCount,(unsigned long)renderer.shanghaiPoliceTriangleCount,shanghaiDrawn,helicopterChanged);
    std::printf("Microbial sanctuary: %lu triangles, %zu standalone pixels and %zu changed in scene; baked iris checks passed\n",(unsigned long)renderer.microbialTriangleCount,microbialDrawn,microbialChanged);
    std::printf("Dawn: %lu triangles, %zu standalone pixels and %zu changed in scene; act and rise checks passed\n",(unsigned long)renderer.dawnTriangleCount,dawnDrawn,dawnChanged);
    std::printf("Repeated capture within pixel tolerance; diagnostic draw %.2f ms GPU\nDawn capture: %s\nMicrobial capture: %s\n",textured.gpuMs,argv[3],microbialPath.c_str());
    return 0;
} }
