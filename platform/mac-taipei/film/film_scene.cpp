#include "film/film_scene.h"

#include "boo/baked_physics.hpp"
#include "boo/bmesh.hpp"
#include "boo/canopy_cloth.hpp"
#include "boo/city_modules.hpp"
#include "boo/film_flights.hpp"
#include "boo/last_light.hpp"
#include "boo/m1_scene.hpp"
#include "boo/wind_banner.hpp"
#include "boo/wind_field.hpp"
#include "bird_flight.hpp"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <exception>
#include <limits>
#include <map>
#include <memory>
#include <optional>
#include <stdexcept>
#include <string>
#include <tuple>
#include <vector>

namespace {

using namespace boo;
using namespace boo::film;

// from src/render/trilogy_renderer.cpp:111-113, 214-216, 355
constexpr float kOrchidRoot[3]{0.03f, -2.68f, 0.34f};
constexpr uint32_t kPlanterOrchids = 2u;
constexpr uint32_t kMaxDriftingPetals = 18u;
constexpr uint32_t kInitialRasterBirds = 64u;
constexpr uint32_t kMaxBirdParts = 8u;
static_assert(kInitialRasterBirds >= kLastLightKites);
constexpr std::array<uint32_t, 6> kMarbleTemplateMats = {3u, 4u, 35u, 8u, 23u, 31u};

void writeError(char* buf, size_t bufSize, const std::string& msg) noexcept {
    if (!buf || bufSize == 0) return;
    const size_t n = std::min(msg.size(), bufSize - 1u);
    if (n > 0) std::memcpy(buf, msg.data(), n);
    buf[n] = '\0';
}

Bmesh bmeshFromView(const BooBmeshView& view, const char* label) {
    if (!view.vertices || !view.indices || view.vertex_count == 0u || view.index_count == 0u) {
        throw std::runtime_error(std::string("Empty BooBmeshView for ") + label);
    }
    if (view.vertex_stride != sizeof(BmeshVertex)) {
        throw std::runtime_error(std::string("Unexpected vertex stride for ") + label);
    }
    Bmesh m{};
    const auto* vPtr = static_cast<const BmeshVertex*>(view.vertices);
    m.vertices.assign(vPtr, vPtr + view.vertex_count);
    m.indices.assign(view.indices, view.indices + view.index_count);
    if (view.submeshes && view.submesh_count > 0u) {
        m.submeshes.reserve(view.submesh_count);
        for (uint32_t i = 0; i < view.submesh_count; ++i) {
            const auto& s = view.submeshes[i];
            m.submeshes.push_back(BmeshSubmesh{
                s.first_index, s.index_count, s.material, s.part, s.first_vertex, s.vertex_count
            });
        }
    }
    for (size_t i = 0; i < 6u; ++i) m.bounds[i] = view.bounds[i];
    m.sourcePayloadCrc = view.payload_crc;
    m.proceduralFallback = false;
    return m;
}

// from src/render/trilogy_renderer.cpp:357-415
BmeshSubmesh appendSmoothSphereTemplate(
    std::vector<BmeshVertex>& vertices,
    std::vector<uint32_t>& indices,
    uint32_t matId,
    uint32_t partId) {
    constexpr uint32_t kSlices = 48u;
    constexpr uint32_t kStacks = 32u;
    constexpr float kPi = 3.14159265358979323846f;
    BmeshSubmesh sub{};
    sub.firstVertex = static_cast<uint32_t>(vertices.size());
    sub.firstIndex  = static_cast<uint32_t>(indices.size());
    sub.material    = matId;
    sub.part        = partId;

    for (uint32_t st = 0; st <= kStacks; ++st) {
        const float v = static_cast<float>(st) / static_cast<float>(kStacks);
        const float theta = v * kPi;
        const float stSin = std::sin(theta);
        const float stCos = std::cos(theta);
        for (uint32_t sl = 0; sl <= kSlices; ++sl) {
            const float u = static_cast<float>(sl) / static_cast<float>(kSlices);
            const float phi = u * (2.0f * kPi);
            const float sp = std::sin(phi);
            const float cp = std::cos(phi);
            BmeshVertex vert{};
            vert.positionMaterial[0] = stSin * cp;
            vert.positionMaterial[1] = stCos;
            vert.positionMaterial[2] = stSin * sp;
            vert.positionMaterial[3] = static_cast<float>(matId);
            vert.normalPart[0] = vert.positionMaterial[0];
            vert.normalPart[1] = vert.positionMaterial[1];
            vert.normalPart[2] = vert.positionMaterial[2];
            vert.normalPart[3] = static_cast<float>(partId);
            vert.uvThicknessRoughness[0] = u * 2.0f;
            vert.uvThicknessRoughness[1] = v * 2.0f;
            vert.uvThicknessRoughness[2] = 0.044f;
            vert.uvThicknessRoughness[3] = (matId == 3u || matId == 4u || matId == 35u) ? 0.025f : 0.16f;
            vert.tangentSign[0] = -sp;
            vert.tangentSign[1] = 0.0f;
            vert.tangentSign[2] = cp;
            vert.tangentSign[3] = 1.0f;
            vertices.push_back(vert);
        }
    }
    sub.vertexCount = static_cast<uint32_t>(vertices.size()) - sub.firstVertex;

    for (uint32_t st = 0; st < kStacks; ++st) {
        for (uint32_t sl = 0; sl < kSlices; ++sl) {
            const uint32_t i0 = sub.firstVertex + st * (kSlices + 1u) + sl;
            const uint32_t i1 = i0 + 1u;
            const uint32_t i2 = i0 + (kSlices + 1u);
            const uint32_t i3 = i2 + 1u;
            indices.push_back(i0); indices.push_back(i1); indices.push_back(i2);
            indices.push_back(i1); indices.push_back(i3); indices.push_back(i2);
        }
    }
    sub.indexCount = static_cast<uint32_t>(indices.size()) - sub.firstIndex;
    return sub;
}

} // namespace

struct BooFilmSceneHandle {
    ShowVisualMode visualMode = ShowVisualMode::FullFilm360s;

    // from src/render/trilogy_renderer.cpp:491-536
    struct HorizonSectorParts {
        std::vector<Part> parts;
        std::array<float, 3> center{};
        float radius = 0.f;
        uint32_t kit = 2u;
        uint32_t tier = 0u;
        uint32_t seed = 0u;
    };
    struct MediaFacadeParts {
        std::vector<Part> parts;
        std::array<float, 3> center{};
        float radius = 0.f;
        uint32_t kit = 0u;
        uint8_t aspectByte = 64u;
        uint8_t phaseSeed = 0u;
    };
    struct Chunk {
        uint32_t kit = 0;
        std::array<float, 3> center{};
        float radius = 0;
        std::vector<uint32_t> placements;
    };
    struct SelectedPlacement {
        uint32_t id;
        std::array<float, 3> detailScale;
    };
    struct ModuleSelection {
        std::vector<SelectedPlacement> visible;
        std::vector<SelectedPlacement> rayOnly;
    };

    // from src/render/trilogy_renderer.cpp:638-677
    struct DeformingSurface {
        const char* name = "";
        uint32_t kit = 0, firstPart = 0, ribbons = 0, material = 0;
        int gridU = 0, gridV = 0;
        std::array<float, 3> (*restPoint)(int ribbon, float u, float v) = nullptr;
        int gridNodes() const noexcept { return gridU * gridV; }
        int trackNodes() const noexcept { return int(ribbons) * gridNodes(); }

        bool ready = false;
        bool wasDeformed = false;
        int bestFlip = 0;
        std::vector<uint32_t> partIndices;
        uint32_t first = 0, count = 0;
        std::vector<BmeshVertex> rest, current;
        struct Moving { uint32_t local, ribbon; float gu, gv; };
        std::vector<Moving> moving;
        std::vector<float> restNodes;
        std::vector<float> offsets, deformedNodes, restNormals, deformedNormals;
    };

    std::vector<BmeshVertex> vertices;
    std::vector<uint32_t> indices;
    std::vector<uint32_t> firstIndices;
    std::vector<BooFilmGeometryInfo> geometryInfo;
    // Diagnostic only: where each meshId came from (group, index, kit, material, firstIndex). Read by boo_film_scene_geometry_origin.
    std::vector<std::string> geometryOrigin;
    CityPracticalLightTable cityLights;

    std::vector<Part> parts;
    std::vector<HorizonSectorParts> horizonSectors;
    std::vector<MediaFacadeParts> mediaFacades;
    std::vector<Part> shanghaiVesselParts;
    std::array<float, 6> shanghaiVesselLocalBounds{};
    std::vector<Part> shenzhenPatrolParts;
    std::vector<Part> shenzhenPortBuoyParts;
    std::vector<Part> shenzhenStbdBuoyParts;
    std::vector<Part> vesselWakeParts;
    std::vector<Part> trafficCapsuleParts;
    std::vector<Part> airspacePodParts;
    std::vector<Part> rooftopStrobeParts;
    std::array<std::vector<RooftopStrobeAnchor>, 3> rooftopStrobeAnchors{};
    std::array<bool, 3> cityHasMediaFacades{false, false, false};
    std::array<std::vector<Part>, 3> birdTemplates;
    std::array<Part, 6> marbleTemplates{};

    CityModuleLayout city;
    std::vector<Chunk> chunks;
    std::vector<std::vector<Part>> moduleParts;
    std::vector<ModuleSelection> selectedModules;
    std::vector<std::array<float, 6>> moduleBounds;

    DeformingSurface canopy, banner;

    std::vector<InstanceData> frameInstances;
    bool motionEnabled = false;
    std::vector<uint64_t> motionKeys;
    std::vector<BooFilmDrawBatch> batches;
    std::vector<BooFilmDrawBatch> glassBatches;
    std::vector<BooFilmDrawBatch> primaryGlass, primaryBatches;
    // Opt-in offscreen city rows: table row IDs written without a draw batch, and the placement each came from.
    std::vector<uint32_t> rayOnlyRows;
    std::vector<uint32_t> rayOnlyPlacements;
    struct CitySelectionStats { uint32_t placements = 0, visible = 0, rayOnly = 0; } citySelection;

    // from src/render/trilogy_renderer.cpp:682-698
    void configureDeformingSurfaces() {
        canopy = DeformingSurface{};
        canopy.name = "canopy ribbons";
        canopy.kit = 4u;
        canopy.firstPart = uint32_t(kCanopyFirstPart);
        canopy.ribbons = uint32_t(kCanopyRibbons);
        canopy.material = kCanopyMaterial;
        canopy.gridU = kCanopyGridU;
        canopy.gridV = kCanopyGridV;
        canopy.restPoint = [](int ribbon, float u, float v) { return canopyRibbonPoint(ribbon, u, v * 2.f - 1.f); };

        banner = DeformingSurface{};
        banner.name = "banner";
        banner.kit = 2u;
        banner.firstPart = kBannerCloth;
        banner.ribbons = 1u;
        banner.material = kBannerClothMaterial;
        banner.gridU = kBannerGridU;
        banner.gridV = kBannerGridV;
        banner.restPoint = [](int, float u, float v) { return bannerRestPoint(u, v); };
    }

    // from src/render/trilogy_renderer.cpp:819-844
    static void gridNormals(const DeformingSurface& c, const std::vector<float>& nodes, std::vector<float>& normals) {
        const int perRibbon = c.gridNodes();
        for (int r = 0; r < int(c.ribbons); ++r) {
            for (int i = 0; i < c.gridU; ++i) {
                for (int j = 0; j < c.gridV; ++j) {
                    auto at = [&](int a, int b) {
                        return &nodes[(size_t(r) * perRibbon + size_t(std::clamp(a, 0, c.gridU - 1)) * c.gridV + size_t(std::clamp(b, 0, c.gridV - 1))) * 3];
                    };
                    const float* a = at(i + 1, j);
                    const float* b = at(i - 1, j);
                    const float* cc = at(i, j + 1);
                    const float* e = at(i, j - 1);
                    const float du[3] = {a[0] - b[0], a[1] - b[1], a[2] - b[2]};
                    const float dv[3] = {cc[0] - e[0], cc[1] - e[1], cc[2] - e[2]};
                    float n[3] = {
                        du[1] * dv[2] - du[2] * dv[1],
                        du[2] * dv[0] - du[0] * dv[2],
                        du[0] * dv[1] - du[1] * dv[0]
                    };
                    const float len = std::sqrt(n[0] * n[0] + n[1] * n[1] + n[2] * n[2]);
                    float* out = &normals[(size_t(r) * perRibbon + size_t(i) * c.gridV + size_t(j)) * 3];
                    for (int axis = 0; axis < 3; ++axis) out[axis] = len > 1e-9f ? n[axis] / len : 0.f;
                }
            }
        }
    }

    static void rotateBetween(const float a[3], const float b[3], float* v) {
        const float c[3] = {a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]};
        const float d = a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
        if (d < -0.999f) return;
        const float k = 1.f / (1.f + d);
        const float vc[3] = {c[1] * v[2] - c[2] * v[1], c[2] * v[0] - c[0] * v[2], c[0] * v[1] - c[1] * v[0]};
        const float cvc[3] = {c[1] * vc[2] - c[2] * vc[1], c[2] * vc[0] - c[0] * vc[2], c[0] * vc[1] - c[1] * vc[0]};
        for (int axis = 0; axis < 3; ++axis) v[axis] += vc[axis] + k * cvc[axis];
    }

    // from src/render/trilogy_renderer.cpp:720-818
    void prepareDeforming(DeformingSurface& c) {
        const DeformingSurface config = c;
        auto off = [&]() { c = config; };
        const int nodesPerRibbon = c.gridNodes();
        uint32_t lo = UINT32_MAX, hi = 0;
        std::vector<bool> seen(c.ribbons, false);
        for (uint32_t i = 0; i < parts.size(); ++i) {
            const auto& p = parts[i];
            if (p.kit != c.kit || p.sub.material != c.material ||
                p.sub.part < c.firstPart || p.sub.part >= c.firstPart + c.ribbons || !p.sub.vertexCount) {
                continue;
            }
            c.partIndices.push_back(i);
            seen[p.sub.part - c.firstPart] = true;
            lo = std::min(lo, p.sub.firstVertex);
            hi = std::max(hi, p.sub.firstVertex + p.sub.vertexCount);
        }
        if (std::find(seen.begin(), seen.end(), false) != seen.end()) return off();
        c.first = lo;
        c.count = hi - lo;
        c.rest.assign(vertices.begin() + lo, vertices.begin() + hi);

        std::vector<double> sums(size_t(c.trackNodes()) * 3u, 0.0);
        std::vector<uint32_t> nodeHits(size_t(c.trackNodes()), 0u);
        for (uint32_t index : c.partIndices) {
            const auto& p = parts[index];
            const uint32_t ribbon = p.sub.part - c.firstPart;
            for (uint32_t v = p.sub.firstVertex; v < p.sub.firstVertex + p.sub.vertexCount; ++v) {
                const auto& vertex = vertices[v];
                const float gu = std::clamp(vertex.uvThicknessRoughness[0], 0.f, 1.f) * float(c.gridU - 1);
                const float gv = std::clamp(vertex.uvThicknessRoughness[1], 0.f, 1.f) * float(c.gridV - 1);
                c.moving.push_back({v - lo, ribbon, gu, gv});
                const float ru = std::round(gu), rv = std::round(gv);
                if (std::fabs(gu - ru) < 0.02f && std::fabs(gv - rv) < 0.02f) {
                    const size_t node = size_t(ribbon) * nodesPerRibbon + size_t(ru) * c.gridV + size_t(rv);
                    for (int axis = 0; axis < 3; ++axis) sums[node * 3 + axis] += vertex.positionMaterial[axis];
                    ++nodeHits[node];
                }
            }
        }
        if (std::find(nodeHits.begin(), nodeHits.end(), 0u) != nodeHits.end()) return off();
        c.restNodes.resize(sums.size());
        for (size_t n = 0; n < nodeHits.size(); ++n) {
            for (int axis = 0; axis < 3; ++axis) c.restNodes[n * 3 + axis] = float(sums[n * 3 + axis] / nodeHits[n]);
        }

        double best = 1e30;
        int bestFlip = 0;
        for (int flip = 0; flip < 4; ++flip) {
            double error = 0.0;
            for (int r = 0; r < int(c.ribbons); ++r) {
                for (int i = 0; i < c.gridU; ++i) {
                    for (int j = 0; j < c.gridV; ++j) {
                        const int mi = (flip & 1) ? c.gridU - 1 - i : i;
                        const int mj = (flip & 2) ? c.gridV - 1 - j : j;
                        const auto f = c.restPoint(r, float(i) / float(c.gridU - 1), float(j) / float(c.gridV - 1));
                        const float* m = &c.restNodes[(size_t(r) * nodesPerRibbon + size_t(mi) * c.gridV + size_t(mj)) * 3];
                        for (int axis = 0; axis < 3; ++axis) {
                            const double diff = double(m[axis] - f[size_t(axis)]);
                            error += diff * diff;
                        }
                    }
                }
            }
            if (error < best) { best = error; bestFlip = flip; }
        }
        const double rms = std::sqrt(best / double(c.trackNodes()));
        if (rms > 0.05) return off();
        c.bestFlip = bestFlip;
        if (bestFlip) {
            for (auto& m : c.moving) {
                if (bestFlip & 1) m.gu = float(c.gridU - 1) - m.gu;
                if (bestFlip & 2) m.gv = float(c.gridV - 1) - m.gv;
            }
            std::vector<float> nodes(c.restNodes.size());
            for (int r = 0; r < int(c.ribbons); ++r) {
                for (int i = 0; i < c.gridU; ++i) {
                    for (int j = 0; j < c.gridV; ++j) {
                        const int mi = (bestFlip & 1) ? c.gridU - 1 - i : i;
                        const int mj = (bestFlip & 2) ? c.gridV - 1 - j : j;
                        std::copy_n(&c.restNodes[(size_t(r) * nodesPerRibbon + size_t(mi) * c.gridV + size_t(mj)) * 3], 3,
                                    &nodes[(size_t(r) * nodesPerRibbon + size_t(i) * c.gridV + size_t(j)) * 3]);
                    }
                }
            }
            c.restNodes = std::move(nodes);
        }
        c.current = c.rest;
        c.offsets.resize(c.restNodes.size());
        c.deformedNodes.resize(c.restNodes.size());
        c.restNormals.resize(c.restNodes.size());
        c.deformedNormals.resize(c.restNodes.size());
        gridNormals(c, c.restNodes, c.restNormals);
        c.ready = true;
    }

    // from src/render/trilogy_renderer.cpp:847-895 (consuming BakedPhysics.swift's evaluated grid nodes)
    void applyDeformingFromBakedGrid(
        DeformingSurface& c,
        const float* bakedGridXyz,
        uint32_t bakedFloatCount,
        BooFilmFrameView& outFrame) {
        const size_t expectedFloats = size_t(c.trackNodes()) * 3u;
        if (!c.ready || !bakedGridXyz || bakedFloatCount < expectedFloats) return;

        // Recover exact scaled offsets = bakedGridXyz - analyticRestPoint
        size_t idx = 0;
        for (int r = 0; r < int(c.ribbons); ++r) {
            for (int i = 0; i < c.gridU; ++i) {
                const float u = float(i) / float(c.gridU - 1);
                for (int j = 0; j < c.gridV; ++j) {
                    const float v = float(j) / float(c.gridV - 1);
                    const auto f = c.restPoint(r, u, v);
                    for (int axis = 0; axis < 3; ++axis) {
                        c.offsets[idx + size_t(axis)] = bakedGridXyz[idx + size_t(axis)] - f[size_t(axis)];
                        c.deformedNodes[idx + size_t(axis)] = c.restNodes[idx + size_t(axis)] + c.offsets[idx + size_t(axis)];
                    }
                    idx += 3u;
                }
            }
        }
        gridNormals(c, c.deformedNodes, c.deformedNormals);
        const int perRibbon = c.gridNodes();
        for (const auto& m : c.moving) {
            const int i0 = std::min(int(m.gu), c.gridU - 2), j0 = std::min(int(m.gv), c.gridV - 2);
            const float fu = m.gu - float(i0), fv = m.gv - float(j0);
            const size_t base = size_t(m.ribbon) * perRibbon;
            const size_t n00 = (base + size_t(i0) * c.gridV + size_t(j0)) * 3u;
            const size_t n10 = n00 + size_t(c.gridV) * 3u;
            const size_t n01 = n00 + 3u;
            const size_t n11 = n10 + 3u;
            const float w00 = (1.f - fu) * (1.f - fv);
            const float w10 = fu * (1.f - fv);
            const float w01 = (1.f - fu) * fv;
            const float w11 = fu * fv;
            float d[3], nr[3], nd[3];
            for (int axis = 0; axis < 3; ++axis) {
                d[axis]  = w00 * c.offsets[n00 + axis]         + w10 * c.offsets[n10 + axis]         + w01 * c.offsets[n01 + axis]         + w11 * c.offsets[n11 + axis];
                nr[axis] = w00 * c.restNormals[n00 + axis]     + w10 * c.restNormals[n10 + axis]     + w01 * c.restNormals[n01 + axis]     + w11 * c.restNormals[n11 + axis];
                nd[axis] = w00 * c.deformedNormals[n00 + axis] + w10 * c.deformedNormals[n10 + axis] + w01 * c.deformedNormals[n01 + axis] + w11 * c.deformedNormals[n11 + axis];
            }
            const float lr = std::sqrt(nr[0] * nr[0] + nr[1] * nr[1] + nr[2] * nr[2]);
            const float ld = std::sqrt(nd[0] * nd[0] + nd[1] * nd[1] + nd[2] * nd[2]);
            const BmeshVertex& restV = c.rest[m.local];
            BmeshVertex& outV = c.current[m.local];
            outV = restV;
            for (int axis = 0; axis < 3; ++axis) outV.positionMaterial[axis] = restV.positionMaterial[axis] + d[axis];
            if (lr > 1e-6f && ld > 1e-6f) {
                for (int axis = 0; axis < 3; ++axis) { nr[axis] /= lr; nd[axis] /= ld; }
                rotateBetween(nr, nd, outV.normalPart);
                rotateBetween(nr, nd, outV.tangentSign);
            }
        }
        c.wasDeformed = true;
        for (uint32_t index : c.partIndices) {
            if (outFrame.deform_patch_count >= 8u) break;
            const auto& sub = parts[index].sub;
            outFrame.deform_patches[outFrame.deform_patch_count++] = BooFilmDeformPatch{
                sub.firstVertex,
                sub.vertexCount,
                c.current.data() + (sub.firstVertex - c.first)
            };
        }
    }

    void restoreRestIfDeformed(DeformingSurface& c, BooFilmFrameView& outFrame) {
        if (!c.ready || !c.wasDeformed) return;
        c.wasDeformed = false;
        for (uint32_t index : c.partIndices) {
            if (outFrame.deform_patch_count >= 8u) break;
            const auto& sub = parts[index].sub;
            outFrame.deform_patches[outFrame.deform_patch_count++] = BooFilmDeformPatch{
                sub.firstVertex,
                sub.vertexCount,
                c.rest.data() + (sub.firstVertex - c.first)
            };
        }
    }

    // from src/render/trilogy_renderer.cpp:980-1003
    void buildChunks() {
        std::map<std::tuple<uint32_t, int32_t, int32_t>, std::vector<uint32_t>> cells;
        for (uint32_t i = 0; i < city.placements.size(); ++i) {
            const auto& p = city.placements[i];
            cells[{p.kit, p.chunk[0], p.chunk[1]}].push_back(i);
        }
        for (auto& [cell, members] : cells) {
            auto& chunk = chunks.emplace_back();
            chunk.kit = std::get<0>(cell);
            chunk.placements = std::move(members);
            std::array<float, 3> lo, hi;
            lo.fill(std::numeric_limits<float>::max());
            hi.fill(std::numeric_limits<float>::lowest());
            for (auto idx : chunk.placements) {
                const auto& p = city.placements[idx];
                for (int a = 0; a < 3; ++a) {
                    lo[a] = std::min(lo[a], p.center[a] - p.radius);
                    hi[a] = std::max(hi[a], p.center[a] + p.radius);
                }
            }
            for (int a = 0; a < 3; ++a) chunk.center[a] = (lo[a] + hi[a]) * 0.5f;
            chunk.radius = std::hypot(hi[0] - lo[0], hi[1] - lo[1], hi[2] - lo[2]) * 0.5f;
        }
    }

    // from src/render/trilogy_renderer.cpp:1004-1058
    // `trace` is the explicit opt-in ray path only. It adds the Windows 256-unit expansion for chunks and placements that
    // fail the ordinary frustum; those go to `rayOnly`. The ordinary frustum still decides `visible` exactly as before.
    void selectCity(const M1CameraState& camera, float aspect, uint32_t activeKit, const DrawConstants& kit, bool trace) {
        for (auto& group : selectedModules) {
            group.visible.clear();
            group.rayOnly.clear();
        }
        citySelection = {};
        float forward[3], right[3], up[3];
        for (int a = 0; a < 3; ++a) forward[a] = camera.target[a] - camera.eye[a];
        boo::film::normalize(forward);
        boo::film::cross(camera.up, forward, right);
        boo::film::normalize(right);
        boo::film::cross(forward, right, up);
        const float tanY = std::tan(camera.fovYRadians * .5f), tanX = tanY * aspect;
        const float sideX = std::hypot(1.f, tanX), sideY = std::hypot(1.f, tanY);
        const float kitScale = kit.rows[0];
        auto eyeRelative = [&](const std::array<float, 3>& center) {
            return std::array<float, 3>{
                center[0] * kitScale + kit.rows[3]  - camera.eye[0],
                center[1] * kitScale + kit.rows[7]  - camera.eye[1],
                center[2] * kitScale + kit.rows[11] - camera.eye[2]
            };
        };
        auto inFrustum = [&](const std::array<float, 3>& p, float r) {
            auto project = [&](const float* axis) { return p[0] * axis[0] + p[1] * axis[1] + p[2] * axis[2]; };
            const float z = project(forward);
            return z + r >= .1f && z - r <= 3200.f &&
                   std::abs(project(right)) <= z * tanX + r * sideX &&
                   std::abs(project(up))    <= z * tanY + r * sideY;
        };
        // The longest reflected/transmitted segment is 180 world units, plus a secondary shadow segment.
        constexpr float rayReach = 256.f;
        for (const auto& chunk : chunks) {
            if (chunk.kit != activeKit) continue;
            citySelection.placements += static_cast<uint32_t>(chunk.placements.size());
            auto center = eyeRelative(chunk.center);
            const float radius = chunk.radius * kitScale;
            const bool directChunk = inFrustum(center, radius + .1f);
            if (!directChunk && (!trace || !inFrustum(center, radius + rayReach))) continue;
            for (auto id : chunk.placements) {
                const auto& placement = city.placements[id];
                auto offset = eyeRelative(placement.center);
                const float bounds = placement.radius * kitScale;
                const bool direct = directChunk && inFrustum(offset, bounds + .1f);
                if (!direct && (!trace || !inFrustum(offset, bounds + rayReach))) continue;
                const float distance = std::max(0.f, std::hypot(offset[0], offset[1], offset[2]) - bounds);
                const auto unitsPerMeter = activeKit == 2u ? kitScale : .08f;
                const auto lod = selectCityModuleLod(distance, unitsPerMeter, placement.seed);
                auto& group = selectedModules[placement.modules[lod]];
                (direct ? group.visible : group.rayOnly).push_back({id, {
                    1.f,
                    cityDetailScale(distance, unitsPerMeter, placement.seed, 1u),
                    cityDetailScale(distance, unitsPerMeter, placement.seed, 2u)
                }});
                if (direct) ++citySelection.visible; else ++citySelection.rayOnly;
            }
        }
    }
};

BooFilmSceneHandle* boo_film_scene_create(
    const BooBmeshView* meshes,
    uint32_t mesh_count,
    bool include_facade_geometry,
    BooFilmStaticBuffers* out_buffers,
    char* error_buf,
    size_t error_buf_size) {
    if (error_buf && error_buf_size > 0) error_buf[0] = '\0';
    if (!meshes || mesh_count < 8u || !out_buffers) {
        writeError(error_buf, error_buf_size, "boo_film_scene_create requires 8 verified BooBmeshViews");
        return nullptr;
    }

    try {
        auto h = std::make_unique<BooFilmSceneHandle>();
        auto& s = *h;

        // The files hold about nine tenths of the finished scene; the rest is built below. Reserving room for all of it
        // saves copying the growing arrays (147 MB of vertices in the end) every time they fill up.
        size_t fileVertices = 0, fileIndices = 0;
        for (uint32_t m = 0; m < mesh_count; ++m) {
            fileVertices += meshes[m].vertex_count;
            fileIndices += meshes[m].index_count;
        }
        s.vertices.reserve(fileVertices + fileVertices / 4u);
        s.indices.reserve(fileIndices + fileIndices / 4u);

        // from src/render/trilogy_renderer.cpp:1455-1464
        auto appendMesh = [&](const Bmesh& source, uint32_t kit, std::vector<Part>& destination) {
            const auto baseVertex = static_cast<uint32_t>(s.vertices.size());
            for (auto sub : source.submeshes) {
                sub.firstIndex += static_cast<uint32_t>(s.indices.size());
                sub.firstVertex += baseVertex;
                destination.push_back(Part{sub, kit});
            }
            for (auto i : source.indices) s.indices.push_back(i + baseVertex);
            s.vertices.insert(s.vertices.end(), source.vertices.begin(), source.vertices.end());
        };

        // Views: 0=shanghai_trestle, 1=shenzhen_evtol, 2=taipei_101_hero, 3=taipei_basin_relief,
        //        4=glass_orchid_hero, 5=enamel_cathedral, 6=microbial_sanctuary, 7=dawn_alcove
        static constexpr const char* kKitNames[4] = {
            "shanghai_trestle", "shenzhen_evtol", "taipei_101_hero", "glass_orchid_hero"
        };
        static constexpr uint32_t kKitViewIdx[4] = {0u, 1u, 2u, 4u};

        std::array<Bmesh, 3> lightSourceMeshes{};
        std::vector<HorizonSector> pendingHorizonSectors;
        std::array<bool, 3> authoredKitLoaded{true, true, true};

        // from src/render/trilogy_renderer.cpp:1478-1553
        for (uint32_t k = 0; k < 4u; ++k) {
            Bmesh mesh = bmeshFromView(meshes[kKitViewIdx[k]], kKitNames[k]);
            if (k == 1u || k == 2u) {
                appendCityModules(s.city, k, mesh);
            }
            auto appendKit = [&](const Bmesh& source) {
                appendMesh(source, k, s.parts);
            };
            if (k == 2u && mesh.sourcePayloadCrc == 0x252bd557u) {
                Bmesh relief = bmeshFromView(meshes[3u], "taipei_basin_relief");
                if (relief.submeshes.size() == 1u && relief.submeshes.front().part == 6u &&
                    relief.submeshes.front().material == 19u) {
                    std::erase_if(mesh.submeshes, [](const auto& sub) {
                        return sub.part == 6u && (sub.material == 2u || sub.material == 19u);
                    });
                    appendKit(relief);
                    pendingHorizonSectors = buildTaipeiHorizonSectors(relief, s.city, mesh);
                }
            }
            if (k == 2u) {
                (void)splitTaipeiDamper(mesh);
            }
            appendKit(mesh);
            if (k == 2u) {
                appendKit(buildCityLift(kObservatoryLiftShaft));
                appendKit(buildCityLift(kObservatoryLiftCab));
            } else if (k == 1u) {
                appendKit(buildCityLift(kWaterfrontLiftRails));
                appendKit(buildCityLift(kWaterfrontLiftCab));
            }
            if (k < 3u) appendKit(buildCityAircraft(kSkyPlane));
            if (k == 0u) appendKit(buildShanghaiPoliceHelicopter());
            if (k == 1u) appendKit(buildCityAircraft(kShenzhenRelay));
            if (k == 2u) {
                appendKit(buildCityAircraft(kSkyDrone));
                appendKit(buildCityBlimp(cityBlimpSigns("en-US")));
                for (auto part : {kParcelCase, kParcelLine, kParcelDock}) appendKit(buildParcelHardware(part));
                for (auto part : {kBannerMast, kBannerCloth}) appendKit(buildWindBanner(part));
            }
            if (k < 3u) {
                lightSourceMeshes[k] = std::move(mesh);
            }
        }

        // from src/render/trilogy_renderer.cpp:1554-1589
        s.cityLights = buildCityPracticalLights(
            s.city, &lightSourceMeshes[0], &lightSourceMeshes[1], &lightSourceMeshes[2]);
        std::vector<MediaFacadeMount> pendingMediaFacades;
        if (include_facade_geometry) {
            for (uint32_t k = 0; k < 3u; ++k) {
                auto cityMounts = buildCityMediaFacades(k, lightSourceMeshes[k]);
                s.cityHasMediaFacades[k] = !cityMounts.empty();
                for (auto& m : cityMounts) pendingMediaFacades.push_back(std::move(m));
            }
        }
        for (uint32_t k = 0; k < 3u; ++k) {
            if (authoredKitLoaded[k]) {
                s.rooftopStrobeAnchors[k] = buildCityRooftopStrobeAnchors(k, lightSourceMeshes[k], s.city);
            }
        }
        lightSourceMeshes = {};

        // from src/render/trilogy_renderer.cpp:1590-1615
        static constexpr const char* kHeroNames[3] = {"enamel_cathedral", "microbial_sanctuary", "dawn_alcove"};
        for (uint32_t k = 0; k < 3u; ++k) {
            Bmesh micro = bmeshFromView(meshes[5u + k], kHeroNames[k]);
            appendMesh(micro, k + 4u, s.parts);
        }
        appendMesh(buildCityBird(CityBirdSpecies::BlackKite), 2u, s.birdTemplates[0]);
        appendMesh(buildCityBird(CityBirdSpecies::Egret), 1u, s.birdTemplates[1]);
        appendMesh(buildCityBird(CityBirdSpecies::NightHeron), 2u, s.birdTemplates[2]);
        for (size_t m = 0; m < kMarbleTemplateMats.size(); ++m) {
            BmeshSubmesh sph = appendSmoothSphereTemplate(
                s.vertices, s.indices, kMarbleTemplateMats[m], 900u + static_cast<uint32_t>(m));
            s.marbleTemplates[m] = Part{sph, 99u};
        }

        s.buildChunks();
        s.moduleParts.resize(s.city.modules.size());
        s.selectedModules.resize(s.city.modules.size());
        for (size_t m = 0; m < s.city.modules.size(); ++m) {
            const Bmesh& mesh = s.city.modules[m];
            s.moduleBounds.push_back({
                mesh.bounds[0], mesh.bounds[1], mesh.bounds[2],
                mesh.bounds[3], mesh.bounds[4], mesh.bounds[5]
            });
            for (auto sub : mesh.submeshes) {
                std::array<float, 3> detailCenter{};
                if (sub.part >> 16) {
                    std::array<float, 3> lo, hi;
                    lo.fill(std::numeric_limits<float>::max());
                    hi.fill(std::numeric_limits<float>::lowest());
                    for (uint32_t i = 0; i < sub.vertexCount; ++i) {
                        const auto& pos = mesh.vertices[sub.firstVertex + i].positionMaterial;
                        for (int axis = 0; axis < 3; ++axis) {
                            lo[axis] = std::min(lo[axis], pos[axis]);
                            hi[axis] = std::max(hi[axis], pos[axis]);
                        }
                    }
                    for (int axis = 0; axis < 3; ++axis) detailCenter[axis] = (lo[axis] + hi[axis]) * .5f;
                }
                sub.firstIndex += static_cast<uint32_t>(s.indices.size());
                sub.firstVertex += static_cast<uint32_t>(s.vertices.size());
                Part mp{sub, 0u};
                mp.detailCenter = detailCenter;
                s.moduleParts[m].push_back(mp);
            }
            const uint32_t baseVertex = static_cast<uint32_t>(s.vertices.size());
            for (auto index : mesh.indices) s.indices.push_back(baseVertex + index);
            s.vertices.insert(s.vertices.end(), mesh.vertices.begin(), mesh.vertices.end());
        }
        s.city.modules.clear();

        // from src/render/trilogy_renderer.cpp:1661-1863
        {
            Bmesh vessel = buildHuangpuVessel();
            s.shanghaiVesselLocalBounds = vessel.bounds;
            appendMesh(vessel, 0u, s.shanghaiVesselParts);
            appendMesh(buildShenzhenPatrolCraft(), 1u, s.shenzhenPatrolParts);
            appendMesh(buildShenzhenBuoy(false), 1u, s.shenzhenPortBuoyParts);
            appendMesh(buildShenzhenBuoy(true), 1u, s.shenzhenStbdBuoyParts);
        }
        std::optional<Bmesh> pendingVesselWake = buildVesselWake();
        std::optional<Bmesh> pendingTrafficCapsule = buildTrafficCapsule();
        std::optional<Bmesh> pendingAirspacePod = buildAirspacePod();
        const size_t maxStrobeAnchors = std::max({
            s.rooftopStrobeAnchors[0].size(),
            s.rooftopStrobeAnchors[1].size(),
            s.rooftopStrobeAnchors[2].size()
        });
        std::optional<Bmesh> pendingRooftopStrobe;
        if (maxStrobeAnchors > 0u) pendingRooftopStrobe = buildRooftopStrobe();

        std::vector<Part*> geometriesById;
        std::vector<std::string> geometryLabels;
        auto addGeometry = [&](Part& part, const std::string& label) {
            geometriesById.push_back(&part);
            geometryLabels.push_back(label);
        };
        for (size_t i = 0; i < s.parts.size(); ++i) addGeometry(s.parts[i], "parts[" + std::to_string(i) + "]");
        for (size_t sp = 0; sp < s.birdTemplates.size(); ++sp)
            for (size_t i = 0; i < s.birdTemplates[sp].size(); ++i)
                addGeometry(s.birdTemplates[sp][i], "birdTemplates[" + std::to_string(sp) + "][" + std::to_string(i) + "]");
        for (size_t i = 0; i < s.marbleTemplates.size(); ++i) addGeometry(s.marbleTemplates[i], "marbleTemplates[" + std::to_string(i) + "]");
        for (size_t m = 0; m < s.moduleParts.size(); ++m)
            for (size_t i = 0; i < s.moduleParts[m].size(); ++i)
                addGeometry(s.moduleParts[m][i], "moduleParts[" + std::to_string(m) + "][" + std::to_string(i) + "]");
        for (size_t i = 0; i < s.shanghaiVesselParts.size(); ++i) addGeometry(s.shanghaiVesselParts[i], "shanghaiVesselParts[" + std::to_string(i) + "]");
        for (size_t i = 0; i < s.shenzhenPatrolParts.size(); ++i) addGeometry(s.shenzhenPatrolParts[i], "shenzhenPatrolParts[" + std::to_string(i) + "]");
        for (size_t i = 0; i < s.shenzhenPortBuoyParts.size(); ++i) addGeometry(s.shenzhenPortBuoyParts[i], "shenzhenPortBuoyParts[" + std::to_string(i) + "]");
        for (size_t i = 0; i < s.shenzhenStbdBuoyParts.size(); ++i) addGeometry(s.shenzhenStbdBuoyParts[i], "shenzhenStbdBuoyParts[" + std::to_string(i) + "]");

        // One allocation site per mesh ID: firstIndices and geometryInfo grow together.
        auto allocateMeshId = [&s](Part& part, const std::string& label) {
            part.meshId = static_cast<uint32_t>(s.firstIndices.size());
            s.geometryOrigin.push_back(label + " kit=" + std::to_string(part.kit) + " material=" + std::to_string(part.sub.material) +
                                       " firstIndex=" + std::to_string(part.sub.firstIndex));
            s.firstIndices.push_back(part.sub.firstIndex);
            BooFilmGeometryInfo g{};
            g.index_count = part.sub.indexCount;
            g.material = part.sub.material;
            g.flags = part.rasterOnly ? BOO_FILM_GEOMETRY_RASTER_ONLY : 0u;
            s.geometryInfo.push_back(g);
        };

        // from src/render/trilogy_renderer.cpp:1771-1786
        for (size_t g = 0; g < geometriesById.size(); ++g) {
            Part* part = geometriesById[g];
            allocateMeshId(*part, geometryLabels[g]);
            if (isGlassMaterial(part->sub.material) && part->sub.indexCount > 0u) {
                part->glassBoundsMin.fill(std::numeric_limits<float>::max());
                part->glassBoundsMax.fill(std::numeric_limits<float>::lowest());
                for (uint32_t i = 0; i < part->sub.indexCount; ++i) {
                    const auto& pos = s.vertices[s.indices[part->sub.firstIndex + i]].positionMaterial;
                    for (int axis = 0; axis < 3; ++axis) {
                        part->glassBoundsMin[axis] = std::min(part->glassBoundsMin[axis], pos[axis]);
                        part->glassBoundsMax[axis] = std::max(part->glassBoundsMax[axis], pos[axis]);
                    }
                }
                part->glassBoundsValid = true;
            }
        }
        for (const auto& sec : pendingHorizonSectors) {
            BooFilmSceneHandle::HorizonSectorParts dst{};
            dst.center = sec.center;
            dst.radius = sec.radius;
            dst.kit = sec.kit;
            dst.tier = sec.tier;
            dst.seed = sec.seed;
            appendMesh(sec.mesh, sec.kit, dst.parts);
            for (size_t i = 0; i < dst.parts.size(); ++i) {
                dst.parts[i].rasterOnly = true;
                allocateMeshId(dst.parts[i], "horizonSector[" + std::to_string(s.horizonSectors.size()) + "].parts[" + std::to_string(i) + "] tier=" + std::to_string(sec.tier) + " seed=" + std::to_string(sec.seed));
            }
            s.horizonSectors.push_back(std::move(dst));
        }
        for (const auto& mount : pendingMediaFacades) {
            BooFilmSceneHandle::MediaFacadeParts dst{};
            dst.center = mount.center;
            dst.radius = mount.radius;
            dst.kit = mount.kit;
            dst.aspectByte = mount.aspectByte;
            dst.phaseSeed = mount.phaseSeed;
            appendMesh(mount.mesh, mount.kit, dst.parts);
            for (size_t i = 0; i < dst.parts.size(); ++i) {
                dst.parts[i].rasterOnly = true;
                allocateMeshId(dst.parts[i], "mediaFacade[" + std::to_string(s.mediaFacades.size()) + "].parts[" + std::to_string(i) + "]");
            }
            s.mediaFacades.push_back(std::move(dst));
        }
        if (pendingVesselWake) {
            appendMesh(*pendingVesselWake, 0u, s.vesselWakeParts);
            for (size_t i = 0; i < s.vesselWakeParts.size(); ++i) {
                s.vesselWakeParts[i].rasterOnly = true;
                allocateMeshId(s.vesselWakeParts[i], "vesselWakeParts[" + std::to_string(i) + "]");
            }
        }
        if (pendingTrafficCapsule) {
            appendMesh(*pendingTrafficCapsule, 1u, s.trafficCapsuleParts);
            for (size_t i = 0; i < s.trafficCapsuleParts.size(); ++i) {
                s.trafficCapsuleParts[i].rasterOnly = true;
                allocateMeshId(s.trafficCapsuleParts[i], "trafficCapsuleParts[" + std::to_string(i) + "]");
            }
        }
        if (pendingAirspacePod) {
            appendMesh(*pendingAirspacePod, 1u, s.airspacePodParts);
            for (size_t i = 0; i < s.airspacePodParts.size(); ++i) {
                s.airspacePodParts[i].rasterOnly = true;
                allocateMeshId(s.airspacePodParts[i], "airspacePodParts[" + std::to_string(i) + "]");
            }
        }
        if (pendingRooftopStrobe) {
            appendMesh(*pendingRooftopStrobe, 0u, s.rooftopStrobeParts);
            for (size_t i = 0; i < s.rooftopStrobeParts.size(); ++i) {
                s.rooftopStrobeParts[i].rasterOnly = true;
                allocateMeshId(s.rooftopStrobeParts[i], "rooftopStrobeParts[" + std::to_string(i) + "]");
            }
        }

        s.configureDeformingSurfaces();
        s.prepareDeforming(s.canopy);
        s.prepareDeforming(s.banner);

        // Deformation flags depend on the prepared surfaces, so they are set after prepareDeforming.
        for (const auto* surf : {&s.canopy, &s.banner})
            for (uint32_t index : surf->partIndices) {
                s.geometryInfo[s.parts[index].meshId].flags |= BOO_FILM_GEOMETRY_VERTEX_DEFORMED;
                s.geometryOrigin[s.parts[index].meshId] += std::string(" deformingSurface=") + surf->name;
            }

        std::memset(out_buffers, 0, sizeof(*out_buffers));
        out_buffers->geometry = s.geometryInfo.data();
        out_buffers->vertices = s.vertices.data();
        out_buffers->vertex_count = static_cast<uint32_t>(s.vertices.size());
        out_buffers->vertex_stride = static_cast<uint32_t>(sizeof(BmeshVertex));
        out_buffers->indices = s.indices.data();
        out_buffers->index_count = static_cast<uint32_t>(s.indices.size());
        out_buffers->first_indices = s.firstIndices.data();
        out_buffers->first_index_count = static_cast<uint32_t>(s.firstIndices.size());
        out_buffers->city_lights = s.cityLights.lights.data();
        out_buffers->city_light_count = static_cast<uint32_t>(s.cityLights.lights.size());
        out_buffers->city_light_stride = static_cast<uint32_t>(sizeof(CityPracticalLight));
        out_buffers->city_light_cells = s.cityLights.cells.data();
        out_buffers->city_light_cell_count = static_cast<uint32_t>(s.cityLights.cells.size());

        return h.release();
    } catch (const std::exception& e) {
        writeError(error_buf, error_buf_size, e.what());
        return nullptr;
    } catch (...) {
        writeError(error_buf, error_buf_size, "Unknown C++ exception in boo_film_scene_create");
        return nullptr;
    }
}

size_t boo_film_scene_geometry_origin(const BooFilmSceneHandle* handle, uint32_t mesh_id, char* out, size_t out_size) {
    if (!handle || !out || out_size == 0) return 0;
    out[0] = '\0';
    if (mesh_id >= handle->geometryOrigin.size()) return 0;
    const std::string& label = handle->geometryOrigin[mesh_id];
    const size_t n = std::min(label.size(), out_size - 1);
    std::memcpy(out, label.data(), n);
    out[n] = '\0';
    return n;
}

void boo_film_scene_destroy(BooFilmSceneHandle* handle) {
    delete handle;
}

void boo_film_scene_set_motion(BooFilmSceneHandle* handle, bool enabled) {
    if (handle) handle->motionEnabled = enabled;
}

#ifdef BOO_FILM_DIRECTOR
struct BooDirector {
    ScriptedDirector scripted;
};

BooDirector* boo_director_create(void) { return new (std::nothrow) BooDirector{}; }
void boo_director_destroy(BooDirector* handle) { delete handle; }

bool boo_director_eligible(double seconds) {
    if (!std::isfinite(seconds) || seconds < 0 || seconds > 360) return false;
    FrameContext ctx{};
    ctx.sampleRate = kDefaultSampleRate;
    ctx.samplePosition = std::llround(seconds * ctx.sampleRate);
    const auto mode = ShowVisualMode::FullFilm360s;
    const auto& cue = film360Acts()[findFilmActIndexAtSample(ctx.samplePosition)];
    // Last Light before the handoff, the river and space cutaways, and the
    // completed Dawn move have no director-controlled camera or stage.
    return cue.allowDirectorModulation && seconds >= kLastLightKeys.back().t && seconds < float(kKeepsakeDoorway) &&
           shanghaiRiverSample(mode, ctx) < 0 && !isOrbitalCutaway(mode, ctx);
}

bool boo_director_input(BooDirector* handle, double seconds, uint32_t edition, uint64_t seed,
                        bool reset, double dt, float envelope, float features[16], uint32_t* category) {
    if (!handle || !features || !category || !std::isfinite(seconds) || !std::isfinite(dt)) return false;
    try {
        FilmRasterOptions opts{};
        if (seed) opts.seed = seed;
        opts.edition = edition == 1 ? Edition::Midnight : Edition::Family;
        opts.directorDelta = std::clamp(dt, 0.0, 0.1);
        if (std::isfinite(envelope) && envelope >= 0) opts.directorAudio = std::min(envelope, 1.0f);
        if (reset) handle->scripted.reset(opts.seed);
        // makeFilmFrameContext advances the scripted director exactly once.
        // Features 10–14 are the updated baseline, never the previous prediction.
        const auto ctx = makeFilmFrameContext(seconds, opts, &handle->scripted);
        const auto cue = makeFilmSceneCue(ctx.actIndex, opts.seed, opts.sampleRate);
        if (!cue.allowDirectorModulation) return false;
        *category = static_cast<uint32_t>(handle->scripted.currentState().category);
        const auto fv = handle->scripted.buildFeatures(ctx, &cue);
        std::copy(fv.values.begin(), fv.values.end(), features);
        return true;
    } catch (...) {
        return false;
    }
}
#endif

namespace {
void applyLiveControls(FilmRasterOptions& opts, const BooFilmLiveControls* live) {
    if (!live) return;
    auto finite01 = [](float v) { return std::isfinite(v) ? std::clamp(v, 0.0f, 1.0f) : 0.0f; };
    opts.reducedFlash = live->reduced_flash;
    opts.motionScale = std::isfinite(live->motion_scale) ? std::clamp(live->motion_scale, 0.0f, 1.0f) : 1.0f;
    opts.audioReactive.low = finite01(live->audio_low);
    opts.audioReactive.mid = finite01(live->audio_mid);
    opts.audioReactive.high = finite01(live->audio_high);
    opts.audioReactive.beat = finite01(live->audio_beat);
    opts.audioReactive.level = finite01(live->audio_level);
#ifdef BOO_FILM_DIRECTOR
    if (live->use_director && std::all_of(std::begin(live->director), std::end(live->director),
            [](float value) { return std::isfinite(value) && value >= 0 && value <= 1; })) {
        opts.directorControls = live->director;
    }
#endif
}
} // namespace

float boo_film_evaluate_mood_iris(
    double film_seconds,
    uint32_t edition,
    uint64_t seed) {
    return boo_film_evaluate_mood_iris_live(film_seconds, edition, seed, nullptr);
}

float boo_film_evaluate_mood_iris_live(
    double film_seconds,
    uint32_t edition,
    uint64_t seed,
    const BooFilmLiveControls* live) {
    FilmRasterOptions opts{};
    opts.edition = (edition == 1u) ? Edition::Midnight : Edition::Family;
    if (seed != 0ULL) opts.seed = seed;
    applyLiveControls(opts, live);
    const FrameContext ctx = makeFilmFrameContext(film_seconds, opts);
    return ctx.moodIrisAngle;
}

bool boo_film_scene_prepare_frame(
    BooFilmSceneHandle* handle,
    double film_seconds,
    uint32_t width,
    uint32_t height,
    uint32_t edition,
    uint64_t seed,
    bool include_glass,
    bool include_facade,
    const BooFilmBakedFrameInputs* baked_inputs,
    BooFilmFrameView* out_frame) {
    return boo_film_scene_prepare_frame_rays(handle, film_seconds, width, height, edition, seed, include_glass,
                                             include_facade, false, baked_inputs, out_frame);
}

bool boo_film_scene_prepare_frame_rays(
    BooFilmSceneHandle* handle,
    double film_seconds,
    uint32_t width,
    uint32_t height,
    uint32_t edition,
    uint64_t seed,
    bool include_glass,
    bool include_facade,
    bool include_ray_only,
    const BooFilmBakedFrameInputs* baked_inputs,
    BooFilmFrameView* out_frame) {
    return boo_film_scene_prepare_frame_live(handle, film_seconds, width, height, edition, seed, include_glass,
                                             include_facade, include_ray_only, baked_inputs, nullptr, false, out_frame);
}

bool boo_film_scene_prepare_frame_live(
    BooFilmSceneHandle* handle,
    double film_seconds,
    uint32_t width,
    uint32_t height,
    uint32_t edition,
    uint64_t seed,
    bool include_glass,
    bool include_facade,
    bool include_ray_only,
    const BooFilmBakedFrameInputs* baked_inputs,
    const BooFilmLiveControls* live,
    bool request_primary_glass,
    BooFilmFrameView* out_frame) {
    if (!handle || !out_frame || !std::isfinite(film_seconds)) return false;

    auto& s = *handle;
    std::memset(out_frame, 0, sizeof(*out_frame));

    FilmRasterOptions opts{};
    opts.visualMode = s.visualMode;
    opts.width = std::max(1u, width);
    opts.height = std::max(1u, height);
    opts.edition = (edition == 1u) ? Edition::Midnight : Edition::Family;
    if (seed != 0ULL) opts.seed = seed;
    opts.cityLightSetCounts = s.cityLights.setCounts;
    opts.cityHasMediaFacades = include_facade ? s.cityHasMediaFacades : std::array<bool, 3>{false, false, false};
    opts.graphicsSwitches.noMediaFacades = !include_facade;
    applyLiveControls(opts, live);

    const FrameContext f = makeFilmFrameContext(film_seconds, opts);
    const M1CameraState camera = evaluateFilmCamera(opts.visualMode, f);
    const bool orbital = isOrbitalCutaway(opts.visualMode, f);
    const bool isM2 = (opts.visualMode == ShowVisualMode::M2Trilogy180s);
    const int32_t sr = std::max<int32_t>(1, f.sampleRate);
    const float filmTime = float(double(f.samplePosition) / sr);
    const int64_t riverSample = shanghaiRiverSample(opts.visualMode, f);
    const float sceneTime = riverSample >= 0 ? float(double(riverSample) / sr) : filmTime;
    const uint32_t act = riverSample >= 0 ? 0u : isM2
        ? static_cast<uint32_t>(std::clamp<int64_t>(f.samplePosition / 2880000, 0, 2))
        : ((opts.visualMode == ShowVisualMode::FullFilm360s && filmTime >= 245.f && filmTime < 275.f) ? 1u : 2u);

    // 1. Deforming cloth surfaces (from src/render/trilogy_renderer.cpp:2795-2804)
    bool deformedAssigned = false;
    auto checkSurface = [&](BooFilmSceneHandle::DeformingSurface& surf, bool isBanner) {
        const bool wantActive = surf.ready && !deformedAssigned && !isM2 && riverSample < 0 && !orbital &&
                                !surf.partIndices.empty() &&
                                isPartActiveInShow(s.parts[surf.partIndices[0]], filmTime, opts.visualMode);
        if (wantActive && baked_inputs) {
            const float* gridXyz = isBanner ? baked_inputs->wind_banner_xyz : baked_inputs->canopy_cloth_xyz;
            const uint32_t count = isBanner ? baked_inputs->wind_banner_float_count : baked_inputs->canopy_cloth_float_count;
            const bool trackActive = isBanner ? baked_inputs->wind_banner_active : baked_inputs->canopy_cloth_active;
            if (trackActive && gridXyz && count >= uint32_t(surf.trackNodes()) * 3u) {
                s.applyDeformingFromBakedGrid(surf, gridXyz, count, *out_frame);
                deformedAssigned = true;
                return;
            }
        }
        s.restoreRestIfDeformed(surf, *out_frame);
    };
    checkSurface(s.banner, true);
    checkSurface(s.canopy, false);

    // 2. Assemble frame instances and draw batches (from src/render/trilogy_renderer.cpp:2806-3678)
    s.frameInstances.clear();
    s.motionKeys.clear();
    s.batches.clear();
    s.glassBatches.clear();
    s.primaryGlass.clear();
    s.rayOnlyRows.clear();
    s.rayOnlyPlacements.clear();
    s.citySelection = {};

    // Glass frustum culling helper (from src/render/trilogy_renderer.cpp:2816-2818, 2870-2890)
    float glassForward[3]{}, glassRight[3]{}, glassUp[3]{};
    for (int axis = 0; axis < 3; ++axis) glassForward[axis] = camera.target[axis] - camera.eye[axis];
    boo::film::normalize(glassForward);
    boo::film::cross(camera.up, glassForward, glassRight);
    boo::film::normalize(glassRight);
    boo::film::cross(glassForward, glassRight, glassUp);
    const float glassTanY = std::tan(camera.fovYRadians * 0.5f) * (1.0f + 4.0f / float(std::max(opts.height, 1u)));
    const float glassTanX = std::tan(camera.fovYRadians * 0.5f) * (float(opts.width) / float(std::max(opts.height, 1u))) *
                            (1.0f + 4.0f / float(std::max(opts.width, 1u)));
    auto glassInFrustum = [&](const Part& part, const float* rows) {
        if (!part.glassBoundsValid) return true;
        bool outside[6] = {true, true, true, true, true, true};
        for (unsigned corner = 0; corner < 8; ++corner) {
            const float p[4] = {
                (corner & 1u) ? part.glassBoundsMax[0] : part.glassBoundsMin[0],
                (corner & 2u) ? part.glassBoundsMax[1] : part.glassBoundsMin[1],
                (corner & 4u) ? part.glassBoundsMax[2] : part.glassBoundsMin[2],
                1.0f
            };
            float d[3];
            for (int axis = 0; axis < 3; ++axis) {
                d[axis] = rows[axis * 4] * p[0] + rows[axis * 4 + 1] * p[1] +
                          rows[axis * 4 + 2] * p[2] + rows[axis * 4 + 3] - camera.eye[axis];
            }
            auto project = [&](const float* v) { return d[0] * v[0] + d[1] * v[1] + d[2] * v[2]; };
            const float x = project(glassRight), y = project(glassUp), z = project(glassForward);
            outside[0] &= z < 0.1f;
            outside[1] &= z > 3200.0f;
            outside[2] &= x < -z * glassTanX;
            outside[3] &= x > z * glassTanX;
            outside[4] &= y < -z * glassTanY;
            outside[5] &= y > z * glassTanY;
        }
        return !std::any_of(std::begin(outside), std::end(outside), [](bool v) { return v; });
    };

    // Match the authored actor across culling, LOD, and ray-only table changes.
    // A material seed or compacted table row is not an identity.
    auto append = [&](const Part& part, const DrawConstants& draw, uint32_t instSeed,
                      bool visible = true, uint32_t actor = 0u) {
        const uint32_t id = static_cast<uint32_t>(s.frameInstances.size());
        InstanceData inst{};
        if (!fillInstanceData(draw, part.meshId, instSeed, inst)) {
            return;
        }
        s.frameInstances.push_back(inst);
        if (s.motionEnabled) s.motionKeys.push_back((uint64_t(part.meshId) << 32u) | actor);
        if (!visible) return;
        // from src/render/trilogy_renderer.cpp:2956-2971
        if (isGlassMaterial(draw.mat)) {
            if (!include_glass) {
                return;
            }
            auto appendPane = [&](std::vector<BooFilmDrawBatch>& list, bool primary) {
                const bool twoSided = !primary && part.kit == 0u && draw.part == 184u;
                if (!list.empty()) {
                    auto& last = list.back();
                    if (last.mesh_id == part.meshId && last.two_sided == twoSided && last.first + last.count == id) {
                        ++last.count;
                        return;
                    }
                }
                list.push_back({id, 1u, part.sub.indexCount, part.meshId, false, twoSided, false, primary});
            };
            // Windows culls snapshot panes only. PSRay shades the original
            // visible instances, without promoting any offscreen receiver.
            if (request_primary_glass) appendPane(s.primaryGlass, true);
            if (glassInFrustum(part, draw.rows)) appendPane(s.glassBatches, false);
            return;
        }
        const bool isMediaFacade = (draw.part == kMediaFacadeBand);
        if (isMediaFacade && !include_facade) {
            return;
        }
        const bool cutout = isCutoutMaterial(draw.mat);
        if (!s.batches.empty()) {
            auto& last = s.batches.back();
            if (last.mesh_id == part.meshId && last.media_facade == isMediaFacade &&
                last.cutout == cutout && last.first + last.count == id) {
                ++last.count;
                return;
            }
        }
        s.batches.push_back(BooFilmDrawBatch{
            id, 1u, part.sub.indexCount, part.meshId, cutout, false, isMediaFacade, false
        });
    };

    std::array<float, 4> courierLamp{};
    const float orchidMotion = std::clamp(f.motionScale, 0.f, 1.f)
        * (f.edition == Edition::Midnight ? 1.24f : 1.f)
        * (f.qualityPreset == QualityPresetId::Experimental4K ? 1.28f : 1.f);
    const bool terrace = act == 2u && !(opts.visualMode == ShowVisualMode::FullFilm360s && filmTime >= 338.5f);
    const float terraceFade = (opts.visualMode == ShowVisualMode::FullFilm360s)
        ? std::clamp((338.5f - filmTime) / 3.f, 0.f, 1.f) : 1.f;
    std::array<float, kPlanterOrchids> planterGust{};
    if (terrace && orchidMotion > 0.f) {
        for (uint32_t plant = 0; plant < kPlanterOrchids; ++plant) {
            const float crossing = plant ? 0.f : 9.7f / 4.f;
            const auto pos = sanctuaryCourierPosition(filmTime - crossing, boo::film::cityFlightMotion(f));
            const float dx = pos[0] - 4.85f, dz = pos[2] - 7.02f;
            const float pulse = std::clamp(1.f - (dx * dx + dz * dz) / 11.f, 0.f, 1.f);
            planterGust[plant] = (plant ? 1.f : .55f) * pulse * pulse * terraceFade;
        }
    }

    auto transformWithBaked = [&](const Part& part, bool oppositeAirliner = false) -> DrawConstants {
        DrawConstants dc = boo::film::transform(part, f, sceneTime, oppositeAirliner, opts.visualMode, nullptr);
        if (baked_inputs) {
            if (part.kit == 2u && part.sub.part == kTaipeiDamperPart) {
                std::copy_n(baked_inputs->taipei_damper_world_rows, 12, dc.rows);
            } else if (part.kit == 2u && part.sub.part == kParcelCase) {
                std::copy_n(baked_inputs->parcel_case_rows, 12, dc.rows);
            } else if (part.kit == 2u && part.sub.part == kParcelLine) {
                std::copy_n(baked_inputs->parcel_line_rows, 12, dc.rows);
            } else if (part.kit >= 4u && part.sub.part >= 220u && part.sub.part <= 223u) {
                const uint32_t vaneIdx = part.sub.part - 220u;
                std::copy_n(baked_inputs->iris_vane_world_rows + vaneIdx * 12u, 12, dc.rows);
            }
        }
        return dc;
    };

    for (const auto& part : s.parts) {
        if (orbital) break;
        const bool active = (isM2 || riverSample >= 0)
            ? (part.kit == act || (act == 2u && part.kit >= 2u))
            : isPartActiveInShow(part, filmTime, opts.visualMode);
        if (!active) continue;
        auto draw = transformWithBaked(part, false);
        if (part.kit != 3u) {
            if (part.kit == 2u && part.sub.part == kSkyDrone) {
                courierLamp = {draw.rows[3], draw.rows[7], draw.rows[11], 1.f};
            }
            append(part, draw, 0u, true);
            if (part.kit == 2u && part.sub.part == kSkyPlane) {
                append(part, transformWithBaked(part, true), 0u, true, 1u);
            }
            continue;
        }
        poseOrchid(draw, part.sub.part, camera.revealOpen01, filmTime, orchidMotion, 0.f);
        append(part, draw, 0u, true);
        if (!terrace) continue;

        for (uint32_t plant = 0; plant < kPlanterOrchids; ++plant) {
            const float side = plant ? 1.f : -1.f;
            const float scale = (plant ? .50f : .62f) * terraceFade;
            const float hub[3] = {side * 4.85f, 2.86f - scale * kOrchidRoot[1], 7.02f};
            writeModelTransform(draw.rows, hub, -side * .46f, 0.f, 0.f, scale);
            poseOrchid(draw, part.sub.part, 1.f, filmTime, .87f * orchidMotion, side * 1.8f, planterGust[plant]);
            append(part, draw, 0u, true, plant + 1u);
        }
        if (part.sub.part == 14u && part.sub.material == 3u && camera.revealOpen01 > .01f && orchidMotion > 0.f) {
            constexpr uint32_t counts[]{4u, 10u, kMaxDriftingPetals};
            const uint32_t count = counts[std::min(2u, effectiveEffectsDetail(f))];
            for (uint32_t i = 0; i < count; ++i) {
                append(part, driftingPetal(i, filmTime, orchidMotion, terraceFade * camera.revealOpen01), 0u, true, 3u + i);
            }
        }
    }

    Part kitPart{};
    kitPart.kit = 2u;
    const DrawConstants taipei = boo::film::transform(kitPart, f, sceneTime, false, opts.visualMode, nullptr);
    const float districtKit[4] = {taipei.rows[3], taipei.rows[7], taipei.rows[11], .08f / taipei.rows[0]};

    if (!orbital && (act == 1u || act == 2u)) {
        kitPart.kit = act;
        const auto kit = boo::film::transform(kitPart, f, sceneTime, false, opts.visualMode, nullptr);
        s.selectCity(camera, float(opts.width) / float(opts.height), act, kit, include_ray_only);
        for (size_t m = 0; m < s.moduleParts.size(); ++m) {
            const auto& group = s.selectedModules[m];
            for (const auto& part : s.moduleParts[m]) {
                // One emitter for both lists (Windows order: per part, visible placements then ray-only placements).
                auto emit = [&](const BooFilmSceneHandle::SelectedPlacement& placement, bool visible) {
                    const auto& location = s.city.placements[placement.id];
                    const uint32_t tier = part.sub.part >> 16;
                    const float fade = placement.detailScale[tier];
                    if (fade <= .001f) return;
                    DrawConstants dc{};
                    boo::film::composeAffine(kit.rows, location.rows.data(), dc.rows);
                    if (fade < 1.f) {
                        for (int row = 0; row < 3; ++row) {
                            float* basis = dc.rows + row * 4;
                            for (int axis = 0; axis < 3; ++axis) {
                                basis[3] += (1.f - fade) * basis[axis] * part.detailCenter[axis];
                                basis[axis] *= fade;
                            }
                        }
                    }
                    dc.mat = part.sub.material;
                    dc.part = part.sub.part & 0xffffu;
                    if (m != location.modules[2]) dc.part |= 1u << 24;
                    const size_t before = s.frameInstances.size();
                    append(part, dc, location.seed, visible, placement.id);
                    if (!visible && s.frameInstances.size() > before) {
                        s.rayOnlyRows.push_back(static_cast<uint32_t>(before));
                        s.rayOnlyPlacements.push_back(placement.id);
                    }
                };
                for (const auto& placement : group.visible) emit(placement, true);
                for (const auto& placement : group.rayOnly) emit(placement, false);
            }
        }
    }

    // Authored birds + opening kettle evaluated through the shared bridge helper (src/render/bird_flight.hpp)
    const bool hasKiteTemplates = !s.birdTemplates[0].empty() && s.birdTemplates[0].size() <= kMaxBirdParts;
    const bool hasEgretTemplates = !s.birdTemplates[1].empty() && s.birdTemplates[1].size() <= kMaxBirdParts;
    const bool hasHeronTemplates = !s.birdTemplates[2].empty();
    const EvaluatedBirdFrame birdFrame = evaluateFilmBirdsFrame(
        f, opts.visualMode, kInitialRasterBirds, hasKiteTemplates, hasEgretTemplates, hasHeronTemplates);

    std::vector<const EvaluatedBird*> authoredBirds;
    const EvaluatedBird* mirrorWitness = nullptr;
    std::vector<const EvaluatedBird*> kettleBirds;
    std::vector<const EvaluatedBird*> dawnEgrets;
    for (const auto& bird : birdFrame.birds) {
        switch (bird.role) {
        case FilmBirdRole::AuthoredCity:
            authoredBirds.push_back(&bird);
            break;
        case FilmBirdRole::MirrorWitness:
            mirrorWitness = &bird;
            break;
        case FilmBirdRole::FilmKettle:
            kettleBirds.push_back(&bird);
            break;
        case FilmBirdRole::DawnEgret:
            dawnEgrets.push_back(&bird);
            break;
        }
    }

    if (!authoredBirds.empty()) {
        const bool kites = (authoredBirds.front()->species == 0u);
        const auto firstPart = kites ? kKiteBody : kEgretBody;
        for (const auto& part : s.birdTemplates[kites ? 0 : 1]) {
            DrawConstants draw{};
            draw.mat = part.sub.material;
            draw.part = part.sub.part;
            const auto joint = part.sub.part - firstPart;
            for (const auto* bird : authoredBirds) {
                const auto& xf = bird->transforms.at(joint);
                std::copy(xf.begin(), xf.end(), draw.rows);
                append(part, draw, 0u, true, bird->index);
            }
        }
    }

    if (mirrorWitness && !s.birdTemplates[2].empty()) {
        for (const auto& part : s.birdTemplates[2]) {
            DrawConstants draw{};
            draw.mat = part.sub.material;
            draw.part = part.sub.part;
            const auto& xf = mirrorWitness->transforms.at(part.sub.part - kNightHeronBody);
            std::copy(xf.begin(), xf.end(), draw.rows);
            append(part, draw, 0u, true, kCityBirdCount);
        }
    }

    if (!dawnEgrets.empty() && !s.birdTemplates[1].empty()) {
        for (const auto& part : s.birdTemplates[1]) {
            DrawConstants draw{};
            draw.mat = part.sub.material;
            draw.part = part.sub.part;
            const auto joint = part.sub.part - kEgretBody;
            for (const auto* bird : dawnEgrets) {
                const auto& xf = bird->transforms.at(joint);
                std::copy(xf.begin(), xf.end(), draw.rows);
                append(part, draw, 0u, true, kCityBirdCount + 1u + bird->index);
            }
        }
    }

    // Horizon sectors, river craft, traffic capsules, airspace corridors & rooftop strobes
    // (from src/render/trilogy_renderer.cpp:3233-3529)
    if (!s.horizonSectors.empty() &&
        isHorizonBeltActive(opts.visualMode, act, filmTime, orbital, opts.isBenchmark, opts.graphicsSwitches)) {
        float hFwd[3], hRight[3], hUp[3];
        for (int a = 0; a < 3; ++a) hFwd[a] = camera.target[a] - camera.eye[a];
        boo::film::normalize(hFwd);
        boo::film::cross(camera.up, hFwd, hRight);
        boo::film::normalize(hRight);
        boo::film::cross(hFwd, hRight, hUp);
        const float hTanY = std::tan(camera.fovYRadians * 0.5f);
        const float hTanX = hTanY * (float(opts.width) / float(opts.height));
        const float hSideX = std::hypot(1.f, hTanX), hSideY = std::hypot(1.f, hTanY);
        const float hScale = taipei.rows[0];
        const bool liteSkipOuter = (f.qualityPreset == QualityPresetId::Lite);
        for (const auto& sec : s.horizonSectors) {
            if (sec.kit != act) continue;
            if (liteSkipOuter && sec.tier > 0u) continue;
            const float rel[3]{
                sec.center[0] * hScale + taipei.rows[3]  - camera.eye[0],
                sec.center[1] * hScale + taipei.rows[7]  - camera.eye[1],
                sec.center[2] * hScale + taipei.rows[11] - camera.eye[2]
            };
            const float r = sec.radius * hScale;
            const float pz = rel[0] * hFwd[0] + rel[1] * hFwd[1] + rel[2] * hFwd[2];
            const float px = rel[0] * hRight[0] + rel[1] * hRight[1] + rel[2] * hRight[2];
            const float py = rel[0] * hUp[0] + rel[1] * hUp[1] + rel[2] * hUp[2];
            if (pz + r < 0.1f || pz - r > 3200.f ||
                std::abs(px) > pz * hTanX + r * hSideX ||
                std::abs(py) > pz * hTanY + r * hSideY) continue;
            for (const auto& part : sec.parts) {
                DrawConstants draw = taipei;
                draw.first = part.sub.firstIndex;
                draw.mat = part.sub.material;
                draw.part = part.sub.part;
                append(part, draw, sec.seed, true, static_cast<uint32_t>(&sec - s.horizonSectors.data()));
            }
        }
    }

    // Story-synced media facade bands (from src/render/trilogy_renderer.cpp:3268-3298)
    if (include_facade && !s.mediaFacades.empty()) {
        const uint32_t mfAov = std::min<uint32_t>(f.interactive.aovMode, 7u);
        const bool filmCameraLive = !f.interactive.exploreActive && f.interactive.blendWeight == 0.0f;
        const MediaFacadeState mfState = evaluateMediaFacadeState(
            opts.visualMode, act, filmTime, orbital, filmCameraLive,
            opts.isBenchmark, f.interactive.lampsOff, mfAov,
            f.qualityPreset, opts.graphicsSwitches);
        if (mfState.active) {
            Part activeKitPart{};
            activeKitPart.kit = act;
            const DrawConstants kitTransform = (act == 2u)
                ? taipei
                : boo::film::transform(activeKitPart, f, sceneTime, false, opts.visualMode, nullptr);
            for (const auto& mount : s.mediaFacades) {
                if (mount.kit != act) continue;
                const uint32_t packedSeed =
                    (uint32_t(mfState.mode) << 24u) |
                    (uint32_t(mfState.fade01) << 16u) |
                    (uint32_t(mount.aspectByte) << 8u) |
                    uint32_t(mount.phaseSeed);
                for (const auto& part : mount.parts) {
                    DrawConstants draw = kitTransform;
                    draw.first = part.sub.firstIndex;
                    draw.mat = part.sub.material;
                    draw.part = part.sub.part;
                    append(part, draw, packedSeed, true, static_cast<uint32_t>(&mount - s.mediaFacades.data()));
                }
            }
        }
    }

    const float phase3Motion = boo::film::cityFlightMotion(f);
    const bool riverCraftOn = isRiverCraftActive(
        opts.visualMode, act, filmTime, orbital, riverSample >= 0, f.interactive.exploreActive,
        opts.isBenchmark, opts.graphicsSwitches);
    const bool farTrafficOn = isFarTrafficActive(
        opts.visualMode, act, filmTime, orbital, f.interactive.exploreActive,
        opts.isBenchmark, opts.graphicsSwitches);
    if (riverCraftOn || farTrafficOn) {
        Part activeKitPart{};
        activeKitPart.kit = act;
        const DrawConstants kitTransform = (act == 2u)
            ? taipei
            : boo::film::transform(activeKitPart, f, sceneTime, false, opts.visualMode, nullptr);
        auto emitWake = [&](const VesselPose& vPose, float waterY, float sternZ, float wakeScaleX) {
            if (s.vesselWakeParts.empty() || phase3Motion < 0.05f) return;
            const float wakeOrigin[3]{vPose.center[0], waterY, vPose.center[2]};
            float wakeBase[12]{};
            writeModelTransform(wakeBase, wakeOrigin, vPose.yaw, 0.0f, 0.0f, 1.0f);
            const float wakeScaleZ = std::lerp(0.35f, 1.0f, phase3Motion);
            const float sternLocal[12]{
                wakeScaleX, 0.0f, 0.0f, 0.0f,
                0.0f,       1.0f, 0.0f, 0.0f,
                0.0f,       0.0f, wakeScaleZ, sternZ
            };
            float wakeKit[12]{};
            boo::film::composeAffine(wakeBase, sternLocal, wakeKit);
            DrawConstants wDraw{};
            boo::film::composeAffine(kitTransform.rows, wakeKit, wDraw.rows);
            for (const auto& part : s.vesselWakeParts) {
                wDraw.first = part.sub.firstIndex;
                wDraw.mat = part.sub.material;
                wDraw.part = part.sub.part;
                append(part, wDraw, 0u, true);
            }
        };

        if (riverCraftOn && act == 0u && !s.shanghaiVesselParts.empty()) {
            const VesselPose vPose = huangpuVesselPose(sceneTime, phase3Motion);
            float localRows[12]{}, composedRows[12]{};
            writeModelTransform(localRows, vPose.center.data(), vPose.yaw, vPose.pitch, vPose.roll, 1.0f);
            boo::film::composeAffine(kitTransform.rows, localRows, composedRows);
            float minW[3]{std::numeric_limits<float>::max(), std::numeric_limits<float>::max(), std::numeric_limits<float>::max()};
            float maxW[3]{std::numeric_limits<float>::lowest(), std::numeric_limits<float>::lowest(), std::numeric_limits<float>::lowest()};
            for (unsigned corner = 0u; corner < 8u; ++corner) {
                const float lp[3]{
                    (corner & 1u) ? s.shanghaiVesselLocalBounds[3] : s.shanghaiVesselLocalBounds[0],
                    (corner & 2u) ? s.shanghaiVesselLocalBounds[4] : s.shanghaiVesselLocalBounds[1],
                    (corner & 4u) ? s.shanghaiVesselLocalBounds[5] : s.shanghaiVesselLocalBounds[2]
                };
                for (int axis = 0; axis < 3; ++axis) {
                    const float w = composedRows[axis * 4] * lp[0] + composedRows[axis * 4 + 1] * lp[1]
                                  + composedRows[axis * 4 + 2] * lp[2] + composedRows[axis * 4 + 3];
                    minW[axis] = std::min(minW[axis], w);
                    maxW[axis] = std::max(maxW[axis], w);
                }
            }
            const float aspect = float(opts.width) / float(opts.height);
            if (isWorldAabbInCameraFrustum(minW, maxW, camera, aspect)) {
                DrawConstants draw{};
                std::copy_n(composedRows, 12, draw.rows);
                for (const auto& part : s.shanghaiVesselParts) {
                    draw.first = part.sub.firstIndex;
                    draw.mat = part.sub.material;
                    draw.part = part.sub.part;
                    append(part, draw, 0u, true);
                }
                emitWake(vPose, -1.40f, -3.20f, 1.0f);
            }
        }

        if (riverCraftOn && act == 1u && !s.shenzhenPatrolParts.empty()) {
            const VesselPose pPose = shenzhenPatrolPose(filmTime, phase3Motion, f.interactive.exploreActive);
            float localRows[12]{};
            writeModelTransform(localRows, pPose.center.data(), pPose.yaw, pPose.pitch, pPose.roll, 1.0f);
            DrawConstants draw{};
            boo::film::composeAffine(kitTransform.rows, localRows, draw.rows);
            for (const auto& part : s.shenzhenPatrolParts) {
                draw.first = part.sub.firstIndex;
                draw.mat = part.sub.material;
                draw.part = part.sub.part;
                append(part, draw, 0u, true);
            }
            emitWake(pPose, -1.10f, -2.70f, 0.82f);
            uint32_t portActor = 0u, stbdActor = 0u;
            for (uint32_t b = 0u; b < kShenzhenBuoyCount; ++b) {
                const BuoyPose bPose = shenzhenBuoyPose(b, sceneTime, phase3Motion);
                const auto& tpl = bPose.starboard ? s.shenzhenStbdBuoyParts : s.shenzhenPortBuoyParts;
                if (tpl.empty()) continue;
                const uint32_t actor = bPose.starboard ? stbdActor++ : portActor++;
                float bLocal[12]{};
                writeModelTransform(bLocal, bPose.center.data(), 0.0f, bPose.pitch, bPose.roll, 1.0f);
                DrawConstants bDraw{};
                boo::film::composeAffine(kitTransform.rows, bLocal, bDraw.rows);
                for (const auto& part : tpl) {
                    bDraw.first = part.sub.firstIndex;
                    bDraw.mat = part.sub.material;
                    bDraw.part = part.sub.part;
                    append(part, bDraw, 0u, true, actor);
                }
            }
        }

        if (farTrafficOn && act == 1u && !s.trafficCapsuleParts.empty()) {
            const uint32_t step = (f.qualityPreset == QualityPresetId::Lite) ? 2u : 1u;
            std::array<std::array<float, 12>, kShenzhenTrafficCapsuleCount> capRows{};
            std::array<uint32_t, kShenzhenTrafficCapsuleCount> capActors;
            uint32_t activeCount = 0u;
            for (uint32_t i = 0u; i < kShenzhenTrafficCapsuleCount; i += step) {
                const TrafficPose tPose = shenzhenTrafficPose(i, sceneTime, phase3Motion);
                if (tPose.scale < 0.01f) continue;
                // A new lap starts with no predecessor even if both endpoints are visible.
                if (s.motionEnabled) capActors[activeCount] = uint32_t(tPose.wrapIndex) * kShenzhenTrafficCapsuleCount + i;
                float tLocal[12]{};
                writeModelTransform(tLocal, tPose.center.data(), tPose.yaw, 0.0f, 0.0f, tPose.scale);
                boo::film::composeAffine(kitTransform.rows, tLocal, capRows[activeCount++].data());
            }
            for (const auto& part : s.trafficCapsuleParts) {
                DrawConstants tDraw{};
                tDraw.first = part.sub.firstIndex;
                tDraw.mat = part.sub.material;
                tDraw.part = part.sub.part;
                for (uint32_t c = 0u; c < activeCount; ++c) {
                    std::copy_n(capRows[c].data(), 12, tDraw.rows);
                    append(part, tDraw, 0u, true, s.motionEnabled ? capActors[c] : 0u);
                }
            }
        }
    }

    const bool airspaceOn = isAirspaceCorridorsActive(
        opts.visualMode, act, filmTime, orbital, riverSample >= 0, f.interactive.exploreActive,
        opts.isBenchmark, opts.graphicsSwitches);
    const bool strobesOn = isRooftopStrobesActive(
        opts.visualMode, act, filmTime, orbital, riverSample >= 0, f.interactive.exploreActive,
        opts.isBenchmark, f.interactive.lampsOff, 0u, opts.graphicsSwitches);
    if (airspaceOn) {
        if (act == 0u || act == 2u) {
            const AirspacePose jPose = (act == 0u)
                ? shanghaiCorridorJetPose(sceneTime, phase3Motion)
                : taipeiSongshanJetPose(filmTime, phase3Motion);
            DrawConstants jDraw{};
            writeModelTransform(jDraw.rows, jPose.center.data(), jPose.yaw, jPose.pitch, jPose.roll, jPose.scale);
            for (const auto& part : s.parts) {
                if (part.kit == act && part.sub.part == kSkyPlane) {
                    jDraw.first = part.sub.firstIndex;
                    jDraw.mat = part.sub.material;
                    jDraw.part = part.sub.part;
                    append(part, jDraw, 0u, true, 10u);
                }
            }
        } else if (act == 1u && !s.airspacePodParts.empty()) {
            Part szKitPart{};
            szKitPart.kit = 1u;
            const DrawConstants szKit = boo::film::transform(szKitPart, f, sceneTime, false, opts.visualMode, nullptr);
            const uint32_t podCount = (f.qualityPreset == QualityPresetId::Lite) ? 1u : kShenzhenAirspacePodCount;
            std::array<std::array<float, 12>, kShenzhenAirspacePodCount> podRows{};
            for (uint32_t i = 0u; i < podCount; ++i) {
                const AirspacePose pPose = shenzhenAirspacePodPose(i, filmTime, phase3Motion);
                float pLocal[12]{};
                writeModelTransform(pLocal, pPose.center.data(), pPose.yaw, pPose.pitch, pPose.roll, pPose.scale);
                boo::film::composeAffine(szKit.rows, pLocal, podRows[i].data());
            }
            for (const auto& part : s.airspacePodParts) {
                DrawConstants pDraw{};
                pDraw.first = part.sub.firstIndex;
                pDraw.mat = part.sub.material;
                pDraw.part = part.sub.part;
                for (uint32_t i = 0u; i < podCount; ++i) {
                    std::copy_n(podRows[i].data(), 12, pDraw.rows);
                    append(part, pDraw, 0u, true, i);
                }
            }
        }
    }
    if (strobesOn && act < 3u && !s.rooftopStrobeParts.empty() && !s.rooftopStrobeAnchors[act].empty()) {
        Part activeKitPart{};
        activeKitPart.kit = act;
        const DrawConstants kitTransform = (act == 2u)
            ? taipei
            : boo::film::transform(activeKitPart, f, sceneTime, false, opts.visualMode, nullptr);
        const float invKitScale = (act == 2u) ? 12.5f : 1.0f;
        const float crownScale = rooftopStrobeCrownScale(sceneTime, f.reducedFlash, phase3Motion);
        const auto& anchors = s.rooftopStrobeAnchors[act];
        std::array<std::array<float, 12>, kMaxRooftopStrobesPerCity> pedRows{}, crownRows{};
        const size_t anchorCount = std::min<size_t>(anchors.size(), kMaxRooftopStrobesPerCity);
        for (size_t ai = 0u; ai < anchorCount; ++ai) {
            const auto& a = anchors[ai];
            float pLocal[12]{}, cLocal[12]{};
            writeModelTransform(pLocal, a.kitPos.data(), 0.0f, 0.0f, 0.0f, invKitScale);
            boo::film::composeAffine(kitTransform.rows, pLocal, pedRows[ai].data());
            const float crownPos[3]{
                a.kitPos[0],
                a.kitPos[1] + invKitScale * 0.38f * (1.0f - crownScale),
                a.kitPos[2]
            };
            writeModelTransform(cLocal, crownPos, 0.0f, 0.0f, 0.0f, invKitScale * crownScale);
            boo::film::composeAffine(kitTransform.rows, cLocal, crownRows[ai].data());
        }
        for (const auto& part : s.rooftopStrobeParts) {
            const bool isCrown = (part.sub.material == 16u);
            const auto& rowsArr = isCrown ? crownRows : pedRows;
            DrawConstants sDraw{};
            sDraw.first = part.sub.firstIndex;
            sDraw.mat = part.sub.material;
            sDraw.part = part.sub.part;
            for (size_t ai = 0u; ai < anchorCount; ++ai) {
                std::copy_n(rowsArr[ai].data(), 12, sDraw.rows);
                append(part, sDraw, anchors[ai].seed, true, act * kMaxRooftopStrobesPerCity + uint32_t(ai));
            }
        }
    }

    // Kettle / workout flock appended after base instances (from src/render/trilogy_renderer.cpp:3564-3678)
    if (!kettleBirds.empty()) {
        const auto& flockTemplates = s.birdTemplates[birdFrame.flockSpecies == 0u ? 0 : 1];
        const uint32_t flockParts = static_cast<uint32_t>(flockTemplates.size());
        const uint32_t flockBirds = static_cast<uint32_t>(kettleBirds.size());
        if (flockParts > 0u && flockParts <= kMaxBirdParts) {
            const auto firstPart = (birdFrame.flockSpecies == 0u) ? kKiteBody : kEgretBody;
            const size_t appended = s.frameInstances.size();
            s.frameInstances.resize(appended + size_t(flockBirds) * flockParts);
            if (s.motionEnabled) s.motionKeys.resize(s.frameInstances.size());
            for (uint32_t p = 0; p < flockParts; ++p) {
                const auto& part = flockTemplates[p];
                const uint32_t joint = std::min<uint32_t>(part.sub.part - firstPart, 4u);
                DrawConstants draw{};
                draw.mat = part.sub.material;
                draw.part = part.sub.part;
                for (uint32_t b = 0; b < flockBirds; ++b) {
                    auto rows = kettleBirds[b]->transforms[joint];
                    std::copy(rows.begin(), rows.end(), draw.rows);
                    InstanceData data{};
                    if (!fillInstanceData(draw, part.meshId, 0u, data)) {
                        rows = {
                            1e-3f, 0.f, 0.f, birdFrame.kettleFallbackCenter[0],
                            0.f, 1e-3f, 0.f, birdFrame.kettleFallbackCenter[1],
                            0.f, 0.f, 1e-3f, birdFrame.kettleFallbackCenter[2]
                        };
                        std::copy(rows.begin(), rows.end(), draw.rows);
                        fillInstanceData(draw, part.meshId, 0u, data);
                    }
                    const size_t row = appended + size_t(p) * flockBirds + b;
                    s.frameInstances[row] = data;
                    // Kettle and authored city birds share templates.
                    if (s.motionEnabled) s.motionKeys[row] = (uint64_t(part.meshId) << 32u) | 0x80000000u | kettleBirds[b]->index;
                }
                if (!isGlassMaterial(part.sub.material) || include_glass) {
                    s.batches.push_back(BooFilmDrawBatch{
                        static_cast<uint32_t>(appended + size_t(p) * flockBirds),
                        flockBirds,
                        part.sub.indexCount,
                        part.meshId,
                        isCutoutMaterial(part.sub.material),
                        false,
                        false,
                        false
                    });
                }
            }
        }
    }

    SceneConstants sc = buildSceneConstants(f, camera, opts);
    if (!orbital) {
        sc.courierLamp = courierLamp;
    }
    std::memcpy(&out_frame->scene_constants, &sc, sizeof(BooFilmSceneConstants));
    std::copy_n(districtKit, 4, out_frame->draw_constants.taipei_kit);
    out_frame->draw_constants.instance_base = 0u;
    out_frame->film_time = filmTime;
    out_frame->film_sample = f.samplePosition;
    out_frame->reveal_open01 = camera.revealOpen01;
    out_frame->deterministic_seed = static_cast<uint32_t>(f.randomSeed);
    out_frame->is_orbital = orbital;
    out_frame->instances = s.frameInstances.data();
    out_frame->instance_count = static_cast<uint32_t>(s.frameInstances.size());
    out_frame->instance_stride = static_cast<uint32_t>(sizeof(InstanceData));
    if (s.motionEnabled) {
        if (s.motionKeys.size() != s.frameInstances.size()) return false;
        // Keep the original editorial cut token, including inserts (trilogy_renderer.cpp).
        out_frame->motion_shot = (act << 8u) | (camera.shotIndex << 4u) | (uint32_t(camera.insert) << 16u) |
            (orbital ? 1u : 0u) | (riverSample >= 0 ? 2u : 0u) | (isCrownOrbitWindow(opts.visualMode, filmTime) ? 4u : 0u);
        out_frame->motion_keys = s.motionKeys.data();
    }
    out_frame->batches = s.batches.data();
    out_frame->batch_count = static_cast<uint32_t>(s.batches.size());
    out_frame->glass_batches = s.glassBatches.data();
    out_frame->glass_batch_count = static_cast<uint32_t>(s.glassBatches.size());
    if (!s.primaryGlass.empty()) {
        s.primaryBatches.resize(s.batches.size() + s.primaryGlass.size());
        std::merge(s.batches.begin(), s.batches.end(), s.primaryGlass.begin(), s.primaryGlass.end(),
                   s.primaryBatches.begin(), [](const auto& a, const auto& b) { return a.first < b.first; });
        out_frame->primary_batches = s.primaryBatches.data();
        out_frame->primary_batch_count = static_cast<uint32_t>(s.primaryBatches.size());
    }
    out_frame->ray_only_row_count = static_cast<uint32_t>(s.rayOnlyRows.size());
    out_frame->ray_only_rows = s.rayOnlyRows.data();
    out_frame->ray_only_placements = s.rayOnlyPlacements.data();
    out_frame->city_placement_count = s.citySelection.placements;
    out_frame->city_visible_placement_count = s.citySelection.visible;
    out_frame->city_ray_only_placement_count = s.citySelection.rayOnly;

    // Populate bloom downsample/upsample & composite constants (src/render/m1_taipei_slice.cpp:3919-4020, 4553-4564)
    const FilmPostChainConstants post = buildFilmPostChainConstants(f, camera, opts.width, opts.height, opts);
    out_frame->bloom_count = post.bloomCount;
    for (size_t m = 0; m < kNumBloomMips; ++m) {
        out_frame->bloom_widths[m]  = post.bloomWidths[m];
        out_frame->bloom_heights[m] = post.bloomHeights[m];
        std::memcpy(&out_frame->bloom_down_constants[m], &post.bloomDown[m], sizeof(BooFilmPostConstants));
        std::memcpy(&out_frame->bloom_up_constants[m],   &post.bloomUp[m],   sizeof(BooFilmPostConstants));
    }
    out_frame->halo_a_mip = post.haloAMip;
    out_frame->halo_b_mip = post.haloBMip;
    std::memcpy(&out_frame->composite_constants, &post.composite, sizeof(BooFilmPostConstants));

    // Populate SIREN64 tensor inputs & live particle simulation/draw constants (live_accelerators.cpp:2301-2308; m1_taipei_slice.cpp:3829-3917, 4388-4489)
    const FilmLiveParticlesFrame liveParticles = buildFilmLiveParticlesFrame(f, camera, opts.width, opts.height, opts);
    std::copy_n(liveParticles.sirenParams.data(), 4, out_frame->siren_params);
    std::memcpy(&out_frame->particle_scene_constants, &liveParticles.scene, sizeof(BooFilmM1SceneConstants));
    std::memcpy(&out_frame->rotor_wash_constants, &liveParticles.rotorWash, sizeof(BooFilmRotorWashConstants));
    out_frame->particle_dispatch_count = liveParticles.dispatchCount;
    out_frame->particle_draw_instances = liveParticles.drawInstances;
    out_frame->particle_draw_active = liveParticles.drawActive;
    return true;
}
