#include "RecentScheduler.hpp"
#include "../mac-film-mesh/FilmCamera.hpp"
#include <chrono>
#include <cmath>
#include <cstdio>
#include <limits>
#include <set>
#include <tuple>
#include <stdexcept>
#include <thread>
using namespace macfilm::citycache;
static void check(bool ok,const char* why){if(!ok)throw std::runtime_error(why);}
static RecentRequest request(int64_t sample){RecentRequest r;r.frame.samplePosition=sample;r.camera=macfilm::filmCamera(sample);r.width=320;r.height=180;return r;}
static std::shared_ptr<const Frame> produce(const std::shared_ptr<const Geometry>& g,const RecentJob& j){
    boo::scene::Evaluation eval;boo::scene::EvaluationOptions opts;opts.aspect=float(j.request.width)/j.request.height;opts.traceCity=j.request.traceCity;std::string error;
    check(boo::scene::evaluate(g->catalog(),j.request.frame,j.request.camera,eval,error,opts),error.c_str());auto f=std::make_shared<Frame>();check(g->prepare(eval,*f,error),error.c_str());return f;
}
static std::shared_ptr<const Frame> install(RecentSchedule& s,const std::shared_ptr<const Geometry>& g,const RecentRequest& r,uint64_t& t){
    t=s.submit(r);auto job=s.take();check(job&&job->token==t,"Could not take city job");auto result=produce(g,*job);check(s.finish(*job,result),"Could not finish city job");check(s.poll(t).state==Availability::Exact,"Exact city result unavailable");return result;
}
static RecentResult await(RecentWorker& w,uint64_t token){auto end=std::chrono::steady_clock::now()+std::chrono::seconds(15);for(;;){auto r=w.poll(token);if(r.state!=Availability::Pending)return r;check(std::chrono::steady_clock::now()<end,"Recent worker timeout");std::this_thread::sleep_for(std::chrono::milliseconds(1));}}
int main(int argc,char** argv){try{
    check(argc==2,"verify-recent <assets>");std::string error;auto value=boo::scene::Catalog::load(argv[1],error);check(bool(value),error.c_str());
    auto catalog=std::make_shared<const boo::scene::Catalog>(std::move(*value));auto geometry=Geometry::create(catalog,error);check(bool(geometry),error.c_str());
    RecentSchedule s(geometry);auto a=request(105*48000);auto aToken=s.submit(a);auto job=s.take();check(job.has_value(),"Initial city job missing");
    // Deliberately complete the old job after two newer frame submissions.
    auto b=a;b.frame.samplePosition+=800;auto bToken=s.submit(b);auto c=b;c.frame.samplePosition+=800;auto cToken=s.submit(c);
    check(s.poll(aToken).state==Availability::Superseded&&s.poll(bToken).state==Availability::Superseded,"Old submissions remained active");
    check(s.finish(*job,produce(geometry,*job)),"Delayed completion rejected");
    check(s.poll(cToken).state==Availability::NeedsProof&&!s.poll(cToken).frame,"Unproven stale city exposed");
    auto proof=s.prove(cToken);check(bool(proof),"Proof job missing");auto recent=s.poll(cToken,proof);
    check(recent.state==Availability::Recent&&recent.frame&&recent.preparedToken==aToken&&std::abs(recent.ageSeconds-1./30.)<1e-9,"Recent proven city unavailable after updates");
    auto d=c;d.frame.samplePosition+=800;auto dToken=s.submit(d);auto tooOld=s.poll(dToken,proof);
    check(tooOld.state==Availability::Incompatible&&!tooOld.frame,"Over-age result accepted");
    auto latest=s.take();check(latest&&latest->token==dToken,"Pending updates did not coalesce");check(s.finish(*latest,produce(geometry,*latest)),"Latest completion failed");check(s.poll(dToken).state==Availability::Exact,"Latest exact result missing");
    // New proofs cannot authorize another frame or another prepared result.
    auto e=d;e.frame.samplePosition+=800;auto eToken=s.submit(e);auto eProof=s.prove(eToken);check(bool(eProof)&&s.poll(eToken,eProof).state==Availability::Recent,"Expected bounded recent result");
    auto f=e;f.frame.samplePosition+=800;auto fToken=s.submit(f);check(s.poll(fToken,eProof).state==Availability::NeedsProof,"Stale proof authorized another frame");
    {
        RecentSchedule trustworthy(geometry);auto req=request(105*48000);auto t=trustworthy.submit(req);auto work=trustworthy.take();check(bool(work),"Retained request test missing job");
        auto produced=produce(geometry,*work);work->request.frame.samplePosition+=800;work->generation++;
        check(trustworthy.finish(*work,produced),"Retained request completion failed");auto state=trustworthy.poll(t);
        check(state.state==Availability::Exact&&state.frame&&state.frame->filmTime==105.f,"Mutable job metadata changed the submitted snapshot");
    }
    // A small but excessive eye move fails before any selection proof.
    auto moved=f;moved.camera.eye[0]+=.06f;moved.camera.target[0]+=.06f;auto movedToken=s.submit(moved);
    check(s.poll(movedToken).state==Availability::Incompatible&&!s.poll(movedToken).frame,"Excessive camera change accepted");
    {
        RecentSchedule view(geometry);auto old=request(105*48000);uint64_t oldToken;install(view,geometry,old,oldToken);
        auto turn=old;turn.frame.samplePosition+=1;const float dx=turn.camera.target[0]-turn.camera.eye[0],dz=turn.camera.target[2]-turn.camera.eye[2];const float angle=.3f*3.14159265f/180.f;
        turn.camera.target[0]=turn.camera.eye[0]+dx*std::cos(angle)+dz*std::sin(angle);turn.camera.target[2]=turn.camera.eye[2]-dx*std::sin(angle)+dz*std::cos(angle);
        auto t=view.submit(turn);check(view.poll(t).state==Availability::Incompatible,"Excessive camera angle accepted");
        auto zoom=old;zoom.frame.samplePosition+=1;zoom.camera.fovYRadians+=.001f;t=view.submit(zoom);check(view.poll(t).state==Availability::Incompatible,"Excessive FOV change accepted");
    }
    {
        RecentSchedule transforms(geometry);auto old=request(105*48000);auto t=transforms.submit(old);auto work=transforms.take();check(work&&work->token==t,"Transform test job missing");
        auto altered=std::make_shared<Frame>(*produce(geometry,*work));check(!altered->instances.empty(),"Transform test had no instances");altered->instances[0].world[3]+=.1f;
        check(transforms.finish(*work,altered),"Transform test completion failed");auto now=old;now.frame.samplePosition+=1;auto currentToken=transforms.submit(now);check(transforms.poll(currentToken).state==Availability::NeedsProof,"Transform test did not require proof");
        auto proof=transforms.prove(currentToken);auto decision=transforms.poll(currentToken,proof);check(decision.state==Availability::Incompatible&&!decision.frame&&decision.reason.find("displacement")!=std::string::npos,"Excessive source geometry displacement was accepted");
    }
    {
        auto other=Geometry::create(catalog,error);check(bool(other),error.c_str());RecentSchedule cross(geometry);auto req=request(105*48000);auto t=cross.submit(req);auto work=cross.take();check(bool(work),"Geometry identity test missing job");
        auto otherFrame=produce(other,*work);check(cross.finish(*work,otherFrame),"Geometry identity completion was not handled");check(cross.poll(t).state==Availability::Failed&&!cross.poll(t).frame,"Frame from another geometry cache was accepted");
    }
    {
        RecentSchedule failed(geometry);auto t=failed.submit(request(105*48000));auto work=failed.take();check(bool(work),"Failure test job missing");check(failed.finish(*work,{},"injected preparation failure"),"Failure not recorded");auto result=failed.poll(t);
        check(result.state==Availability::Failed&&!result.frame&&!result.reason.empty(),"Preparation failure did not retain fallback");
    }
    auto running=s.take();check(running&&running->token==movedToken,"Moved request not queued");
    auto resized=moved;resized.width=640;auto resizedToken=s.submit(resized);check(s.poll(resizedToken).state==Availability::Pending,"Resize did not invalidate city immediately");
    check(s.finish(*running,produce(geometry,*running)),"Old job completion rejected");check(s.poll(resizedToken).state==Availability::Pending,"Pre-resize job published after resize");
    auto resizeJob=s.take();check(resizeJob&&resizeJob->token==resizedToken,"Resize job missing");check(s.finish(*resizeJob,produce(geometry,*resizeJob)),"Resize job failed");check(s.poll(resizedToken).state==Availability::Exact,"Resize exact result missing");
    auto seek=resized;seek.frame.seeking=true;auto seekToken=s.submit(seek);check(s.poll(seekToken).state==Availability::Pending,"Seek reused old city");
    auto seekJob=s.take();check(bool(seekJob),"Seek job missing");check(s.finish(*seekJob,produce(geometry,*seekJob)),"Seek job failed");check(s.poll(seekToken).state==Availability::Exact,"Exact seek city unavailable");
    seek.frame.seeking=false;auto postSeek=s.submit(seek);check(s.poll(postSeek).state==Availability::Pending,"Seek exit reused pre-reset job");
    // Every explicit source/film boundary invalidates even one sample across.
    constexpr double boundaries[]{36,45,82,90,100,150,175,195,245,275,295,301,335.5,338.5,341.5,342};size_t cueChecks=0;
    for(double time:boundaries){RecentSchedule test(geometry);auto before=request(int64_t(time*48000)-1),after=before;after.frame.samplePosition++;
        uint64_t token;install(test,geometry,before,token);auto next=test.submit(after);check(test.poll(next).state==Availability::Pending,"Source cue boundary reused city");++cueChecks;}
    for(int change=0;change<5;++change){RecentSchedule test(geometry);auto before=request(105*48000);uint64_t token;install(test,geometry,before,token);auto next=before;
        if(change==0)++next.cueSerial;if(change==1)++next.sceneEpoch;if(change==2)next.frame.randomSeed++;if(change==3)next.frame.interactive.aovMode=1;if(change==4)next.frame.samplePosition-=1;
        auto t=test.submit(next);check(test.poll(t).state==Availability::Pending,"Cue/epoch/seed/state/reverse change reused city");}
    auto bad=request(105*48000);bad.width=0;auto badToken=s.submit(bad);check(s.poll(badToken).state==Availability::Failed&&!s.poll(badToken).frame,"Invalid viewport did not fail");
    std::wstring text=L"borrowed";bad=request(105*48000);bad.frame.transientNoticeText=&text;badToken=s.submit(bad);check(s.poll(badToken).state==Availability::Failed,"Borrowed frame pointer accepted");
    // Look for real camera-edge selection changes within the pose bounds.
    size_t tested=0;bool found=false;std::string mismatch;double mismatchTime=0,shift=0;
    for(int sec:{30,105,175,250,350}){if(found)break;auto before=request(int64_t(sec)*48000);RecentSchedule probe(geometry);uint64_t token;install(probe,geometry,before,token);
        for(float x:{.005f,-.005f,.01f,-.01f,.02f,-.02f,.04f,-.04f}){auto after=before;after.frame.samplePosition+=1;after.camera.eye[0]+=x;after.camera.target[0]+=x;
            auto t=probe.submit(after);auto state=probe.poll(t);++tested;if(state.state!=Availability::NeedsProof)continue;auto p=probe.prove(t);auto r=probe.poll(t,p);
            if(r.state==Availability::Incompatible){found=true;mismatch=r.reason;mismatchTime=sec;shift=x;break;}}
    }
    check(found,"No source selection/LOD boundary found within tested camera bounds");
    check(mismatch.find("selection")!=std::string::npos||mismatch.find("LOD")!=std::string::npos||mismatch.find("displacement")!=std::string::npos,"Unexpected proof failure");
    using Key=std::tuple<uint32_t,uint32_t,uint32_t>;
    auto keys=[&](const RecentRequest& q){boo::scene::Evaluation e;boo::scene::EvaluationOptions o;o.aspect=float(q.width)/q.height;o.traceCity=q.traceCity;std::string why;check(boo::scene::evaluate(geometry->catalog(),q.frame,q.camera,e,why,o),why.c_str());std::set<Key> out;for(const auto& p:e.cityPackets)if(!p.rayOnly&&!p.glassCandidate&&!p.cutout)out.emplace(p.module,p.submesh,p.placement);return out;};
    auto prior=request(int64_t(mismatchTime)*48000),current=prior;current.frame.samplePosition+=1;current.camera.eye[0]+=float(shift);current.camera.target[0]+=float(shift);
    auto oldKeys=keys(prior),newKeys=keys(current);size_t removed=0,added=0;for(const auto& k:oldKeys)removed+=!newKeys.count(k);for(const auto& k:newKeys)added+=!oldKeys.count(k);
    check(removed+added>0,"Rejected edge probe did not actually change source packet identities");
    RecentLimits unsafe;unsafe.maxAgeSeconds=.1;bool refused=false;try{RecentSchedule tooLoose(geometry,unsafe);}catch(const std::invalid_argument&){refused=true;}check(refused,"Unsafe loose policy accepted");
    size_t sampledRecent=0,sampledFallback=0;double sampledMax=0;std::string sampleLog;
    for(int sec:{30,105,175,250,337,340,350}) {
        RecentSchedule sample(geometry);auto old=request(int64_t(sec)*48000);uint64_t token;install(sample,geometry,old,token);
        auto now=old;now.frame.samplePosition+=800;auto t=sample.submit(now);auto initial=sample.poll(t);
        if(initial.state==Availability::NeedsProof){auto proof=sample.prove(t);auto result=sample.poll(t,proof);if(result.state==Availability::Recent){++sampledRecent;sampledMax=std::max(sampledMax,result.maxDisplacement);sampleLog+=std::to_string(sec)+":recent ";}else{check(result.state==Availability::Incompatible,"Unexpected proof result in source sample");++sampledFallback;sampleLog+=std::to_string(sec)+":fallback("+result.reason+") ";}}
        else {check(initial.state==Availability::Incompatible||initial.state==Availability::Pending,"Unexpected source sample gate");++sampledFallback;sampleLog+=std::to_string(sec)+":fallback ";}
    }
    check(sampledRecent>0&&sampledRecent+sampledFallback==7,"Insufficient recent source sampling");
    // Actual background worker accepts normal submissions, drops stale results,
    // and rejects an old proof if a newer request arrives.
    RecentWorker worker(geometry);auto r=request(105*48000);auto one=worker.submit(r);auto exact=await(worker,one);check(exact.state==Availability::Exact&&exact.frame,"Background exact city failed");
    r.frame.samplePosition+=800;auto two=worker.submit(r);auto next=worker.poll(two);if(next.state==Availability::NeedsProof){auto p=worker.prove(two);auto verified=worker.poll(two,p);check(verified.state==Availability::Recent||verified.state==Availability::Exact,"Background recent proof failed");}
    else check(next.state==Availability::Exact,"Unexpected background city state");
    std::shared_ptr<const RecentProof> concurrentProof;std::thread prover([&]{concurrentProof=worker.prove(two);});
    r.frame.seeking=true;auto three=worker.submit(r);prover.join();check(worker.poll(two).state==Availability::Superseded,"Background old token stayed active");
    auto afterSeek=worker.poll(three,concurrentProof);check(afterSeek.state==Availability::Pending||afterSeek.state==Availability::Exact,"Concurrent proof reused across seek");
    auto latestState=await(worker,three);check(latestState.state==Availability::Exact,"Background seek did not produce exact city");
    printf("PASS delayed completion with 1/30s proven reuse, over-age/pose fallback, resize and seek invalidation, %zu source cue boundaries and stale proof rejection\n",cueChecks);
    printf("PASS real source selection bound: %zu candidate camera moves, %.0fs shift %+.3f rejected (%s)\n",tested,mismatchTime,shift,mismatch.c_str());
    printf("Source boundary comparison: %zu prior packets absent and %zu new packets present\n",removed,added);
    printf("Source 1/60s same-camera samples: %zu proven recent, %zu fallback; max conservative world displacement %.8f scene units\n",sampledRecent,sampledFallback,sampledMax);
    printf("Sample routes: %s\n",sampleLog.c_str());
    printf("PASS threaded exact/recent/seek behavior; no measured playback claim\n");return 0;
}catch(const std::exception& e){fprintf(stderr,"Recent city scheduler failed: %s\n",e.what());return 1;}}
