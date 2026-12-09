#import "FilmRayPassPrivate.hpp"
#include "../mac-film-shared-camera/CameraInterop.hpp"
#include "../mac-film-ray-vehicles/Vehicles.hpp"
#include "../mac-film-ray-parcel/Parcel.hpp"
#include <cstring>
using namespace macfilm::rays;
namespace {
void require(bool ok, const char *why) {
    if (!ok)
        throw std::runtime_error(why);
}
Demand request(uint64_t sample, uint64_t sequence, const FilmLiveSceneResult *live,
               const FilmSharedCameraSnapshot *camera, BOOL partial, BOOL wetness, const macfilm::path::Sampling &sampling) {
    require(live && camera && live->valid && live->status == FilmLiveSceneReady && !live->seeking &&
                sample < 360ull * 48000 && sample == live->frame && sequence == live->timeline &&
                sample == camera->frame && sequence == camera->timeline,
            "No valid exact source frame after seek");
    require(live->quality <= 4 && live->effectsDetail <= 2 && camera->quality == live->quality &&
                camera->effectsDetail == live->effectsDetail &&
                camera->motionScale == live->motionScale && camera->midnight == live->midnight &&
                camera->reducedFlash == live->reducedFlash && camera->irisAngle == live->irisAngle &&
                camera->audioLow == live->low && camera->editionToken==live->editionToken &&
                bool(live->editionToken & 1u)==bool(live->midnight),
            "Inconsistent source camera/controls");
    require(memcmp(&camera->camera, &live->camera, sizeof(live->camera)) == 0 &&
                !memcmp(camera->originalScene.bytes, live->scene.bytes, sizeof(live->scene.bytes)),
            "Source camera and Scene differ");
    Demand d;
    d.timingValid = true;
    d.timeline = sequence;
    d.sceneRevision = 1;d.editionToken=live->editionToken;
    d.coverage = partial ? Coverage::CatalogWithGeneratedGeometry : Coverage::FullFilm;
    auto &f = d.frame;
    f.samplePosition = sample;
    f.presentationFrame = sample;
    f.reducedFlash = live->reducedFlash;
    f.motionScale = live->motionScale;
    f.edition = live->midnight ? boo::Edition::Midnight : boo::Edition::Family;
    f.qualityPreset = static_cast<boo::QualityPresetId>(live->quality);
    f.effectsDetail = live->effectsDetail;
    f.moodIrisAngle = live->irisAngle;
    f.moodIntensity = live->lightTension;
    f.moodPaletteAccent = live->spectralShift;
    f.moodBloomStrength = live->bloom;
    f.moodCutAccent = live->cutAccent;
    f.audioReactive = {live->low, live->mid, live->high, live->beat, live->level};
    d.camera = macfilm::shared::camera(*camera);
    memcpy(&d.scene, live->scene.bytes, sizeof(d.scene));
    require(d.scene.width == camera->width && d.scene.height == camera->height,
            "Camera viewport differs");
    // Mirror the graph's local source-material option only after shared live Scene validation.
    if (wetness && f.qualityPreset != boo::QualityPresetId::Lite)
        d.scene.interFlags |= 1u << 24;
    require(sampling.apply(d.scene), "Unsupported original path settings, lighting or temporal guides");
    return d;
}
} // namespace
@interface FilmPathEvidence ()
- (instancetype)initWithBuffer:(id<MTLBuffer>)buffer command:(id<MTLCommandBuffer>)command;
@end
@implementation FilmPathEvidence {
    id<MTLBuffer> _buffer;
    __weak id<MTLCommandBuffer> _command;
}
- (instancetype)initWithBuffer:(id<MTLBuffer>)buffer command:(id<MTLCommandBuffer>)command {
    if ((self = [super init])) { _buffer = buffer; _command = command; }
    return self;
}
- (NSInteger)fourPathMarkerForCommand:(id<MTLCommandBuffer>)command {
    if (!command || command != _command || command.status != MTLCommandBufferStatusCompleted) return -1;
    return ((const uint32_t *)_buffer.contents)[2] & 1u;
}
- (NSUInteger)queryCountForCommand:(id<MTLCommandBuffer>)command {
    return [self fourPathMarkerForCommand:command] < 0 ? 0 : ((const uint32_t *)_buffer.contents)[1];
}
@end
@implementation FilmRayPass {
    macfilm::path::Sampling _sampling;
    FilmPathEvidence *_lastPathEvidence;
    std::unique_ptr<Coordinator> _coordinator;
    std::unique_ptr<RayOverlay> _overlay;
    Materials _materials;
    std::optional<uint64_t> _timeline;
    BOOL _sourceSplitEnabled;
    NSString *_status;
    NSUInteger _drawCount, _instanceCount, _cityDrawCount, _cityInstanceCount;
    BOOL _includesCityMotion;
}
- (instancetype)initWithCatalog:(std::shared_ptr<const boo::scene::Catalog>)catalog
                         device:(id<MTLDevice>)device
                      materials:(Materials)materials
                         raster:(NSURL *)raster
                           rays:(NSURL *)rays
                      assetRoot:(NSURL *)assetRoot
                     cityMotion:(BOOL)cityMotion
                          error:(NSError **)error {
    if (!(self = [super init]))
        return nil;
    try {
        std::string why;
        _overlay = RayOverlay::create(device, raster.fileSystemRepresentation,
                                      rays.fileSystemRepresentation, why);
        require(bool(_overlay), why.c_str());
        auto vehicles = makeFilmVehicles("en-US", true, bool(cityMotion), why);
        _includesCityMotion = cityMotion;
        require(bool(vehicles), why.c_str());
        auto geometry = appendParcel(std::move(vehicles), assetRoot.fileSystemRepresentation, why);
        require(bool(geometry), why.c_str());
        _coordinator = Coordinator::create(device, std::move(catalog), std::move(geometry), 3, why);
        require(bool(_coordinator), why.c_str());
        if ([[NSProcessInfo processInfo].environment[@"BOO_ORIGINAL_RAY_PIPELINE"] isEqualToString:@"1"]) _coordinator->enableCurrentPipeline();
        _materials = materials;
        _status = @"Waiting for exact source scene";
        return self;
    } catch (const std::exception &e) {
        if (error)
            *error = [NSError errorWithDomain:@"FilmRayPass"
                                         code:1
                                     userInfo:@{NSLocalizedDescriptionKey : @(e.what())}];
        return nil;
    }
}
- (BOOL)includesCityMotion { return _includesCityMotion; }
- (FilmPathEvidence *)lastPathEvidence { return _lastPathEvidence; }
- (BOOL)enableSourceSplit {
    std::string reason;
    if (!_overlay->enableSplit(reason)) { _status=@(reason.c_str());return NO; }
    if (!_sourceSplitEnabled) { [self invalidate];_sourceSplitEnabled=YES; }
    return YES;
}
- (BOOL)configurePathLevel:(NSUInteger)level varySeed:(BOOL)vary seed:(uint32_t)seed {
    if (level > 3 || (vary && !level) || (!vary && seed)) return NO;
    if (_sampling.level != level || _sampling.varySeed != bool(vary) || _sampling.seed != seed) {
        [self invalidate];
        _sampling = {unsigned(level),bool(vary),seed,level == 3};
    }
    return YES;
}
- (NSString *)status {
    return _status;
}
- (NSUInteger)cityDrawCount { return _cityDrawCount; }
- (NSUInteger)cityInstanceCount { return _cityInstanceCount; }
- (NSUInteger)drawCount {
    return _drawCount;
}
- (NSUInteger)instanceCount {
    return _instanceCount;
}
- (void)invalidate {
    _coordinator->reset(_timeline.value_or(0), 1);
    _timeline.reset();
    _drawCount = _instanceCount = _cityDrawCount = _cityInstanceCount = 0;
    _lastPathEvidence = nil;
    _status = @"Fallback — ray timing invalid";
}
- (BOOL)primeCurrentSample:(uint64_t)sample
              timeline:(uint64_t)timeline
                  live:(const FilmLiveSceneResult *)live
                camera:(const FilmSharedCameraSnapshot *)camera
          allowPartial:(BOOL)partial {
    return [self prefetchSample:sample timeline:timeline live:live camera:camera allowPartial:partial current:YES];
}
- (BOOL)prefetchSample:(uint64_t)sample
              timeline:(uint64_t)timeline
                  live:(const FilmLiveSceneResult *)live
                camera:(const FilmSharedCameraSnapshot *)camera
          allowPartial:(BOOL)partial {
    return [self prefetchSample:sample timeline:timeline live:live camera:camera allowPartial:partial current:NO];
}
- (BOOL)prefetchSample:(uint64_t)sample
              timeline:(uint64_t)timeline
                  live:(const FilmLiveSceneResult *)live
                camera:(const FilmSharedCameraSnapshot *)camera
          allowPartial:(BOOL)partial current:(BOOL)current {
    try {
        auto d = request(sample, timeline, live, camera, partial, _sourceWetnessEnabled, _sampling);
        if (_sourceSplitEnabled) d.scene.interFlags |= 16u; // identical at prefetch and acquisition
        if (!_timeline || *_timeline != timeline) {
            _coordinator->reset(timeline, 1);
            _timeline = timeline;
        }
        auto r = current ? _coordinator->primeCurrent(d) : _coordinator->prefetch(d);
        _status = r.state == Availability::Ready ? @"Exact ray scene prepared" : @(r.reason.c_str());
        return r.state == Availability::Ready;
    } catch (const std::exception &e) {
        [self invalidate];
        _status = @(e.what());
        return NO;
    }
}
- (BOOL)encodeAfterSourceOpaque:(id<MTLCommandBuffer>)command
                         sample:(uint64_t)sample
                       timeline:(uint64_t)timeline
                           live:(const FilmLiveSceneResult *)live
                         camera:(const FilmSharedCameraSnapshot *)camera
                   allowPartial:(BOOL)partial
                            hdr:(id<MTLTexture>)hdr
                    storedDepth:(id<MTLTexture>)depth
                         tensor:(id<MTLTexture>)tensor {
    return [self encodeAfterSourceOpaque:command sample:sample timeline:timeline live:live camera:camera allowPartial:partial hdr:hdr storedDepth:depth tensor:tensor splitGuides:nil];
}
- (BOOL)encodeAfterSourceOpaque:(id<MTLCommandBuffer>)command
                         sample:(uint64_t)sample
                       timeline:(uint64_t)timeline
                           live:(const FilmLiveSceneResult *)live
                         camera:(const FilmSharedCameraSnapshot *)camera
                   allowPartial:(BOOL)partial
                            hdr:(id<MTLTexture>)hdr
                    storedDepth:(id<MTLTexture>)depth
                         tensor:(id<MTLTexture>)tensor
                    splitGuides:(NSArray<id<MTLTexture>> *)guides {
    _drawCount = _instanceCount = _cityDrawCount = _cityInstanceCount = 0;
    _lastPathEvidence = nil;
    try {
        auto d = request(sample, timeline, live, camera, partial, _sourceWetnessEnabled, _sampling);
        if (_sourceSplitEnabled) d.scene.interFlags |= 16u; // identical at prefetch and acquisition
        require(_timeline && *_timeline == timeline, "No current ray preparation");
        SplitGuides split{};
        if (guides) {
            require(_sourceSplitEnabled && guides.count == 4,"Incomplete split ray guide set");
            split={guides[0],guides[1],guides[2],guides[3]};
        }
        auto r = _overlay->encode(*_coordinator, d, command, hdr, depth, _materials, tensor, _sampling, guides ? &split : nullptr, _sourceCityRasterCount);
        if (r.pathEvidence) _lastPathEvidence = [[FilmPathEvidence alloc] initWithBuffer:r.pathEvidence command:command];
        _drawCount = r.draws;
        _instanceCount = r.instances;
        _cityDrawCount = r.cityDraws; _cityInstanceCount = r.cityInstances;
        _status = r.encoded
                      ? (_includesCityMotion ? @"Encoded original rays on authored opaque surfaces; scene geometry partial; vessel/buoy ray coverage configured, primary surfaces remain raster" : @"Encoded original rays on authored opaque surfaces; scene geometry partial")
                      : @(r.reason.c_str());
        if (r.encoded && _cityInstanceCount) _status = [_status stringByAppendingFormat:@"; %lu source city instances encoded for ray shading", (unsigned long)_cityInstanceCount];
        if(r.encoded && r.currentBuildBytes) _status=[_status stringByAppendingString:@"; exact current TLAS encoded on this command"];
        return r.encoded;
    } catch (const std::exception &e) {
        [self invalidate];
        _status = @(e.what());
        return NO;
    }
}
@end
