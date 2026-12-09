#include "SceneSnapshot.hpp"
#include "../mac-film-mesh/CathedralScene.hpp"
#include "../mac-film-mesh/FilmCamera.hpp"
#include "../mac-film-mesh/OrchidPlanters.hpp"
#include "boo/m1_scene.hpp"
#include <cmath>
#include <stdexcept>

namespace macfilm::rays {
SceneSource::SceneSource(const std::filesystem::path& root) {
    std::string error;
    if (!boo::loadBmesh(root/"meshes/glass_orchid_hero.bmesh",orchid_,&error) ||
        !boo::loadBmesh(root/"meshes/enamel_cathedral.bmesh",cathedral_,&error))
        throw std::runtime_error(error);
}
bool SceneSource::snapshot(float seconds, Snapshot& out, std::string& error) const {
    out={}; error.clear();
    if(!std::isfinite(seconds) || seconds<90 || seconds>=245) {
        error="Ray scene covers only 90 <= seconds < 245"; return false;
    }
    auto append=[&](const boo::Bmesh& mesh, const boo::BmeshSubmesh& part,const float* m,uint32_t actor) {
        for(uint32_t i=0;i<part.indexCount;++i) {
            const float* p=mesh.vertices[mesh.indices[part.firstIndex+i]].positionMaterial;
            out.vertices.push_back({m[0]*p[0]+m[1]*p[1]+m[2]*p[2]+m[3],
                                    m[4]*p[0]+m[5]*p[1]+m[6]*p[2]+m[7],
                                    m[8]*p[0]+m[9]*p[1]+m[10]*p[2]+m[11],0});
            if(i%3==0) out.primitives.push_back({actor,part.part,part.material});
        }
    };
    float rows[12]; const auto camera=macfilm::filmCamera(static_cast<int64_t>(seconds*48000));
    for(const auto& part:orchid_.submeshes) {
        heroOrchidTransform(part.part,seconds,camera.revealOpen01,rows); append(orchid_,part,rows,0);
        if(planterOrchidsActive(seconds)) for(uint32_t plant=0;plant<2;++plant) {
            planterOrchidTransform(part.part,seconds,plant,rows); append(orchid_,part,rows,plant+1);
        }
    }
    for(const auto& part:cathedral_.submeshes) if(cathedralPartActive(part.part,seconds)) {
        const float translation[]{0,cathedralPartY(part.part,seconds),0};
        boo::writeModelTransform(rows,translation,0,0,0,1); append(cathedral_,part,rows,3);
    }
    if(out.vertices.empty() || out.vertices.size()!=out.primitives.size()*3) {
        out={}; error="Invalid ray scene geometry"; return false;
    }
    return true;
}
}
