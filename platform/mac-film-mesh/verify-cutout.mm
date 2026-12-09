#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <array>
#include <cmath>
#include <cstdio>
#include <stdexcept>
#include <simd/simd.h>

namespace {
constexpr NSUInteger kSize = 64;
struct Vertex {
    simd_float4 positionMaterial, normalPart, uvThicknessRoughness, tangentSign;
};
struct Uniforms {
    simd_float4 model0, model1, model2, eyeFov, rightAspect, up, forward;
    uint32_t materialOptions;
};
struct Pass {
    NSString* name;
    unsigned hdrAttachments;
    bool distance;
};

void require(bool condition, const char* message) {
    if (!condition) throw std::runtime_error(message ? message : "Metal test error");
}

id<MTLTexture> image(id<MTLDevice> device, MTLPixelFormat format, MTLTextureUsage usage) {
    auto descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:kSize height:kSize mipmapped:NO];
    descriptor.storageMode = format == MTLPixelFormatDepth32Float ? MTLStorageModePrivate : MTLStorageModeShared;
    descriptor.usage = usage;
    auto texture = [device newTextureWithDescriptor:descriptor];
    require(texture, "Missing cutout render target");
    return texture;
}

void verify(id<MTLDevice> device, id<MTLLibrary> library, id<MTLCommandQueue> queue, Pass mode,
            id<MTLTexture> material, id<MTLTexture> sceneDepth, id<MTLSamplerState> sampler,
            id<MTLDepthStencilState> depthState) {
    auto descriptor = [MTLRenderPipelineDescriptor new];
    descriptor.vertexFunction = [library newFunctionWithName:@"filmMeshVertex"];
    descriptor.fragmentFunction = [library newFunctionWithName:mode.name];
    descriptor.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
    for (unsigned i = 0; i < mode.hdrAttachments; ++i) descriptor.colorAttachments[i].pixelFormat = MTLPixelFormatRGBA16Float;
    if (mode.distance) descriptor.colorAttachments[mode.hdrAttachments].pixelFormat = MTLPixelFormatR32Float;
    require(descriptor.vertexFunction && descriptor.fragmentFunction, "Missing cutout test entry point");
    NSError* error = nil;
    auto pipeline = [device newRenderPipelineStateWithDescriptor:descriptor error:&error];
    require(pipeline, error.localizedDescription.UTF8String);
    const Uniforms uniforms{{1,0,0,0},{0,1,0,0},{0,0,1,0},{0,0,0,float(M_PI_2)},
                            {1,0,0,1},{0,1,0,0},{0,0,1,0},7};
    id<MTLTexture> color[] { image(device, MTLPixelFormatRGBA16Float, MTLTextureUsageRenderTarget),
                             image(device, MTLPixelFormatRGBA16Float, MTLTextureUsageRenderTarget) };
    auto depth = image(device, MTLPixelFormatDepth32Float, MTLTextureUsageRenderTarget);
    auto distance = image(device, MTLPixelFormatR32Float, MTLTextureUsageRenderTarget);
    auto depthCopy = [device newBufferWithLength:kSize*kSize*sizeof(float) options:MTLResourceStorageModeShared];
    require(depthCopy, "Missing cutout depth readback");

    for (const uint32_t slice : {28u, 29u, 36u}) {
        auto v = [&](float x, float y, float u) -> Vertex {
            return {{x,y,2,float(slice)}, {0,0,-1,0}, {u,0.5f,0,0}, {1,0,0,1}};
        };
        const Vertex quad[]{v(-1.8f,-1.8f,0),v(1.8f,-1.8f,1),v(-1.8f,1.8f,0),
                            v(-1.8f,1.8f,0),v(1.8f,-1.8f,1),v(1.8f,1.8f,1)};
        auto vertexBuffer = [device newBufferWithBytes:quad length:sizeof(quad) options:MTLResourceStorageModeShared];
        require(vertexBuffer, "Missing cutout quad");
        auto pass = [MTLRenderPassDescriptor renderPassDescriptor];
        for (unsigned i = 0; i < mode.hdrAttachments + unsigned(mode.distance); ++i) {
            auto a = pass.colorAttachments[i];
            a.texture = i < mode.hdrAttachments ? color[i] : distance;
            a.loadAction = MTLLoadActionClear;
            a.storeAction = MTLStoreActionStore;
            a.clearColor = MTLClearColorMake(i < mode.hdrAttachments ? 0 : 999, 0, 0, 0);
        }
        pass.depthAttachment.texture = depth;
        pass.depthAttachment.loadAction = MTLLoadActionClear;
        pass.depthAttachment.storeAction = MTLStoreActionStore;
        pass.depthAttachment.clearDepth = 1;
        auto command = [queue commandBuffer];
        auto encoder = [command renderCommandEncoderWithDescriptor:pass];
        require(encoder, "Missing cutout render encoder");
        [encoder setRenderPipelineState:pipeline];
        [encoder setDepthStencilState:depthState];
        [encoder setVertexBuffer:vertexBuffer offset:0 atIndex:0];
        [encoder setVertexBytes:&uniforms length:sizeof(uniforms) atIndex:1];
        [encoder setFragmentBytes:&uniforms length:sizeof(uniforms) atIndex:1];
        [encoder setFragmentTexture:material atIndex:0];
        [encoder setFragmentTexture:sceneDepth atIndex:1];
        [encoder setFragmentTexture:material atIndex:2];
        [encoder setFragmentTexture:material atIndex:3];
        [encoder setFragmentSamplerState:sampler atIndex:0];
        [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        [encoder endEncoding];

        auto blit = [command blitCommandEncoder];
        [blit copyFromTexture:depth sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
                   sourceSize:MTLSizeMake(kSize,kSize,1) toBuffer:depthCopy destinationOffset:0
        destinationBytesPerRow:kSize*sizeof(float) destinationBytesPerImage:kSize*kSize*sizeof(float)];
        [blit endEncoding];
        [command commit];
        [command waitUntilCompleted];
        require(command.status == MTLCommandBufferStatusCompleted, command.error.localizedDescription.UTF8String);

        const auto* z = static_cast<const float*>(depthCopy.contents);
        const NSUInteger xPositions[]{10,24,39,53};
        for (unsigned i = 0; i < 4; ++i) {
            const MTLRegion pixel = MTLRegionMake2D(xPositions[i],15,1,1);
            const bool covered = slice == 28u || i >= 2;
            require((z[15*kSize + xPositions[i]] < 1) == covered, "Cutout depth coverage differs");
            for (unsigned rt = 0; rt < mode.hdrAttachments; ++rt) {
                uint16_t rgba[4];
                [color[rt] getBytes:rgba bytesPerRow:sizeof(rgba) fromRegion:pixel mipmapLevel:0];
                require(rgba[3] == (covered ? 0x3c00 : 0), "Cutout color coverage differs");
            }
            if (mode.distance) {
                float d;
                [distance getBytes:&d bytesPerRow:sizeof(d) fromRegion:pixel mipmapLevel:0];
                require((d < 999) == covered, "Cutout distance coverage differs");
            }
        }
    }
    std::printf("PASS %s: source threshold, both cutout slices, opaque control and attachment coverage\n", mode.name.UTF8String);
}
} // namespace

int main(int argc, const char** argv) {
    if (argc != 2) return 2;
    @autoreleasepool {
        try {
            auto device = MTLCreateSystemDefaultDevice();
            auto queue = [device newCommandQueue];
            NSError* error = nil;
            auto library = [device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:&error];
            require(queue && library, error.localizedDescription.UTF8String);
            auto descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:8 height:1 mipmapped:NO];
            descriptor.textureType = MTLTextureType2DArray;
            descriptor.arrayLength = 42;
            descriptor.storageMode = MTLStorageModeShared;
            descriptor.usage = MTLTextureUsageShaderRead;
            auto material = [device newTextureWithDescriptor:descriptor];
            const uint8_t alpha[]{0,0,112,112,113,113,255,255};
            std::array<uint8_t,32> albedo;
            for (unsigned j = 0; j < 8; ++j) { albedo[j*4]=128; albedo[j*4+1]=128; albedo[j*4+2]=128; albedo[j*4+3]=alpha[j]; }
            for (NSUInteger slice : {28u,29u,36u}) {
                [material replaceRegion:MTLRegionMake2D(0,0,8,1) mipmapLevel:0 slice:slice withBytes:albedo.data()
                             bytesPerRow:albedo.size() bytesPerImage:albedo.size()];
            }
            auto sceneDepth = image(device, MTLPixelFormatR32Float, MTLTextureUsageShaderRead);
            std::array<float,kSize*kSize> far;
            far.fill(999);
            [sceneDepth replaceRegion:MTLRegionMake2D(0,0,kSize,kSize) mipmapLevel:0
                            withBytes:far.data() bytesPerRow:kSize*sizeof(float)];
            auto samplerDesc = [MTLSamplerDescriptor new];
            samplerDesc.minFilter = samplerDesc.magFilter = MTLSamplerMinMagFilterLinear;
            samplerDesc.mipFilter = MTLSamplerMipFilterLinear;
            samplerDesc.sAddressMode = samplerDesc.tAddressMode = MTLSamplerAddressModeRepeat;
            auto sampler = [device newSamplerStateWithDescriptor:samplerDesc];
            auto depthDesc = [MTLDepthStencilDescriptor new];
            depthDesc.depthCompareFunction = MTLCompareFunctionLess;
            depthDesc.depthWriteEnabled = YES;
            auto depthState = [device newDepthStencilStateWithDescriptor:depthDesc];
            require(material && sampler && depthState, "Missing cutout test resources");
            for (const Pass mode : {Pass{@"filmMeshFragment",1,false}, Pass{@"filmMeshOccludedFragment",1,true},
                                    Pass{@"splitFilmLighting",2,true}}) {
                verify(device,library,queue,mode,material,sceneDepth,sampler,depthState);
            }
            return 0;
        } catch (const std::exception& error) {
            std::fprintf(stderr, "Cutout coverage failed: %s\n", error.what());
            return 1;
        }
    }
}
