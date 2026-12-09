#import "../mac-film-audio/ManualSoundtrack.h"
#import "StreamDecoder.h"
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
static void check(bool ok,const char *why){if(!ok){std::fprintf(stderr,"FAIL custom mixer: %s\n",why);std::exit(1);}}
int main(int argc,const char **argv){@autoreleasepool{
 check(argc==3,"assets and temporary directory");NSError *error=nil;
 NSURL *url=[[NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[2]] isDirectory:YES] URLByAppendingPathComponent:@"custom.wav"];
 AVAudioFormat *source=[[AVAudioFormat alloc] initStandardFormatWithSampleRate:44100 channels:1];
 {AVAudioFile *file=[[AVAudioFile alloc] initForWriting:url settings:source.settings commonFormat:AVAudioPCMFormatFloat32 interleaved:NO error:&error];check(file!=nil,"create source");AVAudioPCMBuffer *b=[[AVAudioPCMBuffer alloc] initWithPCMFormat:source frameCapacity:1024];for(unsigned base=0;base<44100;base+=1024){b.frameLength=std::min<unsigned>(1024,44100-base);for(unsigned i=0;i<b.frameLength;++i)b.floatChannelData[0][i]=.25f*std::sin(2*M_PI*440*(base+i)/44100.);check([file writeFromBuffer:b error:&error],"write source");}}
 FilmStreamDecoder *decoder=[[FilmStreamDecoder alloc] initWithURL:url error:&error];check(decoder&&decoder.outputLength==48000,"source validation");
 NSURL *assets=[NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]] isDirectory:YES];ManualSoundtrack *audio=[[ManualSoundtrack alloc] initWithAssetRoot:assets offline:YES error:&error];check(audio&&[audio start:&error],"offline mixer start");
 AVAudioFormat *fmt=[[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:2];AVAudioPCMBuffer *out=[[AVAudioPCMBuffer alloc] initWithPCMFormat:fmt frameCapacity:512];
 auto render=[&]{check([audio renderOffline:512 toBuffer:out error:&error]==AVAudioEngineManualRenderingStatusSuccess,"render");[NSThread sleepForTimeInterval:.003];};
 for(int i=0;i<100&&audio.renderedFilmFrame<4096;++i)render();check(audio.activeSlot==1,"bundled startup");
 check([audio installExternalURL:url outputFrames:(uint32_t)decoder.outputLength],"install custom");for(int i=0;i<150&&audio.activeSlot!=5;++i)render();check(audio.activeSlot==5,"custom not selected");
 for(int i=0;i<20;++i)render();double energy=0,difference=0;for(unsigned i=0;i<out.frameLength;++i){energy+=out.floatChannelData[0][i]*out.floatChannelData[0][i];difference+=std::abs(out.floatChannelData[0][i]-out.floatChannelData[1][i]);}check(energy>1&&difference<.01,"custom audio must produce matching nonzero stereo samples");
 uint64_t beforeSong=audio.activeFrame,beforeFilm=audio.renderedFilmFrame;[audio seekFilmToFrame:123*48000];render();check(audio.renderedFilmFrame==123*48000+512&&audio.activeFrame==(beforeSong+512)%48000,"film seek disrupted custom track");check(beforeFilm>0,"film was running");
 audio.paused=YES;for(int i=0;i<4;++i)render();uint64_t held=audio.activeFrame;for(int i=0;i<4;++i)render();check(audio.activeFrame==held,"custom pause");audio.paused=NO;
 for(int i=0;i<120;++i)render();check(audio.activeSlot==5&&audio.activeFrame<48000,"custom loop left slot or exceeded length");check(!audio.underrunFrames&&!audio.decoderFailures,"unexpected custom playback underrun or decoder failure");
 NSURL *missing=[url URLByAppendingPathExtension:@"missing"];uint64_t failures=audio.decoderFailures;check([audio installExternalURL:missing outputFrames:48000],"queue missing candidate");for(int i=0;i<150&&audio.decoderFailures==failures;++i)render();check(audio.decoderFailures>failures&&audio.activeSlot==5,"bad replacement displaced existing custom");
 check([audio selectSlot:1 filmFrame:0],"return to bundled track");for(int i=0;i<150&&audio.activeSlot!=1;++i)render();check(audio.activeSlot==1,"bundled fallback failed");
 check([audio selectSlot:5 filmFrame:0],"reselect previously accepted custom track");for(int i=0;i<150&&audio.activeSlot!=5;++i)render();check(audio.activeSlot==5,"failed import did not restore previous custom track");
 check([audio seekTrackToFrame:24000],"seek custom track midpoint");uint64_t seekSeq=audio.latestCommandSequence;for(int i=0;i<150&&audio.appliedCommandSequence<seekSeq;++i)render();check(audio.appliedCommandSequence==seekSeq&&audio.activeFrame>=24000&&audio.activeFrame<30000,"custom track seek not acknowledged");
 audio.looping=NO;const uint64_t prior=audio.activeFrame;[audio seekFilmToFrame:360ull*48000-256];render();check(audio.filmEnded&&audio.activeFrame==(prior+256)%48000,"custom one-shot stop");uint64_t stopped=audio.activeFrame;render();check(audio.activeFrame==stopped,"ended custom track advanced");[audio seekFilmToFrame:0];render();check(!audio.filmEnded&&audio.activeFrame==(stopped+512)%48000,"custom replay did not retain song position");[audio stop];
 std::puts("PASS offline custom conversion, select, song-continuous film seek, pause, loop, failed replacement rollback and bundled return");return 0;
}}
