#include "RayAtlas.hpp"
#include "../mac-film-original-city/CityPacking.hpp"
#include <stdexcept>
#include <cstring>
#include <limits>
#include <mutex>
namespace macfilm::rays {
using namespace boo;
using namespace macfilm::originalcity;
namespace {
void require(bool ok, const char *msg) {
    if (!ok)
        throw std::runtime_error(msg ? msg : "Metal build failed");
}
uint32_t rayMask(uint32_t m) {
    switch (m) {
    case 3:
    case 4:
    case 18:
    case 21:
    case 35:
    case 40:
        return 2;
    default:
        return 1;
    }
}
bool alpha(uint32_t m) { return m == 29 || m == 36; }
void complete(id<MTLCommandBuffer> cb) {
    [cb commit];
    [cb waitUntilCompleted];
    require(cb.status == MTLCommandBufferStatusCompleted, cb.error.localizedDescription.UTF8String);
}
struct Range {
    uint32_t first, count, material;
};
} // namespace
void Snapshot::declareResidency(id<MTLComputeCommandEncoder> e) const {
    for (id<MTLAccelerationStructure> b in referenced)
        [e useResource:b usage:MTLResourceUsageRead];
}
void Snapshot::declareResidency(id<MTLRenderCommandEncoder> e) const {
    for (id<MTLAccelerationStructure> b in referenced)
        [e useResource:b usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
}
struct Atlas::Impl {
    std::shared_ptr<const scene::Catalog> catalog;
    std::shared_ptr<const GeneratedGeometry> provider;
    std::shared_ptr<std::mutex> evaluator=std::make_shared<std::mutex>(); // serialize provider access
    bool readOnly=false;
    id<MTLDevice> device;
    id<MTLCommandQueue> queue;
    id<MTLBuffer> vertices, indices, first;
    std::vector<Range> ranges;
    std::vector<uint32_t> authored, city, generated;
    std::vector<id<MTLAccelerationStructure>> cache;
    void initialize() {
        require(device.supportsRaytracing && catalog, "Missing ray-tracing device or catalog");
        queue = [device newCommandQueue];
        require(queue, "Metal queue allocation failed");
        size_t nv = 0, ni = 0, ng = 0;
        auto count = [&](const Bmesh &m) {
            nv += m.vertices.size();
            ni += m.indices.size();
            ng += m.submeshes.size();
        };
        for (auto &m : catalog->meshes())
            count(m.data);
        for (auto &m : catalog->cityModules().modules)
            count(m);
        if (provider)
            for (auto &m : provider->meshes())
                count(m.data);
        require(nv && ni && ng && nv <= UINT32_MAX && ni <= UINT32_MAX && ng <= UINT32_MAX,
                "Geometry exceeds shader index range");
        vertices = [device newBufferWithLength:nv * sizeof(BmeshVertex)
                                       options:MTLResourceStorageModeShared];
        indices = [device newBufferWithLength:ni * 4 options:MTLResourceStorageModeShared];
        first = [device newBufferWithLength:ng * 4 options:MTLResourceStorageModeShared];
        require(vertices && indices && first, "Atlas allocation failed");
        uint32_t vb = 0, ib = 0;
        auto copy = [&](const Bmesh &m, std::vector<uint32_t> &base) {
            base.push_back(uint32_t(ranges.size()));
            if (!m.vertices.empty())
                memcpy(static_cast<BmeshVertex *>(vertices.contents) + vb, m.vertices.data(),
                       m.vertices.size() * sizeof(BmeshVertex));
            auto dst = static_cast<uint32_t *>(indices.contents) + ib;
            for (auto i : m.indices) {
                require(i < m.vertices.size(), "Invalid source vertex index");
                *dst++ = i + vb;
            }
            for (auto &s : m.submeshes) {
                require(s.indexCount && s.indexCount % 3 == 0 &&
                            uint64_t(s.firstIndex) + s.indexCount <= m.indices.size(),
                        "Invalid source triangle range");
                static_cast<uint32_t *>(first.contents)[ranges.size()] = ib + s.firstIndex;
                ranges.push_back({ib + s.firstIndex, s.indexCount, s.material});
            }
            vb += uint32_t(m.vertices.size());
            ib += uint32_t(m.indices.size());
        };
        for (auto &m : catalog->meshes())
            copy(m.data, authored);
        for (auto &m : catalog->cityModules().modules)
            copy(m, city);
        if (provider)
            for (auto &m : provider->meshes())
                copy(m.data, generated);
        cache.resize(ng);
    }
    void buildMissing(const std::vector<uint32_t> &used, Snapshot &snap) {
        // Distinct scratch resources per concurrent build; bound temporary allocations by batch.
        for (size_t start = 0; start < used.size();) {
            @autoreleasepool {
                struct Build {
                    uint32_t g;
                    id<MTLAccelerationStructure> as;
                    MTLAccelerationStructureDescriptor *descriptor;
                    id<MTLBuffer> scratch;
                };
                size_t scratch = 0;
                std::vector<Build> pending;
                while (start < used.size() && pending.size() < 12 && scratch < 16 * 1024 * 1024) {
                    auto g = used[start++];
                    if (cache[g])
                        continue;
                    auto r = ranges[g];
                    auto geo = [MTLAccelerationStructureTriangleGeometryDescriptor descriptor];
                    geo.vertexBuffer = vertices;
                    geo.vertexStride = sizeof(BmeshVertex);
                    geo.vertexFormat = MTLAttributeFormatFloat3;
                    geo.indexBuffer = indices;
                    geo.indexBufferOffset = size_t(r.first) * 4;
                    geo.indexType = MTLIndexTypeUInt32;
                    geo.triangleCount = r.count / 3;
                    geo.opaque = !alpha(r.material);
                    auto desc = [MTLPrimitiveAccelerationStructureDescriptor descriptor];
                    desc.geometryDescriptors = @[ geo ];
                    auto size = [device accelerationStructureSizesWithDescriptor:desc];
                    auto as = [device newAccelerationStructureWithSize:size.accelerationStructureSize];
                    auto tmp =
                        [device newBufferWithLength:std::max<NSUInteger>(1, size.buildScratchBufferSize)
                                            options:MTLResourceStorageModePrivate];
                    require(as && tmp, "BLAS or scratch allocation failed");
                    scratch += tmp.length;
                    pending.push_back({g, as, desc, tmp});
                }
                if (!pending.empty()) {
                    auto cb = [queue commandBuffer];
                    auto enc = [cb accelerationStructureCommandEncoder];
                    require(cb && enc, "Cannot open BLAS encoder");
                    for (auto &b : pending)
                        [enc buildAccelerationStructure:b.as
                                             descriptor:b.descriptor
                                          scratchBuffer:b.scratch
                                    scratchBufferOffset:0];
                    [enc endEncoding];
                    complete(cb);
                    for (auto &b : pending)
                        cache[b.g] = b.as;
                    snap.newlyBuilt += uint32_t(pending.size());
                }
            }
        }
    }
    std::shared_ptr<const Snapshot> frame(const scene::Evaluation &e,
                                          const std::vector<scene::Packet> &extra, id<MTLCommandBuffer> current=nil,size_t budget=0) {
        require(bool(current)==readOnly,"Immutable atlas operation mismatch");
        require(!e.unresolvedTransforms, "Unresolved source transforms");
        require(!e.orbital && (!e.packets.empty() || !e.cityPackets.empty() || !extra.empty()),
                "Empty or orbital ray scene");
        auto result = std::make_shared<Snapshot>();
        auto n = e.packets.size() + e.cityPackets.size() + extra.size();
        constexpr auto dataStride=sizeof(InstanceData)+sizeof(MTLAccelerationStructureUserIDInstanceDescriptor);
        if (current) require(n<=budget/dataStride,"Current ray instance buffer budget exceeded");
        require(n <= 0xffffff, "Too many ray instances");
        std::vector<InstanceData> packed;
        std::vector<MTLAccelerationStructureUserIDInstanceDescriptor> desc;
        std::vector<uint32_t> used, local(ranges.size(), UINT32_MAX);
        packed.reserve(n);
        desc.reserve(n);
        result->origins.reserve(n);
        auto add = [&](Origin origin, const BmeshSubmesh &sub, uint32_t g, uint32_t start,
                       uint32_t count, uint32_t material, bool cutout, uint32_t part, uint32_t seed,
                       const std::array<float, 12> &world) {
            require(sub.firstIndex == start && sub.indexCount == count && material == sub.material &&
                        cutout == alpha(material),
                    "Packet geometry or alpha metadata mismatch");
            require(std::all_of(world.begin(), world.end(), [](float v) { return std::isfinite(v); }),
                    "Nonfinite ray transform");
            DrawConstants dc{};
            std::copy(world.begin(), world.end(), dc.rows);
            dc.part = part;
            dc.mat = material;
            InstanceData inst{};
            require(fillInstanceData(dc, g, seed, inst) &&
                        std::all_of(inst.worldToObject, inst.worldToObject + 12,
                                    [](float v) { return std::isfinite(v); }),
                    "Invalid ray transform inverse");
            if (local[g] == UINT32_MAX) {
                local[g] = uint32_t(used.size());
                used.push_back(g);
            }
            MTLAccelerationStructureUserIDInstanceDescriptor d{};
            d.userID = uint32_t(packed.size());
            d.accelerationStructureIndex = local[g];
            d.options = MTLAccelerationStructureInstanceOptionDisableTriangleCulling;
            d.mask = origin.mask = rayMask(material);
            for (int row = 0; row < 3; row++)
                for (int col = 0; col < 4; col++)
                    d.transformationMatrix.columns[col].elements[row] = world[row * 4 + col];
            desc.push_back(d);
            packed.push_back(inst);
            result->origins.push_back(origin);
            result->glass += (origin.mask == 2);
            result->cutouts += cutout;
            result->rayOnly += origin.rayOnly;
        };
        uint32_t priorGeometry = UINT32_MAX;
        for (auto &p : e.packets) {
            require(p.world.has_value() && p.transformIssue == scene::TransformIssue::None,
                    "Missing authored world transform");
            auto &m = catalog->meshes().at(p.mesh);
            auto &sub = m.data.submeshes.at(p.submesh);
            require(m.kit == p.kit && sub.part == p.part, "Authored packet identity mismatch");
            add({false, false, p.mesh, p.submesh, p.actor, 0}, sub, authored[p.mesh] + p.submesh,
                p.firstIndex, p.indexCount, p.material, p.cutout, p.part, 0, *p.world);
            const uint32_t geometry = authored[p.mesh] + p.submesh;
            if (rayMask(p.material) == 1 && !p.cutout && !p.glassCandidate) {
                auto id = uint32_t(packed.size() - 1);
                auto &draws = result->authoredOpaque;
                if (!draws.empty() && priorGeometry == geometry &&
                    draws.back().firstInstance + draws.back().instanceCount == id)
                    ++draws.back().instanceCount;
                else
                    draws.push_back({id, 1, sub.indexCount});
                priorGeometry = geometry;
            } else
                priorGeometry = UINT32_MAX;
        }
        priorGeometry = UINT32_MAX;
        auto &layout = catalog->cityModules();
        for (auto &p : e.cityPackets) {
            auto &m = layout.modules.at(p.module);
            auto &sub = m.submeshes.at(p.submesh);
            auto &place = layout.placements.at(p.placement);
            require(place.seed == p.seed && place.kit == p.kit &&
                        std::find(place.modules.begin(), place.modules.end(), p.module) !=
                            place.modules.end() &&
                        sub.part == p.sourcePart &&
                        p.shaderPart ==
                            ((sub.part & 65535u) | (p.module != place.modules[2] ? 1u << 24 : 0u)),
                    "City packet identity mismatch");
            add({true, p.rayOnly, p.module, p.submesh, p.placement, 0}, sub, city[p.module] + p.submesh,
                p.firstIndex, p.indexCount, p.material, p.cutout, p.shaderPart, p.seed, p.world);
            if (!p.rayOnly && !p.cutout && !p.glassCandidate) ++result->cityRasterPackets;
            const uint32_t geometry = city[p.module] + p.submesh;
            if (!p.rayOnly && rayMask(p.material) == 1 && !p.cutout && !p.glassCandidate) {
                auto id = uint32_t(packed.size() - 1);
                auto &draws = result->cityOpaque;
                if (!draws.empty() && priorGeometry == geometry &&
                    draws.back().firstInstance + draws.back().instanceCount == id)
                    ++draws.back().instanceCount;
                else
                    draws.push_back({id, 1, sub.indexCount});
                priorGeometry = geometry;
            } else priorGeometry = UINT32_MAX;
        }
        for (const auto &p : extra) {
            require(provider && p.world && p.transformIssue == scene::TransformIssue::None,
                    "Missing generated mesh source or transform");
            auto &m = provider->meshes().at(p.mesh);
            auto &sub = m.data.submeshes.at(p.submesh);
            require(m.kit == p.kit && sub.part == p.part, "Generated packet identity mismatch");
            add({false, false, p.mesh, p.submesh, p.actor, 0, true}, sub, generated[p.mesh] + p.submesh,
                p.firstIndex, p.indexCount, p.material, p.cutout, p.part, 0, *p.world);
        }
        if (current) {
            for(auto g:used) require(bool(cache[g]),"Current ray scene needs unbuilt triangles");
        } else buildMissing(used, *result);
        auto list = [NSMutableArray new];
        for (auto g : used) {
            [list addObject:cache[g]];
            result->blasBytes += cache[g].size;
        }
        auto ib = [device newBufferWithBytes:desc.data()
                                      length:desc.size() * sizeof(desc[0])
                                     options:MTLResourceStorageModeShared];
        result->sceneInstances = [device newBufferWithBytes:packed.data()
                                                     length:packed.size() * sizeof(packed[0])
                                                    options:MTLResourceStorageModeShared];
        require(ib && result->sceneInstances, "Ray instance buffer allocation failed");
        auto t = [MTLInstanceAccelerationStructureDescriptor descriptor];
        t.instanceDescriptorType = MTLAccelerationStructureInstanceDescriptorTypeUserID;
        t.instanceDescriptorBuffer = ib;
        t.instanceCount = n;
        t.instancedAccelerationStructures = list;
        auto sz = [device accelerationStructureSizesWithDescriptor:t];
        const auto allocations=ib.length+result->sceneInstances.length+sz.accelerationStructureSize+std::max<NSUInteger>(1,sz.buildScratchBufferSize);
        if (current) require(allocations<=budget,"Current TLAS and scratch budget exceeded");
        auto as = [device newAccelerationStructureWithSize:sz.accelerationStructureSize];
        auto tmp = [device newBufferWithLength:std::max<NSUInteger>(1, sz.buildScratchBufferSize)
                                       options:MTLResourceStorageModePrivate];
        require(as && tmp, "TLAS allocation failed");
        auto cb = current ?: [queue commandBuffer];
        auto enc = [cb accelerationStructureCommandEncoder];
        require(cb && enc, "TLAS build resources unavailable");
        [enc buildAccelerationStructure:as descriptor:t scratchBuffer:tmp scratchBufferOffset:0];
        [enc endEncoding];
        if (current) {
            result->buildDescriptors=ib;result->buildScratch=tmp;result->currentBuildBytes=allocations;
        } else complete(cb);
        for (auto b : cache)
            if (b)
                result->cachedBlasBytes += b.size;
        result->scene = as;
        result->tlasBytes = as.size;
        result->referenced = [list copy];
        result->vertices = vertices;
        result->indices = indices;
        result->meshFirstIndices = first;
        result->sharedGeometryBytes = vertices.length + indices.length + first.length;
        return result;
    }
};
Atlas::Atlas(std::unique_ptr<Impl> p) : p_(std::move(p)) {}
Atlas::~Atlas() = default;
std::unique_ptr<Atlas> Atlas::create(id<MTLDevice> d, std::shared_ptr<const scene::Catalog> c,
                                     std::string &why) {
    return create(d, std::move(c), {}, why);
}
std::unique_ptr<Atlas> Atlas::create(id<MTLDevice> d, std::shared_ptr<const scene::Catalog> c,
                                     std::shared_ptr<const GeneratedGeometry> provider,
                                     std::string &why) {
    why.clear();
    try {
        auto p = std::make_unique<Impl>();
        p->provider = std::move(provider);
        p->device = d;
        p->catalog = std::move(c);
        p->initialize();
        return std::unique_ptr<Atlas>(new Atlas(std::move(p)));
    } catch (const std::exception &ex) {
        why = ex.what();
        return {};
    }
}
std::shared_ptr<const Snapshot> Atlas::prepare(const scene::Evaluation &e, std::string &why) {
    if (p_->provider) {
        why = "Supply original frame inputs or explicit generated packets";
        return {};
    }
    return prepare(e, {}, why);
}
std::shared_ptr<const Snapshot>
Atlas::prepare(const scene::Evaluation &e, const std::vector<scene::Packet> &extra, std::string &why) {
    why.clear();
    try {
        return p_->frame(e, extra);
    } catch (const std::exception &ex) {
        why = ex.what();
        return {};
    }
}
std::shared_ptr<const Snapshot> Atlas::prepare(const FrameContext &f, const M1CameraState &c,
                                               float aspect, std::string &why) {
    try {
        scene::Evaluation e;std::vector<scene::Packet> extra;
        {
            std::lock_guard lock(*p_->evaluator);
            if (!scene::evaluate(*p_->catalog,f,c,e,why,{aspect,true}) ||
                (p_->provider && !p_->provider->packets(f,e,c,aspect,extra,why))) return {};
        }
        return prepare(e,extra,why);
    } catch (const std::exception &ex) {
        why = ex.what();
        return {};
    }
}
std::shared_ptr<const Atlas> Atlas::completedGeometry() const {
    auto view=std::make_unique<Impl>(*p_);
    view->readOnly=true;view->queue=nil;
    return std::shared_ptr<const Atlas>(new Atlas(std::move(view)));
}
std::shared_ptr<const Snapshot> Atlas::encodeCurrent(const FrameContext &f,const M1CameraState &c,float aspect,
                                                     id<MTLCommandBuffer> command,size_t budget,std::string &why) const {
    why.clear();
    try {
        require(p_->readOnly && command && command.device==p_->device && command.retainedReferences &&
                command.status==MTLCommandBufferStatusNotEnqueued,"Invalid current TLAS command");
        scene::Evaluation e;std::vector<scene::Packet> extra;
        {
            std::unique_lock lock(*p_->evaluator,std::try_to_lock);
            require(lock.owns_lock(),"Current scene evaluator busy");
            if(!scene::evaluate(*p_->catalog,f,c,e,why,{aspect,true}) ||
               (p_->provider && !p_->provider->packets(f,e,c,aspect,extra,why))) return {};
        }
        return p_->frame(e,extra,command,budget);
    } catch (const std::exception &ex) {why=ex.what();return {};}
}
} // namespace macfilm::rays
