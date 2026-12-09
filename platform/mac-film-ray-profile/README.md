# Original high-path GPU profile and depth replay

**The original ray fragment is the largest measured GPU cost.** At 2560 × 1440 it occupied a median 206 ms at 154 seconds and 147 ms at 250 seconds. The current-frame TLAS occupied 3.3 ms and 1.3 ms respectively. A shader specialization saved time in both shots, but it changed output in one controlled comparison and still missed the 16.67 ms budget by a wide margin. It remains a test fixture. The player, shared graph, depth policy and packaged shaders are unchanged.

## Where the time went

These offscreen runs use the same full-detail source scene, original high-path shader, source spatial resolve, learned SIREN field and original wetness as the [moving-frame quality sweep](../mac-film-quality-sweep/results.md). The displayed path marker confirms that the four-path branch actually ran. The source practical-light branch is still incompatible with the ray overlay. Geometry coverage is partial. This fixture does not add practical lights to ray shading, exercise progressive history or measure player presentation.

Two windows start at 154 and 250 seconds. Each has eight warmup frames and sixteen consecutive measured samples spaced 800 audio frames apart at 48 kHz. For each sample the test freezes the live director and audio inputs, renders the original and candidate in alternating order, waits for GPU completion and reads the final BGRA8 texture. The current-frame pair builds separate TLAS objects. The shared-TLAS control uses one exact asynchronous publication for three draws and checks an original/original repeat. The latter isolates image differences from a rebuilt TLAS. Its waiting and readbacks make it unsuitable as a playback benchmark.

Median milliseconds in the instrumented current-frame run are shown below. Render rows report the fragment stage. The TLAS row uses the acceleration-structure encoder interval. Stages overlap on tile hardware, so adding the columns does not give the command-buffer time.

| 1440p GPU interval | 154 s original | 154 s candidate | 250 s original | 250 s candidate |
| --- | ---: | ---: | ---: | ---: |
| Whole command buffer | 236.42 | 213.82 | 175.82 | 158.14 |
| Original ray fragment | 206.32 | 183.13 | 146.66 | 128.40 |
| Source opaque raster fragment | 6.49 | 6.39 | 7.47 | 7.48 |
| Fallback mesh fragment | 1.43 | 1.42 | 0.60 | 0.60 |
| Current-frame TLAS | 3.28 | 3.28 | 1.27 | 1.36 |
| Original spatial filter | 13.90 | 13.16 | 16.84 | 16.92 |
| Source spatial composite | 0.26 | 0.26 | 0.29 | 0.32 |
| Original glass fragment | 2.15 | 2.23 | 0.22 | 0.22 |

[Stage samples](evidence/stages.csv) also cover sky, tensor dispatch, graph copies, particle or rotor stages when active, glass snapshots, bloom and final composite. Counters are attached using Metal's [stage sampling API](https://developer.apple.com/documentation/metal/sampling-gpu-data-into-counter-sample-buffers). Device timestamp ticks are converted using paired CPU/GPU samples around the command buffer, with CPU values in nanoseconds as described in [Apple's clock conversion documentation](https://developer.apple.com/documentation/metal/converting-gpu-timestamps-into-cpu-time). Validation rejects timestamp errors or intervals longer than the enclosing GPU time plus 1 ms. Instrumentation changes workload. Keep these numbers separate from the earlier uncensored moving sweep and from end-to-end player measurements.

## Specializing the fragment shader

The pinned DXC SPIR-V and unmodified translated MSL retain the original early fragment test annotation. The candidate substitutes constants for three uniform fields in that MSL. The diagnostic graph selects it only when split shading is active, the pipeline compiled, and the actual uploaded scene has exactly `interFlags == 0x01099010`, `canonical == 1`, and `accumFrame == 0`. These are 335 references to flags, one to canonical mode and thirteen to accumulation frame. Every other branch input, sample budget, texture, vertex transform, random seed and output attachment is left in the source. The compiled library changed from 1,203,260 to 1,030,780 bytes. A low-path request explicitly exercised the stock shader. Identical source operations do not guarantee identical compiled floating-point results.

| 1440p fixture | Original GPU p95 | Candidate GPU p95 | Byte-identical frames | Differences across 235,929,600 BGRA bytes |
| --- | ---: | ---: | ---: | --- |
| Current TLAS, 154 s | 250.16 ms | 227.84 ms | 15/16 | 1 byte, delta 1 |
| Current TLAS, 250 s | 185.49 ms | 166.37 ms | 11/16 | 299 bytes, total absolute delta 522, maximum 32 |
| Shared exact TLAS, 154 s | 209.75 ms | 189.81 ms | 15/16 | 1 byte, delta 1 at sample 7,395,200 |
| Shared exact TLAS, 250 s | 153.23 ms | 142.00 ms | 16/16 | 0 bytes |

All 64 original/original controls across both sizes and shots were byte-identical. At 640 × 360 all 32 shared-TLAS original/candidate comparisons were byte-identical, and the first measured frame's five split MRTs matched byte for byte in both shots and both test modes. With a new current-frame TLAS, 15 output bytes differed by one in the 250-second 640 × 360 sequence. These controls do not attribute the larger current-frame outliers to a specific operation, or validate HDR across all moving samples. [Per-frame hashes](evidence/frames.csv), [group totals](evidence/groups.csv), [guide hashes](evidence/guide-equality.csv), and [shader provenance](evidence/recipe.json) accompany the [154-second original](evidence/input-1440-154-original.jpg) and [candidate](evidence/input-1440-154-variant.jpg), plus the [250-second original](evidence/input-1440-250-original.jpg) and [candidate](evidence/input-1440-250-variant.jpg). JPEG previews are for viewing only.

## Why the 154-second image is mottled

The [Metal ray coverage and raw HDR comparison](evidence/m6-ray-coverage-base.webp) shows missing patches in the ribs and floor before spatial filtering, glass and post-processing. The left pane shows pixels written by the original split-ray fragment. The right pane shows its HDR base with a display-only Reinhard curve and gamma. Both use the exact same 640 × 360 sample at audio frame 7,392,000.

The [D3D replay](../mac-film-d3d-replay/evidence/2026-12-08-154s/README.md) imported the identical captured graph D32 and verified its readback byte for byte. With strict depth equality, 52,725 pixels received shading on both GPUs. Metal wrote 121,042 and RTX wrote 63,211. Diffuse/specular common-pixel p99 absolute channel errors were 0.000549/0.171875, with maxima 394.125/165.578. Its separate D3D primary-only depth run covered all 121,042 Metal-written pixels plus 52,779 others. Cross-GPU rasterization differences and missing foreground occluders prevent a whole-frame parity conclusion.

As an independent test, `PrimaryDepth.mm` renders the 219 captured source primary draws through the verified original Metal `VSMain` into fresh D32. It uses the original Scene, kit, instance records, offsets, vertices and indices. Primary depth alone covered 173,820 pixels. Every one of the 121,042 source-shaded pixels had exactly the same depth as the scene. **All 52,778 missed source-primary pixels had a nearer graph depth**. Among the misses, 29,588 differed by exactly one FP32 unit in the last place, 2,505 by two to four units, 5 by five to sixteen, 64 by seventeen to 256 and 20,616 by more than 256. This locates a large group of near-coincident depths. It does not identify their mesh or prove that all missing samples should be visible.

The [depth-distance map](evidence/m6-primary-depth.webp) shows written pixels in gray and pixels outside the source primary footprint in black. Yellow and orange mark misses one or two to four units away. Red, purple and blue show successively larger separations. [Exact counts](evidence/primary-depth.json) and the [input manifest](evidence/packet.json) are retained. A safe next test is to identify the source and fallback draws responsible for each class and establish one authoritative depth for confirmed duplicate geometry. Keep strict depth equality and preserve real foreground occluders, alpha-cutout surfaces and all uncovered fallback content.

## Reproducing the fixtures

Use the verified output directories from the [ray shader](../mac-film-ray-query), [raster shader](../mac-film-shader-batch), and [spatial shader](../mac-film-history) fixtures. From the repository root, with these in `RAY`, `RASTER` and `HISTORY`, choose a new private scratch folder. The first command uses the configured wired key-only Windows compiler for the pinned SPIR-V. It performs no RTX rendering.

```sh
D=platform/mac-film-ray-profile
mkdir -p "$SCRATCH/translation"
bash "$D/get-ray-spv.sh" "$SCRATCH/translation" "$RAY"
python3 "$D/specialize.py" "$SCRATCH/translation/PSRay.metal" "$SCRATCH/variant"
bash "$D/run.sh" capture "$RAY" "$RASTER" "$HISTORY" "$SCRATCH/capture"
bash "$D/run.sh" paired "$RAY" "$RASTER" "$HISTORY" "$SCRATCH/paired" "$SCRATCH/variant/variant.metallib"
bash "$D/run.sh" identity "$RAY" "$RASTER" "$HISTORY" "$SCRATCH/shared" "$SCRATCH/variant/variant.metallib"
python3 "$D/compact.py" "$SCRATCH/paired/out" "$SCRATCH/shared/out" "$SCRATCH/capture/packet" "$SCRATCH/evidence"
xcrun clang++ -std=c++20 -fobjc-arc -framework Foundation -framework Metal "$D/PrimaryDepth.mm" -o "$SCRATCH/PrimaryDepth"
"$SCRATCH/PrimaryDepth" "$SCRATCH/capture/packet" "$RASTER/raster.metallib" "$SCRATCH/primary.r32"
python3 "$D/compare_depth.py" "$SCRATCH/capture/packet" "$SCRATCH/primary.r32" "$SCRATCH/evidence"
python3 "$D/inspect_packet.py" "$SCRATCH/capture/packet" "$SCRATCH/evidence"
```

The offscreen harness materializes only the instrumented sources in a private mirror and fails on unexpected source anchors. Other files in the mirror are symlinks into the checkout and should remain read-only. The checked capture used graph revision `378111c` on checkout `c068ee6`; the shared-TLAS repeat used checkout `3018d73` with the same committed production renderer. Per-run manifests include shader and instrumented-source hashes. Clean up scratch after any cross-GPU transfer or follow-up depth comparison finishes. No UI or player process is used.

The [isolated diffuse-loop comparison](evidence/path-loop/README.md) found
byte-identical output for fixed four-way unrolling and a non-inlined sample
helper. Both candidates took longer at 1440p, so they remain outside the player.

The [four-path compute comparison](../mac-film-ray-scheduling/README.md)
reproduces the original diffuse result on a shared acceleration structure
and measures two thread schedules independently of the main fragment.
