#import <AVFoundation/AVFoundation.h>
#import "FilmAudioCoordinator.h"
#include "BandSnapshot.hpp"
#include "PresentationClock.hpp"
#include "PresentationGate.hpp"
#include "boo/audio.hpp"
#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <thread>
#include <vector>

static void require(bool ok,const char* message) { if(!ok) { std::fprintf(stderr,"BANDS FAIL: %s\n",message); std::exit(1); } }
static bool near(float a,float b,float tol=1e-5f) { return std::abs(a-b)<=tol; }

static void synthReference() {
    // Compare against the source synthesizer's actual outBands, not another
    // copy of its equations. Its rendered PCM includes the 0.14 synth trim.
    boo::AudioSynthesizer48k synth;
    synth.setDurationSamples(360LL*48000);
    std::vector<float> pcm(1024);
    float maximum=0;
    const std::array<int,8> positions{0,48,105,175,215,250,300,350};
    int tested=0;
    for(auto edition : {boo::Edition::Family,boo::Edition::Midnight}) for(int seconds:positions) {
      synth.setEdition(edition); synth.reset(uint64_t(seconds)*48000,1.f);
      macsoundtrack::BandAnalyzer analyzer;
      macsoundtrack::BandSnapshotStore store;
      for(int block=0;block<12;++block) {
        boo::AudioBandSnapshot original{};
        require(synth.renderFrames(pcm.data(),512,false,false,1.f,&original)==512,"source synth render");
        analyzer.begin();
        for(int i=0;i<512;++i) analyzer.add((.5f/.14f)*(pcm[2*i]+pcm[2*i+1]));
        analyzer.publish(store,block*512,0,true);
        FilmAudioBandSnapshot actual{}; require(store.read(actual),"synth snapshot unavailable");
        maximum=std::max({maximum,std::abs(actual.rms-original.rms),std::abs(actual.low-original.low),
                          std::abs(actual.mid-original.mid),std::abs(actual.high-original.high)});
        require(near(actual.rms,original.rms) && near(actual.low,original.low) && near(actual.mid,original.mid) && near(actual.high,original.high),"synth bands differ from shared Windows reference");
        ++tested;
      }
    }
    std::printf("Shared synth bands: %d blocks at eight film positions in both editions matched; max error %.9g\n",tested,maximum);
}

static void trackSourceReference(NSURL* root) {
    NSArray<NSString*>* names=@[@"01_neon_orchid.flac",@"02_acid_lotus.flac",@"03_velvet_cipher.flac",@"04_glass_dragon.flac"];
    int tested=0; float maximum=0;
    for(NSString* name in names) {
        NSError* error=nil;
        NSURL* url=[[root URLByAppendingPathComponent:@"audio" isDirectory:YES] URLByAppendingPathComponent:name];
        AVAudioFile* file=[[AVAudioFile alloc] initForReading:url error:&error];
        require(file!=nil,"open original FLAC for source reference");
        AVAudioPCMBuffer* input=[[AVAudioPCMBuffer alloc] initWithPCMFormat:file.processingFormat frameCapacity:16384];
        require([file readIntoBuffer:input frameCount:16384 error:&error] && input.frameLength==16384,"decode original FLAC reference");
        boo::CustomAudioTrack48k track; track.frameCount=16384; track.interleavedStereo.resize(32768);
        for(int i=0;i<16384;++i) { track.interleavedStereo[2*i]=input.floatChannelData[0][i]; track.interleavedStereo[2*i+1]=input.floatChannelData[1][i]; }
        boo::AudioSynthesizer48k synth; synth.setCustomTrack(&track); synth.reset(0,1.f);
        macsoundtrack::BandAnalyzer analyzer; macsoundtrack::BandSnapshotStore store;
        std::vector<float> pcm(1024);
        // Stop before the artificial short reference buffer's end seam.
        for(int block=0;block<16;++block) {
            boo::AudioBandSnapshot original{};
            require(synth.renderFrames(pcm.data(),512,false,false,1.f,&original)==512,"source track render");
            analyzer.begin(); for(int i=0;i<512;++i) analyzer.add(.336f*(pcm[2*i]+pcm[2*i+1]));
            analyzer.publish(store,block*512,0,true);
            FilmAudioBandSnapshot actual{}; require(store.read(actual),"track snapshot unavailable");
            maximum=std::max({maximum,std::abs(actual.rms-original.rms),std::abs(actual.low-original.low),
                              std::abs(actual.mid-original.mid),std::abs(actual.high-original.high)});
            require(near(actual.rms,original.rms) && near(actual.low,original.low) && near(actual.mid,original.mid) && near(actual.high,original.high),"FLAC bands differ from shared Windows source");
            ++tested;
        }
    }
    std::printf("Shared track bands: %d blocks across four FLACs matched; max error %.9g\n",tested,maximum);
}

static void concurrency() {
    macsoundtrack::BandSnapshotStore store;
    std::atomic<bool> done{false};
    std::thread writer([&] {
        for(uint64_t i=1;i<=500000;++i) {
            const float value=float(i%1000)/1000.f;
            store.publish(value,value,value,value,i,2*i,512,true);
            if((i&255u)==0) std::this_thread::yield();
        }
        done.store(true,std::memory_order_release);
    });
    uint64_t reads=0;
    do {
        FilmAudioBandSnapshot s{};
        if(store.read(s)) {
            require(s.rms==s.low && s.low==s.mid && s.mid==s.high && s.hostTime==2*s.filmFrameStart && s.frameCount==512 && !(s.sequence&1),"torn concurrent band snapshot");
            ++reads;
        }
    } while(!done.load(std::memory_order_acquire));
    writer.join();
    require(reads>=100,"insufficient concurrent snapshots read");
    store.publish(0,0,0,0,0,0,512,false);
    FilmAudioBandSnapshot unavailable{};
    require(!store.read(unavailable),"invalid block must not return a stale valid snapshot");
    std::printf("Snapshot concurrency: %llu coherent nonblocking reads\n",(unsigned long long)reads);
}

static void presentedSequence() {
    PresentationClock clock;
    require(clock.ticksPerSecond>0,"host timebase unavailable");
    clock.invalid.store(false);
    const uint64_t oldHost=1000000000000ULL;
    const uint64_t newHost=oldHost+uint64_t(clock.ticksPerSecond*512.0/48000.0);
    clock.publish(oldHost,1000,512,false,11,2000,false,false);
    clock.publish(newHost,150ULL*48000,512,false,17,2512,false,false);
    uint64_t frame=0,seq=0;
    require(clock.estimate(oldHost,frame,&seq) && frame==1000 && seq==11,"old presented segment lost timeline sequence");
    require(clock.estimate(newHost,frame,&seq) && frame==150ULL*48000 && seq==17,"seeked presented segment lost timeline sequence");
    PresentedFilmSample presented{};
    require(clock.estimate(newHost,presented) && presented.stream==2512 && presented.timeline==17 && !presented.ended,"monotonic stream metadata missing");
    const uint64_t endHost=newHost+uint64_t(clock.ticksPerSecond*512.0/48000.0);
    clock.publish(endHost,PresentationClock::duration,512,true,17,3024,true,false);
    require(clock.estimate(endHost,presented) && presented.frame==PresentationClock::duration && presented.stream==3024 && presented.held && presented.ended,"presented end state missing");
    PresentationGate gate;FilmPresentedTime sample{1000,2000,11,1,0,NO,NO,NO,NO};require(gate.accept(sample),"first presentation rejected");
    gate.awaitTimeline(17);sample.streamFrame=2200;require(!gate.accept(sample),"pre-seek sample accepted");
    sample.timelineSequence=17;sample.streamFrame=2512;require(gate.accept(sample),"seeked sample rejected");
    sample.streamFrame=2511;require(!gate.accept(sample),"backwards driver accepted");
    sample.epoch=2;sample.streamFrame=0;require(gate.accept(sample),"new route epoch rejected");
    sample.epoch=1;sample.streamFrame=9999;require(!gate.accept(sample),"old epoch accepted");
    gate.reset();FilmPresentedTime loop{PresentationClock::duration-100,1000,7,3,0,NO,NO,YES,NO};
    require(gate.accept(loop)&&!loop.looped,"loop setup");loop.filmFrame=100;loop.streamFrame=1200;loop.loopCount=1;
    require(gate.accept(loop)&&loop.looped,"natural loop transition not reported");loop.filmFrame=300;loop.streamFrame=1400;
    require(gate.accept(loop)&&!loop.looped,"loop transition reported twice");loop.filmFrame=PresentationClock::duration-100;loop.streamFrame=1600;require(gate.accept(loop),"seek setup");
    loop.filmFrame=100;loop.streamFrame=1800;loop.timelineSequence=8;loop.loopCount=2;require(gate.accept(loop)&&!loop.looped,"explicit seek misidentified as a loop");
    loop.filmFrame=150;loop.streamFrame+=PresentationClock::duration+50;loop.loopCount=3;
    require(gate.accept(loop)&&loop.looped,"loop missed when the next observed film frame increased");
    clock.invalid.store(true);
    require(!clock.estimate(newHost,frame,&seq),"invalid presentation clock produced an estimate");
    std::puts("Presentation clock: monotonic output driver, seek gate, route epochs and presented end state passed");
}

// Independent reference for track-only PCM. While gain is 1, the offline
// output is the same FLAC mix consumed before the Windows .336/channel scale.
struct TrackReference {
    float lp180=0,lp2400=0;
    FilmAudioBandSnapshot block(AVAudioPCMBuffer* buffer,float channelScale=.336f) {
        float all=0,lo=0,mid=0,hi=0;
        auto* left=buffer.floatChannelData[0]; auto* right=buffer.floatChannelData[1];
        for(uint32_t i=0;i<buffer.frameLength;++i) {
            const float mono=channelScale*(left[i]+right[i]);
            lp180+=.023288f*(mono-lp180); lp2400+=.269605f*(mono-lp2400);
            const float l=lp180,m=lp2400-lp180,h=mono-lp2400;
            all+=mono*mono; lo+=l*l; mid+=m*m; hi+=h*h;
        }
        float inv=1.f/buffer.frameLength;
        FilmAudioBandSnapshot s{};
        s.rms=std::clamp(std::sqrt(all*inv)*2.2f,0.f,1.f); s.low=std::clamp(std::sqrt(lo*inv)*3.2f,0.f,1.f);
        s.mid=std::clamp(std::sqrt(mid*inv)*2.8f,0.f,1.f); s.high=std::clamp(std::sqrt(hi*inv)*4.5f,0.f,1.f);
        return s;
    }
};

static void coordinator(NSURL* root) {
    NSError* error=nil;
    FilmAudioCoordinator* audio=[[FilmAudioCoordinator alloc] initWithAssetRoot:root offline:YES error:&error];
    require(audio!=nil,"coordinator init");
    FilmAudioBandSnapshot snapshot{};
    require(![audio copyBandSnapshot:&snapshot],"snapshot should be unavailable before start");
    require([audio start:&error],"offline coordinator start");
    auto* fmt=[[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:2];
    auto* buffer=[[AVAudioPCMBuffer alloc] initWithPCMFormat:fmt frameCapacity:512];
    TrackReference reference;
    uint64_t compared=0;
    auto renderAndCompare=[&] {
        require([audio renderOffline:512 toBuffer:buffer error:&error]==AVAudioEngineManualRenderingStatusSuccess,"offline audio render");
        auto expected=reference.block(buffer);
        if([audio copyBandSnapshot:&snapshot]) {
            require(snapshot.frameCount==512 && snapshot.sequence>0 && !(snapshot.sequence&1),"bad block metadata");
            require((snapshot.filmFrameStart+512)%(360ULL*48000)==audio.filmFrame,"source-block film position mismatch");
            require(near(snapshot.rms,expected.rms,2e-5f) && near(snapshot.low,expected.low,2e-5f) && near(snapshot.mid,expected.mid,2e-5f) && near(snapshot.high,expected.high,2e-5f),"FLAC mix bands differ from source formula");
            ++compared;
        }
        [NSThread sleepForTimeInterval:.003];
    };
    for(int i=0;i<100 && audio.filmFrame<4096;++i) renderAndCompare();
    require(audio.filmFrame>=4096 && compared>0,"no valid initial track snapshots");
    for(unsigned slot=2;slot<=4;++slot) {
        require([audio selectSlot:slot],"track selection");
        for(int i=0;i<150 && audio.activeSlot!=slot;++i) renderAndCompare();
        require(audio.activeSlot==slot,"track switch did not apply");
        for(int i=0;i<6;++i) renderAndCompare();
    }
    const uint64_t previousTrack=audio.trackFrame;
    const uint64_t seekSequence=[audio requestFilmSeekToFrame:150ULL*48000];
    renderAndCompare();
    require(seekSequence>0 && snapshot.timelineSequence==seekSequence && audio.trackFrame==previousTrack+512,"seek sequence did not reach source-band snapshot or changed track position");
    require([audio selectSlot:0],"synth selection");
    for(int i=0;i<150 && audio.activeSlot!=0;++i) {
        require([audio renderOffline:512 toBuffer:buffer error:&error]==AVAudioEngineManualRenderingStatusSuccess,"switch to synth render");
        [NSThread sleepForTimeInterval:.003];
    }
    require(audio.activeSlot==0,"synth did not become active");
    TrackReference synthOut;
    for(int i=0;i<10;++i) {
        require([audio renderOffline:512 toBuffer:buffer error:&error]==AVAudioEngineManualRenderingStatusSuccess,"synth coordinator render");
        auto expected=synthOut.block(buffer,.5f/.14f);
        if(i>=4) {
            require([audio copyBandSnapshot:&snapshot],"synth coordinator snapshot unavailable");
            require(near(snapshot.rms,expected.rms,2e-5f) && near(snapshot.low,expected.low,2e-5f) &&
                    near(snapshot.mid,expected.mid,2e-5f) && near(snapshot.high,expected.high,2e-5f),"steady coordinator synth band mismatch");
        }
        [NSThread sleepForTimeInterval:.003];
    }
    audio.muted=YES;
    for(int i=0;i<8;++i) { require([audio renderOffline:512 toBuffer:buffer error:&error]==AVAudioEngineManualRenderingStatusSuccess,"muted render"); [NSThread sleepForTimeInterval:.003]; }
    require([audio copyBandSnapshot:&snapshot] && snapshot.rms>0,"mute should not silence pre-volume band snapshot");
    audio.muted=NO; audio.outputVolume=0;
    for(int i=0;i<6;++i) require([audio renderOffline:512 toBuffer:buffer error:&error]==AVAudioEngineManualRenderingStatusSuccess,"zero-volume render");
    require([audio copyBandSnapshot:&snapshot] && snapshot.rms>0,"zero output volume should not silence pre-volume snapshot");
    audio.paused=YES;
    for(int i=0;i<6;++i) require([audio renderOffline:512 toBuffer:buffer error:&error]==AVAudioEngineManualRenderingStatusSuccess,"paused render");
    require([audio copyBandSnapshot:&snapshot] && snapshot.rms==0,"paused band RMS did not decay to zero");
    [audio stop]; require(![audio copyBandSnapshot:&snapshot],"stopped snapshot should be unavailable");
    require([audio start:&error] && ![audio copyBandSnapshot:&snapshot],"restart exposed an old snapshot");
    require([audio renderOffline:512 toBuffer:buffer error:&error]==AVAudioEngineManualRenderingStatusSuccess,"post-restart render");
    require([audio copyBandSnapshot:&snapshot],"new snapshot missing after restart");
    [audio stop];
    require(!audio.underrunFrames && !audio.decoderFailures,"unexpected audio failure");
    std::printf("Offline coordinator: %llu FLAC mix blocks across four tracks and steady synth matched; mute, pause, stop passed\n",(unsigned long long)compared);
}

int main(int argc,char** argv) { @autoreleasepool {
    require(argc==2,"asset root argument required");
    NSURL* root=[NSURL fileURLWithPath:@(argv[1]) isDirectory:YES];
    synthReference(); trackSourceReference(root); concurrency(); presentedSequence(); coordinator(root);
    std::puts("PASS: original-band formulas, coherent snapshot and offline coordinator; live latency and full mix parity unverified");
}}
