#import <AVFoundation/AVFoundation.h>
NS_ASSUME_NONNULL_BEGIN
// Worker-thread-only bounded decoder. It is not connected to the live mixer.
@interface FilmStreamDecoder : NSObject
@property(nonatomic, readonly) AVAudioFramePosition outputLength;
@property(nonatomic, readonly) AVAudioFormat *outputFormat;
- (nullable instancetype)initWithURL:(NSURL*)url error:(NSError**)error;
- (BOOL)seekOutputFrame:(AVAudioFramePosition)frame error:(NSError**)error;
// Returns 0 at end, or -1 on failure; caller owns a 48 kHz stereo output buffer.
- (NSInteger)readIntoBuffer:(AVAudioPCMBuffer*)buffer error:(NSError**)error;
@end
NS_ASSUME_NONNULL_END
