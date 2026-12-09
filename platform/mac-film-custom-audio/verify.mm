#import "StreamDecoder.h"
#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cmath>
static void check(bool ok,const char *why){if(!ok){std::fprintf(stderr,"FAIL custom decoder: %s\n",why);std::exit(1);}}
static NSURL *fixture(NSURL *dir,NSString *name,double rate,unsigned channels) {
    NSURL *url=[dir URLByAppendingPathComponent:name];NSError *error=nil;
    AVAudioFormat *fmt=[[AVAudioFormat alloc] initStandardFormatWithSampleRate:rate channels:channels];
    AVAudioFile *file=[[AVAudioFile alloc] initForWriting:url settings:fmt.settings commonFormat:AVAudioPCMFormatFloat32 interleaved:NO error:&error];
    check(file!=nil,"create fixture");AVAudioPCMBuffer *b=[[AVAudioPCMBuffer alloc] initWithPCMFormat:fmt frameCapacity:1024];
    for(unsigned base=0;base<(unsigned)rate;base+=1024) {b.frameLength=std::min<unsigned>(1024,(unsigned)rate-base);for(unsigned c=0;c<channels;++c)for(unsigned i=0;i<b.frameLength;++i)b.floatChannelData[c][i]=.25f*std::sin(2*M_PI*440*(base+i)/rate);check([file writeFromBuffer:b error:&error],"write fixture");}
    return url;
}
static void run(NSURL *url) {
    NSError *error=nil;FilmStreamDecoder *decoder=[[FilmStreamDecoder alloc] initWithURL:url error:&error];check(decoder!=nil,"open fixture");
    check(std::labs(decoder.outputLength-48000)<=2000,"converted duration");
    AVAudioPCMBuffer *out=[[AVAudioPCMBuffer alloc] initWithPCMFormat:decoder.outputFormat frameCapacity:1024];
    long total=0;double energy=0,channelDifference=0;
    for(int i=0;i<100;++i) {NSInteger n=[decoder readIntoBuffer:out error:&error];if(n<0)std::fprintf(stderr,"conversion error: %s\n",error.description.UTF8String);check(n>=0,"conversion");if(!n)break;total+=n;for(int j=0;j<n;++j){float l=out.floatChannelData[0][j],r=out.floatChannelData[1][j];check(std::isfinite(l)&&std::isfinite(r),"finite output");energy+=l*l;channelDifference+=std::abs(l-r);}}
    check(std::labs(total-decoder.outputLength)<=128,"full decoded duration");check(energy>100&&channelDifference<1,"stereo signal");
    check([decoder seekOutputFrame:24000 error:&error],"seek midpoint");NSInteger n=[decoder readIntoBuffer:out error:&error];check(n>0,"read after seek");
    check(![decoder seekOutputFrame:decoder.outputLength error:&error],"out-of-range seek rejected");
    std::printf("PASS %s: %ld decoded frames, mono/stereo conversion and bounded seek\n",url.lastPathComponent.UTF8String,total);
}
int main(int argc,const char **argv){@autoreleasepool {check(argc>=2,"temporary directory");NSURL *dir=[NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]] isDirectory:YES];if(argc==2){run(fixture(dir,@"mono-44.wav",44100,1));run(fixture(dir,@"stereo-48.wav",48000,2));NSError *error=nil;check(![[FilmStreamDecoder alloc] initWithURL:[dir URLByAppendingPathComponent:@"missing.mp3"] error:&error]&&error!=nil,"missing file failure");}else for(int i=2;i<argc;++i)run([NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[i]]]);return 0;}}
