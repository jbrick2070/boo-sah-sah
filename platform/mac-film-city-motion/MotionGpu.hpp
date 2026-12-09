#pragma once
#import <Metal/Metal.h>
#include "CityMotion.hpp"
#include "../mac-film-original-city/CityPacking.hpp"
#include <memory>
namespace macfilm::citymotion {
struct GpuMesh {id<MTLBuffer> vertices=nil,indices=nil,first=nil;};
struct Prepared {std::vector<Packet> packets;id<MTLBuffer> instances=nil;};
class GpuScene {
    Scene source_;id<MTLDevice> device_=nil;std::array<GpuMesh,MeshCount> meshes_{};
public:
    static std::unique_ptr<GpuScene> create(id<MTLDevice> device,std::string& error);
    bool prepare(const boo::FrameContext& frame,const boo::M1CameraState& camera,float aspect,Prepared& out,std::string& error) const;
    const GpuMesh& mesh(Mesh m)const{return meshes_.at(m);}
    const Scene& source()const noexcept{return source_;}
};
}
#include "MotionGpu.inc"
