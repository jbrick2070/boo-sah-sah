#import "FilmPathIrradiance.h"
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <simd/simd.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <stdexcept>
#include <string>
#include <vector>
namespace boo { void startupReading(const std::filesystem::path&) {} void startupAssetLoaded(const std::filesystem::path&) {} }
void require(bool v,const char* why) { if(!v) throw std::runtime_error(why); }
struct Input { vector_float4 direct,emission,other,baseIrradiance,base,f0,stageTrim,pathIrradiance; float metallic,occlusion,weight; uint32_t valid,material,padding[3]; };
struct Output { vector_float4 direct,emission,diffuse,combined; };
static_assert(sizeof(Input)==160 && sizeof(Output)==64);
struct Gate { float distance,metallic; uint32_t material,part,act,pathLevel,aovMode,temporalSampling,forceTemporal,alphaCutout; };
static_assert(sizeof(Gate)==40);
float referenceWeight(const Gate& s) {
    if(s.alphaCutout || !s.pathLevel || s.aovMode || (s.part>=900 && s.part<920) || !(s.metallic<.98f)) return 0;
    switch(s.material) { case 3: case 4: case 7: case 12: case 17: case 18: case 21: case 34: case 35: case 40: return 0; }
    if(s.material==9 && s.act==2) return 0;
    float t=std::clamp((s.distance-150.f)/80.f,0.f,1.f);
    return (1.f-t*t*(3.f-2.f*t))*((s.temporalSampling || s.forceTemporal) ? 1.f : .55f);
}
void verifyEligibility(id<MTLDevice> device,id<MTLCommandQueue> queue,id<MTLLibrary> library) {
    std::vector<Gate> cases;
    for(uint32_t material=0;material<42;++material) for(uint32_t act:{1u,2u})
    for(uint32_t part:{899u,900u,919u,920u}) for(float distance:{0.f,149.f,150.f,151.f,190.f,229.f,230.f,231.f})
    for(float metallic:{0.f,.9799f,.98f,1.f}) for(uint32_t mode=0;mode<7;++mode) {
        Gate s{distance,metallic,material,part,act,1,0,0,0,0};
        if(mode==1) s.pathLevel=0; if(mode==2) s.aovMode=1; if(mode==3) s.alphaCutout=1;
        if(mode==4) s.temporalSampling=1; if(mode==5) s.forceTemporal=1; if(mode==6) s.pathLevel=3;
        cases.push_back(s);
    }
    NSError* error=nil; auto function=[library newFunctionWithName:@"filmPathEligibility"];
    auto pipeline=function?[device newComputePipelineStateWithFunction:function error:&error]:nil;
    auto input=[device newBufferWithBytes:cases.data() length:cases.size()*sizeof(Gate) options:MTLResourceStorageModeShared];
    auto output=[device newBufferWithLength:cases.size()*sizeof(float) options:MTLResourceStorageModeShared];
    require(pipeline && input && output,"Path eligibility setup failed");
    auto command=[queue commandBuffer]; auto encoder=[command computeCommandEncoder]; [encoder setComputePipelineState:pipeline];
    [encoder setBuffer:input offset:0 atIndex:0]; [encoder setBuffer:output offset:0 atIndex:1];
    [encoder dispatchThreads:MTLSizeMake(cases.size(),1,1) threadsPerThreadgroup:MTLSizeMake(64,1,1)];
    [encoder endEncoding]; [command commit]; [command waitUntilCompleted];
    require(command.status==MTLCommandBufferStatusCompleted,"Path eligibility GPU failed");
    auto actual=(const float*)output.contents; float maxError=0; size_t enabled=0,disabled=0;
    for(size_t i=0;i<cases.size();++i) {
        float expected=referenceWeight(cases[i]); maxError=std::max(maxError,std::abs(expected-actual[i]));
        require(std::isfinite(actual[i]) && std::abs(expected-actual[i])<.00001f,"Path eligibility differs from source gate");
        if(expected>0) ++enabled; else ++disabled;
    }
    require(enabled>100 && disabled>100,"Path eligibility coverage insufficient");
    std::printf("PASS %zu source path eligibility and distance-weight cases: %zu enabled, %zu disabled, max error %.8f\n",cases.size(),enabled,disabled,maxError);
}
int run(const char* assets,const char* libPath,const char* noPathLib) {
    auto device=MTLCreateSystemDefaultDevice(); auto queue=[device newCommandQueue]; NSError* error=nil;
    auto library=[device newLibraryWithURL:[NSURL fileURLWithPath:[NSString stringWithUTF8String:libPath]] error:&error];
    auto missing=[device newLibraryWithURL:[NSURL fileURLWithPath:[NSString stringWithUTF8String:noPathLib]] error:&error];
    require(device && queue && library && missing,"Metal setup failed");
    verifyEligibility(device,queue,library);
    auto fallback=[[FilmPathIrradiance alloc] initWithDevice:device queue:queue library:missing assetRoot:[NSURL fileURLWithPath:[NSString stringWithUTF8String:assets]] error:&error];
    require(!fallback && error,"Missing-shader fallback failed"); error=nil;
    auto path=[[FilmPathIrradiance alloc] initWithDevice:device queue:queue library:library assetRoot:[NSURL fileURLWithPath:[NSString stringWithUTF8String:assets]] error:&error];
    if(!path) { std::fprintf(stderr,"%s\n",error.localizedDescription.UTF8String); throw std::runtime_error("Path setup failed"); }
    require([path supportsSeconds:48.f] && ![path supportsSeconds:47.99f] && ![path supportsSeconds:NAN],"Time boundary failed");
    constexpr uint32_t width=320,height=180,n=width*height;
    auto td=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float width:width height:height mipmapped:NO];
    td.storageMode=MTLStorageModeShared; td.usage=MTLTextureUsageShaderRead; auto dimensions=[device newTextureWithDescriptor:td];
    td=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Float width:width height:height mipmapped:NO];
    td.storageMode=MTLStorageModePrivate; td.usage=MTLTextureUsageShaderRead|MTLTextureUsageShaderWrite; auto depth=[device newTextureWithDescriptor:td];
    auto read=[device newBufferWithLength:n*8 options:MTLResourceStorageModeShared]; auto command=[queue commandBuffer];
    require([path encodeTestDepth:command texture:depth error:&error],"Depth fixture unavailable");
    require(![path encode:command dimensionsFrom:dimensions sceneDistance:depth seconds:47.f frame:0 error:&error],"Unsupported time should not output irradiance");
    auto irradiance=[path encode:command dimensionsFrom:dimensions sceneDistance:depth seconds:48.f frame:0 error:&error];
    require(irradiance,"Path output unavailable"); auto blit=[command blitCommandEncoder];
    [blit copyFromTexture:irradiance sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(width,height,1)
                 toBuffer:read destinationOffset:0 destinationBytesPerRow:width*8 destinationBytesPerImage:n*8];
    [blit endEncoding]; [command commit]; [command waitUntilCompleted]; require(command.status==MTLCommandBufferStatusCompleted,"Irradiance GPU failed");
    auto pixels=(const _Float16*)read.contents; std::vector<Input> input(n); size_t active=0,masked=0,clamped=0,zero=0,sheen=0;
    for(uint32_t i=0;i<n;++i) {
        auto& x=input[i]; float v=float(i%97)/96.f;
        x.direct={.3f+v,.2f,.4f,1}; x.emission={.1f,.8f+v,.5f,1}; x.other={.2f,.15f,.12f,0};
        x.baseIrradiance={.22f,.35f,.46f,0}; x.base={.3f+v*.3f,.7f,.2f,0}; x.f0={.04f,.1f,.25f,0}; x.stageTrim={.1f,.2f,.3f,0};
        x.pathIrradiance={float(pixels[4*i]),float(pixels[4*i+1]),float(pixels[4*i+2]),0};
        x.valid=float(pixels[4*i+3])>.5f; x.metallic=.3f; x.occlusion=.72f; x.weight=std::array<float,4>{0.f,.25f,.55f,1.f}[i%4];
        x.material=(i%7==0)?20u:1u;
        if(i%37==0 && x.valid) { x.pathIrradiance={18.f,20.f,24.f,0}; ++clamped; }
        if(x.valid) ++active; else ++masked; if(x.weight==0.f) ++zero; if(x.material==20) ++sheen;
        if(i%width<width/8) require(!x.valid,"Closer occluder was not masked");
    }
    require(active>100 && masked>100 && clamped>100 && zero>100 && sheen>100,"Insufficient replacement case coverage");
    auto in=[device newBufferWithBytes:input.data() length:n*sizeof(Input) options:MTLResourceStorageModeShared];
    auto out=[device newBufferWithLength:n*sizeof(Output) options:MTLResourceStorageModeShared];
    auto fun=[library newFunctionWithName:@"filmReplaceDiffuseIbl"]; auto pipeline=[device newComputePipelineStateWithFunction:fun error:&error];
    require(in && out && pipeline,"Split pipeline unavailable");
    auto encode=[&]()->double { auto c=[queue commandBuffer]; auto e=[c computeCommandEncoder]; [e setComputePipelineState:pipeline];
        [e setBuffer:in offset:0 atIndex:0]; [e setBuffer:out offset:0 atIndex:1];
        [e dispatchThreads:MTLSizeMake(n,1,1) threadsPerThreadgroup:MTLSizeMake(64,1,1)]; [e endEncoding];
        [c commit]; [c waitUntilCompleted]; require(c.status==MTLCommandBufferStatusCompleted,"Split GPU failed"); return (c.GPUEndTime-c.GPUStartTime)*1000; };
    (void)encode(); const auto* actual=(const Output*)out.contents; float maxError=0; size_t replaced=0;
    for(size_t i=0;i<n;++i) {
        const auto& x=input[i]; const auto& y=actual[i];
        require(std::memcmp(&x.direct,&y.direct,sizeof(vector_float4))==0 && std::memcmp(&x.emission,&y.emission,sizeof(vector_float4))==0,"Direct or emission changed");
        for(int c=0;c<3;++c) {
            float irr=x.baseIrradiance[c];
            if(x.valid && x.weight>0) irr=irr+(std::min(x.pathIrradiance[c],12.f)-irr)*x.weight;
            float kd=(1.f-x.f0[c])*(1.f-x.metallic);
            float diff=(kd*x.base[c]+(x.material==20?x.stageTrim[c]:0))*irr*x.occlusion;
            float total=x.direct[c]+x.emission[c]+x.other[c]+diff;
            maxError=std::max({maxError,std::abs(diff-y.diffuse[c]),std::abs(total-y.combined[c])});
            require(std::isfinite(y.combined[c]),"Nonfinite composite");
            if(x.valid && x.weight>0 && std::abs(diff-((kd*x.base[c]+(x.material==20?x.stageTrim[c]:0))*x.baseIrradiance[c]*x.occlusion))>.0001f) ++replaced;
        }
    }
    require(maxError<.00001f && replaced>100,"Source split differs from CPU or failed to replace");
    std::printf("PASS %u split samples vs scalar source equations; max error %.8f; %zu valid, %zu masked, %zu capped, %zu mat20 sheen, %zu zero-weight; %zu RGB components replaced; direct and emission bit-identical\n",n,maxError,active,masked,clamped,sheen,zero,replaced);
    std::vector<double> times; for(int i=0;i<33;++i) { auto ms=encode(); if(i>=3) times.push_back(ms); }
    std::sort(times.begin(),times.end()); std::printf("%ux%u split-only GPU p95 %.4f ms (30 frames); excludes path and render graph\n",width,height,times[28]);
    return 0;
}
int main(int argc,char** argv) { @autoreleasepool { if(argc!=4) return 2; try { return run(argv[1],argv[2],argv[3]); } catch(const std::exception& e) {std::fprintf(stderr,"FAIL: %s\n",e.what()); return 1;} } }
