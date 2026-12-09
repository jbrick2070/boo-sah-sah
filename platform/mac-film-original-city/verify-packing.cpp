#include "CityPacking.hpp"
#include "../mac-film-mesh/FilmCamera.hpp"
#include <cmath>
#include <cstdio>
#include <cstring>
#include <stdexcept>
static void check(bool x,const char* why) { if(!x) throw std::runtime_error(why); }
int main(int argc,char** argv) {try {
    check(argc==2,"verify-packing <assets>"); std::string error;
    auto catalog=boo::scene::Catalog::load(argv[1],error);check(catalog.has_value(),error.c_str());
    size_t cases=0,checked=0,ray=0;
    for(float time : {0.f,30.f,86.f,105.f,175.f,250.f,280.f,298.f,350.f}) for(bool trace : {false,true}) {
        boo::FrameContext frame{}; frame.samplePosition=int64_t(time*48000);auto camera=macfilm::filmCamera(frame.samplePosition);
        boo::scene::Evaluation eval;boo::scene::EvaluationOptions options;options.traceCity=trace;
        check(boo::scene::evaluate(*catalog,frame,camera,eval,error,options),error.c_str());
        macfilm::originalcity::Packed pack;check(macfilm::originalcity::pack(*catalog,eval,pack,error),error.c_str());
        size_t i=0,expectedRay=0,expectedGlass=0,expectedCut=0;
        for(const auto& p:eval.cityPackets) {
            if(p.rayOnly) {++expectedRay;continue;} if(p.glassCandidate){++expectedGlass;continue;} if(p.cutout){++expectedCut;continue;}
            check(i<pack.instances.size(),"Missing packed city instance");const auto& a=pack.instances[i];const auto& m=catalog->cityModules().modules[p.module];const auto& sub=m.submeshes[p.submesh];
            check(a.materialSlice==p.material && a.buildingSeed==p.seed && a.flags==p.shaderPart && pack.counts[i]==p.indexCount && a.meshId<pack.firstIndices.size(),"City metadata/order mismatch");
            for(int j=0;j<12;++j)check(a.world[j]==p.world[j],"City transform changed");
            for(int row=0;row<3;++row)for(int col=0;col<4;++col) {
                const float* w=a.world+row*4;float result=w[0]*a.worldToObject[col]+w[1]*a.worldToObject[4+col]+w[2]*a.worldToObject[8+col]+(col==3?w[3]:0.f);
                check(std::isfinite(result) && std::abs(result-(row==col?1.f:0.f))<.002f,"Bad inverse city transform");
            }
            const auto offset=pack.firstIndices[a.meshId];check(uint64_t(offset)+p.indexCount<=pack.indices.size(),"Packed city index range");
            for(uint32_t j=0;j<p.indexCount;++j) {
                auto index=pack.indices[offset+j];check(index<pack.vertices.size(),"Packed vertex out of range");
                check(std::memcmp(&pack.vertices[index],&m.vertices[m.indices[sub.firstIndex+j]],sizeof(boo::BmeshVertex))==0,"Packed city vertex or topology changed");
            }
            ++i;++checked;
        }
        check(i==pack.instances.size() && pack.counts.size()==i && pack.skippedRay==expectedRay && pack.skippedGlass==expectedGlass && pack.skippedCutout==expectedCut,"City filtering or packet count mismatch");
        size_t cursor=0;
        for(const auto& b:pack.batches) {check(b.first==cursor && b.count>0 && b.first+b.count<=pack.instances.size(),"City batch range");for(size_t j=b.first;j<b.first+b.count;++j)check(pack.instances[j].meshId==pack.instances[b.first].meshId && pack.counts[j]==b.vertexCount,"City batch mixed submeshes");cursor+=b.count;}
        check(cursor==pack.instances.size(),"City batch coverage");ray+=expectedRay;++cases;
        if(!eval.cityPackets.empty()) {
            auto invalid=eval; auto it=std::find_if(invalid.cityPackets.begin(),invalid.cityPackets.end(),[](const auto& p){return !p.rayOnly&&!p.glassCandidate&&!p.cutout;});
            if(it!=invalid.cityPackets.end()) {
                it->firstIndex++; check(!macfilm::originalcity::pack(*catalog,invalid,pack,error)&&!error.empty()&&pack.instances.empty(),"Invalid source range did not clear output");
                *it=*std::find_if(eval.cityPackets.begin(),eval.cityPackets.end(),[](const auto& p){return !p.rayOnly&&!p.glassCandidate&&!p.cutout;});it->shaderPart^=1u<<24;
                check(!macfilm::originalcity::pack(*catalog,invalid,pack,error)&&!error.empty()&&pack.instances.empty(),"Invalid source LOD flag did not clear output");
                *it=*std::find_if(eval.cityPackets.begin(),eval.cityPackets.end(),[](const auto& p){return !p.rayOnly&&!p.glassCandidate&&!p.cutout;});it->world.fill(0);
                check(!macfilm::originalcity::pack(*catalog,invalid,pack,error)&&!error.empty()&&pack.instances.empty(),"Singular transform did not clear output");
                *it=*std::find_if(eval.cityPackets.begin(),eval.cityPackets.end(),[](const auto& p){return !p.rayOnly&&!p.glassCandidate&&!p.cutout;});it->glassCandidate=true;
                check(macfilm::originalcity::pack(*catalog,invalid,pack,error) && pack.skippedGlass==expectedGlass+1,"Glass fallback was not excluded");
                it->glassCandidate=false;it->cutout=true;
                check(macfilm::originalcity::pack(*catalog,invalid,pack,error) && pack.skippedCutout==expectedCut+1,"Cutout fallback was not excluded");
            }
        }
    }
    check(cases==18 && checked>1000 && ray>0,"Insufficient source city coverage");
    printf("PASS %zu city cue/ray cases, %zu packed source instances, %zu ray-only excluded; source geometry, flags, seed, inverse, batches, invalid/singular and material fallback checked\n",cases,checked,ray);
    return 0;
} catch(const std::exception& e) {fprintf(stderr,"City packing failed: %s\n",e.what());return 1;} }
