#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <simd/simd.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <fstream>
#include <iterator>
#include <regex>
#include <stdexcept>
#include <string>
#include <vector>
using V=vector_float3; using V4=vector_float4;
struct Input { V4 overrideDir; float time,daylight; uint32_t act,showFlags,interFlags,padding[3]; };
struct Output { V4 sun,up,away,sunward,grade; float night,fraction,elevation; uint32_t knot; };
static_assert(sizeof(Input)==48 && sizeof(Output)==96);
void require(bool b,const char* m) {if(!b) throw std::runtime_error(m);}
float sm(float a,float b,float x) { float t=std::clamp((x-a)/(b-a),0.f,1.f); return t*t*(3.f-2.f*t); }
V mixv(V a,V b,float f) {return a+(b-a)*f;}
struct Tables {std::array<float,10> elev; std::array<V,10> up,away,sunward;};
std::string body(const std::string& source,const std::string& name) {
    auto start=source.find(name+"[10]"); require(start!=std::string::npos,"Source sky table missing");
    start=source.find('{',start); auto end=source.find("};",start); require(start!=std::string::npos && end!=std::string::npos,"Source sky table malformed");
    return source.substr(start+1,end-start-1);
}
Tables tables(const char* path) {
    std::ifstream file(path); require(bool(file),"Original shader unavailable");
    std::string src{std::istreambuf_iterator<char>(file),std::istreambuf_iterator<char>()}; Tables t{};
    std::regex number(R"([-+]?(?:[0-9]*\.)?[0-9]+(?:[eE][-+]?[0-9]+)?)");
    auto parse=[&](std::string s) { s=std::regex_replace(s,std::regex("float3"),""); std::vector<float> values;
        for(std::sregex_iterator i(s.begin(),s.end(),number),end;i!=end;++i) values.push_back(std::stof(i->str())); return values; };
    auto e=parse(body(src,"kSkySunElev")); require(e.size()==10,"Sun elevation table invalid"); std::copy(e.begin(),e.end(),t.elev.begin());
    auto fetch=[&](const char* n,std::array<V,10>& out) {auto v=parse(body(src,n)); require(v.size()==30,"Ambient table invalid");
        for(int i=0;i<10;++i) out[i]={v[i*3],v[i*3+1],v[i*3+2]};};
    fetch("kSkyAmbUp",t.up); fetch("kSkyAmbAway",t.away); fetch("kSkyAmbSunward",t.sunward); return t;
}
Output reference(Input s,const Tables& t) {
    constexpr float pi=3.14159265358979323846f; bool override=s.interFlags&1u;
    bool dusk=(s.showFlags&65u)==65u && s.act==2u && s.time<45.f && !override; V sun;
    if(override) { V v={s.overrideDir.x,s.overrideDir.y,s.overrideDir.z}; sun=v/std::sqrt(std::max(simd_dot(v,v),1e-10f)); }
    else {
        float e=-6.5f;
        if(dusk) e=11.f+(-5.f-11.f)*sm(14,30,s.time)-1.5f*sm(30,44,s.time);
        else if(s.daylight>0) e=-6.5f+36.5f*std::pow(std::clamp(s.daylight,0.f,1.f),1.6f);
        float r=e*pi/180.f; sun=simd_normalize(s.act==1 ? V{-.48f*std::cos(r),.865f*std::sin(r),.72f*std::cos(r)} : V{-.92f*std::cos(r),std::sin(r),-.38f*std::cos(r)});
    }
    float e=std::asin(std::clamp(sun.y,-1.f,1.f))*180.f/pi; uint32_t lo=0; float f=0;
    for(int i=0;i<9;++i) if(e>=t.elev[i]) {lo=i; f=std::clamp((e-t.elev[i])/(t.elev[i+1]-t.elev[i]),0.f,1.f);}
    float golden=sm(-4,1,e)*(1.f-sm(10,35,e)); V grade=mixv(V{1,1,1},V{1.13f,.98f,.8f},golden);
    V up=mixv(t.up[lo],t.up[lo+1],f),away=mixv(t.away[lo],t.away[lo+1],f),sw=mixv(t.sunward[lo],t.sunward[lo+1],f);
    float night=override ? 1.f-sm(-.1f,.3f,sun.y) : sm(.68f,.08f,s.daylight);
    return {{sun.x,sun.y,sun.z,0},{up.x,up.y,up.z,0},{away.x,away.y,away.z,0},{sw.x,sw.y,sw.z,0},{grade.x,grade.y,grade.z,0},night,f,e,lo};
}
int run(const char* original,const char* path) {
    Tables t=tables(original); auto device=MTLCreateSystemDefaultDevice(); auto queue=[device newCommandQueue]; NSError* err=nil;
    auto lib=[device newLibraryWithURL:[NSURL fileURLWithPath:[NSString stringWithUTF8String:path]] error:&err];
    auto function=[lib newFunctionWithName:@"filmSourceSkyInputs"]; auto pipeline=function?[device newComputePipelineStateWithFunction:function error:&err]:nil;
    require(device && queue && pipeline,"Metal sky setup failed");
    std::vector<Input> cases;
    for(int i=0;i<7200;++i) { Input s{}; s.time=float(i%500)*.1f; s.daylight=float(i%133)/100.f-.1f; s.act=(i%3==0)?1u:2u;
        s.showFlags=(i%5==0)?65u:0u; s.interFlags=(i%3==1)?1u:0u; float angle=(-80.f+float(i%1601)*.1f)*3.14159265358979323846f/180.f;
        s.overrideDir={.6f*std::cos(angle),std::sin(angle),.8f*std::cos(angle),0};
        if(i%101==1) s.overrideDir={0,0,0,0}; cases.push_back(s); }
    auto input=[device newBufferWithBytes:cases.data() length:cases.size()*sizeof(Input) options:MTLResourceStorageModeShared];
    auto output=[device newBufferWithLength:cases.size()*sizeof(Output) options:MTLResourceStorageModeShared]; require(input && output,"Sky buffers failed");
    auto cmd=[queue commandBuffer]; auto enc=[cmd computeCommandEncoder]; [enc setComputePipelineState:pipeline]; [enc setBuffer:input offset:0 atIndex:0]; [enc setBuffer:output offset:0 atIndex:1];
    [enc dispatchThreads:MTLSizeMake(cases.size(),1,1) threadsPerThreadgroup:MTLSizeMake(64,1,1)]; [enc endEncoding]; [cmd commit]; [cmd waitUntilCompleted];
    require(cmd.status==MTLCommandBufferStatusCompleted,"Sky GPU dispatch failed"); auto actual=(const Output*)output.contents; float maxError=0; size_t overridden=0,dusk=0,boundary=0;
    for(size_t i=0;i<cases.size();++i) {auto x=reference(cases[i],t),y=actual[i];
        V4 xx[]{x.sun,x.up,x.away,x.sunward,x.grade}, yy[]{y.sun,y.up,y.away,y.sunward,y.grade};
        for(int j=0;j<5;++j) for(int c=0;c<3;++c) {float delta=std::abs(xx[j][c]-yy[j][c]); require(std::isfinite(delta) && delta<.0001f,"Sky vector differs"); maxError=std::max(maxError,delta);}
        bool sameKnot=x.knot==y.knot && std::abs(x.fraction-y.fraction)<.0001f;
        // Different transcendental rounding may land on either side of an
        // exact knot; interpolation remains continuous at that boundary.
        bool adjacent=(x.knot+1==y.knot && x.fraction>.9999f && y.fraction<.0001f) ||
                      (y.knot+1==x.knot && y.fraction>.9999f && x.fraction<.0001f);
        if(adjacent) ++boundary;
        if(!(std::abs(x.night-y.night)<.0001f && std::abs(x.elevation-y.elevation)<.0001f && (sameKnot || adjacent))) {
            std::fprintf(stderr,"sky case %zu CPU knot %u fraction %.8f elevation %.8f night %.8f; GPU %u %.8f %.8f %.8f\n",i,x.knot,x.fraction,x.elevation,x.night,y.knot,y.fraction,y.elevation,y.night);
            throw std::runtime_error("Sky knot differs");
        }
        if(cases[i].interFlags&1u) ++overridden;
        if((cases[i].showFlags&65u)==65u && cases[i].act==2u && cases[i].time<45.f && !(cases[i].interFlags&1u)) ++dusk;
    }
    require(overridden>100 && dusk>100,"Sky case coverage insufficient");
    std::printf("PASS %zu original sky input cases against CPU/source tables: %zu override, %zu dusk, %zu equivalent knot boundaries, max vector error %.8f\n",cases.size(),overridden,dusk,boundary,maxError); return 0;
}
int main(int argc,char** argv) { @autoreleasepool {try {if(argc!=3) return 2; return run(argv[1],argv[2]);} catch(const std::exception& e) {std::fprintf(stderr,"FAIL %s\n",e.what()); return 1;} } }
