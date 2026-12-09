#include "PresentedSampleMap.hpp"
#include "FilmTransport.hpp"
#include <cstdio>
#include <atomic>
#include <thread>
#include <cstdlib>
using namespace macfilm::transport;
static void check(bool b,const char* message){if(!b){std::fprintf(stderr,"FAIL: %s\n",message);std::exit(1);}}
int main(){
 PresentedSampleMap map(48000);check(!map.estimate(100),"invalid before epoch");check(map.beginEpoch(10),"epoch start");
 check(map.publish(1000,0,512,1),"first block");check(!map.estimate(1009),"latency before first block");
 auto first=map.estimate(1010);check(first&&first->sample==0&&first->timeline==1,"first presented sample");
 auto end=map.estimate(1521);check(end&&end->sample==511,"last sample of block");check(!map.estimate(1522),"no extrapolation beyond available block");
 check(map.publish(1512,512,512,2),"timeline seek block");auto old=map.estimate(1521),next=map.estimate(1522);check(old&&next&&old->timeline==1&&next->timeline==2&&next->sample==512,"sample and timeline at seek boundary");
 // Ring overwrites old records without aliasing and never wraps the six-minute count.
 uint64_t host=2024,sample=1024;for(int i=0;i<34000;++i){check(map.publish(host,sample,512,2),"contiguous sample publish");host+=512;sample+=512;}
 auto latest=map.estimate(host+9);check(latest&&latest->sample==sample-1&&latest->sample>360ull*48000,"presented count wrapped at film end");
 check(!map.estimate(1010),"overwritten record accepted");check(!map.publish(host,sample+1,512,2)&&!map.estimate(host),"non-contiguous frame did not invalidate");
 check(map.beginEpoch(10)&&map.publish(40000000,0,512,3),"new route epoch");auto reset=map.estimate(40000010);check(reset&&reset->sample==0&&reset->timeline==3&&reset->epoch>first->epoch,"new epoch identity");
 FilmTransport film;check(film.start(0),"transport start");auto shot=film.tick(2000);check(shot&&shot->clock.samplePosition==2000,"initial transport");check(film.rebaseAudioEpoch(0),"source rebase");auto same=film.tick(0);check(same&&same->clock.samplePosition==2000,"rebase changed film frame");
 auto progressed=film.tick(300);check(progressed&&progressed->clock.samplePosition==2300,"rebase failed to advance");
 map.invalidate();check(!map.estimate(40000010),"stopped epoch available");
 PresentedSampleMap outOfOrder(48000);check(outOfOrder.beginEpoch(0)&&outOfOrder.publish(1000,0,512,1),"host order setup");
 check(!outOfOrder.publish(999,512,512,1)&&!outOfOrder.estimate(1000),"out-of-order host did not invalidate");
 // A pathological overlapping timestamp may expose an older record after a
 // newer one ends; the transport rejects the resulting backward driver.
 PresentedSampleMap overlap(48000);check(overlap.beginEpoch(0)&&overlap.publish(1000,0,512,1)&&overlap.publish(1100,512,100,1),"overlap setup");
 auto high=overlap.estimate(1199),lower=overlap.estimate(1200);FilmTransport guarded;check(high&&lower&&lower->sample<high->sample&&guarded.start(0),"overlap fixture");
 check(guarded.tick(int64_t(high->sample)).has_value()&&!guarded.tick(int64_t(lower->sample)).has_value(),"backward presented estimate was accepted");
 PresentedSampleMap bad(0);check(!bad.beginEpoch(0),"invalid timebase accepted");
 check(!clockDriver(PresentedSample{uint64_t(INT64_MAX)+1,0,0}),"overflowing driver accepted");
 PresentedSampleMap concurrent(48000);check(concurrent.beginEpoch(10),"concurrent epoch");
 std::atomic<bool> ready{false},done{false},failed{false};std::atomic<uint64_t> now{0},observed{0};
 std::thread reader([&]{ready.store(true);while(!done.load()||now.load()==0){uint64_t t=now.load();if(!t)continue;auto got=concurrent.estimate(t);if(got){if(got->sample!=t-5010 || got->timeline!=7)failed.store(true);observed.fetch_add(1);}}});
 while(!ready.load())std::this_thread::yield();
 for(uint64_t i=0;i<50000;++i){uint64_t start=i*512;check(concurrent.publish(5000+start,start,512,7),"concurrent publish");now.store(5000+start+511+10);if(i==0)while(!observed.load()&&!failed.load())std::this_thread::yield();if((i&7)==0)std::this_thread::yield();}
 done.store(true);reader.join();check(!failed.load()&&observed.load()>0,"concurrent reader saw torn sample");
 std::puts("PASS monotonic presented-sample map: latency boundaries, seek epochs, >360s count, stale/invalid data and route rebase");
}
