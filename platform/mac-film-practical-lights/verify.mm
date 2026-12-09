#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include "MetalLights.hpp"
#include <algorithm>
#include <array>
#include <bit>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <limits>
namespace boo { void startupReading(const std::filesystem::path&) {} void startupAssetLoaded(const std::filesystem::path&) {} }
#define CHECK(c,msg) do{if(!(c)){std::fprintf(stderr,"FAIL: %s\n",msg);return 1;}}while(0)
int main(int argc,const char* argv[]) { @autoreleasepool {
 CHECK(argc==3,"expected probe metallib and missing-basin assets");std::string error;
 auto catalog=boo::scene::Catalog::load("assets",error);CHECK(catalog,error.c_str());
 boo::CityPracticalLightTable actual;CHECK(macfilm::lights::build(*catalog,actual,error),error.c_str());
 boo::CityModuleLayout layout;std::array<boo::Bmesh,3> meshes;
 const char* names[]{"shanghai_trestle","shenzhen_evtol","taipei_101_hero"};
 for(int i=0;i<3;++i){CHECK(boo::loadBmesh(std::string("assets/meshes/")+names[i]+".bmesh",meshes[i],&error),error.c_str());if(i==1||i==2)boo::appendCityModules(layout,i,meshes[i]);}
 const auto reference=boo::buildCityPracticalLights(layout,&meshes[0],&meshes[1],&meshes[2]);
 CHECK(actual.setCounts==reference.setCounts && actual.cells==reference.cells && actual.lights.size()==reference.lights.size() && !std::memcmp(actual.lights.data(),reference.lights.data(),actual.lights.size()*sizeof(boo::CityPracticalLight)),"catalog and source unit preparation differ");
 CHECK(actual.setCounts[0]>0 && actual.setCounts[1]>0 && actual.setCounts[2]>0,"expected three nonempty light sets");
 auto missing=boo::scene::Catalog::load(argv[2],error);CHECK(missing && !missing->basinReplaced(),"missing-basin fixture invalid");
 auto rejected=actual;CHECK(!macfilm::lights::build(*missing,rejected,error) && rejected.lights.empty() && rejected.cells.empty(),"incomplete catalog did not fail atomically");
 auto bad=actual;bad.cells.pop_back();CHECK(!macfilm::lights::validate(bad,error),"short cells accepted");
 bad=actual;bad.cells[boo::kCityLightHeaderUints]=0xFFFFFFFEu;CHECK(!macfilm::lights::validate(bad,error),"bad light index accepted");
 bad=actual;bad.lights[0].range=std::numeric_limits<float>::quiet_NaN();CHECK(!macfilm::lights::validate(bad,error),"nonfinite light accepted");
 bad=actual;bad.cells[3]=std::bit_cast<uint32_t>(std::numeric_limits<float>::infinity());CHECK(!macfilm::lights::validate(bad,error),"nonfinite grid accepted");
 CHECK(macfilm::lights::enabled(0,1,0,actual.setCounts) && macfilm::lights::enabled(1,1,0,actual.setCounts) && macfilm::lights::enabled(2,1,0,actual.setCounts),"normal act disabled");
 for(uint32_t flags : {4u,1u<<20,1u<<8,1u<<15,1u<<17,1u<<18,1u<<19})CHECK(!macfilm::lights::enabled(1,1,flags,actual.setCounts),"unsupported mode enabled");
 CHECK(!macfilm::lights::enabled(1,128,0,actual.setCounts) && !macfilm::lights::enabled(3,1,0,actual.setCounts),"orbital or invalid act enabled");
 auto empty=actual.setCounts;empty[2]=0;CHECK(!macfilm::lights::enabled(1,1,0,empty),"empty act enabled");
 id<MTLDevice> device=MTLCreateSystemDefaultDevice();NSError* why=nil;id<MTLLibrary> lib=[device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:&why];
 CHECK(device&&lib,"Metal library unavailable");macfilm::lights::MetalLights gpu;
 CHECK(macfilm::lights::MetalLights::create(device,*catalog,gpu,error),error.c_str());
 CHECK(gpu.counts==actual.setCounts && gpu.lights.length==actual.lights.size()*sizeof(boo::CityPracticalLight) && gpu.cells.length==actual.cells.size()*sizeof(uint32_t),"GPU buffers wrong size");
 macfilm::lights::MetalLights invalid;CHECK(!macfilm::lights::MetalLights::create(nil,*catalog,invalid,error) && !invalid.lights && !invalid.cells,"nil device did not fail atomically");
 id<MTLComputePipelineState> pipeline=[device newComputePipelineStateWithFunction:[lib newFunctionWithName:@"copyPracticalBuffers"] error:&why];
 id<MTLBuffer> output=[device newBufferWithLength:gpu.lights.length+gpu.cells.length options:MTLResourceStorageModeShared];
 id<MTLCommandQueue> queue=[device newCommandQueue];id<MTLCommandBuffer> command=[queue commandBuffer];id<MTLComputeCommandEncoder> enc=[command computeCommandEncoder];
 CHECK(pipeline&&output&&enc,"GPU probe unavailable");uint32_t sizes[]{(uint32_t)(gpu.lights.length/4),(uint32_t)(gpu.cells.length/4)};
 [enc setComputePipelineState:pipeline];[enc setBuffer:gpu.lights offset:0 atIndex:0];[enc setBuffer:gpu.cells offset:0 atIndex:1];[enc setBuffer:output offset:0 atIndex:2];[enc setBytes:sizes length:sizeof(sizes) atIndex:3];
 const NSUInteger lightBytes=gpu.lights.length,cellBytes=gpu.cells.length;
 [enc dispatchThreads:MTLSizeMake(std::max(sizes[0],sizes[1]),1,1) threadsPerThreadgroup:MTLSizeMake(64,1,1)];[enc endEncoding];
 // Drop the owner before submission; ordinary Metal command buffers retain
 // the encoded resources until completion.
 gpu={};[command commit];[command waitUntilCompleted];
 CHECK(command.status==MTLCommandBufferStatusCompleted,"GPU probe failed");
 CHECK(!std::memcmp(output.contents,actual.lights.data(),lightBytes) && !std::memcmp((const char*)output.contents+lightBytes,actual.cells.data(),cellBytes),"GPU buffer contents differ");
 std::printf("PASS source table %zu lights (%u Taipei, %u Shanghai, %u Shenzhen), %zu grid words; exact reference, invalid inputs, flags and complete GPU buffer round trip\n",actual.lights.size(),actual.setCounts[0],actual.setCounts[1],actual.setCounts[2],actual.cells.size());
 return 0;
} }
