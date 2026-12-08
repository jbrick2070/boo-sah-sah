#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <simd/simd.h>
#include <algorithm>
#include <cmath>
#include <cstdio>

int main(int argc,const char* argv[]) { @autoreleasepool {
    if (argc!=2) return 2;
    id<MTLDevice> device=MTLCreateSystemDefaultDevice(); NSError* error=nil;
    id<MTLLibrary> lib=[device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:&error];
    id<MTLComputePipelineState> state=[device newComputePipelineStateWithFunction:[lib newFunctionWithName:@"dawnReference"] error:&error];
    const simd_float4 inputs[]{ {0,1,0,338.5f},{0,-1,0,342},{.8f,.34f,-.49f,350},
                               {1,0,0,342},{-1,.1f,0,350},{0,1,0,350} };
    // Independently evaluated from the source clear-dawn formula in double precision.
    const float expected[6][3]{{.105468987f,.143625180f,.227187623f},
        {.83408f,.76688f,.7232f},{7.764810681f,6.074371984f,4.445150347f},
        {1.349766250f,1.101619679f,.894272827f},{1.118447888f,1.097744348f,1.172674534f},
        {.540001518f,.660001154f,.860000790f}};
    id<MTLBuffer> in=[device newBufferWithBytes:inputs length:sizeof(inputs) options:MTLResourceStorageModeShared];
    id<MTLBuffer> out=[device newBufferWithLength:sizeof(inputs) options:MTLResourceStorageModeShared];
    id<MTLCommandQueue> queue=[device newCommandQueue]; id<MTLCommandBuffer> command=[queue commandBuffer];
    id<MTLComputeCommandEncoder> encoder=[command computeCommandEncoder];
    if (!state || !in || !out || !encoder) { std::fprintf(stderr,"Dawn test setup failed: %s\n",error.localizedDescription.UTF8String); return 1; }
    [encoder setComputePipelineState:state]; [encoder setBuffer:in offset:0 atIndex:0]; [encoder setBuffer:out offset:0 atIndex:1];
    [encoder dispatchThreads:MTLSizeMake(6,1,1) threadsPerThreadgroup:MTLSizeMake(6,1,1)]; [encoder endEncoding]; [command commit]; [command waitUntilCompleted];
    if (command.status!=MTLCommandBufferStatusCompleted) { std::fprintf(stderr,"Dawn GPU command failed\n"); return 1; }
    auto actual=static_cast<const simd_float4*>(out.contents); float maxError=0;
    for (int i=0;i<6;++i) for (int c=0;c<3;++c) {
        if (!std::isfinite(actual[i][c])) return 1;
        maxError=std::max(maxError,std::abs(actual[i][c]-expected[i][c]));
    }
    std::printf("Authored dawn clear-sky GPU vs source-formula reference: 6 directions/times, max absolute error %.6f\n",maxError);
    if (maxError>=.002f) return 1;
    // Synthetic constant HDRI: checks mask, equirectangular lookup, array slice,
    // source 1.88 multiplier and solar ordering without depending on artwork.
    MTLTextureDescriptor* td=[MTLTextureDescriptor new]; td.textureType=MTLTextureType2DArray;
    td.pixelFormat=MTLPixelFormatRGBA16Float; td.width=2; td.height=2; td.arrayLength=3; td.mipmapLevelCount=1;
    td.storageMode=MTLStorageModeShared; td.usage=MTLTextureUsageShaderRead;
    id<MTLTexture> tex=[device newTextureWithDescriptor:td];
    const uint16_t texel[16]{0x3400,0x3800,0x3c00,0x3c00, 0x3400,0x3800,0x3c00,0x3c00,
                             0x3400,0x3800,0x3c00,0x3c00, 0x3400,0x3800,0x3c00,0x3c00};
    [tex replaceRegion:MTLRegionMake2D(0,0,2,2) mipmapLevel:0 slice:2 withBytes:texel bytesPerRow:16 bytesPerImage:32];
    MTLSamplerDescriptor* samplerDesc=[MTLSamplerDescriptor new]; samplerDesc.minFilter=MTLSamplerMinMagFilterLinear; samplerDesc.magFilter=MTLSamplerMinMagFilterLinear;
    samplerDesc.sAddressMode=MTLSamplerAddressModeRepeat; samplerDesc.tAddressMode=MTLSamplerAddressModeClampToEdge;
    id<MTLSamplerState> sampler=[device newSamplerStateWithDescriptor:samplerDesc];
    const simd_float4 envProbe{1,-.05f,0,350};
    id<MTLBuffer> envInput=[device newBufferWithBytes:&envProbe length:sizeof(envProbe) options:MTLResourceStorageModeShared];
    id<MTLBuffer> envResult=[device newBufferWithLength:sizeof(envProbe) options:MTLResourceStorageModeShared];
    id<MTLComputePipelineState> envState=[device newComputePipelineStateWithFunction:[lib newFunctionWithName:@"dawnEnvironmentReference"] error:&error];
    command=[queue commandBuffer]; encoder=[command computeCommandEncoder];
    if (!tex || !sampler || !envInput || !envResult || !envState || !encoder) return 1;
    [encoder setComputePipelineState:envState]; [encoder setBuffer:envInput offset:0 atIndex:0]; [encoder setBuffer:envResult offset:0 atIndex:1];
    [encoder setTexture:tex atIndex:0]; [encoder setSamplerState:sampler atIndex:0];
    [encoder dispatchThreads:MTLSizeMake(1,1,1) threadsPerThreadgroup:MTLSizeMake(1,1,1)]; [encoder endEncoding]; [command commit]; [command waitUntilCompleted];
    const float envExpected[]{1.035074107f,1.180954317f,1.625390705f}; auto envActual=static_cast<const float*>(envResult.contents);
    for (int i=0;i<3;++i) if(command.status!=MTLCommandBufferStatusCompleted || !std::isfinite(envActual[i]) || std::abs(envActual[i]-envExpected[i])>1e-4f) {
        std::fprintf(stderr,"Dawn HDRI blend mismatch %d: %f vs %f\n",i,envActual[i],envExpected[i]); return 1;
    }
    id<MTLComputePipelineState> windowState=[device newComputePipelineStateWithFunction:[lib newFunctionWithName:@"filmWindowReference"] error:&error];
    command=[queue commandBuffer]; encoder=[command computeCommandEncoder];
    if(!windowState || !encoder) return 1;
    [encoder setComputePipelineState:windowState]; [encoder setBuffer:envResult offset:0 atIndex:0];
    [encoder dispatchThreads:MTLSizeMake(1,1,1) threadsPerThreadgroup:MTLSizeMake(1,1,1)]; [encoder endEncoding]; [command commit]; [command waitUntilCompleted];
    const float windowExpected[]{.769400487f,.585085181f,.396642104f};
    for(int i=0;i<3;++i) if(command.status!=MTLCommandBufferStatusCompleted || !std::isfinite(envActual[i]) || std::abs(envActual[i]-windowExpected[i])>1e-5f) {
        std::fprintf(stderr,"Float glass optics mismatch %d\n",i); return 1;
    }
    const simd_float2 noiseInput[]{{0,0},{1.25f,2.75f},{-3.25f,4.125f},{9.5f,-2.5f},{13.4f,8.2f}};
    const float noiseExpected[][3]{{0,0,0},{.433980527f,-.548896823f,.456086155f},
        {.409720811f,-.675732276f,-.020212207f},{.679092079f,.422472596f,-.388421416f},
        {.440306419f,-.365761534f,-.399869532f}};
    const simd_float4 cloudInput[]{{.1f,.5f,.8f,338.5f},{.4f,.2f,.8f,342},{-.3f,.3f,.9f,350},
                                   {0,-.5f,1,350},{.4f,.2f,.8f,350}};
    // From reference_clouds.py, a separate double-precision scalar evaluation.
    const float cloudExpected[][3]{{.286721570f,.310554557f,.379272965f},{.401043453f,.503230243f,.713124320f},
        {.3f,.4f,.6f},{.3f,.4f,.6f},{.399387151f,.499387151f,.705799225f}};
    auto checkCloud=[&](NSString* name,const void* data,NSUInteger bytes,const float expected[][3],float tolerance) {
        id<MTLComputePipelineState> pipe=[device newComputePipelineStateWithFunction:[lib newFunctionWithName:name] error:&error];
        id<MTLBuffer> input=[device newBufferWithBytes:data length:bytes options:MTLResourceStorageModeShared];
        id<MTLBuffer> output=[device newBufferWithLength:5*sizeof(simd_float4) options:MTLResourceStorageModeShared];
        id<MTLCommandBuffer> cmd=[queue commandBuffer]; id<MTLComputeCommandEncoder> enc=[cmd computeCommandEncoder];
        if(!pipe || !input || !output || !enc) return false;
        [enc setComputePipelineState:pipe]; [enc setBuffer:input offset:0 atIndex:0]; [enc setBuffer:output offset:0 atIndex:1];
        [enc dispatchThreads:MTLSizeMake(5,1,1) threadsPerThreadgroup:MTLSizeMake(5,1,1)]; [enc endEncoding]; [cmd commit]; [cmd waitUntilCompleted];
        const auto* result=static_cast<const simd_float4*>(output.contents); float max=0;
        for(int i=0;i<5;++i) for(int c=0;c<3;++c) {
            if(!std::isfinite(result[i][c])) return false;
            max=std::max(max,std::abs(result[i][c]-expected[i][c]));
        }
        std::printf("%s GPU/CPU max error %.7f\n",name.UTF8String,max);
        return cmd.status==MTLCommandBufferStatusCompleted && max<tolerance;
    };
    const float panoramaExpected[][3]{{.3f,.4f,.6f},{.3f,.4f,.6f},{.3f,.4f,.6f},{.3f,.4f,.6f},{.3f,.4f,.6f}};
    if(!checkCloud(@"dawnCloudPanoramaReference",cloudInput,sizeof(cloudInput),panoramaExpected,.00001f) ||
       !checkCloud(@"dawnCloudNoiseReference",noiseInput,sizeof(noiseInput),noiseExpected,.00001f) ||
       !checkCloud(@"dawnCloudReference",cloudInput,sizeof(cloudInput),cloudExpected,.002f)) return 1;
    std::printf("PASS source HDRI blend and float-glass absorption/Fresnel reference cases\n");
    return 0;
} }
