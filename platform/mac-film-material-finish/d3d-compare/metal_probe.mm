#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <simd/simd.h>
#include <cstdio>
#include <fstream>
#include <vector>
#include <stdexcept>
using V4=vector_float4;
struct Input{V4 base,orm;float localY;uint32_t part,material,seed;};
struct Output{V4 base,orm;float hash;uint32_t glow,pad[2];};
static_assert(sizeof(Input)==48 && sizeof(Output)==48);
int main(int argc,char**argv){@autoreleasepool {try{
 if(argc!=3)return 2;id<MTLDevice> dev=MTLCreateSystemDefaultDevice();id<MTLCommandQueue> q=[dev newCommandQueue];NSError* e=nil;
 id<MTLLibrary> lib=[dev newLibraryWithURL:[NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]]] error:&e];
 id<MTLFunction> fn=[lib newFunctionWithName:@"filmSourceStreetFinish"];id<MTLComputePipelineState> p=fn?[dev newComputePipelineStateWithFunction:fn error:&e]:nil;if(!p||!q)throw std::runtime_error("pipeline");
 uint32_t parts[]{63,63,63,65,62},mats[]{10,10,16,38,1};float heights[]{.2f,.7f,.5f,.7f,.5f};std::vector<Input> cases;
 for(uint32_t mode=0;mode<5;++mode)for(uint32_t seed=0;seed<4096;++seed)cases.push_back({{.25f,.55f,.73f,.4f},{.8f,.4f,.2f,.1f},heights[mode],parts[mode],mats[mode],seed});
 id<MTLBuffer> in=[dev newBufferWithBytes:cases.data() length:cases.size()*sizeof(Input) options:MTLResourceStorageModeShared];id<MTLBuffer> out=[dev newBufferWithLength:cases.size()*sizeof(Output) options:MTLResourceStorageModeShared];
 id<MTLCommandBuffer> cmd=[q commandBuffer];id<MTLComputeCommandEncoder> enc=[cmd computeCommandEncoder];[enc setComputePipelineState:p];[enc setBuffer:in offset:0 atIndex:0];[enc setBuffer:out offset:0 atIndex:1];[enc dispatchThreads:MTLSizeMake(cases.size(),1,1) threadsPerThreadgroup:MTLSizeMake(64,1,1)];[enc endEncoding];[cmd commit];[cmd waitUntilCompleted];if(cmd.status!=MTLCommandBufferStatusCompleted)throw std::runtime_error("GPU failed");
 std::ofstream output(argv[2],std::ios::binary);output.write((const char*)out.contents,cases.size()*sizeof(Output));if(!output)throw std::runtime_error("output");std::printf("PASS Metal %zu outputs\n",cases.size());return 0;
 }catch(const std::exception&e){std::fprintf(stderr,"FAIL %s\n",e.what());return 1;}}}
