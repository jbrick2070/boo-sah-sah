#define BOO_VEHICLE_TEST_LIBRARY
#include "verify.mm"
#include "../mac-film-city-motion/CityMotion.hpp"
int main(int argc,char** argv) { @autoreleasepool { try {
    ok(argc==3,"expected scratch and ray shader directories");std::string why;GPU gpu;gpu.d=MTLCreateSystemDefaultDevice();gpu.q=[gpu.d newCommandQueue];gpu.probe=gpu.pipeline(fs::path(argv[1])/"probe.metallib",@"probe");
    auto loaded=Catalog::load("assets",why);ok(bool(loaded),why.c_str());auto cat=std::make_shared<Catalog>(std::move(*loaded));
    auto base=makeFilmVehicles("en-US",true,why);ok(bool(base),why.c_str());auto motion=makeFilmVehicles("en-US",true,true,why);ok(bool(motion),why.c_str());
    macfilm::citymotion::Scene source;ok(macfilm::citymotion::Scene::create(source,why),why.c_str());
    auto atlas=Atlas::create(gpu.d,cat,motion,why);ok(bool(atlas),why.c_str());
    size_t totalSolid=0,isolated=0,shanghai=0,shenzhen=0;
    for(auto [seconds,mode] : {std::pair{86,0},std::pair{86,1},std::pair{245,0},std::pair{250,0},std::pair{274,0},std::pair{275,0}}){
        State s{};s.frame.samplePosition=int64_t(seconds)*48000;s.frame.motionScale=1;s.camera=macfilm::filmCamera(s.frame.samplePosition);
        if(mode){s.camera.eye[0]=-11.5f;s.camera.eye[1]=2;s.camera.eye[2]=40;s.camera.target[0]=-11.5f;s.camera.target[1]=0;s.camera.target[2]=57;s.camera.up[0]=0;s.camera.up[1]=1;s.camera.up[2]=0;s.camera.fovYRadians=.9f;}
        ok(evaluate(*cat,s.frame,s.camera,s.eval,why,{16.f/9,true}),why.c_str());std::vector<Packet> old;
        ok(base->packets(s.frame,s.eval,s.camera,16.f/9,old,why),why.c_str());ok(motion->packets(s.frame,s.eval,s.camera,16.f/9,s.gen,why),why.c_str());
        std::vector<macfilm::citymotion::Packet> emitted;ok(source.evaluate(s.frame,s.camera,16.f/9,emitted,why),why.c_str());
        std::vector<macfilm::citymotion::Packet> solids;for(const auto& p:emitted)if(!p.rasterOnly)solids.push_back(p);
        ok(s.gen.size()==old.size()+solids.size(),"Source solids absent or raster-only wake/traffic entered ray scene");
        for(size_t i=0;i<old.size();++i){const auto&a=old[i];const auto&b=s.gen[i];ok(a.mesh==b.mesh&&a.submesh==b.submesh&&a.actor==b.actor&&a.world==b.world,"Existing vehicle ordering changed");}
        for(size_t i=0;i<solids.size();++i){const auto& p=solids[i];const auto& q=s.gen[old.size()+i];const auto& mesh=source.meshes()[p.mesh];const auto& sub=mesh.submeshes[p.submesh];
            ok(q.submesh==p.submesh&&q.actor==p.actor&&q.part==sub.part&&q.material==sub.material&&!q.cutout&&!q.glassCandidate&&q.world&&*q.world==p.world&&mask(q.material)==1,"Ray solid differs from raster source identity or mask");
            const auto& target=motion->meshes().at(q.mesh).data;ok(target.sourcePayloadCrc==mesh.sourcePayloadCrc&&target.indices==mesh.indices&&target.vertices.size()==mesh.vertices.size()&&!std::memcmp(target.vertices.data(),mesh.vertices.data(),mesh.vertices.size()*sizeof(BmeshVertex)),"Ray mesh differs from source raster mesh");
            shanghai+=p.mesh==macfilm::citymotion::ShanghaiVessel;shenzhen+=p.mesh!=macfilm::citymotion::ShanghaiVessel;
        }
        std::vector<Packet> invalid;ok(!motion->packets(s.frame,s.eval,invalid,why)&&invalid.empty(),"Camera-free request should fail closed");
        auto snapshot=atlas->prepare(s.frame,s.camera,16.f/9,why);ok(bool(snapshot),why.c_str());geometry(*snapshot,*cat,*motion,s);
        if(!solids.empty()){
            mergedRays(gpu,*snapshot,*cat,*motion,s);
            for(size_t i=old.size();i<s.gen.size();++i){single(gpu,*atlas,*motion,s,s.gen[i]);++isolated;}
            State only=s;only.gen.assign(s.gen.begin()+old.size(),s.gen.end());if(seconds==250)originalAmbient(gpu,argv[2],*snapshot,*motion,only);
        }
        totalSolid+=solids.size();std::printf("Ray city-motion %ds camera=%d: %zu exact source solid submeshes, no raster-only packets\n",seconds,mode,solids.size());
    }
    ok(shanghai>0&&shenzhen>0&&totalSolid>20&&isolated==totalSolid,"Insufficient city-motion ray coverage");
    std::printf("PASS %zu source solid ray instances, %zu isolated GPU/CPU hit-and-mask tests; camera visibility and cue boundaries checked\n",totalSolid,isolated);return 0;
 }catch(const std::exception&e){std::fprintf(stderr,"FAIL city motion ray: %s\n",e.what());return 1;} } }
