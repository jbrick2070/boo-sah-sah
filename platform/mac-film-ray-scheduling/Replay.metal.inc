kernel void replayFourPathsPerPixel(@ARGUMENTS@)
{
    if (id >= Scene.width * Scene.height || !atomic_load_explicit(&claims[id], memory_order_relaxed)) return;
    const auto receiver = receivers[id];
    float3 radiance = 0.0;
    float distance = 0.0;
    uint queries = 0u;
    for (uint sampleIndex = 0u; sampleIndex < 4u; ++sampleIndex) {
        const auto result = @EVALUATE_SERIAL@;
        radiance += result.radiance;
        distance += precise::min(result.distance, 480.0);
        queries = result.queries;
    }
    results[id] = {packed_float4(radiance.x, radiance.y, radiance.z, distance), queries};
}

kernel void replayOnePathPerThread(@ARGUMENTS@)
{
    const uint pixel = id / 4u;
    if (pixel >= Scene.width * Scene.height || !atomic_load_explicit(&claims[pixel], memory_order_relaxed)) return;
    const auto receiver = receivers[pixel];
    const auto result = @EVALUATE_PARALLEL@;
    results[id] = {packed_float4(result.radiance.x, result.radiance.y, result.radiance.z,
                                precise::min(result.distance, 480.0)), result.queries};
}

kernel void combineDiffusePaths(constant type_Scene& Scene [[buffer(0)]],
                               device atomic_uint *claims [[buffer(11)]],
                               device const ReplayValue *paths [[buffer(12)]],
                               device ReplayValue *results [[buffer(13)]],
                               uint id [[thread_position_in_grid]])
{
    if (id >= Scene.width * Scene.height || !atomic_load_explicit(&claims[id], memory_order_relaxed)) return;
    float4 total = 0.0;
    uint queries = 0u;
    for (uint sampleIndex = 0u; sampleIndex < 4u; ++sampleIndex) {
        const auto sample = paths[id * 4u + sampleIndex];
        total += float4(sample.totals);
        queries += sample.queries;
    }
    results[id] = {packed_float4(total), queries};
}
