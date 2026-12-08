#include "CityLayout.hpp"
#include "../mac-film-mesh/TaipeiScene.hpp"
#include <algorithm>
#include <cmath>
#include <limits>
#include <map>
#include <tuple>

namespace macfilm::city {
bool Scene::load(const std::filesystem::path& root,std::string* error) {
    Scene next;
    if (!boo::loadBmesh(root/"meshes/shanghai_trestle.bmesh",next.shanghai,error) ||
        !boo::loadBmesh(root/"meshes/shenzhen_evtol.bmesh",next.shenzhen,error) ||
        !boo::loadBmesh(root/"meshes/taipei_101_hero.bmesh",next.taipei,error)) return false;
    next.shenzhenOriginalIndices=next.shenzhen.indices.size();
    next.taipeiOriginalIndices=next.taipei.indices.size();
    // Upstream explicitly has no Shanghai city-module conversion. Its authored
    // mesh remains intact; kits 1 and 2 use the exact original generator.
    boo::appendCityModules(next.layout,1,next.shenzhen);
    boo::appendCityModules(next.layout,2,next.taipei);
    next.detailCenters.resize(next.layout.modules.size());
    for(size_t m=0;m<next.layout.modules.size();++m) {
        const auto& mesh=next.layout.modules[m]; auto& centers=next.detailCenters[m]; centers.resize(mesh.submeshes.size());
        for(size_t j=0;j<mesh.submeshes.size();++j) {
            const auto& sub=mesh.submeshes[j]; if(!(sub.part>>16)) continue;
            std::array<float,3> lo,hi; lo.fill(std::numeric_limits<float>::max()); hi.fill(std::numeric_limits<float>::lowest());
            for(uint32_t i=0;i<sub.vertexCount;++i) for(int a=0;a<3;++a) {
                const float v=mesh.vertices[sub.firstVertex+i].positionMaterial[a]; lo[a]=std::min(lo[a],v); hi[a]=std::max(hi[a],v);
            }
            for(int a=0;a<3;++a) centers[j][a]=(lo[a]+hi[a])*.5f;
        }
    }
    std::map<std::tuple<uint32_t,int32_t,int32_t>,std::vector<uint32_t>> groups;
    for (uint32_t i=0;i<next.layout.placements.size();++i) {
        const auto& p=next.layout.placements[i]; groups[{p.kit,p.chunk[0],p.chunk[1]}].push_back(i);
    }
    for (auto& [key,indices] : groups) {
        auto& chunk=next.chunks.emplace_back(); chunk.kit=std::get<0>(key); chunk.placements=std::move(indices);
        std::array<float,3> lo,hi; lo.fill(std::numeric_limits<float>::max()); hi.fill(std::numeric_limits<float>::lowest());
        for (auto i:chunk.placements) for (int a=0;a<3;++a) {
            const auto& p=next.layout.placements[i]; lo[a]=std::min(lo[a],p.center[a]-p.radius); hi[a]=std::max(hi[a],p.center[a]+p.radius);
        }
        for (int a=0;a<3;++a) chunk.center[a]=(lo[a]+hi[a])*.5f;
        chunk.radius=std::hypot(hi[0]-lo[0],hi[1]-lo[1],hi[2]-lo[2])*.5f;
    }
    *this=std::move(next); return true;
}
std::array<float,12> kitTransform(uint32_t kit,float seconds) noexcept {
    std::array<float,12> rows{};
    const auto p=macfilm::taipeiPlacement(seconds);
    const float pos[3]{kit==2?p.x:0.f,kit==2?p.y:0.f,kit==2?p.z:0.f};
    boo::writeModelTransform(rows.data(),pos,0,0,0,kit==2?p.scale:1.f); return rows;
}
std::vector<Selected> Scene::select(const boo::M1CameraState& camera,float aspect,uint32_t kit,
                                    const std::array<float,12>& rows,bool trace) const {
    auto normalize=[](std::array<float,3>& v){ const float n=std::hypot(v[0],v[1],v[2]); for(float& x:v) x/=n; };
    std::array<float,3> f{},r{},u{};
    for(int i=0;i<3;++i) f[i]=camera.target[i]-camera.eye[i]; normalize(f);
    r={camera.up[1]*f[2]-camera.up[2]*f[1],camera.up[2]*f[0]-camera.up[0]*f[2],camera.up[0]*f[1]-camera.up[1]*f[0]}; normalize(r);
    u={f[1]*r[2]-f[2]*r[1],f[2]*r[0]-f[0]*r[2],f[0]*r[1]-f[1]*r[0]};
    const float ty=std::tan(camera.fovYRadians*.5f),tx=ty*aspect,sx=std::hypot(1.f,tx),sy=std::hypot(1.f,ty),scale=rows[0];
    auto relative=[&](const std::array<float,3>& c){ return std::array<float,3>{c[0]*scale+rows[3]-camera.eye[0],c[1]*scale+rows[7]-camera.eye[1],c[2]*scale+rows[11]-camera.eye[2]}; };
    auto inside=[&](const std::array<float,3>& p,float radius){
        auto dot=[&](const auto& a){ return p[0]*a[0]+p[1]*a[1]+p[2]*a[2]; };
        const float z=dot(f); return z+radius>=.1f && z-radius<=3200.f && std::abs(dot(r))<=z*tx+radius*sx && std::abs(dot(u))<=z*ty+radius*sy;
    };
    std::vector<Selected> result;
    for(const auto& chunk:chunks) {
        if(chunk.kit!=kit) continue;
        const auto center=relative(chunk.center); const float radius=chunk.radius*scale;
        const bool directChunk=inside(center,radius+.1f);
        if (!directChunk && (!trace || !inside(center,radius+256.f))) continue;
        for(auto i:chunk.placements) {
            const auto& p=layout.placements[i]; const auto d=relative(p.center); const float bounds=p.radius*scale;
            const bool direct=directChunk && inside(d,bounds+.1f);
            if (!direct && (!trace || !inside(d,bounds+256.f))) continue;
            const float distance=std::max(0.f,std::hypot(d[0],d[1],d[2])-bounds);
            const float units=kit==2 ? scale : .08f;
            const uint32_t lod=boo::selectCityModuleLod(distance,units,p.seed);
            result.push_back({i,p.modules[lod],lod,{1.f,boo::cityDetailScale(distance,units,p.seed,1),boo::cityDetailScale(distance,units,p.seed,2)},!direct});
        }
    }
    return result;
}
std::vector<Draw> Scene::draws(const std::vector<Selected>& selected,const std::array<float,12>& kit) const {
    std::vector<Draw> result;
    for (const auto& s:selected) {
        const auto& placement=layout.placements.at(s.placement); const auto& mesh=layout.modules.at(s.module);
        for (uint32_t subIndex=0;subIndex<mesh.submeshes.size();++subIndex) {
            const auto& sub=mesh.submeshes[subIndex]; const uint32_t tier=sub.part>>16;
            if(tier>2) continue;
            const float fade=s.detailScale[tier]; if(fade<=.001f) continue;
            Draw draw; draw.placement=s.placement; draw.module=s.module; draw.submesh=subIndex; draw.rayOnly=s.rayOnly;
            for(int row=0;row<3;++row) {
                for(int col=0;col<3;++col) draw.rows[row*4+col]=kit[row*4]*placement.rows[col]+kit[row*4+1]*placement.rows[4+col]+kit[row*4+2]*placement.rows[8+col];
                draw.rows[row*4+3]=kit[row*4]*placement.rows[3]+kit[row*4+1]*placement.rows[7]+kit[row*4+2]*placement.rows[11]+kit[row*4+3];
            }
            if(fade<1.f) {
                const auto& center=detailCenters.at(s.module).at(subIndex);
                for(int row=0;row<3;++row) for(int a=0;a<3;++a) {
                    draw.rows[row*4+3]+=(1.f-fade)*draw.rows[row*4+a]*center[a];
                    draw.rows[row*4+a]*=fade;
                }
            }
            result.push_back(draw);
        }
    }
    return result;
}
}
