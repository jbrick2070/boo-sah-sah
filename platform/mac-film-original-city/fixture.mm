// Isolated generated-city shader fixture. Texture formats follow shader-batch/mesh-fixture.mm.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include "../mac-film-scene-constants/MetalDraw.hpp"
#include <simd/simd.h>
#include "CityPacking.hpp"
#include "boo/btex.hpp"
#include "boo/last_light.hpp"
#include "../mac-film-mesh/FilmCamera.hpp"
#include "../mac-film-mesh/TaipeiScene.hpp"
#include <algorithm>
#include <array>
#include <filesystem>
#include <fstream>
#include <stdexcept>
#include <vector>
namespace fs=std::filesystem;
using Float3=simd_float3;
void need(bool ok,const char* why) {if(!ok) throw std::runtime_error(why ? why : "Metal operation failed");}
struct Mapspec {
    const char *file;
    NSString *name;
    uint32_t dxgi;
    MTLPixelFormat fmt;
    MTLTextureType type;
};
id<MTLTexture> mapTexture(id<MTLDevice> dev, const fs::path &assets, const Mapspec &s) {
    boo::Btex b;
    std::string why;
    if (!boo::loadBtex(assets / "textures" / s.file, b, &why))
        throw std::runtime_error(why);
    need(b.dxgiFormat == s.dxgi, "Unexpected source texture format");
    auto t = [MTLTextureDescriptor new];
    t.width = b.width;
    t.height = b.height;
    t.mipmapLevelCount = b.mipCount;
    t.pixelFormat = s.fmt;
    t.textureType = s.type;
    t.arrayLength = s.type == MTLTextureTypeCubeArray ? b.arraySize / 6 : b.arraySize;
    t.storageMode = MTLStorageModeShared;
    t.usage = MTLTextureUsageShaderRead;
    auto out = [dev newTextureWithDescriptor:t];
    need(out, "BTEX GPU allocation failed");
    for (unsigned n = 0; n < b.arraySize; n++)
        for (unsigned m = 0; m < b.mipCount; m++) {
            auto &sub = b.subresources[n * b.mipCount + m];
            [out replaceRegion:MTLRegionMake2D(0, 0, sub.width, sub.height)
                   mipmapLevel:m
                         slice:n
                     withBytes:b.payload.data() + sub.byteOffset
                   bytesPerRow:sub.rowBytes
                 bytesPerImage:sub.byteSize];
        }
    return out;
}

struct Scene {
    float eye[3],fov,right[3],aspect,up[3],time,forward[3],reveal;
    uint32_t width,height,act,canonical; float day,pulse; uint32_t show;
    float moodAccent,moodBloom,moodLight,moodCut; uint32_t audio;
    float sun[3],sunScale; uint32_t accum,flags; float jitter[2],lamp[4];
};
using Draw = boo::mac::MetalDraw;
static_assert(sizeof(Scene)==160 && sizeof(boo::BmeshVertex)==64);
static Float3 xyz(const float* p) {return {p[0],p[1],p[2]};}
static void put(float* p,Float3 v) {for(int i=0;i<3;++i)p[i]=v[i];}
template<class T> static void save(const fs::path& path,const T* p,size_t n) {std::ofstream out(path,std::ios::binary);out.write((const char*)p,n*sizeof(T));need(bool(out),"Could not save fixture");}
int main(int argc,char** argv) { @autoreleasepool { try {
    need(argc==5,"fixture <assets> <shader-dir> <output-dir> <seconds>");
    fs::path assets=argv[1],shader=argv[2],output=argv[3]; fs::create_directories(output);
    const float seconds=std::stof(argv[4]);
    auto device=MTLCreateSystemDefaultDevice(); auto queue=[device newCommandQueue]; need(device && queue,"No Metal device"); NSError* error=nil;
    auto lib=[device newLibraryWithURL:[NSURL fileURLWithPath:@((shader/"raster.metallib").c_str())] error:&error]; need(lib,error.localizedDescription.UTF8String);
    NSData* json=[NSData dataWithContentsOfFile:@((shader/"metal-bindings.json").c_str())];
    NSDictionary* bindings=[NSJSONSerialization JSONObjectWithData:json options:0 error:&error];
    auto slot=[&](NSString* stage,NSString* name,NSString* kind)->NSUInteger { NSArray* r=bindings[stage][name]; need(r.count==2 && [r[0] isEqual:kind],"Missing shader binding");return [r[1] unsignedIntegerValue];};
    auto pd=[MTLRenderPipelineDescriptor new]; pd.vertexFunction=[lib newFunctionWithName:@"VSMain"]; pd.fragmentFunction=[lib newFunctionWithName:@"PSMain"];
    pd.colorAttachments[0].pixelFormat=MTLPixelFormatRGBA16Float; pd.colorAttachments[1].pixelFormat=MTLPixelFormatR32Float; pd.colorAttachments[7].pixelFormat=MTLPixelFormatR32Float; pd.depthAttachmentPixelFormat=MTLPixelFormatDepth32Float;
    auto pipeline=[device newRenderPipelineStateWithDescriptor:pd error:&error];need(pipeline,error.localizedDescription.UTF8String);
    auto dd=[MTLDepthStencilDescriptor new];dd.depthCompareFunction=MTLCompareFunctionLessEqual;dd.depthWriteEnabled=YES;auto depthState=[device newDepthStencilStateWithDescriptor:dd];
    std::string why;auto catalog=boo::scene::Catalog::load(assets,why);need(catalog.has_value(),why.c_str());
    boo::FrameContext frame{};frame.samplePosition=int64_t(seconds*48000);frame.motionScale=1;
    auto camera=macfilm::filmCamera(frame.samplePosition);boo::scene::Evaluation eval;
    bool ok=boo::scene::evaluate(*catalog,frame,camera,eval,why);need(ok,why.c_str());
    macfilm::originalcity::Packed packed;ok=macfilm::originalcity::pack(*catalog,eval,packed,why);need(ok,why.c_str());
    need(packed.instances.size()>10 && !packed.batches.empty() && packed.batches.size()<packed.instances.size(),"No meaningful city batch selected");
    Scene scene{};scene.fov=camera.fovYRadians;scene.aspect=320.f/180.f;scene.time=seconds;scene.width=320;scene.height=180;scene.act=eval.activeKit;scene.reveal=camera.revealOpen01;scene.pulse=camera.emissivePulse;
    scene.show=1u|(std::min(camera.shotIndex,7u)<<2u);if(seconds<45 || (seconds>=245&&seconds<275) || boo::isCrownOrbitWindow(boo::ShowVisualMode::FullFilm360s,seconds))scene.show|=64u;
    if(seconds>=150 && seconds<195)scene.show|=32u;
    scene.moodAccent=seconds>=245&&seconds<275 ? .5f : frame.moodPaletteAccent;scene.moodBloom=seconds>=245&&seconds<275 ? .35f : frame.moodBloomStrength;scene.moodLight=seconds>=245&&seconds<275 ? .35f : frame.moodIntensity;
    if(seconds<boo::kLastLightEnd)scene.day=boo::lastLightDaylight(seconds);
    float q=std::clamp((seconds-335.5f)/12.5f,0.f,1.f);if(seconds>=335.5f)scene.day=.84f*q*q*q*(q*(q*6-15)+10);
    auto f=simd_normalize(xyz(camera.target)-xyz(camera.eye)),r=simd_normalize(simd_cross(xyz(camera.up),f)),u=simd_cross(f,r);
    put(scene.eye,xyz(camera.eye));put(scene.forward,f);put(scene.right,r);put(scene.up,u);
    auto kit=macfilm::taipeiPlacement(seconds);std::array<float,4> kitData{kit.x,kit.y,kit.z,.08f/kit.scale};
    auto mk=[&](const void* b,NSUInteger n){auto x=[device newBufferWithBytes:b length:n options:MTLResourceStorageModeShared];need(x,"City buffer allocation failed");return x;};
    auto verts=mk(packed.vertices.data(),packed.vertices.size()*sizeof(boo::BmeshVertex));auto indices=mk(packed.indices.data(),packed.indices.size()*4);
    auto instances=mk(packed.instances.data(),packed.instances.size()*sizeof(macfilm::originalcity::InstanceData));auto first=mk(packed.firstIndices.data(),packed.firstIndices.size()*4);
    uint32_t zero[64]{};auto dummy=mk(zero,sizeof(zero)),counter=mk(zero,sizeof(zero));
    NSDictionary* vb=@{@"vertices":verts,@"indices":indices,@"sceneInstances":instances,@"meshFirstIndices":first};
    NSDictionary* fb=@{@"verified":counter,@"gCityLights":dummy,@"gCityLightCells":dummy};
    Mapspec specs[]={
        {"pbr_albedo_alpha.btex",@"gAlbedoAlphaTex",99,MTLPixelFormatBC7_RGBAUnorm_sRGB,MTLTextureType2DArray},
        {"pbr_normal.btex",@"gNormalTex",83,MTLPixelFormatBC5_RGUnorm,MTLTextureType2DArray},
        {"pbr_ormt.btex",@"gOrmtTex",98,MTLPixelFormatBC7_RGBAUnorm,MTLTextureType2DArray},
        {"pbr_ibl_env.btex",@"gEnvHdrTex",10,MTLPixelFormatRGBA16Float,MTLTextureType2DArray},
        {"city_rooms.btex",@"roomFaces",28,MTLPixelFormatRGBA8Unorm,MTLTextureType2DArray},
        {"ms_ggx_lut.btex",@"gMsGgxLut",35,MTLPixelFormatRG16Unorm,MTLTextureType2D},
        {"local_probes.btex",@"gLocalProbes",26,MTLPixelFormatRG11B10Float,MTLTextureTypeCubeArray}};
    auto textures=[NSMutableDictionary new];for(auto& spec:specs)textures[spec.name]=mapTexture(device,assets,spec);
    auto t=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:1 height:1 mipmapped:NO];t.storageMode=MTLStorageModeShared;t.usage=MTLTextureUsageShaderRead;auto tensor=[device newTextureWithDescriptor:t];[tensor replaceRegion:MTLRegionMake2D(0,0,1,1) mipmapLevel:0 withBytes:zero bytesPerRow:4];textures[@"tensorField"]=tensor;
    auto samplers=[NSMutableDictionary new];for(NSString* key in @[@"linearClamp",@"anisoWrap",@"equirectSampler",@"linearWrap"]) {auto sd=[MTLSamplerDescriptor new];sd.minFilter=sd.magFilter=MTLSamplerMinMagFilterLinear;sd.mipFilter=MTLSamplerMipFilterLinear;sd.sAddressMode=[key isEqual:@"linearClamp"]?MTLSamplerAddressModeClampToEdge:MTLSamplerAddressModeRepeat;sd.tAddressMode=([key isEqual:@"linearClamp"]||[key isEqual:@"equirectSampler"])?MTLSamplerAddressModeClampToEdge:MTLSamplerAddressModeRepeat;sd.maxAnisotropy=[key isEqual:@"anisoWrap"]?16:1;samplers[key]=[device newSamplerStateWithDescriptor:sd];}
    struct Result {std::vector<float> rgb,dist;};
    auto render=[&](bool batched) {
        id<MTLTexture> target[3];int slots[]{0,1,7};auto pass=[MTLRenderPassDescriptor renderPassDescriptor];
        for(int i=0;i<3;++i) {auto td=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:i ? MTLPixelFormatR32Float:MTLPixelFormatRGBA16Float width:320 height:180 mipmapped:NO];td.storageMode=MTLStorageModeShared;td.usage=MTLTextureUsageRenderTarget;target[i]=[device newTextureWithDescriptor:td];auto a=pass.colorAttachments[slots[i]];a.texture=target[i];a.loadAction=MTLLoadActionClear;a.storeAction=MTLStoreActionStore;a.clearColor=MTLClearColorMake(-1,-1,-1,-1);}
        auto td=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float width:320 height:180 mipmapped:NO];td.storageMode=MTLStorageModePrivate;td.usage=MTLTextureUsageRenderTarget;pass.depthAttachment.texture=[device newTextureWithDescriptor:td];pass.depthAttachment.loadAction=MTLLoadActionClear;pass.depthAttachment.clearDepth=1;
        auto cmd=[queue commandBuffer];auto enc=[cmd renderCommandEncoderWithDescriptor:pass];[enc setRenderPipelineState:pipeline];[enc setDepthStencilState:depthState];[enc setCullMode:MTLCullModeNone];[enc setFrontFacingWinding:MTLWindingClockwise];
        [enc setVertexBytes:&scene length:sizeof(scene) atIndex:slot(@"VSMain",@"Scene",@"buffer")];[enc setFragmentBytes:&scene length:sizeof(scene) atIndex:slot(@"PSMain",@"Scene",@"buffer")];
        for(NSString* n in vb)[enc setVertexBuffer:vb[n] offset:0 atIndex:slot(@"VSMain",n,@"buffer")];
        for(NSString* n in fb)if(bindings[@"PSMain"][n])[enc setFragmentBuffer:fb[n] offset:0 atIndex:slot(@"PSMain",n,@"buffer")];
        for(NSString* n in textures)if(bindings[@"PSMain"][n])[enc setFragmentTexture:textures[n] atIndex:slot(@"PSMain",n,@"texture")];
        for(NSString* n in samplers)if(bindings[@"PSMain"][n])[enc setFragmentSamplerState:samplers[n] atIndex:slot(@"PSMain",n,@"sampler")];
        auto draw=[&](uint32_t firstIndex,uint32_t count,uint32_t vertices){Draw d{{kitData[0],kitData[1],kitData[2],kitData[3]},firstIndex};[enc setVertexBytes:&d length:sizeof(d) atIndex:slot(@"VSMain",@"Draw",@"buffer")];[enc setFragmentBytes:&d length:sizeof(d) atIndex:slot(@"PSMain",@"Draw",@"buffer")];[enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:vertices instanceCount:count];};
        if(batched)for(auto& b:packed.batches)draw(b.first,b.count,b.vertexCount);else for(uint32_t i=0;i<packed.counts.size();++i)draw(i,1,packed.counts[i]);
        [enc endEncoding];[cmd commit];[cmd waitUntilCompleted];need(cmd.status==MTLCommandBufferStatusCompleted,cmd.error.localizedDescription.UTF8String);
        Result z;z.dist.resize(320*180);z.rgb.resize(320*180*3);std::vector<float> dof(320*180);std::vector<_Float16> rgba(320*180*4);auto region=MTLRegionMake2D(0,0,320,180);
        [target[0] getBytes:rgba.data() bytesPerRow:320*8 fromRegion:region mipmapLevel:0];[target[1] getBytes:z.dist.data() bytesPerRow:320*4 fromRegion:region mipmapLevel:0];[target[2] getBytes:dof.data() bytesPerRow:320*4 fromRegion:region mipmapLevel:0];
        size_t covered=0;for(size_t i=0;i<z.dist.size();++i){need(z.dist[i]==dof[i],"City distance targets differ");covered+=z.dist[i]>0;for(int j=0;j<3;++j){z.rgb[3*i+j]=float(rgba[4*i+j]);need(std::isfinite(z.rgb[3*i+j]),"Nonfinite city pixel");}}
        need(covered>500,"City camera produced too little coverage");return z;
    };
    auto batched=render(true),unbatched=render(false);need(batched.dist==unbatched.dist && batched.rgb==unbatched.rgb,"Batched and individual Metal results differ");
    save(output/"orchid-vertices.bin",packed.vertices.data(),packed.vertices.size());save(output/"orchid-indices.bin",packed.indices.data(),packed.indices.size());save(output/"orchid-offsets.bin",packed.firstIndices.data(),packed.firstIndices.size());save(output/"orchid-counts.bin",packed.counts.data(),packed.counts.size());save(output/"orchid-instances.bin",packed.instances.data(),packed.instances.size());save(output/"orchid-scene.bin",&scene,1);save(output/"city-kit.bin",kitData.data(),kitData.size());save(output/"orchid-beauty.rgb32f",batched.rgb.data(),batched.rgb.size());save(output/"orchid-distance.r32f",batched.dist.data(),batched.dist.size());
    printf("City %.1fs kit %u: %zu opaque instances, %zu batches, %zu vertices, %zu indices, glass/cutout/ray skipped %u/%u/%u; batched equals individual Metal draw\n",seconds,eval.activeKit,packed.instances.size(),packed.batches.size(),packed.vertices.size(),packed.indices.size(),packed.skippedGlass,packed.skippedCutout,packed.skippedRay);
    return 0;
} catch(const std::exception& ex) {fprintf(stderr,"City fixture failed: %s\n",ex.what());return 1;} } }
