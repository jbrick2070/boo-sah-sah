#ifdef BOO_ORIGINAL_RAY_OVERLAY
#import "../mac-film-ray-overlay/FilmRayPassPrivate.hpp"
#endif
// Resource loading and shader ABI follow mac-film-shader-batch/mesh-fixture.mm.
#import "OriginalOpaqueRenderer.h"
#include "../mac-film-scene-constants/MetalDraw.hpp"
#include <initializer_list>
#include <cstddef>
#include <cstring>
#include "../mac-film-shared-camera/CameraInterop.hpp"
#import "../mac-film-original-glass/OriginalGlassPass.inc"
#include <simd/simd.h>
#include "boo/bmesh.hpp"
#include "boo/btex.hpp"
#include "boo/canopy_cloth.hpp"
#include "../mac-film-mesh/FilmCamera.hpp"
#include "../mac-film-mesh/ShanghaiScene.hpp"
#include "../mac-film-original-glass/GlassSnapshotRect.hpp"
#include "../mac-film-original-glass/ExtendedSelection.hpp"
#include "../mac-film-mesh/TaipeiScene.hpp"
#include "../mac-scene-evaluator/ScenePackets.hpp"
#include "../mac-film-original-city/CityPacking.hpp"
#include "../mac-film-city-cache/ExactCityController.hpp"
#include "../mac-film-practical-lights/MetalLights.hpp"
#include "../mac-film-media-facade/FacadePass.hpp"
#include "../mac-film-city-motion/MotionGpu.hpp"
#include <algorithm>
#include <filesystem>
#include <map>
#include <limits>
#include <stdexcept>
#include <vector>
namespace fs = std::filesystem;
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
static void validateLive(const FilmLiveSceneResult* live,const FilmSharedCameraSnapshot* shared,float seconds,NSUInteger width,NSUInteger height) {
        need(live && live->valid && live->status==FilmLiveSceneReady,"Live source Scene is unavailable");
        need(std::isfinite(seconds) && seconds>=0 && seconds<360 && live->frame<360ULL*48000 &&
             std::abs(double(live->frame)/48000.0-double(seconds))<0.0001,"Invalid or mismatched live source time");
        need(live->quality<=4 && live->effectsDetail<=2 && std::isfinite(live->motionScale) && live->motionScale>=0 && live->motionScale<=1,"Invalid live source options");
        const auto neutralA=macfilm::filmCamera(static_cast<int64_t>(double(seconds)*48000));
        const auto neutralB=macfilm::filmCamera(static_cast<int64_t>(seconds*48000));
        auto same=[&](const boo::M1CameraState& c) {
            for(int k=0;k<3;++k) if(live->camera.eye[k]!=c.eye[k] || live->camera.target[k]!=c.target[k] || live->camera.up[k]!=c.up[k])return false;
            return live->camera.fovYRadians==c.fovYRadians && live->camera.reveal==c.revealOpen01 && live->camera.pulse==c.emissivePulse && live->camera.shotIndex==c.shotIndex;
        };
        if(shared) {
            need(macfilm::shared::matches(shared,seconds,width,height) && shared->frame==live->frame && shared->timeline==live->timeline && shared->editionToken==live->editionToken &&
                 shared->reducedFlash==live->reducedFlash && shared->midnight==live->midnight && shared->motionScale==live->motionScale &&
                 shared->irisAngle==live->irisAngle && shared->audioLow==live->low && shared->quality==live->quality && shared->effectsDetail==live->effectsDetail &&
                 std::memcmp(&shared->camera,&live->camera,sizeof(live->camera))==0 &&
                 std::memcmp(shared->originalScene.bytes,live->scene.bytes,sizeof(live->scene.bytes))==0,
                 "Validated shared camera and live Scene disagree");
        } else need(same(neutralA) && same(neutralB),"Live camera differs from the shared neutral graph camera");
        Scene bytes{};static_assert(sizeof(bytes)==sizeof(live->scene.bytes));std::memcpy(&bytes,live->scene.bytes,sizeof(bytes));
        need(bytes.width==width && bytes.height==height && bytes.fov==live->camera.fovYRadians && bytes.reveal==live->camera.reveal &&
             std::memcmp(bytes.eye,live->camera.eye,sizeof(bytes.eye))==0,"Live Scene and viewport or camera disagree");
        need((bytes.flags & ~((3u<<12u)|(1u<<14u)|(1u<<20u)|(1u<<21u)))==0,"Live Scene requests unsupported renderer resources");
}
static void applyLive(const FilmLiveSceneResult& live,boo::FrameContext& frame,boo::M1CameraState& camera) {
    frame.samplePosition=static_cast<int64_t>(live.frame);frame.reducedFlash=live.reducedFlash;frame.motionScale=live.motionScale;
    frame.edition=live.midnight?boo::Edition::Midnight:boo::Edition::Family;
    frame.qualityPreset=static_cast<boo::QualityPresetId>(live.quality);frame.effectsDetail=live.effectsDetail;
    frame.moodIrisAngle=live.irisAngle;frame.moodIntensity=live.lightTension;frame.moodPaletteAccent=live.spectralShift;
    frame.moodBloomStrength=live.bloom;frame.moodCutAccent=live.cutAccent;
    frame.audioReactive={live.low,live.mid,live.high,live.beat,live.level};
    FilmSharedCameraSnapshot snapshot{};snapshot.camera=live.camera;camera=macfilm::shared::camera(snapshot);
}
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
static Instance instance(const boo::scene::Packet &packet) {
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

@interface OriginalOpaqueRenderer () {
    id<MTLDevice> _device;
#ifdef BOO_ORIGINAL_RAY_OVERLAY
    NSURL *_assetRoot;
#endif
    id<MTLRenderPipelineState> _pipeline, _glassPipeline;
    // Only the result crosses threads. The render owner adopts it and creates
    // the glass pass, which owns per-frame scratch textures.
    BOOL _glassPrewarmRequested;
    id<MTLRenderPipelineState> _prewarmedGlassPipeline;
    NSError *_glassPrewarmError;
    id<MTLLibrary> _originalLibrary;
    BSSOriginalGlassPass *_glassPass;
    std::optional<boo::Bmesh> _policeGlassMesh;
    std::vector<boo::scene::Packet> _extendedPackets;
    id<MTLBuffer> _extendedInstances;
    float _extendedSeconds, _extendedSceneTime;
    uint32_t _extendedAct;
    bool _extendedRiver;
    NSUInteger _extendedWidth, _extendedHeight, _originalGlassCopiedPixels;
    macfilm::glass::Rect _extendedRect;
    std::map<std::pair<uint32_t,uint32_t>,std::array<float,6>> _glassBoxes;
    NSUInteger _originalGlassPacketCount;
    id<MTLDepthStencilState> _depth;
    NSDictionary *_bindings, *_textures, *_samplers;
    NSArray<id<MTLBuffer>> *_vertices, *_indices, *_firstIndices;
    id<MTLBuffer> _canopyVertices, _canopyIndices, _canopyFirstIndices;
    NSUInteger _opaqueCanopyPoseDrawCount;
    id<MTLBuffer> _dummy, _counter;
    NSUInteger _opaquePacketCount, _skippedGlassCount, _skippedCutoutCount, _unresolvedCount, _opaqueTaipeiPoolPacketCount, _opaqueTaipeiDepthDrawCount;
    std::optional<std::pair<uint32_t,uint32_t>> _certifiedTaipeiDepthDraw;
    NSUInteger _cityPacketCount, _cityBatchCount, _citySkippedGlassCount, _citySkippedCutoutCount;
    std::shared_ptr<const boo::scene::Catalog> _catalog;
    macfilm::lights::MetalLights _practicalLights;
    std::unique_ptr<macfilm::facade::Pass> _facades;
    Scene _lastOpaqueScene;
    boo::FrameContext _lastMotionFrame;
    boo::M1CameraState _lastMotionCamera;
    std::unique_ptr<macfilm::citymotion::GpuScene> _cityMotion;
    NSUInteger _sourceCityMotionPackets,_sourceCityMotionSolidPackets;
    BOOL _sourceCityMotionEnabled,_failCityMotionForTesting;
    NSString *_sourceCityMotionStatus;
    float _lastOpaqueSeconds;
    NSUInteger _lastOpaqueWidth,_lastOpaqueHeight,_sourceFacadePackets;
    BOOL _lastOpaqueSceneValid,_sourceFacadeEnabled;
    NSString *_sourceFacadeStatus;
    NSString *_sourcePracticalStatus;
    std::unique_ptr<macfilm::citycache::ExactCityController> _cityCache;
    NSString *_cityCacheStatus;
    std::string _cityCacheFailure;
    FilmLiveSceneResult _liveScene, _extendedLiveScene;
    bool _liveSceneValid, _extendedLiveValid;
    BOOL _forceFullGlassCopyForTesting, _sourceWetnessEnabled, _sourceWetnessActive, _sourcePracticalEnabled, _sourcePracticalActive;
}
@end
@implementation OriginalOpaqueRenderer
+ (BOOL)supportsSeconds:(float)t { return std::isfinite(t) && ((t>=82 && t<275) || (t>=335.5f && t<360)); }
+ (BOOL)supportsCitySeconds:(float)t { return std::isfinite(t) && ((t>=90 && t<275) || (t>=335.5f && t<360)); }
- (void)setCanopyVertices:(id<MTLBuffer>)vertices indices:(id<MTLBuffer>)indices firstIndices:(id<MTLBuffer>)firstIndices {
    _canopyVertices=vertices; _canopyIndices=indices; _canopyFirstIndices=firstIndices;
    _opaqueCanopyPoseDrawCount=0;
}
- (NSUInteger)opaqueCanopyPoseDrawCount { return _opaqueCanopyPoseDrawCount; }
- (NSUInteger)cityPacketCount {return _cityPacketCount;}
- (NSUInteger)cityBatchCount {return _cityBatchCount;}
- (NSUInteger)citySkippedGlassCount {return _citySkippedGlassCount;}
- (NSUInteger)citySkippedCutoutCount {return _citySkippedCutoutCount;}
- (BOOL)sourceFacadeEnabled {return _sourceFacadeEnabled;}
- (NSString*)sourceFacadeStatus {return _sourceFacadeStatus ?: @"Off";}
- (NSUInteger)sourceFacadePackets {return _sourceFacadePackets;}
- (void)setSourceFacadeEnabled:(BOOL)enabled {
    _sourceFacadeEnabled=enabled;_sourceFacadePackets=0;
    if(!enabled){_sourceFacadeStatus=@"Off";return;}
    if(_facades){_sourceFacadeStatus=@"Ready: original media facade shaders and meshes";return;}
    std::string why;_facades=macfilm::facade::Pass::create(_device,_originalLibrary,_bindings,*_catalog,why);
    _sourceFacadeStatus=_facades ? @"Ready: original media facade shaders and meshes" : [NSString stringWithFormat:@"Fallback: original media facades unavailable (%s)",why.c_str()];
}
- (BOOL)encodeSourceFacades:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds width:(NSUInteger)width height:(NSUInteger)height error:(NSError**)error {
    _sourceFacadePackets=0;
    if(!_sourceFacadeEnabled || !_facades){if(error)*error=[NSError errorWithDomain:@"OriginalMediaFacade" code:1 userInfo:@{NSLocalizedDescriptionKey:[self sourceFacadeStatus]}];return NO;}
    if(!_lastOpaqueSceneValid || seconds!=_lastOpaqueSeconds || width!=_lastOpaqueWidth || height!=_lastOpaqueHeight){
        _sourceFacadeStatus=@"Fallback: matching source opaque scene unavailable";if(error)*error=[NSError errorWithDomain:@"OriginalMediaFacade" code:2 userInfo:@{NSLocalizedDescriptionKey:_sourceFacadeStatus}];return NO;
    }
    static_assert(sizeof(Scene)==sizeof(boo::mac::FilmSceneConstants));boo::mac::FilmSceneConstants scene{};std::memcpy(&scene,&_lastOpaqueScene,sizeof(scene));
    std::string why;size_t count=0;
    if(!_facades->encode(encoder,scene,seconds,true,std::numeric_limits<size_t>::max(),count,why)){
        _sourceFacadeStatus=[NSString stringWithFormat:@"Fallback: source media facade draw unavailable (%s)",why.c_str()];if(error)*error=[NSError errorWithDomain:@"OriginalMediaFacade" code:3 userInfo:@{NSLocalizedDescriptionKey:_sourceFacadeStatus}];return NO;
    }
    _sourceFacadePackets=count;
    _sourceFacadeStatus=count ? [NSString stringWithFormat:@"Encoded: %zu original media facade packets; GPU completion not separately tracked",count] : @"Inactive: source media facade cue or mode";
    return YES;
}
- (BOOL)sourcePracticalEnabled { return _sourcePracticalEnabled; }
- (BOOL)sourcePracticalReady { return _practicalLights.lights && _practicalLights.cells; }
- (BOOL)sourcePracticalActive { return _sourcePracticalActive; }
- (NSString*)sourcePracticalStatus { return _sourcePracticalStatus ?: @"Off"; }
- (void)setSourcePracticalEnabled:(BOOL)enabled {
    _sourcePracticalEnabled=enabled;_sourcePracticalActive=NO;
    if(!enabled){_sourcePracticalStatus=@"Off";return;}
    if([self sourcePracticalReady]){_sourcePracticalStatus=@"Ready: validated source city light buffers";return;}
    try {
        std::string why;
        if(macfilm::lights::MetalLights::create(_device,*_catalog,_practicalLights,why)) _sourcePracticalStatus=@"Ready: validated source city light buffers";
        else _sourcePracticalStatus=[NSString stringWithFormat:@"Fallback: source city light buffers unavailable (%s)",why.c_str()];
    } catch(const std::exception& ex){_sourcePracticalStatus=[NSString stringWithFormat:@"Fallback: source city light buffers unavailable (%s)",ex.what()];}
}
- (void)applySourcePractical:(Scene*)scene {
    _sourcePracticalActive = _sourcePracticalEnabled && [self sourcePracticalReady] && macfilm::lights::enabled(scene->act,scene->show,scene->flags,_practicalLights.counts);
    if(_sourcePracticalActive)scene->flags|=1u<<23;
}
- (BOOL)sourceWetnessEnabled { return _sourceWetnessEnabled; }
- (void)setSourceWetnessEnabled:(BOOL)enabled { _sourceWetnessEnabled=enabled; }
- (BOOL)sourceWetnessActive { return _sourceWetnessActive; }
- (void)applySourceWetness:(Scene*)scene {
    // The source enables this only on non-Lite raster, non-orbital AOV 0.
    _sourceWetnessActive = _sourceWetnessEnabled && !(scene->flags & (1u<<20)) && !(scene->show & 128u) && ((scene->flags>>8u)&15u)==0;
    if(_sourceWetnessActive) scene->flags |= 1u<<24;
}
- (NSUInteger)opaquePacketCount { return _opaquePacketCount; }
- (NSUInteger)opaqueTaipeiPoolPacketCount { return _opaqueTaipeiPoolPacketCount; }
- (NSUInteger)opaqueTaipeiDepthDrawCount { return _opaqueTaipeiDepthDrawCount; }
- (void)certifyTaipeiDepthWithFallbackVertices:(NSData *)vertices {
    _certifiedTaipeiDepthDraw.reset();
    const auto* expected = static_cast<const std::byte*>(vertices.bytes);
    for (size_t meshIndex = 0; meshIndex < _catalog->meshes().size(); ++meshIndex) {
        const auto& mesh = _catalog->meshes()[meshIndex];
        if (mesh.name != "taipei_101_hero" || mesh.data.sourcePayloadCrc != macfilm::kTaipeiHeroPayloadCrc) continue;
        const auto* sub = macfilm::taipeiDepthSubmesh(mesh.data.submeshes);
        if (!sub || meshIndex >= _vertices.count || meshIndex >= _indices.count || meshIndex >= _firstIndices.count ||
            uint64_t(sub->firstIndex) + sub->indexCount > mesh.data.indices.size() ||
            vertices.length != size_t(sub->indexCount) * sizeof(boo::BmeshVertex) || !expected) return;
        for (size_t j = 0; j < sub->indexCount; ++j) {
            const auto index = mesh.data.indices[size_t(sub->firstIndex) + j];
            if (index >= mesh.data.vertices.size() ||
                std::memcmp(&mesh.data.vertices[index], expected + j * sizeof(boo::BmeshVertex), sizeof(boo::BmeshVertex))) return;
        }
        _certifiedTaipeiDepthDraw.emplace(uint32_t(meshIndex), uint32_t(sub - mesh.data.submeshes.data()));
        return;
    }
}
- (BOOL)canReplaceTaipeiDepthAtSeconds:(float)seconds {
    return _certifiedTaipeiDepthDraw.has_value() && [OriginalOpaqueRenderer supportsSeconds:seconds] &&
        macfilm::taipeiPartActive(macfilm::kTaipeiDepthPart, seconds) &&
        boo::scene::sourceFullFilmPartActive(2, macfilm::kTaipeiDepthPart, seconds);
}
- (BOOL)canReplaceTaipeiPoolAtSeconds:(float)seconds {
    if(![OriginalOpaqueRenderer supportsSeconds:seconds] || !macfilm::taipeiPartActive(1,seconds) ||
       !boo::scene::sourceFullFilmPartActive(2,1,seconds)) return NO;
    for(size_t i=0;i<_catalog->meshes().size();++i) {
        const auto& mesh=_catalog->meshes()[i];
        if(mesh.name!="taipei_101_hero" || mesh.data.sourcePayloadCrc!=0x252bd557u) continue;
        const auto count=std::count_if(mesh.data.submeshes.begin(),mesh.data.submeshes.end(),[](const auto& p){ return p.part==1 && p.material==7 && p.indexCount>0; });
        return count==1 && i<_vertices.count && i<_indices.count && i<_firstIndices.count;
    }
    return NO;
}
- (NSUInteger)skippedGlassCount { return _skippedGlassCount; }
- (NSUInteger)skippedCutoutCount { return _skippedCutoutCount; }
- (NSUInteger)unresolvedCount { return _unresolvedCount; }
- (NSUInteger)slot:(NSString *)stage name:(NSString *)name kind:(NSString *)kind {
    id r = _bindings[stage][name];
    need([r isKindOfClass:[NSArray class]] && [r count] == 2 && [r[0] isKindOfClass:[NSString class]] && [r[0] isEqual:kind] && [r[1] isKindOfClass:[NSNumber class]], "Missing or invalid original-shader binding");
    auto index=[r[1] unsignedIntegerValue];
    need(index < ([kind isEqual:@"buffer"] ? 31u : [kind isEqual:@"texture"] ? 128u : 16u), "Original-shader binding out of range");
    return index;
}
#include "../mac-film-city-motion/MotionRenderer.inc"
- (instancetype)initWithDevice:(id<MTLDevice>)device assetRoot:(NSURL *)assetRoot shaderDirectory:(NSURL *)shaderDirectory error:(NSError **)error {
    if (!(self=[super init])) return nil;
    try {
        _device=device; NSError *why=nil;
#ifdef BOO_ORIGINAL_RAY_OVERLAY
        _assetRoot=assetRoot;
#endif
        auto lib=[device newLibraryWithURL:[shaderDirectory URLByAppendingPathComponent:@"raster.metallib"] error:&why];
        need(lib, why.localizedDescription.UTF8String);_originalLibrary=lib;
        NSData *data=[NSData dataWithContentsOfURL:[shaderDirectory URLByAppendingPathComponent:@"metal-bindings.json"]];
        need(data, "Missing shader resource map");
        _bindings=[NSJSONSerialization JSONObjectWithData:data options:0 error:&why];
        need([_bindings isKindOfClass:[NSDictionary class]] && [_bindings[@"VSMain"] isKindOfClass:[NSDictionary class]] && [_bindings[@"PSMain"] isKindOfClass:[NSDictionary class]], "Invalid shader resource map");
        NSDictionary *expectedVertex=@{@"Scene":@0,@"Draw":@1,@"sceneInstances":@2,@"meshFirstIndices":@3,@"vertices":@4,@"indices":@5};
        NSDictionary *expectedFragment=@{@"Scene":@0,@"Draw":@1,@"verified":@2,@"gCityLights":@3,@"gCityLightCells":@4,
            @"tensorField":@0,@"gAlbedoAlphaTex":@1,@"gNormalTex":@2,@"gOrmtTex":@3,@"gEnvHdrTex":@4,@"roomFaces":@5,@"gMsGgxLut":@6,@"gLocalProbes":@7,
            @"linearClamp":@0,@"anisoWrap":@1,@"equirectSampler":@2,@"linearWrap":@3};
        need([_bindings[@"VSMain"] count]==expectedVertex.count && [_bindings[@"PSMain"] count]==expectedFragment.count,"Original-shader resource ABI changed");
        for(NSString *n in expectedVertex) need([self slot:@"VSMain" name:n kind:@"buffer"]==[expectedVertex[n] unsignedIntegerValue],"Original vertex binding changed");
        for(NSString *n in expectedFragment) {
            NSString *kind=[@[@"Scene",@"Draw",@"verified",@"gCityLights",@"gCityLightCells"] containsObject:n] ? @"buffer" :
                [@[@"linearClamp",@"anisoWrap",@"equirectSampler",@"linearWrap"] containsObject:n] ? @"sampler" : @"texture";
            need([self slot:@"PSMain" name:n kind:kind]==[expectedFragment[n] unsignedIntegerValue],"Original fragment binding changed");
        }
        auto pd=[MTLRenderPipelineDescriptor new];
        pd.vertexFunction=[lib newFunctionWithName:@"VSMain"]; pd.fragmentFunction=[lib newFunctionWithName:@"PSMain"];
        need(pd.vertexFunction && pd.fragmentFunction, "Missing original raster functions");
        pd.colorAttachments[0].pixelFormat=MTLPixelFormatRGBA16Float;
        pd.colorAttachments[1].pixelFormat=MTLPixelFormatR32Float;
        pd.colorAttachments[7].pixelFormat=MTLPixelFormatR32Float;
        pd.depthAttachmentPixelFormat=MTLPixelFormatDepth32Float;
        _pipeline=[device newRenderPipelineStateWithDescriptor:pd error:&why]; need(_pipeline, why.localizedDescription.UTF8String);
        auto dd=[MTLDepthStencilDescriptor new]; dd.depthCompareFunction=MTLCompareFunctionLessEqual; dd.depthWriteEnabled=YES;
        _depth=[device newDepthStencilStateWithDescriptor:dd]; need(_depth,"Missing depth state");
        fs::path assets(assetRoot.fileSystemRepresentation); std::string e;
        auto loaded=boo::scene::Catalog::load(assets,e); need(loaded.has_value(),e.c_str());
        _catalog=std::make_shared<const boo::scene::Catalog>(std::move(*loaded));_cityCacheStatus=@"Off";
        auto mk=[&](const void *p,NSUInteger n) { auto b=[device newBufferWithBytes:p length:n options:MTLResourceStorageModeShared]; need(b,"Buffer allocation failed"); return b; };
        auto vertices=[NSMutableArray new], indices=[NSMutableArray new], firstIndices=[NSMutableArray new];
        for(const auto& item:_catalog->meshes()) {
            const auto& mesh=item.data; need(!mesh.vertices.empty() && !mesh.indices.empty() && !mesh.submeshes.empty(),"Empty authored mesh");
            [vertices addObject:mk(mesh.vertices.data(),mesh.vertices.size()*sizeof(boo::BmeshVertex))];
            [indices addObject:mk(mesh.indices.data(),mesh.indices.size()*sizeof(uint32_t))];
            std::vector<uint32_t> first; for(const auto& sub:mesh.submeshes) first.push_back(sub.firstIndex);
            [firstIndices addObject:mk(first.data(),first.size()*sizeof(uint32_t))];
        }
        _vertices=vertices; _indices=indices; _firstIndices=firstIndices; uint32_t zero[64]{};
        _dummy=mk(zero,sizeof(zero)); _counter=mk(zero,sizeof(zero));
        Mapspec specs[] = {
            {"pbr_albedo_alpha.btex", @"gAlbedoAlphaTex", 99, MTLPixelFormatBC7_RGBAUnorm_sRGB, MTLTextureType2DArray},
            {"pbr_normal.btex", @"gNormalTex", 83, MTLPixelFormatBC5_RGUnorm, MTLTextureType2DArray},
            {"pbr_ormt.btex", @"gOrmtTex", 98, MTLPixelFormatBC7_RGBAUnorm, MTLTextureType2DArray},
            {"pbr_ibl_env.btex", @"gEnvHdrTex", 10, MTLPixelFormatRGBA16Float, MTLTextureType2DArray},
            {"city_rooms.btex", @"roomFaces", 28, MTLPixelFormatRGBA8Unorm, MTLTextureType2DArray},
            {"ms_ggx_lut.btex", @"gMsGgxLut", 35, MTLPixelFormatRG16Unorm, MTLTextureType2D},
            {"local_probes.btex", @"gLocalProbes", 26, MTLPixelFormatRG11B10Float, MTLTextureTypeCubeArray}};
        auto textures=[NSMutableDictionary new]; for(auto& s:specs) textures[s.name]=mapTexture(device,assets,s);
        auto td=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:1 height:1 mipmapped:NO];
        td.storageMode=MTLStorageModeShared; td.usage=MTLTextureUsageShaderRead;
        auto tensor=[device newTextureWithDescriptor:td]; need(tensor,"Tensor substitute allocation failed");
        [tensor replaceRegion:MTLRegionMake2D(0,0,1,1) mipmapLevel:0 withBytes:zero bytesPerRow:4]; textures[@"tensorField"]=tensor; _textures=textures;
        auto samplers=[NSMutableDictionary new];
        for(NSString *key in @[@"linearClamp",@"anisoWrap",@"equirectSampler",@"linearWrap"]) {
            auto sd=[MTLSamplerDescriptor new]; sd.minFilter=sd.magFilter=MTLSamplerMinMagFilterLinear; sd.mipFilter=MTLSamplerMipFilterLinear;
            sd.sAddressMode=[key isEqual:@"linearClamp"] ? MTLSamplerAddressModeClampToEdge : MTLSamplerAddressModeRepeat;
            sd.tAddressMode=([key isEqual:@"linearClamp"] || [key isEqual:@"equirectSampler"]) ? MTLSamplerAddressModeClampToEdge : MTLSamplerAddressModeRepeat;
            sd.maxAnisotropy=[key isEqual:@"anisoWrap"] ? 16 : 1; samplers[key]=[device newSamplerStateWithDescriptor:sd];
        }
        _samplers=samplers;
        // Fail at initialization if any required slot is absent, before fallback can be lost.
        for(NSString *n in @[@"Scene",@"Draw",@"vertices",@"indices",@"sceneInstances",@"meshFirstIndices"]) [self slot:@"VSMain" name:n kind:@"buffer"];
        for(NSString *n in @[@"Scene",@"Draw"]) [self slot:@"PSMain" name:n kind:@"buffer"];
        return self;
    } catch(const std::exception& ex) { if(error) *error=[NSError errorWithDomain:@"OriginalOpaqueRenderer" code:1 userInfo:@{NSLocalizedDescriptionKey:@(ex.what())}]; return nil; }
}
- (BOOL)encodeOrchidDiagnostic:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds width:(NSUInteger)width height:(NSUInteger)height error:(NSError **)error {
    return [self encodeImpl:encoder seconds:seconds width:width height:height diagnostic:YES glass:NO extended:NO dawn:NO colorCopy:nil distanceCopy:nil tensorField:nil error:error];
}
- (BOOL)encode:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds width:(NSUInteger)width height:(NSUInteger)height error:(NSError **)error {
    return [self encodeImpl:encoder seconds:seconds width:width height:height diagnostic:NO glass:NO extended:NO dawn:NO colorCopy:nil distanceCopy:nil tensorField:nil error:error];
}
- (BOOL)encode:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds width:(NSUInteger)width height:(NSUInteger)height tensorField:(id<MTLTexture>)field error:(NSError **)error {
    return [self encodeImpl:encoder seconds:seconds width:width height:height diagnostic:NO glass:NO extended:NO dawn:NO colorCopy:nil distanceCopy:nil tensorField:field error:error];
}
- (BOOL)encode:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds width:(NSUInteger)width height:(NSUInteger)height tensorField:(id<MTLTexture>)field liveScene:(const FilmLiveSceneResult*)live error:(NSError **)error {
    return [self encode:encoder seconds:seconds width:width height:height tensorField:field liveScene:live sharedCamera:nil error:error];
}
- (BOOL)encode:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds width:(NSUInteger)width height:(NSUInteger)height tensorField:(id<MTLTexture>)field liveScene:(const FilmLiveSceneResult*)live sharedCamera:(const FilmSharedCameraSnapshot*)shared error:(NSError **)error {
    try {
        validateLive(live,shared,seconds,width,height);
        _liveScene=*live;_liveSceneValid=true;
        const BOOL ok=[self encodeImpl:encoder seconds:seconds width:width height:height diagnostic:NO glass:NO extended:NO dawn:NO colorCopy:nil distanceCopy:nil tensorField:field error:error];
        _liveSceneValid=false;return ok;
    } catch(const std::exception& ex) {
        _liveSceneValid=false;if(error)*error=[NSError errorWithDomain:@"OriginalLiveScene" code:1 userInfo:@{NSLocalizedDescriptionKey:@(ex.what())}];return NO;
    }
}
- (NSString*)cityCacheStatus {return _cityCacheStatus ?: @"Off";}
- (void)invalidateCityCache {if(_cityCache)_cityCache->reset();_cityCacheStatus=@"Fallback: live timing or camera unavailable";}
#include "../mac-film-city-cache/CachedRenderer.inc"
- (BOOL)encodeCity:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds width:(NSUInteger)width height:(NSUInteger)height tensorField:(id<MTLTexture>)field liveScene:(const FilmLiveSceneResult*)live sharedCamera:(const FilmSharedCameraSnapshot*)camera error:(NSError **)error {
    try {
        need(camera,"Validated shared camera required");validateLive(live,camera,seconds,width,height);
        _liveScene=*live;_liveSceneValid=true;
        const BOOL ok=[self encodeCity:encoder seconds:seconds width:width height:height tensorField:field error:error];
        _liveSceneValid=false;return ok;
    } catch(const std::exception& ex) {
        _liveSceneValid=false;if(error)*error=[NSError errorWithDomain:@"OriginalLiveCity" code:1 userInfo:@{NSLocalizedDescriptionKey:@(ex.what())}];return NO;
    }
}
- (BOOL)encodeCity:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds width:(NSUInteger)width height:(NSUInteger)height tensorField:(id<MTLTexture>)field error:(NSError **)error {
    _cityPacketCount=_cityBatchCount=_citySkippedGlassCount=_citySkippedCutoutCount=0;
    try {
        need(width && height && [OriginalOpaqueRenderer supportsCitySeconds:seconds],"City overlay outside supported cue");
        if(field)need(field.device==_device && field.textureType==MTLTextureType2D && field.sampleCount==1 && (field.usage&MTLTextureUsageShaderRead),"Invalid city tensor texture");
        boo::FrameContext frame{};frame.samplePosition=int64_t(double(seconds)*48000);frame.motionScale=1;
        auto camera=macfilm::filmCamera(frame.samplePosition);
        if(_liveSceneValid)applyLive(_liveScene,frame,camera);
        boo::scene::Evaluation eval;std::string why;
        boo::scene::EvaluationOptions opts;opts.aspect=float(width)/height;
        const bool evaluated=boo::scene::evaluate(*_catalog,frame,camera,eval,why,opts);need(evaluated,why.c_str());
        macfilm::originalcity::Packed packed;const bool built=macfilm::originalcity::pack(*_catalog,eval,packed,why);need(built,why.c_str());
        _citySkippedGlassCount=packed.skippedGlass;_citySkippedCutoutCount=packed.skippedCutout;
        if(packed.instances.empty())return YES;
        auto mk=[&](const void* bytes,NSUInteger size){auto b=[_device newBufferWithBytes:bytes length:size options:MTLResourceStorageModeShared];need(b,"City GPU buffer allocation failed");return b;};
        auto vb=mk(packed.vertices.data(),packed.vertices.size()*sizeof(boo::BmeshVertex));
        auto ib=mk(packed.indices.data(),packed.indices.size()*sizeof(uint32_t));
        auto first=mk(packed.firstIndices.data(),packed.firstIndices.size()*sizeof(uint32_t));
        auto instances=mk(packed.instances.data(),packed.instances.size()*sizeof(macfilm::originalcity::InstanceData));
        Scene scene{};scene.fov=camera.fovYRadians;scene.aspect=float(width)/height;scene.time=seconds;scene.width=(uint32_t)width;scene.height=(uint32_t)height;scene.act=eval.activeKit;scene.reveal=camera.revealOpen01;scene.pulse=camera.emissivePulse;
        scene.show=1u | (std::min(camera.shotIndex,7u)<<2u);
        const bool hijack=seconds>=245 && seconds<275;
        if(hijack || boo::isCrownOrbitWindow(boo::ShowVisualMode::FullFilm360s,seconds))scene.show|=64u;
        if(seconds>=150 && seconds<195)scene.show|=32u;
        scene.moodAccent=hijack ? .5f : frame.moodPaletteAccent;scene.moodBloom=hijack ? .35f : frame.moodBloomStrength;scene.moodLight=hijack ? .35f : frame.moodIntensity;
        float q=std::clamp((seconds-335.5f)/12.5f,0.f,1.f);scene.day=.84f*q*q*q*(q*(q*6.f-15.f)+10.f);
        auto f=simd_normalize(xyz(camera.target)-xyz(camera.eye));auto r=simd_normalize(simd_cross(xyz(camera.up),f));auto u=simd_cross(f,r);
        set3(scene.eye,xyz(camera.eye));set3(scene.forward,f);set3(scene.right,r);set3(scene.up,u);
        if(_liveSceneValid){Scene actual{};std::memcpy(&actual,_liveScene.scene.bytes,sizeof(actual));need(actual.act==eval.activeKit,"Live city scene route mismatch");scene=actual;}
        [self applySourceWetness:&scene];[self applySourcePractical:&scene];
        [encoder setRenderPipelineState:_pipeline];[encoder setDepthStencilState:_depth];[encoder setCullMode:MTLCullModeNone];[encoder setFrontFacingWinding:MTLWindingClockwise];
        [encoder setVertexBytes:&scene length:sizeof(scene) atIndex:[self slot:@"VSMain" name:@"Scene" kind:@"buffer"]];
        [encoder setFragmentBytes:&scene length:sizeof(scene) atIndex:[self slot:@"PSMain" name:@"Scene" kind:@"buffer"]];
        NSDictionary* vertexBuffers=@{@"vertices":vb,@"indices":ib,@"sceneInstances":instances,@"meshFirstIndices":first};
        NSDictionary* fragmentBuffers=@{@"verified":_counter,@"gCityLights":(_practicalLights.lights ?: _dummy),@"gCityLightCells":(_practicalLights.cells ?: _dummy)};
        for(NSString* n in vertexBuffers)[encoder setVertexBuffer:vertexBuffers[n] offset:0 atIndex:[self slot:@"VSMain" name:n kind:@"buffer"]];
        for(NSString* n in fragmentBuffers)if(_bindings[@"PSMain"][n])[encoder setFragmentBuffer:fragmentBuffers[n] offset:0 atIndex:[self slot:@"PSMain" name:n kind:@"buffer"]];
        for(NSString* n in _textures)if(_bindings[@"PSMain"][n])[encoder setFragmentTexture:(field && [n isEqual:@"tensorField"])?field:_textures[n] atIndex:[self slot:@"PSMain" name:n kind:@"texture"]];
        for(NSString* n in _samplers)if(_bindings[@"PSMain"][n])[encoder setFragmentSamplerState:_samplers[n] atIndex:[self slot:@"PSMain" name:n kind:@"sampler"]];
        const auto kit=macfilm::taipeiPlacement(seconds);
        for(const auto& batch:packed.batches) {
            Draw d{{kit.x,kit.y,kit.z,.08f/kit.scale},batch.first};
            [encoder setVertexBytes:&d length:sizeof(d) atIndex:[self slot:@"VSMain" name:@"Draw" kind:@"buffer"]];
            [encoder setFragmentBytes:&d length:sizeof(d) atIndex:[self slot:@"PSMain" name:@"Draw" kind:@"buffer"]];
            [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:batch.vertexCount instanceCount:batch.count];
        }
        _cityPacketCount=packed.instances.size();_cityBatchCount=packed.batches.size();return YES;
    } catch(const std::exception& ex) {if(error)*error=[NSError errorWithDomain:@"OriginalCityRenderer" code:1 userInfo:@{NSLocalizedDescriptionKey:@(ex.what())}];return NO;}
}
- (NSUInteger)originalGlassPacketCount {return _originalGlassPacketCount;}
- (MTLRenderPipelineDescriptor *)originalGlassDescriptorWithError:(NSError **)error {
    try {
        auto fs=@"PSGlass";
        NSDictionary* extra=@{@"Scene":@0,@"Draw":@1,@"verified":@2,@"gCityLights":@3,@"gCityLightCells":@4,
            @"tensorField":@0,@"gAlbedoAlphaTex":@1,@"gNormalTex":@2,@"gOrmtTex":@3,@"gEnvHdrTex":@4,@"roomFaces":@5,
            @"gSceneColorCopy":@6,@"gSceneDepthCopy":@7,@"gMsGgxLut":@8,@"gLocalProbes":@9,@"linearClamp":@0,@"anisoWrap":@1,@"equirectSampler":@2,@"linearWrap":@3};
        need([_bindings[fs] count]==extra.count,"Original glass resource ABI changed");
        for(NSString* n in extra){
            NSString* kind=_samplers[n]?@"sampler":(_textures[n]||[n isEqual:@"gSceneColorCopy"]||[n isEqual:@"gSceneDepthCopy"])?@"texture":@"buffer";
            need([self slot:fs name:n kind:kind]==[extra[n] unsignedIntegerValue],"Original glass resource slot changed");
        }
        auto pd=[MTLRenderPipelineDescriptor new];pd.vertexFunction=[_originalLibrary newFunctionWithName:@"VSMain"];pd.fragmentFunction=[_originalLibrary newFunctionWithName:fs];
        need(pd.vertexFunction&&pd.fragmentFunction,"Missing original glass shader");
        pd.colorAttachments[0].pixelFormat=MTLPixelFormatRGBA16Float;pd.colorAttachments[1].pixelFormat=MTLPixelFormatR32Float;
        pd.colorAttachments[7].pixelFormat=MTLPixelFormatR32Float;pd.depthAttachmentPixelFormat=MTLPixelFormatDepth32Float;
        return pd;
    }catch(const std::exception& ex){if(error)*error=[NSError errorWithDomain:@"OriginalGlassRenderer" code:1 userInfo:@{NSLocalizedDescriptionKey:@(ex.what())}];return nil;}
}
- (void)prewarmOriginalGlass {
    if (_glassPrewarmRequested || _glassPipeline) return;
    _glassPrewarmRequested = YES;
    NSError *error = nil;
    auto descriptor = [self originalGlassDescriptorWithError:&error];
    if (!descriptor) {
        _glassPrewarmError = error;
        return;
    }
    [_device newRenderPipelineStateWithDescriptor:descriptor
        completionHandler:^(id<MTLRenderPipelineState> pipeline, NSError *failure) {
            @synchronized (self) {
                self->_prewarmedGlassPipeline = pipeline;
                if (!pipeline) {
                    self->_glassPrewarmError = failure ?: [NSError errorWithDomain:@"OriginalGlassRenderer"
                        code:2 userInfo:@{NSLocalizedDescriptionKey:@"Original glass pipeline compilation failed"}];
                }
            }
        }];
}
- (BOOL)prepareOriginalGlassWithError:(NSError **)error {
    if (_glassPipeline && _glassPass) return YES;
    if (_glassPrewarmRequested) {
        NSError *failure = nil;
        @synchronized (self) {
            _glassPipeline = _prewarmedGlassPipeline;
            failure = _glassPrewarmError;
        }
        if (!_glassPipeline) {
            if (error) *error = failure ?: [NSError errorWithDomain:@"OriginalGlassRenderer"
                code:3 userInfo:@{NSLocalizedDescriptionKey:@"Original glass pipeline is still preparing"}];
            return NO;
        }
    } else {
        auto descriptor = [self originalGlassDescriptorWithError:error];
        if (!descriptor) return NO;
        _glassPipeline = [_device newRenderPipelineStateWithDescriptor:descriptor error:error];
        if (!_glassPipeline) return NO;
    }
    _glassPass = [BSSOriginalGlassPass new];
    return YES;
}
#include "../mac-film-original-glass/ExtendedRenderer.inc"
- (id<MTLTexture>)encodeOriginalGlass:(id<MTLCommandBuffer>)command seconds:(float)seconds sceneHDR:(id<MTLTexture>)hdr
    sceneDistance:(id<MTLTexture>)distance hardwareDepth:(id<MTLTexture>)depth snapshotColor:(id<MTLTexture>)colorCopy
    snapshotDistance:(id<MTLTexture>)distanceCopy dawnWindow:(BOOL)dawn tensorField:(id<MTLTexture>)field
    liveScene:(const FilmLiveSceneResult*)live sharedCamera:(const FilmSharedCameraSnapshot*)camera error:(NSError **)error {
    try {
        need(hdr && camera,"Validated shared glass camera required");validateLive(live,camera,seconds,hdr.width,hdr.height);
        _liveScene=*live;_liveSceneValid=true;
        id<MTLTexture> result=[self encodeOriginalGlass:command seconds:seconds sceneHDR:hdr sceneDistance:distance hardwareDepth:depth
            snapshotColor:colorCopy snapshotDistance:distanceCopy dawnWindow:dawn tensorField:field error:error];
        _liveSceneValid=false;return result;
    } catch(const std::exception& ex) {
        _liveSceneValid=false;if(error)*error=[NSError errorWithDomain:@"OriginalLiveGlass" code:1 userInfo:@{NSLocalizedDescriptionKey:@(ex.what())}];return nil;
    }
}
- (id<MTLTexture>)encodeOriginalGlass:(id<MTLCommandBuffer>)command seconds:(float)seconds sceneHDR:(id<MTLTexture>)hdr
    sceneDistance:(id<MTLTexture>)distance hardwareDepth:(id<MTLTexture>)depth snapshotColor:(id<MTLTexture>)colorCopy
    snapshotDistance:(id<MTLTexture>)distanceCopy dawnWindow:(BOOL)dawn tensorField:(id<MTLTexture>)field error:(NSError **)error {
    _originalGlassPacketCount=0; _originalGlassCopiedPixels=hdr.width*hdr.height;
    if(![self prepareOriginalGlassWithError:error])return nil;
    return [_glassPass encodeCommand:command sceneHDR:hdr sceneDistance:distance hardwareDepth:depth snapshotColor:colorCopy snapshotDistance:distanceCopy
        draw:^BOOL(id<MTLRenderCommandEncoder> encoder,NSError** why){
            return [self encodeImpl:encoder seconds:seconds width:hdr.width height:hdr.height diagnostic:NO glass:YES extended:NO dawn:dawn colorCopy:colorCopy distanceCopy:distanceCopy tensorField:field error:why];
        } error:error];
}
- (BOOL)encodeImpl:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds width:(NSUInteger)width height:(NSUInteger)height diagnostic:(BOOL)diagnostic glass:(BOOL)glass extended:(BOOL)extended dawn:(BOOL)dawn colorCopy:(id<MTLTexture>)colorCopy distanceCopy:(id<MTLTexture>)distanceCopy tensorField:(id<MTLTexture>)field error:(NSError **)error {
    try {
        if(!glass){_opaquePacketCount=_skippedGlassCount=_skippedCutoutCount=_unresolvedCount=_opaqueTaipeiPoolPacketCount=_opaqueTaipeiDepthDrawCount=0;_sourceWetnessActive=NO;_sourcePracticalActive=NO;_lastOpaqueSceneValid=NO;}
        if(field)need(field.device==_device && field.textureType==MTLTextureType2D && field.sampleCount==1 && (field.usage&MTLTextureUsageShaderRead),"Invalid original tensor texture");
        if(glass && !extended)need(dawn ? seconds>=335.5f&&seconds<360.f : seconds>=90.f&&seconds<245.f,"Original glass outside supported cue");
        need(width && height && (diagnostic ? seconds>=104 && seconds<106 : [OriginalOpaqueRenderer supportsSeconds:seconds]),"Original opaque overlay outside supported cue");
        boo::FrameContext frame{}; frame.samplePosition=int64_t(double(seconds)*48000); frame.motionScale=1;
        auto camera=macfilm::filmCamera(frame.samplePosition);
        if(_liveSceneValid) applyLive(_liveScene,frame,camera);
        boo::scene::Evaluation eval; std::string why;
        boo::scene::EvaluationOptions options; options.aspect=float(width)/height;
        if(extended){
            eval.activeKit=_extendedAct;eval.sceneTime=_extendedSceneTime;eval.river=_extendedRiver;
        }else{
            const bool evaluated=boo::scene::evaluate(*_catalog,frame,camera,eval,why,options);
            need(evaluated,why.c_str());
        }
        std::vector<Instance> instances; std::vector<const boo::scene::Packet*> draws;
        const auto& candidates=extended ? _extendedPackets : eval.packets;
        for(const auto& p:candidates) {
            if(extended){need(glass && _extendedInstances,"No prepared glass");}
            else if(glass) {
                if(dawn ? !(p.kit==6&&p.part==237&&p.material==40) : !(p.kit==3&&(p.material==3||p.material==4)))continue;
                need(p.world.has_value(),"Missing original glass placement");const auto& w=*p.world;
                const float d=w[0]*(w[5]*w[10]-w[6]*w[9])-w[1]*(w[4]*w[10]-w[6]*w[8])+w[2]*(w[4]*w[9]-w[5]*w[8]);
                need(std::isfinite(d)&&std::abs(d)>1e-12f,"Invalid original glass transform");
            }else if(diagnostic) {
                if(p.kit!=3 || p.actor!=0) continue;
                need(p.submesh==instances.size(),"Original orchid packet order changed");
            } else {
                if(p.glassCandidate) { ++_skippedGlassCount; continue; }
                if(p.cutout) { ++_skippedCutoutCount; continue; }
                if(!p.world) { ++_unresolvedCount; continue; }
                const auto& w=*p.world;
                const float det=w[0]*(w[5]*w[10]-w[6]*w[9])-w[1]*(w[4]*w[10]-w[6]*w[8])+w[2]*(w[4]*w[9]-w[5]*w[8]);
                if(!std::isfinite(det) || std::abs(det)<1e-12f) { ++_unresolvedCount; continue; }
            }
            need(p.mesh<_vertices.count && (extended || p.submesh<_catalog->meshes().at(p.mesh).data.submeshes.size()),"Original packet range invalid");
            if(!extended)instances.push_back(instance(p));
            if(!glass && !diagnostic && p.kit==2 && p.part==1 && p.material==7 && _catalog->meshes().at(p.mesh).name=="taipei_101_hero") ++_opaqueTaipeiPoolPacketCount;
            draws.push_back(&p);
        }
        if(diagnostic) need(instances.size()==11,"Incomplete original orchid packets");
        if(glass)need(!draws.empty(),"No supported glass packets");else _opaquePacketCount=instances.size();
        if(draws.empty()) return YES;
        auto buffer=extended ? _extendedInstances : [_device newBufferWithBytes:instances.data() length:instances.size()*sizeof(Instance) options:MTLResourceStorageModeShared]; need(buffer,"Instance buffer allocation failed");
        Scene scene{}; scene.fov=camera.fovYRadians; scene.aspect=float(width)/height; scene.time=seconds;
        scene.width=(uint32_t)width; scene.height=(uint32_t)height; scene.act=eval.activeKit; scene.reveal=camera.revealOpen01;
        scene.pulse=camera.emissivePulse;
        if(!eval.river || diagnostic) {
            scene.show=1u | (std::min(camera.shotIndex,7u)<<2u);
            const bool hijack=seconds>=245 && seconds<275;
            if(hijack || boo::isCrownOrbitWindow(boo::ShowVisualMode::FullFilm360s,seconds)) scene.show|=64u;
            if(seconds>=150 && seconds<195) scene.show|=32u;
            scene.moodAccent=hijack ? .5f : frame.moodPaletteAccent; scene.moodBloom=hijack ? .35f : frame.moodBloomStrength; scene.moodLight=hijack ? .35f : frame.moodIntensity;
            float v=std::clamp((seconds-335.5f)/12.5f,0.f,1.f); scene.day=.84f*v*v*v*(v*(v*6.f-15.f)+10.f);
        } else scene.time=eval.sceneTime;
        auto f=simd_normalize(xyz(camera.target)-xyz(camera.eye)); auto r=simd_normalize(simd_cross(xyz(camera.up),f)); auto u=simd_cross(f,r);
        set3(scene.eye,xyz(camera.eye)); set3(scene.forward,f); set3(scene.right,r); set3(scene.up,u);
        if(_liveSceneValid) {
            Scene liveBytes{};std::memcpy(&liveBytes,_liveScene.scene.bytes,sizeof(liveBytes));
            need(liveBytes.act==eval.activeKit,"Live Scene and authored packet route disagree");scene=liveBytes;
        }
        NSString* fs=glass?@"PSGlass":@"PSMain";
        [self applySourceWetness:&scene];[self applySourcePractical:&scene];
        [encoder setRenderPipelineState:glass?_glassPipeline:_pipeline]; [encoder setDepthStencilState:_depth]; [encoder setCullMode:glass?MTLCullModeBack:MTLCullModeNone]; [encoder setFrontFacingWinding:MTLWindingClockwise];
        [encoder setVertexBytes:&scene length:sizeof(scene) atIndex:[self slot:@"VSMain" name:@"Scene" kind:@"buffer"]];
        [encoder setFragmentBytes:&scene length:sizeof(scene) atIndex:[self slot:fs name:@"Scene" kind:@"buffer"]];
        NSDictionary *vb=@{@"sceneInstances":buffer};
        NSDictionary *fb=@{@"verified":_counter,@"gCityLights":(_practicalLights.lights ?: _dummy),@"gCityLightCells":(_practicalLights.cells ?: _dummy)};
        for(NSString *n in vb) [encoder setVertexBuffer:vb[n] offset:0 atIndex:[self slot:@"VSMain" name:n kind:@"buffer"]];
        for(NSString *n in fb) if(_bindings[fs][n]) [encoder setFragmentBuffer:fb[n] offset:0 atIndex:[self slot:fs name:n kind:@"buffer"]];
        for(NSString *n in _textures) if(_bindings[fs][n]) [encoder setFragmentTexture:(field&&[n isEqual:@"tensorField"])?field:_textures[n] atIndex:[self slot:fs name:n kind:@"texture"]];
        for(NSString *n in _samplers) if(_bindings[fs][n]) [encoder setFragmentSamplerState:_samplers[n] atIndex:[self slot:fs name:n kind:@"sampler"]];
        if(glass){[encoder setFragmentTexture:colorCopy atIndex:[self slot:fs name:@"gSceneColorCopy" kind:@"texture"]];
            [encoder setFragmentTexture:distanceCopy atIndex:[self slot:fs name:@"gSceneDepthCopy" kind:@"texture"]];}
        const auto kit=macfilm::taipeiPlacement(seconds);
        NSUInteger taipeiDepthDraws = 0;
        for(uint32_t i=0;i<draws.size();++i) {
            const auto& p=*draws[i];
            if(extended)[encoder setCullMode:p.kit==0 && p.part==184 ? MTLCullModeNone : MTLCullModeBack];
            const auto* canopyFirst=static_cast<const uint32_t*>(_canopyFirstIndices.contents);
            const bool canopy=_canopyVertices && _canopyIndices && canopyFirst &&
                p.kit==4 && p.material==boo::kCanopyMaterial && p.part>=boo::kCanopyFirstPart &&
                p.part<boo::kCanopyFirstPart+boo::kCanopyRibbons &&
                p.submesh<_canopyFirstIndices.length/sizeof(uint32_t) &&
                uint64_t(canopyFirst[p.submesh])+p.indexCount<=_canopyIndices.length/sizeof(uint32_t);
            [encoder setVertexBuffer:canopy ? _canopyVertices : _vertices[p.mesh] offset:0 atIndex:[self slot:@"VSMain" name:@"vertices" kind:@"buffer"]];
            [encoder setVertexBuffer:canopy ? _canopyIndices : _indices[p.mesh] offset:0 atIndex:[self slot:@"VSMain" name:@"indices" kind:@"buffer"]];
            [encoder setVertexBuffer:canopy ? _canopyFirstIndices : _firstIndices[p.mesh] offset:0 atIndex:[self slot:@"VSMain" name:@"meshFirstIndices" kind:@"buffer"]];
            Draw d{{kit.x,kit.y,kit.z,diagnostic ? .08f : .08f/kit.scale},i};
            [encoder setVertexBytes:&d length:sizeof(d) atIndex:[self slot:@"VSMain" name:@"Draw" kind:@"buffer"]];
            [encoder setFragmentBytes:&d length:sizeof(d) atIndex:[self slot:fs name:@"Draw" kind:@"buffer"]];
            [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:p.indexCount];
            if (canopy && !glass) ++_opaqueCanopyPoseDrawCount;
            if (!glass && !diagnostic && _certifiedTaipeiDepthDraw && p.kit == 2 && p.part == macfilm::kTaipeiDepthPart) {
                ++taipeiDepthDraws;
                if (_certifiedTaipeiDepthDraw != std::pair{p.mesh, p.submesh} || !p.world ||
                    p.material != macfilm::kTaipeiDepthMaterial) continue;
                const auto& sub = _catalog->meshes().at(p.mesh).data.submeshes.at(p.submesh);
                const float position[]{kit.x, kit.y, kit.z};
                float fallbackRows[12];
                boo::writeModelTransform(fallbackRows, position, 0, 0, 0, kit.scale);
                if (sub.indexCount == p.indexCount && sub.firstIndex == p.firstIndex &&
                    std::equal(fallbackRows, fallbackRows + 12, p.world->begin())) ++_opaqueTaipeiDepthDrawCount;
            }
        }
        if (!glass && taipeiDepthDraws != 1) _opaqueTaipeiDepthDrawCount = 0;
        if(glass)_originalGlassPacketCount=draws.size();
        else if(!diagnostic){_lastOpaqueScene=scene;_lastMotionFrame=frame;_lastMotionCamera=camera;_lastOpaqueSeconds=seconds;_lastOpaqueWidth=width;_lastOpaqueHeight=height;_lastOpaqueSceneValid=YES;}
        return YES;
    } catch(const std::exception& ex) { if(error) *error=[NSError errorWithDomain:@"OriginalOpaqueRenderer" code:2 userInfo:@{NSLocalizedDescriptionKey:@(ex.what())}]; return NO; }
}
#ifdef BOO_ORIGINAL_RAY_OVERLAY
#include "../mac-film-ray-overlay/RendererFactory.inc"
#endif
@end
