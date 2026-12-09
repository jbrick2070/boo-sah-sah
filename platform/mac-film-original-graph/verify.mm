#import "OriginalOpaqueRenderer.h"
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <cmath>
#include <cstdio>
#include <fstream>
#include <vector>
static void need(bool b,const char* why) { if(!b) { fprintf(stderr,"FAIL: %s\n",why); exit(1); } }
int main(int argc,char** argv) { @autoreleasepool {
    need(argc==4,"verify <assets> <verified shader build> <output>");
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
    need(![renderer encode:enc seconds:103 width:320 height:180 error:&error] && error,"Out-of-cue request must fail");
    error=nil; need([renderer encode:enc seconds:105 width:320 height:180 error:&error],error.localizedDescription.UTF8String);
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
    printf("PASS original graph bridge: %zu covered pixels; distance targets identical; missing-library, malformed-metadata and out-of-cue failures checked\n",visible);
} }
