#pragma once
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include "../mac-scene-evaluator/ScenePackets.hpp"
#include "../mac-film-scene-constants/FilmSceneConstants.hpp"
#include "../mac-film-original-city/CityPacking.hpp"
#include "../mac-film-mesh/TaipeiScene.hpp"
#include <memory>
#include <string>
#include <vector>
namespace macfilm::facade {
struct Mount {
    boo::MediaFacadeMount source;
    id<MTLBuffer> vertices=nil,indices=nil,first=nil;
};
struct Draw { float kit[4]; uint32_t base; };
static_assert(sizeof(Draw)==20);
class Pass {
    id<MTLDevice> device_=nil;
    id<MTLRenderPipelineState> depthPipeline_=nil,colorPipeline_=nil;
    id<MTLDepthStencilState> preDepth_=nil,equalDepth_=nil;
    std::vector<Mount> mounts_;
public:
    static std::unique_ptr<Pass> create(id<MTLDevice> device,id<MTLLibrary> lib,NSDictionary* bindings,
                                         const boo::scene::Catalog& catalog,std::string& error);
    // Does all validation and buffer allocation before encoding either pass.
    // A false return adds no geometry to the encoder.
    bool encode(id<MTLRenderCommandEncoder> encoder,const boo::mac::FilmSceneConstants& scene,
                float filmSeconds,bool filmCameraLive,size_t maxMounts,size_t& packets,std::string& error) const;
    size_t mountCount(uint32_t kit) const noexcept;
};
}
#include "FacadePass.inc"
