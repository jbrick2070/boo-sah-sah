#import "ManualSoundtrack.h"
#import "SoundtrackTransition.h"
#include "SoundtrackCrossfade.hpp"
#include "boo/audio.hpp"
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <vector>

@interface ManualSoundtrack (Verification)
- (void)installVerificationTap:(AVAudioNodeTapBlock)block;
- (void)removeVerificationTap;
@end
static void require(bool yes,const char* message) { if(!yes) { std::fprintf(stderr,"FAIL: %s\n",message); std::exit(1); } }
struct Capture { static constexpr size_t cap=96000; float l[cap]{},r[cap]{}; std::atomic<size_t> n{0}; };
static double findSequence(const float* left,const float* right,size_t count,const std::vector<float>& refL,const std::vector<float>& refR) {
    double best=1e9;
    for(size_t pos=0;pos+refL.size()<=count;++pos) {
        bool possible=true;
        for(size_t k: {size_t(32),size_t(128),size_t(320),size_t(640),size_t(900),size_t(1200),size_t(1800),size_t(2500)})
            if(k<refL.size() && std::fabs(left[pos+k]-refL[k])>1e-5f) { possible=false; break; }
        if(!possible) continue;
        double error=0;
        for(size_t i=0;i<refL.size();++i) { error=std::max(error,double(std::fabs(left[pos+i]-refL[i]))); error=std::max(error,double(std::fabs(right[pos+i]-refR[i]))); }
        best=std::min(best,error);
    }
    return best;
}
static NSString* trackName(unsigned slot) {
    return @[@"01_neon_orchid.flac",@"02_acid_lotus.flac",@"03_velvet_cipher.flac",@"04_glass_dragon.flac"][slot-1];
}
static void verifyTrackSwitch(NSURL* root,unsigned oldSlot,unsigned newSlot,uint64_t oldStart,const float* left,const float* right,size_t n) {
    NSError* error=nil;
    NSURL* oldURL=[[root URLByAppendingPathComponent:@"audio" isDirectory:YES] URLByAppendingPathComponent:trackName(oldSlot)];
    NSURL* newURL=[[root URLByAppendingPathComponent:@"audio" isDirectory:YES] URLByAppendingPathComponent:trackName(newSlot)];
    require(oldStart>=256,"no outgoing samples");
    AVAudioPCMBuffer* prior=BooPrepareSeamRange(oldURL,oldStart-256,256,&error);
    AVAudioPCMBuffer* overlap=BooPrepareTrackTransition(oldURL,oldStart,newURL,&error);
    AVAudioPCMBuffer* head=BooPrepareSeamRange(newURL,768,1632,&error);
    require(prior && overlap && head,"build track-switch reference");
    constexpr int len=2656; std::vector<float> l(len),r(len);
    for(int c=0;c<2;++c) {
        auto& ref=c?r:l;
        for(int i=0;i<256;++i) ref[i]=prior.floatChannelData[c][i];
        for(int i=0;i<768;++i) ref[256+i]=overlap.floatChannelData[c][i];
        for(int i=0;i<1632;++i) ref[1024+i]=head.floatChannelData[c][i];
    }
    double errorMax=findSequence(left,right,n,l,r);
    require(errorMax<1e-5,"track switch was not contiguous or did not match expected samples");
    std::printf("Track %u->%u: %d contiguous samples match reference, max error %.9g\n",oldSlot,newSlot,len,errorMax);
}
static void verifyTrackToSynth(NSURL* root,uint64_t oldStart,uint64_t synthStart,const float* left,const float* right,size_t n) {
    NSError* error=nil;
    NSURL* track=[[root URLByAppendingPathComponent:@"audio" isDirectory:YES] URLByAppendingPathComponent:@"02_acid_lotus.flac"];
    require(oldStart>=256,"no outgoing track samples for synth transition");
    AVAudioPCMBuffer* prior=BooPrepareSeamRange(track,oldStart-256,256,&error);
    AVAudioPCMBuffer* tail=BooPrepareSeamRange(track,oldStart,768,&error);
    require(prior && tail,"build track-to-synth reference");
    boo::AudioSynthesizer48k synth; synth.setDurationSamples(360ull*48000); synth.reset(synthStart,1.f);
    std::vector<float> generated(2400*2); synth.renderFrames(generated.data(),2400,false,false,1.f);
    std::vector<float> l(2656),r(2656);
    for(int c=0;c<2;++c) {
        auto& ref=c?r:l;
        for(int i=0;i<256;++i) ref[i]=prior.floatChannelData[c][i];
        for(int i=0;i<768;++i) { float gain=macsoundtrack::incomingGain(i); ref[256+i]=std::clamp(tail.floatChannelData[c][i]*(1.f-gain)+generated[2*i+c]*gain,-1.f,1.f); }
        for(int i=768;i<2400;++i) ref[256+i]=generated[2*i+c];
    }
    double errorMax=findSequence(left,right,n,l,r);
    require(errorMax<1e-5,"track-to-synth transition mismatch");
    std::printf("Track 2->synth: 2656 contiguous samples match isolated synth reference, max error %.9g\n",errorMax);
}
static void verifyTrackSeek(NSURL* root,unsigned slot,uint64_t oldStart,uint64_t newStart,const float* left,const float* right,size_t n) {
    NSError* error=nil;
    NSURL* track=[[root URLByAppendingPathComponent:@"audio" isDirectory:YES] URLByAppendingPathComponent:trackName(slot)];
    require(oldStart>=256,"insufficient samples before seek");
    AVAudioPCMBuffer* prior=BooPrepareSeamRange(track,oldStart-256,256,&error);
    AVAudioPCMBuffer* tail=BooPrepareSeamRange(track,oldStart,768,&error);
    AVAudioPCMBuffer* head=BooPrepareSeamRange(track,newStart,2400,&error);
    require(prior && tail && head,"prepare seek reference");
    std::vector<float> l(2656),r(2656);
    for(int c=0;c<2;++c) {
        auto& ref=c?r:l;
        for(int i=0;i<256;++i) ref[i]=prior.floatChannelData[c][i];
        for(int i=0;i<768;++i) { float gain=macsoundtrack::incomingGain(i); ref[256+i]=std::clamp(tail.floatChannelData[c][i]*(1.f-gain)+head.floatChannelData[c][i]*gain,-1.f,1.f); }
        for(int i=768;i<2400;++i) ref[256+i]=head.floatChannelData[c][i];
    }
    double errorMax=findSequence(left,right,n,l,r);
    require(errorMax<1e-5,"track seek transition mismatch");
    std::printf("Track %u seek: 2656 contiguous samples match reference, max error %.9g\n",slot,errorMax);
}
static void verifySynthToTrack(NSURL* root,uint64_t synthStart,uint64_t oldStart,unsigned slot,const float* left,const float* right,size_t n) {
    require(oldStart>=synthStart+256 && oldStart-synthStart<48000,"unexpected synth position");
    NSError* error=nil;
    NSURL* track=[[root URLByAppendingPathComponent:@"audio" isDirectory:YES] URLByAppendingPathComponent:trackName(slot)];
    AVAudioPCMBuffer* head=BooPrepareSeamRange(track,0,2400,&error);
    require(head!=nil,"prepare synth-to-track reference");
    size_t offset=oldStart-synthStart;
    boo::AudioSynthesizer48k synth; synth.setDurationSamples(360ull*48000); synth.reset(synthStart,1.f);
    std::vector<float> generated((offset+768)*2); synth.renderFrames(generated.data(),uint32_t(offset+768),false,false,1.f);
    std::vector<float> l(2656),r(2656);
    for(int c=0;c<2;++c) {
        auto& ref=c?r:l;
        for(int i=0;i<256;++i) ref[i]=generated[(offset-256+i)*2+c];
        for(int i=0;i<768;++i) { float gain=macsoundtrack::incomingGain(i); ref[256+i]=std::clamp(generated[(offset+i)*2+c]*(1.f-gain)+head.floatChannelData[c][i]*gain,-1.f,1.f); }
        for(int i=768;i<2400;++i) ref[256+i]=head.floatChannelData[c][i];
    }
    double errorMax=findSequence(left,right,n,l,r);
    require(errorMax<1e-5,"synth-to-track transition mismatch");
    std::printf("Synth->track %u: 2656 contiguous samples match isolated synth reference, max error %.9g\n",slot,errorMax);
}
static void offline(NSURL* root) {
    NSError* error=nil;
    ManualSoundtrack* player=[[ManualSoundtrack alloc] initWithAssetRoot:root offline:YES error:&error];
    require(player && [player start:&error],error?error.localizedDescription.UTF8String:"offline start");
    AVAudioFormat* format=[[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:2];
    AVAudioPCMBuffer* output=[[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:512];
    std::vector<float> left,right;
    auto render=[&] {
        require([player renderOffline:512 toBuffer:output error:&error]==AVAudioEngineManualRenderingStatusSuccess,"offline render");
        left.insert(left.end(),output.floatChannelData[0],output.floatChannelData[0]+512);
        right.insert(right.end(),output.floatChannelData[1],output.floatChannelData[1]+512);
        [NSThread sleepForTimeInterval:.003];
    };
    for(int i=0;i<100 && player.activeFrame<4096;++i) render();
    require(player.activeFrame>=4096,"startup decode");
    require([player selectSlot:2 filmFrame:0],"request track 2");
    for(int i=0;i<100 && player.switchCount<1;++i) render();
    require(player.switchCount==1 && player.activeSlot==2,"track switch did not start");
    uint64_t old=player.lastSwitchOldFrame;
    for(int i=0;i<8;++i) render();
    verifyTrackSwitch(root,1,2,old,left.data(),right.data(),left.size());
    require([player selectSlot:0 filmFrame:80ull*48000],"request synth");
    for(int i=0;i<100 && player.switchCount<2;++i) render();
    require(player.switchCount==2 && player.activeSlot==0 && player.lastSwitchNewFrame==80ull*48000,"synth switch did not start");
    uint64_t synthOld=player.lastSwitchOldFrame;
    for(int i=0;i<8;++i) render();
    verifyTrackToSynth(root,synthOld,80ull*48000,left.data(),right.data(),left.size());
    require([player selectSlot:3 filmFrame:0],"request track 3");
    for(int i=0;i<100 && player.switchCount<3;++i) render();
    require(player.switchCount==3 && player.activeSlot==3,"synth to track did not start");
    uint64_t synthTail=player.lastSwitchOldFrame;
    for(int i=0;i<8;++i) render();
    verifySynthToTrack(root,80ull*48000,synthTail,3,left.data(),right.data(),left.size());
    require(player.underrunFrames==0 && player.decoderFailures==0,"offline stream underrun or decoder failure");
    [player stop];
    std::printf("Manual soundtrack offline: PASS; track, synth and track switches with no post-start underruns\n");
}
static void album(NSURL* root) {
    NSError* error=nil;
    ManualSoundtrack* player=[[ManualSoundtrack alloc] initWithAssetRoot:root offline:YES error:&error];
    require(player && [player start:&error],"album start");
    AVAudioFormat* fmt=[[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:2];
    AVAudioPCMBuffer* output=[[AVAudioPCMBuffer alloc] initWithPCMFormat:fmt frameCapacity:512];
    std::vector<float> left,right;
    auto render=[&] {
        require([player renderOffline:512 toBuffer:output error:&error]==AVAudioEngineManualRenderingStatusSuccess,"album render");
        left.insert(left.end(),output.floatChannelData[0],output.floatChannelData[0]+512);
        right.insert(right.end(),output.floatChannelData[1],output.floatChannelData[1]+512);
        [NSThread sleepForTimeInterval:.003];
    };
    for(int i=0;i<100 && player.activeFrame<4096;++i) render();
    require(player.activeFrame>=4096,"album startup");
    player.paused=YES; for(int i=0;i<4;++i) render();
    uint64_t pausedAt=player.activeFrame; size_t pauseIndex=left.size();
    for(int i=0;i<4;++i) render();
    require(player.activeFrame==pausedAt,"paused position moved");
    for(size_t i=pauseIndex;i<left.size();++i) require(left[i]==0 && right[i]==0,"paused output nonzero");
    require([player seekTrackToFrame:30ull*48000],"paused seek request");
    for(int i=0;i<100 && player.switchCount<1;++i) render();
    require(player.switchCount==1 && player.lastSwitchNewFrame==30ull*48000 && player.activeFrame==pausedAt,"paused seek did not prepare while held");
    player.paused=NO; for(int i=0;i<4;++i) render();
    require(player.activeFrame>=30ull*48000,"resume did not advance from sought position");
    for(unsigned slot=1;slot<=4;++slot) {
        NSURL* url=[[root URLByAppendingPathComponent:@"audio" isDirectory:YES] URLByAppendingPathComponent:trackName(slot)];
        AVAudioFile* file=[[AVAudioFile alloc] initForReading:url error:&error];
        uint64_t length=file.length, base=player.switchCount;
        require(player.activeSlot==slot && [player seekTrackToFrame:length-20000],"near-end seek request");
        for(int i=0;i<200 && player.switchCount<base+1;++i) render();
        if(player.switchCount!=base+1 || player.lastSwitchNewFrame!=length-20000)
            std::fprintf(stderr,"seek slot %u expected frame %llu got %llu, count %llu->%llu failures %llu\n",slot,(unsigned long long)(length-20000),(unsigned long long)player.lastSwitchNewFrame,(unsigned long long)base,(unsigned long long)player.switchCount,(unsigned long long)player.decoderFailures);
        require(player.switchCount==base+1 && player.lastSwitchNewFrame==length-20000,"near-end seek transition");
        uint64_t seekOld=player.lastSwitchOldFrame;
        for(int i=0;i<8;++i) render();
        verifyTrackSeek(root,slot,seekOld,length-20000,left.data(),right.data(),left.size());
        for(int i=0;i<200 && player.switchCount<base+2;++i) render();
        require(player.switchCount==base+2 && player.lastSwitchOldFrame==length-1200,"automatic boundary timing");
        unsigned next=slot%4+1; require(player.activeSlot==next,"album advance slot");
        for(int i=0;i<8;++i) render();
        verifyTrackSwitch(root,slot,next,length-1200,left.data(),right.data(),left.size());
        left.clear(); right.clear();
    }
    NSURL* firstURL=[[root URLByAppendingPathComponent:@"audio" isDirectory:YES] URLByAppendingPathComponent:trackName(1)];
    AVAudioFile* firstFile=[[AVAudioFile alloc] initForReading:firstURL error:&error];
    uint64_t priorSwitches=player.switchCount;
    require([player seekTrackToFrame:firstFile.length-100],"last-100-frame seek request");
    for(int i=0;i<200 && player.switchCount<priorSwitches+2;++i) render();
    require(player.switchCount==priorSwitches+2 && player.activeSlot==2,"automatic advance lost after seek across end");
    require(player.underrunFrames==0 && player.decoderFailures==0,"album underrun or decode failure");
    [player stop]; std::printf("Album: PASS; pause/resume, four near-end seeks and four exact automatic boundaries\n");
}
static void failedTarget(NSURL* root) {
    NSError* error=nil; NSFileManager* fm=NSFileManager.defaultManager;
    NSURL* temp=[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString] isDirectory:YES];
    NSURL* audio=[temp URLByAppendingPathComponent:@"audio" isDirectory:YES];
    require([fm createDirectoryAtURL:audio withIntermediateDirectories:YES attributes:nil error:&error],"temporary asset directory");
    for(unsigned slot=1;slot<=4;++slot) {
        NSURL* dest=[audio URLByAppendingPathComponent:trackName(slot)];
        NSURL* src=[[root URLByAppendingPathComponent:@"audio" isDirectory:YES] URLByAppendingPathComponent:trackName(slot)];
        require([fm createSymbolicLinkAtURL:dest withDestinationURL:src error:&error],"temporary asset link");
    }
    @autoreleasepool {
        ManualSoundtrack* player=[[ManualSoundtrack alloc] initWithAssetRoot:temp offline:YES error:&error];
        require(player && [player start:&error],"failure test start");
        AVAudioFormat* format=[[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:2];
        AVAudioPCMBuffer* output=[[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:512];
        auto render=[&] { require([player renderOffline:512 toBuffer:output error:&error]==AVAudioEngineManualRenderingStatusSuccess,"failure test render"); [NSThread sleepForTimeInterval:.003]; };
        for(int i=0;i<100 && player.activeFrame<4096;++i) render();
        NSURL* missing=[audio URLByAppendingPathComponent:trackName(2)];
        require([fm removeItemAtURL:missing error:&error],"remove temporary target link");
        uint64_t start=player.activeFrame;
        require([player selectSlot:2 filmFrame:0],"failed target request");
        for(int i=0;i<100 && !player.decoderFailures;++i) render();
        for(int i=0;i<8;++i) render();
        require(player.decoderFailures && player.activeSlot==1 && player.activeFrame>start && player.switchCount==0,"failed target did not preserve outgoing track");
        NSURL* src=[[root URLByAppendingPathComponent:@"audio" isDirectory:YES] URLByAppendingPathComponent:trackName(2)];
        require([fm createSymbolicLinkAtURL:missing withDestinationURL:src error:&error],"restore temporary target link");
        require([player selectSlot:2 filmFrame:0],"retry target");
        for(int i=0;i<100 && player.switchCount<1;++i) render();
        require(player.switchCount==1 && player.activeSlot==2 && !player.underrunFrames,"target retry failed");
        [player stop];
    }
    require([fm removeItemAtURL:temp error:&error],"remove temporary assets");
    std::printf("Decoder: PASS; missing target leaves old track running; restored target retries successfully\n");
}
static void manualPairs(NSURL* root) {
    NSError* error=nil;
    ManualSoundtrack* player=[[ManualSoundtrack alloc] initWithAssetRoot:root offline:YES error:&error];
    require(player && [player start:&error],"manual pairs start");
    AVAudioFormat* format=[[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:2];
    AVAudioPCMBuffer* output=[[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:512];
    std::vector<float> left,right;
    auto render=[&] {
        require([player renderOffline:512 toBuffer:output error:&error]==AVAudioEngineManualRenderingStatusSuccess,"manual pairs render");
        left.insert(left.end(),output.floatChannelData[0],output.floatChannelData[0]+512);
        right.insert(right.end(),output.floatChannelData[1],output.floatChannelData[1]+512);
        [NSThread sleepForTimeInterval:.003];
    };
    for(int i=0;i<100 && player.activeFrame<4096;++i) render();
    require(player.activeFrame>=4096,"manual pairs startup");
    auto transition=[&](unsigned oldSlot,unsigned next) {
        require(player.activeSlot==oldSlot,"manual pairs source");
        left.clear(); right.clear(); for(int i=0;i<2;++i) render();
        uint64_t base=player.switchCount;
        require([player selectSlot:next filmFrame:0],"manual pairs request");
        for(int i=0;i<100 && player.switchCount==base;++i) render();
        require(player.switchCount==base+1 && player.activeSlot==next,"manual pairs switch");
        uint64_t old=player.lastSwitchOldFrame;
        for(int i=0;i<8;++i) render();
        verifyTrackSwitch(root,oldSlot,next,old,left.data(),right.data(),left.size());
    };
    unsigned current=1;
    for(unsigned from=1;from<=4;++from) {
        if(current!=from) { transition(current,from); current=from; }
        for(unsigned to=1;to<=4;++to) if(to!=from) {
            transition(from,to); current=to;
            transition(to,from); current=from;
        }
    }
    require(!player.underrunFrames && !player.decoderFailures,"manual pair underrun or failure");
    [player stop]; std::printf("Manual pairs: PASS; all 12 distinct track-to-track directions\n");
}
static void live(NSURL* root) {
    NSError* error=nil;
    ManualSoundtrack* player=[[ManualSoundtrack alloc] initWithAssetRoot:root offline:NO error:&error];
    require(player!=nil,"live init"); player.outputVolume=0;
    auto capture=std::make_unique<Capture>(); Capture* s=capture.get();
    [player installVerificationTap:^(AVAudioPCMBuffer* buffer,AVAudioTime*) {
        size_t start=s->n.load(std::memory_order_relaxed), n=std::min<size_t>(buffer.frameLength,Capture::cap-start);
        if(n && buffer.floatChannelData) { std::copy_n(buffer.floatChannelData[0],n,s->l+start); std::copy_n(buffer.floatChannelData[1],n,s->r+start); s->n.store(start+n,std::memory_order_release); }
    }];
    require([player start:&error],error?error.localizedDescription.UTF8String:"live start");
    for(int i=0;i<100 && player.activeFrame<4096;++i) [NSThread sleepForTimeInterval:.01];
    require(player.activeFrame>=4096,"live startup decode");
    require([player selectSlot:2 filmFrame:0],"request live track 2");
    for(int i=0;i<100 && player.switchCount<1;++i) [NSThread sleepForTimeInterval:.01];
    require(player.switchCount==1,"live switch did not start");
    uint64_t old=player.lastSwitchOldFrame;
    [NSThread sleepForTimeInterval:.2];
    [player stop]; [player removeVerificationTap];
    size_t n=s->n.load(std::memory_order_acquire);
    verifyTrackSwitch(root,1,2,old,s->l,s->r,n);
    require(player.underrunFrames==0 && player.decoderFailures==0,"live stream underrun or decoder failure");
    std::printf("Manual soundtrack live: PASS; muted device output, gapless track switch and no post-start underruns\n");
}
static void liveAlbum(NSURL* root) {
    NSError* error=nil;
    ManualSoundtrack* player=[[ManualSoundtrack alloc] initWithAssetRoot:root offline:NO error:&error];
    require(player!=nil,"live album init"); player.outputVolume=0;
    auto capture=std::make_unique<Capture>(); Capture* s=capture.get();
    [player installVerificationTap:^(AVAudioPCMBuffer* buffer,AVAudioTime*) {
        size_t start=s->n.load(std::memory_order_relaxed), n=std::min<size_t>(buffer.frameLength,Capture::cap-start);
        if(n && buffer.floatChannelData) { std::copy_n(buffer.floatChannelData[0],n,s->l+start); std::copy_n(buffer.floatChannelData[1],n,s->r+start); s->n.store(start+n,std::memory_order_release); }
    }];
    require([player start:&error],"live album start");
    for(int i=0;i<100 && player.activeFrame<4096;++i) [NSThread sleepForTimeInterval:.01];
    require(player.activeFrame>=4096,"live album startup");
    player.paused=YES; [NSThread sleepForTimeInterval:.1]; uint64_t held=player.activeFrame;
    [NSThread sleepForTimeInterval:.1]; require(player.activeFrame==held,"live pause did not hold");
    player.paused=NO; [NSThread sleepForTimeInterval:.05]; require(player.activeFrame>held,"live resume did not advance");
    NSURL* url=[[root URLByAppendingPathComponent:@"audio" isDirectory:YES] URLByAppendingPathComponent:trackName(1)];
    AVAudioFile* file=[[AVAudioFile alloc] initForReading:url error:&error]; uint64_t length=file.length;
    require([player seekTrackToFrame:length-20000],"live near-end seek");
    for(int i=0;i<200 && player.switchCount<2;++i) [NSThread sleepForTimeInterval:.01];
    require(player.switchCount==2 && player.activeSlot==2 && player.lastSwitchOldFrame==length-1200,"live automatic boundary");
    [NSThread sleepForTimeInterval:.15]; [player stop]; [player removeVerificationTap];
    verifyTrackSwitch(root,1,2,length-1200,s->l,s->r,s->n.load(std::memory_order_acquire));
    require(player.underrunFrames==0 && player.decoderFailures==0,"live album underrun or decode failure");
    std::printf("Album live: PASS; muted pause/resume, seek and automatic boundary\n");
}
int main(int argc,char** argv) { @autoreleasepool {
    require(argc==3,"usage: verify_manual_soundtrack --offline|--live <assets>");
    NSURL* root=[NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[2]] isDirectory:YES];
    if(!std::strcmp(argv[1],"--offline")) { offline(root); album(root); failedTarget(root); manualPairs(root); } else if(!std::strcmp(argv[1],"--live")) { live(root); liveAlbum(root); } else return 2;
} }
