#include "../mac-film-shared-camera/CameraInterop.hpp"
#import "FilmMeshRenderer.h"
#include "../mac-film-cloth/MetalCloth.hpp"
#include "CathedralScene.hpp"
#include "TaipeiScene.hpp"
#include "ShenzhenScene.hpp"
#include "ShanghaiScene.hpp"
#include "../mac-film-original-glass/ExtendedSelection.hpp"
#include "SanctuaryScene.hpp"
#include "ParcelScene.hpp"
#include "OrchidPlanters.hpp"
#include "../mac-film-city/CityLayout.hpp"
#include "boo/bmesh.hpp"
#include "boo/btex.hpp"
#include "boo/last_light.hpp"
#include "boo/m1_scene.hpp"
#include "boo/wind_banner.hpp"
#include <algorithm>
#include <cmath>
#include <filesystem>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <vector>

namespace {
struct Uniforms { float rows[28]; uint32_t materialOptions; float seconds; uint32_t padding[2]; };
NSError* failure(NSString* message) { return [NSError errorWithDomain:@"FilmMeshRenderer" code:1 userInfo:@{NSLocalizedDescriptionKey:message}]; }
void normalize(float* v) { const float n=std::sqrt(v[0]*v[0]+v[1]*v[1]+v[2]*v[2]); for (int i=0;i<3;++i) v[i]/=n; }
id<MTLTexture> loadMaterialTexture(id<MTLDevice> device, const std::filesystem::path& path,
                                   uint32_t expectedDxgi, MTLPixelFormat format, NSError** error, uint32_t minimumSlices=42, bool* usedFallback=nullptr) {
    boo::Btex texture;
    std::string why;
    const bool loaded=boo::loadBtex(path,texture,&why);
    if (!loaded || texture.dxgiFormat!=expectedDxgi || texture.arraySize<minimumSlices) {
        if (usedFallback && expectedDxgi==10) { texture=boo::buildFallbackEnvIblArray(); *usedFallback=true; }
        else { if (error) *error=failure(loaded ? @"Original texture array has changed format or slice count" : [NSString stringWithUTF8String:why.c_str()]); return nil; }
    }
    MTLTextureDescriptor* td=[MTLTextureDescriptor new];
    td.textureType=MTLTextureType2DArray; td.pixelFormat=format;
    td.width=texture.width; td.height=texture.height; td.arrayLength=texture.arraySize; td.mipmapLevelCount=texture.mipCount;
    td.storageMode=MTLStorageModeShared; td.usage=MTLTextureUsageShaderRead;
    id<MTLTexture> result=[device newTextureWithDescriptor:td];
    if (!result) { if (error) *error=failure(@"Could not allocate material texture"); return nil; }
    for (uint32_t slice=0;slice<texture.arraySize;++slice) for (uint32_t mip=0;mip<texture.mipCount;++mip) {
        const auto& s=texture.subresources[slice*texture.mipCount+mip];
        [result replaceRegion:MTLRegionMake2D(0,0,s.width,s.height) mipmapLevel:mip slice:slice
                    withBytes:texture.payload.data()+s.byteOffset bytesPerRow:s.rowBytes bytesPerImage:s.byteSize];
    }
    return result;
}
}
@implementation FilmMeshRenderer {
    std::optional<boo::M1CameraState> _sharedCamera;
    float _sharedIrisAngle, _sharedMotionScale;
    int64_t _sharedFrame;
    BOOL _sharedReducedFlash;
    id<MTLRenderPipelineState> _pipeline, _cityPipeline, _windowPipeline, _orchidGlassPipeline;
    id<MTLDevice> _device;
    std::unique_ptr<macfilm::city::Scene> _city;
    NSMutableArray<id<MTLBuffer>> *_cityVertices, *_cityIndices;
    NSUInteger _cityVisible, _cityDraws, _cityBatches;
    id<MTLDepthStencilState> _depth, _windowDepth;
    id<MTLSamplerState> _sampler, _environmentSampler;
    id<MTLBuffer> _vertices, _indices, _cathedralVertices, _cathedralIndices, _taipeiVertices, _taipeiIndices, _basinVertices, _basinIndices, _shenzhenVertices, _shenzhenIndices, _shanghaiVertices, _shanghaiIndices, _policeVertices, _policeIndices, _microbialVertices, _microbialIndices, _dawnVertices, _dawnIndices;
    id<MTLTexture> _albedo, _normal, _ormt, _environment;
    BOOL _taipeiPoolReplaceable, _knownTaipeiHero;
    NSUInteger _indexCount, _cathedralIndexCount, _taipeiIndexCount, _basinIndexCount, _replacedGroundSubmeshCount, _shenzhenIndexCount, _shanghaiIndexCount, _policeIndexCount, _microbialIndexCount, _dawnIndexCount;
    std::vector<boo::BmeshSubmesh> _cathedralSubmeshes, _taipeiSubmeshes, _shenzhenSubmeshes, _policeSubmeshes, _microbialSubmeshes, _dawnSubmeshes, _orchidSubmeshes;
    boo::BakedPhysics _irisPhysics, _parcelPhysics;
    macfilm::cloth::Surface _canopy, _banner;
    id<MTLBuffer> _canopyVertices;
    NSArray<id<MTLBuffer>> *_bannerVertices, *_bannerIndices;
    std::array<std::vector<boo::BmeshSubmesh>,2> _bannerSubmeshes;
    NSString *_bakedClothStatus;
    NSMutableArray<id<MTLBuffer>> *_parcelVertices, *_parcelIndices;
    std::array<std::vector<boo::BmeshSubmesh>,3> _parcelSubmeshes;
    BOOL _sceneOcclusion;
    bool _environmentFallback;
}
- (instancetype)initWithDevice:(id<MTLDevice>)device library:(id<MTLLibrary>)library assetRoot:(NSURL*)root colorFormat:(MTLPixelFormat)format error:(NSError**)error {
    return [self initWithDevice:device library:library assetRoot:root colorFormat:format sceneOcclusion:NO error:error];
}
- (instancetype)initWithDevice:(id<MTLDevice>)device library:(id<MTLLibrary>)library assetRoot:(NSURL*)root colorFormat:(MTLPixelFormat)format sceneOcclusion:(BOOL)sceneOcclusion error:(NSError**)error {
    if (!(self = [super init])) return nil;
    _sceneOcclusion=sceneOcclusion; _device=device;
    std::filesystem::path base(root.fileSystemRepresentation);
    boo::Bmesh mesh;
    std::string why;
    if (!boo::loadBmesh(base / "meshes/glass_orchid_hero.bmesh", mesh, &why)) {
        if (error) *error=failure([NSString stringWithUTF8String:why.c_str()]); return nil;
    }
    if (!device.supportsBCTextureCompression) {
        if (error) *error=failure(@"Original BC material arrays are not supported on this Metal device"); return nil;
    }
    _vertices=[device newBufferWithBytes:mesh.vertices.data() length:mesh.vertices.size()*sizeof(boo::BmeshVertex) options:MTLResourceStorageModeShared];
    _indices=[device newBufferWithBytes:mesh.indices.data() length:mesh.indices.size()*sizeof(uint32_t) options:MTLResourceStorageModeShared];
    _indexCount=mesh.indices.size(); _orchidSubmeshes=mesh.submeshes;
    boo::Bmesh cathedral;
    if (!boo::loadBmesh(base / "meshes/enamel_cathedral.bmesh",cathedral,&why)) {
        if (error) *error=failure([NSString stringWithUTF8String:why.c_str()]); return nil;
    }
    _cathedralVertices=[device newBufferWithBytes:cathedral.vertices.data() length:cathedral.vertices.size()*sizeof(boo::BmeshVertex) options:MTLResourceStorageModeShared];
    _cathedralIndices=[device newBufferWithBytes:cathedral.indices.data() length:cathedral.indices.size()*sizeof(uint32_t) options:MTLResourceStorageModeShared];
    _cathedralIndexCount=cathedral.indices.size();
    _canopy.prepare(device, cathedral, base / "physics/canopy_cloth.bphys", false);
    _cathedralSubmeshes=std::move(cathedral.submeshes);
    auto bannerVertices=[NSMutableArray new], bannerIndices=[NSMutableArray new];
    for (const auto part : {boo::kBannerMast, boo::kBannerCloth}) {
        auto banner=boo::buildWindBanner(part);
        if (!boo::validateBmesh(banner,&why)) { if (error) *error=failure([NSString stringWithUTF8String:why.c_str()]); return nil; }
        auto v=[device newBufferWithBytes:banner.vertices.data() length:banner.vertices.size()*sizeof(boo::BmeshVertex) options:MTLResourceStorageModeShared];
        auto i=[device newBufferWithBytes:banner.indices.data() length:banner.indices.size()*sizeof(uint32_t) options:MTLResourceStorageModeShared];
        if (!v || !i) { if (error) *error=failure(@"Could not allocate opening banner geometry"); return nil; }
        [bannerVertices addObject:v]; [bannerIndices addObject:i];
        if (part==boo::kBannerCloth) _banner.prepare(device, banner, base / "physics/wind_banner.bphys", true);
        _bannerSubmeshes[part-boo::kBannerMast]=std::move(banner.submeshes);
    }
    _bannerVertices=bannerVertices; _bannerIndices=bannerIndices;
    _city=std::make_unique<macfilm::city::Scene>();
    if (!_city->load(base,&why)) { if (error) *error=failure([NSString stringWithUTF8String:why.c_str()]); return nil; }
    boo::Bmesh taipei=std::move(_city->taipei);
    // Match the Windows replacement of the legacy rectangular ground with
    // surveyed relief for this specific version of the original Taipei kit.
    _knownTaipeiHero = taipei.sourcePayloadCrc == macfilm::kTaipeiHeroPayloadCrc;
    if (_knownTaipeiHero) {
        boo::Bmesh basin;
        if (!boo::loadBmesh(base / "meshes/taipei_basin_relief.bmesh",basin,&why) || basin.submeshes.size()!=1 ||
            basin.submeshes[0].part!=6 || basin.submeshes[0].material!=19) {
            if (error) *error=failure(@"Could not validate the surveyed Taipei basin mesh"); return nil;
        }
        _basinVertices=[device newBufferWithBytes:basin.vertices.data() length:basin.vertices.size()*sizeof(boo::BmeshVertex) options:MTLResourceStorageModeShared];
        _basinIndices=[device newBufferWithBytes:basin.indices.data() length:basin.indices.size()*sizeof(uint32_t) options:MTLResourceStorageModeShared];
        _basinIndexCount=basin.indices.size();
        if (!_basinVertices || !_basinIndices) { if (error) *error=failure(@"Could not allocate Taipei basin geometry"); return nil; }
        _replacedGroundSubmeshCount=std::erase_if(taipei.submeshes,[](const auto& part){ return part.part==6 && (part.material==2 || part.material==19); });
    }
    _taipeiVertices=[device newBufferWithBytes:taipei.vertices.data() length:taipei.vertices.size()*sizeof(boo::BmeshVertex) options:MTLResourceStorageModeShared];
    _taipeiIndices=[device newBufferWithBytes:taipei.indices.data() length:taipei.indices.size()*sizeof(uint32_t) options:MTLResourceStorageModeShared];
    _taipeiIndexCount=taipei.indices.size();
    _taipeiPoolReplaceable=_knownTaipeiHero && std::count_if(taipei.submeshes.begin(),taipei.submeshes.end(),[](const auto& part){return part.part==1 && part.material==7 && part.indexCount>0;})==1;
    _taipeiSubmeshes=std::move(taipei.submeshes);
    boo::Bmesh shenzhen=std::move(_city->shenzhen);
    _shenzhenVertices=[device newBufferWithBytes:shenzhen.vertices.data() length:shenzhen.vertices.size()*sizeof(boo::BmeshVertex) options:MTLResourceStorageModeShared];
    _shenzhenIndices=[device newBufferWithBytes:shenzhen.indices.data() length:shenzhen.indices.size()*sizeof(uint32_t) options:MTLResourceStorageModeShared];
    _shenzhenIndexCount=shenzhen.indices.size();
    _shenzhenSubmeshes=std::move(shenzhen.submeshes);
    boo::Bmesh shanghai=std::move(_city->shanghai);
    _shanghaiVertices=[device newBufferWithBytes:shanghai.vertices.data() length:shanghai.vertices.size()*sizeof(boo::BmeshVertex) options:MTLResourceStorageModeShared];
    _shanghaiIndices=[device newBufferWithBytes:shanghai.indices.data() length:shanghai.indices.size()*sizeof(uint32_t) options:MTLResourceStorageModeShared];
    _shanghaiIndexCount=shanghai.indices.size();
    const auto police=boo::buildShanghaiPoliceHelicopter();
    if (!boo::validateBmesh(police,&why)) { if (error) *error=failure([NSString stringWithUTF8String:why.c_str()]); return nil; }
    _policeVertices=[device newBufferWithBytes:police.vertices.data() length:police.vertices.size()*sizeof(boo::BmeshVertex) options:MTLResourceStorageModeShared];
    _policeIndices=[device newBufferWithBytes:police.indices.data() length:police.indices.size()*sizeof(uint32_t) options:MTLResourceStorageModeShared];
    _policeIndexCount=police.indices.size(); _policeSubmeshes=police.submeshes;
    boo::Bmesh microbial, dawn;
    if (!boo::loadBmesh(base / "meshes/microbial_sanctuary.bmesh",microbial,&why) ||
        !boo::loadBmesh(base / "meshes/dawn_alcove.bmesh",dawn,&why)) {
        if (error) *error=failure([NSString stringWithUTF8String:why.c_str()]); return nil;
    }
    _microbialVertices=[device newBufferWithBytes:microbial.vertices.data() length:microbial.vertices.size()*sizeof(boo::BmeshVertex) options:MTLResourceStorageModeShared];
    _microbialIndices=[device newBufferWithBytes:microbial.indices.data() length:microbial.indices.size()*sizeof(uint32_t) options:MTLResourceStorageModeShared];
    _microbialIndexCount=microbial.indices.size(); _microbialSubmeshes=std::move(microbial.submeshes);
    _dawnVertices=[device newBufferWithBytes:dawn.vertices.data() length:dawn.vertices.size()*sizeof(boo::BmeshVertex) options:MTLResourceStorageModeShared];
    _dawnIndices=[device newBufferWithBytes:dawn.indices.data() length:dawn.indices.size()*sizeof(uint32_t) options:MTLResourceStorageModeShared];
    _dawnIndexCount=dawn.indices.size(); _dawnSubmeshes=std::move(dawn.submeshes);
    _parcelVertices=[NSMutableArray new]; _parcelIndices=[NSMutableArray new];
    for (uint32_t part=boo::kParcelCase;part<=boo::kParcelDock;++part) {
        const auto parcel=boo::buildParcelHardware(part);
        if (!boo::validateBmesh(parcel,&why)) { if (error) *error=failure([NSString stringWithUTF8String:why.c_str()]); return nil; }
        id<MTLBuffer> v=[device newBufferWithBytes:parcel.vertices.data() length:parcel.vertices.size()*sizeof(boo::BmeshVertex) options:MTLResourceStorageModeShared];
        id<MTLBuffer> i=[device newBufferWithBytes:parcel.indices.data() length:parcel.indices.size()*sizeof(uint32_t) options:MTLResourceStorageModeShared];
        if (!v || !i) { if (error) *error=failure(@"Could not allocate parcel geometry"); return nil; }
        [_parcelVertices addObject:v]; [_parcelIndices addObject:i]; _parcelSubmeshes[part-boo::kParcelCase]=parcel.submeshes;
    }
    (void)boo::loadBakedPhysics(base / "physics/parcel_winch.bphys",_parcelPhysics);
    // Matches the source renderer's neutral-iris fallback when baked data is missing.
    (void)boo::loadBakedPhysics(base / "physics/iris_mechanism.bphys",_irisPhysics);
    _albedo=loadMaterialTexture(device,base/"textures/pbr_albedo_alpha.btex",99,MTLPixelFormatBC7_RGBAUnorm_sRGB,error);
    if (!_albedo) return nil;
    _normal=loadMaterialTexture(device,base/"textures/pbr_normal.btex",83,MTLPixelFormatBC5_RGUnorm,error);
    if (!_normal) return nil;
    _ormt=loadMaterialTexture(device,base/"textures/pbr_ormt.btex",98,MTLPixelFormatBC7_RGBAUnorm,error);
    _environment=loadMaterialTexture(device,base/"textures/pbr_ibl_env.btex",10,MTLPixelFormatRGBA16Float,error,3,&_environmentFallback);
    if (!_vertices || !_indices || !_cathedralVertices || !_cathedralIndices || !_taipeiVertices || !_taipeiIndices || !_shenzhenVertices || !_shenzhenIndices || !_shanghaiVertices || !_shanghaiIndices || !_policeVertices || !_policeIndices || !_microbialVertices || !_microbialIndices || !_dawnVertices || !_dawnIndices || !_ormt || !_environment) { if (error && !*error) *error=failure(@"Could not allocate mesh or material resources"); return nil; }
    MTLRenderPipelineDescriptor* pd=[MTLRenderPipelineDescriptor new];
    pd.vertexFunction=[library newFunctionWithName:@"filmMeshVertex"];
    pd.fragmentFunction=[library newFunctionWithName:sceneOcclusion ? @"filmMeshOccludedFragment" : @"filmMeshFragment"];
    pd.colorAttachments[0].pixelFormat=format; pd.depthAttachmentPixelFormat=MTLPixelFormatDepth32Float;
    if (sceneOcclusion) pd.colorAttachments[1].pixelFormat=MTLPixelFormatR32Float;
    if (!pd.vertexFunction || !pd.fragmentFunction) { if (error) *error=failure(@"Film mesh shader functions missing"); return nil; }
    _pipeline=[device newRenderPipelineStateWithDescriptor:pd error:error];
    pd.vertexFunction=[library newFunctionWithName:@"filmCityVertex"];
    if (!pd.vertexFunction) { if (error) *error=failure(@"Film city shader missing"); return nil; }
    _cityPipeline=[device newRenderPipelineStateWithDescriptor:pd error:error];
    if (sceneOcclusion) {
        pd.vertexFunction=[library newFunctionWithName:@"filmMeshVertex"];
        pd.fragmentFunction=[library newFunctionWithName:@"filmDawnWindow"];
        _windowPipeline=[device newRenderPipelineStateWithDescriptor:pd error:error];
        pd.fragmentFunction=[library newFunctionWithName:@"filmOrchidGlass"];
        if (pd.fragmentFunction) _orchidGlassPipeline=[device newRenderPipelineStateWithDescriptor:pd error:nil];
    }
    _cityVertices=[NSMutableArray new]; _cityIndices=[NSMutableArray new];
    for (auto& module : _city->layout.modules) {
        id<MTLBuffer> v=[device newBufferWithBytes:module.vertices.data() length:module.vertices.size()*sizeof(boo::BmeshVertex) options:MTLResourceStorageModeShared];
        id<MTLBuffer> i=[device newBufferWithBytes:module.indices.data() length:module.indices.size()*sizeof(uint32_t) options:MTLResourceStorageModeShared];
        if (!v || !i) { if (error) *error=failure(@"Could not allocate city module geometry"); return nil; }
        [_cityVertices addObject:v]; [_cityIndices addObject:i];
        std::vector<boo::BmeshVertex>().swap(module.vertices); std::vector<uint32_t>().swap(module.indices);
    }
    MTLDepthStencilDescriptor* dd=[MTLDepthStencilDescriptor new]; dd.depthCompareFunction=MTLCompareFunctionLess; dd.depthWriteEnabled=YES;
    _depth=[device newDepthStencilStateWithDescriptor:dd];
    dd.depthCompareFunction=MTLCompareFunctionLessEqual; _windowDepth=[device newDepthStencilStateWithDescriptor:dd];
    MTLSamplerDescriptor* sd=[MTLSamplerDescriptor new]; sd.minFilter=MTLSamplerMinMagFilterLinear; sd.magFilter=MTLSamplerMinMagFilterLinear;
    sd.mipFilter=MTLSamplerMipFilterLinear; sd.sAddressMode=MTLSamplerAddressModeRepeat; sd.tAddressMode=MTLSamplerAddressModeRepeat;
    _sampler=[device newSamplerStateWithDescriptor:sd];
    sd.sAddressMode=MTLSamplerAddressModeRepeat; sd.tAddressMode=MTLSamplerAddressModeClampToEdge;
    _environmentSampler=[device newSamplerStateWithDescriptor:sd];
    if (!_pipeline || !_cityPipeline || !_depth || !_sampler || !_environmentSampler || (sceneOcclusion && (!_windowPipeline || !_windowDepth))) { if (error && !*error) *error=failure(@"Could not initialize mesh pipeline"); return nil; }
    return self;
}
- (BOOL)orchidGlassAvailable { return _orchidGlassPipeline != nil; }
- (BOOL)environmentUsesFallback { return _environmentFallback; }
- (id<MTLTexture>)environmentTexture { return _environment; }
- (NSUInteger)cityPlacementCount { return _city->layout.placements.size(); }
- (NSUInteger)cityVisiblePlacements { return _cityVisible; }
- (NSUInteger)cityDrawInstances { return _cityDraws; }
- (NSUInteger)cityBatchCount { return _cityBatches; }
- (NSUInteger)taipeiOriginalIndexCount { return _city->taipeiOriginalIndices; }
- (NSUInteger)taipeiCompactedIndexCount { return _taipeiIndexCount; }
- (NSUInteger)shenzhenOriginalIndexCount { return _city->shenzhenOriginalIndices; }
- (NSUInteger)shenzhenCompactedIndexCount { return _shenzhenIndexCount; }
- (BOOL)setSharedCamera:(const FilmSharedCameraSnapshot*)snapshot seconds:(float)seconds width:(NSUInteger)width height:(NSUInteger)height {
    _sharedCamera.reset();
    if(!snapshot)return YES;
    if(!macfilm::shared::matches(snapshot,seconds,width,height))return NO;
    _sharedCamera=macfilm::shared::camera(*snapshot);
    _sharedIrisAngle=snapshot->irisAngle;
    _sharedMotionScale=snapshot->motionScale;
    _sharedReducedFlash=snapshot->reducedFlash;
    _sharedFrame=static_cast<int64_t>(snapshot->frame);
    return YES;
}
- (NSUInteger)triangleCount { return _indexCount/3; }
- (NSUInteger)cathedralTriangleCount { return _cathedralIndexCount/3; }
- (NSUInteger)taipeiTriangleCount { return (_taipeiIndexCount+_basinIndexCount)/3; }
- (BOOL)taipeiPoolReplaceable { return _taipeiPoolReplaceable; }
- (NSData *)taipeiDepthVertices {
    if (!_knownTaipeiHero) return nil;
    const auto* sub = macfilm::taipeiDepthSubmesh(_taipeiSubmeshes);
    if (!sub || uint64_t(sub->firstIndex) + sub->indexCount > _taipeiIndices.length / sizeof(uint32_t)) return nil;
    const auto* vertices = static_cast<const boo::BmeshVertex*>(_taipeiVertices.contents);
    const auto* indices = static_cast<const uint32_t*>(_taipeiIndices.contents);
    if (!vertices || !indices) return nil;
    NSMutableData *ordered = [NSMutableData dataWithCapacity:size_t(sub->indexCount) * sizeof(boo::BmeshVertex)];
    for (size_t i = 0; i < sub->indexCount; ++i) {
        const auto vertex = indices[size_t(sub->firstIndex) + i];
        if (vertex >= _taipeiVertices.length / sizeof(boo::BmeshVertex)) return nil;
        [ordered appendBytes:&vertices[vertex] length:sizeof(boo::BmeshVertex)];
    }
    return ordered;
}
- (NSUInteger)surveyedBasinTriangleCount { return _basinIndexCount/3; }
- (NSUInteger)replacedGroundSubmeshCount { return _replacedGroundSubmeshCount; }
- (NSUInteger)shenzhenTriangleCount { return _shenzhenIndexCount/3; }
- (NSUInteger)shanghaiTriangleCount { return _shanghaiIndexCount/3; }
- (NSUInteger)shanghaiPoliceTriangleCount { return _policeIndexCount/3; }
- (NSUInteger)microbialTriangleCount { return _microbialIndexCount/3; }
- (NSUInteger)dawnTriangleCount { return _dawnIndexCount/3; }
- (BOOL)usesBakedParcel { return _parcelPhysics.find("parcel_case") != nullptr; }
- (id<MTLBuffer>)canopyVertices { return _canopyVertices; }
- (id<MTLBuffer>)canopyIndices { return _canopyVertices ? _canopy.indices() : nil; }
- (id<MTLBuffer>)canopyFirstIndices { return _canopyVertices ? _canopy.firstIndices() : nil; }
- (NSString*)bakedClothStatus { return _bakedClothStatus ?: @"Inactive outside cloth cues"; }
- (BOOL)usesBakedIris {
    for (int i=0;i<4;++i) if (!_irisPhysics.find("iris_vane_"+std::to_string(i))) return NO;
    return YES;
}
- (void)encode:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds aspect:(float)aspect textured:(BOOL)textured {
    [self encode:encoder seconds:seconds aspect:aspect textured:textured sceneDistance:nil];
}
- (void)encode:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds aspect:(float)aspect textured:(BOOL)textured sceneDistance:(id<MTLTexture>)sceneDistance {
    [self encode:encoder seconds:seconds aspect:aspect materialOptions:textured ? 7u : 0u sceneDistance:sceneDistance];
}
- (void)encode:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds aspect:(float)aspect materialOptions:(uint32_t)options sceneDistance:(id<MTLTexture>)sceneDistance {
    [self encode:encoder seconds:seconds aspect:aspect materialOptions:options sceneOptions:431u sceneDistance:sceneDistance];
}
- (void)encode:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds aspect:(float)aspect materialOptions:(uint32_t)options sceneOptions:(uint32_t)sceneOptions sceneDistance:(id<MTLTexture>)sceneDistance {
    NSCAssert(!_sceneOcclusion || sceneDistance, @"Occlusion-enabled film mesh requires scene distance");
    _cityVisible=0; _cityDraws=0; _cityBatches=0;
    _canopyVertices=nil;
    _bakedClothStatus=@"Inactive outside cloth cues";
    const auto sample=_sharedCamera ? _sharedFrame : static_cast<int64_t>(seconds*48000);
    const float motion=boo::cityFlightMotion(_sharedCamera && _sharedReducedFlash, _sharedCamera ? _sharedMotionScale : 1.f);
    // The original cutaway is screen-space: no city or hero meshes are drawn.
    if (macfilm::orbitalActive(sample)) return;
    const bool river=macfilm::shanghaiActive(sample);
    const auto camera=_sharedCamera.value_or(macfilm::filmCamera(sample));
    const float x=std::clamp((seconds-335.5f)/6.0f,0.f,1.f), care=x*x*x*(x*(x*6.f-15.f)+10.f);
    const float position[3]{.402f*care,5.85f-2.113f*care,5.5f+.735f*care};
    Uniforms uniform{};
    uniform.seconds=seconds;
    boo::writeModelTransform(uniform.rows,position,-.10f-.08f*care,0,0,1.05f*(1.f-.962f*care));
    float f[3]{camera.target[0]-camera.eye[0],camera.target[1]-camera.eye[1],camera.target[2]-camera.eye[2]}; normalize(f);
    float r[3]{camera.up[1]*f[2]-camera.up[2]*f[1],camera.up[2]*f[0]-camera.up[0]*f[2],camera.up[0]*f[1]-camera.up[1]*f[0]}; normalize(r);
    const float u[3]{f[1]*r[2]-f[2]*r[1],f[2]*r[0]-f[0]*r[2],f[0]*r[1]-f[1]*r[0]};
    for (int i=0;i<3;++i) { uniform.rows[12+i]=camera.eye[i]; uniform.rows[16+i]=r[i]; uniform.rows[20+i]=u[i]; uniform.rows[24+i]=f[i]; }
    uniform.rows[15]=camera.fovYRadians; uniform.rows[19]=aspect; uniform.materialOptions=options;
    [encoder setRenderPipelineState:_pipeline]; [encoder setDepthStencilState:_depth]; [encoder setCullMode:MTLCullModeNone];
    [encoder setFragmentTexture:_albedo atIndex:0]; [encoder setFragmentSamplerState:_sampler atIndex:0];
    if (_sceneOcclusion) [encoder setFragmentTexture:sceneDistance atIndex:1];
    [encoder setFragmentTexture:_normal atIndex:2]; [encoder setFragmentTexture:_ormt atIndex:3];
    if ((sceneOptions&1u) && !macfilm::shenzhenActive(seconds) && !river) {
        [encoder setVertexBuffer:_vertices offset:0 atIndex:0];
        [encoder setVertexBytes:&uniform length:sizeof(uniform) atIndex:1]; [encoder setFragmentBytes:&uniform length:sizeof(uniform) atIndex:1];
        for (const auto& part : _orchidSubmeshes) {
            if ((sceneOptions&4096u) && (part.material==3 || part.material==4)) continue;
            macfilm::heroOrchidTransform(part.part,seconds,camera.revealOpen01,uniform.rows);
            [encoder setVertexBytes:&uniform length:sizeof(uniform) atIndex:1]; [encoder setFragmentBytes:&uniform length:sizeof(uniform) atIndex:1];
            [encoder drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:part.indexCount indexType:MTLIndexTypeUInt32 indexBuffer:_indices indexBufferOffset:part.firstIndex*sizeof(uint32_t)];
            if (!(sceneOptions&16384u) && macfilm::planterOrchidsActive(seconds)) for (uint32_t plant=0;plant<2;++plant) {
                macfilm::planterOrchidTransform(part.part,seconds,plant,uniform.rows);
                [encoder setVertexBytes:&uniform length:sizeof(uniform) atIndex:1]; [encoder setFragmentBytes:&uniform length:sizeof(uniform) atIndex:1];
                [encoder drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:part.indexCount indexType:MTLIndexTypeUInt32 indexBuffer:_indices indexBufferOffset:part.firstIndex*sizeof(uint32_t)];
            }
        }
    }
    if ((sceneOptions&2u) && !river) {
        const auto& layout=boo::canopyClothLayout();
        if (macfilm::cathedralPartActive(layout.firstPart,seconds)) {
            if (!_keepsStaticCanopy) _canopyVertices=_canopy.sample(_device,seconds,motion);
            _bakedClothStatus=_canopyVertices ? @"Encoded: baked canopy poses" : _keepsStaticCanopy
                ? @"Fallback: rest canopy shared with the current ray path" : @"Fallback: canopy bake unavailable";
        }
        for (size_t j=0;j<_cathedralSubmeshes.size();++j) {
            const auto& part=_cathedralSubmeshes[j];
            if (!macfilm::cathedralPartActive(part.part,seconds)) continue;
            const auto first=_canopyVertices ? _canopy.firstIndex(j) : UINT32_MAX;
            const bool cloth=first!=UINT32_MAX;
            const float partPosition[3]{0,macfilm::cathedralPartY(part.part,seconds),0};
            boo::writeModelTransform(uniform.rows,partPosition,0,0,0,1);
            [encoder setVertexBuffer:cloth ? _canopyVertices : _cathedralVertices offset:0 atIndex:0];
            [encoder setVertexBytes:&uniform length:sizeof(uniform) atIndex:1]; [encoder setFragmentBytes:&uniform length:sizeof(uniform) atIndex:1];
            [encoder drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:part.indexCount indexType:MTLIndexTypeUInt32
                               indexBuffer:cloth ? _canopy.indices() : _cathedralIndices
                         indexBufferOffset:size_t(cloth ? first : part.firstIndex)*sizeof(uint32_t)];
        }
    }
    if ((sceneOptions&4u) && !river) {
        const auto kit=macfilm::taipeiPlacement(seconds);
        const float kitPosition[3]{kit.x,kit.y,kit.z};
        boo::writeModelTransform(uniform.rows,kitPosition,0,0,0,kit.scale);
        [encoder setVertexBytes:&uniform length:sizeof(uniform) atIndex:1]; [encoder setFragmentBytes:&uniform length:sizeof(uniform) atIndex:1];
        [encoder setVertexBuffer:_taipeiVertices offset:0 atIndex:0];
        for (const auto& part : _taipeiSubmeshes) {
            if ((sceneOptions&131072u) && part.part==1 && part.material==7) continue;
            if ((sceneOptions&524288u) && part.part==macfilm::kTaipeiDepthPart && part.material==macfilm::kTaipeiDepthMaterial) continue;
            if (!macfilm::taipeiPartActive(part.part,seconds)) continue;
            [encoder drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:part.indexCount indexType:MTLIndexTypeUInt32
                               indexBuffer:_taipeiIndices indexBufferOffset:part.firstIndex*sizeof(uint32_t)];
        }
        if (_basinIndices && macfilm::taipeiPartActive(6,seconds)) {
            [encoder setVertexBuffer:_basinVertices offset:0 atIndex:0];
            [encoder drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:_basinIndexCount indexType:MTLIndexTypeUInt32
                               indexBuffer:_basinIndices indexBufferOffset:0];
        }
        if (seconds>=0 && seconds<boo::kLastLightEnd) {
            const auto posed=_banner.sample(_device,seconds,motion);
            _bakedClothStatus=posed ? @"Encoded: baked opening banner pose" : @"Fallback: opening banner bake unavailable";
            const float origin[3]{};
            boo::writeModelTransform(uniform.rows,origin,0,0,0,1);
            [encoder setVertexBytes:&uniform length:sizeof(uniform) atIndex:1]; [encoder setFragmentBytes:&uniform length:sizeof(uniform) atIndex:1];
            for (size_t i=0;i<_bannerSubmeshes.size();++i) {
                const bool cloth=i==1 && posed;
                [encoder setVertexBuffer:cloth ? posed : _bannerVertices[i] offset:0 atIndex:0];
                for (size_t j=0;j<_bannerSubmeshes[i].size();++j) {
                    const auto& part=_bannerSubmeshes[i][j];
                    const auto first=cloth ? _banner.firstIndex(j) : part.firstIndex;
                    [encoder drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:part.indexCount indexType:MTLIndexTypeUInt32
                                       indexBuffer:cloth ? _banner.indices() : _bannerIndices[i] indexBufferOffset:size_t(first)*sizeof(uint32_t)];
                }
            }
        }
    }
    if ((sceneOptions&8u) && macfilm::shenzhenActive(seconds)) {
        [encoder setVertexBuffer:_shenzhenVertices offset:0 atIndex:0];
        for (const auto& part : _shenzhenSubmeshes) {
            if((sceneOptions&32768u) && macfilm::glass::matches(macfilm::glass::at(seconds),1u,part.part,part.material)) continue;
            if ((sceneOptions&16u) && part.part>=100 && part.part<=125) continue;
            macfilm::shenzhenPartTransform(part.part,seconds,uniform.rows);
            [encoder setVertexBytes:&uniform length:sizeof(uniform) atIndex:1]; [encoder setFragmentBytes:&uniform length:sizeof(uniform) atIndex:1];
            [encoder drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:part.indexCount indexType:MTLIndexTypeUInt32
                               indexBuffer:_shenzhenIndices indexBufferOffset:part.firstIndex*sizeof(uint32_t)];
        }
    }
    if ((sceneOptions&32u) && river) {
        const float origin[3]{0,0,0}; boo::writeModelTransform(uniform.rows,origin,0,0,0,1);
        [encoder setVertexBytes:&uniform length:sizeof(uniform) atIndex:1]; [encoder setFragmentBytes:&uniform length:sizeof(uniform) atIndex:1];
        [encoder setVertexBuffer:_shanghaiVertices offset:0 atIndex:0];
        [encoder drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:_shanghaiIndexCount indexType:MTLIndexTypeUInt32 indexBuffer:_shanghaiIndices indexBufferOffset:0];
        if (!(sceneOptions&64u)) {
            [encoder setVertexBuffer:_policeVertices offset:0 atIndex:0];
            for (const auto& part : _policeSubmeshes) {
            if((sceneOptions&32768u) && macfilm::glass::matches(macfilm::glass::at(seconds),0u,part.part,part.material)) continue;
                macfilm::shanghaiPoliceTransform(part.part,seconds,uniform.rows);
                [encoder setVertexBytes:&uniform length:sizeof(uniform) atIndex:1]; [encoder setFragmentBytes:&uniform length:sizeof(uniform) atIndex:1];
                [encoder drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:part.indexCount indexType:MTLIndexTypeUInt32
                                   indexBuffer:_policeIndices indexBufferOffset:part.firstIndex*sizeof(uint32_t)];
            }
        }
    }
    if ((sceneOptions&128u) && !river) {
        [encoder setVertexBuffer:_microbialVertices offset:0 atIndex:0];
        for (const auto& part : _microbialSubmeshes) {
            if (!macfilm::microbialActive(part.part,seconds)) continue;
            macfilm::microbialTransform(part.part,seconds,_irisPhysics,uniform.rows,_sharedCamera ? _sharedIrisAngle : .5f);
            [encoder setVertexBytes:&uniform length:sizeof(uniform) atIndex:1]; [encoder setFragmentBytes:&uniform length:sizeof(uniform) atIndex:1];
            [encoder drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:part.indexCount indexType:MTLIndexTypeUInt32
                               indexBuffer:_microbialIndices indexBufferOffset:part.firstIndex*sizeof(uint32_t)];
        }
    }
    if ((sceneOptions&256u) && !river) {
        macfilm::dawnTransform(seconds,uniform.rows);
        [encoder setVertexBytes:&uniform length:sizeof(uniform) atIndex:1]; [encoder setFragmentBytes:&uniform length:sizeof(uniform) atIndex:1];
        [encoder setVertexBuffer:_dawnVertices offset:0 atIndex:0];
        for (const auto& part : _dawnSubmeshes) {
            if((sceneOptions&32768u) && macfilm::glass::matches(macfilm::glass::at(seconds),6u,part.part,part.material)) continue;
            if (!macfilm::dawnActive(part.part,seconds)) continue;
            if ((sceneOptions&1024u) && part.part==237 && part.material==40) continue;
            [encoder drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:part.indexCount indexType:MTLIndexTypeUInt32
                               indexBuffer:_dawnIndices indexBufferOffset:part.firstIndex*sizeof(uint32_t)];
        }
    }
    const float parcelSeconds = _sharedCamera ? float(double(sample)/48000.0) : seconds;
    if ((sceneOptions&4u) && !(sceneOptions&2048u) && !river && macfilm::parcelActive(parcelSeconds)) {
        const float motionScale = _sharedCamera ? _sharedMotionScale : 1.f;
        const bool reducedFlash = _sharedCamera && _sharedReducedFlash;
        for (uint32_t part=boo::kParcelCase;part<=boo::kParcelDock;++part) {
            const auto index=part-boo::kParcelCase;
            macfilm::parcelTransform(part,parcelSeconds,_parcelPhysics,uniform.rows,motionScale,reducedFlash);
            [encoder setVertexBuffer:_parcelVertices[index] offset:0 atIndex:0];
            [encoder setVertexBytes:&uniform length:sizeof(uniform) atIndex:1]; [encoder setFragmentBytes:&uniform length:sizeof(uniform) atIndex:1];
            for (const auto& sub : _parcelSubmeshes[index])
                [encoder drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:sub.indexCount indexType:MTLIndexTypeUInt32 indexBuffer:_parcelIndices[index] indexBufferOffset:sub.firstIndex*sizeof(uint32_t)];
        }
    }
    // Original city instances share the current HDR/depth pass. They are not
    // included in the separate, partial ray-shadow acceleration structure.
    const bool shenzhen=macfilm::shenzhenActive(seconds);
    const uint32_t kit=shenzhen ? 1u : 2u;
    if (!river && !(sceneOptions&512u) && ((shenzhen && (sceneOptions&8u)) || (!shenzhen && (sceneOptions&4u)))) {
        const auto rows=macfilm::city::kitTransform(kit,seconds);
        const auto selected=_city->select(camera,aspect,kit,rows,false);
        const auto draws=_city->draws(selected,rows);
        _cityVisible=selected.size(); _cityDraws=draws.size();
        std::map<std::pair<uint32_t,uint32_t>,std::vector<std::array<float,12>>> batches;
        for (const auto& draw : draws) batches[{draw.module,draw.submesh}].push_back(draw.rows);
        _cityBatches=batches.size();
        [encoder setRenderPipelineState:_cityPipeline];
        [encoder setVertexBytes:&uniform length:sizeof(uniform) atIndex:1];
        [encoder setFragmentBytes:&uniform length:sizeof(uniform) atIndex:1];
        for (const auto& [key,instances] : batches) {
            id<MTLBuffer> buffer=[_device newBufferWithBytes:instances.data() length:instances.size()*sizeof(instances[0]) options:MTLResourceStorageModeShared];
            const auto& sub=_city->layout.modules[key.first].submeshes[key.second];
            [encoder setVertexBuffer:_cityVertices[key.first] offset:0 atIndex:0];
            [encoder setVertexBuffer:buffer offset:0 atIndex:2];
            [encoder drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:sub.indexCount indexType:MTLIndexTypeUInt32 indexBuffer:_cityIndices[key.first] indexBufferOffset:sub.firstIndex*sizeof(uint32_t) instanceCount:instances.size()];
        }
    }
}
- (void)encodeOrchidGlass:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds aspect:(float)aspect sceneColor:(id<MTLTexture>)color sceneDistance:(id<MTLTexture>)distance {
    NSCAssert(_sceneOcclusion && _orchidGlassPipeline && color && distance,@"Orchid glass requires a scene snapshot");
    const auto camera=_sharedCamera.value_or(macfilm::filmCamera(static_cast<int64_t>(seconds*48000)));
    Uniforms uniform{}; const float position[3]{0,5.85f,5.5f}; boo::writeModelTransform(uniform.rows,position,-.10f,0,0,1.05f);
    float f[3]{camera.target[0]-camera.eye[0],camera.target[1]-camera.eye[1],camera.target[2]-camera.eye[2]}; normalize(f);
    float r[3]{camera.up[1]*f[2]-camera.up[2]*f[1],camera.up[2]*f[0]-camera.up[0]*f[2],camera.up[0]*f[1]-camera.up[1]*f[0]}; normalize(r);
    const float up[3]{f[1]*r[2]-f[2]*r[1],f[2]*r[0]-f[0]*r[2],f[0]*r[1]-f[1]*r[0]};
    for(int i=0;i<3;++i) { uniform.rows[12+i]=camera.eye[i]; uniform.rows[16+i]=r[i]; uniform.rows[20+i]=up[i]; uniform.rows[24+i]=f[i]; }
    uniform.rows[15]=camera.fovYRadians; uniform.rows[19]=aspect;
    [encoder setRenderPipelineState:_orchidGlassPipeline]; [encoder setDepthStencilState:_windowDepth]; [encoder setCullMode:MTLCullModeNone];
    [encoder setVertexBuffer:_vertices offset:0 atIndex:0]; [encoder setVertexBytes:&uniform length:sizeof(uniform) atIndex:1]; [encoder setFragmentBytes:&uniform length:sizeof(uniform) atIndex:1];
    [encoder setFragmentTexture:color atIndex:0]; [encoder setFragmentTexture:distance atIndex:1]; [encoder setFragmentTexture:_environment atIndex:2]; [encoder setFragmentSamplerState:_environmentSampler atIndex:0];
    for(const auto& part:_orchidSubmeshes) if(part.material==3 || part.material==4) {
        macfilm::heroOrchidTransform(part.part,seconds,camera.revealOpen01,uniform.rows);
        [encoder setVertexBytes:&uniform length:sizeof(uniform) atIndex:1]; [encoder setFragmentBytes:&uniform length:sizeof(uniform) atIndex:1];
        [encoder drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:part.indexCount indexType:MTLIndexTypeUInt32 indexBuffer:_indices indexBufferOffset:part.firstIndex*sizeof(uint32_t)];
        if (macfilm::planterOrchidsActive(seconds)) for(uint32_t plant=0;plant<2;++plant) {
            macfilm::planterOrchidTransform(part.part,seconds,plant,uniform.rows);
            [encoder setVertexBytes:&uniform length:sizeof(uniform) atIndex:1]; [encoder setFragmentBytes:&uniform length:sizeof(uniform) atIndex:1];
            [encoder drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:part.indexCount indexType:MTLIndexTypeUInt32 indexBuffer:_indices indexBufferOffset:part.firstIndex*sizeof(uint32_t)];
        }
    }
}
- (NSUInteger)dawnWindowSubmeshCount {
    return std::count_if(_dawnSubmeshes.begin(),_dawnSubmeshes.end(),[](const auto& part){return part.part==237 && part.material==40;});
}
- (void)encodeDawnWindow:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds aspect:(float)aspect sceneColor:(id<MTLTexture>)color sceneDistance:(id<MTLTexture>)distance {
    NSCAssert(_sceneOcclusion && color && distance,@"Dawn glass requires the scene snapshot");
    const auto camera=_sharedCamera.value_or(macfilm::filmCamera(static_cast<int64_t>(seconds*48000)));
    Uniforms uniform{}; macfilm::dawnTransform(seconds,uniform.rows);
    float f[3]{camera.target[0]-camera.eye[0],camera.target[1]-camera.eye[1],camera.target[2]-camera.eye[2]}; normalize(f);
    float r[3]{camera.up[1]*f[2]-camera.up[2]*f[1],camera.up[2]*f[0]-camera.up[0]*f[2],camera.up[0]*f[1]-camera.up[1]*f[0]}; normalize(r);
    const float up[3]{f[1]*r[2]-f[2]*r[1],f[2]*r[0]-f[0]*r[2],f[0]*r[1]-f[1]*r[0]};
    for(int i=0;i<3;++i) { uniform.rows[12+i]=camera.eye[i]; uniform.rows[16+i]=r[i]; uniform.rows[20+i]=up[i]; uniform.rows[24+i]=f[i]; }
    uniform.rows[15]=camera.fovYRadians; uniform.rows[19]=aspect; uniform.rows[23]=seconds;
    [encoder setRenderPipelineState:_windowPipeline]; [encoder setDepthStencilState:_windowDepth];
    [encoder setCullMode:MTLCullModeBack]; [encoder setVertexBuffer:_dawnVertices offset:0 atIndex:0];
    [encoder setVertexBytes:&uniform length:sizeof(uniform) atIndex:1]; [encoder setFragmentBytes:&uniform length:sizeof(uniform) atIndex:1];
    [encoder setFragmentTexture:color atIndex:0]; [encoder setFragmentTexture:distance atIndex:1]; [encoder setFragmentTexture:_environment atIndex:2];
    [encoder setFragmentSamplerState:_environmentSampler atIndex:0];
    for(const auto& part:_dawnSubmeshes) if(part.part==237 && part.material==40 && macfilm::dawnActive(part.part,seconds)) {
        [encoder drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:part.indexCount indexType:MTLIndexTypeUInt32 indexBuffer:_dawnIndices indexBufferOffset:part.firstIndex*sizeof(uint32_t)];
    }
}

@end
