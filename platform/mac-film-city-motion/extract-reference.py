#!/usr/bin/env python3
import pathlib,sys
src=pathlib.Path('src/render/trilogy_renderer.cpp').read_text()
start=src.index('    // Phase 3 (#3 Huangpu cruiser')
end=src.index('    // Phase 4 (#5 layered airspace corridors',start)
body=src[start:end]
start2=src.index('void composeAffine(const float* outer')
end2=src.index('\n}',start2)+2
compose=src[start2:end2]
prefix=r'''#include "CityMotion.hpp"
#include <algorithm>
#include <array>
#include <cmath>
#include <limits>
#include <optional>
#include <vector>
using namespace boo;
using namespace macfilm::citymotion;
'''
wrapper=r'''
float cityFlightMotion(const FrameContext& f){return boo::cityFlightMotion(f.reducedFlash,f.motionScale);}
struct RefPart {BmeshSubmesh sub;Mesh mesh;uint32_t index;bool rasterOnly;uint32_t kit=0;};
struct Impl {using Part=RefPart;};
struct DrawConstants {float rows[12]{};uint32_t first=0,mat=0,part=0;};
struct RefContext {std::optional<int> benchmark()const{return {};}};
struct RefState {
 using Part=RefPart;ShowVisualMode visualMode=ShowVisualMode::FullFilm360s;GraphicsFeatureSwitches graphicsSwitches{};RefContext context;
 std::vector<Part> shanghaiVesselParts,shenzhenPatrolParts,shenzhenPortBuoyParts,shenzhenStbdBuoyParts,vesselWakeParts,trafficCapsuleParts;
 std::array<float,6> shanghaiVesselLocalBounds{};bool trafficWrapValid=false,dlssReset=false;std::array<int32_t,kShenzhenTrafficCapsuleCount> lastTrafficWrap{};
 DrawConstants transform(const Part&,const FrameContext&,float)const{DrawConstants d{};const float zero[3]{};writeModelTransform(d.rows,zero,0,0,0,1);return d;}
};
std::vector<Packet> reference(const Scene& source,const FrameContext& f,const M1CameraState& camera,uint32_t width,uint32_t height) {
 RefState s;auto add=[&](auto& dest,Mesh mesh,bool raster){const auto& m=source.meshes()[mesh];for(size_t i=0;i<m.submeshes.size();++i)dest.push_back({m.submeshes[i],mesh,uint32_t(i),raster});};
 add(s.shanghaiVesselParts,ShanghaiVessel,false);add(s.shenzhenPatrolParts,ShenzhenPatrol,false);add(s.vesselWakeParts,Wake,true);add(s.shenzhenPortBuoyParts,PortBuoy,false);add(s.shenzhenStbdBuoyParts,StarboardBuoy,false);add(s.trafficCapsuleParts,Traffic,true);s.shanghaiVesselLocalBounds=source.meshes()[ShanghaiVessel].bounds;
 std::vector<Packet> out;auto append=[&](const RefPart& p,const DrawConstants& d,uint32_t,bool,bool,uint32_t actor=0,bool=false){Packet q{p.mesh,p.index,actor,{},p.rasterOnly};std::copy_n(d.rows,12,q.world.begin());out.push_back(q);};
 auto& iv=f.interactive;const bool canonical=true;const auto riverSample=shanghaiRiverSample(s.visualMode,f);const float filmTime=float(double(f.samplePosition)/f.sampleRate);const float sceneTime=riverSample>=0?float(double(riverSample)/f.sampleRate):filmTime;const bool orbital=isOrbitalCutaway(s.visualMode,f);const uint32_t act=riverSample>=0?0u:(filmTime>=245&&filmTime<275?1u:2u);
 DrawConstants taipei{};const float zero[3]{};writeModelTransform(taipei.rows,zero,0,0,0,1);
'''
pathlib.Path(sys.argv[1]).write_text(prefix+compose+'\n'+wrapper+body+'\nreturn out;\n}\n')
