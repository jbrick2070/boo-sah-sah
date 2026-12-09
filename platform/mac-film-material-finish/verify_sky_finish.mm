#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <simd/simd.h>
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <stdexcept>
#include <vector>
using V=vector_float3; using V4=vector_float4;
struct Input { V4 base,orm; uint32_t part,material,padding[2]; };
struct Output { V4 base,orm; uint32_t reset,padding[3]; };
static_assert(sizeof(Input)==48 && sizeof(Output)==48);
void require(bool a,const char* m) {if(!a) throw std::runtime_error(m);}
Output reference(const Input& s) {
    V base={s.base.x,s.base.y,s.base.z}; V4 orm=s.orm; bool reset=true;
    switch(s.part) {
      case 184: case 185: case 186:
        if(s.material==25 || s.material==27 || s.material==18) {
            switch(s.material) {case 25: base={.017f,.050f,.105f}; break; case 27: base={.82f,.80f,.74f}; break; default: base={.06f,.11f,.14f};}
            orm={1,s.material==18?.09f:.29f,s.material==18?0.f:.06f,0}; break;
        } reset=false; break;
      case 86: case 87: case 88:
        base=s.part==86?V{.60f,.72f,.72f}:V{.66f,.29f,.075f};
        if(s.material==11) base*=.63f; if(s.material==12) base={.038f,.12f,.17f}; if(s.part==88) base={.54f,.40f,.21f};
        orm={1,s.material==12?.19f:.37f,s.part==86?.28f:.45f,0}; break;
      case 191: if(s.material==33) {base={.62f,.07f,.035f}; orm={1,.45f,0,0};} else reset=false; break;
      case 172:
        switch(s.material) {case 33:base={.31f,.16f,.28f};break; case 24:base={.05f,.30f,.28f};break; case 26:base={.54f,.27f,.10f};break; case 11:base={.016f,.025f,.047f};break; default:base={.85f,.73f,.47f};}
        orm={1,s.material==26?.47f:.72f,s.material==26?.56f:0.f,0}; break;
      case 192: case 193: case 194: case 195: case 196:
        base=s.material==33?V{.60f,.59f,.54f}:s.material==37?V{.035f,.038f,.045f}:V{.20f,.22f,.26f}; orm={1,.82f,0,0}; break;
      case 160: case 161: case 162: case 163: case 164:
        base=s.material==37?V{.048f,.040f,.037f}:s.part==160?V{.145f,.095f,.058f}:V{.105f,.075f,.053f}; orm={1,.83f,0,0}; break;
      case 165: case 166: case 167: case 168: case 169:
        base=s.material==37?V{.028f,.032f,.026f}:s.material==26?V{.63f,.31f,.045f}:V{.78f,.77f,.72f}; orm={1,.83f,0,0}; break;
      default: reset=false;
    }
    return {{base.x,base.y,base.z,s.base.w},orm,uint32_t(reset),{0,0,0}};
}
int run(const char* path) {
    auto device=MTLCreateSystemDefaultDevice(); auto queue=[device newCommandQueue]; NSError* error=nil;
    auto lib=[device newLibraryWithURL:[NSURL fileURLWithPath:[NSString stringWithUTF8String:path]] error:&error];
    auto f=[lib newFunctionWithName:@"filmSourceSkyFinish"]; auto pipeline=f?[device newComputePipelineStateWithFunction:f error:&error]:nil; require(pipeline && queue,"Metal setup failed");
    std::vector<Input> cases; for(uint32_t part=0;part<=250;++part) for(uint32_t material=0;material<42;++material) {
        Input s{}; s.part=part; s.material=material; s.base={.13f,.42f,.72f,.35f}; s.orm={.8f,.41f,.31f,.22f}; cases.push_back(s);
    }
    auto in=[device newBufferWithBytes:cases.data() length:cases.size()*sizeof(Input) options:MTLResourceStorageModeShared];
    auto out=[device newBufferWithLength:cases.size()*sizeof(Output) options:MTLResourceStorageModeShared]; require(in && out,"Metal buffers failed");
    auto cmd=[queue commandBuffer]; auto enc=[cmd computeCommandEncoder]; [enc setComputePipelineState:pipeline]; [enc setBuffer:in offset:0 atIndex:0]; [enc setBuffer:out offset:0 atIndex:1];
    [enc dispatchThreads:MTLSizeMake(cases.size(),1,1) threadsPerThreadgroup:MTLSizeMake(64,1,1)]; [enc endEncoding]; [cmd commit]; [cmd waitUntilCompleted]; require(cmd.status==MTLCommandBufferStatusCompleted,"GPU failed");
    auto results=(const Output*)out.contents; float maxError=0; size_t reset=0;
    for(size_t i=0;i<cases.size();++i) {Output x=reference(cases[i]),y=results[i]; require(x.reset==y.reset,"Normal reset mismatch");
        for(int c=0;c<4;++c) {float d=std::max(std::abs(x.base[c]-y.base[c]),std::abs(x.orm[c]-y.orm[c])); require(std::isfinite(d) && d<.000001f,"Sky finish mismatch"); maxError=std::max(maxError,d);}
        reset+=x.reset;
    }
    require(reset>100 && reset<cases.size(),"Sky finish coverage missing");
    std::printf("PASS %zu sky-subject finish part/material cases; %zu normal resets, max CPU/GPU error %.8f\n",cases.size(),reset,maxError); return 0;
}
int main(int argc,char** argv) {@autoreleasepool {try {if(argc!=2) return 2; return run(argv[1]);} catch(const std::exception& e) {std::fprintf(stderr,"FAIL %s\n",e.what()); return 1;}}}
