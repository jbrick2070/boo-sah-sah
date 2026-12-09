#import "../mac-film-audio/FilmAudioCoordinator.h"
#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cmath>
static void check(bool ok,const char *why){if(!ok){std::fprintf(stderr,"FAIL custom coordinator: %s\n",why);std::exit(1);}}
int main(int argc,const char **argv){@autoreleasepool{
 check(argc==3,"arguments");NSError *error=nil;NSURL *root=[NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]] isDirectory:YES];NSURL *dir=[NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[2]] isDirectory:YES];NSURL *url=[dir URLByAppendingPathComponent:@"custom.wav"];
 FilmAudioCoordinator *a=[[FilmAudioCoordinator alloc] initWithAssetRoot:root offline:YES error:&error];check(a&&[a start:&error],"start");
 AVAudioFormat *format=[[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:2];AVAudioPCMBuffer *out=[[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:512];
 auto render=[&]{check([a renderOffline:512 toBuffer:out error:&error]==AVAudioEngineManualRenderingStatusSuccess,"render");[NSThread sleepForTimeInterval:.003];};
 auto pump=[&]{[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];};
 for(int i=0;i<100&&a.filmFrame<4096;++i)render();
 __block BOOL done=NO;__block NSError *result=nil;[a loadExternalURL:url completion:^(NSError *e){result=e;done=YES;}];for(int i=0;i<300&&!done;++i)pump();check(done&&!result&&a.selectedSlot==5,"validated import queued");
 for(int i=0;i<150&&a.activeSlot!=5;++i)render();check(a.activeSlot==5&&[a.customTrackName isEqualToString:@"custom.wav"],"custom selection acknowledged");
 const uint64_t old=a.trackFrame;[a seekFilmToFrame:9000000];render();check(a.trackFrame==(old+512)%48000,"film seek interrupted custom song");check(!a.underrunFrames&&!a.decoderFailures,"unexpected custom playback underrun or decoder failure");
 NSURL *missing=[dir URLByAppendingPathComponent:@"missing.mp3"];done=NO;result=nil;[a loadExternalURL:missing completion:^(NSError *e){result=e;done=YES;}];for(int i=0;i<300&&!done;++i)pump();check(done&&result&&a.activeSlot==5&&[a.customTrackName isEqualToString:@"custom.wav"]&&a.customImportError,"failed validation must preserve custom track");
 check(a.cycleBackward==1,"backward cycle from external must select track 1");for(int i=0;i<150&&a.activeSlot!=1;++i)render();check(a.activeSlot==1,"bundled switch");check([a selectSlot:5],"reselect custom");for(int i=0;i<150&&a.activeSlot!=5;++i)render();check(a.activeSlot==5,"custom reselect");
 __block int calls=0;__block NSError *first=nil,*second=nil;[a loadExternalURL:url completion:^(NSError *e){first=e;++calls;}];[a loadExternalURL:missing completion:^(NSError *e){second=e;++calls;}];for(int i=0;i<300&&calls<2;++i)pump();check(calls==2&&first&&second&&a.activeSlot==5,"latest import wins and errors preserve track");
 [a stop];std::puts("PASS async custom validation, selection, seek continuity, failures, stale import cancellation and original cycling");return 0;
}}
