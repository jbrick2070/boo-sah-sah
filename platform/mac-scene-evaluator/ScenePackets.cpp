#include "ScenePackets.hpp"
#include "boo/city_modules.hpp"
#include "boo/city_draw_stats.hpp"
#include "boo/last_light.hpp"
#include "boo/wind_banner.hpp"
#include "boo/wind_field.hpp"
#include "../mac-film-mesh/CathedralScene.hpp"
#include "../mac-film-mesh/ShenzhenScene.hpp"
#include <algorithm>
#include <cmath>
#include <utility>
#include <unordered_map>
#include <map>
#include <tuple>
#include <limits>
#include "SourceRules.inc"

namespace boo::scene {
struct CityCache {
    std::vector<source::CityChunk> chunks;
    std::vector<std::vector<std::array<float,3>>> detailCenters;
};
std::optional<Catalog> Catalog::load(const std::filesystem::path& assets,std::string& error) {
    static const char* names[]{"shanghai_trestle","shenzhen_evtol","taipei_101_hero","glass_orchid_hero","enamel_cathedral","microbial_sanctuary","dawn_alcove"};
    Catalog result; error.clear();
    for(uint32_t kit=0;kit<7;++kit) {
        Mesh mesh{}; mesh.kit=kit; mesh.name=names[kit];
        if(!loadBmesh(assets/"meshes"/(mesh.name+".bmesh"),mesh.data,&error) || mesh.data.proceduralFallback) {
            if(error.empty()) error="Original BMESH unavailable: "+mesh.name;
            return std::nullopt;
        }
        // Same shared generator and ordering as the Windows source: Shenzhen
        // and Taipei compaction precedes basin replacement and damper splitting.
        if(kit==1 || kit==2) appendCityModules(result.cityModules_,kit,mesh.data);
        if(kit==2) {
            if(mesh.data.sourcePayloadCrc==0x252bd557u) {
                Mesh relief{}; relief.kit=2; relief.name="taipei_basin_relief";
                std::string why;
                if(loadBmesh(assets/"meshes/taipei_basin_relief.bmesh",relief.data,&why) &&
                   relief.data.submeshes.size()==1 && relief.data.submeshes.front().part==6 &&
                   relief.data.submeshes.front().material==19) {
                    result.removedGroundSubmeshes_=std::erase_if(mesh.data.submeshes,[](const auto& sub) {
                        return sub.part==6 && (sub.material==2 || sub.material==19);
                    });
                    result.meshes_.push_back(std::move(relief));
                    result.basinReplaced_=true;
                } else result.basinDiagnostic_="Taipei basin replacement unavailable: "+(why.empty() ? std::string("invalid relief submesh") : why);
            } else result.basinDiagnostic_="Taipei basin replacement skipped for unrecognized source CRC";
            result.damperTriangles_=source::splitTaipeiDamper(mesh.data);
        }
        result.meshes_.push_back(std::move(mesh));
    }
    // Cached data follows the source's chunk grouping and submesh fade anchors.
    auto cache=std::make_shared<CityCache>();
    source::CityBuilder cityBuilder{result.cityModules_}; cityBuilder.buildChunks();
    cache->chunks=std::move(cityBuilder.chunks);
    cache->detailCenters.resize(result.cityModules_.modules.size());
    for(size_t m=0;m<result.cityModules_.modules.size();++m) {
        const auto& module=result.cityModules_.modules[m]; auto& centers=cache->detailCenters[m]; centers.resize(module.submeshes.size());
        for(size_t p=0;p<module.submeshes.size();++p) {
            const auto& sub=module.submeshes[p]; if(!(sub.part>>16)) continue;
            std::array<float,3> lo,hi; lo.fill(std::numeric_limits<float>::max()); hi.fill(std::numeric_limits<float>::lowest());
            for(uint32_t i=0;i<sub.vertexCount;++i) for(int axis=0;axis<3;++axis) {
                const float value=module.vertices[sub.firstVertex+i].positionMaterial[axis];
                lo[axis]=std::min(lo[axis],value); hi[axis]=std::max(hi[axis],value);
            }
            for(int axis=0;axis<3;++axis) centers[p][axis]=(lo[axis]+hi[axis])*.5f;
        }
    }
    result.cityCache_=std::move(cache);
    BakedPhysics iris; std::string why;
    if (!loadBakedPhysics(assets/"physics/iris_mechanism.bphys",iris,&why)) {
        result.irisDiagnostic_="Iris mechanism unavailable (physics/iris_mechanism.bphys): "+why;
    } else {
        for (uint32_t i=0;i<4 && why.empty();++i) {
            const std::string name="iris_vane_"+std::to_string(i);
            const auto* track=iris.find(name);
            const auto duplicate=std::count_if(iris.tracks.begin(),iris.tracks.end(),[&](const auto& candidate){ return candidate.name==name; });
            if (!track || duplicate!=1 || track->keys.empty() || !std::isfinite(track->firstTime) ||
                !std::isfinite(track->keyRate) || !(track->keyRate>0) || !std::isfinite(track->lastTime())) {
                why="missing or invalid track "+name; break;
            }
            for(const auto& key:track->keys) {
                if(!std::all_of(key.position.begin(),key.position.end(),[](float x){return std::isfinite(x);}) ||
                   !std::all_of(key.rotation.begin(),key.rotation.end(),[](float x){return std::isfinite(x);})) {
                    why="non-finite pose in "+name; break;
                }
            }
        }
        if(why.empty()) result.iris_=std::move(iris);
        else result.irisDiagnostic_="Iris mechanism unavailable (physics/iris_mechanism.bphys): "+why;
    }
    BakedPhysics damper; why.clear();
    if(!loadBakedPhysics(assets/"physics/taipei_damper.bphys",damper,&why)) {
        result.damperDiagnostic_="Taipei damper mechanism unavailable (physics/taipei_damper.bphys): "+why;
    } else {
        const auto* track=damper.find("taipei_damper");
        const auto count=std::count_if(damper.tracks.begin(),damper.tracks.end(),[](const auto& t){return t.name=="taipei_damper";});
        if(!track || count!=1 || track->keys.empty() || !std::isfinite(track->firstTime) ||
           !std::isfinite(track->keyRate) || !(track->keyRate>0) || !std::isfinite(track->lastTime())) why="missing or invalid track taipei_damper";
        else for(const auto& key:track->keys) {
            if(!std::all_of(key.position.begin(),key.position.end(),[](float x){return std::isfinite(x);}) ||
               !std::all_of(key.rotation.begin(),key.rotation.end(),[](float x){return std::isfinite(x);})) {
                why="non-finite pose in taipei_damper"; break;
            }
        }
        if(why.empty()) result.damper_=std::move(damper);
        else result.damperDiagnostic_="Taipei damper mechanism unavailable (physics/taipei_damper.bphys): "+why;
    }
    return result;
}
namespace {
float smoother(float v) { v=std::clamp(v,0.f,1.f);return v*v*v*(v*(v*6.f-15.f)+10.f); }
std::optional<std::array<float,12>> world(const Mesh& mesh,const BmeshSubmesh& sub,const FrameContext& frame,float filmTime,float sceneTime,float reveal,uint32_t actor,float gust,const BakedPhysics* iris,const BakedPhysics* damper) {
    std::array<float,12> rows{}; const uint32_t kit=mesh.kit,part=sub.part;
    if(kit==3) {
        source::DrawConstants draw{};
        if(actor==0) {
            const float care=smoother((sceneTime-335.5f)/6.f);
            const float pos[]{.402f*care,5.85f-2.113f*care,5.5f+.735f*care};
            writeModelTransform(draw.rows,pos,-.10f-.08f*care,0,0,1.05f*(1.f-.962f*care));
        } else {
            const float side=actor==2 ? 1.f : -1.f;
            const float fade=std::clamp((338.5f-filmTime)/3.f,0.f,1.f);
            const float scale=(actor==2 ? .50f : .62f)*fade;
            const float hub[]{side*4.85f,2.86f-scale*source::kOrchidRoot[1],7.02f};
            writeModelTransform(draw.rows,hub,-side*.46f,0,0,scale);
        }
        const float motion=std::clamp(frame.motionScale,0.f,1.f)*(frame.edition==Edition::Midnight ? 1.24f : 1.f)*
                           (frame.qualityPreset==QualityPresetId::Experimental4K ? 1.28f : 1.f);
        const float side=actor==2 ? 1.f : -1.f;
        source::poseOrchid(draw,part,actor ? 1.f : reveal,filmTime,actor ? .87f*motion : motion,actor ? side*1.8f : 0.f,gust);
        std::copy_n(draw.rows,12,rows.begin()); return rows;
    }
    if(kit==2 && part==kTaipeiDamperPart) {
        if(!damper) return std::nullopt;
        return source::damperTransform(frame,sceneTime,*damper);
    }
    if(kit==2 && part<=8) {
        const float care=smoother((sceneTime-335.5f)/6.f);
        const float pos[]{18.5f+14.5f*care,-9.6f*care,60.f+6.f*care};
        writeModelTransform(rows.data(),pos,0,0,0,.080f-.016f*care); return rows;
    }
    if(kit==0 && part<76) {
        const float pos[]{0,0,0}; writeModelTransform(rows.data(),pos,0,0,0,1); return rows;
    }
    if(kit==1 && (part<20 || (part>=100 && part<=125))) {
        macfilm::shenzhenPartTransform(part,sceneTime,rows.data()); return rows;
    }
    if(kit==4 && part>=200 && part<=219) {
        const float pos[]{0,macfilm::cathedralPartY(part,sceneTime),0}; writeModelTransform(rows.data(),pos,0,0,0,1); return rows;
    }
    if(kit==5 && part>=220 && part<=223) {
        if(!iris) return std::nullopt;
        return source::irisTransform(part,frame,sceneTime,*iris);
    }
    if(kit==5 && part>=224 && part<=227) {
        const float pos[]{0,0,0}; writeModelTransform(rows.data(),pos,0,0,0,1); return rows;
    }
    if(kit==6 && part>=230 && part<=249) {
        const float pos[]{0,-4.8f*(1.f-smoother((sceneTime-335.5f)/6.f)),0}; writeModelTransform(rows.data(),pos,0,0,0,1); return rows;
    }
    return std::nullopt;
}
}
bool sourceFullFilmPartActive(uint32_t kit,uint32_t part,float filmTime) noexcept {
    if(!std::isfinite(filmTime) || filmTime<0 || filmTime>=360) return false;
    source::Part item{}; item.kit=kit; item.sub.part=part;
    return source::Selector{}.isPartActiveInShow(item,filmTime);
}
bool evaluate(const Catalog& catalog,const FrameContext& f,const M1CameraState& camera,Evaluation& out,std::string& error,const EvaluationOptions& options) {
    out={}; error.clear();
    if(f.sampleRate<=0 || f.samplePosition<0 || f.samplePosition>=360LL*f.sampleRate ||
       !std::isfinite(f.motionScale) || !std::isfinite(f.moodIrisAngle) || !std::isfinite(camera.revealOpen01) ||
       !std::isfinite(options.aspect) || options.aspect<=0 || !std::isfinite(camera.fovYRadians) ||
       camera.fovYRadians<=0 || camera.fovYRadians>=3.14159265f || !catalog.cityCache()) {
        error="Invalid full-film time, motion, director, camera or aspect"; return false;
    }
    float forward[3],right[3];
    for(int i=0;i<3;++i) {
        if(!std::isfinite(camera.eye[i]) || !std::isfinite(camera.target[i]) || !std::isfinite(camera.up[i])) {
            error="Non-finite camera"; return false;
        }
        forward[i]=camera.target[i]-camera.eye[i];
    }
    source::cross(camera.up,forward,right);
    if(std::hypot(forward[0],forward[1],forward[2])<1e-6f || std::hypot(right[0],right[1],right[2])<1e-6f) {
        error="Degenerate camera axes"; return false;
    }
    out.filmTime=float(double(f.samplePosition)/f.sampleRate);
    const auto riverSample=shanghaiRiverSample(ShowVisualMode::FullFilm360s,f);
    out.river=riverSample>=0; out.sceneTime=out.river ? float(double(riverSample)/f.sampleRate) : out.filmTime;
    out.activeKit=out.river ? 0u : (out.filmTime>=245.f && out.filmTime<275.f ? 1u : 2u);
    out.orbital=isOrbitalCutaway(ShowVisualMode::FullFilm360s,f);
    if(out.orbital) return true;
    const bool terrace=out.activeKit==2 && out.filmTime<338.5f;
    const float movement=std::clamp(f.motionScale,0.f,1.f)*(f.edition==Edition::Midnight ? 1.24f : 1.f)*
                         (f.qualityPreset==QualityPresetId::Experimental4K ? 1.28f : 1.f);
    float gust[2]{};
    if(terrace && movement>0) for(uint32_t plant=0;plant<2;++plant) {
        const float crossing=plant ? 0.f : 9.7f/4.f;
        const auto pos=sanctuaryCourierPosition(out.filmTime-crossing,cityFlightMotion(f.reducedFlash,f.motionScale));
        const float dx=pos[0]-4.85f,dz=pos[2]-7.02f;
        const float pulse=std::clamp(1.f-(dx*dx+dz*dz)/11.f,0.f,1.f);
        const float fade=std::clamp((338.5f-out.filmTime)/3.f,0.f,1.f);
        gust[plant]=(plant ? 1.f : .55f)*pulse*pulse*fade;
    }
    for(size_t m=0;m<catalog.meshes().size();++m) {
        const auto& mesh=catalog.meshes()[m];
        for(size_t subIndex=0;subIndex<mesh.data.submeshes.size();++subIndex) {
            const auto& sub=mesh.data.submeshes[subIndex];
            const bool active=out.river ? mesh.kit==out.activeKit : sourceFullFilmPartActive(mesh.kit,sub.part,out.filmTime);
            if(!active) continue;
            const uint32_t actors=(mesh.kit==3 && terrace) ? 3u : 1u;
            for(uint32_t actor=0;actor<actors;++actor) {
                Packet p{uint32_t(m),uint32_t(subIndex),mesh.kit,sub.part,sub.material,actor,sub.firstIndex,sub.indexCount,
                         sub.material==29u || sub.material==36u,
                         sub.material==3u || sub.material==4u || sub.material==18u || sub.material==35u || sub.material==40u,
                         world(mesh,sub,f,out.filmTime,out.sceneTime,camera.revealOpen01,actor,actor ? gust[actor-1] : 0.f,catalog.irisMechanism(),catalog.damperMechanism())};
                if(!p.world) {
                    ++out.unresolvedTransforms;
                    if(mesh.kit==5 && sub.part>=220 && sub.part<=223 && !catalog.irisMechanism()) {
                        p.transformIssue=TransformIssue::IrisMechanismUnavailable;
                        out.irisDiagnostic=catalog.irisDiagnostic();
                    } else if(mesh.kit==2 && sub.part==kTaipeiDamperPart && !catalog.damperMechanism()) {
                        p.transformIssue=TransformIssue::DamperMechanismUnavailable;
                        out.damperDiagnostic=catalog.damperDiagnostic();
                    } else p.transformIssue=TransformIssue::Unimplemented;
                }
                out.packets.push_back(p);
            }
        }
    }
    // Original city selection is source-extracted; only packet emission below
    // adapts Windows instance data to backend-neutral local-buffer references.
    if(out.activeKit==1 || out.activeKit==2) {
        const auto& layout=catalog.cityModules(); const auto& cache=*catalog.cityCache();
        source::CitySelector selected{layout,cache.chunks}; selected.selectedModules.resize(layout.modules.size());
        source::DrawConstants kit{};
        Mesh kitMesh{}; kitMesh.kit=out.activeKit; BmeshSubmesh kitPart{};
        auto kitRows=world(kitMesh,kitPart,f,out.filmTime,out.sceneTime,camera.revealOpen01,0,0,catalog.irisMechanism(),catalog.damperMechanism());
        if(!kitRows) { out={}; error="City kit transform unavailable"; return false; }
        std::copy_n(kitRows->data(),12,kit.rows);
        CityDrawStats stats{}; selected.selectCity(camera,options.aspect,out.activeKit,kit,options.traceCity,stats);
        out.cityVisiblePlacements=stats.visibleCityPlacements;
        for(size_t m=0;m<layout.modules.size();++m) {
            const auto& module=layout.modules[m]; const auto& group=selected.selectedModules[m];
            for(size_t subIndex=0;subIndex<module.submeshes.size();++subIndex) {
                const auto& sub=module.submeshes[subIndex]; const uint32_t tier=sub.part>>16;
                if(tier>2) { out={}; error="City module has an invalid detail tier"; return false; }
                auto emit=[&](const source::SelectedPlacement& item,bool rayOnly) {
                    const auto& location=layout.placements[item.id]; const float fade=item.detailScale[tier];
                    if(fade<=.001f) return;
                    std::array<float,12> rows{}; source::composeAffine(kit.rows,location.rows.data(),rows.data());
                    if(fade<1.f) for(int row=0;row<3;++row) for(int axis=0;axis<3;++axis) {
                        rows[row*4+3]+=(1.f-fade)*rows[row*4+axis]*cache.detailCenters[m][subIndex][axis];
                        rows[row*4+axis]*=fade;
                    }
                    uint32_t shaderPart=sub.part&0xffffu;
                    if(m!=location.modules[2]) shaderPart|=1u<<24;
                    out.cityPackets.push_back({uint32_t(m),uint32_t(subIndex),item.id,location.kit,sub.part,shaderPart,
                        sub.material,location.seed,sub.firstIndex,sub.indexCount,rayOnly,
                        sub.material==29u || sub.material==36u,
                        sub.material==3u || sub.material==4u || sub.material==18u || sub.material==35u || sub.material==40u,rows});
                };
                for(const auto& item:group.visible) emit(item,false);
                for(const auto& item:group.rayOnly) emit(item,true);
            }
        }
        for(size_t i=0;i<out.cityPackets.size();++i) {
            const auto& p=out.cityPackets[i]; bool merge=false;
            if(!out.cityBatches.empty()) {
                auto& b=out.cityBatches.back(); const auto& first=out.cityPackets[b.first];
                merge=p.module==first.module && p.submesh==first.submesh && p.rayOnly==first.rayOnly &&
                      p.cutout==first.cutout && p.glassCandidate==first.glassCandidate && b.first+b.count==i;
                if(merge) ++b.count;
            }
            if(!merge) out.cityBatches.push_back({i,1});
        }
    }
    // No reordering: group only consecutive instances of the exact same source
    // submesh and material class. This is a safe candidate, not a GPU command.
    for(size_t i=0;i<out.packets.size();++i) {
        const auto& p=out.packets[i]; bool merge=false;
        if(!out.adjacentBatches.empty()) {
            auto& b=out.adjacentBatches.back(); const auto& first=out.packets[b.first];
            merge=p.world && first.world && p.mesh==first.mesh && p.submesh==first.submesh && p.cutout==first.cutout && p.glassCandidate==first.glassCandidate && b.first+b.count==i;
            if(merge) ++b.count;
        }
        if(!merge) out.adjacentBatches.push_back({i,1});
    }
    return true;
}
}
