#import "../mac-film-original-graph/OriginalOpaqueRenderer.h"
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <cmath>
#include <cstdio>
#include <fstream>
#include <stdexcept>
#include <vector>
static void need(bool b,const char* why){if(!b)throw std::runtime_error(why?why:"Metal failure");}
struct Result {std::vector<float> dist,rgb;};
int main(int argc,char** argv){@autoreleasepool {try {
    need(argc==4,"verify-graph <assets> <shader-dir> <output>");auto device=MTLCreateSystemDefaultDevice();auto queue=[device newCommandQueue];NSError* error=nil;
    auto renderer=[[OriginalOpaqueRenderer alloc] initWithDevice:device assetRoot:[NSURL fileURLWithPath:@(argv[1])] shaderDirectory:[NSURL fileURLWithPath:@(argv[2])] error:&error];need(renderer,error.localizedDescription.UTF8String);
    NSString* source=@"#include <metal_stdlib>\nusing namespace metal; vertex float4 cover(uint i [[vertex_id]]) { float2 p[3]={float2(-1,-1),float2(3,-1),float2(-1,3)}; return float4(p[i],0,1); }";
    auto lib=[device newLibraryWithSource:source options:nil error:&error];need(lib,error.localizedDescription.UTF8String);
    auto pd=[MTLRenderPipelineDescriptor new];pd.vertexFunction=[lib newFunctionWithName:@"cover"];pd.depthAttachmentPixelFormat=MTLPixelFormatDepth32Float;auto occluder=[device newRenderPipelineStateWithDescriptor:pd error:&error];need(occluder,error.localizedDescription.UTF8String);
    auto dd=[MTLDepthStencilDescriptor new];dd.depthCompareFunction=MTLCompareFunctionAlways;dd.depthWriteEnabled=YES;auto writeDepth=[device newDepthStencilStateWithDescriptor:dd];
    auto render=[&](float seconds,bool half)->Result {
        id<MTLTexture> targets[3];int slots[]{0,1,7};auto pass=[MTLRenderPassDescriptor renderPassDescriptor];
        for(int i=0;i<3;++i){auto d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:i?MTLPixelFormatR32Float:MTLPixelFormatRGBA16Float width:320 height:180 mipmapped:NO];d.storageMode=MTLStorageModeShared;d.usage=MTLTextureUsageRenderTarget;targets[i]=[device newTextureWithDescriptor:d];auto a=pass.colorAttachments[slots[i]];a.texture=targets[i];a.loadAction=MTLLoadActionClear;a.storeAction=MTLStoreActionStore;a.clearColor=MTLClearColorMake(-1,-1,-1,-1);}
        auto d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float width:320 height:180 mipmapped:NO];d.storageMode=MTLStorageModePrivate;d.usage=MTLTextureUsageRenderTarget;auto depth=[device newTextureWithDescriptor:d];auto cmd=[queue commandBuffer];
        if(half){auto pre=[MTLRenderPassDescriptor renderPassDescriptor];pre.depthAttachment.texture=depth;pre.depthAttachment.loadAction=MTLLoadActionClear;pre.depthAttachment.clearDepth=1;pre.depthAttachment.storeAction=MTLStoreActionStore;auto e=[cmd renderCommandEncoderWithDescriptor:pre];[e setRenderPipelineState:occluder];[e setDepthStencilState:writeDepth];[e setScissorRect:MTLScissorRect{0,0,160,180}];[e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];[e endEncoding];}
        pass.depthAttachment.texture=depth;pass.depthAttachment.loadAction=half?MTLLoadActionLoad:MTLLoadActionClear;pass.depthAttachment.clearDepth=1;pass.depthAttachment.storeAction=MTLStoreActionDontCare;
        auto e=[cmd renderCommandEncoderWithDescriptor:pass];error=nil;need([renderer encodeCity:e seconds:seconds width:320 height:180 tensorField:nil error:&error],error.localizedDescription.UTF8String);
        need(renderer.cityPacketCount>0 && renderer.cityBatchCount>0 && renderer.cityBatchCount<renderer.cityPacketCount,"City packet batches missing");[e endEncoding];[cmd commit];[cmd waitUntilCompleted];need(cmd.status==MTLCommandBufferStatusCompleted,cmd.error.localizedDescription.UTF8String);
        Result z;z.dist.resize(320*180);z.rgb.resize(320*180*3);std::vector<_Float16> rgba(320*180*4);std::vector<float> dof(320*180);auto reg=MTLRegionMake2D(0,0,320,180);
        [targets[0] getBytes:rgba.data() bytesPerRow:320*8 fromRegion:reg mipmapLevel:0];[targets[1] getBytes:z.dist.data() bytesPerRow:320*4 fromRegion:reg mipmapLevel:0];[targets[2] getBytes:dof.data() bytesPerRow:320*4 fromRegion:reg mipmapLevel:0];
        for(size_t i=0;i<z.dist.size();++i){need(z.dist[i]==dof[i]&&std::isfinite(z.dist[i]),"Invalid city distance output");for(int k=0;k<3;k++)z.rgb[3*i+k]=float(rgba[4*i+k]);}return z;
    };
    for(float time:{105.f,250.f}){
        auto normal=render(time,false),masked=render(time,true);size_t left=0,right=0;
        for(size_t i=0;i<normal.dist.size();++i){if(i%320<160){need(masked.dist[i]==-1,"City rendered in front of near occluder");left+=normal.dist[i]>0;}else{need(masked.dist[i]==normal.dist[i],"Occluder altered unmasked city depth");for(int k=0;k<3;k++)need(masked.rgb[3*i+k]==normal.rgb[3*i+k],"Occluder altered unmasked city color");right+=normal.dist[i]>0;}}
        need(left>100&&right>100,"Occlusion test had insufficient coverage");printf("PASS %.0fs source city: near depth occluded %zu left pixels; %zu right pixels unchanged\n",time,left,right);
        if(time==250){std::ofstream a(std::string(argv[3])+"/bridge-city.rgb32f",std::ios::binary),b(std::string(argv[3])+"/bridge-city.r32f",std::ios::binary);a.write((char*)normal.rgb.data(),normal.rgb.size()*4);b.write((char*)normal.dist.data(),normal.dist.size()*4);need(bool(a)&&bool(b),"City capture failed");}
    }
    return 0;
}catch(const std::exception& e){fprintf(stderr,"City graph check failed: %s\n",e.what());return 1;}}}
