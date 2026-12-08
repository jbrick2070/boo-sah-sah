#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <simd/simd.h>
#include "boo/btex.hpp"
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <stdexcept>
#include <vector>
namespace boo { void startupReading(const std::filesystem::path&) {} void startupAssetLoaded(const std::filesystem::path&) {} }
using V=vector_float3; using V4=vector_float4;
struct Input { V4 normal,base,stageTrim,tracedBathGi,skyUp,skyAway,skySunward,skyGrade,sunDirection,controls,ramps; uint32_t material,insideBath,dawnFinale,sunOverride,tracedBath,alternatePalette,padding[2]; };
struct Output { V4 irradiance,response,diffuse,f0; };
static_assert(sizeof(Input)==208 && sizeof(Output)==64);
void require(bool ok,const char* message) { if(!ok) throw std::runtime_error(message); }
float smooth(float a,float b,float x) { float t=std::clamp((x-a)/(b-a),0.f,1.f); return t*t*(3-2*t); }
V mixv(V a,V b,float t) { return a+(b-a)*t; }
V rgb(V4 v) { return {v.x,v.y,v.z}; }
V sample(const boo::Btex& b,V n,uint32_t slice) {
    const float pi=3.14159265358979323846f;
    float u=std::atan2(n.x,n.z)/(2*pi)+.5f,v=std::acos(std::clamp(n.y,-1.f,1.f))/pi;
    auto level=[&](uint32_t mip)->V {
        auto& s=b.subresources[slice*b.mipCount+mip]; float x=u*s.width-.5f,y=v*s.height-.5f;
        int ix=int(std::floor(x)),iy=int(std::floor(y)); float fx=x-std::floor(x),fy=y-std::floor(y);
        auto texel=[&](int dx,int dy)->V { int px=((ix+dx)%int(s.width)+int(s.width))%int(s.width),py=std::clamp(iy+dy,0,int(s.height)-1);
            _Float16 c[4]; std::memcpy(c,b.payload.data()+s.byteOffset+size_t(py)*s.rowBytes+size_t(px)*8,8); return {float(c[0]),float(c[1]),float(c[2])}; };
        return mixv(mixv(texel(0,0),texel(1,0),fx),mixv(texel(0,1),texel(1,1),fx),fy);
    };
    return mixv(level(7),level(8),.52f);
}
Output reference(const Input& s,const boo::Btex& b) {
    V n=simd_normalize(rgb(s.normal)); V night=sample(b,n,0),irr;
    if(s.insideBath) {
        V dawn=sample(b,n,2); float hemi=smooth(-.08f,.56f,n.x)*smooth(-.22f,.24f,n.y); dawn*=.11f+(1.15f-.11f)*hemi;
        irr=s.sunOverride ? mixv(night*.14f,dawn,s.ramps.x) : dawn;
        if(s.tracedBath) irr=rgb(s.tracedBathGi)*.90f+irr*.025f;
        else irr=irr*.3f+V{.14f,.11f,.09f}*(.45f+.55f*std::clamp(-n.y*.4f+.6f,0.f,1.f))*s.ramps.y;
    } else if(s.dawnFinale) irr=mixv(night,sample(b,n,2),s.ramps.x);
    else {
        V sun=rgb(s.sunDirection); float inv=1.f/std::sqrt(std::max(sun.x*sun.x+sun.z*sun.z,1e-8f));
        float facing=.5f+.5f*(n.x*sun.x+n.z*sun.z)*inv;
        V wall=mixv(rgb(s.skyAway),rgb(s.skySunward),facing),up=rgb(s.skyUp);
        V from=n.y>=0 ? mixv(wall,up,n.y) : wall*(1.f+n.y);
        irr=(from+up*(.22f*(.5f-.5f*n.y)))*rgb(s.skyGrade)*(1.f-.25f*s.controls.w)+night*(.55f*s.controls.w);
        if(s.alternatePalette) irr=mixv(irr,V{irr.z*1.15f,irr.y*.75f,irr.x*1.25f},.35f);
    }
    float metallic=s.controls.x; V base=rgb(s.base); V f0=mixv(V{.04f,.04f,.04f},base,metallic);
    if(s.material==34) f0=mixv(V{.95f,.955f,.95f},V{.80f,.89f,.86f},std::pow(1.f-s.ramps.z,3.2f));
    float ao=(s.insideBath && s.tracedBath) ? s.controls.y*(.16f+.84f*s.controls.z) : s.controls.y*s.controls.z;
    V response=((V{1,1,1}-f0)*(1.f-metallic)*base+(s.material==20?rgb(s.stageTrim):V{0,0,0}))*ao;
    return {{irr.x,irr.y,irr.z,0},{response.x,response.y,response.z,0},{(response*irr).x,(response*irr).y,(response*irr).z,0},{f0.x,f0.y,f0.z,0}};
}
int run(const char* asset,const char* libraryPath) {
    boo::Btex b; std::string why; require(boo::loadBtex(asset,b,&why) && b.dxgiFormat==10 && b.arraySize>=3 && b.mipCount>=9,"Original HDR environment unavailable");
    auto device=MTLCreateSystemDefaultDevice(); auto queue=[device newCommandQueue]; NSError* error=nil;
    auto library=[device newLibraryWithURL:[NSURL fileURLWithPath:[NSString stringWithUTF8String:libraryPath]] error:&error];
    auto fn=[library newFunctionWithName:@"filmDiffuseIblTerms"]; auto pipe=fn?[device newComputePipelineStateWithFunction:fn error:&error]:nil;
    require(device && queue && pipe,"Metal setup unavailable");
    MTLTextureDescriptor* d=[MTLTextureDescriptor new]; d.textureType=MTLTextureType2DArray; d.pixelFormat=MTLPixelFormatRGBA16Float;
    d.width=b.width; d.height=b.height; d.arrayLength=b.arraySize; d.mipmapLevelCount=b.mipCount; d.storageMode=MTLStorageModeShared; d.usage=MTLTextureUsageShaderRead;
    id<MTLTexture> env=[device newTextureWithDescriptor:d]; require(env,"HDR texture allocation failed");
    for(uint32_t slice=0;slice<b.arraySize;++slice) for(uint32_t mip=0;mip<b.mipCount;++mip) { const auto& sub=b.subresources[slice*b.mipCount+mip];
        [env replaceRegion:MTLRegionMake2D(0,0,sub.width,sub.height) mipmapLevel:mip slice:slice withBytes:b.payload.data()+sub.byteOffset bytesPerRow:sub.rowBytes bytesPerImage:sub.byteSize]; }
    MTLSamplerDescriptor* sd=[MTLSamplerDescriptor new]; sd.minFilter=MTLSamplerMinMagFilterLinear; sd.magFilter=MTLSamplerMinMagFilterLinear;
    sd.mipFilter=MTLSamplerMipFilterLinear; sd.sAddressMode=MTLSamplerAddressModeRepeat; sd.tAddressMode=MTLSamplerAddressModeClampToEdge; auto sampler=[device newSamplerStateWithDescriptor:sd];
    std::vector<Input> cases; constexpr int count=4096;
    for(int i=0;i<count;++i) {
        float a=float(i)*.179f, y=-.99f+1.98f*float(i%157)/156.f, r=std::sqrt(1.f-y*y),v=float(i%101)/100.f;
        Input s{}; s.normal={r*std::sin(a),y,r*std::cos(a),0}; s.base={.15f+.7f*v,.3f,.75f-.5f*v,0};
        s.stageTrim={.11f,.08f,.16f,0}; s.tracedBathGi={.3f,.45f,.6f,0}; s.skyUp={.2f,.3f,.45f,0};
        s.skyAway={.08f,.12f,.17f,0}; s.skySunward={.35f,.21f,.1f,0}; s.skyGrade={1.1f,.9f,.8f,0}; s.sunDirection={.7f,.3f,-.4f,0};
        s.controls={float(i%5)*.24f,.3f+.7f*v,.2f+.8f*v,v}; s.ramps={v,1.f-v,v,0};
        s.material=i%7==0?20u:(i%13==0?34u:1u); s.insideBath=(i%4==0); s.dawnFinale=(i%4==1);
        s.sunOverride=(i/4)%2; s.tracedBath=(i/8)%2; s.alternatePalette=(i/16)%2; cases.push_back(s);
    }
    auto input=[device newBufferWithBytes:cases.data() length:cases.size()*sizeof(Input) options:MTLResourceStorageModeShared];
    auto output=[device newBufferWithLength:cases.size()*sizeof(Output) options:MTLResourceStorageModeShared];
    require(input && output && sampler,"Metal input unavailable");
    auto cmd=[queue commandBuffer]; auto encoder=[cmd computeCommandEncoder]; [encoder setComputePipelineState:pipe];
    [encoder setBuffer:input offset:0 atIndex:0]; [encoder setBuffer:output offset:0 atIndex:1]; [encoder setTexture:env atIndex:0]; [encoder setSamplerState:sampler atIndex:0];
    [encoder dispatchThreads:MTLSizeMake(cases.size(),1,1) threadsPerThreadgroup:MTLSizeMake(64,1,1)]; [encoder endEncoding]; [cmd commit]; [cmd waitUntilCompleted];
    require(cmd.status==MTLCommandBufferStatusCompleted,"GPU dispatch failed"); auto actual=(const Output*)output.contents;
    float maxError=0; double sq=0; for(size_t i=0;i<cases.size();++i) { Output expected=reference(cases[i],b);
        V4 e[]{expected.irradiance,expected.response,expected.diffuse,expected.f0};
        V4 a[]{actual[i].irradiance,actual[i].response,actual[i].diffuse,actual[i].f0}; for(int term=0;term<4;++term) for(int c=0;c<3;++c) {
            float delta=std::abs(e[term][c]-a[term][c]); require(std::isfinite(delta) && delta<.003f,"GPU differs from scalar reference");
            maxError=std::max(maxError,delta); sq+=double(delta)*delta;
        }
    }
    std::printf("PASS %zu source diffuse IBL fixtures across outdoor, dawn and bathroom, original HDR texture: max error %.8f, RMS %.8f; evaluated material/sky inputs supplied\n",cases.size(),maxError,std::sqrt(sq/(cases.size()*12)));
    return 0;
}
int main(int argc,char** argv) { @autoreleasepool { try { if(argc!=3) return 2; return run(argv[1],argv[2]); } catch(const std::exception& e) {std::fprintf(stderr,"FAIL %s\n",e.what()); return 1;} } }
