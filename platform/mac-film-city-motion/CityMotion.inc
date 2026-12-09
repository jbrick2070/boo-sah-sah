
#include <algorithm>
#include <cmath>
#include <limits>
#include <stdexcept>
namespace macfilm::citymotion {
namespace {
void compose(const float* a,const float* b,float* o)noexcept{
 for(int r=0;r<3;++r){for(int c=0;c<4;++c)o[4*r+c]=a[4*r]*b[c]+a[4*r+1]*b[4+c]+a[4*r+2]*b[8+c];o[4*r+3]+=a[4*r+3];}
}
bool finiteCamera(const boo::M1CameraState& c) {
 for(float x:c.eye)if(!std::isfinite(x))return false;for(float x:c.target)if(!std::isfinite(x))return false;for(float x:c.up)if(!std::isfinite(x))return false;
 const float fx=c.target[0]-c.eye[0],fy=c.target[1]-c.eye[1],fz=c.target[2]-c.eye[2];
 const float rx=c.up[1]*fz-c.up[2]*fy,ry=c.up[2]*fx-c.up[0]*fz,rz=c.up[0]*fy-c.up[1]*fx;
 const float forwardLength=fx*fx+fy*fy+fz*fz,rightLength=rx*rx+ry*ry+rz*rz;
 return std::isfinite(c.fovYRadians)&&c.fovYRadians>0&&c.fovYRadians<3.142f&&std::isfinite(forwardLength)&&std::isfinite(rightLength)&&forwardLength>1e-10f&&rightLength>1e-10f;
}
}
inline bool Scene::create(Scene& out,std::string& error){
 out=Scene{};error.clear();try{
  Scene s;s.meshes_[ShanghaiVessel]=boo::buildHuangpuVessel();s.meshes_[ShenzhenPatrol]=boo::buildShenzhenPatrolCraft();s.meshes_[Wake]=boo::buildVesselWake();s.meshes_[PortBuoy]=boo::buildShenzhenBuoy(false);s.meshes_[StarboardBuoy]=boo::buildShenzhenBuoy(true);s.meshes_[Traffic]=boo::buildTrafficCapsule();
  for(const auto& m:s.meshes_){std::string why;if(m.vertices.empty()||m.indices.empty()||m.submeshes.empty()||!boo::validateBmesh(m,&why,boo::BmeshValidationOptions{true}))throw std::runtime_error("Invalid source city-motion mesh: "+why);
   for(const auto& p:m.submeshes)if(p.material==3||p.material==4||p.material==18||p.material==21||p.material==29||p.material==35||p.material==36||p.material==40)throw std::runtime_error("Unsupported transparent or cutout city-motion material");}
  s.ready_=true;out=std::move(s);return true;
 }catch(const std::exception& ex){error=ex.what();return false;}
}
inline bool Scene::evaluate(const boo::FrameContext& f,const boo::M1CameraState& camera,float aspect,std::vector<Packet>& out,std::string& error)const {
 out.clear();error.clear();try{
  if(!ready_||uint32_t(f.qualityPreset)>uint32_t(boo::QualityPresetId::Lite)||f.sampleRate<=0||f.samplePosition<0||f.samplePosition>=360LL*f.sampleRate||!std::isfinite(f.motionScale)||f.motionScale<0||f.motionScale>1||!finiteCamera(camera)||!std::isfinite(aspect)||aspect<=0||f.interactive.exploreActive||f.interactive.blendWeight!=0||f.interactive.aovMode!=0)throw std::runtime_error("Invalid or unsupported city-motion frame");
  const float filmTime=float(double(f.samplePosition)/f.sampleRate);const auto riverSample=boo::shanghaiRiverSample(boo::ShowVisualMode::FullFilm360s,f);const float sceneTime=riverSample>=0?float(double(riverSample)/f.sampleRate):filmTime;
  const bool orbital=boo::isOrbitalCutaway(boo::ShowVisualMode::FullFilm360s,f);const uint32_t act=riverSample>=0?0u:(filmTime>=245&&filmTime<275?1u:2u);boo::GraphicsFeatureSwitches switches{};
  const bool craft=boo::isRiverCraftActive(boo::ShowVisualMode::FullFilm360s,act,filmTime,orbital,riverSample>=0,false,false,switches);
  const bool traffic=boo::isFarTrafficActive(boo::ShowVisualMode::FullFilm360s,act,filmTime,orbital,false,false,switches);const float motion=boo::cityFlightMotion(f.reducedFlash,f.motionScale);
  if(!craft&&!traffic)return true;
  const float origin[3]{};std::array<float,12> kit{};boo::writeModelTransform(kit.data(),origin,0,0,0,1);
  auto push=[&](Mesh m,const float* rows,uint32_t actor,bool raster){for(size_t i=0;i<meshes_[m].submeshes.size();++i){Packet p{m,uint32_t(i),actor,{},raster};std::copy_n(rows,12,p.world.begin());out.push_back(p);}};
  auto wake=[&](const boo::VesselPose& pose,float y,float stern,float width){
   if(motion<.05f)return;const float p[]{pose.center[0],y,pose.center[2]};float base[12],local[12]{width,0,0,0,0,1,0,0,0,0,std::lerp(.35f,1.f,motion),stern},tmp[12],world[12];
   boo::writeModelTransform(base,p,pose.yaw,0,0,1);compose(base,local,tmp);compose(kit.data(),tmp,world);push(Wake,world,0,true);
  };
  if(craft&&act==0){auto pose=boo::huangpuVesselPose(sceneTime,motion);float local[12],world[12];boo::writeModelTransform(local,pose.center.data(),pose.yaw,pose.pitch,pose.roll,1);compose(kit.data(),local,world);
   float lo[3]{std::numeric_limits<float>::max(),std::numeric_limits<float>::max(),std::numeric_limits<float>::max()},hi[3]{std::numeric_limits<float>::lowest(),std::numeric_limits<float>::lowest(),std::numeric_limits<float>::lowest()};const auto& bounds=meshes_[ShanghaiVessel].bounds;
   for(unsigned corner=0;corner<8;++corner){float p[]{bounds[(corner&1)?3:0],bounds[(corner&2)?4:1],bounds[(corner&4)?5:2]};for(int a=0;a<3;++a){float w=world[a*4]*p[0]+world[a*4+1]*p[1]+world[a*4+2]*p[2]+world[a*4+3];lo[a]=std::min(lo[a],w);hi[a]=std::max(hi[a],w);}}
   if(boo::isWorldAabbInCameraFrustum(lo,hi,camera,aspect)){push(ShanghaiVessel,world,0,false);wake(pose,-1.4f,-3.2f,1.f);}
  }
  if(craft&&act==1){auto pose=boo::shenzhenPatrolPose(filmTime,motion,false);float local[12],world[12];boo::writeModelTransform(local,pose.center.data(),pose.yaw,pose.pitch,pose.roll,1);compose(kit.data(),local,world);push(ShenzhenPatrol,world,0,false);wake(pose,-1.1f,-2.7f,.82f);
   uint32_t port=0,starboard=0;for(uint32_t b=0;b<boo::kShenzhenBuoyCount;++b){auto buoy=boo::shenzhenBuoyPose(b,sceneTime,motion);boo::writeModelTransform(local,buoy.center.data(),0,buoy.pitch,buoy.roll,1);compose(kit.data(),local,world);push(buoy.starboard?StarboardBuoy:PortBuoy,world,buoy.starboard?starboard++:port++,false);}}
  if(traffic&&act==1){const uint32_t step=f.qualityPreset==boo::QualityPresetId::Lite?2u:1u;
   struct Active{uint32_t actor;std::array<float,12> rows;};std::vector<Active> active;
   for(uint32_t i=0;i<boo::kShenzhenTrafficCapsuleCount;i+=step){auto pose=boo::shenzhenTrafficPose(i,sceneTime,motion);if(pose.scale<.01f)continue;float local[12];Active a{i,{}};boo::writeModelTransform(local,pose.center.data(),pose.yaw,0,0,pose.scale);compose(kit.data(),local,a.rows.data());active.push_back(a);}
   for(size_t p=0;p<meshes_[Traffic].submeshes.size();++p)for(const auto& a:active)out.push_back({Traffic,uint32_t(p),a.actor,a.rows,true});
  }
  return true;
 }catch(const std::exception& ex){out.clear();error=ex.what();return false;}
}
}
