#pragma once
#import <Metal/Metal.h>
#include "CityCache.hpp"
#include <array>
#include <memory>
#include <string>
namespace macfilm::citycache {
// Exact slots for the previously validated VSMain/PSMain resource map.
struct MetalCitySlots {NSUInteger vertices,indices,instances,firstIndices,vertexDraw,fragmentDraw;};
class MetalCityBuffers;
class MetalCityLease : public std::enable_shared_from_this<MetalCityLease> {
public:
    id<MTLBuffer> vertices()const noexcept{return vertices_;}
    id<MTLBuffer> indices()const noexcept{return indices_;}
    id<MTLBuffer> firstIndices()const noexcept{return first_;}
    id<MTLBuffer> instances()const noexcept{return instances_;}
    size_t instanceCount()const noexcept{return instanceCount_;}
    size_t batchCount()const noexcept{return batches_.size();}
    uint32_t skippedGlass()const noexcept{return skippedGlass_;}
    uint32_t skippedCutout()const noexcept{return skippedCutout_;}
    // Keep this snapshot alive through completion of an uncommitted command.
    bool retainUntilCompleted(id<MTLCommandBuffer>,std::string& error)const;
    // Scene, pipeline, depth, textures and samplers are supplied by the host.
    // Retains this snapshot through command completion, including on an
    // unretained-reference command buffer. No dynamic buffer is ever reused.
    bool encode(id<MTLCommandBuffer>,id<MTLRenderCommandEncoder>,MetalCitySlots,const std::array<float,4>& kit,std::string& error)const;
private:
    friend class MetalCityBuffers;
    __strong id<MTLDevice> device_=nil;
    __strong id<MTLBuffer> vertices_=nil,indices_=nil,first_=nil,instances_=nil;
    std::shared_ptr<const Geometry> geometry_;
    std::vector<Batch> batches_;
    size_t instanceCount_=0;uint32_t skippedGlass_=0,skippedCutout_=0;
};
class MetalCityBuffers {
public:
    // One immutable shared-memory upload per Geometry and Metal device.
    static std::shared_ptr<const MetalCityBuffers> create(id<MTLDevice>,std::shared_ptr<const Geometry>,std::string& error);
    // Copies dynamic instances into a new buffer, prevalidating all draw ranges.
    std::shared_ptr<const MetalCityLease> stage(std::shared_ptr<const Frame>,std::string& error)const;
private:
    __strong id<MTLDevice> device_=nil;
    __strong id<MTLBuffer> vertices_=nil,indices_=nil,first_=nil;
    std::shared_ptr<const Geometry> geometry_;
};
}
