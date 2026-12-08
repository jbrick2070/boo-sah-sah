# Experimental Metal / hardware H.264 frame effect

`FilmCodec` is a standalone, synchronous **worker-thread** component. Given a completed BGRA8/RGBA8 Metal texture, it resamples to 1280×720 and uses Metal and IOSurface-backed `CVPixelBuffer` planes to pack video-range BT.709 NV12. It requires a hardware VideoToolbox H.264 encoder and decoder, verifies both session hardware properties, checks encoded and decoded presentation timestamps, then uses Metal to reconstruct a 1280×720 BGRA texture. It requests 60 fps, a 950 kbps average target, no frame reordering, a 30-frame key interval and Baseline profile, matching the Windows settings where supported. These are requested encoder settings, not a measured output bitrate. The Windows decoder is not established as hardware by its source; the Mac test deliberately requires both sides to be hardware.

The API holds a single in-flight operation; a simultaneous call returns a busy error rather than building a queue. GPU conversions and VideoToolbox completion are synchronous here, so **do not call it on a render thread**. Returned output is reused: the caller must finish reading it before submitting another frame. Input must already be GPU-complete and must remain unchanged for the call. On an invalid input, busy condition, unavailable hardware, frame drop, timestamp mismatch or processing failure, the API returns no effect frame; do not present a stale result or claim active hardware. A codec failure after submission marks the session faulted; recreate it before another attempt. The caller can keep the clean frame, or use the `codecSubstitute` Metal kernel for a labeled shader fallback. That kernel implements the non-external Windows 8×8 block/chroma quantization path; it is not hardware codec execution. Neither path is wired into the film graph or player.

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
