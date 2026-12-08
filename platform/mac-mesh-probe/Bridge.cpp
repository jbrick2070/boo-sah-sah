#include "Bridge.h"
#include "boo/bmesh.hpp"
#include "boo/m1_scene.hpp"
#include <cmath>
#include <cstdio>
#include <filesystem>
#include <memory>
#include <string>

// This isolated probe has no loading UI; these hooks do not affect validation.
namespace boo {
void startupReading(const std::filesystem::path&) {}
void startupAssetLoaded(const std::filesystem::path&) {}
}

void* filmProbeLoadMesh(const char* path) {
    auto mesh = std::make_unique<boo::Bmesh>();
    std::string error;
    if (!boo::loadBmesh(path, *mesh, &error)) {
        std::fprintf(stderr, "BMESH load failed: %s\n", error.c_str());
        return nullptr;
    }
    return mesh.release();
}
void filmProbeFreeMesh(void* mesh) { delete static_cast<boo::Bmesh*>(mesh); }
const void* filmProbeVertices(void* mesh) { return static_cast<boo::Bmesh*>(mesh)->vertices.data(); }
const void* filmProbeIndices(void* mesh) { return static_cast<boo::Bmesh*>(mesh)->indices.data(); }
uint32_t filmProbeVertexCount(void* mesh) { return static_cast<uint32_t>(static_cast<boo::Bmesh*>(mesh)->vertices.size()); }
uint32_t filmProbeIndexCount(void* mesh) { return static_cast<uint32_t>(static_cast<boo::Bmesh*>(mesh)->indices.size()); }
uint32_t filmProbeCrc(void* mesh) { return static_cast<boo::Bmesh*>(mesh)->sourcePayloadCrc; }

void filmProbeUniforms(float seconds, float aspect, float* out) {
    const auto camera = boo::evaluateShowCamera(boo::ShowVisualMode::FullFilm360s, static_cast<int64_t>(seconds * 48000), 48000);
    // The actual full-film orchid kit transform at these test times.
    const float position[3]{0.0f, 5.85f, 5.5f};
    boo::writeModelTransform(out, position, -0.10f, 0, 0, 1.05f);
    float f[3]{camera.target[0]-camera.eye[0], camera.target[1]-camera.eye[1], camera.target[2]-camera.eye[2]};
    auto normalize = [](float* v) { const float n=std::sqrt(v[0]*v[0]+v[1]*v[1]+v[2]*v[2]); for (int i=0;i<3;++i) v[i]/=n; };
    normalize(f);
    float r[3]{camera.up[1]*f[2]-camera.up[2]*f[1], camera.up[2]*f[0]-camera.up[0]*f[2], camera.up[0]*f[1]-camera.up[1]*f[0]};
    normalize(r);
    float u[3]{f[1]*r[2]-f[2]*r[1], f[2]*r[0]-f[0]*r[2], f[0]*r[1]-f[1]*r[0]};
    for (int i=0;i<3;++i) { out[12+i]=camera.eye[i]; out[16+i]=r[i]; out[20+i]=u[i]; out[24+i]=f[i]; out[28+i]=0; }
    out[15]=camera.fovYRadians; out[19]=aspect; out[23]=out[27]=out[31]=0;
}
