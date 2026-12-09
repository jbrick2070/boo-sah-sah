#pragma once
#include "boo/api.hpp"
#include "boo/bmesh.hpp"
#include "boo/city_modules.hpp"
#include "boo/baked_physics.hpp"
#include "boo/m1_scene.hpp"
#include <array>
#include <cstdint>
#include <filesystem>
#include <optional>
#include <memory>
#include <string>
#include <vector>

namespace boo::scene {
// Local source mesh and submesh indices remain valid while Catalog lives.
struct CityCache;
struct Mesh { uint32_t kit; std::string name; Bmesh data; };
class Catalog {
public:
    static std::optional<Catalog> load(const std::filesystem::path& assets,std::string& error);
    const std::vector<Mesh>& meshes() const noexcept { return meshes_; }
    const BakedPhysics* irisMechanism() const noexcept { return iris_ ? &*iris_ : nullptr; }
    const std::string& irisDiagnostic() const noexcept { return irisDiagnostic_; }
    const BakedPhysics* damperMechanism() const noexcept { return damper_ ? &*damper_ : nullptr; }
    const std::string& damperDiagnostic() const noexcept { return damperDiagnostic_; }
    const CityModuleLayout& cityModules() const noexcept { return cityModules_; }
    const CityCache* cityCache() const noexcept { return cityCache_.get(); }
    bool basinReplaced() const noexcept { return basinReplaced_; }
    size_t removedGroundSubmeshes() const noexcept { return removedGroundSubmeshes_; }
    uint32_t damperTriangles() const noexcept { return damperTriangles_; }
    const std::string& basinDiagnostic() const noexcept { return basinDiagnostic_; }
private:
    std::vector<Mesh> meshes_;
    std::optional<BakedPhysics> iris_, damper_;
    CityModuleLayout cityModules_;
    std::shared_ptr<const CityCache> cityCache_;
    bool basinReplaced_=false;
    size_t removedGroundSubmeshes_=0;
    uint32_t damperTriangles_=0;
    std::string irisDiagnostic_,damperDiagnostic_,basinDiagnostic_;
};
enum class TransformIssue { None, Unimplemented, IrisMechanismUnavailable, DamperMechanismUnavailable };
struct Packet {
    uint32_t mesh, submesh, kit, part, material, actor;
    uint32_t firstIndex, indexCount;
    bool cutout, glassCandidate;
    // Missing means source transform or animation not yet ported; consumers
    // must not silently use an identity transform.
    std::optional<std::array<float,12>> world;
    TransformIssue transformIssue=TransformIssue::None;
};
struct Batch { size_t first, count; };
// Source module/submesh indices refer to Catalog::cityModules().modules.
// Packets are ordered by source module, submesh, visible then ray-only instance.
struct CityPacket {
    uint32_t module, submesh, placement, kit, sourcePart, shaderPart, material, seed;
    uint32_t firstIndex,indexCount;
    bool rayOnly,cutout,glassCandidate;
    std::array<float,12> world;
};
struct EvaluationOptions { float aspect=16.f/9.f; bool traceCity=false; };
struct Evaluation {
    std::vector<Packet> packets;
    std::vector<Batch> adjacentBatches;
    std::vector<CityPacket> cityPackets;
    std::vector<Batch> cityBatches;
    uint32_t cityVisiblePlacements=0;
    float filmTime=0, sceneTime=0;
    uint32_t activeKit=0;
    bool river=false, orbital=false;
    // This catalog deliberately excludes generated/replaced/deforming scene
    // content; true must not be inferred merely because evaluation succeeded.
    bool complete=false;
    size_t unresolvedTransforms=0;
    // Present if active iris packets could not be resolved from baked data.
    std::string irisDiagnostic, damperDiagnostic;
};
// Exact Windows FullFilm360s part-selection body, before the separate river
// and orbital overrides. False outside the valid full-film time range.
bool sourceFullFilmPartActive(uint32_t kit,uint32_t part,float filmTime) noexcept;
// Strictly FullFilm360s and original BMESH inventory. Returns an error for
// invalid time/camera inputs; output is reset. No platform or GPU objects.
bool evaluate(const Catalog&,const FrameContext&,const M1CameraState&,Evaluation&,std::string& error,
              const EvaluationOptions& options = {});
}
