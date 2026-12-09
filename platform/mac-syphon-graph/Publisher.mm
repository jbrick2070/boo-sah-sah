#import "Publisher.h"
#import <Syphon/Syphon.h>

@implementation GraphSyphonPublisher {
    SyphonMetalServer *_server;
}
- (instancetype)initWithName:(NSString *)name device:(id<MTLDevice>)device {
    self = [super init];
    if (self) { _server = [[SyphonMetalServer alloc] initWithName:name device:device options:nil]; if (!_server) return nil; }
    return self;
}
- (void)publish:(id<MTLTexture>)texture commandBuffer:(id<MTLCommandBuffer>)commandBuffer {
    [_server publishFrameTexture:texture onCommandBuffer:commandBuffer
        imageRegion:NSMakeRect(0,0,texture.width,texture.height) flipped:NO];
}
- (void)stop { [_server stop]; }
- (BOOL)hasClients { return _server.hasClients; }
@end
