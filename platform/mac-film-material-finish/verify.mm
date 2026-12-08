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
struct Input { V4 base,normal,view,tangent,uvWidth,world; float rough,metallic; uint32_t material,part,detail,inBath,wetnessV2,protectedSurface,dusk,padding; };
struct Output { V4 base,trim,properties; };
static_assert(sizeof(Input)==144 && sizeof(Output)==48);
void require(bool a,const char* m) {if(!a) throw std::runtime_error(m);}
float sm(float a,float b,float x) {float t=std::clamp((x-a)/(b-a),0.f,1.f); return t*t*(3.f-2.f*t);}
float mixf(float a,float b,float x) {return a+(b-a)*x;}
V mixv(V a,V b,float x) {return a+(b-a)*x;}
Output reference(Input s) {
    V base={s.base.x,s.base.y,s.base.z},trim={0,0,0}; float rough=s.rough,metal=s.metallic;
    float u=s.uvWidth.x,v=s.uvWidth.y,wu=s.uvWidth.z,wv=s.uvWidth.w,coverage=std::max(wu,wv),twoPi=6.28318530f;
    if(s.material==12 && s.part>=200 && s.part<=207) {
        float across=std::abs(2*v-1),end=std::min(u,1-u),q=5*end-.36f*across+.50f;
        float fan=std::abs((q-std::floor(q))-.50f),aa=std::clamp(coverage*5.4f,.002f,.22f);
        float etched=(1-sm(.011f,.018f+aa,fan))*(1-sm(.13f,.29f,end))*(1-sm(.045f,.11f,coverage));
        float brass=std::max(etched,sm(.78f,.86f,across)*.78f);
        base=mixv(base,V{.51f,.25f,.082f},brass); rough=mixf(.048f,.32f,brass); metal=mixf(metal,.86f,brass); trim=V{.13f,.061f,.015f}*brass;
    } else if(s.material==20 && s.part>=210 && s.part<=215) {
        float h=std::clamp(u,0.f,1.f),rib=.5f+.5f*std::cos(twoPi*(v*6.f+.33f*h)),root=(1-sm(.05f,.66f,h))*(.55f+.38f*rib);
        base=base*mixv(V{1,1,1},V{.32f,.62f,.55f},root); rough=mixf(rough,.28f,root);
        V n={s.normal.x,s.normal.y,s.normal.z},view={s.view.x,s.view.y,s.view.z},t={s.tangent.x,s.tangent.y,s.tangent.z};
        float g=std::pow(1.f-std::clamp(simd_dot(n,view),0.f,1.f),2.f),band=.5f;
        if(s.detail) {float phase=u*24.f+.35f*std::sin(v*twoPi*3.f),width=24.f*wu+(.35f*twoPi*3.f)*wv;
            band+=.5f*std::cos(twoPi*phase)*(1.f-sm(.12f,.5f,width));}
        float chat=(band-.5f)*simd_dot(view,t);
        trim=V{.12f,.30f,.40f}*g*(.32f+.32f*chat)+V{.38f,.19f,.055f}*(.04f+.14f*g)*sm(.50f,.95f,u);
    }
    float dry=rough;
    if(s.inBath && s.material==23) {base*=.88f; rough=std::clamp(rough*.86f,.075f,.27f);}
    if(s.inBath && (s.material==29 || s.material==36)) {
        for(int i=0;i<3;++i) base[i]=std::pow(std::max(base[i],1e-4f),1.28f)*V{.82f,.88f,.62f}[i];
        rough=std::clamp(rough*.84f,.22f,.56f);
    }
    float puddle=0;
    if(s.material==1) {
        float x=s.world.x,z=s.world.z,a=.5f+.5f*std::sin(x*.43f+std::sin(z*.31f)*1.4f),b=.5f+.5f*std::cos(z*.67f-std::sin(x*.52f)*1.2f);
        puddle=sm(.36f,.78f,a*.58f+b*.42f);
        if(s.wetnessV2 && !s.protectedSurface && !s.dusk) {
            float porosity=std::clamp((dry-.5f)/.4f,0.f,1.f),band=std::clamp(puddle*1.15f,0.f,1.f),damp=sm(.08f,.5f,band),p=sm(.48f,.82f,band);
            base*=mixf(1.f,mixf(.86f,.48f,porosity),std::max(damp*.72f,p)); rough=mixf(rough,.28f,damp); rough=mixf(rough,.04f,p);
        } else {rough=mixf(rough,.065f,puddle); base*=mixf(1.f,.58f,puddle);}
    }
    return {{base.x,base.y,base.z,s.base.w},{trim.x,trim.y,trim.z,0},{rough,metal,puddle,0}};
}
int run(const char* libpath) {
    auto device=MTLCreateSystemDefaultDevice(); auto queue=[device newCommandQueue]; NSError* error=nil;
    auto lib=[device newLibraryWithURL:[NSURL fileURLWithPath:[NSString stringWithUTF8String:libpath]] error:&error];
    auto f=[lib newFunctionWithName:@"filmSourceFinish"]; auto pipe=f?[device newComputePipelineStateWithFunction:f error:&error]:nil; require(pipe && queue,"Metal pipeline unavailable");
    std::vector<Input> cases; for(uint32_t material:{1u,12u,20u,23u,29u,36u,5u}) for(uint32_t part:{199u,200u,207u,208u,209u,210u,215u,216u}) for(int i=0;i<256;++i) {
        float v=float(i%64)/63.f; Input s{}; s.base={.12f+.78f*v,.7f-.4f*v,.25f+.3f*v,1};
        s.normal={0,0,1,0}; s.view={.6f,0,.8f,0}; s.tangent={1,0,0,1};
        s.uvWidth={v,float((i*17)%127)/126.f,float(i%20)*.006f,float((i*7)%21)*.005f}; s.world={float(i%41)*.73f-15.f,0,float(i%37)*.61f-9.f,0};
        s.rough=.05f+.9f*v; s.metallic=.8f*v; s.material=material; s.part=part; s.detail=i&1; s.inBath=(i>>1)&1;
        s.wetnessV2=(i>>2)&1; s.protectedSurface=(i>>3)&1; s.dusk=(i>>4)&1; cases.push_back(s);
    }
    auto in=[device newBufferWithBytes:cases.data() length:cases.size()*sizeof(Input) options:MTLResourceStorageModeShared];
    auto out=[device newBufferWithLength:cases.size()*sizeof(Output) options:MTLResourceStorageModeShared]; require(in && out,"Metal allocation failed");
    auto cmd=[queue commandBuffer]; auto enc=[cmd computeCommandEncoder]; [enc setComputePipelineState:pipe]; [enc setBuffer:in offset:0 atIndex:0]; [enc setBuffer:out offset:0 atIndex:1];
    [enc dispatchThreads:MTLSizeMake(cases.size(),1,1) threadsPerThreadgroup:MTLSizeMake(64,1,1)]; [enc endEncoding]; [cmd commit]; [cmd waitUntilCompleted]; require(cmd.status==MTLCommandBufferStatusCompleted,"GPU failed");
    auto actual=(const Output*)out.contents; float maxError=0; double sq=0;
    for(size_t i=0;i<cases.size();++i) {auto x=reference(cases[i]),y=actual[i]; V4 a[]{x.base,x.trim,x.properties}, b[]{y.base,y.trim,y.properties};
        for(int j=0;j<3;++j) for(int c=0;c<4;++c) {float d=std::abs(a[j][c]-b[j][c]); if(!std::isfinite(d) || d>.0002f) {std::fprintf(stderr,"case %zu term %d channel %d CPU %.8f GPU %.8f\n",i,j,c,a[j][c],b[j][c]); throw std::runtime_error("Source finish mismatch");} maxError=std::max(maxError,d);sq+=double(d)*d;}
    }
    std::printf("PASS %zu cathedral, bathroom and pavement material cases vs scalar source equations; max error %.8f RMS %.8f\n",cases.size(),maxError,std::sqrt(sq/(cases.size()*12))); return 0;
}
int main(int argc,char** argv) {@autoreleasepool {try {if(argc!=2) return 2; return run(argv[1]);} catch(const std::exception& e) {std::fprintf(stderr,"FAIL %s\n",e.what()); return 1;}}}
