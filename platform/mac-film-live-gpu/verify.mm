#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import "OriginalOpaqueRenderer.h"
#include "../mac-film-live-scene/LiveScene.hpp"
#include "../mac-scene-evaluator/ScenePackets.hpp"
#include <chrono>
#include <cmath>
#include <cstring>
#include <iostream>
#include <stdexcept>
#include <thread>
#include <vector>
using namespace boo;
using namespace boo::mac;
extern "C" bool BSSFixtureSet(const LiveScene::Output*);
FilmSceneConstants windowsSourceReference(const FrameContext&,const M1CameraState&,const FilmSceneOptions&);
void check(bool ok,const char* text){if(!ok)throw std::runtime_error(text ? text : "unknown failure");}
struct Capture { std::vector<_Float16> color;std::vector<float> depth; };
int main(int argc,char** argv) { @autoreleasepool {
    check(argc==5,"expected assets, cues, shader directory and compiled model");
    id<MTLDevice> device=MTLCreateSystemDefaultDevice();check(device!=nil,"Metal unavailable");auto queue=[device newCommandQueue];NSError* error=nil;
    auto renderer=[[OriginalOpaqueRenderer alloc] initWithDevice:device assetRoot:[NSURL fileURLWithPath:@(argv[1])] shaderDirectory:[NSURL fileURLWithPath:@(argv[3])] error:&error];
    check(renderer!=nil,error.localizedDescription.UTF8String);
    auto missing=[[OriginalOpaqueRenderer alloc] initWithDevice:device assetRoot:[NSURL fileURLWithPath:@(argv[1])] shaderDirectory:[NSURL fileURLWithPath:@"/nonexistent-boo-shader"] error:&error];
    check(!missing && error,"missing shader did not report failure");
    id<MTLTexture> targets[3];int slots[]={0,1,7};auto pass=[MTLRenderPassDescriptor renderPassDescriptor];
    for(int i=0;i<3;++i) { auto d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:i?MTLPixelFormatR32Float:MTLPixelFormatRGBA16Float width:320 height:180 mipmapped:NO];
        d.storageMode=MTLStorageModeShared;d.usage=MTLTextureUsageRenderTarget;targets[i]=[device newTextureWithDescriptor:d];check(targets[i],"target allocation failed");
        auto a=pass.colorAttachments[slots[i]];a.texture=targets[i];a.loadAction=MTLLoadActionClear;a.storeAction=MTLStoreActionStore;a.clearColor=MTLClearColorMake(-1,-1,-1,-1);
    }
    auto d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float width:320 height:180 mipmapped:NO];
    d.storageMode=MTLStorageModePrivate;d.usage=MTLTextureUsageRenderTarget;pass.depthAttachment.texture=[device newTextureWithDescriptor:d];
    pass.depthAttachment.loadAction=MTLLoadActionClear;pass.depthAttachment.clearDepth=1;pass.depthAttachment.storeAction=MTLStoreActionDontCare;
    const auto region=MTLRegionMake2D(0,0,320,180);
    auto draw=[&](const LiveScene::Output& o) {
        check(o.valid && BSSFixtureSet(&o),"valid live input rejected");
        auto expected=windowsSourceReference(o.controls.frame,o.camera,FilmSceneOptions{320,180,true,false,{}});
        check(std::memcmp(&o.scene.constants,&expected,sizeof(expected))==0,"Scene bytes differ from original Windows assignment");
        auto cmd=[queue commandBuffer];auto enc=[cmd renderCommandEncoderWithDescriptor:pass];NSError* e=nil;
        const float seconds=float(double(o.controls.frame.samplePosition)/48000);
        check([renderer encode:enc seconds:seconds width:320 height:180 error:&e],e.localizedDescription.UTF8String);
        [enc endEncoding];[cmd commit];[cmd waitUntilCompleted];check(cmd.status==MTLCommandBufferStatusCompleted,cmd.error.localizedDescription.UTF8String);
        Capture capture{std::vector<_Float16>(320*180*4),std::vector<float>(320*180)};std::vector<float> dof(320*180);
        [targets[0] getBytes:capture.color.data() bytesPerRow:320*8 fromRegion:region mipmapLevel:0];
        [targets[1] getBytes:capture.depth.data() bytesPerRow:320*4 fromRegion:region mipmapLevel:0];
        [targets[2] getBytes:dof.data() bytesPerRow:320*4 fromRegion:region mipmapLevel:0];
        size_t coverage=0;for(size_t p=0;p<capture.depth.size();++p) {
            check(std::isfinite(capture.depth[p]) && capture.depth[p]==dof[p],"distance outputs differ");
            for(int k=0;k<3;++k)check(std::isfinite(float(capture.color[p*4+k])),"nonfinite HDR");
            coverage+=capture.depth[p]>0;
        }
        check(coverage>50 && renderer.opaquePacketCount>0,"source mesh produced no visible output");
        std::cout<<"GPU-completed "<<seconds<<"s: "<<renderer.opaquePacketCount<<" opaque packets, "<<coverage<<" covered pixels; glass "<<renderer.skippedGlassCount<<", cutout "<<renderer.skippedCutoutCount<<" and unresolved "<<renderer.unresolvedCount<<" excluded\n";
        return capture;
    };
    LiveScene scripted(argv[2],"/nonexistent-boo-model");LiveScene::Input i{};i.controls.timingValid=true;i.controls.dt=.016;i.scene.width=320;i.scene.height=180;
    Capture first105{};LiveScene::Output fallback154{};size_t index=0;
    for(float t:{86.f,105.f,154.f,175.f,250.f,350.f}) {
        const uint64_t seq=++index;scripted.beginSeek(seq);i.controls.timeline=seq-1;i.controls.frame=uint64_t(t*48000);
        auto old=scripted.update(i);check(!old.valid && !BSSFixtureSet(&old),"pre-seek timeline accepted");
        // An invalidated input must not silently draw the previous scene.
        auto cmd=[queue commandBuffer];auto enc=[cmd renderCommandEncoderWithDescriptor:pass];NSError* e=nil;
        check(![renderer encode:enc seconds:t width:320 height:180 error:&e] && e,"stale scene was rendered");
        [enc endEncoding];[cmd commit];[cmd waitUntilCompleted];check(cmd.status==MTLCommandBufferStatusCompleted,"invalid scene clear failed");
        std::vector<float> clear(320*180);[targets[1] getBytes:clear.data() bytesPerRow:320*4 fromRegion:region mipmapLevel:0];
        for(float v:clear)check(v==-1,"rejected scene modified a target");
        i.controls.timeline=seq;auto live=scripted.update(i);
        check(live.valid && live.controls.seeking && !live.controls.neural && !live.controls.liveBands,"scripted/analytical fallback mismatch");
        auto image=draw(live);
        if(t==105)first105=image;if(t==154)fallback154=live;
    }
    scripted.beginSeek(++index);i.controls.frame=105*48000;i.controls.timeline=index;auto again=scripted.update(i);auto repeated=draw(again);
    check(first105.color==repeated.color && first105.depth==repeated.depth,"seek return did not reproduce same source output");
    LiveScene neural(argv[2],argv[4]);LiveScene::Input n{};n.controls.timingValid=true;n.controls.frame=154*48000;n.controls.timeline=1;n.controls.dt=.016;n.scene.width=320;n.scene.height=180;
    LiveScene::Output model{};
    for(int x=0;x<150;++x){model=neural.update(n);check(model.valid,"model timeline invalid");if(model.controls.neural)break;std::this_thread::sleep_for(std::chrono::milliseconds(30));}
    check(model.controls.neural,"no Core ML sample reached live Scene");
    auto a=draw(fallback154),b=draw(model);size_t changed=0;
    for(size_t p=0;p<a.depth.size();++p) if(a.depth[p]!=b.depth[p] || a.color[p*4]!=b.color[p*4] || a.color[p*4+1]!=b.color[p*4+1] || a.color[p*4+2]!=b.color[p*4+2])++changed;
    check(changed>0,"model controls did not affect source mesh output");
    std::cout<<"PASS: matching live camera/constants reached source GPU mesh, scripted/analytical fallback and seek rejection/replay passed; model-backed 154s result changed "<<changed<<" pixels versus fallback.\n";
}}
