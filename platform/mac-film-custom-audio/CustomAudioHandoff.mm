#import "CustomAudioHandoff.h"
#include <atomic>
#include <mutex>
static_assert(std::atomic<uint64_t>::is_always_lock_free);
@implementation CustomAudioHandoff {
    std::mutex _mutex;
    NSURL *_url;
    uint32_t _command;
    std::atomic<uint64_t> _descriptor;
}
- (instancetype)init { if((self=[super init])){_command=0;_descriptor.store(0);}return self; }
- (BOOL)publishURL:(NSURL*)url length:(uint32_t)length command:(uint32_t)command {
    if(!url.isFileURL || !length || !command)return NO;
    std::lock_guard<std::mutex> guard(_mutex);
    _url=[url copy];_command=command;
    _descriptor.store((uint64_t(command)<<32)|length,std::memory_order_release);
    return YES;
}
- (uint32_t)lengthForCommand:(uint32_t)command {
    const uint64_t item=_descriptor.load(std::memory_order_acquire);
    return command && uint32_t(item>>32)==command ? uint32_t(item) : 0;
}
- (NSURL*)urlForCommand:(uint32_t)command {
    std::lock_guard<std::mutex> guard(_mutex);
    return command && _command==command ? _url : nil;
}
@end
