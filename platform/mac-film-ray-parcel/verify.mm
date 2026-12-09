#include "Parcel.hpp"
#include "../mac-film-mesh/ParcelScene.hpp"
#define BOO_VEHICLE_TEST_LIBRARY
#include "../mac-film-ray-vehicles/verify.mm"
#include <limits>
int main(int argc,char**argv) { @autoreleasepool { try {
    ok(argc==3,"expected scratch and original ray shader directories");std::string why;
    GPU gpu;gpu.d=MTLCreateSystemDefaultDevice();gpu.q=[gpu.d newCommandQueue];gpu.probe=gpu.pipeline(fs::path(argv[1])/"probe.metallib",@"probe");
    auto catalog=Catalog::load("assets",why);ok(bool(catalog),why.c_str());auto cat=std::make_shared<Catalog>(std::move(*catalog));
    auto parcel=makeParcel("assets",why);ok(bool(parcel),why.c_str());
    BakedPhysics physics;ok(loadBakedPhysics("assets/physics/parcel_winch.bphys",physics,&why),why.c_str());
    auto track=physics.find("parcel_case");ok(track && track->covers(163)&&track->covers(173.5f),"Source parcel bake does not cover winch action");
    auto atlas=Atlas::create(gpu.d,cat,parcel,why);ok(bool(atlas),why.c_str());
    size_t frames=0,compared=0;std::set<uint32_t> parts;
    const double times[]={0,30,81.99,82,89.99,90,105,150,162.99,163,165,169,171,173.5,174,175,194,200,244.99,245,250,274.99,275,295,301,335.49,335.5,350};
    for(double seconds:times)for(float motion:{0.f,.5f,1.f})for(bool reduced:{false,true}){
        auto s=state(*cat,*parcel,int64_t(seconds*48000),motion,reduced);
        float t=float(double(s.frame.samplePosition)/s.frame.sampleRate);
        size_t expected=0, visible=0;
        for(const auto& mesh:parcel->meshes())for(const auto& sub:mesh.data.submeshes) {
            expected+=!s.eval.river && !s.eval.orbital && sourceSelectionReference(2,sub.part,t);
            visible+=!s.eval.river && !s.eval.orbital && macfilm::parcelActive(t);
        }
        ok(s.gen.size()==expected && visible==expected,"Parcel source and fallback visibility mismatch");
        for(const auto& p:s.gen){
            const auto& sub=parcel->meshes().at(p.mesh).data.submeshes.at(p.submesh);
            float ref[12]{};sourceTransformReference(2,sub.part,s.frame,s.eval.sceneTime,physics,ref,false);
            ok(p.world && !std::memcmp(ref,p.world->data(),sizeof(ref)),"Parcel transform differs from full Windows method");
            ok(p.part==sub.part && p.material==sub.material && p.actor==0 && p.indexCount==sub.indexCount && mask(p.material)==1,"Parcel source material, mask or actor mismatch");
            parts.insert(p.part);++compared;
        }
        ++frames;
    }
    ok(parts==std::set<uint32_t>{kParcelCase,kParcelLine,kParcelDock},"Missing parcel source category");
    size_t isolated=0;
    for(int seconds:{165,170,174}){
        auto s=state(*cat,*parcel,int64_t(seconds)*48000);
        auto snapshot=atlas->prepare(s.frame,s.camera,16.f/9,why);ok(bool(snapshot),why.c_str());geometry(*snapshot,*cat,*parcel,s);
        mergedRays(gpu,*snapshot,*cat,*parcel,s);
        for(const auto& p:s.gen){single(gpu,*atlas,*parcel,s,p);++isolated;}
        if(seconds==170)originalAmbient(gpu,argv[2],*snapshot,*parcel,s);
        std::printf("Parcel ray %ds: %zu source solid packets, baked=%s\n",seconds,s.gen.size(),track->covers(float(seconds))?"yes":"no");
    }
    // Composite preserves all existing aircraft/city-motion packets and appends
    // parcel mesh IDs. Its failure is atomic if a child needs a camera.
    auto vehicles=makeFilmVehicles("en-US",true,true,why);ok(bool(vehicles),why.c_str());
    auto combined=appendParcel(vehicles,"assets",why);ok(bool(combined),why.c_str());
    auto combinedAtlas=Atlas::create(gpu.d,cat,combined,why);ok(bool(combinedAtlas),why.c_str());
    for(int seconds:{170,250}) {
        State s{};s.frame.samplePosition=int64_t(seconds)*48000;s.camera=macfilm::filmCamera(s.frame.samplePosition);
        ok(evaluate(*cat,s.frame,s.camera,s.eval,why,{16.f/9,true}),why.c_str());
        std::vector<Packet> a,b;
        ok(vehicles->packets(s.frame,s.eval,s.camera,16.f/9,a,why),why.c_str());
        ok(parcel->packets(s.frame,s.eval,b,why),why.c_str());
        ok(combined->packets(s.frame,s.eval,s.camera,16.f/9,s.gen,why),why.c_str());
        ok(s.gen.size()==a.size()+b.size(),"Combined provider changed packet count");
        auto same=[](const Packet& x,const Packet& y){return x.mesh==y.mesh && x.submesh==y.submesh && x.kit==y.kit && x.part==y.part && x.material==y.material && x.actor==y.actor && x.firstIndex==y.firstIndex && x.indexCount==y.indexCount && x.cutout==y.cutout && x.glassCandidate==y.glassCandidate && x.world==y.world;};
        for(size_t i=0;i<a.size();++i)ok(same(a[i],s.gen[i]),"Combined provider changed existing packet");
        for(size_t i=0;i<b.size();++i){auto expected=b[i];expected.mesh+=vehicles->meshes().size();ok(same(expected,s.gen[a.size()+i]),"Combined provider changed parcel packet");}
        auto snapshot=combinedAtlas->prepare(s.frame,s.camera,16.f/9,why);ok(bool(snapshot),why.c_str());
        geometry(*snapshot,*cat,*combined,s);mergedRays(gpu,*snapshot,*cat,*combined,s);
        std::vector<Packet> noCamera{{}};ok(!combined->packets(s.frame,s.eval,noCamera,why)&&noCamera.empty(),"Composite must fail closed when camera is missing");
        std::printf("Combined provider %ds: %zu existing packets plus %zu parcel packets; Metal identities passed\n",seconds,a.size(),b.size());
    }
    ok(!appendParcel({},"assets",why),"Null existing provider was accepted");
    ok(!makeParcel(fs::path(argv[1])/"missing",why) && why.find("unavailable")!=std::string::npos,"Missing source bake did not fail closed");
    auto bad=fs::path(argv[1])/"bad"/"physics";fs::create_directories(bad);
    auto corrupted=physics;corrupted.tracks[0].keys[0].position[0]=std::numeric_limits<float>::quiet_NaN();
    ok(saveBakedPhysics(bad/"parcel_winch.bphys",corrupted,&why),"Cannot write invalid source track test");
    ok(!makeParcel(bad.parent_path(),why) && why.find("Nonfinite")!=std::string::npos,"Invalid source bake did not fail closed");
    auto invalid=state(*cat,*parcel,170ll*48000);invalid.eval.activeKit=1;std::vector<Packet> out;
    ok(!parcel->packets(invalid.frame,invalid.eval,out,why)&&out.empty(),"Mismatched source evaluation accepted");
    std::printf("PASS %zu source frame/control cases, %zu exact Windows affine matrices, %zu isolated Metal/CPU ray and wrong-mask tests; missing/corrupt bake and mismatched scene rejected\n",frames,compared,isolated);return 0;
 }catch(const std::exception&e){std::fprintf(stderr,"FAIL parcel ray: %s\n",e.what());return 1;} } }
