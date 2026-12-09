#include "FilmTransport.hpp"
#include "CueBoundaries.hpp"
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <vector>
using macfilm::transport::FilmTransport;
using State=boo::TransportState;
static void require(bool b,const char* message){if(!b){std::fprintf(stderr,"FAIL: %s\n",message);std::exit(1);}}
static bool near(float a,float b){return std::abs(a-b)<1e-6f;}
int main(){
 constexpr int64_t rate=48000,end=boo::TimelineClock::kFullFilmSamples;
 int64_t driver=1234;boo::TimelineClock reference;reference.configure(rate,end);
 reference.setAudioSampleReader([&](int64_t& value){value=driver;return true;});reference.start(true,false);
 FilmTransport actual;require(!actual.tick(0).has_value(),"unstarted clock must reject tick");require(actual.start(driver),"start");
 auto compare=[&](int64_t value){driver=value;auto a=actual.tick(value);auto b=reference.tickFrame();
  require(a.has_value(),"tick missing");require(a->clock.samplePosition==b.samplePosition && a->clock.state==b.state && a->clock.source==b.source && a->clock.loopCount==b.loopCount && a->clock.loopedThisTick==b.loopedThisTick && a->clock.endedThisTick==b.endedThisTick,"source timeline mismatch");
  float fade=float(std::clamp(double(end-b.samplePosition)/(8*rate),0.0,1.0));require(near(a->endGain,fade),"source full-film fade mismatch");
  require(a->sourcePauseAudio==(b.state==State::Paused||b.state==State::Ended),"source audio-pause decision mismatch");return *a;};
 for(auto cue:kCueBoundaries){if(cue>0)compare(1234+cue-1);compare(1234+cue);}
 require(actual.state()==State::Ended&&actual.sample()==end,"one-shot film must stop at end");
 auto held=compare(1234+end+2000);require(held.clock.samplePosition==end && held.holdAudio && near(held.endGain,0),"end must remain stopped and silent");
 require(actual.restart(driver),"restart");reference.seekToSample(0);auto restarted=compare(driver);require(restarted.clock.samplePosition==0 && restarted.clock.state==State::Seeking,"restart timeline mismatch");
 auto resumed=compare(driver+100);require(resumed.clock.samplePosition==100,"restart must advance");
 require(!actual.tick(driver-1),"old presented timestamp accepted");require(!actual.seek(driver-1,15),"old seek timestamp accepted");
 int64_t before=actual.sample();require(!actual.setLoopRange(driver,100,50)&&actual.sample()==before,"invalid loop range changed state");
 require(actual.togglePause(driver),"pause");reference.togglePause();auto paused=compare(driver+1000);require(paused.clock.state==State::Paused&&paused.clock.samplePosition==before&&paused.holdAudio,"pause failed");
 require(actual.seek(driver,150*rate),"paused seek");reference.seekToSample(150*rate);auto seeking=compare(driver);require(seeking.clock.state==State::Seeking&&seeking.clock.samplePosition==150*rate&&!seeking.sourcePauseAudio&&seeking.holdAudio,"paused seek must keep audio held through transient Seeking state");
 auto pausedAgain=compare(driver+512);require(pausedAgain.clock.state==State::Paused&&pausedAgain.holdAudio,"paused seek did not remain held");
 require(actual.togglePause(driver),"resume");reference.togglePause();require(compare(driver+500).clock.samplePosition==150*rate+500,"resume mismatch");
 auto positionBeforeEpoch=actual.sample();require(actual.rebaseAudioEpoch(0),"route epoch rebase");
 auto newEpoch=actual.tick(300);require(newEpoch&&newEpoch->clock.samplePosition==positionBeforeEpoch+300,"route rebase jumped film time");
 FilmTransport fade;require(fade.start(0),"fade start");
 for(auto [sample,expected]:std::vector<std::pair<int64_t,float>>{{352*rate,1.f},{354*rate,.75f},{356*rate,.5f},{358*rate,.25f},{end-1,1.f/(8*rate)},{end,0.f}}){auto t=fade.tick(sample);require(t && near(t->endGain,expected),"fade boundary mismatch");}
 FilmTransport explore;require(explore.start(0),"explore start");auto expl=explore.tick(359*rate,true);require(expl&&near(expl->endGain,1),"explore bypasses end fade");
 FilmTransport looping;require(looping.start(100,true),"loop start");auto last=looping.tick(100+359*rate);require(last&&near(last->endGain,1),"loop fade must remain disabled");
 auto wrap=looping.tick(100+end+123);require(wrap&&wrap->clock.samplePosition==123&&wrap->clock.loopCount==1&&wrap->rephaseAfterLoop&&!wrap->holdAudio&&near(wrap->endGain,1),"loop wrap/phase policy");
 FilmTransport range;require(range.start(0),"range start");require(range.setLoopRange(0,350*rate,end),"set valid loop range");auto ranged=range.tick(9*rate);require(ranged&&near(ranged->endGain,1),"custom range must bypass end fade");
 std::printf("PASS shared Windows clock: %zu seven-act cue boundaries, one-shot end, restart, pause/seek/resume, 8s fade, loop and invalid-driver controls\n",kCueBoundaries.size());
}
