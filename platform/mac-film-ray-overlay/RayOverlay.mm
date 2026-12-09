#include "RayOverlay.hpp"
#include "../mac-film-mesh/TaipeiScene.hpp"
#include <array>
#include <bit>
#include <stdexcept>
namespace macfilm::rays {
namespace {
void ok(bool v, const char *m) {
    if (!v)
        throw std::runtime_error(m ? m : "Metal resource error");
}
using Path = std::filesystem::path;
NSDictionary *map(Path p, NSString *name) {
    NSData *data = [NSData dataWithContentsOfFile:@(p.c_str())];
    ok(data, "Missing ray/raster reflection map");
    NSError *error = nil;
    id doc = [NSJSONSerialization JSONObjectWithData:data options:0 error:&error];
    ok([doc isKindOfClass:[NSDictionary class]], "Invalid reflection document");
    auto table = (NSDictionary *)doc[name];
    ok([table isKindOfClass:[NSDictionary class]], "Missing shader stage in reflection");
    return table;
}
void check(NSDictionary *table, NSString *name, NSString *kind, unsigned number) {
    NSArray *v = table[name];
    ok([v isKindOfClass:[NSArray class]] && v.count == 2 && [v[0] isEqual:kind] &&
           [v[1] isKindOfClass:[NSNumber class]] && [v[1] unsignedIntegerValue] == number,
       "Unexpected source shader ABI");
}
struct TSpec {
    NSString *name;
    MTLTextureType type;
    MTLPixelFormat fmt;
};
const TSpec tex[] = {{@"tensorField", MTLTextureType2D, MTLPixelFormatRGBA8Unorm},
                     {@"gAlbedoAlphaTex", MTLTextureType2DArray, MTLPixelFormatBC7_RGBAUnorm_sRGB},
                     {@"gNormalTex", MTLTextureType2DArray, MTLPixelFormatBC5_RGUnorm},
                     {@"gOrmtTex", MTLTextureType2DArray, MTLPixelFormatBC7_RGBAUnorm},
                     {@"gEnvHdrTex", MTLTextureType2DArray, MTLPixelFormatRGBA16Float},
                     {@"roomFaces", MTLTextureType2DArray, MTLPixelFormatRGBA8Unorm},
                     {@"gMsGgxLut", MTLTextureType2D, MTLPixelFormatRG16Unorm},
                     {@"gLocalProbes", MTLTextureTypeCubeArray, MTLPixelFormatRG11B10Float}};
NSString *const samp[] = {@"linearClamp", @"anisoWrap", @"equirectSampler", @"linearWrap"};
struct Draw {
    float kit[4];
    uint32_t base;
};
static_assert(sizeof(Draw) == 20);
} // namespace
struct RayOverlay::Impl {
    id<MTLDevice> device;
    id<MTLRenderPipelineState> pso,splitPSO;
    MTLRenderPipelineDescriptor *descriptor;
    id<MTLDepthStencilState> depth;
};
RayOverlay::RayOverlay(std::unique_ptr<Impl> p) : p_(std::move(p)) {}
RayOverlay::~RayOverlay() = default;
std::unique_ptr<RayOverlay> RayOverlay::create(id<MTLDevice> d, const Path &raster, const Path &ray,
                                               std::string &why) {
    try {
        why.clear();
        ok(d.supportsRaytracingFromRender, "Device cannot execute original ray fragment shader");
        auto vs = map(raster / "metal-bindings.json", @"VSMain"), ps = map(ray / "slots.json", @"PSRay");
        for (auto t : {vs, ps}) {
            check(t, @"Scene", @"buffer", 0);
            check(t, @"Draw", @"buffer", 1);
            check(t, @"sceneInstances", @"buffer", 2);
            check(t, @"meshFirstIndices", @"buffer", 3);
            check(t, @"vertices", @"buffer", 4);
            check(t, @"indices", @"buffer", 5);
        }
        check(ps, @"scene", @"buffer", 6);
        check(ps, @"verified", @"buffer", 7);
        check(ps, @"gCityLights", @"buffer", 8);
        check(ps, @"gCityLightCells", @"buffer", 9);
        for (unsigned i = 0; i < std::size(tex); i++)
            check(ps, tex[i].name, @"texture", i);
        for (unsigned i = 0; i < 4; i++)
            check(ps, samp[i], @"sampler", i);
        ok(vs.count == 6 && ps.count == 22, "Changed original shader binding count");
        NSError *e = nil;
        auto lib = [&](Path path) {
            id<MTLLibrary> l = [d newLibraryWithURL:[NSURL fileURLWithPath:@(path.c_str())] error:&e];
            ok(l, e.localizedDescription.UTF8String);
            return l;
        };
        auto pd = [MTLRenderPipelineDescriptor new];
        pd.vertexFunction = [lib(raster / "raster.metallib") newFunctionWithName:@"VSMain"];
        pd.fragmentFunction = [lib(ray / "PSRay.metallib") newFunctionWithName:@"PSMain"];
        ok(pd.vertexFunction && pd.fragmentFunction, "Missing original ray function");
        pd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA16Float;
        pd.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
        auto p = std::make_unique<Impl>();
        p->device = d;
        p->descriptor = pd;
        p->pso = [d newRenderPipelineStateWithDescriptor:pd error:&e];
        ok(p->pso, e.localizedDescription.UTF8String);
        auto depth = [MTLDepthStencilDescriptor new];
        depth.depthCompareFunction = MTLCompareFunctionEqual;
        depth.depthWriteEnabled = NO;
        p->depth = [d newDepthStencilStateWithDescriptor:depth];
        ok(p->depth, "No equality depth state");
        return std::unique_ptr<RayOverlay>(new RayOverlay(std::move(p)));
    } catch (const std::exception &e) {
        why = e.what();
        return {};
    }
}
bool RayOverlay::enableSplit(std::string &why) {
    if (p_->splitPSO) {why.clear();return true;}
    MTLRenderPipelineDescriptor *pd=[p_->descriptor copy];
    for (int i:{2,3,4,5}) pd.colorAttachments[i].pixelFormat=i==5?MTLPixelFormatRGBA32Uint:MTLPixelFormatRGBA16Float;
    NSError *error=nil;
    p_->splitPSO=[p_->device newRenderPipelineStateWithDescriptor:pd error:&error];
    why=p_->splitPSO?"":(error.localizedDescription.UTF8String ?: "No split ray pipeline");
    return bool(p_->splitPSO);
}
OverlayResult RayOverlay::encode(Coordinator &c, const Demand &demand, id<MTLCommandBuffer> cb,
                                 id<MTLTexture> hdr, id<MTLTexture> depth, const Materials &material,
                                 id<MTLTexture> field, const macfilm::path::Sampling &sampling, const SplitGuides *split, size_t expectedCityRasterPackets) {
    try {
        auto scene = demand.scene;
        // On a resolve failure, keep the current exact ray geometry and shading
        // while selecting the source shader's original fully lit output layout.
        if (!split) scene.interFlags &= ~16u;
        // Output layout is part of the exact demand. It is independent of path sampling.
        auto samplingScene=scene;
        ok(bool(scene.interFlags & 16u)==bool(split),"Prepared shader output layout differs");
        samplingScene.interFlags &= ~16u;
        ok(sampling.matches(samplingScene), "Unsupported or mismatched source path settings, lighting or temporal guides");
        auto target = [&](id<MTLTexture> t, MTLPixelFormat fmt) {
            return t && t.device == p_->device && t.pixelFormat == fmt &&
                   t.textureType == MTLTextureType2D && t.sampleCount == 1 && t.width == scene.width &&
                   t.height == scene.height && (t.usage & MTLTextureUsageRenderTarget) &&
                   t.storageMode != MTLStorageModeMemoryless;
        };
        ok(target(hdr, MTLPixelFormatRGBA16Float) && target(depth, MTLPixelFormatDepth32Float),
           "Invalid or unstorable graph HDR/D32 attachments");
        if (split) {
            ok(p_->splitPSO,"No split ray pipeline");
            ok(target(split->normalRoughness,MTLPixelFormatRGBA16Float) && target(split->diffuse,MTLPixelFormatRGBA16Float) &&
               target(split->specular,MTLPixelFormatRGBA16Float) && target(split->modulationDepth,MTLPixelFormatRGBA32Uint) &&
               [NSSet setWithArray:@[hdr,depth,split->normalRoughness,split->diffuse,split->specular,split->modulationDepth]].count==6 && (hdr.usage & MTLTextureUsageShaderRead) &&
               (split->normalRoughness.usage & split->diffuse.usage & split->specular.usage & split->modulationDepth.usage & MTLTextureUsageShaderRead),
               "Missing, aliased or incompatible split ray attachments");
        }
        id<MTLTexture> textures[8];
        id<MTLSamplerState> samplers[4];
        for (unsigned i = 0; i < 8; i++) {
            auto t = i == 0 && field ? field : material.textures[tex[i].name];
            ok(t && t.device == p_->device && t.textureType == tex[i].type && t.sampleCount == 1 &&
                   (t.usage & MTLTextureUsageShaderRead),
               "Missing or incompatible original material texture");
            ok(t.pixelFormat == tex[i].fmt || (i == 0 && t.pixelFormat == MTLPixelFormatRGBA16Float),
               "Original material texture format mismatch");
            if (i) {
                constexpr unsigned layers[]{1, 42, 42, 42, 3, 30, 1, 2},
                    mips[]{1, 11, 11, 11, 9, 7, 1, 7};
                ok(t.arrayLength >= layers[i] && t.mipmapLevelCount >= mips[i],
                   "Incomplete source material layers or mip chain");
            }
            textures[i] = t;
        }
        for (unsigned i = 0; i < 4; i++) {
            samplers[i] = material.samplers[samp[i]];
            ok(samplers[i] && samplers[i].device == p_->device, "Missing source sampler");
        }
        ok(material.verified.device == p_->device && material.verified.length >= 12 &&
               material.cityLights.device == p_->device && material.cityLights.length >= 48 &&
               material.cityLightCells.device == p_->device && material.cityLightCells.length >= 16,
           "Invalid original shader buffers");
        auto ready = c.acquireFor(demand, cb);
        if (!ready.snapshot)
            return {false, 0, 0, ready.state, ready.reason};
        const auto &s = *ready.snapshot;
        ok(!s.authoredOpaque.empty() && s.scene && s.referenced.count && s.sceneInstances &&
               s.meshFirstIndices && s.vertices && s.indices,
           "Exact scene has no eligible authored opaque draws");
        const auto kit = macfilm::taipeiPlacement(
            float(double(demand.frame.samplePosition) / demand.frame.sampleRate));
        size_t instances = 0;
        for (auto &b : s.authoredOpaque) {
            ok(b.indexCount && b.indexCount % 3 == 0 && b.instanceCount &&
                   uint64_t(b.firstInstance) + b.instanceCount <= s.origins.size(),
               "Invalid sparse original draw");
            instances += b.instanceCount;
        }
        size_t cityInstances = 0;
        if (expectedCityRasterPackets) {
            ok(s.cityRasterPackets == expectedCityRasterPackets, "City raster and ray packet selections differ");
            for (auto &b : s.cityOpaque) {
                ok(b.indexCount && b.indexCount % 3 == 0 && b.instanceCount &&
                   uint64_t(b.firstInstance) + b.instanceCount <= s.origins.size(), "Invalid sparse city draw");
                for (uint32_t i=0;i<b.instanceCount;++i) {
                    const auto &o=s.origins[b.firstInstance+i];
                    ok(o.city && !o.rayOnly && o.mask == 1, "Invalid city ray draw identity");
                }
                cityInstances += b.instanceCount;
            }
        }
        // Each high-quality command owns its evidence. A shared counter could
        // attribute a previous draw's marker to a later seek or command.
        id<MTLBuffer> evidence = nil;
        if (sampling.level == 3 && sampling.benchmarkEvidence) {
            uint32_t zero[3]{};
            evidence = [p_->device newBufferWithBytes:zero length:sizeof zero options:MTLResourceStorageModeShared];
            ok(evidence, "No command-local path evidence buffer");
        }
        auto pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = hdr;
        pass.colorAttachments[0].loadAction = split ? MTLLoadActionClear : MTLLoadActionLoad;
        if (split) {
            pass.colorAttachments[0].clearColor=MTLClearColorMake(0,0,0,0);
            id<MTLTexture> guides[]={split->normalRoughness,split->diffuse,split->specular,split->modulationDepth};
            for (int i=0;i<4;++i) {
                auto a=pass.colorAttachments[2+i];a.texture=guides[i];a.loadAction=MTLLoadActionClear;a.storeAction=MTLStoreActionStore;
                // Match the source shader's far sentinel on untouched pixels. The RTV format is uint.
                a.clearColor=MTLClearColorMake(0,0,0,i==3?std::bit_cast<uint32_t>(600000.f):0);
            }
        }
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        pass.depthAttachment.texture = depth;
        pass.depthAttachment.loadAction = MTLLoadActionLoad;
        pass.depthAttachment.storeAction = MTLStoreActionStore;
        auto en = [cb renderCommandEncoderWithDescriptor:pass];
        ok(en, "No ray render encoder");
        en.label = @"Original authored opaque rays, equal depth";
        [en setRenderPipelineState:split ? p_->splitPSO : p_->pso];
        [en setDepthStencilState:p_->depth];
        [en setCullMode:MTLCullModeNone];
        [en setFrontFacingWinding:MTLWindingClockwise];
        s.declareResidency(en);
        [en setVertexBytes:&scene length:sizeof(scene) atIndex:0];
        [en setFragmentBytes:&scene length:sizeof(scene) atIndex:0];
        id<MTLBuffer> buffers[] = {s.sceneInstances, s.meshFirstIndices, s.vertices, s.indices};
        for (unsigned i = 0; i < 4; i++) {
            [en setVertexBuffer:buffers[i] offset:0 atIndex:i + 2];
            [en setFragmentBuffer:buffers[i] offset:0 atIndex:i + 2];
        }
        [en setFragmentAccelerationStructure:s.scene atBufferIndex:6];
        [en setFragmentBuffer:(evidence ?: material.verified) offset:0 atIndex:7];
        [en setFragmentBuffer:material.cityLights offset:0 atIndex:8];
        [en setFragmentBuffer:material.cityLightCells offset:0 atIndex:9];
        for (unsigned i = 0; i < 8; i++)
            [en setFragmentTexture:textures[i] atIndex:i];
        for (unsigned i = 0; i < 4; i++)
            [en setFragmentSamplerState:samplers[i] atIndex:i];
        for (auto &b : s.authoredOpaque) {
            Draw draw{{kit.x, kit.y, kit.z, .08f / kit.scale}, b.firstInstance};
            [en setVertexBytes:&draw length:sizeof draw atIndex:1];
            [en setFragmentBytes:&draw length:sizeof draw atIndex:1];
            [en drawPrimitives:MTLPrimitiveTypeTriangle
                   vertexStart:0
                   vertexCount:b.indexCount
                 instanceCount:b.instanceCount];
        }
        if (expectedCityRasterPackets) for (auto &b : s.cityOpaque) {
            Draw draw{{kit.x, kit.y, kit.z, .08f / kit.scale}, b.firstInstance};
            [en setVertexBytes:&draw length:sizeof draw atIndex:1];
            [en setFragmentBytes:&draw length:sizeof draw atIndex:1];
            [en drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:b.indexCount instanceCount:b.instanceCount];
        }
        [en endEncoding];
        return {true, s.authoredOpaque.size(), instances, Availability::Ready, {}, evidence,
                expectedCityRasterPackets ? s.cityOpaque.size() : 0, cityInstances,s.currentBuildBytes};
    } catch (const std::exception &e) {
        return {false, 0, 0, Availability::Invalid, e.what()};
    }
}
} // namespace macfilm::rays
