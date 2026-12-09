#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <chrono>

double nowMilliseconds() {
    return std::chrono::duration<double, std::milli>(
        std::chrono::steady_clock::now().time_since_epoch()).count();
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 5) return 2;
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        NSError *error = nil;
        auto load = ^id<MTLLibrary>(const char *path) {
            NSError *why = nil;
            id<MTLLibrary> result = [device newLibraryWithURL:[NSURL fileURLWithPath:@(path)] error:&why];
            if (!result) fprintf(stderr, "%s\n", why.localizedDescription.UTF8String);
            return result;
        };
        auto descriptor = [MTLRenderPipelineDescriptor new];
        descriptor.vertexFunction = [load(argv[1]) newFunctionWithName:@"VSMain"];
        descriptor.fragmentFunction = [load(argv[2]) newFunctionWithName:@(argv[3])];
        if (!descriptor.vertexFunction || !descriptor.fragmentFunction) return 3;
        descriptor.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA16Float;
        descriptor.colorAttachments[1].pixelFormat = MTLPixelFormatR32Float;
        descriptor.colorAttachments[7].pixelFormat = MTLPixelFormatR32Float;
        descriptor.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;

        const auto begin = nowMilliseconds();
        if (strcmp(argv[4], "async") == 0) {
            dispatch_semaphore_t finished = dispatch_semaphore_create(0);
            __block BOOL success = NO;
            [device newRenderPipelineStateWithDescriptor:descriptor
                completionHandler:^(id<MTLRenderPipelineState> pipeline, NSError *failure) {
                    printf("callback_ms=%.3f ok=%d\n", nowMilliseconds() - begin, pipeline != nil);
                    if (!pipeline) fprintf(stderr, "%s\n", failure.localizedDescription.UTF8String);
                    success = pipeline != nil;
                    dispatch_semaphore_signal(finished);
                }];
            printf("request_ms=%.3f\n", nowMilliseconds() - begin);
            if (dispatch_semaphore_wait(finished, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC)) || !success) return 4;
        } else {
            auto pipeline = [device newRenderPipelineStateWithDescriptor:descriptor error:&error];
            printf("sync_ms=%.3f ok=%d\n", nowMilliseconds() - begin, pipeline != nil);
            if (!pipeline) {
                fprintf(stderr, "%s\n", error.localizedDescription.UTF8String);
                return 5;
            }
        }
    }
    return 0;
}
