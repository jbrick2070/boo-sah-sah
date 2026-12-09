#import "StreamDecoder.h"
#include <algorithm>
#include <cmath>
#include <limits>

@implementation FilmStreamDecoder {
    AVAudioFile *_file;
    AVAudioConverter *_converter;
    AVAudioPCMBuffer *_input;
    AVAudioFormat *_outputFormat;
    AVAudioFramePosition _outputLength;
}
- (instancetype)initWithURL:(NSURL*)url error:(NSError**)error {
    if(!(self=[super init]))return nil;
    _file=[[AVAudioFile alloc] initForReading:url error:error];
    if(!_file)return nil;
    AVAudioFormat *source=_file.processingFormat;
    const double rate=source.sampleRate, length=double(_file.length)*48000.0/rate;
    if(!std::isfinite(rate)||rate<8000||rate>384000||source.channelCount<1||source.channelCount>2 ||
       !std::isfinite(length)||length<1||length>double(INT32_MAX)) {
        if(error)*error=[NSError errorWithDomain:@"BooCustomAudio" code:1 userInfo:@{NSLocalizedDescriptionKey:@"Unsupported audio duration, sample rate, or channel count."}];return nil;
    }
    _outputLength=(AVAudioFramePosition)std::ceil(length);
    _outputFormat=[[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:2];
    _converter=[[AVAudioConverter alloc] initFromFormat:source toFormat:_outputFormat];
    _input=[[AVAudioPCMBuffer alloc] initWithPCMFormat:source frameCapacity:4096];
    if(!_converter||!_input) {if(error)*error=[NSError errorWithDomain:@"BooCustomAudio" code:2 userInfo:@{NSLocalizedDescriptionKey:@"Audio conversion is unavailable for this file."}];return nil;}
    return self;
}
- (AVAudioFormat*)outputFormat { return _outputFormat; }
- (AVAudioFramePosition)outputLength { return _outputLength; }
- (BOOL)seekOutputFrame:(AVAudioFramePosition)frame error:(NSError**)error {
    if(frame<0 || frame>=_outputLength) {if(error)*error=[NSError errorWithDomain:@"BooCustomAudio" code:3 userInfo:@{NSLocalizedDescriptionKey:@"Audio seek is outside the track."}];return NO;}
    double input=double(frame)*_file.processingFormat.sampleRate/48000.0;
    _file.framePosition=std::min<AVAudioFramePosition>((AVAudioFramePosition)std::floor(input),_file.length-1);
    [_converter reset];return YES;
}
- (NSInteger)readIntoBuffer:(AVAudioPCMBuffer*)buffer error:(NSError**)error {
    if(![buffer.format isEqual:_outputFormat] || buffer.frameCapacity==0) {if(error)*error=[NSError errorWithDomain:@"BooCustomAudio" code:4 userInfo:@{NSLocalizedDescriptionKey:@"Expected a 48 kHz stereo output buffer."}];return -1;}
    __block NSError *inputError=nil;
    AVAudioConverterOutputStatus status=[_converter convertToBuffer:buffer error:error withInputFromBlock:^AVAudioBuffer*(AVAudioPacketCount requested,AVAudioConverterInputStatus *inputStatus) {
        if(_file.framePosition>=_file.length) {*inputStatus=AVAudioConverterInputStatus_EndOfStream;return nil;}
        AVAudioFrameCount count=std::min<AVAudioFrameCount>(requested,_input.frameCapacity);
        if(![_file readIntoBuffer:_input frameCount:count error:&inputError]) {*inputStatus=AVAudioConverterInputStatus_NoDataNow;return nil;}
        if(_input.frameLength==0) {*inputStatus=AVAudioConverterInputStatus_EndOfStream;return nil;}
        *inputStatus=AVAudioConverterInputStatus_HaveData;return _input;
    }];
    if(inputError) {if(error)*error=inputError;return -1;}
    if(status==AVAudioConverterOutputStatus_Error)return -1;
    return buffer.frameLength;
}
@end
