#import "SoundtrackTransition.h"
#include "SoundtrackCrossfade.hpp"
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>

static void check(bool yes,const char* message) { if (!yes) { std::fprintf(stderr,"FAIL: %s\n",message); std::exit(1); } }
int main(int argc,char** argv) {
    @autoreleasepool {
        check(argc==2,"asset root argument");
        NSURL* root=[NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]] isDirectory:YES];
        NSArray<NSString*>* names=@[@"01_neon_orchid.flac",@"02_acid_lotus.flac",@"03_velvet_cipher.flac",@"04_glass_dragon.flac"];
        float maxError=0;
        for (NSUInteger k=0;k<4;++k) {
            NSURL* oldURL=[[root URLByAppendingPathComponent:@"audio" isDirectory:YES] URLByAppendingPathComponent:names[k]];
            NSURL* newURL=[[root URLByAppendingPathComponent:@"audio" isDirectory:YES] URLByAppendingPathComponent:names[(k+1)%4]];
            NSError* error=nil;
            AVAudioFile* oldFile=[[AVAudioFile alloc] initForReading:oldURL error:&error];
            AVAudioFile* newFile=[[AVAudioFile alloc] initForReading:newURL error:&error];
            check(oldFile && newFile,"open original FLAC files");
            AVAudioPCMBuffer* overlap=BooPrepareAlbumTransition(oldURL,newURL,&error);
            AVAudioPCMBuffer* tail=BooPrepareSeamRange(oldURL,oldFile.length-2400,1200,&error);
            AVAudioPCMBuffer* head=BooPrepareSeamRange(newURL,768,1632,&error);
            check(overlap && overlap.frameLength==768 && tail && head,"prepare seam and overlap");
            AVAudioEngine* engine=[AVAudioEngine new];
            AVAudioPlayerNode* player=[AVAudioPlayerNode new];
            [engine attachNode:player];
            AVAudioFormat* format=oldFile.processingFormat;
            if (@available(macOS 27.0,*)) check([engine connect:player to:engine.mainMixerNode format:format error:&error],"connect node");
            else {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
                [engine connect:player to:engine.mainMixerNode format:format];
#pragma clang diagnostic pop
            }
            check([engine enableManualRenderingMode:AVAudioEngineManualRenderingModeOffline format:format maximumFrameCount:4096 error:&error],"enable offline mode");
            check([engine startAndReturnError:&error],"start offline engine");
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
            AVAudioPCMBuffer* output=[[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:3856];
            check([engine renderOffline:3856 toBuffer:output error:&error]==AVAudioEngineManualRenderingStatusSuccess && output.frameLength==3856,"render queued transition");
            for(int c=0;c<2;++c) for(int i=0;i<1200;++i)
                maxError=std::max(maxError,std::fabs(output.floatChannelData[c][i]-tail.floatChannelData[c][i]));
            for(int c=0;c<2;++c) for(int i=0;i<768;++i)
                maxError=std::max(maxError,std::fabs(output.floatChannelData[c][1200+i]-overlap.floatChannelData[c][i]));
            for(int c=0;c<2;++c) for(int i=0;i<1632;++i)
                maxError=std::max(maxError,std::fabs(output.floatChannelData[c][1968+i]-head.floatChannelData[c][i]));
            AVAudioPCMBuffer* continuation=[[AVAudioPCMBuffer alloc] initWithPCMFormat:newFile.processingFormat frameCapacity:256];
            newFile.framePosition=2400;
            check([newFile readIntoBuffer:continuation frameCount:256 error:&error] && continuation.frameLength==256,"read continuation");
            for(int c=0;c<2;++c) for(int i=0;i<256;++i)
                maxError=std::max(maxError,std::fabs(output.floatChannelData[c][3600+i]-continuation.floatChannelData[c][i]));
            [player stop]; [engine stop];
        }
        check(maxError<1e-6f,"queued audio differs from transition or continuation");
        std::printf("Queued FLAC transitions: PASS; 1->2->3->4->1, seam envelopes, 768-sample overlap and continuation through offline AVAudioEngine; max error %.9g\n",maxError);
    }
}
