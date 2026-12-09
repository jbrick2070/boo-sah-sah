#include "boo/baked_cloth.hpp"
#include "boo/canopy_cloth.hpp"
#include "boo/wind_banner.hpp"

#include <algorithm>
#include <cmath>
#include <limits>
#include <utility>

namespace boo {
namespace {
constexpr BakedClothLayout bannerLayout{kBannerCloth, 1, kBannerClothMaterial, kBannerGridU, kBannerGridV,
    [](int, float u, float v) { return bannerRestPoint(u, v); }};
constexpr BakedClothLayout canopyLayout{kCanopyFirstPart, kCanopyRibbons, kCanopyMaterial, kCanopyGridU, kCanopyGridV,
    [](int ribbon, float u, float v) { return canopyRibbonPoint(ribbon, u, v * 2.f - 1.f); }};

// Rotates v by the shortest rotation taking unit vector a onto unit vector b.
void rotateBetween(const float a[3], const float b[3], float* v) {
    const float c[3] = {a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]};
    const float d = a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
    if (d < -0.999f) return; // a half turn has no unique axis; cloth never folds that far between nodes
    const float k = 1.f / (1.f + d);
    const float vc[3] = {c[1] * v[2] - c[2] * v[1], c[2] * v[0] - c[0] * v[2], c[0] * v[1] - c[1] * v[0]};
    const float cvc[3] = {c[1] * vc[2] - c[2] * vc[1], c[2] * vc[0] - c[0] * vc[2], c[0] * vc[1] - c[1] * vc[0]};
    for (int axis = 0; axis < 3; ++axis) v[axis] += vc[axis] + k * cvc[axis];
}
} // namespace

const BakedClothLayout& bannerClothLayout() noexcept { return bannerLayout; }
const BakedClothLayout& canopyClothLayout() noexcept { return canopyLayout; }

BakedClothSample bannerClothSample(const BakedPhysics& physics, float time, float motion) {
    const auto* track = physics.findGrid(bannerTrackFor(motion));
    return {track && track->nodes == kBannerGridNodes ? track : nullptr, time, 1.f};
}

BakedClothSample canopyClothSample(const BakedPhysics& physics, float time, float motion, bool tensorSolo) {
    const float sampleTime = canopyBakeTime(time, tensorSolo);
    const BakedGridTrack* track = nullptr;
    for (const auto& span : kCanopySpans)
        if (const auto* grid = physics.findGrid(span.track); grid && grid->nodes == kCanopyTrackNodes &&
            sampleTime >= grid->firstTime - 0.5f && sampleTime <= grid->lastTime() + 0.5f)
            track = grid;
    return {track, sampleTime, motion};
}

bool BakedClothPose::prepare(const BakedClothLayout& layout, std::span<const BmeshVertex> vertices,
                            std::span<const BmeshSubmesh> submeshes, std::string& error) {
    auto fail = [&](std::string reason) { error = std::move(reason); return false; };
    if (!layout.restPoint || !layout.ribbons || layout.gridU < 2 || layout.gridV < 2 ||
        layout.ribbons > unsigned(std::numeric_limits<int>::max() / layout.gridU / layout.gridV))
        return fail("invalid cloth grid");
    const int nodesPerRibbon = layout.gridNodes();
    std::vector<bool> seen(layout.ribbons);
    uint32_t lo = UINT32_MAX, hi = 0;
    for (const auto& sub : submeshes) {
        if (sub.part < layout.firstPart || sub.part - layout.firstPart >= layout.ribbons ||
            sub.material != layout.material || !sub.vertexCount ||
            uint64_t(sub.firstVertex) + sub.vertexCount > std::min<size_t>(vertices.size(), UINT32_MAX))
            return fail("invalid cloth submesh span");
        seen[sub.part - layout.firstPart] = true;
        lo = std::min(lo, sub.firstVertex);
        hi = std::max(hi, sub.firstVertex + sub.vertexCount);
    }
    if (std::find(seen.begin(), seen.end(), false) != seen.end())
        return fail("cloth mesh is missing a ribbon");

    BakedClothPose next;
    next.layout_ = layout;
    next.firstVertex_ = lo;
    next.rest_.assign(vertices.begin() + lo, vertices.begin() + hi);
    // Average both sides of the sheet at each stored grid coordinate.
    std::vector<double> sums(size_t(layout.trackNodes()) * 3u, 0.0);
    std::vector<uint32_t> nodeHits(size_t(layout.trackNodes()), 0u);
    for (const auto& sub : submeshes) {
        const uint32_t ribbon = sub.part - layout.firstPart;
        for (uint32_t v = sub.firstVertex; v < sub.firstVertex + sub.vertexCount; ++v) {
            const auto& vertex = vertices[v];
            if (!std::isfinite(vertex.uvThicknessRoughness[0]) || !std::isfinite(vertex.uvThicknessRoughness[1]))
                return fail("invalid cloth texture coordinates");
            const float gu = std::clamp(vertex.uvThicknessRoughness[0], 0.f, 1.f) * float(layout.gridU - 1);
            const float gv = std::clamp(vertex.uvThicknessRoughness[1], 0.f, 1.f) * float(layout.gridV - 1);
            next.moving_.push_back({v - lo, ribbon, gu, gv});
            const float ru = std::round(gu), rv = std::round(gv);
            if (std::fabs(gu - ru) < 0.02f && std::fabs(gv - rv) < 0.02f) {
                const size_t node = size_t(ribbon) * nodesPerRibbon + size_t(ru) * layout.gridV + size_t(rv);
                for (int axis = 0; axis < 3; ++axis) {
                    if (!std::isfinite(vertex.positionMaterial[axis]))
                        return fail("invalid cloth position");
                    sums[node * 3 + axis] += vertex.positionMaterial[axis];
                }
                ++nodeHits[node];
            }
        }
    }
    if (std::find(nodeHits.begin(), nodeHits.end(), 0u) != nodeHits.end()) return fail("texture coordinates do not cover the cloth grid");
    next.restNodes_.resize(sums.size());
    for (size_t n = 0; n < nodeHits.size(); ++n)
        for (int axis = 0; axis < 3; ++axis) next.restNodes_[n * 3 + axis] = float(sums[n * 3 + axis] / nodeHits[n]);
    // The bake's grid is laid out with the shared rest formula. Check the mesh agrees with it and in
    // which sense its texture coordinates run.
    double best = 1e30; int bestFlip = 0;
    for (int flip = 0; flip < 4; ++flip) {
        double squaredError = 0.0;
        for (int r = 0; r < int(layout.ribbons); ++r)
            for (int i = 0; i < layout.gridU; ++i)
                for (int j = 0; j < layout.gridV; ++j) {
                    const int mi = (flip & 1) ? layout.gridU - 1 - i : i, mj = (flip & 2) ? layout.gridV - 1 - j : j;
                    const auto f = layout.restPoint(r, float(i) / float(layout.gridU - 1), float(j) / float(layout.gridV - 1));
                    const float* m = &next.restNodes_[(size_t(r) * nodesPerRibbon + size_t(mi) * layout.gridV + size_t(mj)) * 3];
                    for (int axis = 0; axis < 3; ++axis)
                        squaredError += double(m[axis] - f[size_t(axis)]) * double(m[axis] - f[size_t(axis)]);
                }
        if (squaredError < best) { best = squaredError; bestFlip = flip; }
    }
    next.restRms_ = std::sqrt(best / double(layout.trackNodes()));
    if (next.restRms_ > 0.05) return fail("mesh does not match the cloth grid (" + std::to_string(next.restRms_) + " m)");
    if (bestFlip) {
        for (auto& m : next.moving_) {
            if (bestFlip & 1) m.gu = float(layout.gridU - 1) - m.gu;
            if (bestFlip & 2) m.gv = float(layout.gridV - 1) - m.gv;
        }
        std::vector<float> nodes(next.restNodes_.size());
        for (int r = 0; r < int(layout.ribbons); ++r)
            for (int i = 0; i < layout.gridU; ++i)
                for (int j = 0; j < layout.gridV; ++j) {
                    const int mi = (bestFlip & 1) ? layout.gridU - 1 - i : i, mj = (bestFlip & 2) ? layout.gridV - 1 - j : j;
                    std::copy_n(&next.restNodes_[(size_t(r) * nodesPerRibbon + size_t(mi) * layout.gridV + size_t(mj)) * 3], 3,
                                &nodes[(size_t(r) * nodesPerRibbon + size_t(i) * layout.gridV + size_t(j)) * 3]);
                }
        next.restNodes_ = std::move(nodes);
    }
    next.current_ = next.rest_;
    next.offsets_.resize(next.restNodes_.size());
    next.deformedNodes_.resize(next.restNodes_.size());
    next.restNormals_.resize(next.restNodes_.size());
    next.deformedNormals_.resize(next.restNodes_.size());
    next.gridNormals(next.restNodes_, next.restNormals_);
    *this = std::move(next);
    error.clear();
    return true;
}

void BakedClothPose::gridNormals(const std::vector<float>& nodes, std::vector<float>& normals) const noexcept {
    const int perRibbon = layout_.gridNodes();
    for (int r = 0; r < int(layout_.ribbons); ++r)
        for (int i = 0; i < layout_.gridU; ++i)
            for (int j = 0; j < layout_.gridV; ++j) {
                auto at = [&](int a, int b) {
                    return &nodes[(size_t(r) * perRibbon + size_t(std::clamp(a, 0, layout_.gridU - 1)) * layout_.gridV + size_t(std::clamp(b, 0, layout_.gridV - 1))) * 3];
                };
                const float* a = at(i + 1, j); const float* b = at(i - 1, j); const float* cc = at(i, j + 1); const float* e = at(i, j - 1);
                const float du[3] = {a[0] - b[0], a[1] - b[1], a[2] - b[2]}, dv[3] = {cc[0] - e[0], cc[1] - e[1], cc[2] - e[2]};
                float n[3] = {du[1] * dv[2] - du[2] * dv[1], du[2] * dv[0] - du[0] * dv[2], du[0] * dv[1] - du[1] * dv[0]};
                const float len = std::sqrt(n[0] * n[0] + n[1] * n[1] + n[2] * n[2]);
                float* out = &normals[(size_t(r) * perRibbon + size_t(i) * layout_.gridV + size_t(j)) * 3];
                for (int axis = 0; axis < 3; ++axis) out[axis] = len > 1e-9f ? n[axis] / len : 0.f;
            }
}

bool BakedClothPose::sample(BakedClothSample input) noexcept {
    if (current_.empty() || !std::isfinite(input.time) || !std::isfinite(input.scale) ||
        (input.track && input.track->nodes != uint32_t(layout_.trackNodes())))
        return false;
    const auto* track = input.track;
    if (track) track->sample(input.time, offsets_.data());
    else std::fill(offsets_.begin(), offsets_.end(), 0.f);
    keyRate_ = track ? track->keyRate : 0.f;
    widestOffset_ = 0.f;
    for (size_t n = 0; n < offsets_.size(); n += 3) {
        for (int axis = 0; axis < 3; ++axis) offsets_[n + axis] *= input.scale;
        widestOffset_ = std::max(widestOffset_, std::sqrt(offsets_[n] * offsets_[n] + offsets_[n + 1] * offsets_[n + 1] + offsets_[n + 2] * offsets_[n + 2]));
    }
    for (size_t n = 0; n < offsets_.size(); ++n) deformedNodes_[n] = restNodes_[n] + offsets_[n];
    gridNormals(deformedNodes_, deformedNormals_);
    const int perRibbon = layout_.gridNodes();
    for (const auto& m : moving_) {
        const int i0 = std::min(int(m.gu), layout_.gridU - 2), j0 = std::min(int(m.gv), layout_.gridV - 2);
        const float fu = m.gu - float(i0), fv = m.gv - float(j0);
        const size_t base = size_t(m.ribbon) * perRibbon;
        const size_t n00 = (base + size_t(i0) * layout_.gridV + size_t(j0)) * 3, n10 = n00 + size_t(layout_.gridV) * 3, n01 = n00 + 3, n11 = n10 + 3;
        const float w00 = (1.f - fu) * (1.f - fv), w10 = fu * (1.f - fv), w01 = (1.f - fu) * fv, w11 = fu * fv;
        float d[3], nr[3], nd[3];
        for (int axis = 0; axis < 3; ++axis) {
            d[axis] = w00 * offsets_[n00 + axis] + w10 * offsets_[n10 + axis] + w01 * offsets_[n01 + axis] + w11 * offsets_[n11 + axis];
            nr[axis] = w00 * restNormals_[n00 + axis] + w10 * restNormals_[n10 + axis] + w01 * restNormals_[n01 + axis] + w11 * restNormals_[n11 + axis];
            nd[axis] = w00 * deformedNormals_[n00 + axis] + w10 * deformedNormals_[n10 + axis] + w01 * deformedNormals_[n01 + axis] + w11 * deformedNormals_[n11 + axis];
        }
        const float lr = std::sqrt(nr[0] * nr[0] + nr[1] * nr[1] + nr[2] * nr[2]), ld = std::sqrt(nd[0] * nd[0] + nd[1] * nd[1] + nd[2] * nd[2]);
        const BmeshVertex& rest = rest_[m.local];
        BmeshVertex& out = current_[m.local];
        out = rest;
        for (int axis = 0; axis < 3; ++axis) out.positionMaterial[axis] = rest.positionMaterial[axis] + d[axis];
        if (lr > 1e-6f && ld > 1e-6f) {
            for (int axis = 0; axis < 3; ++axis) { nr[axis] /= lr; nd[axis] /= ld; }
            rotateBetween(nr, nd, out.normalPart);
            rotateBetween(nr, nd, out.tangentSign);
        }
    }
    return true;
}

} // namespace boo
