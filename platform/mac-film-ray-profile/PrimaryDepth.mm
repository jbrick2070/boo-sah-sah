// Replay only the captured source opaque primary draws. Never used by the player.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include "../mac-film-scene-constants/MetalDraw.hpp"
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <stdexcept>
#include <string>

static void require(bool value, const char *message) {
    if (!value) throw std::runtime_error(message ? message : "Metal error");
}
int main(int argc, char **argv) {
    @autoreleasepool { try {
        require(argc == 4, "PrimaryDepth packet raster.metallib output.r32");
        NSString *dir = @(argv[1]);
        auto file = [&](NSString *name) {
            NSData *data = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:name]];
            require(data.length != 0, name.UTF8String); return data;
        };
        NSDictionary *meta = [NSJSONSerialization JSONObjectWithData:file(@"meta.json") options:0 error:nil];
        NSUInteger w = [meta[@"width"] unsignedIntegerValue], h = [meta[@"height"] unsignedIntegerValue];
        require(w && h && w<=16384 && h<=16384, "Invalid dimensions");
        auto device = MTLCreateSystemDefaultDevice(); NSError *err=nil;
        auto lib = [device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[2])] error:&err];
        require(lib, err.localizedDescription.UTF8String);
        auto pd = [MTLRenderPipelineDescriptor new];pd.vertexFunction=[lib newFunctionWithName:@"VSMain"];
        pd.depthAttachmentPixelFormat=MTLPixelFormatDepth32Float;
        auto pso=[device newRenderPipelineStateWithDescriptor:pd error:&err];require(pso,err.localizedDescription.UTF8String);
        auto td=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float width:w height:h mipmapped:NO];
        td.usage=MTLTextureUsageRenderTarget;td.storageMode=MTLStorageModePrivate;
        auto target=[device newTextureWithDescriptor:td];require(target,"Depth allocation failed");
        auto pass=[MTLRenderPassDescriptor renderPassDescriptor];
        pass.depthAttachment.texture=target;pass.depthAttachment.clearDepth=1;pass.depthAttachment.loadAction=MTLLoadActionClear;
        pass.depthAttachment.storeAction=MTLStoreActionStore;
        auto dd=[MTLDepthStencilDescriptor new];dd.depthWriteEnabled=YES;dd.depthCompareFunction=MTLCompareFunctionLessEqual;
        auto queue=[device newCommandQueue];auto cmd=[queue commandBuffer];auto en=[cmd renderCommandEncoderWithDescriptor:pass];
        [en setRenderPipelineState:pso];[en setDepthStencilState:[device newDepthStencilStateWithDescriptor:dd]];
        [en setCullMode:MTLCullModeNone];[en setFrontFacingWinding:MTLWindingClockwise];
        auto scene=file(@"scene.bin");require(scene.length==160,"Scene layout drift");
        [en setVertexBytes:scene.bytes length:scene.length atIndex:0];
        unsigned slot=2;
        for(NSString *name in @[@"instances.bin",@"offsets.bin",@"vertices.bin",@"indices.bin"]) {
            auto bytes=file(name);auto buf=[device newBufferWithBytes:bytes.bytes length:bytes.length options:MTLResourceStorageModeShared];
            require(buf,"Buffer allocation failed");[en setVertexBuffer:buf offset:0 atIndex:slot++];
        }
        using Draw = boo::mac::MetalDraw;
        auto kit=file(@"kit.bin");require(kit.length==16,"Kit layout drift");Draw draw;memcpy(draw.kit,kit.bytes,16);
        auto records=file(@"draws.bin");require(records.length==[meta[@"draws"] unsignedIntegerValue]*12,"Invalid draw records");
        const auto* p=static_cast<const uint32_t*>(records.bytes);
        for(NSUInteger i=0;i<records.length/12;i++,p+=3) {
            require(p[1] && p[2] && uint64_t(p[0])+p[1]<=[meta[@"instances"] unsignedIntegerValue],"Invalid draw range");
            draw.base=p[0];[en setVertexBytes:&draw length:sizeof draw atIndex:1];
            [en drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:p[2] instanceCount:p[1]];
        }
        [en endEncoding];NSUInteger row=w*4,pitch=(row+255)&~NSUInteger(255);
        auto buf=[device newBufferWithLength:pitch*h options:MTLResourceStorageModeShared];require(buf,"No readback buffer");
        auto blit=[cmd blitCommandEncoder];[blit copyFromTexture:target sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
            sourceSize:MTLSizeMake(w,h,1) toBuffer:buf destinationOffset:0 destinationBytesPerRow:pitch destinationBytesPerImage:pitch*h];
        [blit endEncoding];[cmd commit];[cmd waitUntilCompleted];
        require(cmd.status==MTLCommandBufferStatusCompleted,cmd.error.localizedDescription.UTF8String);
        NSMutableData *out=[NSMutableData dataWithCapacity:row*h];
        for(NSUInteger y=0;y<h;y++)[out appendBytes:(const char*)buf.contents+y*pitch length:row];
        require([out writeToFile:@(argv[3]) atomically:YES],"Cannot write depth file");return 0;
    } catch(const std::exception &e){fprintf(stderr,"%s\n",e.what());return 1;} }
}
