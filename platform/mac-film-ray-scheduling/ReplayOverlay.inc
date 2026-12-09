// Included only in the private headless ray scheduling comparison.
namespace {
struct ReplayPipelines {
    id<MTLRenderPipelineState> capture, collect, consume;
    bool reuse = false;
    id<MTLComputePipelineState> perPixel, perPath, combine;
};

struct ReplayValue {
    float totals[4];
    uint32_t queries;
};
static_assert(sizeof(ReplayValue) == 20);

struct ReplayBuffers {
    id<MTLBuffer> receivers, claims, reference, perPixel, paths, combined, counts;
    size_t pixels = 0;

    ReplayBuffers(id<MTLDevice> device, size_t count, bool reuse) : pixels(count) {
        receivers = [device newBufferWithLength:count * 48 options:MTLResourceStorageModePrivate];
        claims = [device newBufferWithLength:count * sizeof(uint32_t) options:MTLResourceStorageModeShared];
        if (reuse) {
            counts = [device newBufferWithLength:count * sizeof(uint32_t) options:MTLResourceStorageModeShared];
            perPixel = [device newBufferWithLength:count * sizeof(ReplayValue) options:MTLResourceStorageModePrivate];
            ok(receivers && claims && perPixel && counts, "Could not allocate path reuse buffers");
            return;
        }
        reference = [device newBufferWithLength:count * sizeof(ReplayValue) options:MTLResourceStorageModeShared];
        perPixel = [device newBufferWithLength:count * sizeof(ReplayValue) options:MTLResourceStorageModeShared];
        paths = [device newBufferWithLength:count * 4 * sizeof(ReplayValue) options:MTLResourceStorageModePrivate];
        combined = [device newBufferWithLength:count * sizeof(ReplayValue) options:MTLResourceStorageModeShared];
        ok(receivers && claims && reference && perPixel && paths && combined, "Could not allocate path scheduling buffers");
    }
};

NSDictionary *replayDifferences(const uint32_t *claims, const ReplayValue *expected,
                                const ReplayValue *received, size_t count) {
    size_t active = 0, overlapping = 0, exact = 0, queries = 0, nonfinite = 0;
    double maxRadiance = 0, maxDistance = 0, sumRadiance = 0;
    for (size_t i = 0; i < count; ++i) {
        if (!claims[i]) continue;
        ++active;
        overlapping += claims[i] > 1;
        exact += std::memcmp(&expected[i], &received[i], sizeof(ReplayValue)) == 0;
        queries += expected[i].queries != received[i].queries;
        for (unsigned channel = 0; channel < 4; ++channel) {
            const double delta = std::abs(double(expected[i].totals[channel]) - received[i].totals[channel]);
            if (!std::isfinite(delta)) { ++nonfinite; continue; }
            if (channel < 3) { maxRadiance = std::max(maxRadiance, delta); sumRadiance += delta; }
            else maxDistance = std::max(maxDistance, delta);
        }
    }
    return @{@"activePixels": @(active), @"multipleReceivers": @(overlapping), @"exactPixels": @(exact),
             @"differentQueryCounts": @(queries), @"nonfiniteChannels": @(nonfinite),
             @"maxAbsoluteRadiance": @(maxRadiance), @"sumAbsoluteRadiance": @(sumRadiance),
             @"maxAbsoluteDistance": @(maxDistance)};
}

void encodeReplay(id<MTLCommandBuffer> command, const ReplayPipelines &pipelines, const ReplayBuffers &capture,
                  const macfilm::rays::Snapshot &snapshot, const auto &scene,
                  id<MTLTexture> const *textures, id<MTLSamplerState> const *samplers, NSString *output) {
    auto encode = [&](NSString *label, id<MTLComputePipelineState> state, bool takesScene,
                      size_t threads, id<MTLBuffer> results) {
        auto encoder = BooProfCompute(command, label);
        ok(encoder, "No path scheduling compute encoder");
        [encoder setComputePipelineState:state];
        [encoder setBytes:&scene length:sizeof(scene) atIndex:0];
        if (takesScene) {
            snapshot.declareResidency(encoder);
            [encoder setBuffer:snapshot.sceneInstances offset:0 atIndex:2];
            [encoder setBuffer:snapshot.meshFirstIndices offset:0 atIndex:3];
            [encoder setBuffer:snapshot.vertices offset:0 atIndex:4];
            [encoder setBuffer:snapshot.indices offset:0 atIndex:5];
            [encoder setAccelerationStructure:snapshot.scene atBufferIndex:6];
            for (const unsigned slot : {0u, 1u, 3u, 4u}) [encoder setTexture:textures[slot] atIndex:slot];
            for (const unsigned slot : {0u, 1u, 2u}) [encoder setSamplerState:samplers[slot] atIndex:slot];
            [encoder setBuffer:capture.receivers offset:0 atIndex:10];
        }
        [encoder setBuffer:capture.claims offset:0 atIndex:11];
        [encoder setBuffer:results offset:0 atIndex:12];
        if (!takesScene) [encoder setBuffer:capture.combined offset:0 atIndex:13];
        const auto group = MTLSizeMake(std::min(state.maxTotalThreadsPerThreadgroup, state.threadExecutionWidth * 2), 1, 1);
        [encoder dispatchThreads:MTLSizeMake(threads, 1, 1) threadsPerThreadgroup:group];
        [encoder endEncoding];
    };
    if (pipelines.reuse) {
        encode(@"replay.paths", pipelines.perPixel, true, capture.pixels, capture.perPixel);
        return;
    }
    for (unsigned attempt = 0; attempt < 3; ++attempt) {
        if (attempt % 2 == 0) encode(@"replay.perPixel", pipelines.perPixel, true, capture.pixels, capture.perPixel);
        encode(@"replay.perPath", pipelines.perPath, true, capture.pixels * 4, capture.paths);
        encode(@"replay.combine", pipelines.combine, false, capture.pixels, capture.paths);
        if (attempt % 2 != 0) encode(@"replay.perPixel", pipelines.perPixel, true, capture.pixels, capture.perPixel);
    }
    const size_t pixels = capture.pixels;
    id<MTLBuffer> claimBuffer = capture.claims, reference = capture.reference;
    id<MTLBuffer> serial = capture.perPixel, parallel = capture.combined;
    [command addCompletedHandler:^(id<MTLCommandBuffer> done) {
        if (done.status != MTLCommandBufferStatusCompleted) return;
        const auto* claims = static_cast<const uint32_t*>(claimBuffer.contents);
        const auto* expected = static_cast<const ReplayValue*>(reference.contents);
        auto diff = [&](id<MTLBuffer> buffer) {
            return replayDifferences(claims, expected, static_cast<const ReplayValue*>(buffer.contents), pixels);
        };
        NSDictionary* result = @{@"pixels": @(pixels), @"perPixel": diff(serial), @"perPath": diff(parallel)};
        [[NSJSONSerialization dataWithJSONObject:result options:NSJSONWritingPrettyPrinted error:nil]
            writeToFile:output atomically:YES];
    }];
}

void reportReuse(id<MTLCommandBuffer> command, const ReplayBuffers &capture, NSString *output) {
    id<MTLBuffer> claims = capture.claims, counts = capture.counts;
    const size_t pixels = capture.pixels;
    [command addCompletedHandler:^(id<MTLCommandBuffer> done) {
        if (done.status != MTLCommandBufferStatusCompleted) return;
        const auto *values = static_cast<const uint32_t*>(counts.contents);
        const auto *claim = static_cast<const uint32_t*>(claims.contents);
        size_t unique = 0, ambiguous = 0, reused = 0, fallback = 0;
        for (size_t i = 0; i < pixels; ++i) {
            unique += claim[i] == 1;
            ambiguous += claim[i] > 1;
            reused += values[i] >> 16u;
            fallback += values[i] & 0xffffu;
        }
        NSDictionary* result = @{@"uniqueReceivers": @(unique), @"ambiguousPixels": @(ambiguous),
                                 @"reused": @(reused), @"fallbackFragments": @(fallback)};
        [[NSJSONSerialization dataWithJSONObject:result options:NSJSONWritingPrettyPrinted error:nil]
            writeToFile:output atomically:YES];
    }];
}
} // namespace
