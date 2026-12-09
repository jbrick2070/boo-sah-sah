// Test-only triangle provenance for the primary hit's shader-facing user ID.
namespace {
NSDictionary *witnessTriangle(const macfilm::rays::Snapshot& snapshot, uint32_t userID, uint32_t primitive) {
    using macfilm::originalcity::InstanceData;
    if (userID >= snapshot.origins.size() || userID >= snapshot.sceneInstances.length / sizeof(InstanceData))
        return nil;
    const auto *instances = static_cast<const InstanceData *>(snapshot.sceneInstances.contents);
    const auto &instance = instances[userID];
    if (instance.meshId >= snapshot.meshFirstIndices.length / sizeof(uint32_t))
        return nil;
    const auto *starts = static_cast<const uint32_t *>(snapshot.meshFirstIndices.contents);
    const uint64_t first = starts[instance.meshId] + 3ull * primitive;
    if (first + 3 > snapshot.indices.length / sizeof(uint32_t))
        return nil;
    const auto *indices = static_cast<const uint32_t *>(snapshot.indices.contents);
    const auto *vertices = static_cast<const boo::BmeshVertex *>(snapshot.vertices.contents);
    NSMutableArray *triangle = [NSMutableArray arrayWithCapacity:3];
    for (unsigned i=0; i<3; ++i) {
        if (indices[first+i] >= snapshot.vertices.length / sizeof(boo::BmeshVertex))
            return nil;
        const auto &v = vertices[indices[first+i]];
        const auto &p = v.positionMaterial;
        const auto &m = instance.world;
        auto coordinate = [&](unsigned row) {
            return double(m[row*4])*p[0] + double(m[row*4+1])*p[1] +
                   double(m[row*4+2])*p[2] + m[row*4+3];
        };
        [triangle addObject:@[@(coordinate(0)), @(coordinate(1)), @(coordinate(2))]];
    }
    const auto &origin = snapshot.origins[userID];
    return @{@"city":@(origin.city), @"generated":@(origin.generated), @"rayOnly":@(origin.rayOnly),
        @"actorOrPlacement":@(origin.actorOrPlacement), @"mesh":@(origin.mesh), @"submesh":@(origin.submesh),
        @"part":@(instance.flags & 0xffffu), @"material":@(instance.materialSlice),
        @"triangleWorld":triangle};
}
} // namespace
