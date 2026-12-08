#import "SoundtrackTransition.h"
#include "SoundtrackCrossfade.hpp"

AVAudioPCMBuffer *BooPrepareSeamRange(NSURL *url, uint64_t start, AVAudioFrameCount count, NSError **error) {
    AVAudioFile* file = [[AVAudioFile alloc] initForReading:url error:error];
    if (!file) return nil;
    AVAudioFormat* format = file.processingFormat;
    if (format.sampleRate != 48000 || format.channelCount != 2 || format.commonFormat != AVAudioPCMFormatFloat32 || format.isInterleaved ||
        file.length <= 0 || count == 0 || start > static_cast<uint64_t>(file.length) || count > static_cast<uint64_t>(file.length)-start || count > 2400) {
        if (error) *error = [NSError errorWithDomain:@"BooFilmSoundtrack" code:4 userInfo:@{NSLocalizedDescriptionKey:@"Invalid seam range or soundtrack format"}];
        return nil;
    }
    AVAudioPCMBuffer* output = [[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:count];
    file.framePosition = static_cast<AVAudioFramePosition>(start);
    if (![file readIntoBuffer:output frameCount:count error:error] || output.frameLength != count) {
        if (error && !*error) *error = [NSError errorWithDomain:@"BooFilmSoundtrack" code:5 userInfo:@{NSLocalizedDescriptionKey:@"Incomplete seam decode"}];
        return nil;
    }
    for (int c = 0; c < 2; ++c) for (uint32_t i = 0; i < count; ++i)
        output.floatChannelData[c][i] *= macsoundtrack::seamGain(start+i, static_cast<uint64_t>(file.length));
    return output;
}

AVAudioPCMBuffer *BooPrepareTrackTransitionWithFiles(AVAudioFile *oldFile, uint64_t start, AVAudioFile *newFile, NSError **error) {
    AVAudioFormat* fmt = oldFile.processingFormat;
    if (fmt.sampleRate != 48000 || fmt.channelCount != 2 || fmt.commonFormat != AVAudioPCMFormatFloat32 || fmt.isInterleaved ||
        ![fmt isEqual:newFile.processingFormat] || oldFile.length < 6000 || newFile.length < 6000 || start >= static_cast<uint64_t>(oldFile.length)) {
        if (error) *error = [NSError errorWithDomain:@"BooFilmSoundtrack" code:2 userInfo:@{NSLocalizedDescriptionKey:@"Unsupported transition format or length"}];
        return nil;
    }
    constexpr AVAudioFrameCount count = macsoundtrack::kCrossfadeSamples;
    AVAudioPCMBuffer* oldPCM = [[AVAudioPCMBuffer alloc] initWithPCMFormat:fmt frameCapacity:count];
    AVAudioPCMBuffer* newPCM = [[AVAudioPCMBuffer alloc] initWithPCMFormat:fmt frameCapacity:count];
    AVAudioPCMBuffer* output = [[AVAudioPCMBuffer alloc] initWithPCMFormat:fmt frameCapacity:count];
    oldFile.framePosition = static_cast<AVAudioFramePosition>(start);
    const AVAudioFrameCount first = static_cast<AVAudioFrameCount>(std::min<uint64_t>(count, static_cast<uint64_t>(oldFile.length) - start));
    if (![oldFile readIntoBuffer:oldPCM frameCount:first error:error] || oldPCM.frameLength != first) {
        if (error && !*error) *error = [NSError errorWithDomain:@"BooFilmSoundtrack" code:3 userInfo:@{NSLocalizedDescriptionKey:@"Incomplete transition decode"}];
        return nil;
    }
    if (first < count) {
        AVAudioPCMBuffer* wrapped = [[AVAudioPCMBuffer alloc] initWithPCMFormat:fmt frameCapacity:count-first];
        oldFile.framePosition = 0;
        if (![oldFile readIntoBuffer:wrapped frameCount:count-first error:error] || wrapped.frameLength != count-first) {
            if (error && !*error) *error = [NSError errorWithDomain:@"BooFilmSoundtrack" code:3 userInfo:@{NSLocalizedDescriptionKey:@"Incomplete wrapped transition decode"}];
            return nil;
        }
        for (int c=0;c<2;++c) std::copy_n(wrapped.floatChannelData[c],count-first,oldPCM.floatChannelData[c]+first);
        oldPCM.frameLength = count;
    }
    newFile.framePosition = 0;
    if (![newFile readIntoBuffer:newPCM frameCount:count error:error] || newPCM.frameLength != count) {
        if (error && !*error) *error = [NSError errorWithDomain:@"BooFilmSoundtrack" code:3 userInfo:@{NSLocalizedDescriptionKey:@"Incomplete transition decode"}];
        return nil;
    }
    output.frameLength = count;
    for (int c = 0; c < 2; ++c) for (uint32_t i = 0; i < count; ++i) {
        output.floatChannelData[c][i] = macsoundtrack::blendSample(oldPCM.floatChannelData[c][i], newPCM.floatChannelData[c][i],
            start+i, static_cast<uint64_t>(oldFile.length), i, static_cast<uint64_t>(newFile.length), i);
    }
    return output;
}

AVAudioPCMBuffer *BooPrepareTrackTransition(NSURL *oldURL, uint64_t start, NSURL *newURL, NSError **error) {
    AVAudioFile* oldFile = [[AVAudioFile alloc] initForReading:oldURL error:error];
    if (!oldFile) return nil;
    AVAudioFile* newFile = [[AVAudioFile alloc] initForReading:newURL error:error];
    if (!newFile) return nil;
    return BooPrepareTrackTransitionWithFiles(oldFile,start,newFile,error);
}

AVAudioPCMBuffer *BooPrepareAlbumTransition(NSURL *oldURL, NSURL *newURL, NSError **error) {
    AVAudioFile* file = [[AVAudioFile alloc] initForReading:oldURL error:error];
    if (!file || file.length < 1200) return nil;
    return BooPrepareTrackTransition(oldURL, static_cast<uint64_t>(file.length)-1200, newURL, error);
}
