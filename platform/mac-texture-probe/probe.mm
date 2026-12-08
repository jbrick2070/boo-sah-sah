#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>

#include <array>
#include <cerrno>
#include <cstdio>
#include <cstring>
#include <mach/mach.h>
#include <poll.h>
#include <spawn.h>
#include <sys/wait.h>
#include <unistd.h>

extern char** environ;

namespace {
constexpr size_t width = 640, height = 360, count = width * height;
constexpr int receiverInput = 198, receiverOutput = 199;

bool writeByte(int fd, uint8_t byte) { return write(fd, &byte, 1) == 1; }
bool readByte(int fd, uint8_t& byte) {
    pollfd pfd{fd, POLLIN, 0};
    return poll(&pfd, 1, 10000) == 1 && read(fd, &byte, 1) == 1;
}

id<MTLTexture> makeSurfaceTexture(id<MTLDevice> device, IOSurfaceRef surface) {
    MTLTextureDescriptor* desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                   width:width height:height mipmapped:NO];
    desc.storageMode = MTLStorageModeShared;
    desc.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    return [device newTextureWithDescriptor:desc iosurface:surface plane:0];
}

id<MTLComputePipelineState> makePipeline(id<MTLDevice> device, const char* libraryPath, NSString* functionName) {
    NSError* error = nil;
    NSURL* url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:libraryPath]];
    id<MTLLibrary> library = [device newLibraryWithURL:url error:&error];
    id<MTLFunction> function = [library newFunctionWithName:functionName];
    id<MTLComputePipelineState> state = function ? [device newComputePipelineStateWithFunction:function error:&error] : nil;
    if (!state) fprintf(stderr, "Metal pipeline failed: %s\n", error.localizedDescription.UTF8String ?: "missing function");
    return state;
}

bool compute(id<MTLCommandQueue> queue, id<MTLComputePipelineState> pipeline, id<MTLTexture> texture,
             id<MTLBuffer> output, uint32_t frame) {
    id<MTLCommandBuffer> command = [queue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [command computeCommandEncoder];
    if (!command || !encoder) return false;
    [encoder setComputePipelineState:pipeline];
    [encoder setTexture:texture atIndex:0];
    if (output) [encoder setBuffer:output offset:0 atIndex:0];
    else [encoder setBytes:&frame length:sizeof(frame) atIndex:0];
    [encoder dispatchThreads:MTLSizeMake(width, height, 1) threadsPerThreadgroup:MTLSizeMake(16, 16, 1)];
    [encoder endEncoding];
    [command commit];
    [command waitUntilCompleted];
    if (command.status != MTLCommandBufferStatusCompleted) {
        fprintf(stderr, "GPU command failed: %s\n", command.error.localizedDescription.UTF8String ?: "unknown error");
        return false;
    }
    return true;
}

void releasePorts(mach_port_array_t ports, mach_msg_type_number_t size) {
    for (mach_msg_type_number_t i = 0; i < size; ++i)
        if (MACH_PORT_VALID(ports[i])) mach_port_deallocate(mach_task_self(), ports[i]);
    if (ports) vm_deallocate(mach_task_self(), reinterpret_cast<vm_address_t>(ports), size * sizeof(mach_port_t));
}

int receiver(const char* libraryPath) {
    mach_port_array_t ports = nullptr;
    mach_msg_type_number_t portsCount = 0;
    kern_return_t result = mach_ports_lookup(mach_task_self(), &ports, &portsCount);
    if (result != KERN_SUCCESS || portsCount < 1 || !MACH_PORT_VALID(ports[0])) {
        fprintf(stderr, "Receiver could not obtain inherited surface right (%d)\n", result);
        return 1;
    }
    IOSurfaceRef surface = IOSurfaceLookupFromMachPort(ports[0]);
    releasePorts(ports, portsCount);
    if (!surface) { fprintf(stderr, "Receiver could not open IOSurface\n"); return 1; }
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    id<MTLCommandQueue> queue = [device newCommandQueue];
    id<MTLTexture> texture = makeSurfaceTexture(device, surface);
    id<MTLComputePipelineState> pipeline = makePipeline(device, libraryPath, @"readFrame");
    id<MTLBuffer> buffer = [device newBufferWithLength:count * 4 options:MTLResourceStorageModeShared];
    if (!device || !queue || !texture || !pipeline || !buffer) {
        fprintf(stderr, "Receiver Metal setup failed\n"); CFRelease(surface); return 1;
    }
    if (!writeByte(receiverOutput, 'R')) { CFRelease(surface); return 1; }
    for (uint8_t frame = 0; frame < 3; ++frame) {
        uint8_t received = 255;
        if (!readByte(receiverInput, received) || received != frame || !compute(queue, pipeline, texture, buffer, frame)) {
            fprintf(stderr, "Receiver synchronization or GPU read failed on frame %u\n", frame);
            CFRelease(surface); return 1;
        }
        const auto* pixels = static_cast<const uint8_t*>(buffer.contents);
        for (size_t y = 0; y < height; ++y) {
            for (size_t x = 0; x < width; ++x) {
                const size_t i = (y * width + x) * 4;
                const std::array<uint8_t, 4> expected{uint8_t((x + frame * 37) & 255),
                    uint8_t((y + frame * 53) & 255), uint8_t(((x ^ y) + frame * 71) & 255), 255};
                if (std::memcmp(pixels + i, expected.data(), 4) != 0) {
                    fprintf(stderr, "Pixel mismatch at %zu,%zu frame %u\n", x, y, frame);
                    CFRelease(surface); return 1;
                }
            }
        }
        if (!writeByte(receiverOutput, frame)) { CFRelease(surface); return 1; }
    }
    CFRelease(surface);
    return 0;
}

int producer(const char* executable, const char* libraryPath) {
    const size_t rowBytes = IOSurfaceAlignProperty(kIOSurfaceBytesPerRow, width * 4);
    NSDictionary* properties = @{(__bridge NSString*)kIOSurfaceWidth: @(width),
                                 (__bridge NSString*)kIOSurfaceHeight: @(height),
                                 (__bridge NSString*)kIOSurfaceBytesPerElement: @4,
                                 (__bridge NSString*)kIOSurfaceBytesPerRow: @(rowBytes),
                                 (__bridge NSString*)kIOSurfaceAllocSize: @(rowBytes * height),
                                 (__bridge NSString*)kIOSurfacePixelFormat: @(0x52474241u)};
    IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)properties);
    if (!surface) { fprintf(stderr, "Could not create IOSurface\n"); return 1; }
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    id<MTLCommandQueue> queue = [device newCommandQueue];
    id<MTLTexture> texture = makeSurfaceTexture(device, surface);
    id<MTLComputePipelineState> pipeline = makePipeline(device, libraryPath, @"writeFrame");
    if (!device || !queue || !texture || !pipeline) { fprintf(stderr, "Producer Metal setup failed\n"); CFRelease(surface); return 1; }

    int toChild[2], fromChild[2];
    if (pipe(toChild) || pipe(fromChild)) { perror("pipe"); CFRelease(surface); return 1; }
    mach_port_t port = IOSurfaceCreateMachPort(surface);
    mach_port_array_t saved = nullptr;
    mach_msg_type_number_t savedCount = 0;
    kern_return_t result = mach_ports_lookup(mach_task_self(), &saved, &savedCount);
    if (!MACH_PORT_VALID(port) || result != KERN_SUCCESS || mach_ports_register(mach_task_self(), &port, 1) != KERN_SUCCESS) {
        fprintf(stderr, "Could not register private surface right for child\n"); CFRelease(surface); return 1;
    }
    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_adddup2(&actions, toChild[0], receiverInput);
    posix_spawn_file_actions_adddup2(&actions, fromChild[1], receiverOutput);
    posix_spawn_file_actions_addclose(&actions, toChild[1]);
    posix_spawn_file_actions_addclose(&actions, fromChild[0]);
    char* args[] = {const_cast<char*>(executable), const_cast<char*>("--receiver"), const_cast<char*>(libraryPath), nullptr};
    pid_t child = 0;
    int spawnResult = posix_spawn(&child, executable, &actions, nullptr, args, environ);
    posix_spawn_file_actions_destroy(&actions);
    mach_ports_register(mach_task_self(), saved, savedCount);
    releasePorts(saved, savedCount);
    mach_port_deallocate(mach_task_self(), port);
    close(toChild[0]); close(fromChild[1]);
    if (spawnResult) { fprintf(stderr, "Receiver spawn failed: %s\n", strerror(spawnResult)); CFRelease(surface); return 1; }
    uint8_t reply = 0;
    bool ok = readByte(fromChild[0], reply) && reply == 'R';
    for (uint8_t frame = 0; ok && frame < 3; ++frame) {
        ok = compute(queue, pipeline, texture, nil, frame) && writeByte(toChild[1], frame)
             && readByte(fromChild[0], reply) && reply == frame;
    }
    close(toChild[1]); close(fromChild[0]);
    int status = 0;
    if (waitpid(child, &status, 0) != child || !WIFEXITED(status) || WEXITSTATUS(status) != 0) ok = false;
    CFRelease(surface);
    if (!ok) { fprintf(stderr, "Cross-process texture exchange failed\n"); return 1; }
    printf("PASS on %s: 3 GPU-written 640x360 RGBA8 frames shared via private IOSurface Mach right; receiver GPU verified all 691200 pixels\n", device.name.UTF8String);
    return 0;
}
}

int main(int argc, char** argv) {
    @autoreleasepool {
        if (argc == 3 && std::strcmp(argv[1], "--receiver") == 0) return receiver(argv[2]);
        if (argc == 2) return producer(argv[0], argv[1]);
        fprintf(stderr, "Usage: texture-probe LIBRARY\n"); return 2;
    }
}
