#pragma once
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <xpc/xpc.h>

// Both sides use the same raw 32 bits per pixel, including the two alpha bits.
// The IOSurface is untagged. Core Video's 'w30r' would imply wide-gamut range
// with two ignored bits. The explicit Metal format travels in the open message.
enum { BSSCleanOpen = 1, BSSCleanFrame, BSSCleanReset };
enum { BSSCleanMaxDimension = 8192, BSSCleanDigestBytes = 32 };
static const MTLPixelFormat BSSCleanFormat = MTLPixelFormatRGB10A2Unorm;

static inline id<MTLTexture> BSSCleanTexture(id<MTLDevice> device, IOSurfaceRef surface) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:BSSCleanFormat
        width:IOSurfaceGetWidth(surface) height:IOSurfaceGetHeight(surface) mipmapped:NO];
    d.storageMode = MTLStorageModeShared;
    d.usage = MTLTextureUsageShaderRead;
    return [device newTextureWithDescriptor:d iosurface:surface plane:0];
}
