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
struct SkyInput { V4 overrideDir; float time,daylight; uint32_t act,showFlags,interFlags,padding[3]; };
struct SurfaceInput { V4 geometric,tangent,normalSample,base,orm; float distance; uint32_t material,front,aircraft,district,city,padding[2]; };
struct SkyFinishInput { V4 base,orm; uint32_t part,material,padding[2]; };
struct StreetInput { V4 base,orm; float localY; uint32_t part,material,seed; };
static_assert(sizeof(Input)==208 && sizeof(Output)==64);
static_assert(sizeof(SkyInput)==48 && sizeof(SurfaceInput)==112 && sizeof(SkyFinishInput)==48 && sizeof(StreetInput)==48);
void require(bool ok,const char* message) { if(!ok) throw std::runtime_error(message); }
float smooth(float a,float b,float x) { float t=std::clamp((x-a)/(b-a),0.f,1.f); return t*t*(3-2*t); }
V mixv(V a,V b,float t) { return a+(b-a)*t; }
V rgb(V4 v) { return {v.x,v.y,v.z}; }
float streetHash(uint32_t seed) {
    auto frac=[](float x){return x-std::floor(x);};
    float x=float(seed&4095u)*.137f,y=7.31f,a=frac(x*.1031f),b=frac(y*.1030f),c=frac(x*.0973f);
    float d=a*(b+33.33f)+b*(c+33.33f)+c*(a+33.33f); a+=d;b+=d;c+=d;return frac((a+b)*c);
}
// Independent interpolation for four between-knot sun elevations, using the
// source table values. The broader table/branch test lives in verify_sky.mm.
void expectedSky(Input& s,int index) {
    static const float angles[]{-5.5f,-3.75f,.8f,8.f};
    static const float lo[]{-6.5f,-4.5f,0.f,5.f},hi[]{-4.5f,-3.f,2.f,11.f};
    static const V up0[]{{.0582f,.08392f,.1746f},{.08222f,.1077f,.2147f},{.1414f,.1715f,.2389f},{.1197f,.1929f,.299f}};
    static const V up1[]{{.08222f,.1077f,.2147f},{.1125f,.1319f,.2317f},{.1311f,.1864f,.261f},{.1174f,.2017f,.357f}};
    static const V away0[]{{.004371f,.009079f,.02563f},{.01233f,.01698f,.03758f},{.06257f,.06074f,.06753f},{.06111f,.08592f,.1041f}};
    static const V away1[]{{.01233f,.01698f,.03758f},{.02692f,.02876f,.04969f},{.06488f,.07691f,.0825f},{.0587f,.09107f,.1307f}};
    static const V sun0[]{{.1307f,.1202f,.1392f},{.0973f,.09112f,.1161f},{.1026f,.08931f,.08682f},{.0989f,.1151f,.1202f}};
    static const V sun1[]{{.0973f,.09112f,.1161f},{.09068f,.08407f,.102f},{.1039f,.1034f,.09632f},{.09427f,.1245f,.1568f}};
    float e=angles[index],f=(e-lo[index])/(hi[index]-lo[index]),r=e*3.14159265358979323846f/180.f;
    V sun={.6f*std::cos(r),std::sin(r),.8f*std::cos(r)};
    float golden=smooth(-4,1,e)*(1.f-smooth(10,35,e));
    V up=mixv(up0[index],up1[index],f),away=mixv(away0[index],away1[index],f),toward=mixv(sun0[index],sun1[index],f);
    V grade=mixv(V{1,1,1},V{1.13f,.98f,.8f},golden);
    s.skyUp={up.x,up.y,up.z,0}; s.skyAway={away.x,away.y,away.z,0}; s.skySunward={toward.x,toward.y,toward.z,0};
    s.skyGrade={grade.x,grade.y,grade.z,0}; s.sunDirection={sun.x,sun.y,sun.z,0}; s.controls.w=1.f-smooth(-.1f,.3f,sun.y);
    s.sunOverride=1; s.ramps.x=smooth(-.1f,.3f,sun.y); s.ramps.y=s.ramps.x;
}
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
    std::vector<Input> cases; std::vector<SkyInput> skies; std::vector<SurfaceInput> surfaces; std::vector<SkyFinishInput> finishes; std::vector<StreetInput> streets; constexpr int count=4096;
    for(int i=0;i<count;++i) {
        float a=float(i)*.179f, y=-.99f+1.98f*float(i%157)/156.f, r=std::sqrt(1.f-y*y),v=float(i%101)/100.f;
        Input s{}; s.normal={r*std::sin(a),y,r*std::cos(a),0}; s.base={.15f+.7f*v,.3f,.75f-.5f*v,0};
        s.stageTrim={.11f,.08f,.16f,0}; s.tracedBathGi={.3f,.45f,.6f,0}; s.skyUp={.2f,.3f,.45f,0};
        s.skyAway={.08f,.12f,.17f,0}; s.skySunward={.35f,.21f,.1f,0}; s.skyGrade={1.1f,.9f,.8f,0}; s.sunDirection={.7f,.3f,-.4f,0};
        s.controls={float(i%5)*.24f,.3f+.7f*v,.2f+.8f*v,v}; s.ramps={v,1.f-v,v,0};
        static const uint32_t parts[]{210,0,191,172,86,160,88,185,63,63,63,65};
        static const uint32_t materials[]{20,34,33,26,11,37,12,18,10,10,16,38};
        s.material=materials[i%12]; s.insideBath=(i%4==0); s.dawnFinale=(i%4==1);
        s.sunOverride=(i/4)%2; s.tracedBath=(i/8)%2; s.alternatePalette=(i/16)%2; cases.push_back(s);
        static const float angles[]{-5.5f,-3.75f,.8f,8.f}; float angle=angles[i%4]*3.14159265358979323846f/180.f;
        SkyInput sky{}; sky.overrideDir={.6f*std::cos(angle),std::sin(angle),.8f*std::cos(angle),0}; sky.interFlags=1; skies.push_back(sky);
        SurfaceInput surface{}; surface.geometric={0,0,1,0}; surface.tangent={1,0,0,1}; surface.front=1; surface.material=s.material;
        surface.normalSample={.3f+.4f*v,.7f-.4f*v,0,0}; surface.base=s.base; surface.orm={s.controls.y,.5f,s.controls.x,0}; surfaces.push_back(surface);
        SkyFinishInput finish{}; finish.part=parts[i%12]; finish.material=s.material; finishes.push_back(finish);
        StreetInput street{}; street.part=finish.part; street.material=s.material; street.localY=i%12==8?.2f:.7f; street.seed=(i/12)%4096; streets.push_back(street);
    }
    auto input=[device newBufferWithBytes:cases.data() length:cases.size()*sizeof(Input) options:MTLResourceStorageModeShared];
    auto skyBuffer=[device newBufferWithBytes:skies.data() length:skies.size()*sizeof(SkyInput) options:MTLResourceStorageModeShared];
    auto surfaceBuffer=[device newBufferWithBytes:surfaces.data() length:surfaces.size()*sizeof(SurfaceInput) options:MTLResourceStorageModeShared];
    auto finishBuffer=[device newBufferWithBytes:finishes.data() length:finishes.size()*sizeof(SkyFinishInput) options:MTLResourceStorageModeShared];
    auto streetBuffer=[device newBufferWithBytes:streets.data() length:streets.size()*sizeof(StreetInput) options:MTLResourceStorageModeShared];
    auto output=[device newBufferWithLength:cases.size()*sizeof(Output) options:MTLResourceStorageModeShared];
    auto skyFn=[library newFunctionWithName:@"filmAttachSourceSky"]; auto skyPipeline=skyFn?[device newComputePipelineStateWithFunction:skyFn error:&error]:nil;
    auto surfaceFn=[library newFunctionWithName:@"filmAttachSourceSurface"]; auto surfacePipeline=surfaceFn?[device newComputePipelineStateWithFunction:surfaceFn error:&error]:nil;
    require(input && skyBuffer && surfaceBuffer && finishBuffer && streetBuffer && output && sampler && skyPipeline && surfacePipeline,"Metal input unavailable");
    auto cmd=[queue commandBuffer]; auto skyEncoder=[cmd computeCommandEncoder]; [skyEncoder setComputePipelineState:skyPipeline];
    [skyEncoder setBuffer:input offset:0 atIndex:0]; [skyEncoder setBuffer:skyBuffer offset:0 atIndex:1];
    [skyEncoder dispatchThreads:MTLSizeMake(cases.size(),1,1) threadsPerThreadgroup:MTLSizeMake(64,1,1)]; [skyEncoder endEncoding];
    auto surfaceEncoder=[cmd computeCommandEncoder]; [surfaceEncoder setComputePipelineState:surfacePipeline];
    [surfaceEncoder setBuffer:input offset:0 atIndex:0]; [surfaceEncoder setBuffer:surfaceBuffer offset:0 atIndex:1];
    [surfaceEncoder setBuffer:finishBuffer offset:0 atIndex:2];
    [surfaceEncoder setBuffer:streetBuffer offset:0 atIndex:3];
    [surfaceEncoder dispatchThreads:MTLSizeMake(cases.size(),1,1) threadsPerThreadgroup:MTLSizeMake(64,1,1)]; [surfaceEncoder endEncoding];
    auto encoder=[cmd computeCommandEncoder]; [encoder setComputePipelineState:pipe];
    [encoder setBuffer:input offset:0 atIndex:0]; [encoder setBuffer:output offset:0 atIndex:1]; [encoder setTexture:env atIndex:0]; [encoder setSamplerState:sampler atIndex:0];
    [encoder dispatchThreads:MTLSizeMake(cases.size(),1,1) threadsPerThreadgroup:MTLSizeMake(64,1,1)]; [encoder endEncoding]; [cmd commit]; [cmd waitUntilCompleted];
    require(cmd.status==MTLCommandBufferStatusCompleted,"GPU dispatch failed"); auto actual=(const Output*)output.contents;
    float maxError=0; double sq=0; for(size_t i=0;i<cases.size();++i) { expectedSky(cases[i],int(i%4));
        bool reset=i%12>=2 && i%12<=7; float x=reset?0.f:2.f*surfaces[i].normalSample.x-1.f,y=reset?0.f:2.f*surfaces[i].normalSample.y-1.f;
        switch(i%12) {
            case 2: cases[i].base={.62f,.07f,.035f,0}; cases[i].controls.x=0; break;
            case 3: cases[i].base={.54f,.27f,.10f,0}; cases[i].controls.x=.56f; break;
            case 4: cases[i].base={.60f*.63f,.72f*.63f,.72f*.63f,0}; cases[i].controls.x=.28f; break;
            case 5: cases[i].base={.048f,.040f,.037f,0}; cases[i].controls.x=0; break;
            case 6: cases[i].base={.54f,.40f,.21f,0}; cases[i].controls.x=.45f; break;
            case 7: cases[i].base={.06f,.11f,.14f,0}; cases[i].controls.x=0; break;
            case 8: case 11: {float h=streetHash(streets[i].seed),scale=.8f+.4f*h;
                cases[i].base={.15f*scale,.115f*scale,.085f*scale,0}; cases[i].controls.x=0; cases[i].controls.y=1; break;}
            case 9: {float h=streetHash(streets[i].seed),t=h*h,scale=.70f+.40f*((.7f-.3f)/.7f);
                cases[i].base.x*=mixv(V{.66f,.84f,.60f},V{1.12f,1.04f,.70f},t).x*scale;
                cases[i].base.y*=mixv(V{.66f,.84f,.60f},V{1.12f,1.04f,.70f},t).y*scale;
                cases[i].base.z*=mixv(V{.66f,.84f,.60f},V{1.12f,1.04f,.70f},t).z*scale; break;}
            case 10: cases[i].base={.085f,.09f,.10f,0}; cases[i].controls.x=.8f; cases[i].controls.y=1; break;
        }
        if(reset) cases[i].controls.y=1;
        if(cases[i].material==34u) {x*=.03f; y*=.03f;}
        V normal=simd_normalize(V{x,y,std::sqrt(std::clamp(1.f-x*x-y*y,0.f,1.f))});
        cases[i].normal={normal.x,normal.y,normal.z,0}; Output expected=reference(cases[i],b);
        V4 e[]{expected.irradiance,expected.response,expected.diffuse,expected.f0};
        V4 a[]{actual[i].irradiance,actual[i].response,actual[i].diffuse,actual[i].f0}; for(int term=0;term<4;++term) for(int c=0;c<3;++c) {
            float delta=std::abs(e[term][c]-a[term][c]); require(std::isfinite(delta) && delta<.003f,"GPU differs from scalar reference");
            maxError=std::max(maxError,delta); sq+=double(delta)*delta;
        }
    }
    std::printf("PASS %zu coupled source-sky/street-finish/sky-finish/surface/diffuse IBL fixtures across outdoor, dawn and bathroom, original HDR texture: max error %.8f, RMS %.8f; sampled material inputs supplied\n",cases.size(),maxError,std::sqrt(sq/(cases.size()*12)));
    return 0;
}
int main(int argc,char** argv) { @autoreleasepool { try { if(argc!=3) return 2; return run(argv[1],argv[2]); } catch(const std::exception& e) {std::fprintf(stderr,"FAIL %s\n",e.what()); return 1;} } }
