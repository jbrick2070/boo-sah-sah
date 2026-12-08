#import "CityMetalRenderer.h"
#include "CityLayout.hpp"
#include "../mac-film-mesh/FilmCamera.hpp"
#include <cmath>
#include <map>
#include <memory>
#include <utility>
#include <vector>

namespace {
struct Camera { float values[16]; };
NSError* failure(NSString* message) { return [NSError errorWithDomain:@"CityMetalRenderer" code:1 userInfo:@{NSLocalizedDescriptionKey:message}]; }
void normalize(float* v) { const float n=std::hypot(v[0],v[1],v[2]); for(int i=0;i<3;++i) v[i]/=n; }
}
@implementation CityMetalRenderer {
    id<MTLDevice> _device;
    id<MTLRenderPipelineState> _pipeline;
    id<MTLDepthStencilState> _depth;
    NSMutableArray<id<MTLBuffer>>* _vertices;
    NSMutableArray<id<MTLBuffer>>* _indices;
    std::unique_ptr<macfilm::city::Scene> _scene;
    NSUInteger _lastVisiblePlacements,_lastInstances,_lastBatches;
}
- (instancetype)initWithDevice:(id<MTLDevice>)device library:(id<MTLLibrary>)library assetRoot:(NSURL*)root colorFormat:(MTLPixelFormat)format error:(NSError**)error {
    if (!(self=[super init])) return nil;
    _device=device; _scene=std::make_unique<macfilm::city::Scene>();
    std::string why;
    if (!_scene->load(std::filesystem::path(root.fileSystemRepresentation),&why)) {
        if(error) *error=failure([NSString stringWithUTF8String:why.c_str()]); return nil;
    }
    _vertices=[NSMutableArray new]; _indices=[NSMutableArray new];
    for(const auto& module:_scene->layout.modules) {
        id<MTLBuffer> vb=[device newBufferWithBytes:module.vertices.data() length:module.vertices.size()*sizeof(boo::BmeshVertex) options:MTLResourceStorageModeShared];
        id<MTLBuffer> ib=[device newBufferWithBytes:module.indices.data() length:module.indices.size()*sizeof(uint32_t) options:MTLResourceStorageModeShared];
        if(!vb || !ib) { if(error) *error=failure(@"Could not allocate city module buffers"); return nil; }
        [_vertices addObject:vb]; [_indices addObject:ib];
    }
    MTLRenderPipelineDescriptor* pd=[MTLRenderPipelineDescriptor new];
    pd.vertexFunction=[library newFunctionWithName:@"cityVertex"]; pd.fragmentFunction=[library newFunctionWithName:@"cityFragment"];
    pd.colorAttachments[0].pixelFormat=format; pd.depthAttachmentPixelFormat=MTLPixelFormatDepth32Float;
    if(!pd.vertexFunction || !pd.fragmentFunction) { if(error) *error=failure(@"City shader functions missing"); return nil; }
    _pipeline=[device newRenderPipelineStateWithDescriptor:pd error:error];
    MTLDepthStencilDescriptor* dd=[MTLDepthStencilDescriptor new]; dd.depthCompareFunction=MTLCompareFunctionLess; dd.depthWriteEnabled=YES;
    _depth=[device newDepthStencilStateWithDescriptor:dd];
    if(!_pipeline || !_depth) { if(error && !*error) *error=failure(@"Could not create city pipeline"); return nil; }
    return self;
}
- (NSUInteger)lastVisiblePlacements { return _lastVisiblePlacements; }
- (NSUInteger)lastInstances { return _lastInstances; }
- (NSUInteger)lastBatches { return _lastBatches; }
- (void)encode:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds kit:(uint32_t)kit aspect:(float)aspect {
    _lastVisiblePlacements=_lastInstances=_lastBatches=0;
    if (kit>2) return;
    const auto camera=macfilm::filmCamera(static_cast<int64_t>(seconds*48000));
    const auto rows=macfilm::city::kitTransform(kit,seconds);
    const auto selection=_scene->select(camera,aspect,kit,rows,false);
    const auto draws=_scene->draws(selection,rows);
    _lastVisiblePlacements=selection.size(); _lastInstances=draws.size();
    if(draws.empty()) return;
    // The original groups by prototype and submesh. Each instance carries the
    // original composed and detail-faded transform, batched into one buffer.
    using Key=std::pair<uint32_t,uint32_t>;
    std::map<Key,std::vector<std::array<float,12>>> groups;
    for(const auto& draw:draws) if(!draw.rayOnly) groups[{draw.module,draw.submesh}].push_back(draw.rows);
    std::vector<std::array<float,12>> instances;
    for(const auto& [key,group]:groups) instances.insert(instances.end(),group.begin(),group.end());
    id<MTLBuffer> instanceBuffer=[_device newBufferWithBytes:instances.data() length:instances.size()*sizeof(instances[0]) options:MTLResourceStorageModeShared];
    if(!instanceBuffer) return;
    Camera c{}; float f[3]{camera.target[0]-camera.eye[0],camera.target[1]-camera.eye[1],camera.target[2]-camera.eye[2]}; normalize(f);
    float r[3]{camera.up[1]*f[2]-camera.up[2]*f[1],camera.up[2]*f[0]-camera.up[0]*f[2],camera.up[0]*f[1]-camera.up[1]*f[0]}; normalize(r);
    const float u[3]{f[1]*r[2]-f[2]*r[1],f[2]*r[0]-f[0]*r[2],f[0]*r[1]-f[1]*r[0]};
    for(int i=0;i<3;++i) { c.values[i]=camera.eye[i]; c.values[4+i]=r[i]; c.values[8+i]=u[i]; c.values[12+i]=f[i]; }
    c.values[3]=camera.fovYRadians; c.values[7]=aspect;
    [encoder setRenderPipelineState:_pipeline]; [encoder setDepthStencilState:_depth]; [encoder setCullMode:MTLCullModeNone];
    [encoder setVertexBytes:&c length:sizeof(c) atIndex:2];
    size_t offset=0;
    for(const auto& [key,group]:groups) {
        const auto& sub=_scene->layout.modules[key.first].submeshes[key.second];
        [encoder setVertexBuffer:_vertices[key.first] offset:0 atIndex:0];
        [encoder setVertexBuffer:instanceBuffer offset:offset*sizeof(instances[0]) atIndex:1];
        [encoder drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:sub.indexCount indexType:MTLIndexTypeUInt32
                           indexBuffer:_indices[key.first] indexBufferOffset:sub.firstIndex*sizeof(uint32_t) instanceCount:group.size()];
        offset+=group.size(); ++_lastBatches;
    }
}
@end
