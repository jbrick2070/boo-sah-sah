#import "ManualSoundtrack.h"
#import "../mac-film-custom-audio/StreamDecoder.h"
#import "../mac-film-custom-audio/CustomAudioHandoff.h"
#import <CoreAudio/CoreAudio.h>
#include "PresentationClock.hpp"
#include "FilmEndEnvelope.hpp"
#include "SoundtrackCrossfade.hpp"
#include "BandSnapshot.hpp"
#include "../mac-film-edition/EditionState.hpp"
#include "boo/audio.hpp"
#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstring>
#include <thread>
#include <limits>

namespace {
constexpr uint32_t kRate=48000, kChunk=512, kRingFrames=65536, kDecode=2048, kReadyFrames=8192;
constexpr uint64_t kFilmFrames=360ull*kRate;
static_assert(std::atomic<uint64_t>::is_always_lock_free);
struct Stream {
    std::array<float,kRingFrames*2> samples{};
    std::atomic<uint64_t> request{0}, ready{0}, failed{0}, read{0}, written{0};
    uint64_t workerRequest=0;
    AVAudioFile* __strong file=nil;
    AVAudioPCMBuffer* __strong buffer=nil;
    FilmStreamDecoder* __strong custom=nil;
};
struct Mixer {
    NSArray<NSURL*>* __strong urls;
    CustomAudioHandoff* __strong customHandoff=[CustomAudioHandoff new];
    std::array<uint64_t,5> lengths{};
    std::array<Stream,2> streams;
    std::array<boo::AudioSynthesizer48k,2> synths;
    std::array<std::array<float,kChunk*2>,2> temp{};
    std::atomic<bool> stopping{false};
    std::atomic<bool> paused{false}, muted{false}, looping{true}, ended{false};
    macfilm::EditionState edition;
    std::atomic<uint64_t> appliedEditionToken{0};
    std::atomic<uint64_t> streamHead{0};
    std::atomic<float> masterVolume{1.f};
    macsoundtrack::BandAnalyzer analyzer;
    macsoundtrack::BandSnapshotStore bands;
    PresentationClock clock;
    std::atomic<uint64_t> filmSeek{UINT64_MAX}, filmHead{0};
    std::thread worker;
    std::atomic<uint64_t> command{0}, switchCount{0}, underruns{0}, failures{0}, oldFrame{0}, newFrame{0}, publishedFrame{0};
    std::atomic<uint64_t> appliedCommand{0}, failedCommand{0};
    std::atomic<uint32_t> activeSlot{1};
    std::atomic<uint64_t> activeLength{0};
    uint64_t requestCounter=0, handledCommand=0, pendingCommand=0, targetRequest=0, timelineSequence=0;
    std::atomic<uint64_t> loopCount{0};
    std::array<uint64_t,2> position{};
    std::array<uint32_t,2> voiceSlot{1,0};
    std::array<uint64_t,2> voiceLength{};
    int active=0, target=1;
    bool initialized=false, fading=false, preparing=false, autoPending=false, autoFailed=false, autoReached=false, targetAutoDue=false;
    uint32_t fadeFrame=0;
    float gain=1.f, rampStart=1.f, rampTarget=1.f;
    uint32_t rampFrame=576;
    float filmGain=1.f, filmRampStart=1.f, filmRampTarget=1.f;
    uint32_t filmRampFrame=576, filmRampLength=576;

    explicit Mixer(NSArray<NSURL*>* paths, const std::array<uint64_t,5>& lens):urls(paths),lengths(lens) {
        voiceLength[0]=lengths[1];activeLength.store(lengths[1]);
        for(auto& synth:synths) synth.setDurationSamples(kFilmFrames);
        requestStream(0,1,0);
        worker=std::thread([this]{ runWorker(); });
    }
    ~Mixer() { stopping.store(true); if(worker.joinable()) worker.join(); }
    uint64_t requestStream(int index,uint32_t slot,uint64_t frame,uint32_t customCommand=0) noexcept {
        auto& s=streams[index];
        const uint64_t request=((slot==5?uint64_t(customCommand):++requestCounter)<<32)|(frame<<3)|slot;
        s.request.store(request,std::memory_order_release);
        return request;
    }
    void runWorker() {
        @autoreleasepool {
            while(!stopping.load(std::memory_order_relaxed)) {
                bool didWork=false;
                for(auto& s:streams) {
                    uint64_t req=s.request.load(std::memory_order_acquire);
                    if(!req) continue;
                    if(req!=s.workerRequest) {
                        @autoreleasepool {
                            uint32_t slot=uint32_t(req&7u);
                            uint64_t frame=(req>>3)&0x1fffffffu;
                            NSError* error=nil;
                            if(slot==5) {
                                NSURL *url=[customHandoff urlForCommand:uint32_t(req>>32)];
                                // A newer import can replace the URL before this
                                // worker resolves it; that is cancellation, not
                                // a decoder failure.
                                if(!url) {s.failed.store(req,std::memory_order_release);s.workerRequest=req;continue;}
                                FilmStreamDecoder *decoder=[[FilmStreamDecoder alloc] initWithURL:url error:&error];
                                if(!decoder || ![decoder seekOutputFrame:frame error:&error]) {s.failed.store(req,std::memory_order_release);failures.fetch_add(1);s.workerRequest=req;continue;}
                                AVAudioPCMBuffer *buffer=[[AVAudioPCMBuffer alloc] initWithPCMFormat:decoder.outputFormat frameCapacity:kDecode];
                                if(!buffer) {s.failed.store(req,std::memory_order_release);failures.fetch_add(1);s.workerRequest=req;continue;}
                                s.custom=decoder;s.file=nil;s.buffer=buffer;s.read.store(0,std::memory_order_relaxed);s.written.store(0,std::memory_order_relaxed);s.workerRequest=req;
                            } else {
                            AVAudioFile* file=[[AVAudioFile alloc] initForReading:urls[slot-1] error:&error];
                            if (!file || frame>=static_cast<uint64_t>(file.length)) { s.failed.store(req,std::memory_order_release); failures.fetch_add(1); s.workerRequest=req; continue; }
                            AVAudioPCMBuffer* buffer=[[AVAudioPCMBuffer alloc] initWithPCMFormat:file.processingFormat frameCapacity:kDecode];
                            if (!buffer) { s.failed.store(req,std::memory_order_release); failures.fetch_add(1); s.workerRequest=req; continue; }
                            file.framePosition=static_cast<AVAudioFramePosition>(frame);
                            s.file=file; s.custom=nil; s.buffer=buffer; s.read.store(0,std::memory_order_relaxed); s.written.store(0,std::memory_order_relaxed);
                            s.workerRequest=req;
                            }
                        }
                    }
                    if((!s.file && !s.custom) || s.failed.load(std::memory_order_relaxed)==req) continue;
                    uint64_t read=s.read.load(std::memory_order_acquire), written=s.written.load(std::memory_order_relaxed);
                    if(written-read+kDecode>kRingFrames) continue;
                    @autoreleasepool {
                        NSError* error=nil;
                        if(s.custom) {
                            NSInteger decoded=[s.custom readIntoBuffer:s.buffer error:&error];
                            if(decoded==0 && [s.custom seekOutputFrame:0 error:&error]) decoded=[s.custom readIntoBuffer:s.buffer error:&error];
                            if(decoded<=0) {s.failed.store(req,std::memory_order_release);failures.fetch_add(1);continue;}
                        } else {
                        if(s.file.framePosition>=s.file.length) s.file.framePosition=0;
                        if (![s.file readIntoBuffer:s.buffer frameCount:kDecode error:&error]) { s.failed.store(req,std::memory_order_release); failures.fetch_add(1); continue; }
                        if(s.buffer.frameLength==0) {
                            s.file.framePosition=0;
                            if (![s.file readIntoBuffer:s.buffer frameCount:kDecode error:&error] || s.buffer.frameLength==0) { s.failed.store(req,std::memory_order_release); failures.fetch_add(1); continue; }
                        }
                        }
                        if(s.request.load(std::memory_order_acquire)!=req) continue;
                        uint32_t n=s.buffer.frameLength;
                        for(uint32_t i=0;i<n;++i) {
                            size_t at=(written+i)%kRingFrames;
                            s.samples[2*at]=s.buffer.floatChannelData[0][i];
                            s.samples[2*at+1]=s.buffer.floatChannelData[1][i];
                        }
                        s.written.store(written+n,std::memory_order_release);
                        if(written+n-read>=kReadyFrames) s.ready.store(req,std::memory_order_release);
                        didWork=true;
                    }
                }
                if(!didWork) std::this_thread::sleep_for(std::chrono::milliseconds(2));
            }
        }
    }
    void prepare(uint64_t cmd,uint64_t filmFrame) noexcept {
        pendingCommand=cmd; preparing=true; autoPending=false; autoReached=false;
        const uint32_t slot=uint32_t(cmd&7u);
        uint64_t frame=(cmd>>3)&0x0fffffffu;
        bool trackSeek=(cmd & 0x80000000ull)!=0;
        voiceSlot[target]=slot; position[target]=slot?(trackSeek?frame:0):(trackSeek?filmFrame:frame%kFilmFrames);
        voiceLength[target]=slot==5?[customHandoff lengthForCommand:uint32_t(cmd>>32)]:(slot?lengths[slot]:kFilmFrames);
        if(slot==0) { synths[target].reset(position[target],1.f); targetRequest=0; }
        else if(slot==5 && !voiceLength[target]) {handledCommand=cmd;failedCommand.store(cmd>>32,std::memory_order_release);preparing=false;targetRequest=0;}
        else targetRequest=requestStream(target,slot,position[target],uint32_t(cmd>>32));
    }
    void prepareAutomatic() noexcept {
        uint32_t next=voiceSlot[active]%4+1;
        preparing=true; autoPending=true; autoReached=targetAutoDue; targetAutoDue=false; pendingCommand=0;
        voiceSlot[target]=next; position[target]=0;
        voiceLength[target]=lengths[next];
        targetRequest=requestStream(target,next,0);
    }
    bool fillVoice(int voice,uint32_t count) noexcept {
        if(voiceSlot[voice]==0) { synths[voice].renderFrames(temp[voice].data(),count,false,false,1.f); return true; }
        auto& s=streams[voice];
        uint64_t read=s.read.load(std::memory_order_relaxed), written=s.written.load(std::memory_order_acquire);
        if(written-read<count) return false;
        for(uint32_t i=0;i<count;++i) {
            size_t at=(read+i)%kRingFrames;
            float seam=macsoundtrack::seamGain(position[voice]+i,voiceLength[voice]);
            temp[voice][2*i]=s.samples[2*at]*seam;
            temp[voice][2*i+1]=s.samples[2*at+1]*seam;
        }
        s.read.store(read+count,std::memory_order_release);
        return true;
    }
    OSStatus render(AudioBufferList* output,uint32_t count,const AudioTimeStamp* timestamp) noexcept {
        if(!output || output->mNumberBuffers!=2 || !output->mBuffers[0].mData || !output->mBuffers[1].mData ||
           output->mBuffers[0].mDataByteSize<count*sizeof(float) || output->mBuffers[1].mDataByteSize<count*sizeof(float)) return kAudio_ParamError;
        const auto token=edition.snapshot();
        const auto chosen=macfilm::EditionState::midnight(token)?boo::Edition::Midnight:boo::Edition::Family;
        for(auto& synth:synths)synth.setEdition(chosen);
        appliedEditionToken.store(token,std::memory_order_release);
        float* left=static_cast<float*>(output->mBuffers[0].mData), *right=static_cast<float*>(output->mBuffers[1].mData);
        const uint64_t host=timestamp && (timestamp->mFlags&kAudioTimeStampHostTimeValid) ? timestamp->mHostTime : 0;
        const uint64_t streamStart=streamHead.fetch_add(count,std::memory_order_relaxed);
        analyzer.begin();
        if(!initialized) {
            if(streams[0].ready.load(std::memory_order_acquire)!=streams[0].request.load(std::memory_order_acquire)) {
                std::fill_n(left,count,0.f); std::fill_n(right,count,0.f);
                for(uint32_t i=0;i<count;++i) analyzer.add(0.f);
                analyzer.publish(bands,filmHead.load(std::memory_order_relaxed),host,false,timelineSequence); return noErr;
            }
            initialized=true;
        }
        uint64_t film=filmHead.load(std::memory_order_relaxed);
        uint64_t seek=filmSeek.exchange(UINT64_MAX,std::memory_order_acq_rel);
        if(seek!=UINT64_MAX) {
            timelineSequence=seek>>32;
            film=seek&0x7fffffffull;
            if(film>=kFilmFrames && looping.load(std::memory_order_relaxed))film=0;
            ended.store(film>=kFilmFrames,std::memory_order_release);
            if(seek&0x80000000ull) {
                uint64_t desired=(seek&0xffffffff00000000ull)|(film<<3);
                uint64_t prior=command.load(std::memory_order_acquire);
                while((prior>>32)<(desired>>32) && !command.compare_exchange_weak(prior,desired,std::memory_order_acq_rel)) {}
            }
        }
        const uint64_t blockFilmStart=film;
        const bool isPaused=paused.load(std::memory_order_relaxed);
        const bool loop=looping.load(std::memory_order_relaxed);
        bool endReached=ended.load(std::memory_order_acquire);
        const uint32_t playable=endReached ? 0u : (isPaused || loop ? count : static_cast<uint32_t>(std::min<uint64_t>(count,kFilmFrames-film)));
        for(uint32_t off=0;off<count;) {
            const bool held=isPaused || endReached;
            uint32_t n=held ? count-off : static_cast<uint32_t>(std::min<uint64_t>(count-off,kFilmFrames-film));
            if(timestamp && (timestamp->mFlags&kAudioTimeStampHostTimeValid))
                clock.publish(timestamp->mHostTime+static_cast<uint64_t>(off*clock.ticksPerSecond/kRate),film,n,held,timelineSequence,streamStart+off,endReached,loop,loopCount.load(std::memory_order_relaxed));
            if(!held) {
                film+=n;
                if(film==kFilmFrames) {
                    if(loop) {film=0;loopCount.fetch_add(1,std::memory_order_relaxed);}
                    else {endReached=true;ended.store(true,std::memory_order_release);}
                }
            }
            off+=n;
        }
        filmHead.store(film,std::memory_order_release);
        uint32_t offset=0;
        const float desired=(isPaused || muted.load(std::memory_order_relaxed))?0.f:1.f;
        if(desired!=rampTarget) { rampStart=gain; rampTarget=desired; rampFrame=0; }
        while(offset<count) {
            uint64_t cmd=command.load(std::memory_order_acquire);
            if(!fading && cmd && cmd!=handledCommand && (!preparing || cmd!=pendingCommand)) prepare(cmd,(blockFilmStart+(isPaused?0:offset))%kFilmFrames);
            if(!fading && !preparing && !autoFailed && voiceSlot[active]>=1 && voiceSlot[active]<=4) prepareAutomatic();
            if(!fading && preparing && targetRequest && streams[target].failed.load(std::memory_order_acquire)==targetRequest) {
                if(autoPending) autoFailed=true; else { handledCommand=pendingCommand; failedCommand.store(pendingCommand>>32,std::memory_order_release); }
                preparing=false; autoPending=false;
            }
            if(autoPending && position[active]>=voiceLength[active]-1200) autoReached=true;
            bool autoDue=autoPending && autoReached;
            if(!fading && preparing && (!autoPending || autoDue) && (voiceSlot[target]==0 || streams[target].ready.load(std::memory_order_acquire)==targetRequest)) {
                oldFrame.store(position[active]); newFrame.store(position[target]);
                uint64_t completedCommand=autoPending?0:pendingCommand;
                if(!autoPending) handledCommand=pendingCommand;
                preparing=false; autoPending=false; autoFailed=false; fading=true; fadeFrame=0;
                targetAutoDue=voiceSlot[target]>=1 && voiceSlot[target]<=4 && position[target]>=voiceLength[target]-1200;
                activeSlot.store(voiceSlot[target]); switchCount.fetch_add(1);
                activeLength.store(voiceLength[target],std::memory_order_release);
                if(completedCommand) appliedCommand.store(completedCommand>>32,std::memory_order_release);
            }
            if(offset>=playable) {
                std::fill_n(left+offset,count-offset,0.f);std::fill_n(right+offset,count-offset,0.f);
                for(uint32_t i=offset;i<count;++i) analyzer.add(0.f);
                analyzer.publish(bands,blockFilmStart,host,true,timelineSequence);return noErr;
            }
            if(isPaused && gain==0.f && rampFrame>=576) {
                std::fill_n(left+offset,count-offset,0.f); std::fill_n(right+offset,count-offset,0.f);
                for(uint32_t i=offset;i<count;++i) analyzer.add(0.f);
                analyzer.publish(bands,blockFilmStart,host,true,timelineSequence); return noErr;
            }
            uint32_t n=std::min<uint32_t>(kChunk,playable-offset);
            if(fading) n=std::min<uint32_t>(n,macsoundtrack::kCrossfadeSamples-fadeFrame);
            if(rampFrame<576) n=std::min<uint32_t>(n,576-rampFrame);
            if(!voiceSlot[active]) n=std::min<uint64_t>(n,kFilmFrames-position[active]);
            if(fading && !voiceSlot[target]) n=std::min<uint64_t>(n,kFilmFrames-position[target]);
            if(!fading && autoPending && position[active]<voiceLength[active]-1200)
                n=std::min<uint64_t>(n,voiceLength[active]-1200-position[active]);
            // Check both rings before consuming either, so one late decoder cannot desynchronize voices.
            auto available=[&](int v) { return voiceSlot[v]==0 || streams[v].written.load(std::memory_order_acquire)-streams[v].read.load(std::memory_order_relaxed)>=n; };
            if(!available(active) || (fading && !available(target))) {
                std::fill_n(left+offset,count-offset,0.f); std::fill_n(right+offset,count-offset,0.f);
                for(uint32_t i=offset;i<count;++i) analyzer.add(0.f);
                analyzer.publish(bands,blockFilmStart,host,false,timelineSequence);
                underruns.fetch_add(count-offset); return noErr;
            }
            if(!fillVoice(active,n) || (fading && !fillVoice(target,n))) {
                std::fill_n(left+offset,count-offset,0.f); std::fill_n(right+offset,count-offset,0.f);
                for(uint32_t i=offset;i<count;++i) analyzer.add(0.f);
                analyzer.publish(bands,blockFilmStart,host,false,timelineSequence);
                underruns.fetch_add(count-offset); return noErr;
            }
            const uint64_t fadeFramePosition=isPaused ? blockFilmStart : std::min<uint64_t>(blockFilmStart+offset,kFilmFrames);
            const float fadeTarget=macsoundtrack::filmEndGain(fadeFramePosition,loop);
            if(std::abs(fadeTarget-filmRampTarget)>1e-6f) {
                filmRampStart=filmGain;filmRampTarget=fadeTarget;filmRampFrame=0;
                filmRampLength=(!isPaused && !loop) ? std::max<uint32_t>(1,static_cast<uint32_t>(std::min<uint64_t>(576,kFilmFrames-fadeFramePosition))) : 576;
            }
            for(uint32_t i=0;i<n;++i) {
                if(filmRampFrame<filmRampLength) {
                    const float u=float(++filmRampFrame)/float(filmRampLength);
                    const float smooth=.5f*(1.f-std::cos(float(macsoundtrack::kPi)*u));
                    filmGain=filmRampStart+(filmRampTarget-filmRampStart)*smooth;
                } else filmGain=filmRampTarget;
                float in=fading?macsoundtrack::incomingGain(fadeFrame+i):0.f;
                if(rampFrame<576) { float u=float(++rampFrame)/576.f; float s=.5f*(1.f-std::cos(float(macsoundtrack::kPi)*u)); gain=rampStart+(rampTarget-rampStart)*s; }
                // Windows analyzes the hall-processed synth before its 0.14
                // output trim and music at .336 per channel, before volume.
                // The Mac synth is independently rendered, so reversing its
                // trim is approximate during overlapping synth transitions.
                auto sourceMono=[&](int voice) {
                    const float sum=temp[voice][2*i]+temp[voice][2*i+1];
                    return voiceSlot[voice] ? .336f*sum : (.5f/.14f)*sum;
                };
                float mono=sourceMono(active)*(1.f-in)+(fading?sourceMono(target)*in:0.f);
                if(isPaused) mono*=masterVolume.load(std::memory_order_relaxed)>1e-5f ? gain : 0.f;
                analyzer.add(mono);
                left[offset+i]=std::clamp((temp[active][2*i]*(1.f-in)+(fading?temp[target][2*i]*in:0.f))*gain*filmGain,-1.f,1.f);
                right[offset+i]=std::clamp((temp[active][2*i+1]*(1.f-in)+(fading?temp[target][2*i+1]*in:0.f))*gain*filmGain,-1.f,1.f);
            }
            position[active]+=n;
            if(voiceSlot[active]) position[active]%=voiceLength[active];
            else if(position[active]>=kFilmFrames) { position[active]%=kFilmFrames; synths[active].seekTo(position[active]); }
            if(fading) {
                if(voiceSlot[target]>=1 && voiceSlot[target]<=4 && position[target]+n>=voiceLength[target]-1200) targetAutoDue=true;
                position[target]+=n;
                if(voiceSlot[target]) position[target]%=voiceLength[target];
                else if(position[target]>=kFilmFrames) { position[target]%=kFilmFrames; synths[target].seekTo(position[target]); }
                fadeFrame+=n;
                if(fadeFrame==macsoundtrack::kCrossfadeSamples) { std::swap(active,target); fading=false; }
            }
            publishedFrame.store(position[fading?target:active],std::memory_order_release);
            offset+=n;
        }
        analyzer.publish(bands,blockFilmStart,host,true,timelineSequence);
        return noErr;
    }
};
}

@implementation ManualSoundtrack {
    AVAudioEngine* _engine;
    AVAudioSourceNode* _source;
    Mixer* _mixer;
    BOOL _offline;
    uint64_t _startBandSequence;
    uint32_t _commandSequence;
    BOOL _routeTrackingAvailable;
    id _configurationObserver;
    AudioObjectPropertyListenerBlock _routeListener;
    dispatch_queue_t _routeQueue;
    NSURL *_customURL;
    uint32_t _customFrames;
    NSURL *_previousCustomURL;
    uint32_t _previousCustomFrames, _candidateSequence;
}
- (instancetype)initWithAssetRoot:(NSURL*)root offline:(BOOL)offline error:(NSError**)error {
    if(!(self=[super init])) return nil;
    NSArray<NSString*>* names=@[@"01_neon_orchid.flac",@"02_acid_lotus.flac",@"03_velvet_cipher.flac",@"04_glass_dragon.flac"];
    NSMutableArray<NSURL*>* paths=[NSMutableArray array]; std::array<uint64_t,5> lengths{};
    for(NSUInteger i=0;i<4;++i) {
        NSURL* url=[[root URLByAppendingPathComponent:@"audio" isDirectory:YES] URLByAppendingPathComponent:names[i]];
        AVAudioFile* file=[[AVAudioFile alloc] initForReading:url error:error];
        if(!file) return nil;
        if(file.processingFormat.sampleRate!=48000 || file.processingFormat.channelCount!=2 || file.processingFormat.commonFormat!=AVAudioPCMFormatFloat32 || file.processingFormat.isInterleaved || file.length<6000) {
            if(error) *error=[NSError errorWithDomain:@"BooFilmAudio" code:1 userInfo:@{NSLocalizedDescriptionKey:[NSString stringWithFormat:@"Unsupported soundtrack format: %@",url.lastPathComponent]}];
            return nil;
        }
        [paths addObject:url]; lengths[i+1]=static_cast<uint64_t>(file.length);
    }
    _offline=offline; _mixer=new Mixer([paths copy],lengths); _engine=[AVAudioEngine new];
    AVAudioFormat* format=[[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:2]; Mixer* mixer=_mixer;
    _source=[[AVAudioSourceNode alloc] initWithFormat:format renderBlock:^OSStatus(BOOL* silence,const AudioTimeStamp* ts,AVAudioFrameCount count,AudioBufferList* output) { *silence=NO; return mixer->render(output,count,ts); }];
    [_engine attachNode:_source];
    if(@available(macOS 27.0,*)) { if(![_engine connect:_source to:_engine.mainMixerNode format:format error:error]) return nil; }
    else {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        [_engine connect:_source to:_engine.mainMixerNode format:format];
#pragma clang diagnostic pop
    }
    if(offline && ![_engine enableManualRenderingMode:AVAudioEngineManualRenderingModeOffline format:format maximumFrameCount:512 error:error]) return nil;
    if(!offline) {
        __weak ManualSoundtrack* weakSelf=self;
        _configurationObserver=[[NSNotificationCenter defaultCenter] addObserverForName:AVAudioEngineConfigurationChangeNotification object:_engine queue:nil usingBlock:^(NSNotification*) {
            ManualSoundtrack* p=weakSelf; if(p) { p->_mixer->clock.epoch.fetch_add(1); p->_mixer->clock.invalid.store(true); }
        }];
        _routeQueue=dispatch_queue_create("org.boosahsah.soundtrack.route",DISPATCH_QUEUE_SERIAL);
        _routeListener=^(UInt32,const AudioObjectPropertyAddress*) { ManualSoundtrack* p=weakSelf; if(p) { p->_mixer->clock.epoch.fetch_add(1); p->_mixer->clock.invalid.store(true); } };
        AudioObjectPropertyAddress address{kAudioHardwarePropertyDefaultOutputDevice,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
        _routeTrackingAvailable=AudioObjectAddPropertyListenerBlock(kAudioObjectSystemObject,&address,_routeQueue,_routeListener)==noErr;
    }
    return self;
}
- (void)dealloc {
    if(_configurationObserver) [[NSNotificationCenter defaultCenter] removeObserver:_configurationObserver];
    if(_routeTrackingAvailable) { AudioObjectPropertyAddress a{kAudioHardwarePropertyDefaultOutputDevice,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain}; AudioObjectRemovePropertyListenerBlock(kAudioObjectSystemObject,&a,_routeQueue,_routeListener); }
    [_engine stop]; delete _mixer;
}
- (BOOL)start:(NSError**)error {
    _startBandSequence=_mixer->bands.sequence();
    auto& clock=_mixer->clock; clock.invalid.store(true); uint64_t generation=clock.epoch.fetch_add(1)+1;
    [_engine prepare]; if(![_engine startAndReturnError:error]) return NO;
    if(!_offline && _routeTrackingAvailable && clock.ticksPerSecond>0) {
        double latency=_source.outputPresentationLatency;
        if(std::isfinite(latency) && latency>=0 && latency<10) {
            clock.latency.store(static_cast<uint64_t>(latency*clock.ticksPerSecond));
            if(clock.epoch.load()==generation) clock.invalid.store(false);
            if(clock.epoch.load()!=generation) clock.invalid.store(true);
        }
    }
    return YES;
}
- (void)stop { _mixer->clock.invalid.store(true); _mixer->clock.epoch.fetch_add(1); [_engine stop]; }
- (void)refreshCustomCandidate {
    if(!_candidateSequence)return;
    const uint64_t applied=_mixer->appliedCommand.load(std::memory_order_acquire);
    const uint64_t failed=_mixer->failedCommand.load(std::memory_order_acquire);
    if(applied==_candidateSequence) {_previousCustomURL=nil;_previousCustomFrames=0;_candidateSequence=0;}
    else if(applied>_candidateSequence || failed>=_candidateSequence) {
        _customURL=_previousCustomURL;_customFrames=_previousCustomFrames;
        _previousCustomURL=nil;_previousCustomFrames=0;_candidateSequence=0;
    }
}
- (BOOL)selectSlot:(NSUInteger)slot filmFrame:(uint64_t)frame {
    [self refreshCustomCandidate];
    if(slot>5 || frame>=kFilmFrames || (slot==5 && (!_customURL || _candidateSequence))) return NO;
    uint64_t seq=++_commandSequence;
    if(slot==5 && ![_mixer->customHandoff publishURL:_customURL length:_customFrames command:uint32_t(seq)])return NO;
    _mixer->command.store((seq<<32)|(frame<<3)|slot,std::memory_order_release);
    return YES;
}
- (BOOL)installExternalURL:(NSURL*)url outputFrames:(uint32_t)frames {
    if(!url.isFileURL || frames<6000 || frames>=0x10000000u)return NO;
    [self refreshCustomCandidate];
    if(!_candidateSequence){_previousCustomURL=_customURL;_previousCustomFrames=_customFrames;}
    NSURL *previous=_customURL;uint32_t oldFrames=_customFrames;
    _customURL=[url copy];_customFrames=frames;
    const uint64_t seq=++_commandSequence;
    if([_mixer->customHandoff publishURL:_customURL length:_customFrames command:uint32_t(seq)]) {
        _candidateSequence=uint32_t(seq);_mixer->command.store((seq<<32)|5u,std::memory_order_release);return YES;
    }
    _customURL=previous;_customFrames=oldFrames;return NO;
}
- (void)selectSynthAtFilmHead { uint64_t seq=++_commandSequence; _mixer->command.store((seq<<32)|0x80000000ull,std::memory_order_release); }
- (BOOL)seekTrackToFrame:(uint64_t)frame {
    [self refreshCustomCandidate];
    uint32_t slot=_mixer->activeSlot.load(std::memory_order_acquire);
    if(!slot || (slot==5 && (_candidateSequence || !_customURL)) || frame>=_mixer->activeLength.load(std::memory_order_acquire) || frame>=0x10000000ull) return NO;
    uint64_t seq=++_commandSequence;
    if(slot==5 && ![_mixer->customHandoff publishURL:_customURL length:_customFrames command:uint32_t(seq)])return NO;
    _mixer->command.store((seq<<32)|0x80000000ull|(frame<<3)|slot,std::memory_order_release);
    return YES;
}
- (BOOL)filmEnded { return _mixer->ended.load(std::memory_order_acquire); }
- (BOOL)isLooping { return _mixer->looping.load(std::memory_order_relaxed); }
- (void)setLooping:(BOOL)value { _mixer->looping.store(value,std::memory_order_relaxed); }
- (BOOL)isPaused { return _mixer->paused.load(std::memory_order_relaxed); }
- (void)setPaused:(BOOL)value { _mixer->paused.store(value,std::memory_order_relaxed); }
- (BOOL)isMuted { return _mixer->muted.load(std::memory_order_relaxed); }
- (void)setMuted:(BOOL)value { _mixer->muted.store(value,std::memory_order_relaxed); }
- (BOOL)midnightEdition { return macfilm::EditionState::midnight(_mixer->edition.snapshot()); }
- (void)setMidnightEdition:(BOOL)value { _mixer->edition.set(value); }
- (uint64_t)editionToken { return _mixer->edition.snapshot(); }
- (uint64_t)appliedEditionToken { return _mixer->appliedEditionToken.load(std::memory_order_acquire); }
- (NSUInteger)activeSlot { [self refreshCustomCandidate]; return _mixer->activeSlot.load(); }
- (uint64_t)activeFrame { return _mixer->publishedFrame.load(std::memory_order_acquire); }
- (uint64_t)switchCount { return _mixer->switchCount.load(); }
- (uint64_t)underrunFrames { return _mixer->underruns.load(); }
- (uint64_t)decoderFailures { return _mixer->failures.load(); }
- (uint64_t)lastSwitchOldFrame { return _mixer->oldFrame.load(); }
- (uint64_t)lastSwitchNewFrame { return _mixer->newFrame.load(); }
- (uint64_t)latestCommandSequence { return _commandSequence; }
- (uint64_t)appliedCommandSequence { return _mixer->appliedCommand.load(std::memory_order_acquire); }
- (uint64_t)failedCommandSequence { return _mixer->failedCommand.load(std::memory_order_acquire); }
- (uint64_t)renderedFilmFrame { return _mixer->filmHead.load(std::memory_order_acquire); }
- (void)seekFilmToFrame:(uint64_t)frame { [self seekFilmToFrame:frame rephaseSynth:NO]; }
- (void)seekFilmToFrame:(uint64_t)frame rephaseSynth:(BOOL)rephase {
    uint64_t seq=++_commandSequence;
    _mixer->filmSeek.store((seq<<32)|(rephase?0x80000000ull:0)|std::min(frame,kFilmFrames),std::memory_order_release);
}
- (BOOL)presentationTimingInvalid { return !_offline && _mixer->clock.invalid.load(); }
- (NSTimeInterval)reportedOutputPresentationLatency { auto& c=_mixer->clock; return c.ticksPerSecond>0?c.latency.load()/c.ticksPerSecond:0; }
- (BOOL)estimatePresentedTime:(FilmPresentedTime*)snapshot {
    if(!snapshot || _offline || !_engine.isRunning) return NO;
    PresentedFilmSample sample;if(!_mixer->clock.estimate(mach_absolute_time(),sample))return NO;
    *snapshot=FilmPresentedTime{sample.frame,sample.stream,sample.timeline,sample.epoch,sample.loopCount,sample.held,sample.ended,sample.looping,NO};return YES;
}
- (BOOL)estimatePresentedFilmFrame:(uint64_t*)frame { return frame && !_offline && _engine.isRunning && _mixer->clock.estimate(mach_absolute_time(),*frame); }
- (BOOL)estimatePresentedFilmFrame:(uint64_t*)frame timelineSequence:(uint64_t*)sequence {
    return frame && sequence && !_offline && _engine.isRunning && _mixer->clock.estimate(mach_absolute_time(),*frame,sequence);
}
- (BOOL)copyBandSnapshot:(FilmAudioBandSnapshot*)snapshot {
    return snapshot && _engine.isRunning && _mixer->bands.read(*snapshot,_startBandSequence);
}
- (float)outputVolume { return _engine.mainMixerNode.outputVolume; }
- (void)setOutputVolume:(float)value {
    const float clamped=std::isfinite(value)?std::clamp(value,0.f,1.f):0.f;
    _mixer->masterVolume.store(clamped,std::memory_order_relaxed); _engine.mainMixerNode.outputVolume=clamped;
}
- (AVAudioEngineManualRenderingStatus)renderOffline:(AVAudioFrameCount)frames toBuffer:(AVAudioPCMBuffer*)buffer error:(NSError**)error {
    if(!_offline) return AVAudioEngineManualRenderingStatusError;
    return [_engine renderOffline:frames toBuffer:buffer error:error];
}
#ifdef BOO_AUDIO_VERIFY
- (uint64_t)testingLoopCount { return _mixer->loopCount.load(std::memory_order_relaxed); }
- (void)installVerificationTap:(AVAudioNodeTapBlock)block {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    [_source installTapOnBus:0 bufferSize:512 format:nil block:block];
#pragma clang diagnostic pop
}
- (void)removeVerificationTap { [_source removeTapOnBus:0]; }
- (void)simulateConfigurationChangeForTest { [[NSNotificationCenter defaultCenter] postNotificationName:AVAudioEngineConfigurationChangeNotification object:_engine]; }
#endif
@end
