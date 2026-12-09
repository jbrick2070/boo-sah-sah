#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <simd/simd.h>
#include "../mac-film-mesh/FilmCamera.hpp"
#include "../mac-film-scene-constants/FilmSceneConstants.hpp"
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <vector>
#include <string>

int main(int argc,const char* argv[]) { @autoreleasepool {
    if(argc!=3) {std::fprintf(stderr,"usage: compare <raster.metallib> <shenzhen.metallib>\n");return 2;}
    id<MTLDevice> device=MTLCreateSystemDefaultDevice();id<MTLCommandQueue> queue=[device newCommandQueue];NSError* error=nil;
    id<MTLLibrary> source=[device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:&error];
    id<MTLLibrary> fallback=[device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[2])] error:&error];
    if(!device||!queue||!source||!fallback) return 1;
    constexpr NSUInteger w=640,h=360;
    auto state=[&](id<MTLLibrary> lib,NSString* vs,NSString* ps,bool original) {
        MTLRenderPipelineDescriptor* d=[MTLRenderPipelineDescriptor new];d.vertexFunction=[lib newFunctionWithName:vs];d.fragmentFunction=[lib newFunctionWithName:ps];
        d.colorAttachments[0].pixelFormat=MTLPixelFormatRGBA16Float;d.colorAttachments[1].pixelFormat=MTLPixelFormatR32Float;
        if(original)d.colorAttachments[7].pixelFormat=MTLPixelFormatR32Float;
        return [device newRenderPipelineStateWithDescriptor:d error:&error];
    };
    id<MTLRenderPipelineState> src=state(source,@"VSSky",@"PSSky",true),dst=state(fallback,@"previewVertex",@"PSShenzhenSky",false);
    if(!src||!dst){std::fprintf(stderr,"pipeline failed: %s\n",error.localizedDescription.UTF8String);return 1;}
    auto tex=[&](MTLPixelFormat fmt,NSUInteger width,NSUInteger height,MTLTextureUsage usage) {
        MTLTextureDescriptor* d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:fmt width:width height:height mipmapped:NO];
        d.storageMode=MTLStorageModeShared;d.usage=usage;return [device newTextureWithDescriptor:d];
    };
    id<MTLTexture> tensor=tex(MTLPixelFormatRGBA16Float,1,1,MTLTextureUsageShaderRead);
    MTLTextureDescriptor* envDesc=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float width:1 height:1 mipmapped:NO];
    envDesc.storageMode=MTLStorageModeShared;envDesc.usage=MTLTextureUsageShaderRead;envDesc.textureType=MTLTextureType2DArray;envDesc.arrayLength=3;
    id<MTLTexture> env=[device newTextureWithDescriptor:envDesc];
    const _Float16 black[4]{0,0,0,1};for(NSUInteger i=0;i<3;++i)[env replaceRegion:MTLRegionMake2D(0,0,1,1) mipmapLevel:0 slice:i withBytes:black bytesPerRow:8 bytesPerImage:8];
    MTLSamplerDescriptor* clamp=[MTLSamplerDescriptor new];clamp.minFilter=clamp.magFilter=MTLSamplerMinMagFilterLinear;clamp.sAddressMode=clamp.tAddressMode=MTLSamplerAddressModeClampToEdge;
    id<MTLSamplerState> sampler=[device newSamplerStateWithDescriptor:clamp];
    if(!tensor||!env||!sampler)return 1;
    auto render=[&](float seconds,bool original,float tensorValue,std::vector<_Float16>& pixels) {
        const auto camera=macfilm::filmCamera(int64_t(seconds*48000));boo::FrameContext frame{};frame.samplePosition=int64_t(seconds*48000);
        boo::mac::FilmSceneOptions options{};options.width=w;options.height=h;
        boo::mac::FilmSceneResult scene{};std::string why;if(!boo::mac::buildFilmSceneConstants(frame,camera,options,scene,why)){std::fprintf(stderr,"scene: %s\n",why.c_str());return false;}
        if(scene.constants.act!=1 || scene.constants.day!=0 || scene.river || scene.orbital) return false;
        const _Float16 sample[4]{(_Float16)tensorValue,(_Float16)tensorValue,(_Float16)tensorValue,1};[tensor replaceRegion:MTLRegionMake2D(0,0,1,1) mipmapLevel:0 withBytes:sample bytesPerRow:8];
        id<MTLTexture> color=tex(MTLPixelFormatRGBA16Float,w,h,MTLTextureUsageRenderTarget),distance=tex(MTLPixelFormatR32Float,w,h,MTLTextureUsageRenderTarget),dof=tex(MTLPixelFormatR32Float,w,h,MTLTextureUsageRenderTarget);
        MTLRenderPassDescriptor* pass=[MTLRenderPassDescriptor renderPassDescriptor];pass.colorAttachments[0].texture=color;pass.colorAttachments[1].texture=distance;if(original)pass.colorAttachments[7].texture=dof;
        for(int n : {0,1,7})if(pass.colorAttachments[n].texture){pass.colorAttachments[n].loadAction=MTLLoadActionDontCare;pass.colorAttachments[n].storeAction=MTLStoreActionStore;}
        id<MTLCommandBuffer> command=[queue commandBuffer];id<MTLRenderCommandEncoder> encoder=[command renderCommandEncoderWithDescriptor:pass];if(!encoder)return false;
        [encoder setRenderPipelineState:original?src:dst];
        if(original){[encoder setFragmentBytes:&scene.constants length:sizeof(scene.constants) atIndex:0];[encoder setFragmentTexture:tensor atIndex:0];[encoder setFragmentTexture:env atIndex:1];[encoder setFragmentSamplerState:sampler atIndex:0];[encoder setFragmentSamplerState:sampler atIndex:1];}
        else {
            auto& s=scene.constants;simd_float4 u[]{{s.eye[0],s.eye[1],s.eye[2],s.fov},{s.right[0],s.right[1],s.right[2],s.aspect},{s.up[0],s.up[1],s.up[2],s.time},{s.forward[0],s.forward[1],s.forward[2],s.reveal},{.5f,.35f,.5f,0}};
            [encoder setFragmentBytes:u length:sizeof(u) atIndex:0];
        }
        [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];[encoder endEncoding];[command commit];[command waitUntilCompleted];if(command.status!=MTLCommandBufferStatusCompleted)return false;
        pixels.resize(w*h*4);std::vector<float> depths(w*h);[color getBytes:pixels.data() bytesPerRow:w*8 fromRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0];[distance getBytes:depths.data() bytesPerRow:w*4 fromRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0];
        return std::all_of(depths.begin(),depths.end(),[](float x){return x==3200;});
    };
    for(float t : {245.f,250.f,260.f,274.f}) {
        std::vector<_Float16> a,b,z,o;if(!render(t,true,.5f,a)||!render(t,false,.5f,b)||!render(t,true,0,z)||!render(t,true,1,o))return 1;
        double sum=0,sumTensor=0;float max=0;size_t n=0;for(size_t i=0;i<a.size();++i)if(i%4!=3){float av=a[i],bv=b[i],zv=z[i],ov=o[i];if(!std::isfinite(av)||!std::isfinite(bv))return 1;float d=std::abs(av-bv);sum+=d;max=std::max(max,d);sumTensor+=std::abs(zv-ov);++n;}
        std::printf("%.0fs source vs existing sky linear HDR MAE %.9g max %.9g; source tensor 0 vs 1 MAE %.9g\n",t,sum/n,max,sumTensor/n);
        if(sum/n>0.000003 || max>0.003 || sumTensor/n<0.00001)return 1;
    }
    return 0;
} }
