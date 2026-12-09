#include "ScenePackets.hpp"
#include "../mac-film-city/CityLayout.hpp"
#include "../mac-film-mesh/FilmCamera.hpp"
#include "../mac-film-mesh/OrchidPlanters.hpp"
#include "../mac-film-mesh/ShenzhenScene.hpp"
#include "../mac-film-mesh/SanctuaryScene.hpp"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <cstdio>
#include <filesystem>
#include <limits>
#include <set>
#include <stdexcept>
#include <string>
#include <tuple>
namespace boo {
void startupReading(const std::filesystem::path&) {}
void startupAssetLoaded(const std::filesystem::path&) {}
bool sourceSelectionReference(uint32_t,uint32_t,float);
void sourceTransformReference(uint32_t,uint32_t,const FrameContext&,float,const BakedPhysics&,float*);
uint32_t sourceSplitDamperReference(Bmesh&);
}
void sourceOrchidPose(const float*,uint32_t,float,float,float,float,float,float*);
namespace {
void check(bool ok,const char* s){if(!ok) throw std::runtime_error(s);}
bool sameMesh(const boo::Bmesh& a,const boo::Bmesh& b) {
    if(a.indices!=b.indices || a.vertices.size()!=b.vertices.size() || a.submeshes.size()!=b.submeshes.size() ||
       a.bounds!=b.bounds || a.proceduralFallback!=b.proceduralFallback || a.sourcePayloadCrc!=b.sourcePayloadCrc) return false;
    if(!a.vertices.empty() && std::memcmp(a.vertices.data(),b.vertices.data(),a.vertices.size()*sizeof(boo::BmeshVertex))) return false;
    for(size_t i=0;i<a.submeshes.size();++i) {
        const auto& x=a.submeshes[i]; const auto& y=b.submeshes[i];
        if(x.firstIndex!=y.firstIndex || x.indexCount!=y.indexCount || x.material!=y.material || x.part!=y.part ||
           x.firstVertex!=y.firstVertex || x.vertexCount!=y.vertexCount) return false;
    }
    return true;
}
bool same(const std::array<float,12>& a,const float* b) {
    for(int i=0;i<12;++i) if(!std::isfinite(a[i]) || std::abs(a[i]-b[i])>1e-5f) return false;
    return true;
}
}
int main(int argc,char** argv) { try {
    check(argc==12,"Usage: verify assets missing corrupt incomplete nonfinite no-basin bad-basin no-damper bad-damper incomplete-damper nonfinite-damper"); std::string error;
    auto invalid=boo::scene::Catalog::load(std::filesystem::path(argv[1])/"missing-dir",error);
    check(!invalid && !error.empty(),"Missing original assets did not fail");
    auto catalog=boo::scene::Catalog::load(argv[1],error); check(catalog.has_value(),error.c_str());
    check(catalog->meshes().size()==8 && catalog->basinReplaced() && catalog->removedGroundSubmeshes()==2 && catalog->damperTriangles()>0,"Taipei basin/damper source preparation failed");
    check(catalog->damperMechanism() && catalog->damperDiagnostic().empty(),"Original baked damper mechanism did not load");
    std::printf("Taipei prep: %zu source mesh records, %zu ground submeshes replaced, %u damper triangles, %zu generated city placements/%zu modules\n",catalog->meshes().size(),catalog->removedGroundSubmeshes(),catalog->damperTriangles(),catalog->cityModules().placements.size(),catalog->cityModules().modules.size());
    // Reconstruct the original Windows load ordering with the real source
    // city generator and a separately compiled, unchanged damper split.
    boo::Bmesh referenceShenzhen,referenceTaipei,referenceRelief;
    check(boo::loadBmesh(std::filesystem::path(argv[1])/"meshes/shenzhen_evtol.bmesh",referenceShenzhen,&error),"Reference Shenzhen failed to load");
    check(boo::loadBmesh(std::filesystem::path(argv[1])/"meshes/taipei_101_hero.bmesh",referenceTaipei,&error),"Reference Taipei failed to load");
    check(boo::loadBmesh(std::filesystem::path(argv[1])/"meshes/taipei_basin_relief.bmesh",referenceRelief,&error),"Reference basin failed to load");
    boo::CityModuleLayout referenceCity;
    boo::appendCityModules(referenceCity,1,referenceShenzhen);
    boo::appendCityModules(referenceCity,2,referenceTaipei);
    check(referenceTaipei.sourcePayloadCrc==0x252bd557u && referenceRelief.submeshes.size()==1 && referenceRelief.submeshes[0].part==6 && referenceRelief.submeshes[0].material==19,"Reference basin guard failed");
    const auto removed=std::erase_if(referenceTaipei.submeshes,[](const auto& p){return p.part==6 && (p.material==2 || p.material==19);});
    const auto damperTriangles=boo::sourceSplitDamperReference(referenceTaipei);
    check(removed==catalog->removedGroundSubmeshes() && damperTriangles==catalog->damperTriangles(),"Source basin or damper counts differ");
    const auto findMesh=[&](const char* name)->const boo::scene::Mesh& {
        auto it=std::find_if(catalog->meshes().begin(),catalog->meshes().end(),[&](const auto& m){return m.name==name;});
        check(it!=catalog->meshes().end(),"Expected prepared mesh missing"); return *it;
    };
    check(sameMesh(findMesh("shenzhen_evtol").data,referenceShenzhen),"Prepared Shenzhen geometry differs from source generator");
    check(sameMesh(findMesh("taipei_101_hero").data,referenceTaipei),"Prepared Taipei geometry/ranges differ from source split");
    check(sameMesh(findMesh("taipei_basin_relief").data,referenceRelief) && referenceRelief.indices.size()/3==43200,"Prepared basin differs from original asset");
    // Source damper splitting intentionally leaves unused index slots; validate
    // each draw range and its referenced material/part rather than assuming
    // submeshes cover the entire processed index buffer contiguously.
    for(const auto& mesh:catalog->meshes()) for(const auto& sub:mesh.data.submeshes) {
        check(sub.indexCount>0 && sub.indexCount%3==0 && uint64_t(sub.firstIndex)+sub.indexCount<=mesh.data.indices.size() &&
              uint64_t(sub.firstVertex)+sub.vertexCount<=mesh.data.vertices.size(),"Prepared source draw range is invalid");
        for(uint32_t i=0;i<sub.indexCount;++i) {
            const auto index=mesh.data.indices[sub.firstIndex+i];
            check(index>=sub.firstVertex && index<uint64_t(sub.firstVertex)+sub.vertexCount,"Prepared draw references wrong vertex range");
            const auto& v=mesh.data.vertices[index];
            check(v.positionMaterial[3]==float(sub.material) && v.normalPart[3]==float(sub.part),"Prepared vertex material/part tag differs from draw");
        }
    }
    const auto& actualCity=catalog->cityModules();
    check(actualCity.modules.size()==referenceCity.modules.size() && actualCity.placements.size()==referenceCity.placements.size() && actualCity.streetLamps.size()==referenceCity.streetLamps.size(),"City catalog counts differ from source generator");
    for(size_t i=0;i<actualCity.modules.size();++i) check(sameMesh(actualCity.modules[i],referenceCity.modules[i]),"City module geometry differs from source generator");
    for(size_t i=0;i<actualCity.placements.size();++i) {
        const auto& a=actualCity.placements[i]; const auto& b=referenceCity.placements[i];
        check(a.kit==b.kit && a.part==b.part && a.seed==b.seed && a.modules==b.modules && a.rows==b.rows && a.center==b.center && a.radius==b.radius && a.chunk==b.chunk,"City placement differs from source generator");
    }
    for(size_t i=0;i<actualCity.streetLamps.size();++i) {
        const auto& a=actualCity.streetLamps[i]; const auto& b=referenceCity.streetLamps[i];
        check(a.kit==b.kit && a.seed==b.seed && a.rows==b.rows,"City lamp source differs");
    }
    auto reliefIt=std::find_if(catalog->meshes().begin(),catalog->meshes().end(),[](const auto& m){return m.name=="taipei_basin_relief";});
    auto taipeiIt=std::find_if(catalog->meshes().begin(),catalog->meshes().end(),[](const auto& m){return m.name=="taipei_101_hero";});
    check(reliefIt+1==taipeiIt,"Basin was not ordered before Taipei kit as in Windows");
    std::printf("Source preparation: all compacted vertices/indices/submesh ranges, %zu modules, %zu placements and %zu lamp records matched\n",actualCity.modules.size(),actualCity.placements.size(),actualCity.streetLamps.size());
    check(catalog->irisMechanism() && catalog->irisDiagnostic().empty(),"Original baked iris mechanism did not load");
    boo::FrameContext f{}; f.sampleRate=48000; boo::scene::Evaluation result; size_t cases=0,total=0,unresolved=0,merged=0,compared=0;
    std::set<std::pair<uint32_t,uint32_t>> unresolvedKinds;
    const int64_t rate=f.sampleRate;
    const std::array<int64_t,35> samples{
        0,30*rate,30*rate+rate/2-1,30*rate+rate/2,45*rate-1,45*rate,
        82*rate-1,82*rate,86*rate,90*rate-1,90*rate,100*rate-1,100*rate,
        150*rate-1,150*rate,175*rate,195*rate-1,195*rate,196*rate,
        245*rate-1,245*rate,250*rate,275*rate-1,275*rate,295*rate-1,295*rate,
        301*rate-1,301*rate,335*rate+rate/2-1,335*rate+rate/2,
        338*rate+rate/2-1,338*rate+rate/2,341*rate+rate*8/10-1,341*rate+rate*8/10,359*rate};
    for(auto sample:samples) {
        f.samplePosition=sample; auto camera=macfilm::filmCamera(sample);
        check(boo::scene::evaluate(*catalog,f,camera,result,error),error.c_str());
        const float t=float(double(sample)/rate); bool river=sample>=82*rate && sample<90*rate, orbital=sample>=295*rate && sample<301*rate;
        check(result.river==river && result.orbital==orbital && !result.complete,"Insert route or completeness flag mismatch");
        for(uint32_t kit=0;kit<7;++kit) for(uint32_t part=0;part<250;++part)
            check(boo::scene::sourceFullFilmPartActive(kit,part,t)==boo::sourceSelectionReference(kit,part,t),"Portable source selection mismatch");
        check(std::abs(result.sceneTime-(river?t-36.f:t))<1e-4f,"Scene time mismatch");
        size_t index=0; const bool terrace=!river && !(t>=245 && t<275) && t<338.5f;
        for(size_t m=0;m<catalog->meshes().size();++m) {
            const auto& mesh=catalog->meshes()[m];
            for(size_t s=0;s<mesh.data.submeshes.size();++s) {
                const auto& sub=mesh.data.submeshes[s];
                bool active=!orbital && (river ? mesh.kit==0 : boo::sourceSelectionReference(mesh.kit,sub.part,t));
                if(!active) continue;
                uint32_t actors=mesh.kit==3 && terrace ? 3 : 1;
                for(uint32_t actor=0;actor<actors;++actor) {
                    check(index<result.packets.size(),"Missing source packet"); auto& p=result.packets[index++];
                    check(p.mesh==m && p.submesh==s && p.kit==mesh.kit && p.part==sub.part && p.material==sub.material && p.actor==actor && p.firstIndex==sub.firstIndex && p.indexCount==sub.indexCount,"Packet source mapping or order differs");
                    check(p.cutout==(sub.material==29 || sub.material==36),"Cutout classification mismatch");
                    check(p.glassCandidate==(sub.material==3||sub.material==4||sub.material==18||sub.material==35||sub.material==40),"Glass classification mismatch");
                    if(!p.world) { check(p.transformIssue!=boo::scene::TransformIssue::None,"Unresolved packet lacks reason"); ++unresolved; unresolvedKinds.emplace(p.kit,p.part); continue; }
                    check(p.transformIssue==boo::scene::TransformIssue::None,"Resolved packet carries a failure");
                    if(mesh.kit==3) {
                        float ref[12];
                        if(actor==0) macfilm::heroOrchidTransform(sub.part,t,camera.revealOpen01,ref);
                        else macfilm::planterOrchidTransform(sub.part,t,actor-1,ref);
                        check(same(*p.world,ref),"Orchid actor transform differs from existing raster adapter"); ++compared;
                    } else if(mesh.kit==1 && (sub.part<20 || (sub.part>=100 && sub.part<=125))) {
                        float ref[12]; macfilm::shenzhenPartTransform(sub.part,result.sceneTime,ref);
                        check(same(*p.world,ref),"Shenzhen transform differs from existing raster adapter"); ++compared;
                    }
                }
            }
        }
        check(index==result.packets.size(),"Unexpected source packet");
        size_t cursor=0;
        for(auto b:result.adjacentBatches) {
            check(b.first==cursor && b.count>0 && b.first+b.count<=result.packets.size(),"Batch continuity failure");
            const auto& first=result.packets[b.first];
            for(size_t i=b.first+1;i<b.first+b.count;++i) {
                const auto& p=result.packets[i];
                check(first.world && p.world && p.mesh==first.mesh && p.submesh==first.submesh && p.cutout==first.cutout && p.glassCandidate==first.glassCandidate,"Unsafe batch merge"); ++merged;
            }
            cursor+=b.count;
        }
        check(cursor==result.packets.size(),"Batch coverage failure");
        total+=index; ++cases;
    }
    // Independent city adapter selection and transforms, reordered into the
    // original renderer's module/submesh/visible-then-ray-only emission order.
    macfilm::city::Scene cityReference;
    check(cityReference.load(argv[1],&error),error.c_str());
    size_t cityCases=0,cityChecks=0,rayChecks=0; float cityMaxError=0;
    for(float time : {0.f,48.f,82.f,86.f,90.f,105.f,196.f,244.999f,245.f,250.f,275.f,298.f,301.f,350.f})
        for(float aspect : {4.f/3.f,16.f/9.f,21.f/9.f}) for(bool trace : {false,true}) {
            f=boo::FrameContext{}; f.sampleRate=rate; f.samplePosition=static_cast<int64_t>(time*rate);
            auto camera=macfilm::filmCamera(f.samplePosition);
            boo::scene::EvaluationOptions options; options.aspect=aspect; options.traceCity=trace;
            check(boo::scene::evaluate(*catalog,f,camera,result,error,options),error.c_str());
            if(result.river || result.orbital || (result.activeKit!=1 && result.activeKit!=2)) {
                check(result.cityPackets.empty() && result.cityBatches.empty() && result.cityVisiblePlacements==0,"Insert emitted city modules");
                ++cityCases; continue;
            }
            auto rows=macfilm::city::kitTransform(result.activeKit,time);
            auto selected=cityReference.select(camera,aspect,result.activeKit,rows,trace);
            auto draws=cityReference.draws(selected,rows);
            std::stable_sort(draws.begin(),draws.end(),[](const auto& a,const auto& b){
                return std::tie(a.module,a.submesh,a.rayOnly)<std::tie(b.module,b.submesh,b.rayOnly);
            });
            check(result.cityVisiblePlacements==std::count_if(selected.begin(),selected.end(),[](const auto& s){return !s.rayOnly;}),"Visible city placement count differs");
            check(result.cityPackets.size()==draws.size(),"City draw count differs from independent adapter");
            for(size_t i=0;i<draws.size();++i) {
                const auto& expected=draws[i]; const auto& got=result.cityPackets[i];
                const auto& placement=cityReference.layout.placements[expected.placement];
                const auto& sub=cityReference.layout.modules[expected.module].submeshes[expected.submesh];
                const uint32_t shaderPart=(sub.part&0xffffu) | (expected.module!=placement.modules[2] ? 1u<<24 : 0u);
                check(got.module==expected.module && got.submesh==expected.submesh && got.placement==expected.placement && got.kit==placement.kit && got.rayOnly==expected.rayOnly && got.seed==placement.seed && got.sourcePart==sub.part && got.shaderPart==shaderPart && got.material==sub.material && got.firstIndex==sub.firstIndex && got.indexCount==sub.indexCount,"City packet mapping or emission order differs");
                check(got.cutout==(sub.material==29 || sub.material==36) && got.glassCandidate==(sub.material==3||sub.material==4||sub.material==18||sub.material==35||sub.material==40),"City material classes differ");
                for(int j=0;j<12;++j) { const float d=std::abs(got.world[j]-expected.rows[j]); cityMaxError=std::max(cityMaxError,d); check(std::isfinite(d) && d<0.0001f,"City world transform differs"); }
                check(trace || !got.rayOnly,"Unexpected ray-only packet"); rayChecks+=got.rayOnly; ++cityChecks;
            }
            size_t cursor=0;
            for(const auto& batch:result.cityBatches) {
                check(batch.first==cursor && batch.count>0 && batch.first+batch.count<=result.cityPackets.size(),"City batch coverage failure");
                const auto& first=result.cityPackets[batch.first];
                for(size_t i=batch.first+1;i<batch.first+batch.count;++i) {const auto& p=result.cityPackets[i]; check(p.module==first.module && p.submesh==first.submesh && p.rayOnly==first.rayOnly && p.cutout==first.cutout && p.glassCandidate==first.glassCandidate,"Unsafe city batch merge");}
                cursor+=batch.count;
            }
            check(cursor==result.cityPackets.size(),"City batches omitted packets"); ++cityCases;
        }
    check(cityChecks>1000 && rayChecks>0,"Insufficient generated city or ray-only coverage");
    f=boo::FrameContext{}; f.sampleRate=rate; f.samplePosition=48*rate;
    auto invalidCityCamera=macfilm::filmCamera(f.samplePosition);
    boo::scene::EvaluationOptions badCityOptions; badCityOptions.aspect=0.f;
    check(!boo::scene::evaluate(*catalog,f,invalidCityCamera,result,error,badCityOptions) && result.cityPackets.empty(),"Invalid city aspect accepted or stale output retained");
    badCityOptions.aspect=std::numeric_limits<float>::quiet_NaN();
    check(!boo::scene::evaluate(*catalog,f,invalidCityCamera,result,error,badCityOptions) && result.cityPackets.empty(),"Non-finite city aspect accepted");
    std::printf("PASS %zu city cue/aspect/trace cases, %zu ordered packets including %zu ray-only, independent adapter maximum matrix error %.8f\n",cityCases,cityChecks,rayChecks,cityMaxError);
    f=boo::FrameContext{}; f.sampleRate=rate;
    // Compare actual packet poses to a separately compiled copy of the exact
    // Windows poseOrchid routine under multiple user motion/edition settings.
    size_t originalPoseChecks=0;
    for(float t : {48.f,105.f,196.f,335.5f,350.f}) for(float scale : {0.f,.35f,1.f})
        for(auto edition : {boo::Edition::Family,boo::Edition::Midnight})
        for(auto quality : {boo::QualityPresetId::Balanced,boo::QualityPresetId::Experimental4K}) {
            f.samplePosition=static_cast<int64_t>(t*rate); f.motionScale=scale; f.edition=edition; f.qualityPreset=quality;
            auto camera=macfilm::filmCamera(f.samplePosition);
            check(boo::scene::evaluate(*catalog,f,camera,result,error),"Variant evaluation failed");
            const float movement=std::clamp(scale,0.f,1.f)*(edition==boo::Edition::Midnight ? 1.24f : 1.f)*
                                 (quality==boo::QualityPresetId::Experimental4K ? 1.28f : 1.f);
            for(const auto& packet:result.packets) if(packet.kit==3) {
                check(packet.world.has_value(),"Hero orchid transform unexpectedly unresolved");
                float base[12],expected[12],gust=0;
                if(packet.actor==0) {
                    float u=std::clamp((t-335.5f)/6.f,0.f,1.f),care=u*u*u*(u*(u*6.f-15.f)+10.f);
                    const float pos[]{.402f*care,5.85f-2.113f*care,5.5f+.735f*care};
                    boo::writeModelTransform(base,pos,-.10f-.08f*care,0,0,1.05f*(1.f-.962f*care));
                } else {
                    const uint32_t plant=packet.actor-1; const float side=plant ? 1.f : -1.f;
                    const float fade=std::clamp((338.5f-t)/3.f,0.f,1.f),size=(plant ? .50f : .62f)*fade;
                    const float hub[]{side*4.85f,2.86f-size*(-2.68f),7.02f};
                    boo::writeModelTransform(base,hub,-side*.46f,0,0,size);
                    const auto pos=boo::sanctuaryCourierPosition(t-(plant ? 0.f : 9.7f/4.f),boo::cityFlightMotion(f.reducedFlash,scale));
                    const float dx=pos[0]-4.85f,dz=pos[2]-7.02f,pulse=std::clamp(1.f-(dx*dx+dz*dz)/11.f,0.f,1.f);
                    gust=movement>0 ? (plant ? 1.f : .55f)*pulse*pulse*fade : 0.f;
                }
                const float side=packet.actor==2 ? 1.f : -1.f;
                sourceOrchidPose(base,packet.part,packet.actor ? 1.f : camera.revealOpen01,t,
                                 packet.actor ? .87f*movement : movement,packet.actor ? side*1.8f : 0.f,gust,expected);
                check(same(*packet.world,expected),"Packet transform disagrees with separately compiled Windows orchid pose");
                ++originalPoseChecks;
            }
        }
    check(originalPoseChecks>100,"Insufficient Windows pose variant coverage");
    std::printf("PASS %zu separately compiled Windows orchid-pose comparisons across motion, edition and quality variants\n",originalPoseChecks);
    f=boo::FrameContext{}; f.sampleRate=rate;
    f.samplePosition=86*rate; f.interactive.exploreActive=true;
    auto liveCamera=macfilm::filmCamera(f.samplePosition);
    check(boo::scene::evaluate(*catalog,f,liveCamera,result,error) && !result.river && result.activeKit==2,"Explore mode must suppress river insert");
    f.samplePosition=298*rate;
    check(boo::scene::evaluate(*catalog,f,liveCamera,result,error) && !result.orbital && !result.packets.empty(),"Explore mode must suppress orbital cutaway");
    f.interactive.exploreActive=false; f.interactive.aovMode=1;
    check(boo::scene::evaluate(*catalog,f,liveCamera,result,error) && !result.orbital,"AOV mode must suppress orbital cutaway");
    f=boo::FrameContext{}; f.sampleRate=rate;
    // Compare live director-controlled iris packets with the complete original
    // Windows transform method, compiled separately with the same baked data.
    size_t irisChecks=0; float maximumIrisError=0,maximumFallbackError=0;
    for(float t : {150.f,175.f,194.999f,275.f,320.f,335.5f}) for(float iris : {-1.f,0.f,.25f,.5f,.75f,1.f,2.f}) {
        f.samplePosition=static_cast<int64_t>(t*rate); f.moodIrisAngle=iris;
        auto camera=macfilm::filmCamera(f.samplePosition);
        check(boo::scene::evaluate(*catalog,f,camera,result,error),"Iris evaluation failed");
        size_t found=0;
        for(const auto& packet:result.packets) if(packet.kit==5 && packet.part>=220 && packet.part<=223) {
            check(packet.world && packet.transformIssue==boo::scene::TransformIssue::None,"Valid iris packet unresolved");
            float expected[12];
            boo::sourceTransformReference(5,packet.part,f,result.sceneTime,*catalog->irisMechanism(),expected);
            for(int i=0;i<12;++i) maximumIrisError=std::max(maximumIrisError,std::abs((*packet.world)[i]-expected[i]));
            check(same(*packet.world,expected),"Iris packet differs from full Windows source transform"); ++irisChecks; ++found;
            float mac[12];
            macfilm::microbialTransform(packet.part,result.sceneTime,*catalog->irisMechanism(),mac,iris);
            for(int i=0;i<12;++i) maximumFallbackError=std::max(maximumFallbackError,std::abs((*packet.world)[i]-mac[i]));
            check(same(*packet.world,mac),"Live iris differs from the Mac fallback draw");
        }
        check(found>=4,"Missing expected iris vane packets");
    }
    check(irisChecks>100,"Insufficient iris source/reference coverage");
    float neutralIris[12], invalidIris[12];
    macfilm::microbialTransform(220,175,*catalog->irisMechanism(),neutralIris);
    macfilm::microbialTransform(220,175,*catalog->irisMechanism(),invalidIris,std::numeric_limits<float>::quiet_NaN());
    check(std::equal(neutralIris,neutralIris+12,invalidIris),"Invalid fallback iris value did not restore neutral geometry");
    f.samplePosition=175*rate; f.moodIrisAngle=0.f; auto irisCamera=macfilm::filmCamera(f.samplePosition);
    check(boo::scene::evaluate(*catalog,f,irisCamera,result,error),"Closed iris evaluation failed");
    std::array<float,12> closed{}; bool haveClosed=false;
    for(const auto& p:result.packets) if(p.kit==5 && p.part==220 && p.world) { closed=*p.world; haveClosed=true; break; }
    f.moodIrisAngle=1.f; check(boo::scene::evaluate(*catalog,f,irisCamera,result,error),"Open iris evaluation failed");
    float movement=0;
    for(const auto& p:result.packets) if(p.kit==5 && p.part==220 && p.world) {
        for(int i=0;i<12;++i) movement=std::max(movement,std::abs((*p.world)[i]-closed[i])); break;
    }
    check(haveClosed && movement>.001f,"Director iris did not move the baked vane");
    // Construct partial and nonfinite fixtures from the real BPHY using the
    // shared writer; all test files live in a caller-owned temporary directory.
    auto incomplete=*catalog->irisMechanism();
    std::erase_if(incomplete.tracks,[](const auto& track){return track.name=="iris_vane_3";});
    check(boo::saveBakedPhysics(std::filesystem::path(argv[4])/"physics/iris_mechanism.bphys",incomplete,&error),"Could not create incomplete test mechanism");
    auto nonfinite=*catalog->irisMechanism();
    for(auto& track:nonfinite.tracks) if(track.name=="iris_vane_2") track.keys[0].rotation[0]=std::numeric_limits<float>::quiet_NaN();
    check(boo::saveBakedPhysics(std::filesystem::path(argv[5])/"physics/iris_mechanism.bphys",nonfinite,&error),"Could not create invalid pose fixture");
    for(int arg=2;arg<=5;++arg) {
        auto bad=boo::scene::Catalog::load(argv[arg],error);
        check(bad && !bad->irisMechanism() && !bad->irisDiagnostic().empty(),"Invalid or missing mechanism not reported");
        const char* expectedReason = arg==2 ? "missing" : (arg==3 ? "not a .bphys file" : (arg==4 ? "iris_vane_3" : "non-finite pose in iris_vane_2"));
        check(bad->irisDiagnostic().find(expectedReason)!=std::string::npos,"Iris diagnostic lost the specific load/validation reason");
        f.moodIrisAngle=.5f; f.samplePosition=175*rate;
        auto camera=macfilm::filmCamera(f.samplePosition);
        check(boo::scene::evaluate(*bad,f,camera,result,error),"Partial scene should still evaluate");
        size_t missing=0;
        for(const auto& packet:result.packets) if(packet.kit==5 && packet.part>=220 && packet.part<=223) {
            check(!packet.world && packet.transformIssue==boo::scene::TransformIssue::IrisMechanismUnavailable,"Missing mechanism emitted guessed vane transform"); ++missing;
        }
        check(missing>=4 && result.unresolvedTransforms>=missing && result.irisDiagnostic==bad->irisDiagnostic(),"Missing iris diagnostic was not propagated");
        f.samplePosition=48*rate;
        check(boo::scene::evaluate(*bad,f,camera,result,error) && result.irisDiagnostic.empty(),"Inactive iris reported a per-frame failure");
    }
    f.samplePosition=175*rate; f.moodIrisAngle=.25f;
    check(boo::scene::evaluate(*catalog,f,irisCamera,result,error),"Seek baseline failed");
    std::array<float,12> seekBaseline{}; bool haveSeek=false;
    for(const auto& p:result.packets) if(p.kit==5 && p.part==222 && p.world) { seekBaseline=*p.world; haveSeek=true; break; }
    f.samplePosition=320*rate; f.moodIrisAngle=.75f;
    check(boo::scene::evaluate(*catalog,f,macfilm::filmCamera(f.samplePosition),result,error),"Seek destination failed");
    f.samplePosition=175*rate; f.moodIrisAngle=.25f;
    check(boo::scene::evaluate(*catalog,f,irisCamera,result,error),"Seek return failed");
    bool seekMatch=false;
    for(const auto& p:result.packets) if(p.kit==5 && p.part==222 && p.world) { seekMatch=(*p.world==seekBaseline); break; }
    check(haveSeek && seekMatch,"Iris transform was not seek-deterministic");
    f.samplePosition=175*rate; f.moodIrisAngle=std::numeric_limits<float>::quiet_NaN();
    check(!boo::scene::evaluate(*catalog,f,irisCamera,result,error) && result.packets.empty() && !error.empty(),"Non-finite director input was accepted");
    std::printf("PASS %zu live iris transforms checked against original Windows and Mac fallback; max errors %.8f and %.8f; invalid data reported\n",irisChecks,maximumIrisError,maximumFallbackError);
    f=boo::FrameContext{}; f.sampleRate=rate;
    // Compare the split damper's pose with the complete original Windows
    // transform, across normal/reduced motion and dawn's kit placement.
    size_t damperChecks=0; float maxDamperError=0;
    for(float t:{0.f,48.f,105.f,175.f,275.f,335.5f,338.5f,350.f,359.f})
        for(float motion:{0.f,.35f,1.f}) for(bool reduced:{false,true}) {
            f.samplePosition=static_cast<int64_t>(t*rate); f.motionScale=motion; f.reducedFlash=reduced;
            auto camera=macfilm::filmCamera(f.samplePosition);
            check(boo::scene::evaluate(*catalog,f,camera,result,error),"Damper scene evaluation failed");
            size_t found=0;
            for(const auto& packet:result.packets) if(packet.kit==2 && packet.part==boo::kTaipeiDamperPart) {
                check(packet.world && packet.transformIssue==boo::scene::TransformIssue::None,"Valid damper packet unresolved");
                float expected[12]; boo::sourceTransformReference(2,boo::kTaipeiDamperPart,f,result.sceneTime,*catalog->damperMechanism(),expected);
                for(int i=0;i<12;++i) maxDamperError=std::max(maxDamperError,std::abs((*packet.world)[i]-expected[i]));
                check(same(*packet.world,expected),"Damper pose differs from Windows source"); ++found; ++damperChecks;
            }
            check(found>0,"Active damper packet absent");
        }
    check(damperChecks>=54,"Insufficient damper pose coverage");
    // Basin loader failure follows the source's intact-ground route; it must
    // report the failure, preserve preexisting ground and never emit relief.
    for(int arg=6;arg<=7;++arg) {
        auto fallback=boo::scene::Catalog::load(argv[arg],error);
        check(fallback && !fallback->basinReplaced() && fallback->removedGroundSubmeshes()==0 && !fallback->basinDiagnostic().empty(),"Missing/corrupt basin not reported");
        check(fallback->meshes().size()==7,"Unexpected mesh inventory after basin failure");
        auto main=std::find_if(fallback->meshes().begin(),fallback->meshes().end(),[](const auto& mesh){return mesh.name=="taipei_101_hero";});
        check(main!=fallback->meshes().end(),"Taipei absent after basin fallback");
        const auto legacy=std::count_if(main->data.submeshes.begin(),main->data.submeshes.end(),[](const auto& sub){return sub.part==6 && (sub.material==2 || sub.material==19);});
        check(legacy==2,"Source legacy ground not preserved after basin fallback");
    }
    auto missingTrack=*catalog->damperMechanism();
    std::erase_if(missingTrack.tracks,[](const auto& track){return track.name=="taipei_damper";});
    check(boo::saveBakedPhysics(std::filesystem::path(argv[10])/"physics/taipei_damper.bphys",missingTrack,&error),"Could not create incomplete damper fixture");
    auto nonfiniteDamper=*catalog->damperMechanism();
    for(auto& track:nonfiniteDamper.tracks) if(track.name=="taipei_damper") track.keys[0].rotation[0]=std::numeric_limits<float>::quiet_NaN();
    check(boo::saveBakedPhysics(std::filesystem::path(argv[11])/"physics/taipei_damper.bphys",nonfiniteDamper,&error),"Could not create non-finite damper fixture");
    for(int arg=8;arg<=11;++arg) {
        auto fallback=boo::scene::Catalog::load(argv[arg],error);
        check(fallback && !fallback->damperMechanism() && !fallback->damperDiagnostic().empty(),"Missing/corrupt damper not reported");
        f=boo::FrameContext{}; f.sampleRate=rate; f.samplePosition=175*rate;
        auto camera=macfilm::filmCamera(f.samplePosition);
        check(boo::scene::evaluate(*fallback,f,camera,result,error),"Scene failed after missing damper");
        size_t missing=0;
        for(const auto& packet:result.packets) if(packet.kit==2 && packet.part==boo::kTaipeiDamperPart) {
            check(!packet.world && packet.transformIssue==boo::scene::TransformIssue::DamperMechanismUnavailable,"Missing damper emitted guessed pose"); ++missing;
        }
        check(missing>0 && result.unresolvedTransforms>=missing && result.damperDiagnostic==fallback->damperDiagnostic(),"Damper failure not propagated");
        f.samplePosition=250*rate;
        check(boo::scene::evaluate(*fallback,f,camera,result,error) && result.damperDiagnostic.empty(),"Inactive damper reported per-frame failure");
    }
    std::printf("PASS %zu damper transforms against full Windows method, max error %.8f; missing/corrupt basin and missing/corrupt/incomplete/nonfinite damper behavior passed\n",damperChecks,maxDamperError);
    f=boo::FrameContext{}; f.sampleRate=rate;
    // Source's special Taipei generated-part rules are checked explicitly,
    // including rules absent from the seven raw authored mesh files.
    for(auto c : {std::array<int,4>{2,172,44,0}, {2,172,45,1}, {2,190,44,1}, {2,190,45,0},
                  {2,77,335,1}, {2,77,336,0}, {4,200,44,0}, {4,200,45,1},
                  {5,220,149,0}, {5,220,150,1}, {6,230,335,0}, {6,230,336,1}}) {
        check(boo::sourceSelectionReference(c[0],c[1],float(c[2]))==bool(c[3]),"Explicit source activation check failed");
    }
    f.samplePosition=196*rate; auto camera=macfilm::filmCamera(f.samplePosition);
    check(boo::scene::evaluate(*catalog,f,camera,result,error) && !result.packets.empty(),"Valid scene absent");
    f.samplePosition=360*rate;
    check(!boo::scene::evaluate(*catalog,f,camera,result,error) && result.packets.empty() && !error.empty(),"Invalid time kept stale packets");
    f.samplePosition=0; f.motionScale=std::numeric_limits<float>::quiet_NaN();
    check(!boo::scene::evaluate(*catalog,f,camera,result,error) && result.packets.empty(),"Nonfinite motion accepted");
    check(total>100 && compared>100 && merged>100 && unresolved==0,"Insufficient coverage or unexpected unresolved transforms");
    std::printf("PASS %zu sample/cue cases, %zu ordered source packets, %zu resolved transform comparisons, %zu adjacent merges, %zu explicit unresolved instances\n",cases,total,compared,merged,unresolved);
    std::printf("Unresolved (kit:part) in sampled original assets:");
    for(auto [kit,part]:unresolvedKinds) std::printf(" %u:%u",kit,part);
    std::printf("\nOriginal activation method was independently compiled for reference; unsupported generated scene content remains excluded\n"); return 0;
} catch(const std::exception& e) { std::fprintf(stderr,"Scene packet verification failed: %s\n",e.what()); return 1; } }
