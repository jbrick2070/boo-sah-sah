#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include "RotorWash.hpp"
#include "RotorWashRenderer.h"
#include "../mac-film-particles/ParticleTimeline.hpp"
#include "cue_seed.hpp"
#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdlib>
#include <cstdio>
#include <vector>
int main(int argc,const char* argv[]) { @autoreleasepool {
    if(argc!=4)return 2;
    constexpr int64_t rate=48000;
    const auto pre=macfilm::rotor::evaluate(245*rate-1,rate),start=macfilm::rotor::evaluate(245*rate,rate),last=macfilm::rotor::evaluate(275*rate-1,rate),end=macfilm::rotor::evaluate(275*rate,rate);
    if(pre.axisMotion[3]!=0 || start.axisMotion[3]!=1 || last.axisMotion[3]!=1 || end.axisMotion[3]!=0)return 1;
    const float expectedAxis[]{.508967594f,-.595068941f,.621968604f};
    const float expectedHub[]{.092514252f,10.781288050f,19.134184089f};
    for(int i=0;i<3;++i)if(std::abs(start.axisMotion[i]-expectedAxis[i])>1e-5f||std::abs(start.hubs[0][i]-expectedHub[i])>1e-5f){std::fprintf(stderr,"Source rotor transform mismatch\n");return 1;}
    for(int t:{245,250,260,274}) {
        const auto wash=macfilm::rotor::evaluate(t*rate,rate,.5f,.8f,false), muted=macfilm::rotor::evaluate(t*rate,rate,.01f,.8f,true);
        float axis2=0;for(int j=0;j<3;++j)axis2+=wash.axisMotion[j]*wash.axisMotion[j];
        if(std::abs(axis2-1)>1e-5f || std::abs(wash.axisMotion[3]-.5f)>1e-6f || std::abs(muted.axisMotion[3]-.15f)>1e-6f)return 1;
        for(int i=0;i<6;++i)if(std::abs(wash.hubs[i][3]-.72f)>1e-6f || std::abs(muted.hubs[i][3]-.64f)>1e-6f)return 1;
    }
    boo::CueSheet cueSheet; boo::ValidationReport cueReport;
    const std::string cueFile=std::string(argv[1])+"/cues/film_360s.json";
    if(!boo::loadCueSheetFromFile(cueFile,cueSheet,cueReport))return 1;
    for(int t:{245,250,260,274}) {
        const auto frame=macfilm::particles::evaluate(cueSheet,t*rate,640,360);
        if(frame.cue!=5 || frame.sim.seed!=0x2c50d3a2u || frame.sim.mode!=0 || frame.sim.count!=65536 || frame.sim.substeps!=16)return 1;
    }
    id<MTLDevice> device=MTLCreateSystemDefaultDevice();id<MTLCommandQueue> queue=[device newCommandQueue];NSError* error=nil;
    id<MTLLibrary> lib=[device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[2])] error:&error];
    const std::string cue=std::string(argv[1])+"/cues/film_360s.json";
    RotorWashRenderer* renderer=[[RotorWashRenderer alloc] initWithDevice:device library:lib cueSheet:[NSURL fileURLWithPath:@(cue.c_str())] error:&error];
    if(!renderer || !queue){std::fprintf(stderr,"rotor init failed %s\n",error.localizedDescription.UTF8String);return 1;}
    NSError* missingError=nil;
    id<MTLLibrary> missing=[device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[3])] error:&missingError];
    RotorWashRenderer* unavailable=[[RotorWashRenderer alloc] initWithDevice:device library:missing cueSheet:[NSURL fileURLWithPath:@(cue.c_str())] error:&missingError];
    if(!missing || unavailable || !missingError){std::fprintf(stderr,"Missing rotor shader was not reported\n");return 1;}

    macfilm::particles::SceneParams scene{};
    scene.eyeFov[3]=float(M_PI/2);scene.rightAspect[0]=1;scene.rightAspect[3]=1;scene.upTime[1]=1;scene.upTime[3]=1;
    scene.forwardReveal[2]=1;scene.forwardReveal[3]=1;scene.dimensionsFlags[0]=100;scene.dimensionsFlags[1]=100;scene.dimensionsFlags[2]=32|(1<<8);
    macfilm::rotor::RotorWash synthetic{};for(auto& hub:synthetic.hubs){hub[0]=0;hub[1]=4;hub[2]=10;hub[3]=.64f;}
    synthetic.axisMotion[1]=-1;synthetic.axisMotion[3]=1;
    struct Particle {float pos[4],vel[4];};std::vector<Particle> ps(700);for(auto& p:ps)p.vel[0]=.25f;
    struct Probe {uint32_t v,i;};const Probe probes[]{{0,16},{2,16},{0,400},{2,400},{0,768},{0,0}};
    const float expected[][12]{
        {.475512589f,2.617646946f,5.055511239f,10.111022478f,-1,.5f,10.455188344f,.43f,.316570020f,.575461648f,.784063336f,2},
        {.446716049f,2.541876990f,5.090825743f,10.181651487f,-1,.53125f,10.503652739f,.423575499f,.292029046f,.598639235f,.781336561f,2},
        {-.756794161f,-1.04f,4.984856039f,9.969712078f,-1,.5f,10.052337854f,.073041590f,.316570020f,.575461648f,.784063336f,2},
        {-.736343693f,-1.04f,4.911325418f,9.822650836f,-1,.53125f,9.904961962f,.070876719f,.292029046f,.598639235f,.781336561f,2},
        {0,0,0,0,0,0,0,0,0,0,0,0},
        {-.367715970f,3.859261827f,4.745140143f,9.490280287f,-1,0,10.251562652f,0,.630218142f,.279238421f,.818913127f,2},
    };
    id<MTLComputePipelineState> state=[device newComputePipelineStateWithFunction:[lib newFunctionWithName:@"filmRotorWashReference"] error:&error];
    id<MTLBuffer> particle=[device newBufferWithBytes:ps.data() length:ps.size()*sizeof(Particle) options:MTLResourceStorageModeShared];
    id<MTLBuffer> in=[device newBufferWithBytes:probes length:sizeof(probes) options:MTLResourceStorageModeShared];
    id<MTLBuffer> out=[device newBufferWithLength:sizeof(expected) options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> cmd=[queue commandBuffer];id<MTLComputeCommandEncoder> compute=[cmd computeCommandEncoder];
    if(!state||!particle||!in||!out||!compute)return 1;
    [compute setComputePipelineState:state];[compute setBuffer:particle offset:0 atIndex:0];[compute setBytes:&scene length:sizeof(scene) atIndex:1];
    [compute setBytes:&synthetic length:sizeof(synthetic) atIndex:2];[compute setBuffer:in offset:0 atIndex:3];[compute setBuffer:out offset:0 atIndex:4];
    [compute dispatchThreads:MTLSizeMake(6,1,1) threadsPerThreadgroup:MTLSizeMake(6,1,1)];[compute endEncoding];[cmd commit];[cmd waitUntilCompleted];
    const float* actual=static_cast<const float*>(out.contents);float maxError=0;
    for(int i=0;i<72;++i){if(!std::isfinite(actual[i]))return 1;maxError=std::max(maxError,std::abs(actual[i]-(&expected[0][0])[i]));}
    if(cmd.status!=MTLCommandBufferStatusCompleted || maxError>3e-5f){std::fprintf(stderr,"rotor vertex mismatch max %.8f\n",maxError);return 1;}
    const float padExpected[][12]{
        {.476730665f,3.807862044f,1.051865227f,2.103730454f,-1,.5f,4.376387471f,.43f,.316570020f,.575461648f,.784063336f,2},
        {.449044864f,3.805530675f,1.085618322f,2.171236645f,-1,.53125f,4.404313065f,.423575499f,.292029046f,.598639235f,.781336561f,2},
        {-.756794161f,3.73f,.984856039f,1.969712078f,-1,.5f,4.285487495f,.598517265f,.316570020f,.575461648f,.784063336f,2},
        {-.736343693f,3.73f,.911325418f,1.822650836f,-1,.53125f,4.216296728f,.580777885f,.292029046f,.598639235f,.781336561f,2},
        {0,0,0,0,0,0,0,0,0,0,0,0},
        {-.352985934f,3.866147855f,.748930859f,1.497861718f,-1,0,4.161164264f,0,.630218142f,.279238421f,.818913127f,2},
    };
    for(auto& hub:synthetic.hubs)hub[2]=2;
    cmd=[queue commandBuffer];compute=[cmd computeCommandEncoder];[compute setComputePipelineState:state];[compute setBuffer:particle offset:0 atIndex:0];
    [compute setBytes:&scene length:sizeof(scene) atIndex:1];[compute setBytes:&synthetic length:sizeof(synthetic) atIndex:2];
    [compute setBuffer:in offset:0 atIndex:3];[compute setBuffer:out offset:0 atIndex:4];
    [compute dispatchThreads:MTLSizeMake(6,1,1) threadsPerThreadgroup:MTLSizeMake(6,1,1)];[compute endEncoding];[cmd commit];[cmd waitUntilCompleted];
    actual=static_cast<const float*>(out.contents);
    for(int i=0;i<72;++i){if(!std::isfinite(actual[i]))return 1;maxError=std::max(maxError,std::abs(actual[i]-(&padExpected[0][0])[i]));}
    if(cmd.status!=MTLCommandBufferStatusCompleted || maxError>3e-5f){std::fprintf(stderr,"on-pad vertex mismatch %.8f\n",maxError);return 1;}
    std::printf("Twelve GPU air/canal/pad vertices vs independent source formulas: max error %.8f\n",maxError);
    const Probe seams[]{{2,0},{0,1},{5,10},{1,11},{2,384},{0,385},{5,394},{1,395}};
    id<MTLBuffer> seamInput=[device newBufferWithBytes:seams length:sizeof(seams) options:MTLResourceStorageModeShared];
    id<MTLBuffer> seamOutput=[device newBufferWithLength:8*12*sizeof(float) options:MTLResourceStorageModeShared];
    cmd=[queue commandBuffer];compute=[cmd computeCommandEncoder];if(!seamInput||!seamOutput||!compute)return 1;
    [compute setComputePipelineState:state];[compute setBuffer:particle offset:0 atIndex:0];[compute setBytes:&scene length:sizeof(scene) atIndex:1];
    [compute setBytes:&synthetic length:sizeof(synthetic) atIndex:2];[compute setBuffer:seamInput offset:0 atIndex:3];[compute setBuffer:seamOutput offset:0 atIndex:4];
    [compute dispatchThreads:MTLSizeMake(8,1,1) threadsPerThreadgroup:MTLSizeMake(8,1,1)];[compute endEncoding];[cmd commit];[cmd waitUntilCompleted];
    const float* seam=static_cast<const float*>(seamOutput.contents);float seamError=0;
    for(int i=0;i<8;i+=2)for(int c=0;c<12;++c)seamError=std::max(seamError,std::abs(seam[12*i+c]-seam[12*(i+1)+c]));
    if(cmd.status!=MTLCommandBufferStatusCompleted||seamError>1e-5f){std::fprintf(stderr,"rotor strand seam mismatch %.8f\n",seamError);return 1;}
    std::printf("Four adjacent air/surface strip endpoints match: max error %.8f\n",seamError);
    MTLTextureDescriptor* badDesc=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:4 height:4 mipmapped:NO];
    badDesc.usage=MTLTextureUsageShaderRead;id<MTLTexture> bad=[device newTextureWithDescriptor:badDesc];
    if(!bad||[renderer encode:[queue commandBuffer] hdr:bad distance:bad sample:250*rate]!=RotorWashEncodeFailed)return 1;
    constexpr NSUInteger w=640,h=360;
    struct Capture {std::vector<uint16_t> rgba;bool drawn;double gpu;};
    auto capture=[&](float seconds,float nearDepth,bool half,float background=0.f){
        MTLTextureDescriptor* hd=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float width:w height:h mipmapped:NO];hd.storageMode=MTLStorageModeShared;hd.usage=MTLTextureUsageRenderTarget;
        MTLTextureDescriptor* dd=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Float width:w height:h mipmapped:NO];dd.storageMode=MTLStorageModeShared;dd.usage=MTLTextureUsageShaderRead;
        id<MTLTexture> hdr=[device newTextureWithDescriptor:hd],depth=[device newTextureWithDescriptor:dd];
        std::vector<float> v(w*h,3200);for(NSUInteger y=0;y<h;++y)for(NSUInteger x=0;x<w;++x)if(!half||x<w/2)v[y*w+x]=nearDepth;
        [depth replaceRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0 withBytes:v.data() bytesPerRow:w*sizeof(float)];
        id<MTLCommandBuffer> command=[queue commandBuffer];MTLRenderPassDescriptor* pass=[MTLRenderPassDescriptor renderPassDescriptor];pass.colorAttachments[0].texture=hdr;
        pass.colorAttachments[0].loadAction=MTLLoadActionClear;pass.colorAttachments[0].storeAction=MTLStoreActionStore;pass.colorAttachments[0].clearColor=MTLClearColorMake(background,background,background,0);
        id<MTLRenderCommandEncoder> enc=[command renderCommandEncoderWithDescriptor:pass];[enc endEncoding];
        auto status=[renderer encode:command hdr:hdr distance:depth sample:int64_t(seconds*rate)];if(status==RotorWashEncodeFailed){std::fprintf(stderr,"rotor encoding failed\n");std::exit(1);}
        [command commit];[command waitUntilCompleted];if(command.status!=MTLCommandBufferStatusCompleted){std::fprintf(stderr,"rotor GPU failed %s\n",command.error.localizedDescription.UTF8String);std::exit(1);}
        Capture c{std::vector<uint16_t>(w*h*4),status==RotorWashEncodeDrawn,(command.GPUEndTime-command.GPUStartTime)*1000};
        [hdr getBytes:c.rgba.data() bytesPerRow:w*8 fromRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0];return c;
    };
    auto pixels=[](const Capture& a){size_t n=0;for(size_t i=0;i<a.rgba.size();i+=4)if(a.rgba[i]||a.rgba[i+1]||a.rgba[i+2])++n;return n;};
    size_t total=0;
    for(float t:{245.f,250.f,260.f,270.f,274.f}) {
        auto far=capture(t,3200,false), near=capture(t,.01f,false), split=capture(t,.01f,true), repeat=capture(t,3200,false);
        size_t left=0,right=0,different=0,mismatch=0;
        for(size_t y=0;y<h;++y)for(size_t x=0;x<w;++x){const size_t i=(y*w+x)*4;
            if(split.rgba[i]||split.rgba[i+1]||split.rgba[i+2]) (x<w/2?left:right)++;
            if(far.rgba[i]!=repeat.rgba[i]||far.rgba[i+1]!=repeat.rgba[i+1]||far.rgba[i+2]!=repeat.rgba[i+2])++different;
            if(x>=w/2&&(far.rgba[i]!=split.rgba[i]||far.rgba[i+1]!=split.rgba[i+1]||far.rgba[i+2]!=split.rgba[i+2]))++mismatch;
        }
        if(t==270.f && pixels(far)==0) {
            const auto f=macfilm::particles::evaluate(cueSheet,270*rate,w,h); const auto wsh=macfilm::rotor::evaluate(270*rate,rate);
            std::printf("270s camera: eye %.2f %.2f %.2f; rotor-0 %.2f %.2f %.2f; view %.2f %.2f %.2f\n",f.scene.eyeFov[0],f.scene.eyeFov[1],f.scene.eyeFov[2],wsh.hubs[0][0],wsh.hubs[0][1],wsh.hubs[0][2],f.scene.forwardReveal[0],f.scene.forwardReveal[1],f.scene.forwardReveal[2]);
        }
        auto n=pixels(far);total+=n;std::printf("%.0fs: %zu visible; near %zu; split %zu/%zu; repeat differences %zu; %.3f ms GPU\n",t,n,pixels(near),left,right,different,far.gpu);
        if(!far.drawn||pixels(near)||left||different>100||mismatch>100)return 1;
    }
    if(total<100){std::fprintf(stderr,"No authored rotor wash pixels\n");return 1;}
    for(float t:{244.f,275.f,298.f})if(capture(t,3200,false).drawn)return 1;
    auto base=capture(260,3200,false,.125f);size_t increased=0;
    for(size_t i=0;i<base.rgba.size();i+=4)for(int k=0;k<3;++k){if(base.rgba[i+k]<0x3000||base.rgba[i+k]>=0x7c00)return 1;if(base.rgba[i+k]>0x3000)++increased;}
    if(increased<10)return 1;
    if(std::getenv("BOO_ROTOR_PROFILE")) {
        constexpr NSUInteger pw=2560,ph=1440;
        MTLTextureDescriptor* hd=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float width:pw height:ph mipmapped:NO];hd.storageMode=MTLStorageModePrivate;hd.usage=MTLTextureUsageRenderTarget;
        MTLTextureDescriptor* dd=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Float width:pw height:ph mipmapped:NO];dd.storageMode=MTLStorageModePrivate;dd.usage=MTLTextureUsageRenderTarget|MTLTextureUsageShaderRead;
        id<MTLTexture> hdr=[device newTextureWithDescriptor:hd],depth=[device newTextureWithDescriptor:dd];if(!hdr||!depth)return 1;
        for(int seconds:{250,260}) {
            std::vector<double> gpu,cpu;
            for(int index=0;index<33;++index) {
                id<MTLCommandBuffer> c=[queue commandBuffer];MTLRenderPassDescriptor* pass=[MTLRenderPassDescriptor renderPassDescriptor];
                pass.colorAttachments[0].texture=hdr;pass.colorAttachments[0].loadAction=MTLLoadActionClear;pass.colorAttachments[0].storeAction=MTLStoreActionStore;
                pass.colorAttachments[1].texture=depth;pass.colorAttachments[1].loadAction=MTLLoadActionClear;pass.colorAttachments[1].storeAction=MTLStoreActionStore;
                pass.colorAttachments[1].clearColor=MTLClearColorMake(3200,0,0,0);
                id<MTLRenderCommandEncoder> enc=[c renderCommandEncoderWithDescriptor:pass];[enc endEncoding];
                auto begin=std::chrono::steady_clock::now();auto status=[renderer encode:c hdr:hdr distance:depth sample:seconds*rate];auto finish=std::chrono::steady_clock::now();
                [c commit];[c waitUntilCompleted];if(status!=RotorWashEncodeDrawn||c.status!=MTLCommandBufferStatusCompleted)return 1;
                if(index>=3){gpu.push_back((c.GPUEndTime-c.GPUStartTime)*1000);cpu.push_back(std::chrono::duration<double,std::milli>(finish-begin).count());}
            }
            std::sort(gpu.begin(),gpu.end());std::sort(cpu.begin(),cpu.end());
            std::printf("1440p %ds rotor simulation+draw+clears, 30 serial frames: GPU median %.3f p95 %.3f ms; CPU encode p95 %.3f ms\n",seconds,gpu[15],gpu[28],cpu[28]);
        }
    }
    std::printf("PASS source rotor poses, act boundaries, ray-distance occlusion, additive HDR and seek determinism (%zu RGB components raised)\n",increased);
    return 0;
} }
