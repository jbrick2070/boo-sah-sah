#import <Foundation/Foundation.h>
#include <stdint.h>
NS_ASSUME_NONNULL_BEGIN
// Control thread publishes, source callback reads only the atomic descriptor,
// and a non-real-time worker resolves the matching retained URL.
@interface CustomAudioHandoff : NSObject
- (BOOL)publishURL:(NSURL*)url length:(uint32_t)length command:(uint32_t)command;
- (uint32_t)lengthForCommand:(uint32_t)command;
- (nullable NSURL*)urlForCommand:(uint32_t)command;
@end
NS_ASSUME_NONNULL_END
