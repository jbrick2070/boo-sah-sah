#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <Syphon/Syphon.h>
#include <cerrno>
#include <cstdio>
#include <cstring>
#include <vector>
#include <unistd.h>
static void spin(double s) { [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]]; }
int main(int argc,char **argv) { @autoreleasepool {
    if(argc!=5)return 2;
    const bool expectedSandbox=strcmp(argv[3],"sandbox")==0;
    errno=0;FILE* file=fopen(argv[4],"r");const int err=errno;
    if(file)fclose(file);
    const bool denied=!file && (err==EACCES || err==EPERM);
    std::printf("ACCESS expected=%s result=%s errno=%d\n",expectedSandbox?"sandbox":"plain",file?"allowed":denied?"denied":"other",err);std::fflush(stdout);
    if(expectedSandbox?!denied:!file){std::fprintf(stderr,"Sandbox enforcement check failed\n");return 10;}
    NSString* name=[NSString stringWithUTF8String:argv[2]];
    id<MTLDevice> device=MTLCreateSystemDefaultDevice();if(!device){std::fprintf(stderr,"No Metal device\n");return 3;}
    id<MTLCommandQueue> queue=[device newCommandQueue];if(!queue)return 3;
    if(strcmp(argv[1],"server")==0){
        SyphonMetalServer* server=[[SyphonMetalServer alloc]initWithName:name device:device options:nil];
        if(!server){std::fprintf(stderr,"Server initialization failed\n");return 4;}
        std::printf("SERVER initialized\n");std::fflush(stdout);
        auto d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:64 height:36 mipmapped:NO];
        d.storageMode=MTLStorageModeShared;d.usage=MTLTextureUsageShaderRead;
        id<MTLTexture> texture=[device newTextureWithDescriptor:d];if(!texture)return 4;
        std::vector<uint8_t> pixels(64*36*4);
        for(size_t y=0;y<36;++y)for(size_t x=0;x<64;++x){auto i=(y*64+x)*4;pixels[i]=x;pixels[i+1]=y;pixels[i+2]=x^y;pixels[i+3]=255;}
        [texture replaceRegion:MTLRegionMake2D(0,0,64,36) mipmapLevel:0 withBytes:pixels.data() bytesPerRow:64*4];
        for(int i=0;i<180;i++){@autoreleasepool{
            id<MTLCommandBuffer> cb=[queue commandBuffer];if(!cb)return 4;
            [server publishFrameTexture:texture onCommandBuffer:cb imageRegion:NSMakeRect(0,0,64,36) flipped:NO];
            [cb commit];[cb waitUntilCompleted];if(cb.status!=MTLCommandBufferStatusCompleted){std::fprintf(stderr,"Server GPU command failed\n");return 4;}
            if(i==0){std::printf("SERVER first GPU publication complete\n");std::fflush(stdout);}spin(.05);
        }}
        [server stop];spin(.1);return 0;
    }
    if(strcmp(argv[1],"client")!=0)return 2;
    SyphonServerDirectory* directory=[SyphonServerDirectory sharedDirectory];NSDictionary* desc=nil;
    for(int i=0;i<100 && !desc;++i){auto servers=[directory serversMatchingName:name appName:nil];if(servers.count)desc=servers.firstObject;spin(.05);}
    if(!desc){std::fprintf(stderr,"CLIENT discovery timed out\n");return 5;}
    std::printf("CLIENT discovered\n");std::fflush(stdout);
    SyphonMetalClient* client=[[SyphonMetalClient alloc]initWithServerDescription:desc device:device options:nil newFrameHandler:nil];
    if(!client){std::fprintf(stderr,"CLIENT initialization failed\n");return 6;}
    bool success=false;size_t mismatch=0;
    for(int i=0;i<100 && !success;++i){@autoreleasepool{
        id<MTLTexture> frame=[client newFrameImage];
        if(frame && frame.width==64 && frame.height==36){
            id<MTLBuffer> bytes=[device newBufferWithLength:64*36*4 options:MTLResourceStorageModeShared];
            id<MTLCommandBuffer> cb=[queue commandBuffer];id<MTLBlitCommandEncoder> en=[cb blitCommandEncoder];
            [en copyFromTexture:frame sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(64,36,1) toBuffer:bytes destinationOffset:0 destinationBytesPerRow:64*4 destinationBytesPerImage:64*36*4];
            [en endEncoding];[cb commit];[cb waitUntilCompleted];if(cb.status!=MTLCommandBufferStatusCompleted)return 7;
            auto p=(const uint8_t*)bytes.contents;mismatch=0;
            for(size_t y=0;y<36;++y)for(size_t x=0;x<64;++x){auto i=(y*64+x)*4;mismatch+=(p[i]!=x)+(p[i+1]!=y)+(p[i+2]!=(x^y))+(p[i+3]!=255);}
            success=mismatch==0;
        }spin(.05);
    }}
    [client stop];spin(.1);
    if(!success){std::fprintf(stderr,"CLIENT frame missing or differs; mismatched bytes=%zu\n",mismatch);return 8;}
    std::printf("PASS: CLIENT matched all 9216 BGRA bytes\n");std::fflush(stdout);return 0;
}}
