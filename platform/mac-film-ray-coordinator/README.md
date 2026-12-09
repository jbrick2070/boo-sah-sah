# Exact-frame Metal ray scene preparation

The coordinator prepares the [native ray atlas](../mac-film-ray-atlas/) on a serial worker and lends its buffers to an uncommitted Metal command buffer. It has no render graph, player, or Windows dependency.

## Using it in an optional render pass

1. Create one coordinator per Metal device and immutable shared scene catalog, on the render/control owner thread. Supply the maximum number of outstanding command-buffer acquisitions. Creation does not evaluate a scene or build/upload geometry.
2. Call `reset(timeline, sceneRevision)` on timeline changes, seeks and invalidations. The coordinator has its own generation, so reset always invalidates earlier requests even if the external numbers are reused. Observing invalid timing or a seek in the current timeline also invalidates the generation. Use a new coordinator for a different catalog.
3. Supply an exact `Demand` with the frame, evaluated camera and the packed 160-byte shader scene the pass will actually bind. The default demand requests the entire film and will fall back. An explicitly scoped consumer of authored and selected city packets may request `EvaluatedCatalog`. A coordinator created with an immutable [generated vehicle provider](../mac-film-ray-vehicles/) requires the distinct `CatalogWithGeneratedGeometry` coverage request. The catalog and provider must be the ones used for this pass. A request for the smaller catalog or for full-film coverage is rejected on this instance. Dynamic cloth, physics bodies, and other absent geometry still require fallback.
4. Call `prefetch` for the current or a known future demand. The worker has at most one active build and one replaceable pending demand. Two completed results are retained so a prepared successor can coexist with the current frame. Superseded builds cannot publish over the latest request. Calls finding the short mailbox lock occupied return `Busy`; retry on a later opportunity.
5. Immediately before encoding, call `acquireFor(actualDemand, commandBuffer)`. Only `Ready` carries a snapshot. Use the existing fallback for **every** other result. Declare indirect BLAS residency on the encoder, bind the snapshot's TLAS and corresponding geometry/instance buffers, encode and commit. An acquisition reserves capacity through GPU completion. Dropping an uncommitted command buffer also returns capacity. Do not retain the returned shared pointer as a cross-frame cache. Call `status` if a read-only diagnostic is needed.

For example, the intended call order on the owner thread is:

```objc++
coordinator->prefetch(upcomingDemand);
auto result = coordinator->acquireFor(actualDemand, commandBuffer);
if (result.snapshot) {
    result.snapshot->declareResidency(encoder);
    // Bind the TLAS, its matching shader data and original scene inputs here.
} else {
    // Encode the existing pass for this frame.
}
```

Exact matching uses the owner's generation, timeline and content revision, presentation frame, audio sample and rate, seed, geometry-driving controls, all camera fields and all 160 shader constant bytes. No hash or tolerance decides equality. The submitted projection, camera basis, viewport, route and scene time must also agree with the packed source camera prefix. Callers must advance the scene revision if an external input such as a shader/resource version invalidates reuse. Unsupported interactive modes, invalid timing, missing input geometry and empty orbital scenes stay on fallback. Borrowed HUD pointers are cleared before the worker receives the frame; live physics inputs are rejected.

## Current-frame scheduling

The [optional warm current-frame path](../mac-film-ray-current/) reuses completed immutable BLAS and encodes the actual current TLAS before its ray shader. It runs CPU packet evaluation and packing on the render owner, with a try-lock around the evaluator. The limits below about lightweight owner calls describe the default asynchronous configuration. Future generated providers supplied to `enableCurrentPipeline()` must be able to evaluate packets from memory without blocking on I/O, workers or Metal completion.

## Hardware verification

```sh
bash platform/mac-film-ray-coordinator/verify.sh /path/to/ray-work/out
```

The optional argument is the original [compiled ray shader directory](../mac-film-ray-query/) containing `CSAmbient.metallib` and its reflected `slots.json`. Without it, the test still runs hardware ray queries, seek, capacity and failure checks.

[Apple M6 results](evidence/m6.txt) include 512 coalesced demands behind a held worker, 12 distinct identity changes, a forced seek between GPU build and publication, simultaneous ready current/next frames, and a deliberately missing iris mechanism followed by recovery at a cue that does not need it. A Metal shared event holds an unretained-reference command buffer until the coordinator has prepared another timeline and been destroyed. The test then traces 64 rays in the original 105-second, 5,930-instance geometry. Each hit is checked against its source world-space triangle and material. The converted ambient shader is compared against a separate native Metal ray query, with 32 hit and 32 miss controls. No Windows rerun is part of this test.

## Bounds and remaining work

Owner calls perform bounded input validation, copy a frame, try the mailbox and may register a completion handler. They never wait for Metal, a worker or a semaphore. The worker builds the atlas lazily, publishes exact successful scenes or failures, and schedules final snapshot releases off the owner thread. Already-submitted GPU work may finish after invalidation and its obsolete result will be discarded. Shutdown schedules cleanup and does not join the worker.

The underlying [atlas measurements](../mac-film-ray-atlas/evidence/m6.txt) give the order of the cost: approximately 145 MiB of shared geometry and up to 65 MiB of accumulated BLAS in seven sampled cues. CPU catalog memory, temporary scratch, queued GPU releases and per-frame TLAS/instance buffers are additional. There are two published results, at most one build, and the configured number of command-buffer acquisitions. Callers that keep extra shared pointers assume their memory cost. A reset makes old slots unusable immediately; up to two obsolete slots can remain physically resident until replaced or the coordinator is destroyed.

This does not establish realtime throughput. If exact future camera/scene inputs cannot be predicted or a TLAS misses its deadline, that frame takes the fallback. Scene coverage is partial; continuous playback, adaptive memory eviction, full-screen original RT shading and denoising, and a graph-wide consistent raster/ray instance table remain separate work. No graph or player behavior is changed by this module.
