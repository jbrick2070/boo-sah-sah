# Native Metal intersector comparison

This isolated fixture lowers all 35 triangle traversal sites in the verified converted source `PSMain` to Metal intersectors. The previous [stage profile](../mac-film-ray-profile) identified the original ray fragment as the largest GPU cost in two shots. Apple describes how [intersectors use hardware traversal and group intersection-function work](https://developer.apple.com/videos/play/tech-talks/111373/?time=1357) and how [intersectors and intersection queries differ](https://developer.apple.com/documentation/metal/ray-tracing-with-acceleration-structures). The exact benefit depends on the scene and GPU.

The converter requires the pinned SPIRV-Cross output SHA-256. It recognizes 26 alpha-tested query loops, eight sites that force opaque traversal or explicitly accept every triangle, and one site that ignores nonopaque candidates. It preserves each mask, ray interval, maximum distance, origin, direction, nearest-versus-any-hit policy and all surrounding shader code. The accelerator contains only triangles. The new intersection function reads source instance, index and vertex buffers and samples the original BC7 alpha array at mip 1 with the same 16× anisotropic repeat sampler and 0.44 threshold. It requests world-space transform data because sixteen source sites read it. These changes leave sample counts, lighting, resolution and downstream effects intact. Source-level equivalence alone does not guarantee identical floating-point output or tie-breaking between equally near triangles.

The private diagnostic graph links the function only into its candidate render pipeline. It encodes a fresh per-draw-command argument buffer and intersection-function table, explicitly retains their input resources and keeps the existing ordinary ray pipeline available. The comparison is limited to the existing verified high-path recipe. The player and shared renderer are unchanged.

## What the all-site test found

The 154-second and 250-second runs compared 16 moving samples per shot at each resolution. These 1440p numbers use the complete full-detail experimental source graph, including learned tensor shading, four-path lighting, spatial resolve, wetness and any applicable original glass, city and motion draws. The ray atlas is partial and source practical lights remain incompatible with this mode. The test uses a manual offscreen command stream and measures GPU execution. It does not measure player presentation.

| 1440p GPU time | 154 s original | 154 s native | 250 s original | 250 s native |
| --- | ---: | ---: | ---: | ---: |
| Ray fragment median, current-frame TLAS | 208.24 ms | 177.60 ms | 145.18 ms | 128.81 ms |
| Whole buffer p95, current-frame TLAS | 252.58 ms | 217.60 ms | 183.84 ms | 170.27 ms |
| Whole buffer p95, shared exact TLAS | 249.17 ms | 213.57 ms | 181.68 ms | 162.50 ms |

The source shadow and ambient outputs were bit-identical on [both cutout fixtures](evidence/cutout.json) across 9,216 rays. With mask 1, material 29 had 340 geometric hits and 332 alpha-covered hits. Material 36 had 132 and 94. Mask 2 excluded all of them as expected. The graph's original/original repeat was byte-identical on all 64 shared-TLAS frames across both sizes and shots.

On the same shared TLAS, original/native 640 × 360 final images were identical in 32/32 frames. At 1440p the comparison changed three final BGRA bytes at 154 seconds and eleven at 250 seconds over sixteen frames per shot, all by one code value. At the first measured 250-second 640 × 360 frame, four pixels in the specular guide differed by at most 0.0001221 even though the final quantized output was identical. The 154-second shared-TLAS run showed differing shader query counters on two frames, with a maximum absolute difference of 439. The counter includes wave-level aggregation and estimated shadow budgets. This does not identify which sampled rays differed.

The independent current-frame TLAS comparison showed a larger tail at 250 seconds. Its 16 full-size samples differed across 185 final bytes with maximum difference 4, and one diffuse-guide pixel at the first small-size sample differed by 0.171875. [Group results](evidence/all/groups.csv), [per-frame hashes and counts](evidence/all/frames.csv), [guide measurements](evidence/all/guides.csv), [hardware stage samples](evidence/all/stages.csv) and [paired thumbnail hashes](evidence/all/previews.json) preserve the comparisons. The original shader reported median totals of 23.09 million and 20.01 million logical queries per 1440p frame in the two windows. The changed traversal API helps but does not establish exact equivalence or approach the 16.67 ms frame budget.

## Shadow-only native traversal

A second candidate leaves all nearest-hit queries unchanged. It replaces only the 17 alpha-tested, any-hit shadow sites with a native intersector and omits unneeded hit-transform data. On a shared exact TLAS, all 64 original/candidate final frames were byte-identical, including both 1440p windows. All ten checked first-frame split guides were byte-identical at 640 × 360. Despite this fidelity, the shared 1440p whole-buffer medians changed from 237.9 to 238.3 ms at 154 seconds and from 174.9 to 179.2 ms at 250 seconds.

With independently built current-frame TLAS objects, 1440p GPU p95 changed from 251.11 to 251.51 ms at 154 seconds and 183.72 to 183.69 ms at 250 seconds. The ray fragment medians increased from 204.54 to 209.57 ms and from 145.00 to 150.90 ms. The 154-second final was exact on all sixteen frames, while 250 seconds changed 229 final channel bytes across five frames, with a maximum delta of 32. All ten checked current-frame guides at 640 × 360 matched. This fresh-build comparison does not isolate an effect of the shader from TLAS rebuilding.

The repeated original shader itself returned differing query counts on four of the 64 shared-TLAS samples, by up to 1,270. The candidate count also differed in four samples by up to 729. Since the original/original final images were identical in all 64, this test demonstrates that the wave-level diagnostic counter can vary independently of visible output. Retain the four-path branch marker, image tests and HDR comparisons alongside the counter.

[Shadow-only groups](evidence/shadow/groups.csv), [frame hashes and original/original query repeats](evidence/shadow/frames.csv), [HDR guide checks](evidence/shadow/guides.csv), [stage timestamps](evidence/shadow/stages.csv) and the [conversion signature](evidence/shadow-conversion.json) are retained.

## Decision

Keep both implementations outside the player. The all-site candidate saved GPU time but did not preserve all measured output. The shadow-only candidate matched shared-snapshot output and did not materially speed up either shot. These tests preserve full sample counts, resolution and effects and do not establish any release performance claim.

For a larger improvement, first isolate the cost of the four diffuse paths with an instrumentation-only build. Retain original directions, RNG states, hit acceptance, distances and sample order. If these paths dominate, test a separate compute pass that receives lossless per-pixel primary inputs, runs the four paths in coherent groups, then feeds the original composite. Require the same fragment coverage, geometry selection, per-pixel samples, MRT readbacks and frame results before considering integration. The current timings do not support a 1440p/60 claim.

## Running the checks

Start from the repository root with the verified ray, raster and spatial-resolve fixture outputs in `RAY`, `RASTER` and `HISTORY`. `SCRATCH` should point to a new private directory. On machines with the recorded DXC and SPIRV-Cross inputs, the following commands rebuild and exercise the candidate.

```sh
D=platform/mac-film-native-intersector
mkdir -p "$SCRATCH/translation"
bash platform/mac-film-ray-profile/get-ray-spv.sh "$SCRATCH/translation" "$RAY"
python3 "$D/build.py" "$SCRATCH/translation/PSRay.metal" "$SCRATCH/variant"
python3 "$D/alpha_verify.py" "$SCRATCH/translation/PSRay.metal" "$RAY" "$RASTER" "$SCRATCH/cutouts"
bash "$D/run.sh" "$SCRATCH/identity" identity "$RAY" "$RASTER" "$HISTORY" "$SCRATCH/variant/variant.metallib"
bash "$D/run.sh" "$SCRATCH/paired" paired "$RAY" "$RASTER" "$HISTORY" "$SCRATCH/variant/variant.metallib"
python3 "$D/results.py" "$SCRATCH/identity/out" "$SCRATCH/paired/out" "$SCRATCH/evidence"
```

To produce the shadow-only candidate for the identical tests, pass a final `shadow` argument to `build.py`, give the new library its own private directory and repeat both graph runs with fresh output folders. Run `results.py` on those two runs separately.

The private mirrored builds render offscreen. Never edit their symlinks. GPU hit tests compare source-derived cutout geometry under two masks and both alpha-tested shadow and forced-opaque ambient rays. The graph harness freezes one live audio/director result for each original and candidate comparison, alternates execution order, checks the completed four-path marker and source spatial resolve, and compares final BGRA bytes. The shared-TLAS run adds an original/original repeat and a low-path fallback check. The current-frame TLAS run records calibrated per-pass timestamp samples. Metal exposes only the public timestamp counter set on the tested M6. The query totals are the source shader's own wave-summed diagnostic counts, which include estimated shadow budgets. They are not a hardware traversal counter.
