#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <Syphon/Syphon.h>
#import <mach/mach.h>
#include <vector>
#include <unistd.h>
static NSArray *ports(void) {
    mach_port_array_t p = nullptr; mach_msg_type_number_t n = 0;
    if (mach_ports_lookup(mach_task_self(), &p, &n) != KERN_SUCCESS) return nil;
    NSMutableArray *a = [NSMutableArray array];
    for (unsigned i=0; i<n; ++i) { [a addObject:@(p[i])]; if (MACH_PORT_VALID(p[i])) mach_port_deallocate(mach_task_self(), p[i]); }
    if (p) vm_deallocate(mach_task_self(), (vm_address_t)p, n*sizeof(mach_port_t));
    return a;
}
static void spin(double s) { [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]]; }
int main(int argc, char **argv) { @autoreleasepool {
    if (argc != 3) return 2;
    NSString *name=[NSString stringWithUTF8String:argv[2]];
    auto before=ports();
    id<MTLDevice> dev=MTLCreateSystemDefaultDevice(); if (!dev) return 3;
    id<MTLCommandQueue> q=[dev newCommandQueue];
    if (strcmp(argv[1],"server")==0) {
      SyphonMetalServer *server=[[SyphonMetalServer alloc] initWithName:name device:dev options:nil]; if(!server) return 4;
      MTLTextureDescriptor *d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:64 height:36 mipmapped:NO];
      d.storageMode=MTLStorageModeShared; d.usage=MTLTextureUsageShaderRead;
      id<MTLTexture> t=[dev newTextureWithDescriptor:d];
      std::vector<uint8_t> pixels(64*36*4);
      for (size_t y=0;y<36;y++) for(size_t x=0;x<64;x++){size_t i=(y*64+x)*4; pixels[i]=x; pixels[i+1]=y; pixels[i+2]=x^y; pixels[i+3]=255;}
      [t replaceRegion:MTLRegionMake2D(0,0,64,36) mipmapLevel:0 withBytes:pixels.data() bytesPerRow:64*4];
      for (int i=0;i<160;i++) { @autoreleasepool { id<MTLCommandBuffer> cb=[q commandBuffer]; [server publishFrameTexture:t onCommandBuffer:cb imageRegion:NSMakeRect(0,0,64,36) flipped:NO]; [cb commit]; spin(.1); } }
      [server stop]; spin(.5);
    } else {
      SyphonServerDirectory *directory=[SyphonServerDirectory sharedDirectory]; NSDictionary *desc=nil;
      for(int i=0;i<100 && !desc;i++){auto a=[directory serversMatchingName:name appName:nil]; if(a.count) desc=a.firstObject; spin(.1);}
      if(!desc){fprintf(stderr,"server discovery failed\n");return 5;}
      SyphonMetalClient *client=[[SyphonMetalClient alloc] initWithServerDescription:desc device:dev options:nil newFrameHandler:nil];
      if(!client){fprintf(stderr,"client failed\n");return 6;}
      BOOL success=NO; size_t mismatches=0;
      for(int i=0;i<100 && !success;i++) { @autoreleasepool {
        id<MTLTexture> frame=[client newFrameImage]; if(frame && frame.width==64 && frame.height==36) {
          id<MTLBuffer> b=[dev newBufferWithLength:64*36*4 options:MTLResourceStorageModeShared];
          id<MTLCommandBuffer> cb=[q commandBuffer]; id<MTLBlitCommandEncoder> e=[cb blitCommandEncoder];
          [e copyFromTexture:frame sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(64,36,1) toBuffer:b destinationOffset:0 destinationBytesPerRow:64*4 destinationBytesPerImage:64*36*4]; [e endEncoding]; [cb commit]; [cb waitUntilCompleted];
          if(cb.status != MTLCommandBufferStatusCompleted){fprintf(stderr,"GPU copy failed\n");return 7;}
          uint8_t *data=(uint8_t *)b.contents; mismatches=0;
          for(size_t y=0;y<36;y++) for(size_t x=0;x<64;x++){size_t k=(y*64+x)*4; mismatches+=(data[k]!=x)+(data[k+1]!=y)+(data[k+2]!=(x^y))+(data[k+3]!=255);}
          success=(mismatches==0);
        } spin(.1);
      }}
      [client stop]; spin(.5);
      if(!success){fprintf(stderr,"frame did not match, mismatches=%zu\n",mismatches);return 8;}
      printf("PASS: cross-process Syphon discovery and 9216-byte BGRA pattern\n");
    }
    auto after=ports(); printf("registered ports before=%s after=%s\n",before.description.UTF8String,after.description.UTF8String);
    if(!before || ![before isEqualToArray:after]) { fprintf(stderr,"registered Mach ports changed\n"); return 9; }
    return 0;
}}
