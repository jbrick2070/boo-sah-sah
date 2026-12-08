#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include "boo/bmesh.hpp"
#include "boo/btex.hpp"
#include <array>
#include <cstring>
#include <cmath>
#include <filesystem>
#include <iostream>
#include <vector>

// The standalone verifier has no startup progress window. The original loaders
// still perform their normal format, bounds, and CRC checks.
namespace boo {
void startupReading(const std::filesystem::path&) {}
void startupAssetLoaded(const std::filesystem::path&) {}
}

static MTLPixelFormat metalFormat(uint32_t dxgi) {
    switch (dxgi) {
        case 10: return MTLPixelFormatRGBA16Float;
        case 26: return MTLPixelFormatRG11B10Float;
        case 28: return MTLPixelFormatRGBA8Unorm;
        case 29: return MTLPixelFormatRGBA8Unorm_sRGB;
        case 35: return MTLPixelFormatRG16Unorm;
        case 83: return MTLPixelFormatBC5_RGUnorm;
        case 98: return MTLPixelFormatBC7_RGBAUnorm;
        case 99: return MTLPixelFormatBC7_RGBAUnorm_sRGB;
        default: return MTLPixelFormatInvalid;
    }
}

struct SamplePoint { uint32_t x, y, slice, mip; };

static bool verifyTexture(id<MTLDevice> device, id<MTLComputePipelineState> sampling,
                          const std::filesystem::path& path) {
    boo::Btex source;
    std::string error;
    if (!boo::loadBtex(path, source, &error)) {
        std::cerr << path << ": " << error << '\n';
        return false;
    }
    MTLPixelFormat format = metalFormat(source.dxgiFormat);
    if (format == MTLPixelFormatInvalid ||
        ((source.dxgiFormat == 83 || source.dxgiFormat == 98 || source.dxgiFormat == 99) &&
         !device.supportsBCTextureCompression)) {
        std::cerr << path << ": Metal format unsupported on this device\n";
        return false;
    }
    MTLTextureDescriptor* desc = [MTLTextureDescriptor new];
    desc.textureType = MTLTextureType2DArray;
    desc.pixelFormat = format;
    desc.width = source.width;
    desc.height = source.height;
    desc.arrayLength = source.arraySize;
    desc.mipmapLevelCount = source.mipCount;
    desc.storageMode = MTLStorageModeShared;
    desc.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> texture = [device newTextureWithDescriptor:desc];
    if (!texture) {
        std::cerr << path << ": Metal texture allocation failed\n";
        return false;
    }
    for (uint32_t slice = 0; slice < source.arraySize; ++slice) {
        for (uint32_t mip = 0; mip < source.mipCount; ++mip) {
            const auto& sub = source.subresources[slice * source.mipCount + mip];
            const auto region = MTLRegionMake2D(0, 0, sub.width, sub.height);
            const auto* expected = source.payload.data() + sub.byteOffset;
            [texture replaceRegion:region mipmapLevel:mip slice:slice withBytes:expected
                       bytesPerRow:sub.rowBytes bytesPerImage:sub.byteSize];
            std::vector<uint8_t> actual(sub.byteSize);
            [texture getBytes:actual.data() bytesPerRow:sub.rowBytes bytesPerImage:sub.byteSize
                   fromRegion:region mipmapLevel:mip slice:slice];
            if (std::memcmp(expected, actual.data(), sub.byteSize) != 0) {
                std::cerr << path << ": Metal byte mismatch at slice " << slice << " mip " << mip << '\n';
                return false;
            }
        }
    }
    // Compare actual shader reads of the uncompressed city-room atlas with
    // the original bytes, across every array slice and mip. Compressed and
    // HDR textures still require separate rendered-image comparisons.
    if (path.filename() == "city_rooms.btex") {
        if (source.dxgiFormat != 28) {
            std::cerr << path << ": expected RGBA8 city-room atlas for GPU sample check\n"; return false;
        }
        std::vector<SamplePoint> points;
        std::vector<std::array<float, 4>> expected;
        for (uint32_t slice = 0; slice < source.arraySize; ++slice) {
            for (uint32_t mip = 0; mip < source.mipCount; ++mip) {
                const auto& sub = source.subresources[slice * source.mipCount + mip];
                const uint32_t x = sub.width / 2, y = sub.height / 2;
                points.push_back({x, y, slice, mip});
                const auto* p = source.payload.data() + sub.byteOffset + y * sub.rowBytes + x * 4;
                expected.push_back({p[0] / 255.f, p[1] / 255.f, p[2] / 255.f, p[3] / 255.f});
            }
        }
        id<MTLBuffer> input = [device newBufferWithBytes:points.data()
            length:points.size() * sizeof(SamplePoint) options:MTLResourceStorageModeShared];
        id<MTLBuffer> output = [device newBufferWithLength:expected.size() * sizeof(expected[0])
            options:MTLResourceStorageModeShared];
        id<MTLCommandQueue> queue = [device newCommandQueue];
        id<MTLCommandBuffer> command = [queue commandBuffer];
        id<MTLComputeCommandEncoder> encoder = [command computeCommandEncoder];
        if (!input || !output || !queue || !command || !encoder) {
            std::cerr << path << ": could not create Metal sampling resources\n"; return false;
        }
        [encoder setComputePipelineState:sampling];
        [encoder setTexture:texture atIndex:0];
        [encoder setBuffer:input offset:0 atIndex:0];
        [encoder setBuffer:output offset:0 atIndex:1];
        [encoder dispatchThreads:MTLSizeMake(points.size(), 1, 1)
           threadsPerThreadgroup:MTLSizeMake(std::min<size_t>(32, points.size()), 1, 1)];
        [encoder endEncoding];
        [command commit];
        [command waitUntilCompleted];
        if (command.status != MTLCommandBufferStatusCompleted) {
            std::cerr << path << ": Metal sampling command failed\n"; return false;
        }
        const auto* actual = static_cast<const std::array<float, 4>*>(output.contents);
        for (size_t i = 0; i < expected.size(); ++i) {
            for (size_t c = 0; c < 4; ++c) {
                if (!std::isfinite(actual[i][c]) || std::abs(actual[i][c] - expected[i][c]) > 0.0001f) {
                    std::cerr << path << ": shader sample mismatch at slice " << points[i].slice
                              << " mip " << points[i].mip << '\n'; return false;
                }
            }
        }
        std::cout << "PASS GPU texture reads " << points.size() << " city-room slices/mips\n";
    }
    std::cout << "PASS texture " << path.filename().string() << " format=" << source.dxgiFormat
              << " slices=" << source.arraySize << " mips=" << source.mipCount << '\n';
    return true;
}

int main(int argc, char** argv) {
    @autoreleasepool {
        if (argc != 3) {
            std::cerr << "Usage: verify-assets REPOSITORY_ROOT SHADER_LIBRARY\n";
            return 2;
        }
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device) { std::cerr << "Metal device unavailable\n"; return 1; }
        NSError* error = nil;
        NSURL* libraryURL = [NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[2]]];
        id<MTLLibrary> library = [device newLibraryWithURL:libraryURL error:&error];
        id<MTLFunction> function = [library newFunctionWithName:@"readTexture"];
        id<MTLComputePipelineState> sampling = function ? [device newComputePipelineStateWithFunction:function error:&error] : nil;
        if (!sampling) { std::cerr << "Could not build Metal sampling pipeline\n"; return 1; }
        const std::filesystem::path root(argv[1]);
        const std::array<const char*, 8> requiredMeshes{
            "shenzhen_evtol.bmesh", "enamel_cathedral.bmesh", "microbial_sanctuary.bmesh",
            "shanghai_trestle.bmesh", "glass_orchid_hero.bmesh", "dawn_alcove.bmesh",
            "taipei_basin_relief.bmesh", "taipei_101_hero.bmesh"};
        const std::array<const char*, 7> requiredTextures{
            "local_probes.btex", "city_rooms.btex", "pbr_normal.btex", "pbr_ormt.btex",
            "pbr_ibl_env.btex", "ms_ggx_lut.btex", "pbr_albedo_alpha.btex"};
        size_t meshes = 0, textures = 0;
        bool ok = true;
        for (const auto* name : requiredMeshes) {
            if (!std::filesystem::is_regular_file(root / "assets/meshes" / name)) {
                std::cerr << "Missing mesh: " << name << '\n'; ok = false;
            }
        }
        for (const auto* name : requiredTextures) {
            if (!std::filesystem::is_regular_file(root / "assets/textures" / name)) {
                std::cerr << "Missing texture: " << name << '\n'; ok = false;
            }
        }
        for (const auto& entry : std::filesystem::directory_iterator(root / "assets/meshes")) {
            if (entry.path().extension() != ".bmesh") continue;
            boo::Bmesh mesh;
            std::string error;
            if (!boo::loadBmesh(entry.path(), mesh, &error)) {
                std::cerr << entry.path() << ": " << error << '\n'; ok = false;
            } else {
                std::cout << "PASS mesh " << entry.path().filename().string() << " vertices="
                          << mesh.vertices.size() << " indices=" << mesh.indices.size() << '\n';
            }
            ++meshes;
        }
        for (const auto& entry : std::filesystem::directory_iterator(root / "assets/textures")) {
            if (entry.path().extension() != ".btex") continue;
            ok = verifyTexture(device, sampling, entry.path()) && ok;
            ++textures;
        }
        std::cout << "Checked " << meshes << " meshes and " << textures << " textures on "
                  << device.name.UTF8String << '\n';
        return ok && meshes && textures ? 0 : 1;
    }
}
