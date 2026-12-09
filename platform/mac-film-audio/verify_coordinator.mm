#import "FilmAudioCoordinator.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cmath>
#include "SoundtrackCrossfade.hpp"

@interface FilmAudioCoordinator (Verification)
- (void)simulateConfigurationChangeForTest;
- (uint64_t)testingLoopCount;
@end
static void require(bool ok,const char* message) { if(!ok) { std::fprintf(stderr,"FAIL: %s\n",message); std::exit(1); } }
static void offline(NSURL* root) {
    NSError* error=nil;
    NSURL* missing=[root URLByAppendingPathComponent:@"__missing_soundtrack_test__" isDirectory:YES];
    require(![[FilmAudioCoordinator alloc] initWithAssetRoot:missing offline:YES error:&error] && error!=nil,"missing assets must fail with error");
    error=nil;
    FilmAudioCoordinator* a=[[FilmAudioCoordinator alloc] initWithAssetRoot:root offline:YES error:&error];
    require(a && [a start:&error],"coordinator offline start");
    AVAudioFormat* format=[[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:2];
    AVAudioPCMBuffer* buf=[[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:512];
    auto render=[&] { require([a renderOffline:512 toBuffer:buf error:&error]==AVAudioEngineManualRenderingStatusSuccess,"offline render"); [NSThread sleepForTimeInterval:.003]; };
    for(int i=0;i<100 && a.filmFrame<4096;++i) render();
    require(a.filmFrame>=4096 && a.selectedSlot==1 && a.activeSlot==1,"startup clock/slot");
    // Test the actual offline output mixer against original FLAC samples.
    NSURL* volumeURL=[root URLByAppendingPathComponent:@"audio/01_neon_orchid.flac"];
    AVAudioFile* volumeFile=[[AVAudioFile alloc] initForReading:volumeURL error:&error];
    AVAudioPCMBuffer* volumeRef=[[AVAudioPCMBuffer alloc] initWithPCMFormat:volumeFile.processingFormat frameCapacity:512];
    require(volumeFile && volumeRef,"volume reference file");
    a.outputVolume=.5f;for(int i=0;i<4;++i)render();
    const uint64_t volumeTrack=a.trackFrame,volumeFilm=a.filmFrame;
    volumeFile.framePosition=volumeTrack;
    require([volumeFile readIntoBuffer:volumeRef frameCount:512 error:&error]&&volumeRef.frameLength==512,"volume reference samples");
    render();float volumeError=0.f;
    for(uint32_t i=0;i<512;++i)for(unsigned c=0;c<2;++c)
        volumeError=std::max(volumeError,std::abs(buf.floatChannelData[c][i]-volumeRef.floatChannelData[c][i]*macsoundtrack::seamGain(volumeTrack+i,volumeFile.length)*.5f));
    require(volumeError<1e-5f && a.filmFrame==volumeFilm+512 && a.trackFrame==volumeTrack+512,"half volume output or transport");
    a.outputVolume=0;for(int i=0;i<4;++i)render();for(uint32_t i=0;i<512;++i)require(buf.floatChannelData[0][i]==0 && buf.floatChannelData[1][i]==0,"zero volume output");
    a.outputVolume=1;
    uint64_t oldTrack=a.trackFrame;
    [a seekFilmToFrame:150ull*48000]; render();
    require(a.filmFrame==150ull*48000+512 && a.trackFrame==oldTrack+512,"scene seek disrupted song");
    a.paused=YES; for(int i=0;i<4;++i) render();
    uint64_t held=a.filmFrame, songHeld=a.trackFrame; for(int i=0;i<4;++i) render();
    require(a.filmFrame==held && a.trackFrame==songHeld,"pause did not hold clock/song after ramp");
    [a seekFilmToFrame:200ull*48000]; render();
    require(a.filmFrame==200ull*48000 && a.trackFrame==songHeld,"paused scene seek moved song");
    a.paused=NO; for(int i=0;i<4;++i) render();
    require(a.filmFrame==200ull*48000+2048 && a.trackFrame==songHeld+2048,"resume clock/song");
    a.muted=YES; for(int i=0;i<4;++i) render(); uint64_t mutedAt=a.filmFrame;
    for(int i=0;i<4;++i) render();
    require(a.filmFrame==mutedAt+2048,"mute stopped transport");
    for(uint32_t i=0;i<buf.frameLength;++i) require(buf.floatChannelData[0][i]==0 && buf.floatChannelData[1][i]==0,"muted audio nonzero");
    a.muted=NO; for(int i=0;i<4;++i) render();
    // Compare a real FLAC block against the source's eight-second gain rule
    // and the existing 576-frame raised-cosine master-gain smoothing.
    NSURL* firstTrack=[root URLByAppendingPathComponent:@"audio/01_neon_orchid.flac"];
    AVAudioFile* referenceFile=[[AVAudioFile alloc] initForReading:firstTrack error:&error];
    AVAudioPCMBuffer* reference=[[AVAudioPCMBuffer alloc] initWithPCMFormat:referenceFile.processingFormat frameCapacity:512];
    require(referenceFile&&reference,"fade reference file");
    a.looping=YES;uint64_t loopTrack=a.trackFrame;referenceFile.framePosition=loopTrack;
    require([referenceFile readIntoBuffer:reference frameCount:512 error:&error]&&reference.frameLength==512,"loop reference read");
    [a seekFilmToFrame:359ull*48000];render();float loopMaximum=0;
    for(uint32_t i=0;i<512;++i)for(unsigned c=0;c<2;++c)
        loopMaximum=std::max(loopMaximum,std::abs(buf.floatChannelData[c][i]-reference.floatChannelData[c][i]*macsoundtrack::seamGain(loopTrack+i,referenceFile.length)));
    require(loopMaximum<1e-5f,"loop mode incorrectly faded the soundtrack");a.looping=NO;
    uint64_t fadeTrack=a.trackFrame;
    referenceFile.framePosition=fadeTrack;require([referenceFile readIntoBuffer:reference frameCount:512 error:&error]&&reference.frameLength==512,"fade reference read");
    [a seekFilmToFrame:356ull*48000];render();float maximum=0;
    for(uint32_t i=0;i<512;++i) {
        const float u=float(i+1)/576.f,smooth=.5f*(1.f-std::cos(float(macsoundtrack::kPi)*u));
        const float filmGain=1.f-.5f*smooth,seam=macsoundtrack::seamGain(fadeTrack+i,referenceFile.length);
        for(unsigned c=0;c<2;++c) maximum=std::max(maximum,std::abs(buf.floatChannelData[c][i]-reference.floatChannelData[c][i]*seam*filmGain));
    }
    require(maximum<1e-5f,"film fade differs from source gain/reference audio");
    const uint64_t beforeSongEnd=a.trackFrame;
    [a seekFilmToFrame:360ull*48000-100];render();
    require(a.filmEnded && a.filmFrame==360ull*48000 && a.trackFrame==beforeSongEnd+100,"song did not stop at one-shot endpoint");
    for(uint32_t i=100;i<512;++i)require(buf.floatChannelData[0][i]==0.f&&buf.floatChannelData[1][i]==0.f,"song played after endpoint");
    const uint64_t heldSong=a.trackFrame;render();require(a.trackFrame==heldSong,"ended song position advanced");
    [a seekFilmToFrame:0];render();require(!a.filmEnded && a.trackFrame==heldSong+512,"replay reset or failed to resume the song");
    require([a selectSlot:0],"select synth");
    for(int i=0;i<100 && a.activeSlot!=0;++i) render();
    require(a.activeSlot==0 && a.selectedSlot==0,"synth selection");
    for(int i=0;i<4;++i) render();
    require(a.trackFrame==a.filmFrame,"synth start not aligned with clock");
    [a seekFilmToFrame:25ull*48000]; for(int i=0;i<4;++i) render();
    require(a.filmFrame==25ull*48000+2048 && a.trackFrame==a.filmFrame,"synth scene seek not aligned with clock");
    a.looping=YES;const uint64_t beforeLoop=[a testingLoopCount];[a seekFilmToFrame:360ull*48000-256]; for(int i=0;i<4;++i) render();
    require(a.filmFrame==1792 && a.trackFrame==a.filmFrame && !a.filmEnded && [a testingLoopCount]==beforeLoop+1,"synth/film loop metadata");
    [a seekFilmToFrame:360ull*48000];render();require(a.filmFrame==512 && !a.filmEnded && [a testingLoopCount]==beforeLoop+1,"seek to loop endpoint did not wrap or was reported as natural loop");
    a.looping=NO;[a seekFilmToFrame:360ull*48000-256];render();
    require(a.filmFrame==360ull*48000 && a.filmEnded,"one-shot did not stop at film end");
    for(uint32_t i=256;i<512;++i)require(buf.floatChannelData[0][i]==0.f&&buf.floatChannelData[1][i]==0.f,"audio continued past film end");
    render();for(uint32_t i=0;i<512;++i)require(buf.floatChannelData[0][i]==0.f&&buf.floatChannelData[1][i]==0.f,"ended audio not silent");
    require(a.filmFrame==360ull*48000 && a.filmEnded,"ended film did not hold");
    a.looping=YES;render();require(a.filmFrame==360ull*48000 && a.filmEnded,"enabling loop unexpectedly restarted ended film");
    a.looping=NO;[a seekFilmToFrame:UINT64_MAX];render();require(a.filmFrame==360ull*48000 && a.filmEnded,"out-of-range seek did not clamp at end");
    [a seekFilmToFrame:0];render();require(a.filmFrame==512 && !a.filmEnded,"replay did not restart");
    require(a.cycleForward==1,"synth forward cycle");
    for(int i=0;i<100 && a.activeSlot!=1;++i) render(); for(int i=0;i<4;++i) render();
    require(a.activeSlot==1 && a.selectedSlot==1,"cycle to track1");
    require(a.cycleBackward==0,"track1 backward cycle");
    for(int i=0;i<100 && a.activeSlot!=0;++i) render(); for(int i=0;i<4;++i) render();
    require(a.activeSlot==0 && a.selectedSlot==0,"cycle to synth");
    require(a.cycleBackward==4,"synth backward cycle");
    for(int i=0;i<100 && a.activeSlot!=4;++i) render(); for(int i=0;i<4;++i) render();
    require(a.activeSlot==4 && a.selectedSlot==4,"cycle to track4");
    require(a.cycleForward==0,"track4 forward cycle");
    for(int i=0;i<100 && a.activeSlot!=0;++i) render(); for(int i=0;i<4;++i) render();
    require(a.activeSlot==0 && ![a selectSlot:5],"unsupported external slot");
    require([a selectSlot:4],"select track4 for automatic advance");
    for(int i=0;i<100 && a.activeSlot!=4;++i) render(); for(int i=0;i<4;++i) render();
    NSURL* track4=[[[root URLByAppendingPathComponent:@"audio" isDirectory:YES] URLByAppendingPathComponent:@"04_glass_dragon.flac"] copy];
    AVAudioFile* file=[[AVAudioFile alloc] initForReading:track4 error:&error];
    require(file && [a seekTrackToFrame:file.length-20000],"automatic advance seek");
    for(int i=0;i<200 && a.activeSlot!=1;++i) render();
    require(a.activeSlot==1 && a.selectedSlot==1,"automatic advance did not update selection");
    uint64_t frame=0; require(![a estimatePresentedFilmFrame:&frame],"offline presentation must be unavailable");
    require(!a.underrunFrames && !a.decoderFailures,"coordinator audio failure"); [a stop];
    std::puts("Coordinator offline: PASS; real-FLAC end fade, one-shot stop/replay, loop, song continuity, paused seek and cycle boundaries");
}
static void live(NSURL* root) {
    NSError* error=nil; FilmAudioCoordinator* a=[[FilmAudioCoordinator alloc] initWithAssetRoot:root offline:NO error:&error];
    require(a!=nil,"coordinator live init"); a.outputVolume=0; require([a start:&error],"coordinator live start");
    uint64_t position=0;
    for(int i=0;i<200 && ![a estimatePresentedFilmFrame:&position];++i) [NSThread sleepForTimeInterval:.01];
    require(position>0 && position<a.filmFrame,"live presentation estimate");
    uint64_t track=a.trackFrame; [a seekFilmToFrame:123ull*48000]; [NSThread sleepForTimeInterval:.12];
    require(a.filmFrame>123ull*48000 && a.trackFrame>track && a.trackFrame<48000*2,"live scene seek interrupted song");
    a.paused=YES; [NSThread sleepForTimeInterval:.12]; uint64_t held=a.filmFrame; [NSThread sleepForTimeInterval:.1]; require(a.filmFrame==held,"live paused clock");
    [a seekFilmToFrame:80ull*48000]; [NSThread sleepForTimeInterval:.08]; require(a.filmFrame==80ull*48000,"live paused seek");
    a.paused=NO; [NSThread sleepForTimeInterval:.12];
    bool got=false; for(int i=0;i<100 && !(got=[a estimatePresentedFilmFrame:&position]);++i) [NSThread sleepForTimeInterval:.01];
    require(got && position>=80ull*48000 && position<a.filmFrame,"live resumed presentation estimate");
    [a simulateConfigurationChangeForTest]; require(a.presentationTimingInvalid && ![a estimatePresentedFilmFrame:&position],"route invalidation");
    [a stop]; require(![a estimatePresentedFilmFrame:&position],"stopped estimate");
    require([a start:&error],"restart after route invalidation");
    got=false; for(int i=0;i<100 && !(got=[a estimatePresentedFilmFrame:&position]);++i) [NSThread sleepForTimeInterval:.01];
    require(got,"restart estimate"); [a stop]; require(!a.underrunFrames && !a.decoderFailures,"live audio failure");
    std::puts("Coordinator live: PASS; muted output, estimated clock, track-continuous seek, pause/resume and simulated route invalidation/restart");
}
int main(int argc,char** argv) { @autoreleasepool {
    require(argc==3,"usage: --offline|--live assets"); NSURL* root=[NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[2]] isDirectory:YES];
    if(!std::strcmp(argv[1],"--offline")) offline(root); else if(!std::strcmp(argv[1],"--live")) live(root); else return 2;
} }
