#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include "MotionGpu.hpp"
#include "../mac-film-mesh/FilmCamera.hpp"
#include <cmath>
#include <cstdio>
#include <cstring>
#include <limits>
#define CHECK(v,msg) do{if(!(v)){std::fprintf(stderr,"FAIL: %s\n",msg);return 1;}}while(0)
int main(){@autoreleasepool{
 std::string error;auto absent=macfilm::citymotion::GpuScene::create(nil,error);CHECK(!absent&&!error.empty(),"nil Metal device accepted");
 auto device=MTLCreateSystemDefaultDevice();auto scene=macfilm::citymotion::GpuScene::create(device,error);CHECK(scene,error.c_str());
 for(int seconds : {86,250,275,250}){
  boo::FrameContext f{};f.samplePosition=int64_t(seconds)*48000;auto camera=macfilm::filmCamera(f.samplePosition);macfilm::citymotion::Prepared p;
  CHECK(scene->prepare(f,camera,16.f/9,p,error),error.c_str());std::vector<macfilm::citymotion::Packet> reference;
  CHECK(scene->source().evaluate(f,camera,16.f/9,reference,error),error.c_str());CHECK(p.packets.size()==reference.size(),"prepared packet count differs");
  if(!p.packets.empty()){
   CHECK(p.instances&&p.instances.length==p.packets.size()*sizeof(macfilm::originalcity::InstanceData),"instance buffer length mismatch");
   auto values=static_cast<const macfilm::originalcity::InstanceData*>(p.instances.contents);
   for(size_t i=0;i<p.packets.size();++i){const auto& x=p.packets[i];const auto& sub=scene->source().meshes()[x.mesh].submeshes[x.submesh];
    CHECK(!std::memcmp(values[i].world,x.world.data(),sizeof(float)*12)&&values[i].meshId==x.submesh&&values[i].materialSlice==sub.material&&values[i].flags==sub.part,"GPU-bound instance mismatch");
    const auto& mesh=scene->mesh(x.mesh);CHECK(mesh.vertices&&mesh.indices&&mesh.first,"missing immutable GPU geometry");}
  }else CHECK(!p.instances,"empty scene should not allocate instances");
  std::printf("City-motion GPU preparation %ds: %zu source packets\n",seconds,p.packets.size());
 }
 boo::FrameContext bad{};bad.samplePosition=250*48000;bad.motionScale=std::numeric_limits<float>::quiet_NaN();macfilm::citymotion::Prepared p;
 CHECK(!scene->prepare(bad,macfilm::filmCamera(bad.samplePosition),16.f/9,p,error)&&p.packets.empty()&&!p.instances,"invalid frame did not fail atomically");
 std::printf("PASS immutable source mesh buffers, instance ABI, timeline controls and failure fallback\n");return 0;
}}
