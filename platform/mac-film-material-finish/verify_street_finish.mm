#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <simd/simd.h>
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <stdexcept>
#include <vector>
using V=vector_float3; using V4=vector_float4;
struct Input {V4 base,orm; float localY; uint32_t part,material,seed;};
struct Output {V4 base,orm; float hash; uint32_t glows,padding[2];};
static_assert(sizeof(Input)==48 && sizeof(Output)==48);
void require(bool b,const char* msg) {if(!b) throw std::runtime_error(msg);}
float frac(float x) {return x-std::floor(x);}
float hash21(uint32_t seed) {
    float x=float(seed&4095u)*.137f,y=7.31f;
    float a=frac(x*.1031f),b=frac(y*.1030f),c=frac(x*.0973f);
    float d=a*(b+33.33f)+b*(c+33.33f)+c*(a+33.33f);
    a+=d; b+=d; c+=d; return frac((a+b)*c);
}
Output reference(const Input& s,float checkedHash) {
    V base={s.base.x,s.base.y,s.base.z}; V4 orm=s.orm; bool glows=true; float h=0;
    if(s.part>=63 && s.part<=65) {
        h=checkedHash;
        if(s.part==65 && s.material==38) {base=V{.15f,.115f,.085f}*(.8f+.4f*h); orm={1,.86f,0,0};}
        else if(s.material==10) {
            if(s.part==63 && s.localY<.30f) {base=V{.15f,.115f,.085f}*(.8f+.4f*h);orm={1,.86f,0,0};}
            else {float t=h*h; base=base*(V{.66f,.84f,.60f}+(V{1.12f,1.04f,.70f}-V{.66f,.84f,.60f})*t);
                if(s.part==63) base*=.70f+.40f*std::clamp((s.localY-.30f)/.70f,0.f,1.f);}
        } else if(s.part==63 && s.material==16 && s.localY<.90f) {base={.085f,.09f,.10f};orm={1,.40f,.80f,0};glows=false;}
    }
    return {{base.x,base.y,base.z,s.base.w},orm,h,uint32_t(glows),{0,0}};
}
int run(const char* path) {
    auto dev=MTLCreateSystemDefaultDevice(); auto queue=[dev newCommandQueue]; NSError* error=nil;
    auto lib=[dev newLibraryWithURL:[NSURL fileURLWithPath:[NSString stringWithUTF8String:path]] error:&error];
    auto f=[lib newFunctionWithName:@"filmSourceStreetFinish"]; auto p=f?[dev newComputePipelineStateWithFunction:f error:&error]:nil; require(p && queue,"Metal setup failed");
    std::vector<Input> cases; for(uint32_t part:{62u,63u,64u,65u,66u}) for(uint32_t material:{1u,10u,16u,38u})
    for(float y:{0.f,.299f,.30f,.5f,.899f,.90f,1.f}) for(uint32_t seed=0;seed<4096;++seed) {
        Input s{}; s.base={.25f,.55f,.73f,.4f}; s.orm={.8f,.4f,.2f,.1f}; s.localY=y;s.part=part;s.material=material;s.seed=seed;cases.push_back(s);
    }
    auto input=[dev newBufferWithBytes:cases.data() length:cases.size()*sizeof(Input) options:MTLResourceStorageModeShared];
    auto output=[dev newBufferWithLength:cases.size()*sizeof(Output) options:MTLResourceStorageModeShared]; require(input && output,"Metal buffers unavailable");
    auto cmd=[queue commandBuffer]; auto enc=[cmd computeCommandEncoder]; [enc setComputePipelineState:p]; [enc setBuffer:input offset:0 atIndex:0];[enc setBuffer:output offset:0 atIndex:1];
    [enc dispatchThreads:MTLSizeMake(cases.size(),1,1) threadsPerThreadgroup:MTLSizeMake(64,1,1)];[enc endEncoding];[cmd commit];[cmd waitUntilCompleted]; require(cmd.status==MTLCommandBufferStatusCompleted,"GPU dispatch failed");
    auto actual=(const Output*)output.contents; float maxError=0,maxHash=0;size_t nonglow=0,wraps=0;
    for(size_t i=0;i<cases.size();++i) {auto y=actual[i]; float cpuHash=(cases[i].part>=63 && cases[i].part<=65)?hash21(cases[i].seed):0.f;
        float delta=std::abs(cpuHash-y.hash),circular=std::min(delta,1.f-delta);
        require(std::isfinite(delta) && cpuHash>=0.f && cpuHash<1.f && y.hash>=0.f && y.hash<1.f && circular<.10f,"Hash differs beyond recorded CPU/GPU range");
        maxHash=std::max(maxHash,circular); if(delta>.5f) ++wraps;
        auto x=reference(cases[i],y.hash); require(x.glows==y.glows,"Lamp glow mismatch");
        for(int c=0;c<4;++c) {
            float d=std::max(std::abs(x.base[c]-y.base[c]),std::abs(x.orm[c]-y.orm[c]));
            if(!std::isfinite(d)||d>.005f) {std::fprintf(stderr,"case %zu seed %u CPU hash %.8f GPU hash %.8f diff %.8f\n",i,cases[i].seed,x.hash,y.hash,d);throw std::runtime_error("Material mismatch");}
            maxError=std::max(maxError,d);
        } if(!x.glows) ++nonglow;
    }
    require(nonglow>0,"Lamp coverage missing");
    std::printf("PASS %zu street-furniture source cases; %zu non-glowing lamp poles, max material error %.8f using GPU hash; max circular CPU hash delta %.8f, %zu fract wraps\n",cases.size(),nonglow,maxError,maxHash,wraps);return 0;
}
int main(int argc,char** argv) {@autoreleasepool {try {if(argc!=2) return 2;return run(argv[1]);} catch(const std::exception& e) {std::fprintf(stderr,"FAIL %s\n",e.what());return 1;}}}
