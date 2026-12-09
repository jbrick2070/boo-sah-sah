#include "SelectionCertificate.hpp"
#include "boo/city_draw_stats.hpp"
#include "../mac-film-mesh/ShenzhenScene.hpp"
#include <algorithm>
#include <array>
#include <cmath>
#include <limits>
#include <map>
#include <stdexcept>
#include <tuple>
#include "CertificateSource.inc"
namespace macfilm::citycache {
namespace {
// Each non-negative arithmetic result is widened upward by one representable
// double. This avoids a false pass from round-to-nearest underestimating the
// real-valued affine displacement bound. GPU arithmetic is a separate issue.
double outward(double x){return x==0.0 ? 0.0 : std::nextafter(x,std::numeric_limits<double>::infinity());}
}
struct SelectionCertificate::Data {
    std::shared_ptr<const Geometry> geometry;
    std::vector<certsource::CityChunk> chunks;
    std::vector<std::vector<std::array<float,3>>> detailCenters;
};
std::shared_ptr<const SelectionCertificate> SelectionCertificate::create(std::shared_ptr<const Geometry> geometry,std::string& error){
    error.clear();try{
        if(!geometry)throw std::invalid_argument("City certificate needs a geometry cache");
        auto data=std::make_shared<Data>();data->geometry=std::move(geometry);const auto& layout=data->geometry->catalog().cityModules();
        // Keep all copied float selector arithmetic within a conservative,
        // finite domain; extreme inputs are rejected rather than certified.
        for(const auto& place:layout.placements){if(!std::isfinite(place.radius)||place.radius<0||place.radius>1e7f)throw std::runtime_error("Unbounded city placement radius");for(float v:place.center)if(!std::isfinite(v)||std::abs(v)>1e7f)throw std::runtime_error("Unbounded city placement center");}
        certsource::CityBuilder builder{layout};builder.buildChunks();data->chunks=std::move(builder.chunks);
        data->detailCenters.resize(layout.modules.size());
        for(size_t m=0;m<layout.modules.size();++m){const auto& mesh=layout.modules[m];auto& centers=data->detailCenters[m];centers.resize(mesh.submeshes.size());
            for(size_t j=0;j<mesh.submeshes.size();++j){const auto& sub=mesh.submeshes[j];if((sub.part>>16)>2)throw std::runtime_error("Invalid city detail tier");if(!(sub.part>>16))continue;
                if(!sub.vertexCount||uint64_t(sub.firstVertex)+sub.vertexCount>mesh.vertices.size())throw std::runtime_error("Invalid city detail vertices");
                std::array<float,3> lo,hi;lo.fill(std::numeric_limits<float>::max());hi.fill(std::numeric_limits<float>::lowest());
                for(uint32_t i=0;i<sub.vertexCount;++i)for(int axis=0;axis<3;++axis){float value=mesh.vertices[sub.firstVertex+i].positionMaterial[axis];lo[axis]=std::min(lo[axis],value);hi[axis]=std::max(hi[axis],value);}
                for(int axis=0;axis<3;++axis)centers[j][axis]=(lo[axis]+hi[axis])*.5f;
            }
        }
        auto result=std::shared_ptr<SelectionCertificate>(new SelectionCertificate);result->data_=std::move(data);return result;
    }catch(const std::exception& e){error=e.what();return {};}
}
CertificateResult SelectionCertificate::check(const boo::FrameContext& f,const boo::M1CameraState& camera,uint32_t width,uint32_t height,bool trace,const Frame& candidate,double limit)const {
    CertificateResult out;try{
        if(!data_||!width||!height||f.sampleRate<=0||f.samplePosition<0||f.samplePosition>=360LL*f.sampleRate||!std::isfinite(f.motionScale)||!std::isfinite(f.moodIrisAngle)||!std::isfinite(camera.revealOpen01)||!std::isfinite(camera.fovYRadians)||camera.fovYRadians<=0||camera.fovYRadians>=3.14159265f||!std::isfinite(limit)||limit<0||limit>.05||f.transientNoticeText||f.physxBodies||!std::isfinite(f.interactive.blendWeight)||candidate.geometry.get()!=data_->geometry.get()||candidate.identities.size()!=candidate.instances.size())throw std::runtime_error("Invalid city certificate inputs");
        float forward[3],right[3];for(int i=0;i<3;++i){if(!std::isfinite(camera.eye[i])||!std::isfinite(camera.target[i])||!std::isfinite(camera.up[i])||std::abs(camera.eye[i])>1e7f||std::abs(camera.target[i])>1e7f||std::abs(camera.up[i])>1e7f)throw std::runtime_error("Non-finite or unbounded camera");forward[i]=camera.target[i]-camera.eye[i];}
        certsource::cross(camera.up,forward,right);
        for(float v:right)if(!std::isfinite(v))throw std::runtime_error("Unbounded camera basis");
        if(std::hypot(forward[0],forward[1],forward[2])<1e-6f||std::hypot(right[0],right[1],right[2])<1e-6f)throw std::runtime_error("Degenerate camera");
        const float time=float(double(f.samplePosition)/f.sampleRate);const auto mode=boo::ShowVisualMode::FullFilm360s;
        const bool orbital=boo::isOrbitalCutaway(mode,f);const bool river=boo::shanghaiRiverSample(mode,f)>=0;
        const uint32_t kit=river?0u:(time>=245.f&&time<275.f?1u:2u);
        const auto& layout=data_->geometry->catalog().cityModules();
        certsource::CitySelector selected{layout,data_->chunks};selected.selectedModules.resize(layout.modules.size());
        certsource::DrawConstants rows{};
        if(!orbital&&(kit==1||kit==2)){
            if(kit==2){auto source=certsource::taipeiKit(time);std::copy(source.begin(),source.end(),rows.rows);}
            else macfilm::shenzhenPartTransform(0,time,rows.rows);
            boo::CityDrawStats stats{};selected.selectCity(camera,float(width)/height,kit,rows,trace,stats);
        }
        size_t i=0;uint32_t glass=0,cutout=0,ray=0;
        for(size_t m=0;m<layout.modules.size();++m){const auto& mesh=layout.modules[m];const auto& group=selected.selectedModules[m];
            for(size_t subIndex=0;subIndex<mesh.submeshes.size();++subIndex){const auto& sub=mesh.submeshes[subIndex];const uint32_t tier=sub.part>>16;
                auto inspect=[&](const certsource::SelectedPlacement& selectedPlacement,bool rayOnly){
                    const float fade=selectedPlacement.detailScale[tier];if(fade<=.001f)return;
                    if(rayOnly){++ray;return;}if(sub.material==3||sub.material==4||sub.material==18||sub.material==35||sub.material==40){++glass;return;}if(sub.material==29||sub.material==36){++cutout;return;}
                    if(i>=candidate.instances.size()||i>=candidate.identities.size())throw std::runtime_error("City source selection changed");
                    const auto& place=layout.placements.at(selectedPlacement.id);const auto& id=candidate.identities[i];const auto& inst=candidate.instances[i];
                    const uint32_t part=(sub.part&0xffffu)|(m!=place.modules[2]?1u<<24:0u);
                    if(id.module!=m||id.submesh!=subIndex||id.placement!=selectedPlacement.id||inst.materialSlice!=sub.material||inst.buildingSeed!=place.seed||inst.flags!=part||!data_->geometry->references(id.module,id.submesh,inst.meshId))throw std::runtime_error("City source selection, mesh reference or LOD changed");
                    for(float value:inst.worldToObject)if(!std::isfinite(value))throw std::runtime_error("Non-finite city inverse transform");
                    std::array<float,12> world{};certsource::composeAffine(rows.rows,place.rows.data(),world.data());
                    if(fade<1.f)for(int row=0;row<3;++row)for(int axis=0;axis<3;++axis){world[row*4+3]+=(1.f-fade)*world[row*4+axis]*data_->detailCenters[m][subIndex][axis];world[row*4+axis]*=fade;}
                    // L1 bounds Euclidean displacement and needs only outward-
                    // rounded sums/products, avoiding a rounded sqrt underbound.
                    double bound=0;for(int row=0;row<3;++row){double axis=outward(std::abs(double(inst.world[4*row+3])-world[4*row+3]));for(int k=0;k<3;++k){double extent=std::max(std::abs(double(mesh.bounds[k])),std::abs(double(mesh.bounds[k+3])));const double delta=outward(std::abs(double(inst.world[4*row+k])-world[4*row+k]));axis=outward(axis+outward(delta*extent));}bound=outward(bound+axis);}if(!std::isfinite(bound))throw std::runtime_error("Non-finite city transform bound");out.maxDisplacement=std::max(out.maxDisplacement,bound);++i;
                };
                for(const auto& item:group.visible)inspect(item,false);for(const auto& item:group.rayOnly)inspect(item,true);
            }
        }
        out.testedPackets=i;
        if(i!=candidate.instances.size()||i!=candidate.identities.size()||glass!=candidate.skippedGlass||cutout!=candidate.skippedCutout||ray!=candidate.skippedRay)throw std::runtime_error("City source selection or fallback classes changed");
        size_t cursor=0;
        for(const auto& batch:candidate.batches){
            if(batch.first!=cursor||batch.count==0||uint64_t(batch.first)+batch.count>candidate.instances.size()||batch.module>=layout.modules.size()||batch.submesh>=layout.modules[batch.module].submeshes.size()||batch.vertexCount!=layout.modules[batch.module].submeshes[batch.submesh].indexCount)throw std::runtime_error("City batch range or geometry changed");
            for(size_t j=batch.first;j<uint64_t(batch.first)+batch.count;++j)if(candidate.identities[j].module!=batch.module||candidate.identities[j].submesh!=batch.submesh)throw std::runtime_error("City batch mixes source submeshes");
            cursor+=batch.count;
        }
        if(cursor!=candidate.instances.size())throw std::runtime_error("City batch coverage changed");
        if(out.maxDisplacement>limit)throw std::runtime_error("City transform displacement exceeds bound");out.compatible=true;return out;
    }catch(const std::exception& e){out.reason=e.what();return out;}
}
}
