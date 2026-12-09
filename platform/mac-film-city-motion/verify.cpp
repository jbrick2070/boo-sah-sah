#include "CityMotion.hpp"
#include "../mac-film-mesh/FilmCamera.hpp"
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <limits>
#include <vector>
std::vector<macfilm::citymotion::Packet> reference(const macfilm::citymotion::Scene&,const boo::FrameContext&,const boo::M1CameraState&,uint32_t,uint32_t);
#define CHECK(v,msg) do{if(!(v)){std::fprintf(stderr,"FAIL: %s\n",msg);return 1;}}while(0)
int main(){using namespace macfilm::citymotion;Scene scene;std::string error;CHECK(Scene::create(scene,error),error.c_str());
 size_t compared=0,shanghaiVisible=0,shenzhenPackets=0,traffic=0;
 for(float seconds : {0.f,81.99f,82.f,86.f,89.99f,90.f,244.99f,245.f,250.f,274.99f,275.f,295.f,301.f,350.f})
  for(float motion : {0.f,.3f,1.f})for(bool reduced : {false,true})for(auto quality : {boo::QualityPresetId::Balanced,boo::QualityPresetId::Lite})for(int cameraMode=0;cameraMode<2;++cameraMode){
   boo::FrameContext f{};f.samplePosition=int64_t(double(seconds)*48000);f.motionScale=motion;f.reducedFlash=reduced;f.qualityPreset=quality;auto c=macfilm::filmCamera(f.samplePosition);
   if(cameraMode){c.eye[0]=-11.5f;c.eye[1]=2;c.eye[2]=40;c.target[0]=-11.5f;c.target[1]=0;c.target[2]=57;c.up[0]=0;c.up[1]=1;c.up[2]=0;c.fovYRadians=.9f;}
   std::vector<Packet> actual;CHECK(scene.evaluate(f,c,16.f/9,actual,error),error.c_str());auto expected=reference(scene,f,c,640,360);
   CHECK(actual.size()==expected.size(),"packet count differs from extracted Windows block");
   for(size_t i=0;i<actual.size();++i){auto&a=actual[i];auto&b=expected[i];CHECK(a.mesh==b.mesh&&a.submesh==b.submesh&&a.actor==b.actor&&a.rasterOnly==b.rasterOnly&&!std::memcmp(a.world.data(),b.world.data(),sizeof(float)*12),"packet identity, order or transform differs");
    shanghaiVisible+=a.mesh==ShanghaiVessel;shenzhenPackets+=a.mesh==ShenzhenPatrol||a.mesh==PortBuoy||a.mesh==StarboardBuoy;traffic+=a.mesh==Traffic;}
   ++compared;
  }
 CHECK(shanghaiVisible>0&&shenzhenPackets>0&&traffic>0,"missing source category in reference coverage");
 boo::FrameContext f{};auto c=macfilm::filmCamera(250LL*48000);f.samplePosition=250LL*48000;std::vector<Packet> p;
 CHECK(scene.evaluate(f,c,16.f/9,p,error),error.c_str());auto before=p;CHECK(scene.evaluate(f,c,16.f/9,p,error)&&p.size()==before.size(),"repeat failed");
 for(size_t i=0;i<p.size();++i)CHECK(!std::memcmp(p[i].world.data(),before[i].world.data(),sizeof(float)*12),"repeat changed pose");
 f.samplePosition=86LL*48000;CHECK(scene.evaluate(f,macfilm::filmCamera(f.samplePosition),16.f/9,p,error),error.c_str());
 f.samplePosition=250LL*48000;CHECK(scene.evaluate(f,c,16.f/9,p,error)&&p.size()==before.size(),"seek return changed count");
 f.motionScale=std::numeric_limits<float>::quiet_NaN();CHECK(!scene.evaluate(f,c,16.f/9,p,error)&&p.empty(),"invalid input did not fail closed");
 Scene uninitialized;f.motionScale=1;CHECK(!uninitialized.evaluate(f,c,16.f/9,p,error)&&p.empty(),"uninitialized provider did not fail closed");
 auto badCamera=c;std::copy_n(badCamera.eye,3,badCamera.target);CHECK(!scene.evaluate(f,badCamera,16.f/9,p,error)&&p.empty(),"degenerate camera did not fail closed");
 badCamera=c;badCamera.eye[0]=std::numeric_limits<float>::max();badCamera.target[0]=-std::numeric_limits<float>::max();CHECK(!scene.evaluate(f,badCamera,16.f/9,p,error)&&p.empty(),"overflowing camera did not fail closed");
 std::printf("PASS %zu frame/control cases against extracted Windows Phase 3 source; %zu Shanghai vessel, %zu Shenzhen craft/buoy and %zu traffic packets; backward seek and invalid input checked\n",compared,shanghaiVisible,shenzhenPackets,traffic);return 0;
}
