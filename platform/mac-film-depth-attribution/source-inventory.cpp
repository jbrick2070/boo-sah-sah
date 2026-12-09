#include "platform/mac-scene-evaluator/ScenePackets.hpp"
#include "platform/mac-film-mesh/FilmCamera.hpp"
#include "platform/mac-film-mesh/TaipeiScene.hpp"
#include <algorithm>
#include <cstdio>
#include <map>
#include <tuple>
namespace boo { void startupReading(const std::filesystem::path&) {} void startupAssetLoaded(const std::filesystem::path&) {} }
int main(){std::string why;auto catalog=boo::scene::Catalog::load("assets",why);if(!catalog){fprintf(stderr,"%s\n",why.c_str());return 1;}
boo::FrameContext frame{};frame.sampleRate=48000;frame.samplePosition=7392000;auto camera=macfilm::filmCamera(frame.samplePosition);boo::scene::Evaluation e;boo::scene::EvaluationOptions options;options.aspect=16.f/9.f;
if(!boo::scene::evaluate(*catalog,frame,camera,e,why,options)){fprintf(stderr,"%s\n",why.c_str());return 1;}
using Key=std::tuple<std::string,unsigned,unsigned,bool,bool,bool>;std::map<Key,unsigned> inventory;
for(auto&p:e.packets)if(p.kit==2)inventory[{catalog->meshes()[p.mesh].name,p.part,p.material,p.glassCandidate,p.cutout,p.world.has_value()}]++;
for(auto&[key,count]:inventory){auto&[name,part,material,glass,cut,world]=key;printf("%s part=%u mat=%u glass=%d cutout=%d resolved=%d packets=%u fallback-part-active=%d\n",name.c_str(),part,material,glass,cut,world,count,macfilm::taipeiPartActive(part,154));}
}
