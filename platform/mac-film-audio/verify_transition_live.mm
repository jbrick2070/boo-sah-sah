#import "SoundtrackTransition.h"
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <vector>

static void check(bool yes,const char* message) { if (!yes) { std::fprintf(stderr,"FAIL: %s\n",message); std::exit(1); } }
struct Capture {
    static constexpr size_t capacity=48000;
    float left[capacity]{}, right[capacity]{};
    std::atomic<size_t> count{0};
};
int main(int argc,char** argv) {
    @autoreleasepool {
        check(argc==2,"asset root argument");
        NSURL* root=[NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]] isDirectory:YES];
        NSURL* oldURL=[[root URLByAppendingPathComponent:@"audio" isDirectory:YES] URLByAppendingPathComponent:@"01_neon_orchid.flac"];
        NSURL* newURL=[[root URLByAppendingPathComponent:@"audio" isDirectory:YES] URLByAppendingPathComponent:@"02_acid_lotus.flac"];
        NSError* error=nil;
        AVAudioFile* oldFile=[[AVAudioFile alloc] initForReading:oldURL error:&error];
        AVAudioFile* newFile=[[AVAudioFile alloc] initForReading:newURL error:&error];
        AVAudioFile* newReference=[[AVAudioFile alloc] initForReading:newURL error:&error];
        check(oldFile && newFile && newReference,"open source files");
        AVAudioPCMBuffer* overlap=BooPrepareAlbumTransition(oldURL,newURL,&error);
        AVAudioPCMBuffer* tail=BooPrepareSeamRange(oldURL,oldFile.length-2400,1200,&error);
        AVAudioPCMBuffer* head=BooPrepareSeamRange(newURL,768,1632,&error);
        check(overlap && tail && head,"prepare seam and overlap");
        AVAudioFormat* format=oldFile.processingFormat;
        AVAudioPCMBuffer* newPCM=[[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:256];
        newReference.framePosition=2400;
        check([newReference readIntoBuffer:newPCM frameCount:256 error:&error],"read reference");
        constexpr int sequenceLength=3856;
        std::vector<float> referenceL(sequenceLength),referenceR(sequenceLength);
        for(int c=0;c<2;++c) {
            auto& ref=c?referenceR:referenceL;
            for(int i=0;i<1200;++i) ref[i]=tail.floatChannelData[c][i];
            for(int i=0;i<768;++i) ref[1200+i]=overlap.floatChannelData[c][i];
            for(int i=0;i<1632;++i) ref[1968+i]=head.floatChannelData[c][i];
            for(int i=0;i<256;++i) ref[3600+i]=newPCM.floatChannelData[c][i];
        }
        AVAudioEngine* engine=[AVAudioEngine new];
        AVAudioPlayerNode* player=[AVAudioPlayerNode new];
        AVAudioMixerNode* tapMixer=[AVAudioMixerNode new];
        [engine attachNode:player]; [engine attachNode:tapMixer];
        if (@available(macOS 27.0,*)) {
            check([engine connect:player to:tapMixer format:format error:&error],"connect player");
            check([engine connect:tapMixer to:engine.mainMixerNode format:format error:&error],"connect mixer");
        } else {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
            [engine connect:player to:tapMixer format:format]; [engine connect:tapMixer to:engine.mainMixerNode format:format];
#pragma clang diagnostic pop
        }
        engine.mainMixerNode.outputVolume=0;
        auto capture=std::make_unique<Capture>();
        Capture* state=capture.get();
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        [tapMixer installTapOnBus:0 bufferSize:512 format:format block:^(AVAudioPCMBuffer* buffer, AVAudioTime*) {
            size_t start=state->count.load(std::memory_order_relaxed);
            size_t n=std::min<size_t>(buffer.frameLength,Capture::capacity-start);
            if(n && buffer.floatChannelData) {
                std::copy_n(buffer.floatChannelData[0],n,state->left+start);
                std::copy_n(buffer.floatChannelData[1],n,state->right+start);
                state->count.store(start+n,std::memory_order_release);
            }
        }];
#pragma clang diagnostic pop
        check([engine startAndReturnError:&error],"start device engine");
        [player scheduleBuffer:tail atTime:nil options:0 completionHandler:nil];
        [player scheduleBuffer:overlap atTime:nil options:0 completionHandler:nil];
        [player scheduleBuffer:head atTime:nil options:0 completionHandler:nil];
        [player scheduleSegment:newFile startingFrame:2400 frameCount:256 atTime:nil completionHandler:nil];
        if (@available(macOS 27.0,*)) check([player playAndReturnError:&error],"play node");
        else {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
            [player play];
#pragma clang diagnostic pop
        }
        [NSThread sleepForTimeInterval:.6];
        [player stop]; [engine stop]; [tapMixer removeTapOnBus:0];
        size_t n=state->count.load(std::memory_order_acquire), match=0;
        double best=1e9;
        for(size_t pos=0;pos+sequenceLength<=n;++pos) {
            bool possible=true;
            for(int k: {256,800,1300,1800,2200,2800,3400,3800}) if(std::fabs(state->left[pos+k]-referenceL[k])>1e-5f) { possible=false; break; }
            if(!possible) continue;
            double err=0;
            for(int i=0;i<sequenceLength;++i) {
                err=std::max(err,double(std::fabs(state->left[pos+i]-referenceL[i])));
                err=std::max(err,double(std::fabs(state->right[pos+i]-referenceR[i])));
            }
            if(err<best) { best=err; match=pos; }
        }
        check(best<1e-5,"no contiguous expected transition in device render tap");
        std::printf("Queued FLAC live transition: PASS; muted output, %zu captured frames; contiguous %d-frame sequence at %zu, max error %.9g\n",n,sequenceLength,match,best);
    }
}
