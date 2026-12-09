#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include "boo/baked_cloth.hpp"
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <simd/simd.h>
#include <stdexcept>

namespace {
constexpr unsigned width = 64;
using boo::BmeshVertex;

void check(bool value, const char* reason) {
    if (!value) throw std::runtime_error(reason ? reason : "Metal failure");
}

struct View {
    simd_float4 origin, right, up, forward;
};

simd_float3 xyz(const float (&v)[4]) {
    return simd_make_float3(v[0], v[1], v[2]);
}

View patchView(std::span<const BmeshVertex> vertices, std::span<const uint32_t> indices) {
    float best = -1.f;
    View view{};
    for (size_t i = 0; i < indices.size(); i += 3) {
        const auto& vertex = vertices[indices[i]];
        // Center on an interior patch with room to test both shaded sides.
        const float u = vertex.uvThicknessRoughness[0];
        const float v = vertex.uvThicknessRoughness[1];
        if (u < .3f || u > .8f || v < .25f || v > .75f) continue;
        const auto a = xyz(vertex.positionMaterial);
        const auto b = xyz(vertices[indices[i + 1]].positionMaterial);
        const auto c = xyz(vertices[indices[i + 2]].positionMaterial);
        const auto area = simd_cross(b - a, c - a);
        const float score = simd_length_squared(area);
        if (score < 1e-12f || score <= best) continue;
        const auto forward = -simd_normalize(area);
        const auto right = simd_normalize(b - a);
        const auto up = simd_cross(forward, right);
        const auto eye = (a + b + c) / 3.f - forward;
        view = {simd_make_float4(eye, 0.f), simd_make_float4(right, .09f),
                simd_make_float4(up, .09f), simd_make_float4(forward, 2.f)};
        best = score;
    }
    check(best > 0, "No cloth patch in the authored part");
    return view;
}

class MetalProbe {
    id<MTLDevice> device_;
    id<MTLCommandQueue> queue_;
    id<MTLRenderPipelineState> raster_;
    id<MTLDepthStencilState> depth_;
    id<MTLComputePipelineState> trace_;

public:
    explicit MetalProbe(const char* library) {
        device_ = MTLCreateSystemDefaultDevice();
        queue_ = [device_ newCommandQueue];
        check(device_.supportsRaytracing && queue_, "Hardware ray tracing is unavailable");
        NSError* error = nil;
        const auto lib = [device_ newLibraryWithURL:[NSURL fileURLWithPath:@(library)] error:&error];
        check(lib, error.localizedDescription.UTF8String);
        const auto r = [MTLRenderPipelineDescriptor new];
        r.vertexFunction = [lib newFunctionWithName:@"clothVertex"];
        r.fragmentFunction = [lib newFunctionWithName:@"clothFragment"];
        r.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA32Float;
        r.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
        raster_ = [device_ newRenderPipelineStateWithDescriptor:r error:&error];
        check(raster_, error.localizedDescription.UTF8String);
        const auto d = [MTLDepthStencilDescriptor new];
        d.depthCompareFunction = MTLCompareFunctionLess;
        d.depthWriteEnabled = YES;
        depth_ = [device_ newDepthStencilStateWithDescriptor:d];
        const auto function = [lib newFunctionWithName:@"traceCloth"];
        trace_ = [device_ newComputePipelineStateWithFunction:function error:&error];
        check(trace_ && depth_, error.localizedDescription.UTF8String);
        std::printf("Metal cloth device: %s\n", device_.name.UTF8String);
    }

    void compare(const boo::Bmesh& mesh, const boo::BmeshSubmesh& part,
                 const boo::BakedClothPose& pose, float time, float motion) {
        const auto vertices = pose.vertices().subspan(part.firstVertex - pose.firstVertex(), part.vertexCount);
        std::vector<uint32_t> indices;
        for (const auto index : std::span(mesh.indices).subspan(part.firstIndex, part.indexCount)) {
            check(index >= part.firstVertex && index - part.firstVertex < part.vertexCount, "Part index escaped vertex range");
            indices.push_back(index - part.firstVertex);
        }
        check(!indices.empty() && indices.size() % 3 == 0, "Invalid cloth index span");
        const View view = patchView(vertices, indices);
        const auto vb = [device_ newBufferWithBytes:vertices.data() length:vertices.size_bytes() options:MTLResourceStorageModeShared];
        const auto ib = [device_ newBufferWithBytes:indices.data() length:indices.size() * sizeof(uint32_t) options:MTLResourceStorageModeShared];

        const auto geometry = [MTLAccelerationStructureTriangleGeometryDescriptor descriptor];
        geometry.vertexBuffer = vb;
        geometry.vertexFormat = MTLAttributeFormatFloat3;
        geometry.vertexStride = sizeof(BmeshVertex);
        geometry.indexBuffer = ib;
        geometry.indexType = MTLIndexTypeUInt32;
        geometry.triangleCount = indices.size() / 3;
        geometry.opaque = YES;
        const auto desc = [MTLPrimitiveAccelerationStructureDescriptor descriptor];
        desc.geometryDescriptors = @[geometry];
        const auto sizes = [device_ accelerationStructureSizesWithDescriptor:desc];
        const auto blas = [device_ newAccelerationStructureWithSize:sizes.accelerationStructureSize];
        const auto scratch = [device_ newBufferWithLength:sizes.buildScratchBufferSize options:MTLResourceStorageModePrivate];
        check(vb && ib && blas && scratch, "Could not allocate cloth geometry");

        const auto colorSpec = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float
            width:width height:width mipmapped:NO];
        colorSpec.storageMode = MTLStorageModeShared;
        colorSpec.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderWrite;
        const auto raster = [device_ newTextureWithDescriptor:colorSpec];
        const auto ray = [device_ newTextureWithDescriptor:colorSpec];
        const auto depthSpec = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float
            width:width height:width mipmapped:NO];
        depthSpec.storageMode = MTLStorageModePrivate;
        depthSpec.usage = MTLTextureUsageRenderTarget;
        const auto depth = [device_ newTextureWithDescriptor:depthSpec];
        check(raster && ray && depth, "Could not allocate cloth textures");

        const auto command = [queue_ commandBuffer];
        const auto build = [command accelerationStructureCommandEncoder];
        check(build, "Could not encode the cloth BLAS");
        [build buildAccelerationStructure:blas descriptor:desc scratchBuffer:scratch scratchBufferOffset:0];
        [build endEncoding];
        const auto pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = raster;
        pass.colorAttachments[0].loadAction = MTLLoadActionClear;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        pass.depthAttachment.texture = depth;
        pass.depthAttachment.loadAction = MTLLoadActionClear;
        pass.depthAttachment.clearDepth = 1.0;
        const auto draw = [command renderCommandEncoderWithDescriptor:pass];
        check(draw, "Could not encode cloth raster");
        [draw setRenderPipelineState:raster_];
        [draw setDepthStencilState:depth_];
        [draw setVertexBuffer:vb offset:0 atIndex:0];
        [draw setVertexBytes:&view length:sizeof(view) atIndex:1];
        [draw drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:indices.size() indexType:MTLIndexTypeUInt32
                          indexBuffer:ib indexBufferOffset:0];
        [draw endEncoding];
        const auto trace = [command computeCommandEncoder];
        check(trace, "Could not encode cloth rays");
        [trace setComputePipelineState:trace_];
        [trace setAccelerationStructure:blas atBufferIndex:0];
        [trace setBuffer:vb offset:0 atIndex:1];
        [trace setBuffer:ib offset:0 atIndex:2];
        [trace setBytes:&view length:sizeof(view) atIndex:3];
        [trace setTexture:ray atIndex:0];
        [trace dispatchThreads:MTLSizeMake(width, width, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        [trace endEncoding];
        [command commit];
        [command waitUntilCompleted];
        check(command.status == MTLCommandBufferStatusCompleted, command.error.localizedDescription.UTF8String);

        std::array<simd_float4, width * width> a, b;
        const auto region = MTLRegionMake2D(0, 0, width, width);
        [raster getBytes:a.data() bytesPerRow:width * sizeof(a.front()) fromRegion:region mipmapLevel:0];
        [ray getBytes:b.data() bytesPerRow:width * sizeof(b.front()) fromRegion:region mipmapLevel:0];
        unsigned shared = 0, coverageDifference = 0, normalDifference = 0;
        float maxDistance = 0.f, maxNormal = 0.f;
        for (size_t i = 0; i < a.size(); ++i) {
            const bool rasterHit = a[i].w > 0, rayHit = b[i].w > 0;
            coverageDifference += rasterHit != rayHit;
            if (!rasterHit || !rayHit) continue;
            ++shared;
            maxDistance = std::max(maxDistance, std::fabs(a[i].w - b[i].w));
            const float normalError = simd_length(a[i].xyz - b[i].xyz);
            maxNormal = std::max(maxNormal, normalError);
            normalDifference += normalError > .01f;
        }
        std::printf("Metal part=%u t=%.3f motion=%.3f shared=%u coverageDiff=%u normalDiff=%u maxDepth=%.7f maxNormal=%.7f gpuMs=%.3f\n",
                    part.part, time, motion, shared, coverageDifference, normalDifference, maxDistance,
                    maxNormal, (command.GPUEndTime - command.GPUStartTime) * 1000.0);
        check(shared > 2048 && coverageDifference <= 8 && maxDistance < .001f && normalDifference <= 8,
              "Cloth raster and ray patches did not agree");
    }
};
}

void verifyMetalCloth(const char* library, const boo::Bmesh& mesh, const boo::BmeshSubmesh& part,
                      const boo::BakedClothPose& pose, float time, float motion) {
    @autoreleasepool {
        static MetalProbe test(library);
        test.compare(mesh, part, pose, time, motion);
    }
}
