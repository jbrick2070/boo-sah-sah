// Offscreen mesh fixture for the unmodified Windows SM6.0 VSMain and PSMain.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <simd/simd.h>
#include "boo/bmesh.hpp"
#include "boo/btex.hpp"
#include "../mac-film-mesh/FilmCamera.hpp"
#include "../mac-scene-evaluator/ScenePackets.hpp"
#include <algorithm>
#include <bit>
#include <cmath>
#include <filesystem>
#include <fstream>
#include <stdexcept>
#include <vector>

namespace fs = std::filesystem;
constexpr unsigned W = 320, H = 180;
using Float3 = simd_float3;
void need(bool result, const char *reason) {
    if (!result)
        throw std::runtime_error(reason ? reason : "Metal fixture operation failed");
}
Float3 xyz(const float *v) { return {v[0], v[1], v[2]}; }
struct Instance {
    float world[12], inv[12];
    uint32_t meshId, material, seed, flags;
};
static_assert(sizeof(Instance) == 112 && offsetof(Instance, meshId) == 96);
struct Scene {
    float eye[3], fov, right[3], aspect, up[3], time, forward[3], reveal;
    uint32_t width, height, act, canonical;
    float day, pulse;
    uint32_t show;
    float moodAccent, moodBloom, moodLight, moodCut;
    uint32_t audio;
    float sun[3], sunScale;
    uint32_t accum, flags;
    float jitter[2], lamp[4];
};
struct Draw {
    float kit[4];
    uint32_t base;
};
static_assert(sizeof(Scene) == 160 && offsetof(Scene, flags) == 132 && sizeof(Draw) == 20);
void set3(float *v, Float3 a) {
    for (int i = 0; i < 3; i++)
        v[i] = a[i];
}
Float3 worldPoint(const Instance &d, const float *p) {
    Float3 v{};
    for (int i = 0; i < 3; i++)
        v[i] = simd_dot(xyz(d.world + 4 * i), xyz(p)) + d.world[4 * i + 3];
    return v;
}
Instance instance(const boo::scene::Packet &packet) {
    Instance a{};
    a.meshId = packet.submesh;
    a.material = packet.material;
    a.flags = packet.part;
    need(packet.world.has_value(), "Missing source transform");
    std::copy_n(packet.world->data(), 12, a.world);
    simd_float4x4 v = matrix_identity_float4x4;
    for (unsigned r = 0; r < 3; r++)
        for (unsigned c = 0; c < 4; c++)
            v.columns[c][r] = a.world[r * 4 + c];
    const auto inv = simd_inverse(v);
    for (unsigned r = 0; r < 3; r++)
        for (unsigned c = 0; c < 4; c++)
            a.inv[r * 4 + c] = inv.columns[c][r];
    return a;
}
struct Mapspec {
    const char *file;
    NSString *name;
    uint32_t dxgi;
    MTLPixelFormat fmt;
    MTLTextureType type;
};
id<MTLTexture> mapTexture(id<MTLDevice> dev, const fs::path &assets, const Mapspec &s) {
    boo::Btex b;
    std::string why;
    if (!boo::loadBtex(assets / "textures" / s.file, b, &why))
        throw std::runtime_error(why);
    need(b.dxgiFormat == s.dxgi, "Unexpected source texture format");
    auto t = [MTLTextureDescriptor new];
    t.width = b.width;
    t.height = b.height;
    t.mipmapLevelCount = b.mipCount;
    t.pixelFormat = s.fmt;
    t.textureType = s.type;
    t.arrayLength = s.type == MTLTextureTypeCubeArray ? b.arraySize / 6 : b.arraySize;
    t.storageMode = MTLStorageModeShared;
    t.usage = MTLTextureUsageShaderRead;
    auto out = [dev newTextureWithDescriptor:t];
    need(out, "BTEX GPU allocation failed");
    for (unsigned n = 0; n < b.arraySize; n++)
        for (unsigned m = 0; m < b.mipCount; m++) {
            auto &sub = b.subresources[n * b.mipCount + m];
            [out replaceRegion:MTLRegionMake2D(0, 0, sub.width, sub.height)
                   mipmapLevel:m
                         slice:n
                     withBytes:b.payload.data() + sub.byteOffset
                   bytesPerRow:sub.rowBytes
                 bytesPerImage:sub.byteSize];
        }
    return out;
}
id<MTLTexture> tex(id<MTLDevice> d, MTLPixelFormat fmt, bool depth = false, bool small = false) {
    auto td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:fmt
                                                                 width:small ? 1 : W
                                                                height:small ? 1 : H
                                                             mipmapped:NO];
    td.usage = small ? MTLTextureUsageShaderRead : MTLTextureUsageRenderTarget;
    td.storageMode = depth ? MTLStorageModePrivate : MTLStorageModeShared;
    auto t = [d newTextureWithDescriptor:td];
    need(t, "Texture allocation failed");
    return t;
}
struct Result {
    std::vector<float> dist;
    std::vector<float> rgb;
    size_t visible = 0;
};
template <typename T> void save(const fs::path &path, const T *ptr, size_t count) {
    std::ofstream out(path, std::ios::binary);
    out.write((const char *)ptr, count * sizeof(T));
    need(bool(out), "Fixture payload write failed");
}
int main(int argc, char **argv) {
    @autoreleasepool {
        try {
            need(argc == 3, "mesh-fixture <assets> <build>");
            fs::path assets = argv[1], build = argv[2];
            auto dev = MTLCreateSystemDefaultDevice();
            auto queue = [dev newCommandQueue];
            need(dev && queue, "Metal unavailable");
            NSError *error = nil;
            auto url = [NSURL fileURLWithPath:@((build / "raster.metallib").c_str())];
            auto lib = [dev newLibraryWithURL:url error:&error];
            need(lib, error.localizedDescription.UTF8String);
            NSData *json = [NSData dataWithContentsOfFile:@((build / "metal-bindings.json").c_str())];
            NSDictionary *bindings = [NSJSONSerialization JSONObjectWithData:json
                                                                     options:0
                                                                       error:&error];
            auto slot = [&](NSString *stage, NSString *name, NSString *kind) -> NSUInteger {
                NSArray *r = bindings[stage][name];
                need(r.count == 2 && [r[0] isEqual:kind], "Missing reflected resource");
                return [r[1] unsignedIntegerValue];
            };
            auto pd = [MTLRenderPipelineDescriptor new];
            pd.vertexFunction = [lib newFunctionWithName:@"VSMain"];
            pd.fragmentFunction = [lib newFunctionWithName:@"PSMain"];
            pd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA16Float;
            for (int a : {1, 7})
                pd.colorAttachments[a].pixelFormat = MTLPixelFormatR32Float;
            pd.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
            auto pso = [dev newRenderPipelineStateWithDescriptor:pd error:&error];
            need(pso, error.localizedDescription.UTF8String);
            auto dd = [MTLDepthStencilDescriptor new];
            dd.depthCompareFunction = MTLCompareFunctionLessEqual;
            dd.depthWriteEnabled = YES;
            auto depthState = [dev newDepthStencilStateWithDescriptor:dd];
            for (auto t : {@"VSMain", @"PSMain"})
                need(bindings[t] != nil, "Stage metadata absent");
            std::string why;
            auto catalog = boo::scene::Catalog::load(assets, why);
            need(catalog.has_value(), why.c_str());
            boo::FrameContext frame{};
            frame.samplePosition = 105LL * 48000;
            frame.motionScale = 1;
            const auto camera = macfilm::filmCamera(105LL * 48000);
            Scene scene{};
            scene.fov = camera.fovYRadians;
            scene.aspect = float(W) / H;
            scene.time = 105;
            scene.width = W;
            scene.height = H;
            scene.act = 2;
            scene.reveal = camera.revealOpen01;
            scene.show = 1u | (std::min(camera.shotIndex, 7u) << 2u);
            auto f = simd_normalize(xyz(camera.target) - xyz(camera.eye));
            auto r = simd_normalize(simd_cross(xyz(camera.up), f));
            auto u = simd_cross(f, r);
            set3(scene.eye, xyz(camera.eye));
            set3(scene.forward, f);
            set3(scene.right, r);
            set3(scene.up, u);
            std::vector<Instance> inst;
            std::vector<uint32_t> offsets;
            boo::scene::Evaluation eval;
            if (!boo::scene::evaluate(*catalog, frame, camera, eval, why))
                throw std::runtime_error(why);
            const boo::Bmesh *original = nullptr;
            for (const auto &p : eval.packets)
                if (p.kit == 3 && p.actor == 0) {
                    auto &source = catalog->meshes().at(p.mesh);
                    need(source.name == "glass_orchid_hero" && p.submesh == inst.size(),
                         "Unexpected orchid packet order");
                    original = &source.data;
                    inst.push_back(instance(p));
                    offsets.push_back(p.firstIndex);
                }
            need(original && inst.size() == original->submeshes.size(),
                 "Incomplete hero orchid packet set");
            const auto &mesh = *original;
            scene.pulse = camera.emissivePulse;
            scene.moodAccent = frame.moodPaletteAccent;
            scene.moodBloom = frame.moodBloomStrength;
            scene.moodLight = frame.moodIntensity;
            scene.act = eval.activeKit;
            auto mk = [&](const void *bytes, NSUInteger len) {
                auto b = [dev newBufferWithBytes:bytes length:len options:MTLResourceStorageModeShared];
                need(b, "Buffer allocation failed");
                return b;
            };
            auto vertex = mk(mesh.vertices.data(), mesh.vertices.size() * 64),
                 index = mk(mesh.indices.data(), mesh.indices.size() * 4);
            auto instances = mk(inst.data(), inst.size() * 112),
                 first = mk(offsets.data(), offsets.size() * 4);
            uint32_t zero[64]{};
            auto dummy = mk(zero, sizeof(zero)), counter = mk(zero, sizeof(zero));
            NSDictionary *vb = @{
                @"vertices" : vertex,
                @"indices" : index,
                @"sceneInstances" : instances,
                @"meshFirstIndices" : first
            };
            NSDictionary *fb =
                @{@"verified" : counter, @"gCityLights" : dummy, @"gCityLightCells" : dummy};
            Mapspec specs[] = {
                {"pbr_albedo_alpha.btex", @"gAlbedoAlphaTex", 99, MTLPixelFormatBC7_RGBAUnorm_sRGB,
                 MTLTextureType2DArray},
                {"pbr_normal.btex", @"gNormalTex", 83, MTLPixelFormatBC5_RGUnorm, MTLTextureType2DArray},
                {"pbr_ormt.btex", @"gOrmtTex", 98, MTLPixelFormatBC7_RGBAUnorm, MTLTextureType2DArray},
                {"pbr_ibl_env.btex", @"gEnvHdrTex", 10, MTLPixelFormatRGBA16Float,
                 MTLTextureType2DArray},
                {"city_rooms.btex", @"roomFaces", 28, MTLPixelFormatRGBA8Unorm, MTLTextureType2DArray},
                {"ms_ggx_lut.btex", @"gMsGgxLut", 35, MTLPixelFormatRG16Unorm, MTLTextureType2D},
                {"local_probes.btex", @"gLocalProbes", 26, MTLPixelFormatRG11B10Float,
                 MTLTextureTypeCubeArray}};
            NSMutableDictionary *textures = [NSMutableDictionary new];
            for (auto &s : specs)
                textures[s.name] = mapTexture(dev, assets, s);
            auto tensor = tex(dev, MTLPixelFormatRGBA8Unorm, false, true);
            [tensor replaceRegion:MTLRegionMake2D(0, 0, 1, 1)
                      mipmapLevel:0
                        withBytes:zero
                      bytesPerRow:4];
            textures[@"tensorField"] = tensor;
            NSMutableDictionary *samplers = [NSMutableDictionary new];
            for (NSString *key in @[ @"linearClamp", @"anisoWrap", @"equirectSampler", @"linearWrap" ]) {
                auto sd = [MTLSamplerDescriptor new];
                sd.minFilter = sd.magFilter = MTLSamplerMinMagFilterLinear;
                sd.mipFilter = MTLSamplerMipFilterLinear;
                sd.sAddressMode = [key isEqual:@"linearClamp"] ? MTLSamplerAddressModeClampToEdge
                                                               : MTLSamplerAddressModeRepeat;
                sd.tAddressMode = ([key isEqual:@"linearClamp"] || [key isEqual:@"equirectSampler"])
                                      ? MTLSamplerAddressModeClampToEdge
                                      : MTLSamplerAddressModeRepeat;
                sd.maxAnisotropy = [key isEqual:@"anisoWrap"] ? 16 : 1;
                samplers[key] = [dev newSamplerStateWithDescriptor:sd];
            }
            auto render = [&](unsigned aov, bool materialControl, bool skip) -> Result {
                Scene sc = scene;
                sc.flags = aov << 8;
                auto col = tex(dev, MTLPixelFormatRGBA16Float), dist = tex(dev, MTLPixelFormatR32Float),
                     dof = tex(dev, MTLPixelFormatR32Float),
                     depth = tex(dev, MTLPixelFormatDepth32Float, true);
                auto pass = [MTLRenderPassDescriptor renderPassDescriptor];
                id<MTLTexture> targets[] = {col, dist, dof};
                int slots[] = {0, 1, 7};
                for (int j = 0; j < 3; j++) {
                    auto a = pass.colorAttachments[slots[j]];
                    a.texture = targets[j];
                    a.loadAction = MTLLoadActionClear;
                    a.storeAction = MTLStoreActionStore;
                    a.clearColor = MTLClearColorMake(-1, -1, -1, -1);
                }
                pass.depthAttachment.texture = depth;
                pass.depthAttachment.loadAction = MTLLoadActionClear;
                pass.depthAttachment.storeAction = MTLStoreActionDontCare;
                pass.depthAttachment.clearDepth = 1;
                auto cmd = [queue commandBuffer];
                auto enc = [cmd renderCommandEncoderWithDescriptor:pass];
                [enc setRenderPipelineState:pso];
                [enc setDepthStencilState:depthState];
                [enc setCullMode:MTLCullModeNone];
                // Windows uses clockwise front faces. Keep the diagnostic two-sided to include the whole
                // orchid.
                [enc setFrontFacingWinding:MTLWindingClockwise];
                [enc setVertexBytes:&sc length:sizeof sc atIndex:slot(@"VSMain", @"Scene", @"buffer")];
                [enc setFragmentBytes:&sc length:sizeof sc atIndex:slot(@"PSMain", @"Scene", @"buffer")];
                for (NSString *n in vb)
                    [enc setVertexBuffer:vb[n] offset:0 atIndex:slot(@"VSMain", n, @"buffer")];
                for (NSString *n in fb)
                    [enc setFragmentBuffer:fb[n] offset:0 atIndex:slot(@"PSMain", n, @"buffer")];
                for (NSString *n in textures)
                    [enc setFragmentTexture:textures[n] atIndex:slot(@"PSMain", n, @"texture")];
                for (NSString *n in samplers)
                    [enc setFragmentSamplerState:samplers[n] atIndex:slot(@"PSMain", n, @"sampler")];
                if (materialControl) {
                    auto altered = inst;
                    for (auto &x : altered)
                        x.material = 1;
                    auto buf = mk(altered.data(), altered.size() * 112);
                    [enc setVertexBuffer:buf
                                  offset:0
                                 atIndex:slot(@"VSMain", @"sceneInstances", @"buffer")];
                }
                if (!skip)
                    for (unsigned i = 0; i < mesh.submeshes.size(); i++) {
                        Draw d{{18.5, 0, 60, .08}, i};
                        [enc setVertexBytes:&d length:20 atIndex:slot(@"VSMain", @"Draw", @"buffer")];
                        [enc setFragmentBytes:&d length:20 atIndex:slot(@"PSMain", @"Draw", @"buffer")];
                        [enc drawPrimitives:MTLPrimitiveTypeTriangle
                                vertexStart:0
                                vertexCount:mesh.submeshes[i].indexCount];
                    }
                [enc endEncoding];
                [cmd commit];
                [cmd waitUntilCompleted];
                need(cmd.status == MTLCommandBufferStatusCompleted,
                     cmd.error.localizedDescription.UTF8String);
                auto region = MTLRegionMake2D(0, 0, W, H);
                Result result;
                result.dist.resize(W * H);
                result.rgb.resize(W * H * 3);
                std::vector<float> df(W * H);
                std::vector<_Float16> color(W * H * 4);
                [dist getBytes:result.dist.data() bytesPerRow:W * 4 fromRegion:region mipmapLevel:0];
                [dof getBytes:df.data() bytesPerRow:W * 4 fromRegion:region mipmapLevel:0];
                [col getBytes:color.data() bytesPerRow:W * 8 fromRegion:region mipmapLevel:0];
                for (int i = 0; i < W * H; i++) {
                    need(result.dist[i] == df[i], "Opaque and DoF distance differ");
                    result.visible += result.dist[i] > 0;
                    for (int k = 0; k < 3; k++) {
                        auto v = float(color[4 * i + k]);
                        need(std::isfinite(v), "Nonfinite mesh color");
                        result.rgb[3 * i + k] = v;
                    }
                }
                return result;
            };
            auto beauty = render(0, false, false), again = render(0, false, false),
                 albedo = render(1, false, false), altered = render(1, true, false),
                 empty = render(0, false, true);
            need(empty.visible == 0 && beauty.visible > 80 && beauty.visible < W * H * .9,
                 "Missing mesh or clear background");
            need(beauty.rgb == again.rgb && beauty.dist == again.dist, "Repeat mesh draws differ");
            need(albedo.dist == altered.dist && albedo.dist == beauty.dist, "Material changed depth");
            size_t changed = 0, lit = 0;
            for (unsigned i = 0; i < W * H; i++)
                if (beauty.dist[i] > 0) {
                    float e = 0, v = 0;
                    for (int c = 0; c < 3; c++) {
                        e += std::abs(albedo.rgb[i * 3 + c] - altered.rgb[i * 3 + c]);
                        v += beauty.rgb[i * 3 + c];
                    }
                    changed += e > .03f;
                    lit += v > .02f;
                }
            need(changed > beauty.visible * .1 && lit > beauty.visible * .1,
                 "Material substitution or shaded output check failed");
            std::vector<Float3> triangles;
            for (unsigned i = 0; i < inst.size(); i++) {
                auto &s = mesh.submeshes[i];
                for (unsigned j = 0; j < s.indexCount; j++)
                    triangles.push_back(worldPoint(
                        inst[i], mesh.vertices[mesh.indices[s.firstIndex + j]].positionMaterial));
            }
            size_t matched = 0;
            float maxError = 0;
            auto eye = xyz(scene.eye);
            for (unsigned y = 3; y < H; y += 7)
                for (unsigned x = 3; x < W; x += 7) {
                    float gd = beauty.dist[y * W + x];
                    if (gd <= 0)
                        continue;
                    float px = (2 * ((x + .5f) / W) - 1) * scene.aspect * std::tan(scene.fov * .5f),
                          py = (1 - 2 * ((y + .5f) / H)) * std::tan(scene.fov * .5f);
                    auto ray = simd_normalize(f + r * px + u * py);
                    float nearest = 1e12f;
                    for (size_t k = 0; k < triangles.size(); k += 3) {
                        auto v0 = triangles[k], e1 = triangles[k + 1] - v0, e2 = triangles[k + 2] - v0,
                             h = simd_cross(ray, e2);
                        float det = simd_dot(e1, h);
                        if (std::abs(det) < 1e-8f)
                            continue;
                        auto v = eye - v0;
                        float b = simd_dot(v, h) / det;
                        if (b < 0 || b > 1)
                            continue;
                        auto q = simd_cross(v, e1);
                        float c = simd_dot(ray, q) / det;
                        if (c < 0 || b + c > 1)
                            continue;
                        float d = simd_dot(e2, q) / det;
                        if (d > .1f)
                            nearest = std::min(nearest, d);
                    }
                    need(nearest < 1e10f, "CPU ray missed a GPU-covered mesh pixel");
                    maxError = std::max(maxError, std::abs(nearest - gd));
                    matched++;
                }
            printf("Mesh fixture: %lu covered, %lu lit, %lu material-control pixels changed, %lu CPU "
                   "hits, max distance error %.6f; %lu original triangles\n",
                   beauty.visible, lit, changed, matched, maxError, triangles.size() / 3);
            need(matched >= 4 && maxError < .03, "CPU and Metal mesh distances diverge");
            save(build / "orchid-beauty.rgb32f", beauty.rgb.data(), beauty.rgb.size());
            save(build / "orchid-distance.r32f", beauty.dist.data(), beauty.dist.size());
            std::vector<uint32_t> counts;
            for (auto &s : mesh.submeshes)
                counts.push_back(s.indexCount);
            save(build / "orchid-vertices.bin", mesh.vertices.data(), mesh.vertices.size());
            save(build / "orchid-indices.bin", mesh.indices.data(), mesh.indices.size());
            save(build / "orchid-offsets.bin", offsets.data(), offsets.size());
            save(build / "orchid-counts.bin", counts.data(), counts.size());
            save(build / "orchid-instances.bin", inst.data(), inst.size());
            save(build / "orchid-scene.bin", &scene, 1);
            return 0;
        } catch (const std::exception &e) {
            fprintf(stderr, "mesh fixture failed: %s\n", e.what());
            return 1;
        }
    }
}
