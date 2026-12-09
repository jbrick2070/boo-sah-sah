#pragma once
#import <Metal/Metal.h>
#include "PracticalLights.hpp"
namespace macfilm::lights {
// Immutable shared buffers live as long as the graph owner; Metal command
// buffers retain resources referenced by their encoders through completion.
struct MetalLights {
    id<MTLBuffer> lights=nil, cells=nil;
    std::array<uint32_t,3> counts{};
    static bool create(id<MTLDevice> device,const boo::scene::Catalog& catalog,MetalLights& out,std::string& error);
};
}

#include "MetalLights.inc"
