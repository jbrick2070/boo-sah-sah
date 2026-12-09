
#include <algorithm>
#include <bit>
#include <cmath>
#include <limits>
namespace macfilm::lights {
inline bool validate(const boo::CityPracticalLightTable& t,std::string& error) {
 error.clear();auto fail=[&](const char* s){error=s;return false;};
 if(t.lights.empty()||t.lights.size()>boo::kCityLightMaxCount||t.cells.size()!=boo::kCityLightCellBufferUints)return fail("Invalid light or grid length");
 uint32_t expected=0;
 for(uint32_t set=0;set<boo::kCityLightSetCount;++set){
  uint32_t word=t.cells[set*4],first=word&65535u,count=word>>16;
  if(count!=t.setCounts[set] || (count && first!=expected) || first+count>t.lights.size())return fail("Invalid light-set range");
  float x=std::bit_cast<float>(t.cells[set*4+1]),z=std::bit_cast<float>(t.cells[set*4+2]),pitch=std::bit_cast<float>(t.cells[set*4+3]);
  if(!std::isfinite(x)||!std::isfinite(z)||!std::isfinite(pitch)||(count && pitch<=0)||(!count && pitch!=0))return fail("Invalid grid coordinates");
  for(uint32_t cell=0;cell<boo::kCityLightGridDim*boo::kCityLightGridDim;++cell){
   uint32_t packed=t.cells[boo::kCityLightHeaderUints+set*boo::kCityLightGridDim*boo::kCityLightGridDim+cell];bool empty=false;
   for(uint32_t k=0;k<4;++k){uint32_t idx=(packed>>(k*8))&255u;if(idx==255)empty=true;else if(empty||idx<first||idx>=first+count)return fail("Invalid grid light index");}
  }
  expected+=count;
 }
 if(expected!=t.lights.size() && !(expected==0 && t.lights.size()==1))return fail("Light-set counts do not cover the table");
 for(uint32_t i=0;i<expected;++i){const auto& l=t.lights[i];
  for(float x:l.posA)if(!std::isfinite(x))return fail("Nonfinite light position");
  for(float x:l.posB)if(!std::isfinite(x))return fail("Nonfinite light position");
  for(float x:l.color)if(!std::isfinite(x)||x<0)return fail("Invalid light color");
  if(!std::isfinite(l.radius)||l.radius<0||!std::isfinite(l.range)||l.range<=0||(l.flags&3u)>1u)return fail("Invalid light geometry");
 }
 return true;
}
inline bool build(const boo::scene::Catalog& c,boo::CityPracticalLightTable& out,std::string& error){
 out={};const boo::Bmesh* meshes[3]{};
 for(const auto& m:c.meshes()){
  if(m.name=="shanghai_trestle")meshes[0]=&m.data;
  if(m.name=="shenzhen_evtol")meshes[1]=&m.data;
  if(m.name=="taipei_101_hero")meshes[2]=&m.data;
 }
 if(!meshes[0]||!meshes[1]||!meshes[2]||!c.basinReplaced()||c.damperTriangles()==0){error="Required original city catalog preparation unavailable";return false;}
 auto t=boo::buildCityPracticalLights(c.cityModules(),meshes[0],meshes[1],meshes[2]);
 if(!validate(t,error))return false;out=std::move(t);return true;
}
inline bool enabled(uint32_t act,uint32_t show,uint32_t flags,const std::array<uint32_t,3>& counts) noexcept {
 if(act>2||(show&128u)||(flags&(4u|(1u<<20)))||((flags>>8)&15u)||
    (flags&((3u<<15)|(1u<<17)|(1u<<18)|(1u<<19))))return false;
 const uint32_t set=act==2?0:act==0?1:2;
 return counts[set]>0;
}
}
