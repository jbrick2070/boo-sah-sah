#include "Part7Certificate.hpp"
#include "platform/mac-film-city/CityLayout.hpp"
#include "platform/mac-film-mesh/FilmCamera.hpp"
#include <cstdio>
namespace boo { void startupReading(const std::filesystem::path&) {} void startupAssetLoaded(const std::filesystem::path&) {} }
int main(){std::string error;auto cat=boo::scene::Catalog::load("assets",error);macfilm::city::Scene city;if(!cat||!city.load("assets",&error)){fprintf(stderr,"%s\n",error.c_str());return 1;}
for(float t: {32.f,86.f,105.f,148.f,154.f,175.f,196.f,244.9f,245.f,250.f,275.f,298.f,335.5f,338.5f,350.f}){
 boo::FrameContext frame{};frame.samplePosition=int64_t(t*48000);auto camera=macfilm::filmCamera(frame.samplePosition);bool ok=depthproof::certifyPart7(city.taipei,*cat,frame,camera,16.f/9.f);printf("%.1f %s\n",t,ok?"CERTIFIED":"fallback");
 if(t==154 && !ok)return 2;
 if(t==154){auto corrupt=city.taipei;auto it=std::find_if(corrupt.submeshes.begin(),corrupt.submeshes.end(),[](auto&p){return p.part==7;});corrupt.vertices[corrupt.indices[it->firstIndex]].positionMaterial[0]+=.5f;if(depthproof::certifyPart7(corrupt,*cat,frame,camera,16.f/9.f))return 3;
 corrupt=city.taipei;it=std::find_if(corrupt.submeshes.begin(),corrupt.submeshes.end(),[](auto&p){return p.part==7;});it->material=29;if(depthproof::certifyPart7(corrupt,*cat,frame,camera,16.f/9.f))return 4;
 corrupt=city.taipei;it=std::find_if(corrupt.submeshes.begin(),corrupt.submeshes.end(),[](auto&p){return p.part==7;});it->indexCount=0;if(depthproof::certifyPart7(corrupt,*cat,frame,camera,16.f/9.f))return 5;
 frame.sampleRate=44100;if(depthproof::certifyPart7(city.taipei,*cat,frame,camera,16.f/9.f))return 6;}
}
}
