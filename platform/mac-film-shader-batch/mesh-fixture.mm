// Offscreen mesh fixture for the unmodified Windows SM6.0 VSMain and PSMain.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include "../mac-film-scene-constants/MetalDraw.hpp"
#include <simd/simd.h>
#include "boo/bmesh.hpp"
#include "boo/city_modules.hpp"
#include "boo/btex.hpp"
#include "../mac-film-mesh/FilmCamera.hpp"
#include "../mac-film-mesh/ShanghaiScene.hpp"
#include "../mac-film-original-glass/GlassSnapshotRect.hpp"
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
using Draw = boo::mac::MetalDraw;
static_assert(sizeof(Scene) == 160 && offsetof(Scene, flags) == 132);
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
    std::vector<float> dist, deviceDepth;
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
            need(argc == 3 || argc == 4, "mesh-fixture <assets> <build> [29|36]");
            const std::string mode = argc == 4 ? argv[3] : "orchid";
            const bool facade = mode.starts_with("facade"), pane = mode == "pane",
                       canopy = mode == "canopy", crystal = mode == "crystal", inside = mode == "policeInside", police = mode == "police" || inside,
                       extra = canopy || crystal || police, glass = mode == "glass" || pane || extra;
            const unsigned kit = facade ? std::stoul(mode.substr(6)) : 0;
            need(kit <= 2, "Invalid facade kit");
            const unsigned cutMat = argc == 4 && !facade && !glass ? std::stoul(mode) : 0;
            need(!cutMat || cutMat == 29 || cutMat == 36, "Unknown cutout material");
            fs::path assets = argv[1], build = argv[2],
                     outdir = (facade || glass) ? build / mode
                              : cutMat          ? build / ("cut" + std::to_string(cutMat))
                                                : build;
            fs::create_directories(outdir);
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
            dd.depthCompareFunction = MTLCompareFunctionEqual;
            dd.depthWriteEnabled = NO;
            auto equalState = [dev newDepthStencilStateWithDescriptor:dd];
            pd.fragmentFunction = [lib newFunctionWithName:@"PSCutout"];
            auto cutPSO = [dev newRenderPipelineStateWithDescriptor:pd error:&error];
            need(cutPSO, error.localizedDescription.UTF8String);
            for (auto j : {0, 1, 7})
                pd.colorAttachments[j].pixelFormat = MTLPixelFormatInvalid;
            pd.fragmentFunction = [lib newFunctionWithName:@"PSDepthCutout"];
            auto depthPSO = [dev newRenderPipelineStateWithDescriptor:pd error:&error];
            need(depthPSO, error.localizedDescription.UTF8String);
            for (auto t : {@"VSMain", @"PSMain"})
                need(bindings[t] != nil, "Stage metadata absent");
            std::string why;
            auto catalog = boo::scene::Catalog::load(assets, why);
            need(catalog.has_value(), why.c_str());
            boo::FrameContext frame{};
            const int64_t times[] = {85, 250, 280};
            frame.samplePosition = (facade ? times[kit] : cutMat ? 175 : pane || crystal ? 350 : canopy ? 250 : police ? 86 : 105) * 48000;
            frame.motionScale = 1;
            const auto camera = macfilm::filmCamera(frame.samplePosition);
            Scene scene{};
            scene.fov = camera.fovYRadians;
            scene.aspect = float(W) / H;
            scene.time = float(frame.samplePosition) / 48000;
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
            pd.fragmentFunction = nil;
            auto solidDepthPSO = [dev newRenderPipelineStateWithDescriptor:pd error:&error];
            need(solidDepthPSO, error.localizedDescription.UTF8String);
            for (int i = 0; i < 8; i++)
                pd.colorAttachments[i].pixelFormat =
                    (i == 1 || i == 7) ? MTLPixelFormatR32Float
                                       : (i == 5 ? MTLPixelFormatRGBA32Uint : MTLPixelFormatRGBA16Float);
            pd.fragmentFunction = [lib newFunctionWithName:@"PSMediaFacade"];
            auto facadePSO = [dev newRenderPipelineStateWithDescriptor:pd error:&error];
            need(facadePSO, error.localizedDescription.UTF8String);
            for (int j = 2; j <= 6; j++)
                pd.colorAttachments[j].pixelFormat = MTLPixelFormatInvalid;
            pd.fragmentFunction = [lib newFunctionWithName:@"PSGlass"];
            auto glassPSO = [dev newRenderPipelineStateWithDescriptor:pd error:&error];
            need(glassPSO, error.localizedDescription.UTF8String);
            pd.vertexFunction = [lib newFunctionWithName:@"VSSky"];
            pd.fragmentFunction = [lib newFunctionWithName:@"PSSky"];
            auto skyPSO = [dev newRenderPipelineStateWithDescriptor:pd error:&error];
            need(skyPSO, error.localizedDescription.UTF8String);
            dd.depthCompareFunction = MTLCompareFunctionLessEqual;
            dd.depthWriteEnabled = NO;
            auto skyState = [dev newDepthStencilStateWithDescriptor:dd];
            std::vector<Instance> inst;
            std::vector<uint32_t> offsets;
            boo::scene::Evaluation eval;
            if (!boo::scene::evaluate(*catalog, frame, camera, eval, why))
                throw std::runtime_error(why);
            const boo::Bmesh *original = nullptr;
            boo::Bmesh cutMesh;
            if (pane || extra) {
                // Isolate only the original dawn window assembly, including its opaque frame.
                // Keep the source draw order, material IDs and transforms; omit foliage and other
                // actors.
                float largest = 0;
                Float3 center{}, normal{};
                float radius = 1;
                Float3 lo={1e30f,1e30f,1e30f},hi=-lo;
                auto append=[&](const boo::scene::Packet& pkt,const boo::Bmesh& source) {
                        auto sub = source.submeshes[pkt.submesh];
                        auto a = instance(pkt);
                        a.meshId = inst.size();
                        auto start = (unsigned)cutMesh.vertices.size(),
                             ib = (unsigned)cutMesh.indices.size();
                        for (unsigned j = 0; j < sub.vertexCount; j++)
                            cutMesh.vertices.push_back(source.vertices[sub.firstVertex + j]);
                        for (unsigned j = 0; j < sub.indexCount; j++)
                            cutMesh.indices.push_back(source.indices[sub.firstIndex + j] -
                                                      sub.firstVertex + start);
                        sub.firstIndex = ib;
                        sub.firstVertex = start;
                        cutMesh.submeshes.push_back(sub);
                        inst.push_back(a);
                        offsets.push_back(ib);
                        if (pkt.material == (pane ? 40u : crystal ? 35u : 18u)) {
                            for(unsigned j=0;j<sub.vertexCount;j++) {
                                auto v=worldPoint(a,cutMesh.vertices[start+j].positionMaterial);
                                lo=simd_min(lo,v);hi=simd_max(hi,v);
                            }
                            for (unsigned j = 0; j < sub.indexCount; j += 3) {
                                auto &va = cutMesh.vertices[cutMesh.indices[ib + j]];
                                auto p = worldPoint(a, va.positionMaterial),
                                     b = worldPoint(
                                         a,
                                         cutMesh.vertices[cutMesh.indices[ib + j + 1]].positionMaterial),
                                     c = worldPoint(
                                         a,
                                         cutMesh.vertices[cutMesh.indices[ib + j + 2]].positionMaterial);
                                auto cross = simd_cross(b - p, c - p);
                                float area = simd_length(cross);
                                if (area > largest) {
                                    largest = area;
                                    center = (p + b + c) / 3.f;
                                    normal = simd_normalize(cross);
                                    radius = std::max(simd_length(b - p), simd_length(c - p));
                                }
                            }
                    }
                    };
                if (police) {
                    auto heli=boo::buildShanghaiPoliceHelicopter();
                    for(unsigned i=0;i<heli.submeshes.size();i++){
                        const auto& sub=heli.submeshes[i]; if(sub.part!=boo::kShanghaiPoliceCabin)continue;
                        boo::scene::Packet pp{};pp.submesh=i;pp.material=sub.material;pp.part=sub.part;
                        pp.world.emplace();macfilm::shanghaiPoliceTransform(pp.part,86.f,pp.world->data());
                        append(pp,heli);
                    }
                } else for(const auto& pkt:eval.packets){
                    if(pkt.actor!=0 || pkt.material==36 || (crystal && pkt.material==4))continue;
                    if((pane && pkt.kit==6 && pkt.part==237) || (canopy && pkt.kit==1 && pkt.part==100) ||
                       (crystal && pkt.kit==6 && pkt.part==233))append(pkt,catalog->meshes().at(pkt.mesh).data);
                }
                need(largest > 0, "Original assembly glass missing");
                original = &cutMesh;
                auto eye = center + normal * (radius * .6f);
                if(inside){eye=center-normal*std::max(.25f,radius*.35f);}
                else if(extra){
                    center=(lo+hi)*.5f;
                    auto direction=simd_normalize(Float3{.70f,.32f,-1.f});
                    eye=center+direction*simd_length(hi-lo)*(canopy ? 2.30f : 1.15f);
                }
                f = simd_normalize(center - eye);
                auto axis = std::abs(f.y) > .9f ? Float3{0, 0, 1} : Float3{0, 1, 0};
                r = simd_normalize(simd_cross(axis, f));
                u = simd_cross(f, r);
                set3(scene.eye, eye);
                set3(scene.forward, f);
                set3(scene.up, u);
                set3(scene.right, r);
                scene.fov = .85f;
            } else if (facade) {
                const char *name[] = {"shanghai_trestle.bmesh", "shenzhen_evtol.bmesh",
                                      "taipei_101_hero.bmesh"};
                boo::Bmesh authored;
                if (!boo::loadBmesh(assets / "meshes" / name[kit], authored, &why))
                    throw std::runtime_error(why);
                auto mounts = boo::buildCityMediaFacades(kit, authored);
                need(!mounts.empty(), "Original facade mount lookup failed");
                auto &mount = mounts.front();
                cutMesh = std::move(mount.mesh);
                original = &cutMesh;
                auto state =
                    boo::evaluateMediaFacadeState(boo::ShowVisualMode::FullFilm360s, kit, scene.time,
                                                  false, true, false, false, 0, frame.qualityPreset, {});
                need(state.active && state.mode == kit, "Original facade story cue is inactive");
                uint32_t seed = uint32_t(state.mode) << 24 | uint32_t(state.fade01) << 16 |
                                uint32_t(mount.aspectByte) << 8 | mount.phaseSeed;
                float scale = kit == 2 ? .08f : 1.f, ox = kit == 2 ? 18.5f : 0.f,
                      oz = kit == 2 ? 60.f : 0.f;
                Float3 facing{};
                Float3 center{};
                size_t count = 0;
                for (auto &sub : cutMesh.submeshes) {
                    boo::scene::Packet pp{};
                    pp.world = std::array<float, 12>{scale, 0, 0, ox, 0, scale, 0, 0, 0, 0, scale, oz};
                    pp.material = sub.material;
                    pp.part = sub.part;
                    pp.submesh = inst.size();
                    need(sub.part == 142, "Unexpected facade part");
                    auto a = instance(pp);
                    a.seed = seed;
                    inst.push_back(a);
                    offsets.push_back(sub.firstIndex);
                    if (sub.material == 2)
                        for (unsigned j = 0; j < sub.vertexCount; j++) {
                            auto &v = cutMesh.vertices[sub.firstVertex + j];
                            center += worldPoint(a, v.positionMaterial);
                            facing += xyz(v.normalPart);
                            count++;
                        }
                }
                need(count >= 4, "Missing original media display face");
                center /= float(count);
                facing = simd_normalize(facing);
                auto eye = center + facing * (mount.radius * scale * 1.9f) +
                           Float3{1.3f * mount.radius * scale, .85f * mount.radius * scale, 0};
                f = simd_normalize(center - eye);
                r = simd_normalize(simd_cross(Float3{0, 1, 0}, f));
                u = simd_cross(f, r);
                set3(scene.eye, eye);
                set3(scene.forward, f);
                set3(scene.up, u);
                set3(scene.right, r);
                scene.fov = .60f;
                scene.flags = 1u << 31;
            } else
                for (const auto &p : eval.packets) {
                    if (cutMat) {
                        if (p.kit != 5 || p.part != 224 || p.material != cutMat || p.actor != 0)
                            continue;
                        need(!original && p.cutout, "Ambiguous cutout packet");
                        auto &source = catalog->meshes().at(p.mesh).data;
                        auto sub = source.submeshes.at(p.submesh);
                        cutMesh.vertices.assign(source.vertices.begin() + sub.firstVertex,
                                                source.vertices.begin() + sub.firstVertex +
                                                    sub.vertexCount);
                        for (unsigned j = 0; j < sub.indexCount; j++)
                            cutMesh.indices.push_back(source.indices[sub.firstIndex + j] -
                                                      sub.firstVertex);
                        sub.firstVertex = sub.firstIndex = 0;
                        cutMesh.submeshes.push_back(sub);
                        original = &cutMesh;
                        auto a = instance(p);
                        a.meshId = 0;
                        inst.push_back(a);
                        offsets.push_back(0);
                        // A controlled close view isolates the selected leaf material and fills the
                        // fixture.
                        Float3 lo = {1e8f, 1e8f, 1e8f}, hi = -lo;
                        for (auto &v : cutMesh.vertices) {
                            auto w = worldPoint(a, v.positionMaterial);
                            lo = simd_min(lo, w);
                            hi = simd_max(hi, w);
                        }
                        auto center = (lo + hi) * .5f;
                        auto eye = center +
                                   simd_normalize(Float3{.35f, .6f, -1.f}) * simd_length(hi - lo) * 1.1f;
                        f = simd_normalize(center - eye);
                        r = simd_normalize(simd_cross(Float3{0, 1, 0}, f));
                        u = simd_cross(f, r);
                        set3(scene.eye, eye);
                        set3(scene.forward, f);
                        set3(scene.up, u);
                        set3(scene.right, r);
                        scene.fov = .62f;
                    } else if (p.kit == 3 && p.actor == 0) {
                        auto &source = catalog->meshes().at(p.mesh);
                        need(source.name == "glass_orchid_hero" && p.submesh == inst.size(),
                             "Unexpected orchid packet order");
                        original = &source.data;
                        inst.push_back(instance(p));
                        offsets.push_back(p.firstIndex);
                    }
                }
            need(original && inst.size() == original->submeshes.size(),
                 "Incomplete selected packet set");
            const auto &mesh = *original;
            scene.pulse = camera.emissivePulse;
            scene.moodAccent = frame.moodPaletteAccent;
            scene.moodBloom = frame.moodBloomStrength;
            scene.moodLight = frame.moodIntensity;
            scene.act = eval.activeKit;
            if(extra) {
                if(eval.river) { scene.time=eval.sceneTime; scene.show=0; }
                if(canopy) { scene.show|=64u;scene.moodAccent=.5f;scene.moodBloom=.35f;scene.moodLight=.35f; }
                if(crystal) scene.day=.84f;
                uint32_t twoSided=police;
                save(outdir/"orchid-two-sided.bin",&twoSided,1);
            }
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
            macfilm::glass::Bounds cropBounds;
            if(extra){
                float clip[12]{},fy=1.f/std::tan(scene.fov*.5f);
                for(unsigned a=0;a<3;a++){clip[a]=scene.right[a]*fy/scene.aspect;clip[4+a]=scene.up[a]*fy;clip[8+a]=scene.forward[a];}
                for(int row=0;row<3;row++)for(int a=0;a<3;a++)clip[4*row+3]-=clip[4*row+a]*scene.eye[a];
                for(unsigned i=0;i<mesh.submeshes.size();i++){
                    const auto& sub=mesh.submeshes[i];if(sub.material!=18 && sub.material!=35)continue;
                    float lo[3]={INFINITY,INFINITY,INFINITY},hi[3]={-INFINITY,-INFINITY,-INFINITY};
                    for(unsigned j=0;j<sub.indexCount;j++){
                        auto& v=mesh.vertices[mesh.indices[sub.firstIndex+j]];
                        for(unsigned a=0;a<3;a++){lo[a]=std::min(lo[a],v.positionMaterial[a]);hi[a]=std::max(hi[a],v.positionMaterial[a]);}
                    }
                    cropBounds.include(lo,hi,inst[i].world,clip);
                }
            }
            auto box=cropBounds.rectangle(W,H,scene.jitter[0],scene.jitter[1]);
            if(extra){uint32_t coords[]={box.left,box.top,box.right,box.bottom};save(outdir/"orchid-glass-box.bin",coords,4);
                printf("Windows glass copy rule selected [%u,%u)-[%u,%u)\n",box.left,box.top,box.right,box.bottom);}
            auto render = [&](unsigned aov, bool materialControl, bool skip,
                              bool cutout = false, bool cropped=false,bool oneSided=false) -> Result {
                Scene sc = scene;
                sc.flags = (aov << 8) | (facade && !materialControl ? (1u << 31) : 0);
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
                id<MTLTexture> aux[7] = {};
                if (facade)
                    for (int j = 2; j <= 6; j++) {
                        aux[j] = tex(dev, j == 5 ? MTLPixelFormatRGBA32Uint : MTLPixelFormatRGBA16Float);
                        auto a = pass.colorAttachments[j];
                        a.texture = aux[j];
                        a.loadAction = MTLLoadActionClear;
                        a.storeAction = MTLStoreActionStore;
                    }
                pass.depthAttachment.texture = depth;
                pass.depthAttachment.loadAction = MTLLoadActionClear;
                pass.depthAttachment.storeAction = MTLStoreActionDontCare;
                pass.depthAttachment.clearDepth = 1;
                auto cmd = [queue commandBuffer];
                auto drawParts = [&](id<MTLRenderCommandEncoder> e, NSString *frag) {
                    if (skip)
                        return;
                    for (unsigned i = 0; i < mesh.submeshes.size(); i++) {
                        auto m = inst[i].material;
                        bool isGlass = m == 3 || m == 4 || m == 18 || m == 35 || m == 40;
                        if (glass && isGlass != [frag isEqual:@"PSGlass"])
                            continue;
                        Draw d{{18.5, 0, 60, .08}, i};
                        [e setVertexBytes:&d length:sizeof(d) atIndex:slot(@"VSMain", @"Draw", @"buffer")];
                        if (bindings[frag][@"Draw"])
                            [e setFragmentBytes:&d length:sizeof(d) atIndex:slot(frag, @"Draw", @"buffer")];
                        [e drawPrimitives:MTLPrimitiveTypeTriangle
                              vertexStart:0
                              vertexCount:mesh.submeshes[i].indexCount];
                    }
                };
                if (cutout || facade || glass) {
                    auto pre = [MTLRenderPassDescriptor renderPassDescriptor];
                    pre.depthAttachment.texture = depth;
                    pre.depthAttachment.loadAction = MTLLoadActionClear;
                    pre.depthAttachment.storeAction = MTLStoreActionStore;
                    pre.depthAttachment.clearDepth = 1;
                    auto e = [cmd renderCommandEncoderWithDescriptor:pre];
                    [e setRenderPipelineState:(facade || glass) ? solidDepthPSO : depthPSO];
                    [e setDepthStencilState:depthState];
                    [e setCullMode:MTLCullModeNone];
                    [e setFrontFacingWinding:MTLWindingClockwise];
                    [e setVertexBytes:&sc length:sizeof sc atIndex:slot(@"VSMain", @"Scene", @"buffer")];
                    for (NSString *n in vb)
                        [e setVertexBuffer:vb[n] offset:0 atIndex:slot(@"VSMain", n, @"buffer")];
                    NSString *frag = @"PSDepthCutout";
                    if (!facade && !glass) {
                        [e setFragmentBytes:&sc
                                     length:sizeof sc
                                    atIndex:slot(frag, @"Scene", @"buffer")];
                        [e setFragmentTexture:textures[@"gAlbedoAlphaTex"]
                                      atIndex:slot(frag, @"gAlbedoAlphaTex", @"texture")];
                        for (NSString *n in samplers)
                            if (bindings[frag][n])
                                [e setFragmentSamplerState:samplers[n]
                                                   atIndex:slot(frag, n, @"sampler")];
                    }
                    drawParts(e, frag);
                    [e endEncoding];
                    pass.depthAttachment.loadAction = MTLLoadActionLoad;
                    pass.depthAttachment.storeAction = MTLStoreActionStore;
                }
                NSString *frag = facade ? @"PSMediaFacade" : cutout ? @"PSCutout" : @"PSMain";
                auto enc = [cmd renderCommandEncoderWithDescriptor:pass];
                [enc setRenderPipelineState:facade ? facadePSO : cutout ? cutPSO : pso];
                [enc setDepthStencilState:(facade || cutout || glass) ? equalState : depthState];
                [enc setCullMode:MTLCullModeNone];
                // Windows uses clockwise front faces. Keep the diagnostic two-sided to include the whole
                // orchid.
                [enc setFrontFacingWinding:MTLWindingClockwise];
                [enc setVertexBytes:&sc length:sizeof sc atIndex:slot(@"VSMain", @"Scene", @"buffer")];
                [enc setFragmentBytes:&sc length:sizeof sc atIndex:slot(frag, @"Scene", @"buffer")];
                for (NSString *n in vb)
                    [enc setVertexBuffer:vb[n] offset:0 atIndex:slot(@"VSMain", n, @"buffer")];
                for (NSString *n in fb)
                    if (bindings[frag][n])
                        [enc setFragmentBuffer:fb[n] offset:0 atIndex:slot(frag, n, @"buffer")];
                for (NSString *n in textures)
                    if (bindings[frag][n])
                        [enc setFragmentTexture:textures[n] atIndex:slot(frag, n, @"texture")];
                for (NSString *n in samplers)
                    if (bindings[frag][n])
                        [enc setFragmentSamplerState:samplers[n] atIndex:slot(frag, n, @"sampler")];
                if (materialControl && !facade && !glass) {
                    auto altered = inst;
                    for (auto &x : altered)
                        x.material = 1;
                    auto buf = mk(altered.data(), altered.size() * 112);
                    [enc setVertexBuffer:buf
                                  offset:0
                                 atIndex:slot(@"VSMain", @"sceneInstances", @"buffer")];
                }
                drawParts(enc, frag);
                if (glass) {
                    [enc setRenderPipelineState:skyPSO];
                    [enc setDepthStencilState:skyState];
                    [enc setCullMode:MTLCullModeNone];
                    NSString *fs = @"PSSky";
                    [enc setFragmentBytes:&sc length:sizeof sc atIndex:slot(fs, @"Scene", @"buffer")];
                    for (NSString *n in textures)
                        if (bindings[fs][n])
                            [enc setFragmentTexture:textures[n] atIndex:slot(fs, n, @"texture")];
                    for (NSString *n in samplers)
                        if (bindings[fs][n])
                            [enc setFragmentSamplerState:samplers[n] atIndex:slot(fs, n, @"sampler")];
                    [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
                }
                [enc endEncoding];
                id<MTLTexture> snapColor = nil, snapDist = nil;
                if (glass) {
                    auto snap = [&](MTLPixelFormat fmt) {
                        auto t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:fmt
                                                                                    width:W
                                                                                   height:H
                                                                                mipmapped:NO];
                        t.storageMode = MTLStorageModeShared;
                        t.usage = MTLTextureUsageShaderRead;
                        return [dev newTextureWithDescriptor:t];
                    };
                    snapColor = snap(MTLPixelFormatRGBA16Float);
                    snapDist = snap(MTLPixelFormatR32Float);
                    if(cropped){
                        std::vector<_Float16> poison(W*H*4,9);std::vector<float> near(W*H,-7);
                        [snapColor replaceRegion:MTLRegionMake2D(0,0,W,H) mipmapLevel:0 withBytes:poison.data() bytesPerRow:W*8];
                        [snapDist replaceRegion:MTLRegionMake2D(0,0,W,H) mipmapLevel:0 withBytes:near.data() bytesPerRow:W*4];
                    }
                    auto cp = [cmd blitCommandEncoder];
                    if(cropped) {
                        auto origin=MTLOriginMake(box.left,box.top,0);auto size=MTLSizeMake(box.right-box.left,box.bottom-box.top,1);
                        for(int k=0;k<2;k++) [cp copyFromTexture:k?dist:col sourceSlice:0 sourceLevel:0 sourceOrigin:origin sourceSize:size toTexture:k?snapDist:snapColor destinationSlice:0 destinationLevel:0 destinationOrigin:origin];
                    }else{[cp copyFromTexture:col toTexture:snapColor];[cp copyFromTexture:dist toTexture:snapDist];}
                    [cp endEncoding];
                    for (int j : {0, 1, 7})
                        pass.colorAttachments[j].loadAction = MTLLoadActionLoad;
                    pass.depthAttachment.loadAction = MTLLoadActionLoad;
                    pass.depthAttachment.storeAction = MTLStoreActionStore;
                    // Negative control: force original depth-rejection path with a near distance
                    // texture.
                    id<MTLTexture> observed = snapDist;
                    if (materialControl) {
                        observed = snap(MTLPixelFormatR32Float);
                        std::vector<float> near(W * H, 0);
                        [observed replaceRegion:MTLRegionMake2D(0, 0, W, H)
                                    mipmapLevel:0
                                      withBytes:near.data()
                                    bytesPerRow:W * 4];
                    }
                    auto g = [cmd renderCommandEncoderWithDescriptor:pass];
                    [g setRenderPipelineState:glassPSO];
                    [g setDepthStencilState:depthState];
                    [g setCullMode:police && !oneSided ? MTLCullModeNone : MTLCullModeBack];
                    [g setFrontFacingWinding:MTLWindingClockwise];
                    NSString *fs = @"PSGlass";
                    [g setVertexBytes:&sc length:sizeof sc atIndex:slot(@"VSMain", @"Scene", @"buffer")];
                    [g setFragmentBytes:&sc length:sizeof sc atIndex:slot(fs, @"Scene", @"buffer")];
                    for (NSString *n in vb)
                        [g setVertexBuffer:vb[n] offset:0 atIndex:slot(@"VSMain", n, @"buffer")];
                    for (NSString *n in fb)
                        if (bindings[fs][n])
                            [g setFragmentBuffer:fb[n] offset:0 atIndex:slot(fs, n, @"buffer")];
                    for (NSString *n in textures)
                        if (bindings[fs][n])
                            [g setFragmentTexture:textures[n] atIndex:slot(fs, n, @"texture")];
                    for (NSString *n in samplers)
                        if (bindings[fs][n])
                            [g setFragmentSamplerState:samplers[n] atIndex:slot(fs, n, @"sampler")];
                    [g setFragmentTexture:snapColor atIndex:slot(fs, @"gSceneColorCopy", @"texture")];
                    [g setFragmentTexture:observed atIndex:slot(fs, @"gSceneDepthCopy", @"texture")];
                    drawParts(g, fs);
                    [g endEncoding];
                }
                id<MTLBuffer> actualDepth = nil;
                if (cutout || facade || glass) {
                    actualDepth = [dev newBufferWithLength:W * H * 4
                                                   options:MTLResourceStorageModeShared];
                    auto blit = [cmd blitCommandEncoder];
                    [blit copyFromTexture:depth
                                     sourceSlice:0
                                     sourceLevel:0
                                    sourceOrigin:MTLOriginMake(0, 0, 0)
                                      sourceSize:MTLSizeMake(W, H, 1)
                                        toBuffer:actualDepth
                               destinationOffset:0
                          destinationBytesPerRow:W * 4
                        destinationBytesPerImage:W * H * 4];
                    [blit endEncoding];
                }
                [cmd commit];
                [cmd waitUntilCompleted];
                need(cmd.status == MTLCommandBufferStatusCompleted,
                     cmd.error.localizedDescription.UTF8String);
                auto region = MTLRegionMake2D(0, 0, W, H);
                Result result;
                if (actualDepth) {
                    auto ptr = (float *)actualDepth.contents;
                    result.deviceDepth.assign(ptr, ptr + W * H);
                }
                result.dist.resize(W * H);
                result.rgb.resize(W * H * 3);
                std::vector<float> df(W * H);
                std::vector<_Float16> color(W * H * 4);
                [dist getBytes:result.dist.data() bytesPerRow:W * 4 fromRegion:region mipmapLevel:0];
                [dof getBytes:df.data() bytesPerRow:W * 4 fromRegion:region mipmapLevel:0];
                [col getBytes:color.data() bytesPerRow:W * 8 fromRegion:region mipmapLevel:0];
                for (int i = 0; i < W * H; i++) {
                    if (!pane)
                        need(result.dist[i] == df[i], "Opaque and DoF distance differ");
                    result.visible += result.dist[i] > 0;
                    for (int k = 0; k < 3; k++) {
                        auto v = float(color[4 * i + k]);
                        need(std::isfinite(v), "Nonfinite mesh color");
                        result.rgb[3 * i + k] = v;
                    }
                }
                if (pane && materialControl)
                    save(outdir / "reject-dof.r32f", df.data(), df.size());
                if (cropped) {
                    std::vector<float> d(W*H);[snapDist getBytes:d.data() bytesPerRow:W*4 fromRegion:region mipmapLevel:0];
                    for(unsigned y=0;y<H;y++)for(unsigned x=0;x<W;x++)
                        need((d[y*W+x]==-7)==(x<box.left||x>=box.right||y<box.top||y>=box.bottom),"Cropped snapshot extent mismatch");
                }
                if (glass && !materialControl && !cropped && !oneSided) {
                    std::vector<_Float16> src(W * H * 4);
                    std::vector<float> d(W * H);
                    [snapColor getBytes:src.data() bytesPerRow:W * 8 fromRegion:region mipmapLevel:0];
                    [snapDist getBytes:d.data() bytesPerRow:W * 4 fromRegion:region mipmapLevel:0];
                    save(outdir / "snapshot.rgba16f", src.data(), src.size());
                    save(outdir / "snapshot.r32f", d.data(), d.size());
                    save(outdir / "metal-dof.r32f", df.data(), df.size());
                    size_t fronts = 0, overOpaque = 0, focusedBehind = 0;
                    for (unsigned i = 0; i < W * H; i++) {
                        need(d[i] > 0 && result.dist[i] <= d[i] + .001f,
                             "Glass occlusion/depth invalid");
                        if (result.dist[i] < d[i] - .001f) {
                            fronts++;
                            overOpaque += d[i] < 3199;
                            if (pane) {
                                need(df[i] == d[i], "Flat pane lost copied focal distance");
                                focusedBehind += df[i] > result.dist[i];
                            }
                        } else if (result.dist[i] == d[i])
                            for (unsigned k = 0; k < 3; k++)
                                need(result.rgb[i * 3 + k] == float(src[i * 4 + k]),
                                     "Untouched scene changed");
                    }
                    printf("Glass depth in front at %zu pixels, including %zu over original opaque "
                           "geometry.\n",
                           fronts, overOpaque);
                    need(fronts >= 100 && (pane ? focusedBehind == fronts : inside || overOpaque >= 5),
                         "Missing refractive coverage");
                }
                if (facade && !materialControl)
                    for (int j = 2; j <= 6; j++) {
                        size_t bpp = j == 5 ? 16 : 8;
                        std::vector<uint8_t> raw(W * H * bpp);
                        [aux[j] getBytes:raw.data() bytesPerRow:W * bpp fromRegion:region mipmapLevel:0];
                        save(outdir / ("metal-target" + std::to_string(j) + ".bin"), raw.data(),
                             raw.size());
                    }
                return result;
            };
            if (glass) {
                auto on = render(0, false, false), reject = render(0, true, false);
                if(extra){
                    auto crop=render(0,false,false,false,true);
                    need(crop.rgb==on.rgb && crop.dist==on.dist && crop.deviceDepth==on.deviceDepth,"Cropped copy changed glass output");
                    if(canopy)need((box.right-box.left)*(box.bottom-box.top)<W*H,"No actual clipped copy");
                }
                if(police) {
                    auto one=render(0,false,false,false,false,true);
                    save(outdir/"one-distance.r32f",one.dist.data(),one.dist.size());
                    save(outdir/"one.rgb32f",one.rgb.data(),one.rgb.size());
                    size_t changed=0;for(size_t i=0;i<on.dist.size();i++)changed+=(on.dist[i]!=one.dist[i]);
                    printf("Police two-sided control changed %zu depth pixels.\n",changed);
                    if(inside)need(changed>=5,"Police back faces not exercised");
                }
                need(on.dist == reject.dist, "Snapshot rejection changed glass geometry");
                size_t changed = 0;
                for (unsigned i = 0; i < W * H; i++) {
                    float delta = 0;
                    for (unsigned k = 0; k < 3; k++)
                        delta += std::abs(on.rgb[3 * i + k] - reject.rgb[3 * i + k]);
                    changed += delta > .005f;
                }
                printf("Glass: %zu visible pixels change under foreground-rejection control.\n",
                       changed);
                need(changed >= 25, "Glass is not using the opaque snapshot");
                save(outdir / "orchid-beauty.rgb32f", on.rgb.data(), on.rgb.size());
                save(outdir / "orchid-distance.r32f", on.dist.data(), on.dist.size());
                save(outdir / "metal-depth.d32f", on.deviceDepth.data(), on.deviceDepth.size());
                save(outdir / "reject.rgb32f", reject.rgb.data(), reject.rgb.size());
            } else if (facade) {
                auto on = render(0, false, false), off = render(0, true, false);
                need(on.dist == off.dist && on.visible > 100, "Facade coverage or control mismatch");
                unsigned changed = 0;
                for (unsigned i = 0; i < W * H; i++) {
                    need((on.deviceDepth[i] < 1) == (on.dist[i] > 0), "Facade depth prepass mismatch");
                    if (on.dist[i] > 0) {
                        float delta = 0;
                        for (int k = 0; k < 3; k++)
                            delta += std::abs(on.rgb[3 * i + k] - off.rgb[3 * i + k]);
                        changed += delta > .02f;
                    }
                }
                printf("Facade %u: %zu pixels, %u change with source emission enabled.\n", kit,
                       on.visible, changed);
                need(changed > 100, "Original LED emission inactive");
                save(outdir / "orchid-beauty.rgb32f", on.rgb.data(), on.rgb.size());
                save(outdir / "orchid-distance.r32f", on.dist.data(), on.dist.size());
                save(outdir / "metal-depth.d32f", on.deviceDepth.data(), on.deviceDepth.size());
            } else if (cutMat) {
                auto uncut = render(0, false, false), cut = render(0, false, false, true);
                size_t erased = 0, retained = 0;
                for (unsigned i = 0; i < W * H; i++) {
                    need((cut.deviceDepth[i] < 1) == (cut.dist[i] > 0),
                         "Cutout prepass and color coverage differ");
                    if (uncut.dist[i] > 0 && cut.dist[i] <= 0)
                        erased++;
                    if (cut.dist[i] > 0) {
                        need(uncut.dist[i] > 0, "Cutout color outside opaque control");
                        retained++;
                    }
                }
                printf("Material %u: %zu source triangles, %zu covered, %zu discarded pixels, %zu "
                       "opaque coverage.\n",
                       cutMat, mesh.indices.size() / 3, retained, erased, uncut.visible);
                need(erased >= 4 && retained >= 64, "Cutout failed to retain and remove real geometry");
                save(outdir / "orchid-beauty.rgb32f", cut.rgb.data(), cut.rgb.size());
                save(outdir / "orchid-distance.r32f", cut.dist.data(), cut.dist.size());
                save(outdir / "metal-depth.d32f", cut.deviceDepth.data(), cut.deviceDepth.size());
            } else {
                auto beauty = render(0, false, false), again = render(0, false, false),
                     albedo = render(1, false, false), altered = render(1, true, false),
                     empty = render(0, false, true);
                need(empty.visible == 0 && beauty.visible > 80 && beauty.visible < W * H * .9,
                     "Missing mesh or clear background");
                need(beauty.rgb == again.rgb && beauty.dist == again.dist, "Repeat mesh draws differ");
                need(albedo.dist == altered.dist && albedo.dist == beauty.dist,
                     "Material changed depth");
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
                            auto v0 = triangles[k], e1 = triangles[k + 1] - v0,
                                 e2 = triangles[k + 2] - v0, h = simd_cross(ray, e2);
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
                printf(
                    "Mesh fixture: %lu covered, %lu lit, %lu material-control pixels changed, %lu CPU "
                    "hits, max distance error %.6f; %lu original triangles\n",
                    beauty.visible, lit, changed, matched, maxError, triangles.size() / 3);
                need(matched >= 4 && maxError < .03, "CPU and Metal mesh distances diverge");
                save(outdir / "orchid-beauty.rgb32f", beauty.rgb.data(), beauty.rgb.size());
                save(outdir / "orchid-distance.r32f", beauty.dist.data(), beauty.dist.size());
            }
            std::vector<uint32_t> counts;
            for (auto &s : mesh.submeshes)
                counts.push_back(s.indexCount);
            save(outdir / "orchid-vertices.bin", mesh.vertices.data(), mesh.vertices.size());
            save(outdir / "orchid-indices.bin", mesh.indices.data(), mesh.indices.size());
            save(outdir / "orchid-offsets.bin", offsets.data(), offsets.size());
            save(outdir / "orchid-counts.bin", counts.data(), counts.size());
            save(outdir / "orchid-instances.bin", inst.data(), inst.size());
            save(outdir / "orchid-scene.bin", &scene, 1);
            return 0;
        } catch (const std::exception &e) {
            fprintf(stderr, "mesh fixture failed: %s\n", e.what());
            return 1;
        }
    }
}
