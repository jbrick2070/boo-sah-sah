#import <Metal/Metal.h>
#import <Foundation/Foundation.h>
int main(){@autoreleasepool{id<MTLDevice>d=MTLCreateSystemDefaultDevice();for(id<MTLCounterSet>s in d.counterSets){NSMutableArray*a=[NSMutableArray new];for(id<MTLCounter>c in s.counters)[a addObject:c.name];printf("%s: %s\n",s.name.UTF8String,[a componentsJoinedByString:@", "].UTF8String);}}}
