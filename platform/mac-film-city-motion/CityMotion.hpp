#pragma once
#include "boo/api.hpp"
#include "boo/city_modules.hpp"
#include "boo/m1_scene.hpp"
#include <array>
#include <cstdint>
#include <string>
#include <vector>
namespace macfilm::citymotion {
enum Mesh : uint32_t { ShanghaiVessel,ShenzhenPatrol,Wake,PortBuoy,StarboardBuoy,Traffic,MeshCount };
struct Packet {Mesh mesh;uint32_t submesh,actor;std::array<float,12> world;bool rasterOnly;};
class Scene {
    std::array<boo::Bmesh,MeshCount> meshes_;
    bool ready_=false;
public:
    static bool create(Scene& out,std::string& error);
    const std::array<boo::Bmesh,MeshCount>& meshes() const noexcept{return meshes_;}
    // FullFilm360s, fixed film camera only. On any invalid input out is empty.
    bool evaluate(const boo::FrameContext& frame,const boo::M1CameraState& camera,float aspect,std::vector<Packet>& out,std::string& error)const;
};
}

#include "CityMotion.inc"
