#import "CustomAudioHandoff.h"
#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <thread>
static void check(bool ok,const char *why) {if(!ok){std::fprintf(stderr,"FAIL custom handoff: %s\n",why);std::exit(1);}}
int main(){@autoreleasepool{
 CustomAudioHandoff *handoff=[CustomAudioHandoff new];NSURL *a=[NSURL fileURLWithPath:@"/tmp/original"];
 check(![handoff publishURL:a length:0 command:1]&&![handoff publishURL:a length:5 command:0],"reject invalid record");
 check([handoff publishURL:a length:48000 command:1]&&[handoff lengthForCommand:1]==48000,"initial snapshot");
 NSURL *retained=[handoff urlForCommand:1];check(retained!=nil,"resolve first URL");
 check([handoff publishURL:[NSURL fileURLWithPath:@"/tmp/replacement"] length:96000 command:2],"replacement");
 check(![handoff lengthForCommand:1] && ![handoff urlForCommand:1] && [retained.path isEqualToString:@"/tmp/original"],"stale descriptor or retained lifetime");
 check([handoff publishURL:[NSURL fileURLWithPath:@"/tmp/1"] length:1001 command:1],"stress initialization");
 std::atomic<bool> done{false},bad{false};
 std::thread worker([&]{@autoreleasepool{while(!done.load()){for(uint32_t i=1;i<100001;i+=113){uint32_t n=[handoff lengthForCommand:i];if(n && n!=i+1000)bad.store(true);NSURL *url=[handoff urlForCommand:i];if(url && ![url.lastPathComponent isEqualToString:[NSString stringWithFormat:@"%u",i]])bad.store(true);}}}});
 for(uint32_t i=1;i<100001;++i){@autoreleasepool{NSURL *url=[NSURL fileURLWithPath:[NSString stringWithFormat:@"/tmp/%u",i]];check([handoff publishURL:url length:i+1000 command:i],"publish during stress");}}
 done.store(true);worker.join();check(!bad.load(),"concurrent cross-generation data");
 std::puts("PASS lock-free callback descriptors, stale generation rejection, retained URL lifetime and 100000 replacements");return 0;
}}
