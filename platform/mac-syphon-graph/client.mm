#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <Syphon/Syphon.h>
#include <cstring>

static void spin(double seconds) { [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]]; }
int main(int argc, char **argv) { @autoreleasepool {
    if (argc != 3 && argc != 4) return 2;
    const char *resolution = argc == 4 ? argv[3] : "360";
    const bool native = std::strcmp(resolution, "1440") == 0;
    if (!native && std::strcmp(resolution, "360") != 0) return 2;
    NSString *name = @(argv[1]), *dir = @(argv[2]);
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    id<MTLCommandQueue> queue = [device newCommandQueue];
    if (!device || !queue) return 3;
    SyphonServerDirectory *directory = [SyphonServerDirectory sharedDirectory];
    NSDictionary *description = nil;
    for (int i=0; i<200 && !description; ++i) {
        description = [directory serversMatchingName:name appName:nil].firstObject;
        spin(.05);
    }
    if (!description) { fprintf(stderr,"Syphon server discovery timed out\n"); return 4; }
    SyphonMetalClient *client = [[SyphonMetalClient alloc] initWithServerDescription:description device:device options:nil newFrameHandler:nil];
    if (!client) return 5;
    const size_t width = native ? 2560 : 640, height = native ? 1440 : 360;
    const size_t bytes = width * height * 4;
    id<MTLBuffer> buffer = [device newBufferWithLength:bytes options:MTLResourceStorageModeShared];
    if (!buffer) { fprintf(stderr, "Client readback allocation failed\n"); return 3; }
    for (int index=0; index<4; ++index) {
        NSString *expectedPath = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"reference-%d.bgra",index]];
        NSData *expected = nil;
        for (int i=0;i<300 && !expected;++i) { expected=[NSData dataWithContentsOfFile:expectedPath]; if (!expected) spin(.05); }
        if (expected.length != bytes) { fprintf(stderr,"missing expected frame %d\n",index); return 6; }
        bool matched=false, sawFrame=false;
        size_t lastMismatches=bytes;
        for (int i=0;i<300 && !matched;++i) { @autoreleasepool {
            id<MTLTexture> texture=[client newFrameImage];
            if (texture && texture.width==width && texture.height==height) {
                sawFrame=true;
                id<MTLCommandBuffer> command=[queue commandBuffer];
                id<MTLBlitCommandEncoder> blit=[command blitCommandEncoder];
                [blit copyFromTexture:texture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(width,height,1)
                            toBuffer:buffer destinationOffset:0 destinationBytesPerRow:width*4 destinationBytesPerImage:bytes];
                [blit endEncoding]; [command commit]; [command waitUntilCompleted];
                if (command.status!=MTLCommandBufferStatusCompleted) { fprintf(stderr,"client GPU copy failed\n"); return 7; }
                matched=memcmp(buffer.contents,expected.bytes,bytes)==0;
                if (!matched) {
                    auto *actual=(const uint8_t *)buffer.contents, *reference=(const uint8_t *)expected.bytes;
                    lastMismatches=0;
                    for (size_t k=0;k<bytes;++k) lastMismatches += actual[k]!=reference[k];
                }
            }
            if (!matched) spin(.05);
        }}
        if (!matched) { fprintf(stderr,"frame %d did not match the clean graph bytes (saw frame=%d, last differing bytes=%zu)\n",index,sawFrame,lastMismatches); return 8; }
        NSString *ack=[dir stringByAppendingPathComponent:[NSString stringWithFormat:@"ack-%d",index]];
        if (![@"ok" writeToFile:ack atomically:YES encoding:NSUTF8StringEncoding error:nil]) return 9;
        printf("PASS: Syphon client matched all %zu graph bytes for frame %d\n",bytes,index); fflush(stdout);
    }
    [client stop]; spin(.2);
    return 0;
}}
