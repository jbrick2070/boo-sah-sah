#import "ExactCityController.hpp"
#include "../mac-film-mesh/FilmCamera.hpp"
#include <chrono>
#include <cstdio>
#include <limits>
#include <stdexcept>
#include <thread>
using namespace macfilm::citycache;
static void check(bool ok,const char* why){if(!ok)throw std::runtime_error(why?why:"Metal failure");}
static ExactCityResult ready(ExactCityController& c,const ExactCityRequest& r){
    auto deadline=std::chrono::steady_clock::now()+std::chrono::seconds(15);for(;;){auto out=c.step(r);if(out.state!=ExactCityState::Pending)return out;check(std::chrono::steady_clock::now()<deadline,"City cache timeout");std::this_thread::sleep_for(std::chrono::milliseconds(1));}
}
int main(int argc,char** argv){@autoreleasepool {try{
    check(argc==2,"verify-controller <assets>");auto device=MTLCreateSystemDefaultDevice();std::string why;auto loaded=boo::scene::Catalog::load(argv[1],why);check(loaded.has_value(),why.c_str());auto catalog=std::make_shared<const boo::scene::Catalog>(std::move(*loaded));
    auto controller=ExactCityController::create(device,catalog,why);check(bool(controller),why.c_str());
    ExactCityRequest r;r.frame.samplePosition=105*48000;r.camera=macfilm::filmCamera(r.frame.samplePosition);r.width=320;r.height=180;r.timeline=7;r.timingValid=true;
    auto first=ready(*controller,r);check(first.state==ExactCityState::Ready&&first.lease&&first.lease->instanceCount()>0,first.reason.c_str());
    auto paused=controller->step(r);check(paused.state==ExactCityState::Ready&&paused.token==first.token&&paused.lease==first.lease&&paused.lease->instances()==first.lease->instances(),"Identical paused frame did not reuse immutable lease");
    auto staleGeneration=r;staleGeneration.editionToken=2;auto changedGeneration=controller->step(staleGeneration);
    check(changedGeneration.token!=first.token&&(!changedGeneration.lease||changedGeneration.lease!=first.lease),"Family return reused a stale edition generation");
    auto mismatch=r;mismatch.editionToken=3;auto badEdition=controller->step(mismatch);check(badEdition.state==ExactCityState::Fallback&&!badEdition.lease,"Mismatched edition token did not fall back");
    auto reloaded=ready(*controller,r);check(reloaded.state==ExactCityState::Ready&&reloaded.lease,"Family restore after edition test");first=reloaded;
    auto changed=r;changed.frame.samplePosition+=800;changed.camera=macfilm::filmCamera(changed.frame.samplePosition);auto moving=controller->step(changed);
    check(moving.token!=first.token&&(!moving.lease||moving.lease!=first.lease),"New sample reused stale city lease");auto second=ready(*controller,changed);check(second.state==ExactCityState::Ready&&second.lease&&second.token!=first.token,second.reason.c_str());
    auto cameraChange=changed;cameraChange.camera.eye[0]+=.001f;auto newCamera=controller->step(cameraChange);check(newCamera.token!=second.token&&(!newCamera.lease||newCamera.lease!=second.lease),"Changed camera reused stale city lease");
    auto resize=cameraChange;resize.width=640;auto resized=controller->step(resize);check(resized.token!=newCamera.token&&(!resized.lease||resized.lease!=newCamera.lease),"Viewport change reused stale city lease");
    auto seek=resize;seek.frame.seeking=true;auto seeking=controller->step(seek);check(seeking.state==ExactCityState::Fallback&&!seeking.lease,"Seek did not choose fallback");
    seek.frame.seeking=false;seek.timeline++;auto after=ready(*controller,seek);check(after.state==ExactCityState::Ready&&after.token!=resized.token&&after.lease,after.reason.c_str());
    auto noTiming=seek;noTiming.timingValid=false;auto fallback=controller->step(noTiming);check(fallback.state==ExactCityState::Fallback&&!fallback.lease,"Invalid timing did not choose fallback");
    std::wstring borrowed=L"borrowed";auto unsafe=seek;unsafe.frame.transientNoticeText=&borrowed;fallback=controller->step(unsafe);check(fallback.state==ExactCityState::Fallback&&!fallback.lease,"Borrowed frame pointer accepted");
    auto invalid=seek;invalid.frame.sampleRate=0;auto rejected=ready(*controller,invalid);check(rejected.state==ExactCityState::Failed&&!rejected.lease&&!rejected.reason.empty(),"Invalid frame did not report fallback");
    controller->reset();auto restored=ready(*controller,r);check(restored.state==ExactCityState::Ready&&restored.token>first.token&&restored.lease,restored.reason.c_str());
    printf("PASS exact GPU cache: repeated frame reused one lease; changed sample/camera/viewport/timeline, seek, invalid timing/input and reset never reused stale data\n");return 0;
}catch(const std::exception& e){fprintf(stderr,"City cache controller test failed: %s\n",e.what());return 1;}}}
