#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include "Cases.hpp"

static void check(bool condition, const char *reason) {
    if (!condition) throw std::runtime_error(reason ? reason : "Metal failure");
}

int main(int argc, char **argv) {
    @autoreleasepool { try {
        check(argc==4, "metal <library> <cases> <results>");
        const auto cases = surface::load(argv[2]);
        auto device = MTLCreateSystemDefaultDevice();
        auto queue = [device newCommandQueue];
        check(device.supportsRaytracing && queue, "Metal ray tracing unavailable");
        NSError *error = nil;
        auto library = [device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:&error];
        auto function = [library newFunctionWithName:@"surfaceQuery"];
        check(function, error.localizedDescription.UTF8String);
        auto pipeline = [device newComputePipelineStateWithFunction:function error:&error];
        check(pipeline, error.localizedDescription.UTF8String);

        std::ofstream results(argv[3], std::ios::binary);
        for (const auto &item : cases) {
            for (const auto variant : surface::variants) {
                auto command = [queue commandBuffer];
                auto builder = [command accelerationStructureCommandEncoder];
                check(command && builder, "No acceleration encoder");
                NSMutableArray *resources = [NSMutableArray new];
                auto build = [&](MTLAccelerationStructureDescriptor *descriptor) {
                    auto size = [device accelerationStructureSizesWithDescriptor:descriptor];
                    auto as = [device newAccelerationStructureWithSize:size.accelerationStructureSize];
                    auto scratch = [device newBufferWithLength:size.buildScratchBufferSize options:MTLResourceStorageModePrivate];
                    check(as && scratch, "Acceleration allocation failed");
                    [resources addObject:scratch];
                    [builder buildAccelerationStructure:as descriptor:descriptor scratchBuffer:scratch scratchBufferOffset:0];
                    return as;
                };
                NSMutableArray<id<MTLAccelerationStructure>> *bottom = [NSMutableArray new];
                std::array<MTLAccelerationStructureUserIDInstanceDescriptor,2> instances{};
                for (unsigned i=0; i<variant.count; ++i) {
                    const unsigned id = variant.first ^ i;
                    const auto points = surface::triangle(item, id, variant.separated);
                    auto vb = [device newBufferWithBytes:points.data() length:sizeof(points) options:MTLResourceStorageModeShared];
                    check(vb, "Vertex buffer allocation failed");
                    [resources addObject:vb];
                    auto primitive = [MTLAccelerationStructureTriangleGeometryDescriptor descriptor];
                    primitive.vertexBuffer = vb; primitive.vertexStride = 12;
                    primitive.triangleCount = 1; primitive.opaque = YES;
                    auto desc = [MTLPrimitiveAccelerationStructureDescriptor descriptor];
                    desc.geometryDescriptors = @[primitive];
                    [bottom addObject:build(desc)];
                    auto &entry = instances[i];
                    entry.accelerationStructureIndex = i;
                    entry.userID = item.userIDs[id];
                    entry.mask = 1;
                    entry.options = MTLAccelerationStructureInstanceOptionDisableTriangleCulling;
                    for (unsigned axis=0;axis<3;++axis) entry.transformationMatrix.columns[axis].elements[axis]=1.f;
                }
                auto buffer = [device newBufferWithBytes:instances.data() length:sizeof(instances) options:MTLResourceStorageModeShared];
                check(buffer, "Instance buffer allocation failed");
                auto top = [MTLInstanceAccelerationStructureDescriptor descriptor];
                top.instanceDescriptorType = MTLAccelerationStructureInstanceDescriptorTypeUserID;
                top.instancedAccelerationStructures = bottom; top.instanceCount = variant.count;
                top.instanceDescriptorBuffer = buffer;
                auto scene = build(top);
                [builder endEncoding];

                auto output = [device newBufferWithLength:sizeof(surface::Hit) options:MTLResourceStorageModeShared];
                auto query = [command computeCommandEncoder];
                check(output && query, "Query allocation failed");
                [query setComputePipelineState:pipeline];
                for (id<MTLAccelerationStructure> as in bottom) [query useResource:as usage:MTLResourceUsageRead];
                [query setAccelerationStructure:scene atBufferIndex:0];
                [query setBytes:item.ray length:sizeof(item.ray) atIndex:1];
                [query setBuffer:output offset:0 atIndex:2];
                [query dispatchThreadgroups:MTLSizeMake(1,1,1) threadsPerThreadgroup:MTLSizeMake(1,1,1)];
                [query endEncoding];
                [command commit]; [command waitUntilCompleted];
                check(command.status==MTLCommandBufferStatusCompleted, command.error.localizedDescription.UTF8String);
                results.write(static_cast<const char *>(output.contents), sizeof(surface::Hit));
            }
        }
        check(bool(results), "Could not write Metal ray results");
        printf("Metal on %s completed six triangle pairs and six variants each\n", device.name.UTF8String);
        return 0;
    } catch (const std::exception &e) { fprintf(stderr, "%s\n", e.what()); return 1; } }
}
