#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <initializer_list>
#include <cstdio>
#include <cstdlib>
#import "OriginalGlassPass.inc"
static void check(bool b,const char* why){if(!b){fprintf(stderr,"%s\n",why);std::exit(1);}}
int main(){@autoreleasepool{
    auto d=MTLCreateSystemDefaultDevice();auto q=[d newCommandQueue];check(d&&q,"Metal unavailable");auto helper=[BSSOriginalGlassPass new];
    auto tex=[&](MTLPixelFormat format,NSUInteger w,NSUInteger h){
        auto td=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:w height:h mipmapped:NO];
        td.usage=MTLTextureUsageRenderTarget|MTLTextureUsageShaderRead;td.storageMode=MTLStorageModePrivate;
        return [d newTextureWithDescriptor:td];
    };
    for(NSUInteger width:{64u,128u}){
        auto hdr=tex(MTLPixelFormatRGBA16Float,width,32),dist=tex(MTLPixelFormatR32Float,width,32),depth=tex(MTLPixelFormatDepth32Float,width,32);
        auto colCopy=tex(MTLPixelFormatRGBA16Float,width,32),distCopy=tex(MTLPixelFormatR32Float,width,32);
        auto cmd=[q commandBuffer];auto clear=[MTLRenderPassDescriptor renderPassDescriptor];
        clear.colorAttachments[0].texture=hdr;clear.colorAttachments[1].texture=dist;for(int j:{0,1}){clear.colorAttachments[j].loadAction=MTLLoadActionClear;clear.colorAttachments[j].storeAction=MTLStoreActionStore;}
        clear.colorAttachments[0].clearColor=MTLClearColorMake(1.5,.25,0,1);clear.colorAttachments[1].clearColor=MTLClearColorMake(32,0,0,0);
        clear.depthAttachment.texture=depth;clear.depthAttachment.loadAction=MTLLoadActionClear;clear.depthAttachment.storeAction=MTLStoreActionStore;clear.depthAttachment.clearDepth=.7;
        [[cmd renderCommandEncoderWithDescriptor:clear] endEncoding];NSError *e=nil;__block bool called=false;
        auto draw=^BOOL(id<MTLRenderCommandEncoder>,NSError**){called=true;return YES;};
        auto rejected=[helper encodeCommand:cmd sceneHDR:hdr sceneDistance:dist hardwareDepth:depth snapshotColor:hdr snapshotDistance:distCopy draw:draw error:&e];check(!rejected&&!called&&e,"Aliased HDR accepted");
        auto focus=[helper encodeCommand:cmd sceneHDR:hdr sceneDistance:dist hardwareDepth:depth snapshotColor:colCopy snapshotDistance:distCopy draw:draw error:&e];check(focus&&called,"Pass creation failed");
        auto toCPU=[&](id<MTLTexture> t,unsigned bpp){auto b=[d newBufferWithLength:width*32*bpp options:MTLResourceStorageModeShared];auto enc=[cmd blitCommandEncoder];
            [enc copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(width,32,1) toBuffer:b destinationOffset:0 destinationBytesPerRow:width*bpp destinationBytesPerImage:width*32*bpp];[enc endEncoding];return b;};
        auto f=toCPU(focus,4),s=toCPU(distCopy,4),c=toCPU(colCopy,8);[cmd commit];[cmd waitUntilCompleted];check(cmd.status==MTLCommandBufferStatusCompleted,"GPU failed");
        for(unsigned i=0;i<32*width;i++){check(((float*)f.contents)[i]==32&&((float*)s.contents)[i]==32,"Missing seeded focus or distance snapshot");
            auto rgb=((_Float16*)c.contents)+4*i;check(rgb[0]==1.5f&&rgb[1]==.25f&&rgb[2]==0&&rgb[3]==1,"Incorrect HDR snapshot");}
        cmd=[q commandBuffer];
        clear.colorAttachments[0].clearColor=MTLClearColorMake(6,.5,0,1);clear.colorAttachments[1].clearColor=MTLClearColorMake(48,0,0,0);
        [[cmd renderCommandEncoderWithDescriptor:clear] endEncoding];
        MTLRegion r=MTLRegionMake2D(width/4,8,width/2,16);
        called=false;e=nil;
        check(![helper encodeCommand:cmd sceneHDR:hdr sceneDistance:dist hardwareDepth:depth snapshotColor:colCopy snapshotDistance:distCopy
                    copyRegion:MTLRegionMake2D(width,0,1,1) draw:draw error:&e]&&!called&&e,"Invalid copy rectangle accepted");
        focus=[helper encodeCommand:cmd sceneHDR:hdr sceneDistance:dist hardwareDepth:depth snapshotColor:colCopy snapshotDistance:distCopy
                    copyRegion:r draw:draw error:&e];check(focus&&called,"Could not encode rectangle");
        f=toCPU(focus,4);s=toCPU(distCopy,4);c=toCPU(colCopy,8);[cmd commit];[cmd waitUntilCompleted];check(cmd.status==MTLCommandBufferStatusCompleted,"GPU failed");
        for(unsigned y=0;y<32;y++)for(unsigned x=0;x<width;x++){
            auto i=y*width+x;bool in=x>=r.origin.x&&x<r.origin.x+r.size.width&&y>=8&&y<24;
            check(((float*)f.contents)[i]==48,"Cropped pass did not seed full-sized focus");
            check(((float*)s.contents)[i]==(in?48:32),"Cropped distance copy boundary");
            check(((_Float16*)c.contents)[4*i]==(in?6:1.5f),"Cropped HDR copy boundary");
        }
    }
    puts("PASS original glass full and cropped HDR/distance copies, full focus initialization, resize and invalid input rejection");
}}
