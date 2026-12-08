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
static void verifyTrackSwitch(NSURL* root,uint64_t oldStart,const float* left,const float* right,size_t n) {
    NSError* error=nil;
    NSURL* oldURL=[[root URLByAppendingPathComponent:@"audio" isDirectory:YES] URLByAppendingPathComponent:@"01_neon_orchid.flac"];
    NSURL* newURL=[[root URLByAppendingPathComponent:@"audio" isDirectory:YES] URLByAppendingPathComponent:@"02_acid_lotus.flac"];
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
    std::printf("Track 1->2: %d contiguous samples match reference, max error %.9g\n",len,errorMax);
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
    verifyTrackSwitch(root,old,left.data(),right.data(),left.size());
    require([player selectSlot:0 filmFrame:80ull*48000],"request synth");
    for(int i=0;i<100 && player.switchCount<2;++i) render();
    require(player.switchCount==2 && player.activeSlot==0 && player.lastSwitchNewFrame==80ull*48000,"synth switch did not start");
    uint64_t synthOld=player.lastSwitchOldFrame;
    for(int i=0;i<8;++i) render();
    verifyTrackToSynth(root,synthOld,80ull*48000,left.data(),right.data(),left.size());
    require([player selectSlot:3 filmFrame:0],"request track 3");
    for(int i=0;i<100 && player.switchCount<3;++i) render();
    require(player.switchCount==3 && player.activeSlot==3,"synth to track did not start");
    for(int i=0;i<4;++i) render();
    require(player.underrunFrames==0 && player.decoderFailures==0,"offline stream underrun or decoder failure");
    [player stop];
    std::printf("Manual soundtrack offline: PASS; track, synth and track switches with no post-start underruns\n");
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
    verifyTrackSwitch(root,old,s->l,s->r,n);
    require(player.underrunFrames==0 && player.decoderFailures==0,"live stream underrun or decoder failure");
    std::printf("Manual soundtrack live: PASS; muted device output, gapless track switch and no post-start underruns\n");
}
int main(int argc,char** argv) { @autoreleasepool {
    require(argc==3,"usage: verify_manual_soundtrack --offline|--live <assets>");
    NSURL* root=[NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[2]] isDirectory:YES];
    if(!std::strcmp(argv[1],"--offline")) offline(root); else if(!std::strcmp(argv[1],"--live")) live(root); else return 2;
} }
