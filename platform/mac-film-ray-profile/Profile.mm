#import "Profile.h"
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <stdexcept>
#include <vector>
namespace {
id<MTLCommandBuffer> active;id<MTLCounterSampleBuffer> counters;NSString* output;
struct Span {NSString* label;NSUInteger base,count;};std::vector<Span> spans;NSUInteger next;
MTLTimestamp c0,g0;
void need(bool x,const char*m){if(!x)throw std::runtime_error(m);}
NSUInteger reserve(NSString* n,NSUInteger k){need(next+k<=256,"Counter capacity");auto i=next;next+=k;spans.push_back({n,i,k});return i;}
}
void BooProfBegin(id<MTLCommandBuffer> cb,NSString* path) {
    need(!active && cb.status==MTLCommandBufferStatusNotEnqueued,"Counter already in use");
    need([cb.device supportsCounterSampling:MTLCounterSamplingPointAtStageBoundary],"No hardware stage counters");
    id<MTLCounterSet> chosen=nil;for(id<MTLCounterSet>s in cb.device.counterSets)if([s.name isEqual:MTLCommonCounterSetTimestamp])chosen=s;
    need(chosen && chosen.counters.count==1,"No timestamp set");MTLCounterSampleBufferDescriptor*d=[MTLCounterSampleBufferDescriptor new];d.counterSet=chosen;d.storageMode=MTLStorageModeShared;d.sampleCount=256;
    NSError*e=nil;counters=[cb.device newCounterSampleBufferWithDescriptor:d error:&e];need(counters,"Timestamp buffer unavailable");active=cb;output=path;spans.clear();next=0;
    [cb.device sampleTimestamps:&c0 gpuTimestamp:&g0];
}
id<MTLRenderCommandEncoder>BooProfRender(id<MTLCommandBuffer>cb,MTLRenderPassDescriptor* pass,NSString* name){
    if(active!=cb)return [cb renderCommandEncoderWithDescriptor:pass];MTLRenderPassDescriptor*p=[pass copy];auto i=reserve(name,4);auto a=p.sampleBufferAttachments[0];a.sampleBuffer=counters;a.startOfVertexSampleIndex=i;a.endOfVertexSampleIndex=i+1;a.startOfFragmentSampleIndex=i+2;a.endOfFragmentSampleIndex=i+3;return [cb renderCommandEncoderWithDescriptor:p];}
id<MTLComputeCommandEncoder>BooProfCompute(id<MTLCommandBuffer>cb,NSString*name){if(active!=cb)return [cb computeCommandEncoder];MTLComputePassDescriptor*p=[MTLComputePassDescriptor new];auto i=reserve(name,2);auto a=p.sampleBufferAttachments[0];a.sampleBuffer=counters;a.startOfEncoderSampleIndex=i;a.endOfEncoderSampleIndex=i+1;return [cb computeCommandEncoderWithDescriptor:p];}
id<MTLBlitCommandEncoder>BooProfBlit(id<MTLCommandBuffer>cb,NSString*name){if(active!=cb)return [cb blitCommandEncoder];MTLBlitPassDescriptor*p=[MTLBlitPassDescriptor new];auto i=reserve(name,2);auto a=p.sampleBufferAttachments[0];a.sampleBuffer=counters;a.startOfEncoderSampleIndex=i;a.endOfEncoderSampleIndex=i+1;return [cb blitCommandEncoderWithDescriptor:p];}
id<MTLAccelerationStructureCommandEncoder>BooProfAS(id<MTLCommandBuffer>cb,NSString*name){if(active!=cb)return [cb accelerationStructureCommandEncoder];MTLAccelerationStructurePassDescriptor*p=[MTLAccelerationStructurePassDescriptor new];auto i=reserve(name,2);auto a=p.sampleBufferAttachments[0];a.sampleBuffer=counters;a.startOfEncoderSampleIndex=i;a.endOfEncoderSampleIndex=i+1;return [cb accelerationStructureCommandEncoderWithDescriptor:p];}
void BooProfEnd(id<MTLCommandBuffer>cb) {
    need(cb==active && cb.status==MTLCommandBufferStatusCompleted,"Incomplete counters");
    MTLTimestamp c1,g1;[cb.device sampleTimestamps:&c1 gpuTimestamp:&g1];
    need(c1>c0 && g1>g0,"Invalid counter calibration");double ms=double(c1-c0)/double(g1-g0)/1e6;
    auto d=[counters resolveCounterRange:NSMakeRange(0,next)];need(d.length==next*8,"Counter resolution failed");auto t=(const uint64_t*)d.bytes;
    NSMutableArray* rows=[NSMutableArray new];for(auto&a:spans){auto v=t+a.base;bool ok=true;for(unsigned j=0;j<a.count;++j)ok=ok && v[j]!=MTLCounterErrorValue && v[j]!=0;
        auto span=[&](int l,int r){return v[r]>=v[l]?double(v[r]-v[l])*ms:-1.;};
        if(ok){double commandMS=(cb.GPUEndTime-cb.GPUStartTime)*1000;need(span(0,int(a.count)-1)<=commandMS+1.0 && (a.count!=4 || span(2,3)<=commandMS+1.0),"Counter interval exceeds command time");}
        [rows addObject:@{@"stage":a.label,@"valid":@(ok),@"ms":@(ok?span(0,int(a.count)-1):-1),@"vertexMS":@(ok&&a.count==4?span(0,1):-1),@"fragmentMS":@(ok&&a.count==4?span(2,3):-1)}];}
    auto data=[NSJSONSerialization dataWithJSONObject:@{@"gpuMS":@((cb.GPUEndTime-cb.GPUStartTime)*1000),@"stages":rows} options:0 error:nil];need([data writeToFile:output atomically:YES],"Counter report write failed");active=nil;counters=nil;output=nil;
}
static BOOL currentRecipe;static uint32_t currentFlags;
void BooProfRecipe(BOOL used,uint32_t flags){currentRecipe=used;currentFlags=flags;}
BOOL BooProfUsedRecipe(void){return currentRecipe;}
uint32_t BooProfFlags(void){return currentFlags;}
