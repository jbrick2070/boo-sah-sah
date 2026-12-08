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
    return maxError<.002f ? 0 : 1;
} }
