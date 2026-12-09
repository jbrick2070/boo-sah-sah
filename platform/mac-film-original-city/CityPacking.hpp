#pragma once
#include "../mac-scene-evaluator/ScenePackets.hpp"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>
namespace macfilm::originalcity {
#include "InstanceSource.inc"
struct Batch { uint32_t first,count,vertexCount,module,submesh; };
struct Packed {
    std::vector<boo::BmeshVertex> vertices;
    std::vector<uint32_t> indices,firstIndices,counts;
    std::vector<InstanceData> instances;
    std::vector<Batch> batches;
    uint32_t skippedGlass=0,skippedCutout=0,skippedRay=0;
};
// Safe flattening of the already source-selected packets. Local mesh indices
// become indices into these temporary packed arrays; packet order is unchanged.
bool pack(const boo::scene::Catalog&,const boo::scene::Evaluation&,Packed&,std::string&);
}
