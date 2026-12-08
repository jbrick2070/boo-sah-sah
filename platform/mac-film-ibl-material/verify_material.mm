#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <simd/simd.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <stdexcept>
#include <vector>
using V=vector_float3; using V4=vector_float4;
struct Input { V4 geometric,tangent,normalSample,base,orm; float distance; uint32_t material,front,aircraft,district,city,padding[2]; };
struct Output { V4 normal,base,orm; };
static_assert(sizeof(Input)==112 && sizeof(Output)==48);
void require(bool b,const char* m) {if(!b) throw std::runtime_error(m);}
V norm(V a) {return a/std::sqrt(std::max(simd_dot(a,a),1e-10f));}
Output reference(const Input& s) {
    V n=norm(V{s.geometric.x,s.geometric.y,s.geometric.z}*(s.front?1.f:-1.f)),t={s.tangent.x,s.tangent.y,s.tangent.z};
    V p=t-n*simd_dot(n,t); float l=simd_dot(p,p); V T=l>1e-8f ? p/std::sqrt(l) : norm(simd_cross(std::abs(n.y)<.99f ? V{0,1,0}:V{1,0,0},n));
    V B=simd_cross(n,T)*((s.front?1.f:-1.f)*(s.tangent.w>=0?1.f:-1.f));
    float x=s.city?0.f:s.normalSample.x*2.f-1.f,y=s.city?0.f:s.normalSample.y*2.f-1.f,fade=1.f/(1.f+s.distance*.016f);
    if(s.material==34 || s.material==40) fade*=.03f; if(s.aircraft && (s.material==11 || s.material==18)) fade*=.18f;
    if(s.district) fade*=.04f; x*=fade; y*=fade; float z=std::sqrt(std::clamp(1.f-x*x-y*y,0.f,1.f));
    V result=norm(T*x+B*y+n*z);
    return {{result.x,result.y,result.z,0},s.base,{s.orm.x,std::clamp(s.orm.y,.02f,.98f),std::clamp(s.orm.z,0.f,1.f),s.orm.w}};
}
int run(const char* libpath) {
    auto device=MTLCreateSystemDefaultDevice(); auto q=[device newCommandQueue]; NSError* e=nil;
    auto lib=[device newLibraryWithURL:[NSURL fileURLWithPath:[NSString stringWithUTF8String:libpath]] error:&e];
    auto f=[lib newFunctionWithName:@"filmSourceMaterialInputs"]; auto p=f?[device newComputePipelineStateWithFunction:f error:&e]:nil; require(p && q,"Metal setup failed");
    std::vector<Input> cases; constexpr int count=8192; for(int i=0;i<count;++i) {
        float a=float(i)*.139f, y=-.95f+1.9f*float(i%89)/88.f,r=std::sqrt(1-y*y), v=float(i%111)/110.f;
        Input s{}; s.geometric={r*std::sin(a),y,r*std::cos(a),0};
        // Some tangents deliberately parallel the geometric normal to exercise the source fallback.
        s.tangent=(i%7==0)?V4{s.geometric.x,s.geometric.y,s.geometric.z,((i/2)%2)?-1.f:1.f}:V4{std::cos(a),.2f,-std::sin(a),((i/2)%2)?-1.f:1.f};
        s.normalSample={v,1.f-v,0,0}; s.base={.1f+.8f*v,.4f,.7f,1}; s.orm={.2f+.8f*v,1.2f*v-.1f,1.4f*v-.2f,.4f};
        s.distance=float(i%240); s.material=std::array<uint32_t,6>{1,11,18,34,40,20}[i%6]; s.front=i%2; s.aircraft=(i/2)%2; s.district=(i/4)%2; s.city=(i/8)%2; cases.push_back(s);
    }
    auto in=[device newBufferWithBytes:cases.data() length:cases.size()*sizeof(Input) options:MTLResourceStorageModeShared];
    auto out=[device newBufferWithLength:cases.size()*sizeof(Output) options:MTLResourceStorageModeShared]; require(in && out,"Allocation failed");
    auto cmd=[q commandBuffer]; auto enc=[cmd computeCommandEncoder]; [enc setComputePipelineState:p]; [enc setBuffer:in offset:0 atIndex:0]; [enc setBuffer:out offset:0 atIndex:1];
    [enc dispatchThreads:MTLSizeMake(cases.size(),1,1) threadsPerThreadgroup:MTLSizeMake(64,1,1)]; [enc endEncoding]; [cmd commit]; [cmd waitUntilCompleted]; require(cmd.status==MTLCommandBufferStatusCompleted,"GPU dispatch failed");
    auto actual=(const Output*)out.contents; float maxError=0; size_t fallback=0,reset=0;
    for(size_t i=0;i<cases.size();++i) {auto expected=reference(cases[i]),got=actual[i]; V4 ex[]{expected.normal,expected.base,expected.orm},ac[]{got.normal,got.base,got.orm};
        for(int j=0;j<3;++j) for(int c=0;c<4;++c) {float d=std::abs(ex[j][c]-ac[j][c]); require(std::isfinite(d) && d<.0001f,"Surface result differs from CPU"); maxError=std::max(maxError,d);}
        if(i%7==0) ++fallback; if(cases[i].city) ++reset;
    }
    std::printf("PASS %zu original initial normal/material cases vs CPU; %zu tangent fallback, %zu city normal reset; max error %.8f\n",cases.size(),fallback,reset,maxError); return 0;
}
int main(int argc,char** argv) {@autoreleasepool {try {if(argc!=2) return 2; return run(argv[1]);} catch(const std::exception& e) {std::fprintf(stderr,"FAIL %s\n",e.what()); return 1;}}}
