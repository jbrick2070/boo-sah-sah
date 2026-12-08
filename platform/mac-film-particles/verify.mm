#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import "FilmParticleRenderer.h"
#include "ParticleTimeline.hpp"
#include "cue_seed.hpp"
#include <algorithm>
#include <cmath>
#include <chrono>
#include <cstdlib>
#include <cstdio>
#include <vector>

int main(int argc,const char* argv[]) { @autoreleasepool {
    if (argc!=3) return 2;
    const std::string cuePath=std::string(argv[1])+"/cues/film_360s.json";
    boo::CueSheet cues; boo::ValidationReport report;
    if(!boo::loadCueSheetFromFile(cuePath,cues,report) || cues.scenes.size()!=7) return 1;
    constexpr int64_t rate=48000;
    const struct { float t; unsigned cue; bool draws; unsigned mode,count; } cases[]{
        {0,0,true,0,65536},{44.99f,0,true,0,65536},{45,1,true,0,65536},
        {82,1,false,0,65536},{90,1,true,0,65536},{100,2,true,0,65536},
        {150,3,true,0,65536},{194.99f,3,true,0,65536},{195,4,true,1,102400},
        {244.99f,4,true,1,102400},{245,5,false,0,65536},{275,6,true,0,65536},
        {295,6,false,0,65536},{301,6,true,0,65536},{350,6,true,0,65536} };
    const char* names[]{"taipei_intro","mirror_intelligence","neural_velvet","madame_n","particle_mutiny","signal_hijack","silicon_rebellion"};
    for(const auto& c:cases){
        const auto sample=int64_t(c.t*rate); const auto frame=macfilm::particles::evaluate(cues,sample,640,360);
        auto expected=uint32_t(boo::mixDeterministicSeed(266203u,names[c.cue],c.cue))^0x243f6a88u;
        if(frame.cue!=c.cue || frame.drawable!=c.draws || frame.sim.mode!=c.mode || frame.sim.count!=c.count || frame.sim.seed!=expected || frame.sim.substeps!=16) {
            std::fprintf(stderr,"particle cue/routing mismatch at %.3f\n",c.t);return 1;
        }
    }
    for(int64_t t:{45,100,150,195,245,275}) {
        auto a=macfilm::particles::evaluate(cues,t*rate-1,640,360),b=macfilm::particles::evaluate(cues,t*rate,640,360);
        if(a.cue+1!=b.cue) {std::fprintf(stderr,"sample boundary mismatch %lld\n",t);return 1;}
    }
    if(macfilm::particles::evaluate(cues,360*rate,640,360).drawable) return 1;
    id<MTLDevice> device=MTLCreateSystemDefaultDevice();id<MTLCommandQueue> queue=[device newCommandQueue];NSError* error=nil;
    id<MTLLibrary> lib=[device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[2])] error:&error];
    FilmParticleRenderer* renderer=[[FilmParticleRenderer alloc] initWithDevice:device library:lib cueSheet:[NSURL fileURLWithPath:@(cuePath.c_str())] error:&error];
    if(!renderer || !queue){std::fprintf(stderr,"particle init failed %s\n",error.localizedDescription.UTF8String);return 1;}
    MTLTextureDescriptor* badDescriptor=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:4 height:4 mipmapped:NO];
    badDescriptor.usage=MTLTextureUsageRenderTarget; id<MTLTexture> bad=[device newTextureWithDescriptor:badDescriptor];
    if(!bad || [renderer encode:[queue commandBuffer] hdr:bad distance:bad sample:48*rate]!=FilmParticleEncodeFailed) {
        std::fprintf(stderr,"Invalid target did not report failure\n"); return 1;
    }
    MTLTextureDescriptor* wrongUsageDesc=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float width:4 height:4 mipmapped:NO];
    wrongUsageDesc.usage=MTLTextureUsageShaderRead;
    id<MTLTexture> wrongUsage=[device newTextureWithDescriptor:wrongUsageDesc];
    MTLTextureDescriptor* validDepthDesc=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Float width:4 height:4 mipmapped:NO];
    validDepthDesc.usage=MTLTextureUsageShaderRead;id<MTLTexture> validDepth=[device newTextureWithDescriptor:validDepthDesc];
    if(!wrongUsage || !validDepth || [renderer encode:[queue commandBuffer] hdr:wrongUsage distance:validDepth sample:48*rate]!=FilmParticleEncodeFailed) {
        std::fprintf(stderr,"Non-renderable HDR did not report failure\n");return 1;
    }
    macfilm::particles::SceneParams testScene{};
    testScene.eyeFov[3]=float(M_PI/2);testScene.rightAspect[0]=1;testScene.rightAspect[3]=1;
    testScene.upTime[1]=1;testScene.forwardReveal[2]=1;testScene.forwardReveal[3]=1;
    testScene.dimensionsFlags[0]=100;testScene.dimensionsFlags[1]=100;testScene.dimensionsFlags[2]=32|(1<<8);
    const float testParticle[]{0,0,3,.5f,0,1,0,.2f};
    id<MTLBuffer> input=[device newBufferWithBytes:testParticle length:sizeof(testParticle) options:MTLResourceStorageModeShared];
    id<MTLBuffer> vertexValues=[device newBufferWithLength:12*sizeof(float) options:MTLResourceStorageModeShared];
    id<MTLComputePipelineState> vertexRef=[device newComputePipelineStateWithFunction:[lib newFunctionWithName:@"filmParticleVertexReference"] error:&error];
    id<MTLCommandBuffer> vertexCmd=[queue commandBuffer];id<MTLComputeCommandEncoder> vertexEnc=[vertexCmd computeCommandEncoder];
    if(!input || !vertexValues || !vertexRef || !vertexEnc)return 1;
    [vertexEnc setComputePipelineState:vertexRef];[vertexEnc setBuffer:input offset:0 atIndex:0];
    [vertexEnc setBytes:&testScene length:sizeof(testScene) atIndex:1];[vertexEnc setBuffer:vertexValues offset:0 atIndex:2];
    [vertexEnc dispatchThreads:MTLSizeMake(1,1,1) threadsPerThreadgroup:MTLSizeMake(1,1,1)];[vertexEnc endEncoding];[vertexCmd commit];[vertexCmd waitUntilCompleted];
    const float vertexExpected[]{.045f,-.135f,1.5f,3.f,-1.f,-1.f,3.f,.031733333f,.0448f,.06272f,.08064f,0};
    const float* vertexActual=static_cast<const float*>(vertexValues.contents);float vertexError=0;
    for(int i=0;i<12;++i){if(!std::isfinite(vertexActual[i]))return 1;vertexError=std::max(vertexError,std::abs(vertexActual[i]-vertexExpected[i]));}
    if(vertexCmd.status!=MTLCommandBufferStatusCompleted || vertexError>1e-5f){std::fprintf(stderr,"particle vertex reference mismatch %.8f\n",vertexError);return 1;}
    std::printf("GPU rain billboard/energy matches independent source reference: max error %.8f\n",vertexError);
    id<MTLComputePipelineState> profile=[device newComputePipelineStateWithFunction:[lib newFunctionWithName:@"filmParticleProfileReference"] error:&error];
    id<MTLBuffer> values=[device newBufferWithLength:12*sizeof(float) options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> reference=[queue commandBuffer]; id<MTLComputeCommandEncoder> check=[reference computeCommandEncoder];
    if(!profile || !values || !check)return 1;
    [check setComputePipelineState:profile];[check setBuffer:values offset:0 atIndex:0];
    [check dispatchThreads:MTLSizeMake(3,1,1) threadsPerThreadgroup:MTLSizeMake(3,1,1)];[check endEncoding];[reference commit];[reference waitUntilCompleted];
    const float expected[]{.121226163f,.242452327f,.363678490f,1,.069164764f,.305648961f,.214395680f,1,.64f,0,1,1};
    const float* actual=static_cast<const float*>(values.contents);float maxError=0;
    for(int i=0;i<12;++i){if(!std::isfinite(actual[i]))return 1;maxError=std::max(maxError,std::abs(actual[i]-expected[i]));}
    if(reference.status!=MTLCommandBufferStatusCompleted || maxError>1e-5f){std::fprintf(stderr,"particle profile mismatch %.8f\n",maxError);return 1;}
    std::printf("GPU rain/mote shading and soft depth match scalar source formulas: max error %.8f\n",maxError);
    constexpr NSUInteger w=640,h=360;
    struct Capture {std::vector<uint16_t> data;double gpu;bool drawn;};
    auto capture=[&](float seconds,float nearDepth,bool half,float clearValue=0.f) {
        MTLTextureDescriptor* hd=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float width:w height:h mipmapped:NO];
        hd.storageMode=MTLStorageModeShared;hd.usage=MTLTextureUsageRenderTarget;
        MTLTextureDescriptor* dd=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Float width:w height:h mipmapped:NO];
        dd.storageMode=MTLStorageModeShared;dd.usage=MTLTextureUsageShaderRead;
        id<MTLTexture> hdr=[device newTextureWithDescriptor:hd],depth=[device newTextureWithDescriptor:dd];
        std::vector<float> values(w*h,3200.f);for(NSUInteger y=0;y<h;++y)for(NSUInteger x=0;x<w;++x)if(!half || x<w/2)values[y*w+x]=nearDepth;
        [depth replaceRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0 withBytes:values.data() bytesPerRow:w*sizeof(float)];
        id<MTLCommandBuffer> command=[queue commandBuffer];MTLRenderPassDescriptor* clear=[MTLRenderPassDescriptor renderPassDescriptor];
        clear.colorAttachments[0].texture=hdr;clear.colorAttachments[0].loadAction=MTLLoadActionClear;clear.colorAttachments[0].storeAction=MTLStoreActionStore;
        clear.colorAttachments[0].clearColor=MTLClearColorMake(clearValue,clearValue,clearValue,0);
        id<MTLRenderCommandEncoder> encoder=[command renderCommandEncoderWithDescriptor:clear];[encoder endEncoding];
        auto status=[renderer encode:command hdr:hdr distance:depth sample:int64_t(seconds*rate)];
        if(status==FilmParticleEncodeFailed){std::fprintf(stderr,"particle encode failed\n");std::exit(1);}
        bool drawn=status==FilmParticleEncodeDrawn;
        [command commit];[command waitUntilCompleted];
        if(command.status!=MTLCommandBufferStatusCompleted){std::fprintf(stderr,"particle GPU failed %s\n",command.error.localizedDescription.UTF8String);std::exit(1);}
        Capture result{std::vector<uint16_t>(w*h*4),1000.0*(command.GPUEndTime-command.GPUStartTime),drawn};
        [hdr getBytes:result.data.data() bytesPerRow:w*8 fromRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0];return result;
    };
    auto pixels=[](const Capture& a){size_t n=0;for(size_t i=0;i<a.data.size();i+=4)if(a.data[i]||a.data[i+1]||a.data[i+2])++n;return n;};
    for(float t:{48.f,175.f,220.f,350.f}) {
        auto blocked=capture(t,0.01f,false), visible=capture(t,3200.f,false),split=capture(t,0.01f,true),repeat=capture(t,3200.f,false);
        size_t left=0,right=0,changed=0,rightMismatch=0;for(size_t y=0;y<h;++y)for(size_t x=0;x<w;++x){size_t i=(y*w+x)*4;
            bool on=split.data[i]||split.data[i+1]||split.data[i+2];if(on)(x<w/2?left:right)++;
            if(x>=w/2 && (visible.data[i]!=split.data[i] || visible.data[i+1]!=split.data[i+1] || visible.data[i+2]!=split.data[i+2]))++rightMismatch;
            if(visible.data[i]!=repeat.data[i] || visible.data[i+1]!=repeat.data[i+1] || visible.data[i+2]!=repeat.data[i+2])++changed;}
        std::printf("%.0fs: %zu visible pixels; near=%zu, split=%zu/%zu, repeated differences=%zu; GPU %.3f ms\n",t,pixels(visible),pixels(blocked),left,right,changed,visible.gpu);
        if(!visible.drawn || pixels(visible)<2 || pixels(blocked)!=0 || left!=0 || rightMismatch>100 || changed>100) return 1;
    }
    auto additive=capture(220,3200,false,.125f); size_t increased=0;
    for(size_t i=0;i<additive.data.size();i+=4)for(int c=0;c<3;++c) {
        if(additive.data[i+c]<0x3000u || additive.data[i+c]>=0x7c00u) {std::fprintf(stderr,"HDR additive output invalid\n");return 1;}
        if(additive.data[i+c]>0x3000u) ++increased;
    }
    if(increased<100){std::fprintf(stderr,"Particle HDR did not add to scene\n");return 1;}
    std::printf("HDR additive check: %zu RGB components increased above the existing scene\n",increased);
    for(float t:{86.f,250.f,298.f}) if(capture(t,3200,false).drawn){std::fprintf(stderr,"excluded act drew particles at %.1f\n",t);return 1;}
    if(std::getenv("BOO_PARTICLE_PROFILE")) {
        constexpr NSUInteger pw=2560,ph=1440;
        MTLTextureDescriptor* hd=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float width:pw height:ph mipmapped:NO];
        hd.storageMode=MTLStorageModePrivate;hd.usage=MTLTextureUsageRenderTarget;
        MTLTextureDescriptor* dd=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Float width:pw height:ph mipmapped:NO];
        dd.storageMode=MTLStorageModePrivate;dd.usage=MTLTextureUsageRenderTarget|MTLTextureUsageShaderRead;
        id<MTLTexture> hdr=[device newTextureWithDescriptor:hd],depth=[device newTextureWithDescriptor:dd];
        if(!hdr || !depth)return 1;
        std::vector<double> times,cpu;
        for(int frame=0;frame<33;++frame){
            id<MTLCommandBuffer> command=[queue commandBuffer];MTLRenderPassDescriptor* pass=[MTLRenderPassDescriptor renderPassDescriptor];
            pass.colorAttachments[0].texture=hdr;pass.colorAttachments[0].loadAction=MTLLoadActionClear;pass.colorAttachments[0].storeAction=MTLStoreActionStore;
            pass.colorAttachments[1].texture=depth;pass.colorAttachments[1].loadAction=MTLLoadActionClear;pass.colorAttachments[1].storeAction=MTLStoreActionStore;
            pass.colorAttachments[1].clearColor=MTLClearColorMake(3200,0,0,0);
            id<MTLRenderCommandEncoder> enc=[command renderCommandEncoderWithDescriptor:pass];[enc endEncoding];
            auto begin=std::chrono::steady_clock::now();bool ok=[renderer encode:command hdr:hdr distance:depth sample:220*rate]==FilmParticleEncodeDrawn;
            auto end=std::chrono::steady_clock::now();[command commit];[command waitUntilCompleted];
            if(!ok || command.status!=MTLCommandBufferStatusCompleted)return 1;
            if(frame>=3){times.push_back((command.GPUEndTime-command.GPUStartTime)*1000);cpu.push_back(std::chrono::duration<double,std::milli>(end-begin).count());}
        }
        std::sort(times.begin(),times.end());std::sort(cpu.begin(),cpu.end());
        std::printf("1440p mutiny 102400 particles, simulation+draw+clear, 30 serial GPU frames: median %.3f p95 %.3f ms; CPU encode p95 %.3f ms\n",times[15],times[28],cpu[28]);
    }
    std::printf("PASS seven cue seeds, sample boundaries, counts, routing, instanced HDR, deterministic seek and near/split depth occlusion\n");return 0;
} }
