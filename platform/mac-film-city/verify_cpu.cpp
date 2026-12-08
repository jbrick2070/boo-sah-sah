#include "CityLayout.hpp"
#include <algorithm>
#include <bit>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <limits>

namespace boo { void startupReading(const std::filesystem::path&) {} void startupAssetLoaded(const std::filesystem::path&) {} }
static void check(bool ok,const char* message) { if(!ok) { std::fprintf(stderr,"FAIL: %s\n",message); std::exit(1); } }
static std::pair<uint64_t,size_t> heroHash(const boo::Bmesh& mesh,uint32_t kit) {
    uint64_t hash=14695981039346656037ull; size_t count=0;
    for(const auto& sub:mesh.submeshes) {
        if (kit==1 ? sub.part<100 : sub.part!=0) continue;
        count+=sub.indexCount;
        for(uint32_t i=0;i<sub.indexCount;++i) for(auto word:std::bit_cast<std::array<uint32_t,16>>(mesh.vertices[mesh.indices[sub.firstIndex+i]])) hash=(hash^word)*1099511628211ull;
    }
    return {hash,count};
}
int main(int argc,char** argv) {
    check(argc==2,"asset directory required");
    const std::filesystem::path root(argv[1]);
    boo::Bmesh originals[2]; std::string error;
    check(boo::loadBmesh(root/"meshes/shenzhen_evtol.bmesh",originals[0],&error),"Shenzhen load");
    check(boo::loadBmesh(root/"meshes/taipei_101_hero.bmesh",originals[1],&error),"Taipei load");
    const auto heroes1=heroHash(originals[0],1),heroes2=heroHash(originals[1],2);
    const auto before1=originals[0].indices.size(),before2=originals[1].indices.size();
    originals[0]={}; originals[1]={};
    macfilm::city::Scene scene;
    check(scene.load(root,&error),error.c_str());
    size_t counts[3]{}; for(const auto& p:scene.layout.placements) { check(p.kit<3,"invalid kit"); ++counts[p.kit]; }
    check(counts[0]==0 && counts[1]==777 && counts[2]==4207,"authored placement counts differ from upstream tests");
    check(heroHash(scene.shenzhen,1)==heroes1 && heroHash(scene.taipei,2)==heroes2,"hero geometry changed during city extraction");
    check(scene.shenzhen.indices.size()<before1 && scene.taipei.indices.size()<before2,"expected converted blocks were not compacted");
    for(float units : {1.f,.08f}) for(uint32_t seed : {0u,93u,255u}) for(uint32_t tier : {1u,2u}) {
        const float end=(tier==1?120.f:350.f)*units*(.94f+.12f*float(seed)/255.f);
        check(boo::selectCityModuleLod(end*.999f,units,seed)==tier-1 && boo::selectCityModuleLod(end*1.001f,units,seed)==tier,"LOD boundary");
        check(std::abs(boo::cityDetailScale(end*.91f,units,seed,tier)-.5f)<.001f,"detail fade midpoint");
    }
    for(uint32_t kit : {1u,2u}) {
        const float time=kit==1?250.f:12.f;
        const auto camera=boo::evaluateShowCamera(boo::ShowVisualMode::FullFilm360s,int64_t(time*48000),48000);
        const auto rows=macfilm::city::kitTransform(kit,time);
        const auto visible=scene.select(camera,16.f/9.f,kit,rows,false);
        const auto traced=scene.select(camera,16.f/9.f,kit,rows,true);
        const auto again=scene.select(camera,16.f/9.f,kit,rows,false);
        check(!visible.empty() && traced.size()>=visible.size() && again.size()==visible.size(),"city selection empty or unstable");
        for(size_t i=0;i<visible.size();++i) {
            check(!visible[i].rayOnly && visible[i].placement==again[i].placement && visible[i].module==again[i].module && visible[i].lod==again[i].lod,"selection nondeterministic");
            check(visible[i].module==scene.layout.placements[visible[i].placement].modules[visible[i].lod],"selected wrong LOD module");
        }
        const auto draws=scene.draws(visible,rows); check(!draws.empty(),"no city draws");
        for(const auto& draw:draws) for(float v:draw.rows) check(std::isfinite(v),"invalid instance transform");
        // Exercise mid-fade explicitly even when this particular camera does
        // not land inside a detail transition range.
        auto fadeSelection=visible;
        for(auto& s:fadeSelection) { s.module=scene.layout.placements[s.placement].modules[0]; s.detailScale={1.f,.5f,.5f}; }
        const auto fadeDraws=scene.draws(fadeSelection,rows);
        size_t faded=0;
        for(const auto& d:fadeDraws) {
            const auto& mesh=scene.layout.modules[d.module]; const auto& sub=mesh.submeshes[d.submesh];
            if(!(sub.part>>16)) continue;
            const auto it=std::find_if(fadeSelection.begin(),fadeSelection.end(),[&](const auto& s){return s.placement==d.placement;});
            check(it!=fadeSelection.end(),"draw has no selected placement");
            const float fade=it->detailScale[sub.part>>16];
            if(fade>=.999f) continue;
            ++faded;
            std::array<float,3> lo,hi; lo.fill(std::numeric_limits<float>::max()); hi.fill(std::numeric_limits<float>::lowest());
            for(uint32_t v=0;v<sub.vertexCount;++v) for(int axis=0;axis<3;++axis) {
                const float x=mesh.vertices[sub.firstVertex+v].positionMaterial[axis]; lo[axis]=std::min(lo[axis],x); hi[axis]=std::max(hi[axis],x);
            }
            const auto& p=scene.layout.placements[d.placement];
            for(int axis=0;axis<3;++axis) {
                const float baseTranslation=rows[axis*4]*p.rows[3]+rows[axis*4+1]*p.rows[7]+rows[axis*4+2]*p.rows[11]+rows[axis*4+3];
                float original=baseTranslation,shrunk=d.rows[axis*4+3];
                for(int col=0;col<3;++col) {
                    const float basis=rows[axis*4]*p.rows[col]+rows[axis*4+1]*p.rows[4+col]+rows[axis*4+2]*p.rows[8+col];
                    const float center=(lo[col]+hi[col])*.5f;
                    original+=basis*center; shrunk+=d.rows[axis*4+col]*center;
                    check(std::abs(d.rows[axis*4+col]-basis*fade)<1e-5f,"detail fade basis");
                }
                check(std::abs(original-shrunk)<.0002f+1e-6f*std::abs(original),"detail fade moved its anchor");
            }
        }
        check(faded>0,"camera did not exercise detail fades");
        std::printf("kit %u: %zu placements, %zu visible, %zu incl. ray-only, %zu submesh draws\n",kit,counts[kit],visible.size(),traced.size(),draws.size());
    }
    std::printf("Shanghai: authored geometry retained, no source city-module generation\n");
    std::printf("Shared original generation, hero preservation, LOD boundaries and deterministic selections passed\n");
}
