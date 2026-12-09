#import "OriginalOpaqueRenderer.h"
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include "../mac-scene-evaluator/ScenePackets.hpp"
#include "../mac-film-mesh/FilmCamera.hpp"
#include <cmath>
#include <cstdio>
#include <fstream>
#include <limits>
#include <vector>
static void need(bool b,const char* why) { if(!b) { fprintf(stderr,"FAIL: %s\n",why); exit(1); } }
int main(int argc,char** argv) { @autoreleasepool {
    need(argc==4,"verify <assets> <verified shader build> <output>");
    struct Cue {float time; bool active;};
    for(auto c : {Cue{81.999f,false},Cue{82,true},Cue{89.999f,true},Cue{90,true},Cue{244.999f,true},Cue{245,true},Cue{274.999f,true},Cue{275,false},Cue{335.499f,false},Cue{335.5f,true},Cue{359.999f,true},Cue{360,false},Cue{std::numeric_limits<float>::quiet_NaN(),false}})
        need([OriginalOpaqueRenderer supportsSeconds:c.time]==c.active,"Original overlay cue boundary mismatch");
    auto dev=MTLCreateSystemDefaultDevice(); auto queue=[dev newCommandQueue]; NSError *error=nil;
    auto renderer=[[OriginalOpaqueRenderer alloc] initWithDevice:dev assetRoot:[NSURL fileURLWithPath:@(argv[1])] shaderDirectory:[NSURL fileURLWithPath:@(argv[2])] error:&error];
    need(renderer,error.localizedDescription.UTF8String);
    auto missing=[[OriginalOpaqueRenderer alloc] initWithDevice:dev assetRoot:[NSURL fileURLWithPath:@(argv[1])] shaderDirectory:[NSURL fileURLWithPath:@"/nonexistent-boo-shaders"] error:&error];
    need(!missing && error,"Missing shader library must produce fallback error");
    NSString *badPath=[NSString stringWithFormat:@"%s/invalid-metadata",argv[3]];
    [[NSFileManager defaultManager] createDirectoryAtPath:badPath withIntermediateDirectories:YES attributes:nil error:&error];
    NSString *libraryPath=[NSString stringWithFormat:@"%s/raster.metallib",argv[2]];
    need([[NSFileManager defaultManager] copyItemAtPath:libraryPath toPath:[badPath stringByAppendingPathComponent:@"raster.metallib"] error:&error],"copy library to invalid fixture");
    need([@"{\"VSMain\":42,\"PSMain\":{}}" writeToFile:[badPath stringByAppendingPathComponent:@"metal-bindings.json"] atomically:YES encoding:NSUTF8StringEncoding error:&error],"write invalid metadata");
    error=nil; auto malformed=[[OriginalOpaqueRenderer alloc] initWithDevice:dev assetRoot:[NSURL fileURLWithPath:@(argv[1])] shaderDirectory:[NSURL fileURLWithPath:badPath] error:&error];
    need(!malformed && error,"Invalid shader metadata must produce fallback error");
    id<MTLTexture> targets[3]; int slots[]={0,1,7}; auto pass=[MTLRenderPassDescriptor renderPassDescriptor];
    for(int i=0;i<3;++i) { auto td=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:i ? MTLPixelFormatR32Float : MTLPixelFormatRGBA16Float width:320 height:180 mipmapped:NO]; td.storageMode=MTLStorageModeShared; td.usage=MTLTextureUsageRenderTarget; targets[i]=[dev newTextureWithDescriptor:td]; need(targets[i],"target"); auto a=pass.colorAttachments[slots[i]]; a.texture=targets[i]; a.loadAction=MTLLoadActionClear; a.storeAction=MTLStoreActionStore; a.clearColor=MTLClearColorMake(-1,-1,-1,-1); }
    auto td=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float width:320 height:180 mipmapped:NO]; td.storageMode=MTLStorageModePrivate; td.usage=MTLTextureUsageRenderTarget;
    pass.depthAttachment.texture=[dev newTextureWithDescriptor:td]; pass.depthAttachment.loadAction=MTLLoadActionClear; pass.depthAttachment.clearDepth=1; pass.depthAttachment.storeAction=MTLStoreActionDontCare;
    auto cmd=[queue commandBuffer]; auto enc=[cmd renderCommandEncoderWithDescriptor:pass];
    need(![renderer encodeOrchidDiagnostic:enc seconds:103 width:320 height:180 error:&error] && error,"Out-of-cue request must fail");
    error=nil; need([renderer encodeOrchidDiagnostic:enc seconds:105 width:320 height:180 error:&error],error.localizedDescription.UTF8String);
    [enc endEncoding]; [cmd commit]; [cmd waitUntilCompleted]; need(cmd.status==MTLCommandBufferStatusCompleted,cmd.error.localizedDescription.UTF8String);
    std::vector<_Float16> color(320*180*4); std::vector<float> dist(320*180),dof(320*180),rgb(320*180*3);
    auto region=MTLRegionMake2D(0,0,320,180);
    [targets[0] getBytes:color.data() bytesPerRow:320*8 fromRegion:region mipmapLevel:0];
    [targets[1] getBytes:dist.data() bytesPerRow:320*4 fromRegion:region mipmapLevel:0];
    [targets[2] getBytes:dof.data() bytesPerRow:320*4 fromRegion:region mipmapLevel:0];
    size_t visible=0; for(size_t i=0;i<dist.size();++i) { need(dist[i]==dof[i],"distance targets differ"); visible+=dist[i]>0; for(int k=0;k<3;++k) { rgb[i*3+k]=float(color[i*4+k]); need(std::isfinite(rgb[i*3+k]),"nonfinite color"); } }
    need(visible>80,"no original mesh output");
    auto save=[&](const char* name,const float* data,size_t count) { std::ofstream o(std::string(argv[3])+"/"+name,std::ios::binary); o.write((const char*)data,count*sizeof(float)); need(bool(o),"save output"); };
    save("orchid-beauty.rgb32f",rgb.data(),rgb.size()); save("orchid-distance.r32f",dist.data(),dist.size());
    std::string why; auto catalog=boo::scene::Catalog::load(argv[1],why); need(catalog.has_value(),why.c_str());
    size_t total=0,glass=0,cutout=0;
    for(float seconds : {86.f,105.f,175.f,250.f,350.f}) {
        boo::FrameContext f{}; f.samplePosition=(int64_t)(seconds*48000); f.motionScale=1;
        auto camera=macfilm::filmCamera(f.samplePosition); boo::scene::Evaluation eval;
        need(boo::scene::evaluate(*catalog,f,camera,eval,why),"Source evaluator failed");
        size_t expected=0,expectedGlass=0,expectedCutout=0,expectedUnresolved=0;
        for(const auto& p:eval.packets) {
            if(p.glassCandidate) { ++expectedGlass; continue; }
            if(p.cutout) { ++expectedCutout; continue; }
            if(!p.world) { ++expectedUnresolved; continue; }
            const auto& w=*p.world;
            const float determinant=w[0]*(w[5]*w[10]-w[6]*w[9])-w[1]*(w[4]*w[10]-w[6]*w[8])+w[2]*(w[4]*w[9]-w[5]*w[8]);
            if(!std::isfinite(determinant) || std::abs(determinant)<1e-12f) { ++expectedUnresolved; continue; }
            ++expected;
        }
        auto c=[queue commandBuffer]; auto e=[c renderCommandEncoderWithDescriptor:pass]; error=nil;
        need([renderer encode:e seconds:seconds width:320 height:180 error:&error],error.localizedDescription.UTF8String);
        [e endEncoding]; [c commit]; [c waitUntilCompleted]; need(c.status==MTLCommandBufferStatusCompleted,c.error.localizedDescription.UTF8String);
        need(renderer.opaquePacketCount==expected && renderer.skippedGlassCount==expectedGlass && renderer.skippedCutoutCount==expectedCutout && renderer.unresolvedCount==expectedUnresolved && expected>0,"Opaque source selection or fallback counts differ");
        [targets[1] getBytes:dist.data() bytesPerRow:320*4 fromRegion:region mipmapLevel:0];
        [targets[2] getBytes:dof.data() bytesPerRow:320*4 fromRegion:region mipmapLevel:0];
        size_t coverage=0; for(size_t i=0;i<dist.size();++i) {need(dist[i]==dof[i] && std::isfinite(dist[i]),"Overlay distance mismatch"); coverage+=dist[i]>0;}
        need(coverage>0,"Original opaque overlay produced no pixels");
        printf("Source opaque %.1fs: %zu packets, %zu pixels, %zu glass and %zu cutout fallback, %zu unresolved\n",seconds,expected,coverage,expectedGlass,expectedCutout,expectedUnresolved);
        total+=expected; glass+=expectedGlass; cutout+=expectedCutout;
    }
    need(total>20 && glass>0 && cutout>0,"Insufficient multi-act opaque/glass/cutout coverage");
    printf("PASS original graph bridge: %zu covered pixels; distance targets identical; missing-library, malformed-metadata and out-of-cue failures checked\n",visible);
} }
