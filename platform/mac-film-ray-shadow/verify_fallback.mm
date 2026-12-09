#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import "FilmRayShadowRenderer.h"
#include <cstdio>
#include <filesystem>
namespace boo { void startupReading(const std::filesystem::path&) {} void startupAssetLoaded(const std::filesystem::path&) {} }
int main(int argc,const char* argv[]) { @autoreleasepool {
    if(argc!=3) return 2;
    id<MTLDevice> device=MTLCreateSystemDefaultDevice(); id<MTLCommandQueue> queue=[device newCommandQueue]; NSError* error=nil;
    id<MTLLibrary> lib=[device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[2])] error:&error];
    if(!device || !device.supportsRaytracing || !queue || !lib) { std::fprintf(stderr,"Missing Metal test prerequisites\n"); return 1; }
    auto shadow=[[FilmRayShadowRenderer alloc] initWithDevice:device queue:queue library:lib assetRoot:[NSURL fileURLWithPath:@(argv[1])] error:&error];
    if(shadow || ![error.localizedDescription containsString:@"Animated orchid geometry needs an updated ray-shadow acceleration structure"]) {
        std::fprintf(stderr,"Animated orchid shadow fallback was not reported: %s\n",error.localizedDescription.UTF8String ?: "none"); return 1;
    }
    std::printf("PASS: moving orchid prevents stale static ray shadows; diagnostic reason returned\n"); return 0;
} }
