#include "ScenePackets.hpp"
#include "../mac-film-mesh/FilmCamera.hpp"
#include "../mac-film-mesh/OrchidPlanters.hpp"
#include "../mac-film-mesh/ShenzhenScene.hpp"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <filesystem>
#include <limits>
#include <set>
#include <stdexcept>
#include <string>
namespace boo {
void startupReading(const std::filesystem::path&) {}
void startupAssetLoaded(const std::filesystem::path&) {}
bool sourceSelectionReference(uint32_t,uint32_t,float);
}
void sourceOrchidPose(const float*,uint32_t,float,float,float,float,float,float*);
namespace {
void check(bool ok,const char* s){if(!ok) throw std::runtime_error(s);}
bool same(const std::array<float,12>& a,const float* b) {
    for(int i=0;i<12;++i) if(!std::isfinite(a[i]) || std::abs(a[i]-b[i])>1e-5f) return false;
    return true;
}
}
int main(int argc,char** argv) { try {
    check(argc==2,"Usage: verify assets"); std::string error;
    auto invalid=boo::scene::Catalog::load(std::filesystem::path(argv[1])/"missing-dir",error);
    check(!invalid && !error.empty(),"Missing original assets did not fail");
    auto catalog=boo::scene::Catalog::load(argv[1],error); check(catalog.has_value(),error.c_str());
    check(catalog->meshes().size()==7,"Wrong source mesh count");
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
                    if(!p.world) { ++unresolved; unresolvedKinds.emplace(p.kit,p.part); continue; }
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
    check(total>100 && compared>100 && merged>100 && unresolved>0,"Insufficient coverage or hidden unsupported transforms");
    std::printf("PASS %zu sample/cue cases, %zu ordered source packets, %zu resolved transform comparisons, %zu adjacent merges, %zu explicit unresolved instances\n",cases,total,compared,merged,unresolved);
    std::printf("Unresolved (kit:part) in sampled original assets:");
    for(auto [kit,part]:unresolvedKinds) std::printf(" %u:%u",kit,part);
    std::printf("\nOriginal activation method was independently compiled for reference; unsupported generated scene content remains excluded\n"); return 0;
} catch(const std::exception& e) { std::fprintf(stderr,"Scene packet verification failed: %s\n",e.what()); return 1; } }
