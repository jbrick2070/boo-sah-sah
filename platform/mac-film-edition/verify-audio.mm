#import "../mac-film-audio/ManualSoundtrack.h"
#import "../mac-film-audio/FilmAudioCoordinator.h"
#include "boo/audio.hpp"
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <vector>
static void check(bool ok,const char* why){if(!ok){std::fprintf(stderr,"FAIL edition audio: %s\n",why);std::exit(1);}}
int main(int argc,const char**argv){@autoreleasepool{
 check(argc==2,"assets argument");NSError *error=nil;NSURL *assets=[NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]] isDirectory:YES];
 ManualSoundtrack *audio=[[ManualSoundtrack alloc] initWithAssetRoot:assets offline:YES error:&error];check(audio&&[audio start:&error],"offline startup");
 AVAudioFormat *format=[[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:2];AVAudioPCMBuffer *buffer=[[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:512];
 auto render=[&]{check([audio renderOffline:512 toBuffer:buffer error:&error]==AVAudioEngineManualRenderingStatusSuccess,"offline render");[NSThread sleepForTimeInterval:.003];};
 for(int i=0;i<100&&audio.renderedFilmFrame<4096;++i)render();check(!audio.midnightEdition&&audio.editionToken==0&&audio.appliedEditionToken==0&&audio.activeSlot==1,"Family default");
 // The bundled recording must be unaffected by switching story edition.
 NSURL *path=[assets URLByAppendingPathComponent:@"audio/01_neon_orchid.flac"];AVAudioFile *file=[[AVAudioFile alloc] initForReading:path error:&error];AVAudioPCMBuffer *ref=[[AVAudioPCMBuffer alloc] initWithPCMFormat:file.processingFormat frameCapacity:512];check(file&&ref,"FLAC reference");
 uint64_t track=audio.activeFrame;file.framePosition=track;check([file readIntoBuffer:ref frameCount:512 error:&error]&&ref.frameLength==512,"FLAC block");audio.midnightEdition=YES;check(audio.editionToken==3&&audio.appliedEditionToken==0,"requested edition must await callback");render();check(audio.appliedEditionToken==audio.editionToken,"callback edition receipt");float maxError=0;
 for(unsigned i=0;i<512;++i)for(unsigned c=0;c<2;++c)maxError=std::max(maxError,std::abs(buffer.floatChannelData[c][i]-ref.floatChannelData[c][i]));
 check(maxError<1e-5f&&audio.midnightEdition,"edition changed bundled audio");
 // Select the original synth in Midnight and compare steady state and both
 // live edition transitions directly against the shared Windows synthesizer.
 const uint64_t start=80ull*48000;check([audio selectSlot:0 filmFrame:start],"synth select");for(int i=0;i<150&&audio.activeSlot!=0;++i)render();check(audio.activeSlot==0,"synth switch");
 for(int i=0;i<8;++i)render();uint64_t at=audio.activeFrame;check(at>=start&&at-start<48000,"synth position");
 boo::AudioSynthesizer48k source;source.setDurationSamples(360ull*48000);source.setEdition(boo::Edition::Midnight);source.reset(start,1.f);
 std::vector<float> discarded((at-start)*2);check(source.renderFrames(discarded.data(),uint32_t(at-start),false,false,1.f)==at-start,"advance source");
 std::vector<float> expected(1024);double errors[3]={0,0,0};int phase=0;
 for(bool midnight:{true,false,true}) {audio.midnightEdition=midnight;source.setEdition(midnight?boo::Edition::Midnight:boo::Edition::Family);for(int block=0;block<5;++block){check(source.renderFrames(expected.data(),512,false,false,1.f)==512,"render reference");render();check(audio.appliedEditionToken==audio.editionToken,"edition token not acknowledged");for(unsigned i=0;i<512;++i)for(unsigned c=0;c<2;++c)errors[phase]=std::max(errors[phase],double(std::abs(buffer.floatChannelData[c][i]-std::clamp(expected[2*i+c],-1.f,1.f))));}++phase;}
 check(errors[0]<1e-5&&errors[1]<1e-5&&errors[2]<1e-5,"synth edition samples diverged from shared source");
 check(!audio.underrunFrames&&!audio.decoderFailures,"audio failures");[audio stop];
 FilmAudioCoordinator *coordinator=[[FilmAudioCoordinator alloc] initWithAssetRoot:assets offline:YES error:&error];check(coordinator&&[coordinator start:&error],"coordinator start");
 check(!coordinator.midnightEdition&&coordinator.editionToken==0,"coordinator Family default");coordinator.midnightEdition=YES;check(coordinator.editionToken==3&&coordinator.appliedEditionToken==0,"coordinator requested token");
 check([coordinator renderOffline:512 toBuffer:buffer error:&error]==AVAudioEngineManualRenderingStatusSuccess&&coordinator.appliedEditionToken==3,"coordinator callback token");
 coordinator.midnightEdition=NO;check(coordinator.editionToken==4,"coordinator return token");check([coordinator renderOffline:512 toBuffer:buffer error:&error]==AVAudioEngineManualRenderingStatusSuccess&&coordinator.appliedEditionToken==4,"coordinator Family receipt");[coordinator stop];
 std::printf("PASS Family default, unchanged bundled FLAC, Midnight synth and two offline source-exact edition transitions; errors %.8g %.8g %.8g\n",errors[0],errors[1],errors[2]);return 0;
}}
