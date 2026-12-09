#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <simd/simd.h>
#include "../mac-film-mesh/FilmCamera.hpp"
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <vector>
struct Probe { simd_float4 directionTime,eye; };
int main(int argc,const char* argv[]) { @autoreleasepool {
    if(argc!=2)return 2;
    id<MTLDevice> device=MTLCreateSystemDefaultDevice();id<MTLCommandQueue> queue=[device newCommandQueue];NSError* error=nil;
    id<MTLLibrary> lib=[device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:&error];
    const Probe rays[]{
        {{.1f,.5f,.8f,175},{0,5,-3,0}},{{-.3f,-.15f,.93f,175},{0,5,-3,0}},{{0,1,0,175},{0,5,-3,0}},
        {{-.85f,.2f,-.45f,175},{0,5,-3,0}},{{-2.1565156203f,.2214985092f,7.8527370304f,175},{0,5,-3,0}},
        {{2.1980229064f,.3766168406f,8.2747897706f,175},{0,5,-3,0}} };
    const float skyExpected[][3]{{.021916880f,.038328564f,.109322038f},{.1131f,.09796f,.1193f},{.018554688f,.031494141f,.088867188f},
        {.649163511f,.834820288f,1.115483324f},{.077610846f,.100999267f,.150166230f},{.036603561f,.067832616f,.127030892f}};
    const float hazeExpected[][3]{{0,0,0},{.012807562f,.090536759f,.113299161f},{0,0,0},{0,0,0},
        {.055025558f,.388976102f,.486770970f},{.465030396f,.246646177f,.115197099f}};
    const Probe cloudProbes[]{{{.1f,.5f,.8f,150},{.2f,4.3f,5,0}},{{.4f,.2f,.8f,175},{.2f,4.3f,5,0}},
        {{-.3f,.3f,.9f,194},{.2f,4.3f,5,0}},{{0,-.5f,1,175},{.2f,4.3f,5,0}}};
    const float cloudExpected[][3]{{.209981994f,.275782455f,.426699016f},{.286196179f,.381527673f,.586746437f},
        {.309752890f,.414062930f,.629258671f},{.3f,.4f,.6f}};
    const Probe cueProbes[]{
        {{-2.1565156203f,.2214985092f,7.8527370304f,149.999f},{0,5,-3,0}},
        {{-2.1565156203f,.2214985092f,7.8527370304f,150.f},{0,5,-3,0}},
        {{-2.1565156203f,.2214985092f,7.8527370304f,194.999f},{0,5,-3,0}},
        {{-2.1565156203f,.2214985092f,7.8527370304f,195.f},{0,5,-3,0}}};
    const float cueExpected[][3]{{0,0,0},{.055025558f,.388976102f,.486770970f},
        {.055025558f,.388976102f,.486770970f},{0,0,0}};
    auto check=[&](NSString* name,const Probe* values,size_t count,const float expected[][3],float tolerance) {
        id<MTLComputePipelineState> state=[device newComputePipelineStateWithFunction:[lib newFunctionWithName:name] error:&error];
        id<MTLBuffer> input=[device newBufferWithBytes:values length:count*sizeof(Probe) options:MTLResourceStorageModeShared];
        id<MTLBuffer> output=[device newBufferWithLength:count*4*sizeof(float) options:MTLResourceStorageModeShared];
        id<MTLCommandBuffer> cmd=[queue commandBuffer];id<MTLComputeCommandEncoder> enc=[cmd computeCommandEncoder];
        if(!state||!input||!output||!enc)return false;
        [enc setComputePipelineState:state];[enc setBuffer:input offset:0 atIndex:0];[enc setBuffer:output offset:0 atIndex:1];
        [enc dispatchThreads:MTLSizeMake(count,1,1) threadsPerThreadgroup:MTLSizeMake(count,1,1)];[enc endEncoding];[cmd commit];[cmd waitUntilCompleted];
        const float* actual=static_cast<const float*>(output.contents);float maxError=0;
        for(size_t i=0;i<count;++i)for(int c=0;c<3;++c){if(!std::isfinite(actual[i*4+c]))return false;maxError=std::max(maxError,std::abs(actual[i*4+c]-expected[i][c]));}
        std::printf("%s %zu source-reference samples, max error %.8f\n",name.UTF8String,count,maxError);
        return cmd.status==MTLCommandBufferStatusCompleted && maxError<tolerance;
    };
    if(!check(@"sanctuarySkyReference",rays,6,skyExpected,3e-5f) || !check(@"sanctuaryHazeReference",rays,6,hazeExpected,3e-5f) ||
       !check(@"sanctuaryCloudReference",cloudProbes,4,cloudExpected,3e-4f) ||
       !check(@"sanctuaryCueReference",cueProbes,4,cueExpected,3e-5f))return 1;
    MTLRenderPipelineDescriptor* pd=[MTLRenderPipelineDescriptor new];pd.vertexFunction=[lib newFunctionWithName:@"previewVertex"];
    pd.fragmentFunction=[lib newFunctionWithName:@"PSSanctuarySky"];pd.colorAttachments[0].pixelFormat=MTLPixelFormatRGBA16Float;pd.colorAttachments[1].pixelFormat=MTLPixelFormatR32Float;
    id<MTLRenderPipelineState> render=[device newRenderPipelineStateWithDescriptor:pd error:&error];if(!render)return 1;
    constexpr NSUInteger w=640,h=360;
    MTLTextureDescriptor* hd=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float width:w height:h mipmapped:NO];hd.storageMode=MTLStorageModeShared;hd.usage=MTLTextureUsageRenderTarget;
    MTLTextureDescriptor* dd=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Float width:w height:h mipmapped:NO];dd.storageMode=MTLStorageModeShared;dd.usage=MTLTextureUsageRenderTarget;
    id<MTLTexture> hdr=[device newTextureWithDescriptor:hd],depth=[device newTextureWithDescriptor:dd];
    const auto camera=macfilm::filmCamera(175LL*48000);simd_float3 eye{camera.eye[0],camera.eye[1],camera.eye[2]};
    simd_float3 target{camera.target[0],camera.target[1],camera.target[2]},upVector{camera.up[0],camera.up[1],camera.up[2]};
    simd_float3 forward=simd_normalize(target-eye),right=simd_normalize(simd_cross(upVector,forward)),up=simd_cross(forward,right);
    const simd_float4 uniforms[]{ {eye.x,eye.y,eye.z,camera.fovYRadians},{right.x,right.y,right.z,float(w)/h},
        {up.x,up.y,up.z,175},{forward.x,forward.y,forward.z,camera.revealOpen01},{.5f,.35f,.5f,0} };
    MTLRenderPassDescriptor* pass=[MTLRenderPassDescriptor renderPassDescriptor];pass.colorAttachments[0].texture=hdr;pass.colorAttachments[1].texture=depth;
    for(int i=0;i<2;++i){pass.colorAttachments[i].loadAction=MTLLoadActionDontCare;pass.colorAttachments[i].storeAction=MTLStoreActionStore;}
    id<MTLCommandBuffer> cmd=[queue commandBuffer];id<MTLRenderCommandEncoder> enc=[cmd renderCommandEncoderWithDescriptor:pass];
    if(!hdr||!depth||!enc)return 1;[enc setRenderPipelineState:render];[enc setFragmentBytes:uniforms length:sizeof(uniforms) atIndex:0];
    [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];[enc endEncoding];[cmd commit];[cmd waitUntilCompleted];
    if(cmd.status!=MTLCommandBufferStatusCompleted)return 1;
    std::vector<uint16_t> pixels(w*h*4);std::vector<float> distances(w*h);
    [hdr getBytes:pixels.data() bytesPerRow:w*8 fromRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0];
    [depth getBytes:distances.data() bytesPerRow:w*4 fromRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0];
    size_t varied=0;for(size_t i=0;i<w*h;++i){if(distances[i]!=3200)return 1;for(int c=0;c<3;++c)if((pixels[i*4+c]&0x7c00u)==0x7c00u)return 1;
        if(pixels[i*4]!=pixels[0]||pixels[i*4+1]!=pixels[1]||pixels[i*4+2]!=pixels[2])++varied;}
    if(varied<1000)return 1;
    std::printf("175s authored-camera offscreen sky: %zu varied pixels; 3200-unit depth; GPU %.3f ms\n",varied,(cmd.GPUEndTime-cmd.GPUStartTime)*1000);
    return 0;
} }
