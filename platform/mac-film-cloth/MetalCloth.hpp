#pragma once

#import <Metal/Metal.h>
#include "boo/baked_cloth.hpp"
#include <cstring>

namespace macfilm::cloth {

// Share the deformed vertex buffer across the passes that consume one frame.
// A new immutable Metal buffer keeps earlier command buffers valid.
class Surface {
    boo::BakedPhysics physics_;
    boo::BakedClothPose pose_;
    std::vector<uint32_t> first_;
    struct Range { uint32_t first, count; };
    std::vector<Range> ranges_;
    size_t vertexCount_ = 0;
    id<MTLBuffer> indices_, firstIndices_;
    bool banner_ = false;

public:
    bool prepare(id<MTLDevice> device, const boo::Bmesh& mesh, const std::filesystem::path& bake, bool banner) {
        const auto& layout = banner ? boo::bannerClothLayout() : boo::canopyClothLayout();
        if (!boo::loadBakedPhysics(bake, physics_)) return false;
        std::vector<boo::BmeshSubmesh> parts;
        for (const auto& part : mesh.submeshes)
            if (part.part >= layout.firstPart && part.part - layout.firstPart < layout.ribbons &&
                part.material == layout.material)
                parts.push_back(part);
        std::string error;
        if (!pose_.prepare(layout, mesh.vertices, parts, error)) return false;
        first_.assign(mesh.submeshes.size(), UINT32_MAX);
        std::vector<uint32_t> indices;
        const auto firstVertex = pose_.firstVertex();
        for (size_t i = 0; i < mesh.submeshes.size(); ++i) {
            const auto& part = mesh.submeshes[i];
            if (part.part < layout.firstPart || part.part - layout.firstPart >= layout.ribbons ||
                part.material != layout.material)
                continue;
            if (size_t(part.firstIndex) + part.indexCount > mesh.indices.size()) return false;
            first_[i] = uint32_t(indices.size());
            for (uint32_t j = 0; j < part.indexCount; ++j) {
                const auto vertex = mesh.indices[part.firstIndex + j];
                if (vertex < part.firstVertex || vertex - part.firstVertex >= part.vertexCount) return false;
                indices.push_back(uint32_t(vertexCount_) + vertex - part.firstVertex);
            }
            ranges_.push_back({part.firstVertex - firstVertex, part.vertexCount});
            vertexCount_ += part.vertexCount;
        }
        if (indices.empty()) return false;
        indices_ = [device newBufferWithBytes:indices.data() length:indices.size() * sizeof(uint32_t)
                                     options:MTLResourceStorageModeShared];
        firstIndices_ = [device newBufferWithBytes:first_.data() length:first_.size() * sizeof(uint32_t)
                                          options:MTLResourceStorageModeShared];
        banner_ = banner;
        return indices_ && firstIndices_;
    }

    id<MTLBuffer> sample(id<MTLDevice> device, float time, float motion) {
        if (!indices_ || !firstIndices_) return nil;
        const auto input = banner_ ? boo::bannerClothSample(physics_, time, motion)
                                   : boo::canopyClothSample(physics_, time, motion, false);
        if (!input.track || !pose_.sample(input)) return nil;
        const auto buffer = [device newBufferWithLength:vertexCount_ * sizeof(boo::BmeshVertex)
                                               options:MTLResourceStorageModeShared];
        if (!buffer) return nil;
        const auto vertices = pose_.vertices();
        auto* destination = static_cast<boo::BmeshVertex*>(buffer.contents);
        for (const auto range : ranges_) {
            std::memcpy(destination, vertices.data() + range.first, size_t(range.count) * sizeof(*destination));
            destination += range.count;
        }
        return buffer;
    }

    id<MTLBuffer> indices() const noexcept { return indices_; }
    id<MTLBuffer> firstIndices() const noexcept { return firstIndices_; }
    uint32_t firstIndex(size_t submesh) const noexcept {
        return submesh < first_.size() ? first_[submesh] : UINT32_MAX;
    }
};

} // namespace macfilm::cloth
