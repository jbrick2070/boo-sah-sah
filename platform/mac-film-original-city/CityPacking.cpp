#include "CityPacking.hpp"
#include <limits>
#include <map>
#include <stdexcept>
#include <utility>
namespace macfilm::originalcity {
bool pack(const boo::scene::Catalog& catalog,const boo::scene::Evaluation& evaluation,Packed& out,std::string& error) {
    out={}; error.clear();
    try {
        const auto& layout=catalog.cityModules();
        std::map<uint32_t,std::pair<uint32_t,uint32_t>> moduleBases;
        std::map<std::pair<uint32_t,uint32_t>,uint32_t> ids;
        auto fail=[](const char* s){throw std::runtime_error(s);};
        for(const auto& p:evaluation.cityPackets) {
            if(p.rayOnly) {++out.skippedRay; continue;}
            if(p.glassCandidate) {++out.skippedGlass; continue;}
            if(p.cutout) {++out.skippedCutout; continue;}
            if(p.module>=layout.modules.size() || p.placement>=layout.placements.size()) fail("Invalid city source module or placement");
            const auto& m=layout.modules[p.module];
            if(p.submesh>=m.submeshes.size()) fail("Invalid city source submesh");
            const auto& sub=m.submeshes[p.submesh]; const auto& place=layout.placements[p.placement];
            const uint32_t sourceShaderPart=(sub.part&0xffffu) | (p.module!=place.modules[2] ? 1u<<24 : 0u);
            if(sub.firstIndex!=p.firstIndex || sub.indexCount!=p.indexCount || sub.material!=p.material || sub.part!=p.sourcePart || p.shaderPart!=sourceShaderPart || place.seed!=p.seed || place.kit!=p.kit || std::find(place.modules.begin(),place.modules.end(),p.module)==place.modules.end() || uint64_t(sub.firstIndex)+sub.indexCount>m.indices.size()) fail("City packet metadata mismatch");
            auto b=moduleBases.find(p.module);
            if(b==moduleBases.end()) {
                if(out.vertices.size()+m.vertices.size()>UINT32_MAX || out.indices.size()+m.indices.size()>UINT32_MAX) fail("City packed geometry exceeds 32-bit indices");
                auto vb=uint32_t(out.vertices.size()),ib=uint32_t(out.indices.size());
                out.vertices.insert(out.vertices.end(),m.vertices.begin(),m.vertices.end());
                for(auto index:m.indices) {if(index>=m.vertices.size()) fail("City source index out of range"); out.indices.push_back(index+vb);}
                b=moduleBases.emplace(p.module,std::pair{vb,ib}).first;
            }
            auto key=std::pair{p.module,p.submesh}; auto it=ids.find(key);
            if(it==ids.end()) {auto id=uint32_t(out.firstIndices.size()); out.firstIndices.push_back(b->second.second+sub.firstIndex); it=ids.emplace(key,id).first;}
            DrawConstants dc{}; std::copy(p.world.begin(),p.world.end(),dc.rows); dc.mat=p.material; dc.part=p.shaderPart;
            InstanceData inst{}; if(!fillInstanceData(dc,it->second,p.seed,inst)) fail("City transform cannot be inverted");
            if(out.instances.size()>=UINT32_MAX) fail("Too many city instances");
            uint32_t position=uint32_t(out.instances.size()); out.instances.push_back(inst); out.counts.push_back(sub.indexCount);
            if(!out.batches.empty() && out.batches.back().module==p.module && out.batches.back().submesh==p.submesh && out.batches.back().first+out.batches.back().count==position) ++out.batches.back().count;
            else out.batches.push_back({position,1,sub.indexCount,p.module,p.submesh});
        }
        return true;
    } catch(const std::exception& e) {out={}; error=e.what(); return false;}
}
}
