# Experimental Metal / hardware H.264 frame effect

`FilmCodec` is a standalone, synchronous **worker-thread** component. Given a completed BGRA8/RGBA8 Metal texture, it resamples to 1280×720 and uses Metal and IOSurface-backed `CVPixelBuffer` planes to pack video-range BT.709 NV12. It requires a hardware VideoToolbox H.264 encoder and decoder, verifies both session hardware properties, checks encoded and decoded presentation timestamps, then uses Metal to reconstruct a 1280×720 BGRA texture. It requests 60 fps, a 950 kbps average target, no frame reordering, a 30-frame key interval and Baseline profile, matching the Windows settings where supported. These are requested encoder settings, not a measured output bitrate. The Windows decoder is not established as hardware by its source; the Mac test deliberately requires both sides to be hardware.

The API holds a single in-flight operation; a simultaneous call returns a busy error rather than building a queue. GPU conversions and VideoToolbox completion are synchronous here, so **do not call it on a render thread**. Returned output is reused: the caller must finish reading it before submitting another frame. Input must already be GPU-complete and must remain unchanged for the call. On an invalid input, busy condition, unavailable hardware, frame drop, timestamp mismatch or processing failure, the API returns no effect frame; do not present a stale result or claim active hardware. A codec failure after submission marks the session faulted; recreate it before another attempt. The caller can keep the clean frame, or use the `codecSubstitute` Metal kernel for a labeled shader fallback. That kernel implements the non-external Windows 8×8 block/chroma quantization path; it is not hardware codec execution. These paths are wired into the opt-in experimental player views through `FilmCodecView`; they are not a finished release.

Windows enables codec processing for a telemetry monitor in the 245–275 s cue when the relevant overlay is shown; full-screen codec playback and codec A/B are separate user views. The component itself makes no cue, overlay, presentation, color-management, asynchronous mailbox or frame-age decisions. The caller must implement those decisions and retain/synchronize completed output textures. HDR inputs, transfer-function/color-management equivalence, the exact integer Windows NV12 decode, low-latency frame delivery at 60 fps under renderer load, route/lifecycle recovery and long-running stability remain unverified. There is no fallback for an external media carrier in this component.

Run the synthetic GPU test from the repository root:

```sh
./platform/mac-film-codec/verify.sh
```

To check a still from the current experimental film graph, first generate its captures and then pass the dawn still:

```sh
./platform/mac-film-integration/verify.sh /tmp/boo-codec-film.png
./platform/mac-film-codec/verify.sh --image /tmp/boo-codec-film.png.dawn.png
```

The test processes 24 frames at the requested codec settings, reads the actual output Metal texture and measures RGB PSNR against the scaled clean input. It checks both hardware-session properties, invalid input, and eight simultaneous calls (at least one accepted and at least one rejected as busy). It also renders the shader substitute and compares sampled pixels with an independent CPU calculation. `verify.sh` builds in a temporary directory and deletes its files.

On this M6, isolated short tests were coordinated with the other agents: the synthetic moving fixture yielded 42.04 dB RGB PSNR and synchronous end-to-end p50 3.42 ms, p95 3.80 ms, max 57.95 ms; the latter includes first-frame decoder initialization. A repeated **static** 350 s capture from an earlier, incomplete experimental graph yielded 41.40 dB, p50 3.20 ms, p95 3.52 ms, max 51.54 ms. Both hardware properties were true; each contention test admitted one call and returned busy for seven. The fallback matched the sampled CPU formula within 0.00196 normalized RGB. These are 24-frame, unloaded wall times including blocking GPU commands and VideoToolbox flush/wait, not proof of playback pacing, audible or onscreen presentation, or final-film image quality. The film still was `/tmp/boo-film-with-orbit.png.dawn.png` from an earlier graph run and is not an asset of this component.

Apple references: [CVMetalTextureCache](https://developer.apple.com/documentation/corevideo/cvmetaltexturecache-q3j), [VTCompressionSession](https://developer.apple.com/documentation/videotoolbox/vtcompressionsession-api-collection), [VTDecompressionSession](https://developer.apple.com/documentation/videotoolbox/vtdecompressionsession-api-collection), [requiring hardware encoding](https://developer.apple.com/documentation/videotoolbox/kvtvideoencoderspecification_requirehardwareacceleratedvideoencoder) and [requiring hardware decoding](https://developer.apple.com/documentation/videotoolbox/kvtvideodecoderspecification_requirehardwareacceleratedvideodecoder).

## Asynchronous single-slot mailbox

`CodecMailbox` wraps the synchronous codec on a dedicated worker. On the render/control thread, `submitTexture:commandBuffer:sequence:` appends a GPU snapshot into a preallocated private staging texture after commands already encoded in the same **uncommitted** command buffer. The caller commits that buffer. A GPU completion handler starts the codec worker; a ready result can be taken with `tryAcquireAtLeastSequence:`. The mailbox owns one staging texture and permits one copying, processing, ready, or leased frame at a time. It rejects extra submissions as busy; it never builds a frame queue. The core codec's own NV12 and result textures are also bounded, although VideoToolbox's internal allocations have not been measured.

All submission, acquisition, release and invalidation calls must be serialized on one render/control thread, and sequence numbers must increase for the mailbox's lifetime. Use a minimum sequence reflecting the newest acceptable frame: an older ready result is discarded instead of returned. Call `invalidate` at a seek, scene discontinuity, or when turning off the effect. In-progress work from the previous generation drains but is never newly delivered. An already leased texture cannot be revoked: compare its generation with the mailbox's current generation before encoding a presentation, and release it even when discarded. These rules prevent reuse of an obsolete result only when the caller follows the age and generation contract; the mailbox does not know the film's current time or whether an already encoded presentation has become stale.

The result is a lease on the codec's reused output texture. Once the caller encodes its GPU use, register release with the same uncommitted consumer command buffer and commit it; the slot stays occupied until that buffer completes. Pass nil for release only when the frame was not submitted to any GPU work. An uncommitted snapshot or release command buffer holds the slot indefinitely; the caller must commit each accepted buffer. On failed GPU snapshot or worker processing, the mailbox fails closed, exposes a nonblocking `tryFailure` diagnostic, and must be recreated. If no acceptable frame is ready, the caller uses the clean frame or the explicitly labeled shader fallback. The experimental player selects the cue inset or full-screen view, with an automatic shader substitute when no current hardware result is available; external media and A/B comparison remain unported.

The render-thread methods do not wait on codec or GPU completion and use try-lock to reject contention; creating a Metal blit encoder still enters the driver, so this is **not a hard real-time or wait-free guarantee**. Callers must supply a 2D, non-framebuffer-only BGRA8 or RGBA8 texture of the configured size on the same Metal device. The snapshot orders prior writes in the same command buffer; writes from other queues require the caller's synchronization. Resizing or changing format requires a new mailbox.

```sh
./platform/mac-film-codec/verify_mailbox.sh
./platform/mac-film-codec/benchmark_mailbox.sh
```

The functional test checks snapshot independence after the source changes, immediate busy rejection, a GPU consumer lease before slot reuse, stale-sequence rejection, generation invalidation, duplicate IDs, and a test-injected worker failure with a closed mailbox. The injected failure validates the mailbox's error path; it is not an actual VideoToolbox hardware failure. A short coordinated M6 benchmark with the film and path agents idle attempted 180 synthetic frames at a 60 Hz CPU cadence: 178 were accepted, 2 rejected as busy, and 177 delivered through a maximum-two-tick age gate; the maximum observed acquired age was one tick. Submission across all attempts took p50 19.92 µs, p95 28.79 µs, max 241.50 µs; submit-to-ready for the 177 delivered frames took p50 4.01 ms, p95 4.37 ms, max 4.59 ms. Cold and stale results excluded by the age gate are not represented in the latency distribution. This is an unloaded synthetic scheduling test, not film-render cost, onscreen playback, audio synchronization, or proof of sustained 60 fps. Scripts use temporary build directories and remove them on exit.

## Experimental player integration

The experimental `FilmCodecView` owns a fixed-size input, shader substitute and decoded display cache, and a clean canvas at the current render size. Codec work is opt-in; hardware setup and processing occur on workers. Its caller uses one ordered Metal render queue, invalidates on seek/view changes, and allows decoded content at most two submitted frames old. The cache holds that recent frame while another is processed. If no eligible result is ready it displays the labeled shader substitute, so the view can alternate between them; do not describe every frame as hardware decoded. A failed codec setup uses shader fallback, while failure to create the view itself leaves the clean canvas. The cue monitor is an opt-in 19% upper-right inset for 245–275 seconds; full-screen is separately selectable.

The offscreen graph verifier rendered the incomplete Shenzhen scene at 250 seconds: the shader substitute changed 221,009 pixels; the monitor changed 8,417 pixels inside and zero outside its rectangle. Both cue boundaries and seek invalidation passed. A hardware-decoded static scene compared at 32.02 dB RGB PSNR against the clean 640×360 output; its source frame was one submitted frame old and the next cached use was two frames old. This is a static incomplete scene, including 720p conversion and scaling, not a final-film quality assessment. In sequential 120-frame paced 1440p runs on this M6, GPU p95 was 5.54 ms off, 5.77 ms forced shader, 5.80 ms with the previous mailbox and 5.81 ms with replacement; work-wall p95 was 6.46/6.76/6.78/6.73 ms. Both mailbox paths selected hardware for 120/120 frames; replacement accepted 120 submissions and reported zero busy. An earlier short run fell back on 10/30 frames, so this run does not prove fallback is eliminated. These are offscreen single-scene figures, not displayed 60 fps evidence.

## Same-buffer lease replacement experiment

`replaceFrame:withTexture:commandBuffer:sequence:` can replace a leased result with a new source snapshot without waiting for a later render tick. The caller must first encode the lease's **last GPU use** into that same uncommitted command buffer. The mailbox appends the new input copy after that use, retains the old lease until the buffer completes, and only then starts the codec worker. It still uses one staging texture and one codec result. An invalidated lease is rejected; an invalidated pending replacement is drained without delivery. On a busy or invalid replacement, the caller still owns the old lease and must release it normally. This API must not be used if an old consumer is running on another unsynchronized command buffer or queue.

`verify_mailbox.sh` checks same-buffer output copying and replacement, source snapshot ownership, bounded busy behavior, invalidation both before and during a replacement, duplicate IDs, and an injected worker failure. `FilmCodecView` now uses this operation when it acquires a frame; on busy or invalid submission it releases the lease normally and continues to respect the age gate and shader fallback.

`benchmark_loaded.sh 64` and `benchmark_loaded.sh 128` compare the existing release-then-submit flow with same-buffer replacement on a paced synthetic 2560×1440 GPU workload and the same maximum-two-frame age gate. On this M6, with other agents' GPU work paused, the 64-iteration workload had GPU p95 about 6.5 ms. Over 138 post-warm frames, release-then-submit selected hardware 132 times and shader fallback 6 times; replacement selected hardware 138 times and fallback zero times. The replacement accepted 131 submissions, reported 7 busy, and never returned content older than two ticks. Its p95 snapshot-to-command-completion was 6.89 ms, worker queue delay 0.01 ms, codec worker 3.93 ms, and submission-to-ready 10.83 ms. CPU submission p95 was 8.3 µs. The separate percentile values are not additive.

At a heavier 128-iteration workload, GPU p95 was about 11.7 ms: the original flow selected hardware 116/138 frames and fallback 22; replacement selected hardware 130/138 and fallback 8. Thus replacement reduces but does not eliminate fallback when processing runs late. Both trials are short sequential synthetic comparisons, not an interleaved controlled film benchmark. The GPU workload, image content and scheduling differ from the real graph, and the figures do not establish presentation, visual stability, or sustained 60 fps. `CodecFrame` exposes separate snapshot, worker-queue, codec-worker, and total times for diagnosis; those timing values describe completed work, not audible or onscreen presentation.

The 2026-12-08 headless recheck used the 350-second still from the current
integration graph at `fa1ceca` (PNG SHA-256
`abbc95fdff5d700e45fbea4a733a9f99726134bbb1f2a4848337d7777b5c5818`).
Both VideoToolbox hardware sessions completed 24 frames. Relative to the
scaled clean input, RGB PSNR was 39.34 dB. Round-trip wall time was 3.21 ms
at p50, 5.37 ms at p95 and 51.34 ms at maximum, including initialization.
The shader substitute, one-frame concurrency bound, and invalid-input
fallback also passed. This repeats a single film still and does not measure
moving-frame codec quality or presented playback.

The 2026-12-09 M6 recheck completed 24 synthetic moving frames with hardware
encoding and decoding at 1280 × 720. The request used 60 fps and 950 kbps.
RGB PSNR was 42.04 dB, with synchronous round-trip wall time of 3.31 ms at
p50, 3.64 ms at p95 and 61.19 ms at maximum. The shader substitute, one-slot
contention check and invalid-input fallback passed. This run measures the
standalone codec worker with a synthetic input.
