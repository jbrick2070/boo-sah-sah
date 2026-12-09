#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include "FacadePass.hpp"
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <vector>
namespace boo {void startupReading(const std::filesystem::path&) {} void startupAssetLoaded(const std::filesystem::path&) {}}
#define CHECK(c,m) do{if(!(c)){std::fprintf(stderr,"FAIL: %s\n",m);return 1;}}while(0)
int main(int argc,const char* argv[]) { @autoreleasepool {
 CHECK(argc==4,"usage: verify <shader-build> <fixture-directory> <kit>");const int fixtureKit=std::atoi(argv[3]);CHECK(fixtureKit>=0&&fixtureKit<3,"invalid fixture kit");const float fixtureTime=fixtureKit==0 ? 85.f : fixtureKit==1 ? 250.f : 280.f;std::string error;
 auto catalog=boo::scene::Catalog::load("assets",error);CHECK(catalog,error.c_str());id<MTLDevice> device=MTLCreateSystemDefaultDevice();NSError* why=nil;
 auto dir=[NSURL fileURLWithPath:@(argv[1])];auto lib=[device newLibraryWithURL:[dir URLByAppendingPathComponent:@"raster.metallib"] error:&why];
 auto data=[NSData dataWithContentsOfURL:[dir URLByAppendingPathComponent:@"metal-bindings.json"]];NSDictionary* bindings=[NSJSONSerialization JSONObjectWithData:data options:0 error:&why];
 NSMutableDictionary* bad=[bindings mutableCopy];[bad removeObjectForKey:@"PSMediaFacade"];
 auto rejected=macfilm::facade::Pass::create(device,lib,bad,*catalog,error);CHECK(!rejected && !error.empty(),"Missing facade ABI accepted");
 auto pass=macfilm::facade::Pass::create(device,lib,bindings,*catalog,error);CHECK(pass,error.c_str());
 std::printf("Source facade mounts: %zu Shanghai, %zu Shenzhen, %zu Taipei\n",pass->mountCount(0),pass->mountCount(1),pass->mountCount(2));
 CHECK(pass->mountCount(0)==2 && pass->mountCount(1)==3 && pass->mountCount(2)==2,"Unexpected source mount inventory");
 boo::mac::FilmSceneConstants scene{};std::ifstream input(std::string(argv[2])+"/orchid-scene.bin",std::ios::binary);input.read((char*)&scene,sizeof(scene));CHECK(input && scene.act==fixtureKit && scene.width==320 && scene.height==180,"invalid fixture scene");
 auto make=[&](MTLPixelFormat format){auto d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:320 height:180 mipmapped:NO];d.storageMode=MTLStorageModeShared;d.usage=MTLTextureUsageRenderTarget;return [device newTextureWithDescriptor:d];};
 auto color=make(MTLPixelFormatRGBA16Float),distance=make(MTLPixelFormatR32Float),dof=make(MTLPixelFormatR32Float),depth=make(MTLPixelFormatDepth32Float);
 auto r=[MTLRenderPassDescriptor renderPassDescriptor];r.colorAttachments[0].texture=color;r.colorAttachments[1].texture=distance;r.colorAttachments[7].texture=dof;
 for(int i : {0,1,7}){r.colorAttachments[i].loadAction=MTLLoadActionClear;r.colorAttachments[i].storeAction=MTLStoreActionStore;r.colorAttachments[i].clearColor=MTLClearColorMake(-1,-1,-1,-1);}
 r.depthAttachment.texture=depth;r.depthAttachment.loadAction=MTLLoadActionClear;r.depthAttachment.storeAction=MTLStoreActionStore;r.depthAttachment.clearDepth=1;
 auto queue=[device newCommandQueue];auto command=[queue commandBuffer];auto encoder=[command renderCommandEncoderWithDescriptor:r];size_t packets=0;
 CHECK(pass->encode(encoder,scene,fixtureTime,true,1,packets,error),error.c_str());CHECK(packets==2,"Expected display and bezel");
 [encoder endEncoding];[command commit];[command waitUntilCompleted];CHECK(command.status==MTLCommandBufferStatusCompleted,command.error.localizedDescription.UTF8String);
 std::vector<_Float16> rgba(320*180*4);std::vector<float> got(320*180*3),expected(got.size()),dist(320*180),expectedDist(dist.size());
 [color getBytes:rgba.data() bytesPerRow:320*8 fromRegion:MTLRegionMake2D(0,0,320,180) mipmapLevel:0];[distance getBytes:dist.data() bytesPerRow:320*4 fromRegion:MTLRegionMake2D(0,0,320,180) mipmapLevel:0];
 for(size_t i=0;i<dist.size();++i)for(int c=0;c<3;++c)got[i*3+c]=float(rgba[i*4+c]);
 auto read=[&](const char* name,auto& v){std::ifstream f(std::string(argv[2])+"/"+name,std::ios::binary);f.read((char*)v.data(),v.size()*sizeof(v[0]));return bool(f);};
 CHECK(read("orchid-beauty.rgb32f",expected)&&read("orchid-distance.r32f",expectedDist),"Fixture data unavailable");
 double sum=0;float max=0;size_t changed=0;for(size_t i=0;i<got.size();++i){float x=std::abs(got[i]-expected[i]);sum+=x;max=std::max(max,x);changed+=x>1e-6f;}
 size_t depthMismatch=0;for(size_t i=0;i<dist.size();++i)depthMismatch+=dist[i]!=expectedDist[i];
 std::printf("Fixture comparison: mean %.9g max %.9g changed %zu of %zu channels, distance mismatches %zu\n",sum/got.size(),max,changed,got.size(),depthMismatch);
 CHECK(sum/got.size()<.00001 && max<.005 && depthMismatch==0,"Source fixture mismatch");
 auto test=[&](float t,uint32_t act,uint32_t flags,bool active){auto c=scene;c.act=act;c.interFlags=flags;size_t count=0;auto cmd=[queue commandBuffer];auto enc=[cmd renderCommandEncoderWithDescriptor:r];std::string e;
   bool ok=pass->encode(enc,c,t,true,99,count,e);[enc endEncoding];[cmd commit];[cmd waitUntilCompleted];bool result=ok && (count>0)==active && cmd.status==MTLCommandBufferStatusCompleted;
   if(!result)std::fprintf(stderr,"cue %.3f act %u flags %u expected %d: ok=%d packets=%zu gpu=%ld error=%s\n",t,act,flags,active,ok,count,(long)cmd.status,e.c_str());return result;};
 CHECK(test(82,0,0,true)&&test(89.999,0,0,true)&&test(90,0,0,false)&&test(245,1,0,true)&&test(274.999,1,0,true)&&test(275,1,0,false)&&test(280,2,0,true)&&test(301,2,0,true)&&test(315,2,0,true)&&test(331,2,0,false),"Cue boundaries wrong");
 CHECK(test(250,1,1u<<20,false)&&test(250,1,4,false)&&test(250,1,1u<<8,false),"Unsupported source mode drew facade");
 CHECK(test(250,1,0,true),"Repeated 250s seek failed");
 // A pre-existing near surface must suppress every facade fragment.
 r.depthAttachment.clearDepth=0;auto blockedCommand=[queue commandBuffer];auto blocked=[blockedCommand renderCommandEncoderWithDescriptor:r];size_t blockedPackets=0;
 CHECK(pass->encode(blocked,scene,fixtureTime,true,1,blockedPackets,error),error.c_str());[blocked endEncoding];[blockedCommand commit];[blockedCommand waitUntilCompleted];
 [distance getBytes:dist.data() bytesPerRow:320*4 fromRegion:MTLRegionMake2D(0,0,320,180) mipmapLevel:0];
 CHECK(blockedCommand.status==MTLCommandBufferStatusCompleted && std::all_of(dist.begin(),dist.end(),[](float d){return d==-1;}),"Facade ignored pre-existing near depth");
 auto invalid=scene;invalid.fov=std::numeric_limits<float>::quiet_NaN();auto invalidCommand=[queue commandBuffer];auto invalidEnc=[invalidCommand renderCommandEncoderWithDescriptor:r];size_t invalidPackets=9;
 CHECK(!pass->encode(invalidEnc,invalid,fixtureTime,true,1,invalidPackets,error)&&invalidPackets==0&&!error.empty(),"Nonfinite scene did not fail closed");[invalidEnc endEncoding];[invalidCommand commit];[invalidCommand waitUntilCompleted];
 std::printf("PASS source facade fixture, cue/quality/lamps/AOV gates, occlusion, invalid input and repeated seek\n");return 0;
} }
