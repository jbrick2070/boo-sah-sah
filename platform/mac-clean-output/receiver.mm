#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#include "CleanProtocol.h"
#include "CleanIO.hpp"
#include <algorithm>
#include <cstdio>
#include <cstring>
#include <mach/mach.h>
#include <unistd.h>
static void releasePorts(mach_port_array_t ports,mach_msg_type_number_t n) {
    for(mach_msg_type_number_t i=0;i<n;++i) if(MACH_PORT_VALID(ports[i])) mach_port_deallocate(mach_task_self(),ports[i]);
    if(ports) vm_deallocate(mach_task_self(),reinterpret_cast<vm_address_t>(ports),n*sizeof(mach_port_t));
}
int main(int argc,char** argv) { @autoreleasepool {
    if(argc<2 || std::strcmp(argv[1],"--clean-receiver")) { std::fprintf(stderr,"Private spawned receiver only\n"); return 2; }
    NSString* dump=nil; bool disconnectBeforeAck=false; unsigned stallMs=0;
    for(int i=2;i<argc;++i) {
        if(!std::strcmp(argv[i],"--dump-dir") && i+1<argc) dump=[NSString stringWithUTF8String:argv[++i]];
        else if(!std::strcmp(argv[i],"--disconnect-before-ack")) disconnectBeforeAck=true;
        else if(!std::strcmp(argv[i],"--stall-ms") && i+1<argc) stallMs=unsigned(std::strtoul(argv[++i],nullptr,10));
        else { std::fprintf(stderr,"Unknown receiver option\n"); return 2; }
    }
    mach_port_array_t ports=nullptr; mach_msg_type_number_t count=0;
    if(mach_ports_lookup(mach_task_self(),&ports,&count)!=KERN_SUCCESS || count<1 || !MACH_PORT_VALID(ports[0])) { std::fprintf(stderr,"No inherited surface right\n"); releasePorts(ports,count); return 1; }
    IOSurfaceRef surface=IOSurfaceLookupFromMachPort(ports[0]); releasePorts(ports,count);
    if(!surface) { std::fprintf(stderr,"Cannot open surface\n"); return 1; }
    NSUInteger width=IOSurfaceGetWidth(surface),height=IOSurfaceGetHeight(surface);
    if(!width || !height || width>8192 || height>8192 || IOSurfaceGetPixelFormat(surface)!=0x42475241u) { CFRelease(surface); return 1; }
    id<MTLDevice> device=MTLCreateSystemDefaultDevice(); id<MTLCommandQueue> queue=[device newCommandQueue];
    MTLTextureDescriptor* d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:width height:height mipmapped:NO];
    d.storageMode=MTLStorageModeShared; d.usage=MTLTextureUsageShaderRead;
    id<MTLTexture> texture=[device newTextureWithDescriptor:d iosurface:surface plane:0];
    size_t stride=(width*4+255)&~size_t(255);
    id<MTLBuffer> readback=[device newBufferWithLength:stride*height options:MTLResourceStorageModeShared];
    if(!device || !queue || !texture || !readback) { CFRelease(surface); return 1; }
    CleanMessage ready{kCleanMagic,kCleanVersion,CleanReady,0,0,1,0,uint32_t(width),uint32_t(height)};
    if(!cleanTransfer(kCleanSocketFD,&ready,sizeof(ready),true,3000)) { CFRelease(surface); return 1; }
    uint64_t generation=1,lastSequence=0;
    while(true) { @autoreleasepool {
        CleanMessage frame{};
        if(!cleanTransfer(kCleanSocketFD,&frame,sizeof(frame),false,-1)) break;
        if(frame.magic!=kCleanMagic || frame.version!=kCleanVersion || frame.width!=width || frame.height!=height) { CFRelease(surface); return 1; }
        if(frame.kind==CleanReset) {
            if(frame.generation<=generation) { CFRelease(surface); return 1; }
            generation=frame.generation;
            if(dump) { NSString* marker=[dump stringByAppendingPathComponent:[NSString stringWithFormat:@"reset_%llu",generation]]; [@"reset" writeToFile:marker atomically:YES encoding:NSUTF8StringEncoding error:nil]; }
            continue;
        }
        if(frame.kind!=CleanFrame || frame.generation!=generation || frame.sequence<=lastSequence) { CFRelease(surface); return 1; }
        if(stallMs) [NSThread sleepForTimeInterval:double(stallMs)/1000.0];
        id<MTLCommandBuffer> cb=[queue commandBuffer]; id<MTLBlitCommandEncoder> b=[cb blitCommandEncoder];
        [b copyFromTexture:texture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(width,height,1) toBuffer:readback destinationOffset:0 destinationBytesPerRow:stride destinationBytesPerImage:stride*height]; [b endEncoding];
        [cb commit]; [cb waitUntilCompleted];
        if(cb.status!=MTLCommandBufferStatusCompleted) { CFRelease(surface); return 1; }
        if(dump) {
            NSMutableData* packed=[NSMutableData dataWithLength:width*height*4];
            for(NSUInteger y=0;y<height;++y) std::memcpy(static_cast<uint8_t*>(packed.mutableBytes)+y*width*4,static_cast<const uint8_t*>(readback.contents)+y*stride,width*4);
            NSString* name=[NSString stringWithFormat:@"frame_%llu_%llu_%lld.bgra",frame.sequence,frame.generation,frame.filmSample];
            NSError* error=nil; if(![packed writeToFile:[dump stringByAppendingPathComponent:name] options:NSDataWritingAtomic error:&error]) { CFRelease(surface); return 1; }
        }
        lastSequence=frame.sequence;
        if(disconnectBeforeAck) { CFRelease(surface); return 0; }
        frame.kind=CleanAck;
        if(!cleanTransfer(kCleanSocketFD,&frame,sizeof(frame),true,3000)) break;
    }}
    CFRelease(surface); return 0;
} }
