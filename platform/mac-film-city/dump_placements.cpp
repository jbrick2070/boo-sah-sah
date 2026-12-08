#include "boo/city_modules.hpp"
#include <filesystem>
#include <iomanip>
#include <iostream>
#include <string>
namespace boo { void startupReading(const std::filesystem::path&) {} void startupAssetLoaded(const std::filesystem::path&) {} }
int main(int argc,char** argv) {
    if(argc!=2) return 2;
    const std::filesystem::path root(argv[1]); boo::CityModuleLayout layout;
    for(uint32_t kit : {1u,2u}) {
        boo::Bmesh mesh; std::string error;
        if(!boo::loadBmesh(root/(kit==1?"meshes/shenzhen_evtol.bmesh":"meshes/taipei_101_hero.bmesh"),mesh,&error)) {
            std::cerr<<error<<'\n'; return 1;
        }
        boo::appendCityModules(layout,kit,mesh);
    }
    std::cout<<std::setprecision(9);
    for(const auto& p:layout.placements) {
        std::cout<<p.kit<<','<<p.part<<','<<p.seed;
        for(auto m:p.modules) std::cout<<','<<m;
        for(auto x:p.rows) std::cout<<','<<x;
        for(auto x:p.center) std::cout<<','<<x;
        std::cout<<','<<p.radius<<','<<p.chunk[0]<<','<<p.chunk[1]<<'\n';
    }
}
