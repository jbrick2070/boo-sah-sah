#import "../mac-film-audio/FilmAudioCoordinator.h"
#include "../mac-film-audio/SoundtrackCrossfade.hpp"
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
static void check(bool ok,const char* why){if(!ok){std::fprintf(stderr,"FAIL startup audio: %s\n",why);std::exit(1);}}
static void run(NSURL* root,bool deferredSeek){
 NSError *error=nil;FilmAudioCoordinator *audio=[[FilmAudioCoordinator alloc] initWithAssetRoot:root offline:YES error:&error];check(audio!=nil,"coordinator init");
 check(audio.filmFrame==0&&audio.trackFrame==0,"initial heads");audio.paused=YES;[NSThread sleepForTimeInterval:.03];check(audio.filmFrame==0&&audio.trackFrame==0,"stopped engine advanced");
 if(deferredSeek)[audio requestFilmSeekToFrame:150ull*48000];
 audio.paused=NO;check([audio start:&error],"start after gate");
 AVAudioFormat *format=[[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:2];AVAudioPCMBuffer *actual=[[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:512];
 for(int i=0;i<200 && audio.filmFrame==0;++i){check([audio renderOffline:512 toBuffer:actual error:&error]==AVAudioEngineManualRenderingStatusSuccess,"render");[NSThread sleepForTimeInterval:.003];}
 check(audio.filmFrame==(deferredSeek?150ull*48000+512:512) && audio.trackFrame==512,"first block lost or seek not applied");
 NSURL *url=[root URLByAppendingPathComponent:@"audio/01_neon_orchid.flac"];AVAudioFile *file=[[AVAudioFile alloc] initForReading:url error:&error];AVAudioPCMBuffer *expected=[[AVAudioPCMBuffer alloc] initWithPCMFormat:file.processingFormat frameCapacity:512];check(file&&expected&&[file readIntoBuffer:expected frameCount:512 error:&error]&&expected.frameLength==512,"reference block");
 float maxError=0;for(unsigned i=0;i<512;++i)for(unsigned c=0;c<2;++c)maxError=std::max(maxError,std::abs(actual.floatChannelData[c][i]-expected.floatChannelData[c][i]*macsoundtrack::seamGain(i,file.length)));
 check(maxError<1e-5f,"first soundtrack samples differ from reference");check(!audio.underrunFrames&&!audio.decoderFailures,"unexpected decoder issue");[audio stop];
}
int main(int argc,const char **argv){@autoreleasepool {check(argc==2,"asset argument");NSURL *root=[NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]] isDirectory:YES];run(root,false);run(root,true);NSError *error=nil;FilmAudioCoordinator *cancel=[[FilmAudioCoordinator alloc] initWithAssetRoot:root offline:YES error:&error];check(cancel!=nil,"cancel init");[cancel stop];check(cancel.filmFrame==0&&cancel.trackFrame==0,"stop before start");std::puts("PASS stopped-engine silence/zero heads, first FLAC samples, pre-start seek and cancellation (offline)");return 0;}}
