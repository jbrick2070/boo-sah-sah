#include "CityCache.hpp"
#include "../mac-film-mesh/FilmCamera.hpp"
#include <chrono>
#include <cmath>
#include <cstring>
#include <cstdio>
#include <limits>
#include <stdexcept>
#include <thread>
#include <string>
using namespace macfilm;
static void check(bool ok,const char* s){if(!ok)throw std::runtime_error(s);}
static void equivalent(const citycache::Geometry& g,const boo::scene::Evaluation& eval,const citycache::Frame& actual) {
    originalcity::Packed expected;std::string error;check(originalcity::pack(g.catalog(),eval,expected,error),error.c_str());
    check(expected.instances.size()==actual.instances.size()&&expected.batches.size()==actual.batches.size()&&expected.skippedGlass==actual.skippedGlass&&expected.skippedCutout==actual.skippedCutout&&expected.skippedRay==actual.skippedRay,"Cached packet counts differ");
    check(actual.identities.size()==actual.instances.size(),"Cached identity count differs");
    size_t identityIndex=0;
    for(const auto& packet:eval.cityPackets)if(!packet.rayOnly&&!packet.glassCandidate&&!packet.cutout){const auto& id=actual.identities.at(identityIndex++);check(id.module==packet.module&&id.submesh==packet.submesh&&id.placement==packet.placement,"Cached source identity/order differs");}
    check(identityIndex==actual.identities.size(),"Unexpected cached identities");
    for(size_t i=0;i<actual.instances.size();++i) {
        const auto& a=actual.instances[i];const auto& b=expected.instances[i];
        check(!std::memcmp(a.world,b.world,sizeof(a.world))&&!std::memcmp(a.worldToObject,b.worldToObject,sizeof(a.worldToObject))&&a.materialSlice==b.materialSlice&&a.buildingSeed==b.buildingSeed&&a.flags==b.flags,"Cached transform/material/seed differs");
        check(a.meshId<g.firstIndices().size()&&b.meshId<expected.firstIndices.size(),"Invalid cached mesh ID");
        const uint32_t av=g.firstIndices()[a.meshId],bv=expected.firstIndices[b.meshId],count=expected.counts[i];
        check(uint64_t(av)+count<=g.indices().size()&&uint64_t(bv)+count<=expected.indices.size(),"Cached index span invalid");
        for(uint32_t k=0;k<count;++k){auto ai=g.indices()[av+k],bi=expected.indices[bv+k];check(ai<g.vertices().size()&&bi<expected.vertices.size()&&!std::memcmp(&g.vertices()[ai],&expected.vertices[bi],sizeof(boo::BmeshVertex)),"Cached source vertex/index differs");}
    }
    for(size_t i=0;i<actual.batches.size();++i){const auto& a=actual.batches[i];const auto& b=expected.batches[i];check(a.first==b.first&&a.count==b.count&&a.vertexCount==b.vertexCount&&a.module==b.module&&a.submesh==b.submesh,"Cached batch order differs");}
}
static citycache::Poll waitReady(citycache::Worker& worker,uint64_t token) {
    const auto limit=std::chrono::steady_clock::now()+std::chrono::seconds(15);
    for(;;){auto p=worker.poll(token);if(p.state!=citycache::State::Pending)return p;check(std::chrono::steady_clock::now()<limit,"City worker timed out");std::this_thread::sleep_for(std::chrono::milliseconds(1));}
}
int main(int argc,char** argv){try {
    check(argc==2,"verify <assets>");std::string error;
    check(!citycache::Geometry::create({},error) && !error.empty(),"Missing catalog did not fail");
    auto value=boo::scene::Catalog::load(argv[1],error);check(value.has_value(),error.c_str());
    auto catalog=std::make_shared<const boo::scene::Catalog>(std::move(*value));auto geometry=citycache::Geometry::create(catalog,error);check(bool(geometry),error.c_str());
    check(!geometry->vertices().empty()&&!geometry->indices().empty()&&!geometry->firstIndices().empty(),"Empty static city geometry");
    const auto vertexPtr=geometry->vertices().data();const auto indexPtr=geometry->indices().data();const auto firstPtr=geometry->firstIndices().data();
    size_t cases=0,instances=0;boo::scene::EvaluationOptions options;
    for(float time:{0.f,30.f,81.999f,82.f,86.f,90.f,105.f,175.f,244.999f,245.f,250.f,274.999f,275.f,298.f,301.f,335.5f,350.f})
        for(float aspect:{4.f/3.f,16.f/9.f,21.f/9.f})for(bool trace:{false,true}) {
            boo::FrameContext f{};f.samplePosition=int64_t(double(time)*48000);auto camera=filmCamera(f.samplePosition);
            options.aspect=aspect;options.traceCity=trace;boo::scene::Evaluation eval;
            check(boo::scene::evaluate(*catalog,f,camera,eval,error,options),error.c_str());citycache::Frame frame;
            check(geometry->prepare(eval,frame,error),error.c_str());equivalent(*geometry,eval,frame);
            check(geometry->vertices().data()==vertexPtr&&geometry->indices().data()==indexPtr&&geometry->firstIndices().data()==firstPtr,"Static geometry moved during frame preparation");
            instances+=frame.instances.size();++cases;
        }
    std::weak_ptr<const boo::scene::Catalog> retained=catalog;catalog.reset();
    check(!retained.expired(),"Geometry failed to retain the source catalog");
    boo::FrameContext f{};f.samplePosition=105*48000;auto camera=filmCamera(f.samplePosition);options={};
    boo::scene::Evaluation eval;check(boo::scene::evaluate(geometry->catalog(),f,camera,eval,error,options),error.c_str());
    auto bad=eval;auto it=std::find_if(bad.cityPackets.begin(),bad.cityPackets.end(),[](const auto& p){return !p.rayOnly&&!p.glassCandidate&&!p.cutout;});check(it!=bad.cityPackets.end(),"Missing city packet");
    citycache::Frame frame;it->shaderPart^=1u<<24;check(!geometry->prepare(bad,frame,error)&&frame.instances.empty()&&!error.empty(),"Invalid LOD did not clear cache frame");
    *it=*std::find_if(eval.cityPackets.begin(),eval.cityPackets.end(),[](const auto& p){return !p.rayOnly&&!p.glassCandidate&&!p.cutout;});it->world.fill(0);
    check(!geometry->prepare(bad,frame,error)&&frame.instances.empty()&&!error.empty(),"Singular transform did not clear cache frame");
    *it=*std::find_if(eval.cityPackets.begin(),eval.cityPackets.end(),[](const auto& p){return !p.rayOnly&&!p.glassCandidate&&!p.cutout;});it->glassCandidate=true;
    check(geometry->prepare(bad,frame,error)&&frame.skippedGlass==1,"Glass packet was not left for fallback");equivalent(*geometry,bad,frame);
    it->glassCandidate=false;it->cutout=true;
    check(geometry->prepare(bad,frame,error)&&frame.skippedCutout==1,"Cutout packet was not left for fallback");equivalent(*geometry,bad,frame);
    citycache::Worker worker(geometry);check(worker.poll(0).state==citycache::State::Invalid,"Token zero accepted");
    auto first=worker.submit(f,camera,options);auto firstResult=waitReady(worker,first);check(firstResult.state==citycache::State::Ready&&firstResult.frame,"First worker request failed");equivalent(*geometry,eval,*firstResult.frame);
    f.samplePosition=250*48000;camera=filmCamera(f.samplePosition);camera.eye[0]+=1.25f;camera.target[0]-=.35f;options.aspect=1.25f;options.traceCity=true;
    auto second=worker.submit(f,camera,options);check(second>first&&worker.poll(first).state==citycache::State::Superseded,"Completed old camera not superseded");
    auto secondResult=waitReady(worker,second);check(secondResult.state==citycache::State::Ready&&secondResult.frame,"Second worker request failed");
    check(boo::scene::evaluate(geometry->catalog(),f,camera,eval,error,options),error.c_str());equivalent(*geometry,eval,*secondResult.frame);
    auto invalid=f;invalid.sampleRate=0;auto failure=worker.submit(invalid,camera,options);auto failed=waitReady(worker,failure);
    check(failed.state==citycache::State::Failed&&!failed.frame&&!failed.error.empty()&&worker.poll(second).state==citycache::State::Superseded,"Invalid time accepted or stale frame retained");
    std::wstring notice=L"borrowed";invalid=f;invalid.transientNoticeText=&notice;
    auto unsafe=worker.submit(invalid,camera,options);auto rejected=worker.poll(unsafe);check(rejected.state==citycache::State::Failed&&!rejected.frame&&!rejected.error.empty()&&worker.poll(failure).state==citycache::State::Superseded,"Borrowed pointer accepted");
    auto badCamera=camera;badCamera.eye[0]=std::numeric_limits<float>::quiet_NaN();
    auto badCameraToken=worker.submit(f,badCamera,options);auto badCameraResult=waitReady(worker,badCameraToken);
    check(badCameraResult.state==citycache::State::Failed&&!badCameraResult.frame&&worker.poll(unsafe).state==citycache::State::Superseded,"Invalid camera did not fall back");
    auto badOptions=options;badOptions.aspect=0;auto badOptionsToken=worker.submit(f,camera,badOptions);auto badOptionsResult=waitReady(worker,badOptionsToken);
    check(badOptionsResult.state==citycache::State::Failed&&!badOptionsResult.frame&&worker.poll(badCameraToken).state==citycache::State::Superseded,"Invalid aspect did not fall back");
    uint64_t previous=badOptionsToken,last=0;for(int i=0;i<120;++i){f.samplePosition=int64_t((90+i)*48000);camera=filmCamera(f.samplePosition);last=worker.submit(f,camera,options);check(last>previous&&worker.poll(previous).state==citycache::State::Superseded,"Rapid request retained old result");previous=last;}
    auto latest=waitReady(worker,last);check(latest.state==citycache::State::Ready&&latest.frame,"Latest worker request failed");
    check(boo::scene::evaluate(geometry->catalog(),f,camera,eval,error,options),error.c_str());equivalent(*geometry,eval,*latest.frame);
    check(worker.poll(last+1).state==citycache::State::Invalid,"Future token accepted");
    std::mutex capturesMutex;std::vector<std::pair<uint64_t,int>> submissions;std::vector<std::thread> producers;
    for(int thread=0;thread<4;++thread)producers.emplace_back([&,thread]{
        for(int i=0;i<20;++i){int sec=90+thread*20+i;boo::FrameContext job{};job.samplePosition=int64_t(sec)*48000;auto cam=filmCamera(job.samplePosition);auto token=worker.submit(job,cam,options);std::lock_guard lock(capturesMutex);submissions.emplace_back(token,sec);}
    });
    for(auto& producer:producers)producer.join();
    check(submissions.size()==80,"Concurrent city submissions lost");
    auto winner=*std::max_element(submissions.begin(),submissions.end(),[](auto a,auto b){return a.first<b.first;});
    for(const auto& entry:submissions)if(entry.first!=winner.first)check(worker.poll(entry.first).state==citycache::State::Superseded,"Concurrent request retained stale output");
    auto concurrent=waitReady(worker,winner.first);check(concurrent.state==citycache::State::Ready&&concurrent.frame,"Latest concurrent city request failed");
    f=boo::FrameContext{};f.samplePosition=int64_t(winner.second)*48000;camera=filmCamera(f.samplePosition);
    check(boo::scene::evaluate(geometry->catalog(),f,camera,eval,error,options),error.c_str());equivalent(*geometry,eval,*concurrent.frame);
    {citycache::Worker closing(geometry);closing.submit(f,camera,options);}

    check(cases==102&&instances>1000,"Insufficient cached scene coverage");
    std::printf("PASS %zu cue/aspect/ray cases, %zu cached instances matched original packing; %zu static vertices, %zu indices, %zu submeshes\n",cases,instances,geometry->vertices().size(),geometry->indices().size(),geometry->firstIndices().size());
    std::printf("PASS worker camera/seek/trace correctness, invalid time and borrowed-pointer fallback, 120 rapid and 80 concurrent requests, safe teardown and exact latest token\n");return 0;
}catch(const std::exception& e){std::fprintf(stderr,"City cache verification failed: %s\n",e.what());return 1;}}
