#include "Parcel.hpp"
#include "../mac-film-mesh/ParcelScene.hpp"
#include "boo/baked_physics.hpp"
#include "boo/city_modules.hpp"
#include "boo/m1_scene.hpp"
#include <algorithm>
#include <cmath>
#include <stdexcept>
namespace macfilm::rays {
namespace {
using namespace boo;
class Parcel final : public GeneratedGeometry {
    std::vector<scene::Mesh> models;
    BakedPhysics physics;
  public:
    explicit Parcel(const std::filesystem::path& assets) {
        std::string why;
        if(!loadBakedPhysics(assets/"physics/parcel_winch.bphys",physics,&why))
            throw std::runtime_error("Parcel baked physics unavailable: "+why);
        const auto* t=physics.find("parcel_case");
        if(!t || t->keys.empty() || !std::isfinite(t->firstTime) || !std::isfinite(t->keyRate) || t->keyRate<=0 || !std::isfinite(t->lastTime()))
            throw std::runtime_error("Parcel baked physics track missing or invalid");
        for(const auto& k:t->keys){
            float q=0;for(float v:k.position)if(!std::isfinite(v))throw std::runtime_error("Nonfinite parcel position");
            for(float v:k.rotation){if(!std::isfinite(v))throw std::runtime_error("Nonfinite parcel orientation");q+=v*v;}
            if(!std::isfinite(q)||q<1e-12f)throw std::runtime_error("Invalid parcel orientation");
        }
        for(auto part:{kParcelCase,kParcelLine,kParcelDock}){
            auto mesh=buildParcelHardware(part);
            if(!validateBmesh(mesh,&why)||mesh.submeshes.empty())throw std::runtime_error("Parcel mesh: "+why);
            models.push_back({2,"Original Taipei parcel hardware",std::move(mesh)});
        }
    }
    const std::vector<scene::Mesh>& meshes()const noexcept override{return models;}
    bool packets(const FrameContext& f,const scene::Evaluation& e,std::vector<scene::Packet>& out,std::string& why)const override {
        out.clear();why.clear();
        if(f.sampleRate<=0 || f.samplePosition<0 || f.samplePosition>=360ll*f.sampleRate || f.playbackMode!=PlaybackMode::FullFilm ||
           f.interactive.exploreActive || f.interactive.blendWeight!=0 || !std::isfinite(f.motionScale) || f.motionScale<0 || f.motionScale>1){
            why="Parcel requires a valid canonical full-film frame";return false;
        }
        const float t=float(double(f.samplePosition)/f.sampleRate);
        const auto river=shanghaiRiverSample(ShowVisualMode::FullFilm360s,f);
        const bool orbital=isOrbitalCutaway(ShowVisualMode::FullFilm360s,f);
        const float sceneTime=river>=0?float(double(river)/f.sampleRate):t;
        const unsigned kit=river>=0?0:t>=245 && t<275?1:2;
        if(e.filmTime!=t || e.sceneTime!=sceneTime || e.river!=(river>=0) || e.orbital!=orbital || e.activeKit!=kit){why="Parcel input disagrees with scene evaluation";return false;}
        if(orbital || river>=0)return true;
        for(uint32_t i=0;i<models.size();++i){
            const auto& mesh=models[i].data;
            for(uint32_t j=0;j<mesh.submeshes.size();++j){
                const auto& sub=mesh.submeshes[j];
                if(!scene::sourceFullFilmPartActive(2,sub.part,t))continue;
                std::array<float,12> rows;
                parcelTransform(sub.part, sceneTime, physics, rows.data(), f.motionScale, f.reducedFlash);
                if(!std::all_of(rows.begin(),rows.end(),[](float x){return std::isfinite(x);})){out.clear();why="Invalid parcel transform";return false;}
                const auto mat=sub.material;
                out.push_back({i,j,2,sub.part,mat,0,sub.firstIndex,sub.indexCount,mat==29||mat==36,
                               mat==3||mat==4||mat==18||mat==35||mat==40,rows});
            }
        }
        return true;
    }
};
class Combined final : public GeneratedGeometry {
    std::shared_ptr<const GeneratedGeometry> base,parcel;
    std::vector<scene::Mesh> models;
    uint32_t offset;
    bool join(const FrameContext& f,const scene::Evaluation& e,const M1CameraState* camera,float aspect,
              std::vector<scene::Packet>& out,std::string& why)const {
        out.clear();why.clear();std::vector<scene::Packet> first,second;
        const bool valid=camera?base->packets(f,e,*camera,aspect,first,why):base->packets(f,e,first,why);
        if(!valid || !parcel->packets(f,e,second,why))return false;
        for(auto& p:first)if(p.mesh>=offset){why="Existing provider produced an invalid mesh ID";return false;}
        for(auto& p:second){
            if(p.mesh>=models.size()-offset){why="Parcel provider produced an invalid mesh ID";return false;}
            p.mesh+=offset;
        }
        out=std::move(first);out.insert(out.end(),second.begin(),second.end());return true;
    }
  public:
    Combined(std::shared_ptr<const GeneratedGeometry> a,std::shared_ptr<const GeneratedGeometry> b):base(std::move(a)),parcel(std::move(b)) {
        if(!base||!parcel || parcel->meshes().size()>UINT32_MAX || base->meshes().size()>UINT32_MAX-parcel->meshes().size())throw std::runtime_error("Invalid combined provider");
        offset=uint32_t(base->meshes().size());models=base->meshes();models.insert(models.end(),parcel->meshes().begin(),parcel->meshes().end());
    }
    const std::vector<scene::Mesh>& meshes()const noexcept override{return models;}
    bool packets(const FrameContext& f,const scene::Evaluation& e,std::vector<scene::Packet>& out,std::string& why)const override{return join(f,e,nullptr,0,out,why);}
    bool packets(const FrameContext& f,const scene::Evaluation& e,const M1CameraState& c,float aspect,std::vector<scene::Packet>& out,std::string& why)const override{return join(f,e,&c,aspect,out,why);}
};
}
std::shared_ptr<const GeneratedGeometry> makeParcel(const std::filesystem::path& assets,std::string& why){
    why.clear();try{return std::make_shared<Parcel>(assets);}catch(const std::exception& e){why=e.what();return {};}
}
std::shared_ptr<const GeneratedGeometry> appendParcel(std::shared_ptr<const GeneratedGeometry> base,const std::filesystem::path& assets,std::string& why){
    auto parcel=makeParcel(assets,why);if(!parcel)return {};
    try{return std::make_shared<Combined>(std::move(base),std::move(parcel));}catch(const std::exception& e){why=e.what();return {};}
}
}
