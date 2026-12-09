#import "../mac-film-audio/FilmAudioCoordinator.h"
#include "FilmTransport.hpp"
#include "PresentedSampleMap.hpp"
#include "CueBoundaries.hpp"
#include <cstdio>
#include <cstdlib>
using namespace macfilm::transport;
static void check(bool ok,const char* message){if(!ok){std::fprintf(stderr,"FAIL: %s\n",message);std::exit(1);}}
int main(int argc,char**argv){@autoreleasepool{
 check(argc==2,"assets argument");NSError* error=nil;NSURL* assets=[NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]] isDirectory:YES];
 FilmAudioCoordinator* audio=[[FilmAudioCoordinator alloc] initWithAssetRoot:assets offline:YES error:&error];check(audio&&[audio start:&error],"offline coordinator start");
 AVAudioFormat* format=[[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:2];AVAudioPCMBuffer* buffer=[[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:512];check(buffer!=nil,"offline audio buffer");
 auto render=[&]{check([audio renderOffline:512 toBuffer:buffer error:&error]==AVAudioEngineManualRenderingStatusSuccess,"audio block");[NSThread sleepForTimeInterval:.003];};
 for(int i=0;i<100 && audio.filmFrame<4096;++i)render();check(audio.filmFrame>=4096&&audio.activeSlot==1,"audio prebuffer");
 PresentedSampleMap map(48000);check(map.beginEpoch(0),"presentation map");FilmTransport film;check(film.start(0),"film start");uint64_t driver=0,host=1000,lastTimeline=0;
 for(size_t i=0;i+1<kCueBoundaries.size();++i){
  const uint64_t cue=kCueBoundaries[i],track=audio.trackFrame;uint64_t timeline=[audio requestFilmSeekToFrame:cue];lastTimeline=timeline;check(film.seek(driver,cue),"film cue seek");render();
  check(audio.filmFrame==cue+512 && audio.trackFrame==track+512,"audio song continuity at film cue");
  FilmAudioBandSnapshot bands{};check([audio copyBandSnapshot:&bands]&&bands.timelineSequence==timeline&&bands.filmFrameStart==cue,"source block cue identity");
  check(map.publish(host,driver,512,timeline),"presented sample map publish");auto presented=map.estimate(host+511);check(presented&&presented->timeline==timeline&&presented->sample==driver+511,"presented block identity");
  auto tick=film.tick(presented->sample);check(tick&&tick->clock.samplePosition==int64_t(cue+511),"film and source block alignment");
  driver+=512;host+=512;
 }
 // Hold long enough for the existing 576-sample pause ramp to complete.
 check(film.togglePause(driver),"pause policy");audio.paused=YES;
 for(int i=0;i<4;++i){render();check(map.publish(host,driver,512,lastTimeline),"paused block publish");driver+=512;host+=512;}
 const uint64_t heldTrack=audio.trackFrame,target=130ull*48000;
 uint64_t pausedSequence=[audio requestFilmSeekToFrame:target];check(film.seek(driver,target),"paused cue seek");render();
 check(map.publish(host,driver,512,pausedSequence),"paused seek block publish");auto seekTick=film.tick(driver+511);
 check(seekTick&&seekTick->clock.state==boo::TransportState::Seeking&&!seekTick->sourcePauseAudio&&seekTick->holdAudio,"paused seek policy must hold audio");
 check(audio.filmFrame==target && audio.trackFrame==heldTrack,"paused seek moved audio transport");
 for(uint32_t i=0;i<buffer.frameLength;++i)check(buffer.floatChannelData[0][i]==0.f&&buffer.floatChannelData[1][i]==0.f,"paused seek produced nonzero output");
 // Two UI frame-step requests may arrive before the next audio callback. The
 // newest timeline must win without resuming the paused soundtrack.
 [audio requestFilmSeekToFrame:target+800];
 const uint64_t latestStep=[audio requestFilmSeekToFrame:target+1600];render();
 check(audio.filmFrame==target+1600 && audio.trackFrame==heldTrack && audio.isPaused,"queued paused steps lost latest position or moved audio");
 FilmAudioBandSnapshot stepBands{};check([audio copyBandSnapshot:&stepBands]&&stepBands.timelineSequence==latestStep,"queued paused step has stale timeline");
 for(uint32_t i=0;i<buffer.frameLength;++i)check(buffer.floatChannelData[0][i]==0.f&&buffer.floatChannelData[1][i]==0.f,"queued paused steps produced nonzero output");
 driver+=512;host+=512;check(film.togglePause(driver),"resume policy");audio.paused=NO;
 // The actual coordinator must now stop where the shared policy stops.
 const uint64_t end=boo::TimelineClock::kFullFilmSamples;uint64_t timeline=[audio requestFilmSeekToFrame:end-256];check(film.seek(driver,end-256),"end seek");render();
 check(map.publish(host,driver,512,timeline),"end-block publication");auto before=film.tick(driver+255);auto atEnd=film.tick(driver+256);
 check(before&&atEnd&&atEnd->clock.state==boo::TransportState::Ended&&atEnd->holdAudio&&atEnd->endGain==0,"one-shot policy at end");
 check(audio.filmFrame==end && audio.filmEnded,"coordinator did not stop at the one-shot boundary");check(!audio.underrunFrames&&!audio.decoderFailures,"audio underrun or decoder failure");[audio stop];
 std::puts("PASS offline coordinator: seven source cue seeks preserve FLAC position; paused seek and queued frame steps hold silence; synthetic presentation count aligns each source block; coordinator stops at one-shot end");return 0;
}}
