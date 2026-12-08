#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include "boo/bmesh.hpp"
#include "boo/m1_scene.hpp"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <filesystem>
#include <limits>
#include <stdexcept>
#include <string>
#include <vector>

namespace boo {
void startupReading(const std::filesystem::path&) {}
void startupAssetLoaded(const std::filesystem::path&) {}
}

namespace {
struct Vec3 { float x, y, z; };
struct alignas(16) Vec4 { float x, y, z, w; };
struct Ray { Vec4 origin, direction; };
static_assert(sizeof(Vec4) == 16 && sizeof(Ray) == 32);
Vec3 operator+(Vec3 a, Vec3 b) { return {a.x+b.x, a.y+b.y, a.z+b.z}; }
Vec3 operator-(Vec3 a, Vec3 b) { return {a.x-b.x, a.y-b.y, a.z-b.z}; }
Vec3 operator*(Vec3 a, float s) { return {a.x*s, a.y*s, a.z*s}; }
float dot(Vec3 a, Vec3 b) { return a.x*b.x + a.y*b.y + a.z*b.z; }
Vec3 cross(Vec3 a, Vec3 b) { return {a.y*b.z-a.z*b.y, a.z*b.x-a.x*b.z, a.x*b.y-a.y*b.x}; }
Vec3 normalize(Vec3 a) { return a * (1.f / std::sqrt(dot(a, a))); }
Vec3 xyz(Vec4 v) { return {v.x, v.y, v.z}; }
Vec4 pack(Vec3 v) { return {v.x, v.y, v.z, 0}; }

// Independent Möller–Trumbore intersection, without Metal or GPU code.
float cpuTrace(const Ray& ray, const std::vector<Vec4>& vertices, const std::vector<uint32_t>& indices) {
    const Vec3 origin = xyz(ray.origin), direction = xyz(ray.direction);
    float nearest = std::numeric_limits<float>::infinity();
    for (size_t i = 0; i < indices.size(); i += 3) {
        const Vec3 a = xyz(vertices[indices[i]]), b = xyz(vertices[indices[i+1]]), c = xyz(vertices[indices[i+2]]);
        const Vec3 e1 = b-a, e2 = c-a, p = cross(direction, e2);
        const float determinant = dot(e1, p);
        if (std::abs(determinant) < 1e-9f) continue;
        const float inv = 1.f / determinant;
        const Vec3 t = origin-a;
        const float u = dot(t, p) * inv;
        if (u < 0.f || u > 1.f) continue;
        const Vec3 q = cross(t, e1);
        const float v = dot(direction, q) * inv;
        if (v < 0.f || u+v > 1.f) continue;
        const float distance = dot(e2, q) * inv;
        if (distance >= 0.001f && distance <= 10000.f && distance < nearest) nearest = distance;
    }
    return std::isfinite(nearest) ? nearest : -1.f;
}

void require(bool condition, const char* error) { if (!condition) throw std::runtime_error(error); }

std::vector<Ray> cameraRays(float seconds) {
    const auto camera = boo::evaluateShowCamera(boo::ShowVisualMode::FullFilm360s,
                                                static_cast<int64_t>(seconds * 48000), 48000);
    Vec3 eye{camera.eye[0], camera.eye[1], camera.eye[2]};
    Vec3 forward = normalize(Vec3{camera.target[0], camera.target[1], camera.target[2]} - eye);
    Vec3 up{camera.up[0], camera.up[1], camera.up[2]};
    Vec3 right = normalize(cross(up, forward));
    up = cross(forward, right);
    const float fov = std::tan(camera.fovYRadians * 0.5f), aspect = 16.f/9.f;
    std::vector<Ray> rays;
    for (int y = 0; y < 11; ++y) for (int x = 0; x < 19; ++x) {
        const float nx = (float(x) + 0.5f) / 19.f * 2.f - 1.f;
        const float ny = (float(y) + 0.5f) / 11.f * 2.f - 1.f;
        rays.push_back({pack(eye), pack(normalize(forward + right * (nx * aspect * fov) + up * (ny * fov)))});
    }
    return rays;
}

int run(const char* meshPath, const char* libraryPath) {
    boo::Bmesh mesh;
    std::string error;
    if (!boo::loadBmesh(meshPath, mesh, &error)) throw std::runtime_error(error);
    require(!mesh.vertices.empty() && !mesh.indices.empty() && mesh.indices.size()%3 == 0, "Invalid mesh");
    // The original full-film orchid placement for the sampled 48s and 72s times.
    float transform[12];
    const float position[3]{0.f, 5.85f, 5.5f};
    boo::writeModelTransform(transform, position, -0.10f, 0.f, 0.f, 1.05f);
    std::vector<Vec4> world;
    world.reserve(mesh.vertices.size());
    for (const auto& vertex : mesh.vertices) {
        const float* p = vertex.positionMaterial;
        world.push_back({transform[0]*p[0]+transform[1]*p[1]+transform[2]*p[2]+transform[3],
                         transform[4]*p[0]+transform[5]*p[1]+transform[6]*p[2]+transform[7],
                         transform[8]*p[0]+transform[9]*p[1]+transform[10]*p[2]+transform[11], 0.f});
    }
    std::vector<Ray> rays = cameraRays(48.f);
    auto later = cameraRays(72.f);
    rays.insert(rays.end(), later.begin(), later.end());
    std::vector<float> reference;
    reference.reserve(rays.size());
    for (const auto& ray : rays) reference.push_back(cpuTrace(ray, world, mesh.indices));
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    require(device && device.supportsRaytracing, "Metal ray tracing is unavailable");
    id<MTLCommandQueue> queue = [device newCommandQueue];
    id<MTLBuffer> vertices = [device newBufferWithBytes:world.data() length:world.size()*sizeof(Vec4) options:MTLResourceStorageModeShared];
    id<MTLBuffer> indices = [device newBufferWithBytes:mesh.indices.data() length:mesh.indices.size()*sizeof(uint32_t) options:MTLResourceStorageModeShared];
    id<MTLBuffer> inputs = [device newBufferWithBytes:rays.data() length:rays.size()*sizeof(Ray) options:MTLResourceStorageModeShared];
    id<MTLBuffer> outputs = [device newBufferWithLength:rays.size()*sizeof(float) options:MTLResourceStorageModeShared];
    require(queue && vertices && indices && inputs && outputs, "Metal buffer allocation failed");
    MTLAccelerationStructureTriangleGeometryDescriptor* triangle = [MTLAccelerationStructureTriangleGeometryDescriptor descriptor];
    triangle.vertexBuffer = vertices;
    triangle.vertexStride = sizeof(Vec4);
    triangle.indexBuffer = indices;
    triangle.indexType = MTLIndexTypeUInt32;
    triangle.triangleCount = mesh.indices.size()/3;
    MTLPrimitiveAccelerationStructureDescriptor* descriptor = [MTLPrimitiveAccelerationStructureDescriptor descriptor];
    descriptor.geometryDescriptors = @[triangle];
    MTLAccelerationStructureSizes sizes = [device accelerationStructureSizesWithDescriptor:descriptor];
    id<MTLAccelerationStructure> acceleration = [device newAccelerationStructureWithSize:sizes.accelerationStructureSize];
    id<MTLBuffer> scratch = [device newBufferWithLength:sizes.buildScratchBufferSize options:MTLResourceStorageModePrivate];
    id<MTLCommandBuffer> build = [queue commandBuffer];
    id<MTLAccelerationStructureCommandEncoder> builder = [build accelerationStructureCommandEncoder];
    require(acceleration && scratch && build && builder, "Acceleration structure allocation failed");
    [builder buildAccelerationStructure:acceleration descriptor:descriptor scratchBuffer:scratch scratchBufferOffset:0];
    [builder endEncoding];
    [build commit];
    [build waitUntilCompleted];
    require(build.status == MTLCommandBufferStatusCompleted, "Acceleration structure build failed");
    NSError* nsError = nil;
    id<MTLLibrary> library = [device newLibraryWithURL:[NSURL fileURLWithPath:[NSString stringWithUTF8String:libraryPath]] error:&nsError];
    id<MTLFunction> function = [library newFunctionWithName:@"traceOrchid"];
    id<MTLComputePipelineState> pipeline = function ? [device newComputePipelineStateWithFunction:function error:&nsError] : nil;
    require(pipeline, "Metal ray pipeline creation failed");
    id<MTLCommandBuffer> command = [queue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [command computeCommandEncoder];
    require(command && encoder, "Could not create ray command");
    [encoder setComputePipelineState:pipeline];
    [encoder setAccelerationStructure:acceleration atBufferIndex:0];
    [encoder setBuffer:inputs offset:0 atIndex:1];
    [encoder setBuffer:outputs offset:0 atIndex:2];
    [encoder dispatchThreads:MTLSizeMake(rays.size(),1,1) threadsPerThreadgroup:MTLSizeMake(32,1,1)];
    [encoder endEncoding];
    [command commit];
    [command waitUntilCompleted];
    require(command.status == MTLCommandBufferStatusCompleted, "Metal ray dispatch failed");
    const float* results = static_cast<const float*>(outputs.contents);
    size_t hits = 0, misses = 0;
    float largest = 0.f;
    for (size_t i = 0; i < rays.size(); ++i) {
        const float expected = reference[i], actual = results[i];
        if (expected < 0.f) {
            ++misses;
            if (actual != -1.f) { std::fprintf(stderr, "Ray %zu: expected miss, GPU %.7f\n", i, actual); return 1; }
        } else {
            ++hits;
            const float delta = std::abs(actual-expected);
            if (!std::isfinite(actual) || actual < 0 || delta > std::max(0.001f, expected * 0.0001f)) {
                std::fprintf(stderr, "Ray %zu: CPU %.7f, GPU %.7f, delta %.7f\n", i, expected, actual, delta); return 1;
            }
            largest = std::max(largest, delta);
        }
    }
    require(hits >= 10 && misses >= 10, "The test did not cover enough hits and misses");
    std::printf("%s | orchid CRC %08x | %zu indexed triangles | %zu rays at 48s/72s\n", device.name.UTF8String,
                mesh.sourcePayloadCrc, mesh.indices.size()/3, rays.size());
    std::printf("PASS %zu hits and %zu misses; max CPU/GPU hit distance error %.7f\n", hits, misses, largest);
    std::printf("GPU build %.3f ms; %zu-ray dispatch %.3f ms (single diagnostic runs, not film frame timing)\n",
                (build.GPUEndTime-build.GPUStartTime)*1000, rays.size(), (command.GPUEndTime-command.GPUStartTime)*1000);
    return 0;
}
}

int main(int argc, char** argv) {
    @autoreleasepool {
        if (argc != 3) { std::fprintf(stderr, "Usage: scene-ray-probe mesh.bmesh shader.metallib\n"); return 2; }
        try { return run(argv[1], argv[2]); }
        catch (const std::exception& ex) { std::fprintf(stderr, "Scene ray probe failed: %s\n", ex.what()); return 1; }
    }
}
