#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

@interface GraphSyphonPublisher : NSObject
- (nullable instancetype)initWithName:(NSString * _Nonnull)name device:(id<MTLDevice> _Nonnull)device;
- (void)publish:(id<MTLTexture> _Nonnull)texture commandBuffer:(id<MTLCommandBuffer> _Nonnull)commandBuffer;
- (void)stop;
@property (nonatomic, readonly) BOOL hasClients;
@end
