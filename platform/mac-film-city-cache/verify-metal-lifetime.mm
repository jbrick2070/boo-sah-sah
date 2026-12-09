#import "MetalCityBuffers.hpp"
#include "../mac-film-mesh/FilmCamera.hpp"
#include <cstring>
#include <cstdio>
#include <limits>
#include <stdexcept>
#include <vector>
using namespace macfilm::citycache;
static void check(bool ok,const char* why){if(!ok)throw std::runtime_error(why?why:"Metal failure");}
static std::shared_ptr<Frame> makeFrame(const std::shared_ptr<const Geometry>& geometry,int seconds){
    boo::FrameContext f{};f.samplePosition=int64_t(seconds)*48000;auto c=macfilm::filmCamera(f.samplePosition);boo::scene::Evaluation e;boo::scene::EvaluationOptions o;std::string why;
    check(boo::scene::evaluate(geometry->catalog(),f,c,e,why,o),why.c_str());auto out=std::make_shared<Frame>();check(geometry->prepare(e,*out,why),why.c_str());return out;
}
int main(int argc,char** argv){@autoreleasepool {try {
    check(argc==2,"verify-metal-lifetime <assets>");auto device=MTLCreateSystemDefaultDevice();auto queue=[device newCommandQueue];NSError* nsError=nil;std::string why;
    auto loaded=boo::scene::Catalog::load(argv[1],why);check(loaded.has_value(),why.c_str());auto catalog=std::make_shared<const boo::scene::Catalog>(std::move(*loaded));
    auto geometry=Geometry::create(catalog,why);check(bool(geometry),why.c_str());auto cache=MetalCityBuffers::create(device,geometry,why);check(bool(cache),why.c_str());
    auto a=makeFrame(geometry,30),b=makeFrame(geometry,250);check(!a->instances.empty()&&!b->instances.empty(),"Missing city frames");
    auto aLease=cache->stage(a,why),bLease=cache->stage(b,why);check(aLease&&bLease,why.c_str());
    check(aLease->vertices()==bLease->vertices()&&aLease->indices()==bLease->indices()&&aLease->firstIndices()==bLease->firstIndices(),"Static city buffers were recreated");
    check(aLease->instances()!=bLease->instances(),"Overlapping city frames reuse instance storage");
    auto other=Geometry::create(catalog,why);check(bool(other),why.c_str());auto wrong=makeFrame(other,30);check(!cache->stage(wrong,why)&&!why.empty(),"Frame from another city cache accepted");
    auto surface=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:4 height:4 mipmapped:NO];surface.usage=MTLTextureUsageRenderTarget;
    auto pass=[MTLRenderPassDescriptor renderPassDescriptor];pass.colorAttachments[0].texture=[device newTextureWithDescriptor:surface];pass.colorAttachments[0].loadAction=MTLLoadActionClear;pass.colorAttachments[0].storeAction=MTLStoreActionDontCare;
    auto invalidCmd=[queue commandBuffer];auto invalidEncoder=[invalidCmd renderCommandEncoderWithDescriptor:pass];MetalCitySlots badSlots{0,0,2,3,4,1};
    check(!aLease->encode(invalidCmd,invalidEncoder,badSlots,{18.5f,0,60,1},why)&&!why.empty(),"Overlapping resource slots accepted");
    MetalCitySlots slots{4,5,2,3,1,1};check(!aLease->encode(invalidCmd,invalidEncoder,slots,{18.5f,0,60,0},why)&&!why.empty(),"Invalid kit scale accepted");
    auto empty=std::make_shared<Frame>();empty->geometry=geometry;auto emptyLease=cache->stage(empty,why);check(emptyLease&&emptyLease->instanceCount()==0&&!emptyLease->instances(),"Empty city frame was not handled");
    check(emptyLease->encode(invalidCmd,invalidEncoder,slots,{18.5f,0,60,1},why),why.c_str());[invalidEncoder endEncoding];[invalidCmd commit];[invalidCmd waitUntilCompleted];check(invalidCmd.status==MTLCommandBufferStatusCompleted,"Empty city command failed");
    empty.reset();emptyLease.reset();
    auto bad=std::make_shared<Frame>(*a);bad->batches[0].vertexCount+=3;check(!cache->stage(bad,why)&&!why.empty(),"Bad city draw range accepted");
    bad=std::make_shared<Frame>(*a);bad->instances[0].meshId=UINT32_MAX;check(!cache->stage(bad,why)&&!why.empty(),"Bad city mesh reference accepted");
    bad=std::make_shared<Frame>(*a);bad->instances[0].world[0]=std::numeric_limits<float>::quiet_NaN();check(!cache->stage(bad,why)&&!why.empty(),"Non-finite city matrix accepted");
    std::vector<uint8_t> expectedA(a->instances.size()*sizeof(Instance)),expectedB(b->instances.size()*sizeof(Instance)),expectedVertices(geometry->vertices().size()*sizeof(boo::BmeshVertex));
    std::memcpy(expectedA.data(),a->instances.data(),expectedA.size());std::memcpy(expectedB.data(),b->instances.data(),expectedB.size());std::memcpy(expectedVertices.data(),geometry->vertices().data(),expectedVertices.size());
    a->instances[0].world[3]+=123.f;b->instances[0].world[3]-=456.f;
    NSString* source=@"#include <metal_stdlib>\nusing namespace metal; kernel void copy_words(device const uint* in [[buffer(0)]],device uint* out [[buffer(1)]],constant uint& count [[buffer(2)]],uint i [[thread_position_in_grid]]) {if(i<count) out[i]=in[i];}";
    auto lib=[device newLibraryWithSource:source options:nil error:&nsError];check(lib,nsError.localizedDescription.UTF8String);auto pipeline=[device newComputePipelineStateWithFunction:[lib newFunctionWithName:@"copy_words"] error:&nsError];check(pipeline,nsError.localizedDescription.UTF8String);
    auto descriptor=[MTLCommandBufferDescriptor new];descriptor.retainedReferences=NO;
    auto commandA=[queue commandBufferWithDescriptor:descriptor],commandB=[queue commandBufferWithDescriptor:descriptor];check(commandA&&commandB,"Unretained command buffer unavailable");
    auto outputA=[device newBufferWithLength:expectedA.size() options:MTLResourceStorageModeShared];auto outputB=[device newBufferWithLength:expectedB.size() options:MTLResourceStorageModeShared];auto outputV=[device newBufferWithLength:expectedVertices.size() options:MTLResourceStorageModeShared];
    auto encodeCopy=[&](id<MTLCommandBuffer> cmd,id<MTLBuffer> input,id<MTLBuffer> output){auto e=[cmd computeCommandEncoder];[e setComputePipelineState:pipeline];[e setBuffer:input offset:0 atIndex:0];[e setBuffer:output offset:0 atIndex:1];uint32_t words=uint32_t(output.length/4);[e setBytes:&words length:sizeof(words) atIndex:2];[e dispatchThreads:MTLSizeMake(words,1,1) threadsPerThreadgroup:MTLSizeMake(64,1,1)];[e endEncoding];};
    encodeCopy(commandA,aLease->instances(),outputA);encodeCopy(commandA,aLease->vertices(),outputV);encodeCopy(commandB,bLease->instances(),outputB);
    check(aLease->retainUntilCompleted(commandA,why)&&bLease->retainUntilCompleted(commandB,why),why.c_str());
    std::weak_ptr<const Geometry> weakGeometry=geometry;std::weak_ptr<const MetalCityLease> weakA=aLease,weakB=bLease;
    a.reset();b.reset();wrong.reset();other.reset();bad.reset();aLease.reset();bLease.reset();cache.reset();geometry.reset();catalog.reset();
    check(!weakGeometry.expired()&&!weakA.expired()&&!weakB.expired(),"In-flight command did not retain city data");
    [commandB commit];[commandA commit];[commandB waitUntilCompleted];[commandA waitUntilCompleted];
    check(commandA.status==MTLCommandBufferStatusCompleted&&commandB.status==MTLCommandBufferStatusCompleted,"City lifetime GPU command failed");
    check(!std::memcmp(outputA.contents,expectedA.data(),expectedA.size())&&!std::memcmp(outputB.contents,expectedB.data(),expectedB.size())&&!std::memcmp(outputV.contents,expectedVertices.data(),expectedVertices.size()),"GPU read changed or released city data");
    printf("PASS shared geometry and isolated frame buffers: two unretained GPU commands, reverse submission, post-stage CPU mutations, released owners, %zu/%zu instance bytes and %zu geometry bytes matched\n",expectedA.size(),expectedB.size(),expectedVertices.size());
    return 0;
}catch(const std::exception& e){fprintf(stderr,"City Metal lifetime test failed: %s\n",e.what());return 1;}}}
