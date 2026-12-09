#include "SelectionCertificate.hpp"
#include "../mac-film-mesh/FilmCamera.hpp"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <limits>
#include <stdexcept>
#include <string>
#include <vector>
using namespace macfilm::citycache;
static void check(bool ok,const char* why){if(!ok)throw std::runtime_error(why);}
struct SourceFrame {Frame frame;boo::scene::Evaluation eval;};
struct Test {
    std::shared_ptr<const Geometry> geometry;std::shared_ptr<const SelectionCertificate> cert;
    size_t cases=0,accepted=0,rejected=0,identityChanges=0,displacementChanges=0,conservativeFallbacks=0;
    SourceFrame evaluate(const boo::FrameContext& f,const boo::M1CameraState& c,uint32_t w,uint32_t h,bool trace){
        SourceFrame out;std::string e;boo::scene::EvaluationOptions o;o.aspect=float(w)/h;o.traceCity=trace;
        check(boo::scene::evaluate(geometry->catalog(),f,c,out.eval,e,o),e.c_str());check(geometry->prepare(out.eval,out.frame,e),e.c_str());return out;
    }
    void compare(const Frame& candidate,const boo::FrameContext& f,const boo::M1CameraState& c,uint32_t w,uint32_t h,bool trace){
        auto current=evaluate(f,c,w,h,trace);const auto& now=current.frame;bool same=candidate.instances.size()==now.instances.size()&&candidate.identities.size()==now.identities.size()&&candidate.skippedGlass==now.skippedGlass&&candidate.skippedCutout==now.skippedCutout&&candidate.skippedRay==now.skippedRay;double maxDisplacement=0;
        if(same)for(size_t i=0;i<now.instances.size();++i){const auto& a=candidate.instances[i];const auto& b=now.instances[i];const auto& ai=candidate.identities[i];const auto& bi=now.identities[i];
            if(ai.module!=bi.module||ai.submesh!=bi.submesh||ai.placement!=bi.placement||a.materialSlice!=b.materialSlice||a.buildingSeed!=b.buildingSeed||a.flags!=b.flags){same=false;break;}
            const auto& bounds=geometry->catalog().cityModules().modules[ai.module].bounds;double sum=0;
            for(int row=0;row<3;++row){double axis=std::abs(double(a.world[4*row+3])-b.world[4*row+3]);for(int k=0;k<3;++k)axis+=std::abs(double(a.world[4*row+k])-b.world[4*row+k])*std::max(std::abs(double(bounds[k])),std::abs(double(bounds[k+3])));sum+=axis*axis;}
            maxDisplacement=std::max(maxDisplacement,std::sqrt(sum));
        }
        const bool expected=same&&maxDisplacement<=.05;auto actual=cert->check(f,c,w,h,trace,candidate,.05);
        if(actual.compatible&&!expected){std::fprintf(stderr,"Unsafe pass time=%.9f size=%ux%u trace=%d reason=%s\n",double(f.samplePosition)/f.sampleRate,w,h,trace,actual.reason.c_str());throw std::runtime_error("City certificate passed an incompatible full source oracle");}
        if(same)check(actual.maxDisplacement>=maxDisplacement,"City L1 bound understated the full-source Euclidean bound");
        if(actual.compatible){++accepted;}
        else {check(!actual.reason.empty(),"Rejected certificate has no reason");++rejected;if(!same)++identityChanges;else ++displacementChanges;if(expected)++conservativeFallbacks;}
        ++cases;
    }
};
int main(int argc,char** argv){try{
    check(argc==2,"verify-certificate <assets>");std::string error;auto source=boo::scene::Catalog::load(argv[1],error);check(source.has_value(),error.c_str());
    auto catalog=std::make_shared<const boo::scene::Catalog>(std::move(*source));auto geometry=Geometry::create(catalog,error);check(bool(geometry),error.c_str());
    check(!SelectionCertificate::create({},error)&&!error.empty(),"Missing geometry certificate accepted");
    auto cert=SelectionCertificate::create(geometry,error);check(bool(cert),error.c_str());Test t{geometry,cert};
    constexpr double boundaries[]{36,45,82,90,100,150,175,195,245,275,295,301,335.5,338.5,341.5,342};
    for(double boundary:boundaries)for(bool trace:{false,true}){
        boo::FrameContext f{};f.samplePosition=int64_t(boundary*48000)-1;auto camera=macfilm::filmCamera(f.samplePosition);auto base=t.evaluate(f,camera,320,180,trace);
        for(int offset:{-800,-1,0,1,800}){auto q=f;q.samplePosition+=offset;t.compare(base.frame,q,camera,320,180,trace);}
        for(float offset:{-.04f,-.001f,.001f,.04f}){auto changed=camera;changed.eye[0]+=offset;changed.target[0]+=offset;t.compare(base.frame,f,changed,320,180,trace);}
        auto zoom=camera;zoom.fovYRadians+=.0005f;t.compare(base.frame,f,zoom,320,180,trace);t.compare(base.frame,f,camera,321,180,trace);
    }
    // Probe source-generated building LOD and per-detail fade thresholds on
    // either side using actual placement seeds, radii and both city kits.
    const auto& layout=catalog->cityModules();size_t thresholdCases=0,lodChanges=0,fadeChanges=0;
    for(uint32_t kit:{1u,2u}){
        std::vector<uint32_t> placements;for(uint32_t i=0;i<layout.placements.size();++i)if(layout.placements[i].kit==kit)placements.push_back(i);
        check(placements.size()>4,"Missing city placements");
        for(size_t pick:{size_t(0),placements.size()/2}){const auto& p=layout.placements[placements[pick]];const float scale=kit==2?.08f:1.f,units=kit==2?scale:.08f;
            const std::array<float,3> center{p.center[0]*scale+(kit==2?18.5f:0.f),p.center[1]*scale,p.center[2]*scale+(kit==2?60.f:0.f)};
            const float radius=p.radius*scale,phase=.94f+.12f*float(p.seed&255u)/255.f;
            for(int tier:{1,2}){
                const float end=(tier==1?120.f:350.f)*units*phase;
                // Include both the LOD threshold and the fade-to-omission cutoff.
                float lo=0,hi=end;for(int n=0;n<40;++n){float mid=(lo+hi)*.5f;if(boo::cityDetailScale(mid,units,p.seed,uint32_t(tier))>.001f)lo=mid;else hi=mid;}
                check(boo::selectCityModuleLod(end-.025f,units,p.seed)!=boo::selectCityModuleLod(end+.025f,units,p.seed),"LOD threshold grid did not cross the source rule");
                const float fadeCut=(lo+hi)*.5f;check(boo::cityDetailScale(fadeCut-.025f,units,p.seed,uint32_t(tier))>.001f&&boo::cityDetailScale(fadeCut+.025f,units,p.seed,uint32_t(tier))<=.001f,"Fade threshold grid did not cross source omission");
                for(float threshold:{end,fadeCut})for(bool trace:{false,true}){
                    boo::FrameContext f{};f.samplePosition=int64_t(kit==2?30:250)*48000;
                    auto make=[&](float d){boo::M1CameraState c{};c.eye[0]=center[0];c.eye[1]=center[1];c.eye[2]=center[2]-(radius+threshold+d);c.target[0]=center[0];c.target[1]=center[1];c.target[2]=center[2];return c;};
                    constexpr float offsets[]{-.025f,-.0001f,0.f,.0001f,.025f};
                    for(float a:offsets){auto camera=make(a);auto base=t.evaluate(f,camera,320,180,trace);for(float b:offsets){auto before=t.identityChanges;t.compare(base.frame,f,make(b),320,180,trace);++thresholdCases;if(t.identityChanges>before){if(threshold==end)++lodChanges;else ++fadeChanges;}}}
                }
            }
        }
    }
    // Probe left/right frustum planes around an actual placement's bounding
    // sphere. The source evaluator remains the oracle even when a chunk gate
    // makes a particular placement irrelevant.
    size_t frustumCases=0,frustumChanges=0;
    for(uint32_t kit:{1u,2u}){auto it=std::find_if(layout.placements.begin(),layout.placements.end(),[&](const auto& p){return p.kit==kit;});check(it!=layout.placements.end(),"Missing frustum placement");
        const auto& p=*it;const float scale=kit==2?.08f:1.f;const std::array<float,3> center{p.center[0]*scale+(kit==2?18.5f:0.f),p.center[1]*scale,p.center[2]*scale+(kit==2?60.f:0.f)};
        boo::FrameContext f{};f.samplePosition=int64_t(kit==2?30:250)*48000;const float z=20.f,tanX=std::tan(.92f*.5f)*(320.f/180.f),sideX=std::hypot(1.f,tanX),edge=z*tanX+(p.radius*scale+.1f)*sideX;
        for(float sign:{-1.f,1.f})for(bool trace:{false,true}){
            auto make=[&](float d){boo::M1CameraState c{};c.eye[0]=center[0]-sign*(edge+d);c.eye[1]=center[1];c.eye[2]=center[2]-z;c.target[0]=c.eye[0];c.target[1]=c.eye[1];c.target[2]=c.eye[2]+1;return c;};
            constexpr float offsets[]{-.025f,-.0001f,0.f,.0001f,.025f};
            auto targetInside=[&](const boo::M1CameraState& c){const float x=center[0]-c.eye[0],depth=center[2]-c.eye[2];return std::abs(x)<=depth*tanX+(p.radius*scale+.1f)*sideX;};
            check(targetInside(make(-.025f))!=targetInside(make(.025f)),"Frustum grid did not cross target source plane");
            for(float a:offsets){auto camera=make(a);auto base=t.evaluate(f,camera,320,180,trace);for(float b:offsets){auto before=t.identityChanges;t.compare(base.frame,f,make(b),320,180,trace);++frustumCases;if(t.identityChanges>before)++frustumChanges;}}
        }
    }
    // Explicitly exercise river/orbital interactive overrides, sample rates,
    // invalid data and refusal of unbounded transform tolerance.
    for(int sec:{86,298})for(int state=0;state<4;++state){boo::FrameContext f{};f.sampleRate=44100;f.samplePosition=int64_t(sec)*f.sampleRate;
        if(state==1)f.interactive.exploreActive=true;if(state==2)f.interactive.blendWeight=.5f;if(state==3)f.interactive.aovMode=1;
        auto c=macfilm::filmCamera(f.samplePosition,f.sampleRate);auto base=t.evaluate(f,c,320,180,false);t.compare(base.frame,f,c,320,180,false);
    }
    boo::FrameContext f{};f.samplePosition=105*48000;auto c=macfilm::filmCamera(f.samplePosition);auto base=t.evaluate(f,c,320,180,false);
    auto invalid=f;invalid.sampleRate=0;check(!cert->check(invalid,c,320,180,false,base.frame,.05).compatible,"Invalid source time accepted");
    check(!cert->check(f,c,0,180,false,base.frame,.05).compatible,"Invalid viewport accepted");check(!cert->check(f,c,320,180,false,base.frame,.051).compatible,"Unbounded displacement accepted");
    check(!cert->check(f,c,320,180,false,base.frame,std::numeric_limits<double>::quiet_NaN()).compatible,"Non-finite bound accepted");
    check(!cert->check(f,c,320,180,true,base.frame,.05).compatible,"Changed ray-only selection accepted");
    std::wstring borrowed=L"borrowed";invalid=f;invalid.transientNoticeText=&borrowed;check(!cert->check(invalid,c,320,180,false,base.frame,.05).compatible,"Borrowed frame pointer accepted");
    auto extreme=c;extreme.eye[0]=1e8f;check(!cert->check(f,extreme,320,180,false,base.frame,.05).compatible,"Unbounded camera was certified");
    extreme=c;extreme.eye[0]=std::numeric_limits<float>::quiet_NaN();check(!cert->check(f,extreme,320,180,false,base.frame,.05).compatible,"Non-finite camera was certified");
    auto broken=base.frame;check(!broken.instances.empty(),"No candidate city");broken.instances[0].buildingSeed^=1;check(!cert->check(f,c,320,180,false,broken,.05).compatible,"Modified source seed accepted");
    broken=base.frame;broken.instances[0].world[3]+=.1f;check(!cert->check(f,c,320,180,false,broken,.05).compatible,"Modified transform accepted");
    broken=base.frame;broken.instances[0].meshId=UINT32_MAX;check(!cert->check(f,c,320,180,false,broken,.05).compatible,"Wrong cached mesh reference accepted");
    broken=base.frame;broken.instances[0].worldToObject[0]=std::numeric_limits<float>::quiet_NaN();check(!cert->check(f,c,320,180,false,broken,.05).compatible,"Non-finite inverse accepted");
    broken=base.frame;check(!broken.batches.empty(),"No candidate city batches");broken.batches[0].vertexCount+=3;check(!cert->check(f,c,320,180,false,broken,.05).compatible,"Wrong batch geometry accepted");
    broken=base.frame;broken.batches[0].count=0;check(!cert->check(f,c,320,180,false,broken,.05).compatible,"Empty batch accepted");
    auto other=Geometry::create(catalog,error);check(bool(other),error.c_str());Frame otherFrame;check(other->prepare(base.eval,otherFrame,error),error.c_str());check(!cert->check(f,c,320,180,false,otherFrame,.05).compatible,"Frame from another geometry cache accepted");
    check(t.cases>500&&t.accepted>0&&t.rejected>0&&t.identityChanges>0&&lodChanges>0&&fadeChanges>0&&frustumChanges>0,"Insufficient boundary coverage");
    std::printf("PASS %zu source-oracle certificate comparisons: %zu accepted, %zu rejected (%zu selection/LOD, %zu displacement); %zu threshold and %zu frustum grid cases, 16 cue boundaries\n",t.cases,t.accepted,t.rejected,t.identityChanges,t.displacementChanges,thresholdCases,frustumCases);
    std::printf("Conservative fallbacks versus the Euclidean oracle: %zu; unsafe passes: 0\n",t.conservativeFallbacks);
    std::printf("Observed changed selections: %zu LOD, %zu fade cutoff, %zu frustum grid cases\n",lodChanges,fadeChanges,frustumChanges);
    return 0;
}catch(const std::exception& e){std::fprintf(stderr,"City certificate verification failed: %s\n",e.what());return 1;}}
