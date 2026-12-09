# Source raster glass in the experimental Metal graph

Set `BOO_ORIGINAL_GLASS=1` and `BOO_ORIGINAL_OPAQUE_DIR` to the [shader batch](../mac-film-shader-batch/README.md) build directory containing `raster.metallib` and `metal-bindings.json`. The switch defaults to off. The existing diagnostic player's Technologies panel reports whether the glass pass encoded source packets, was inactive, or used the existing glass path. An encoding status alone does not verify GPU completion.

The graph replaces its two existing approximations where the source opaque overlay is active and the corresponding geometry control is on.

| Film interval | Source packets |
| --- | --- |
| 90 to under 245 seconds | Orchid kit 3, materials 3 and 4, in evaluated packet order |
| 335.5 to under 360 seconds | Dawn kit 6, part 237, window glass material 40 |

The source pass uses the opaque renderer's catalog, original textures, geometry buffers and scene packing. It reads the same frame's tensor field when available, with a zero-field fallback. It validates the reflected `PSGlass` resource slots before using the source shader. A missing or incompatible glass map preserves the existing glass renderer. No live player needs to be restarted to run the checks below.

## Attachments and draw order

1. Draw the experimental background and opaque geometry, then the selected original opaque overlay. Preserve the hardware D32 depth from these draws.
2. Copy the complete pre-glass RGBA16F color and R32F linear distance into separate shader-readable textures. Seed a separate R32F focus target from the opaque distance. The focus target is the only additional full-frame allocation and is reused until the size changes.
3. Draw the selected source glass packets with `VSMain` and `PSGlass`, back-face culling, a less-or-equal depth test and depth writes. Write HDR at color attachment 0, scene distance at 1 and focus distance at 7. All packets sample the same pre-glass snapshots.
4. Use scene distance for later visibility tests, including particles. Use the focus output for the final composite so flat panes can retain a refracted background's focus distance.

## Reproduce the checks

Run from the repository root on a Metal-capable Mac with Xcode.

```sh
bash platform/mac-film-original-glass/verify-targets.sh
BOO_TEST_ORIGINAL_GLASS_DIR=<batch-build-dir> bash platform/mac-film-integration/verify.sh
```

The attachment test checks exact GPU snapshot bytes and focus initialization at two sizes and rejects aliased snapshot inputs. The integrated test waits for GPU completion and compares the final RGB output with the source pass on and off. Both runs keep the same opaque renderer and disable particles to isolate the glass contribution.

| Time | Size | Composite pixels changed |
| --- | --- | ---: |
| 105 s | 320 × 180 | 4,140 |
| 175 s | 320 × 180 | 5,757 |
| 250 s, no supported glass | 320 × 180 | 0 |
| 350 s | 448 × 252 | 7,120 |

Disabling the respective geometry controls at 105 and 350 seconds gave identical output with either switch setting. Removing only the `PSGlass` map produced byte-identical fallback frames across all cases. Seeking back to 105 seconds after resizing reproduced the first enabled frame exactly on M6.

The [identical-input D3D12 comparisons](../mac-film-shader-batch/README.md#raster-glass-and-transparent-focus) cover isolated curved orchid and flat window draws. The integrated numbers above measure the effect of switching paths in the Mac graph. They do not compare the final frame to Windows. In particular, the graph's background, overlapping opaque geometry, director and lighting inputs are incomplete. The [separate shader fixtures](../mac-film-shader-batch/README.md#canopy-crystal-two-sided-glass-and-cropped-snapshots) verify Shanghai two-sided glazing, materials 18 and 35, and cropped snapshots on both native APIs. The basic graph switch uses a full snapshot for the orchid and dawn window. A second opt-in switch extends the graph as described below. Ray-traced transmission, player presentation and playback performance are unverified.


The attachment helper also accepts a validated copy region. Its original method retains the full-copy behavior. GPU tests check that a regional copy preserves the previous HDR/distance outside the rectangle and seeds the entire focus target. The bounds tests cover jitter, projection, near-plane intersections, invalid bounds, the area cutoff and explicit full-copy requests for tiles or deforming geometry.

## Extended source glass

Set `BOO_ORIGINAL_GLASS_EXTENDED=1` together with `BOO_ORIGINAL_GLASS=1` and `BOO_ORIGINAL_OPAQUE_DIR` to enable the following additional draws. Removing only the extended switch restores the previous orchid and dawn window behavior. No source shader binaries or environment settings are installed by these tests.

| Film interval | Opaque draw omitted and replaced | Source scene results on M6 |
| --- | --- | --- |
| 82 to under 90 s | Generated Shanghai police cabin, part 184, material 18, two-sided | 86 s at 320 × 180 changed 61 composite pixels and copied 3,894 of 57,600 snapshot pixels |
| 245 to under 275 s | Shenzhen aircraft canopy, part 100, material 18 | 250 s at 320 × 180 changed 447 composite pixels and copied 7,650 of 57,600 |
| 335.5 to under 360 s | Dawn crystal, part 233, material 35 | 350 s at 448 × 252 changed 651 composite pixels and copied 54,684 of 112,896 |

Dawn draws its crystal and existing window in source packet order against a single snapshot. The existing dawn glass control applies to both. Geometry for the generated police cabin is loaded on first use. Indexed local bounds are cached, then projected from the current placement and camera. Only the HDR/distance snapshots use a crop. The separate focus attachment still receives full-frame initialization for use by the composite.

Before omitting any legacy material, the renderer validates the shader and resource slots, resolves the exact source packets and placements for that frame and output size, and allocates its instance buffer. If preflight fails, nothing is omitted. If encoding fails after omission, the graph redraws the frame once with the extended path disabled, before submitting shadows, particles, codec or final output. This restores the original opaque and glass ordering, including depth ties. As elsewhere in the player, this recovery applies to errors reported during encoding. An asynchronous device or command-buffer failure is reported by the normal GPU completion path.

When source glass is requested, the player asks Metal to compile its pipeline asynchronously before starting playback. The callback publishes only the completed pipeline or error. The render thread owns the glass scratch textures and uses the existing fallback if a seek reaches the cue before compilation completes or if compilation fails. Offscreen callers that do not request prewarming keep the synchronous path for deterministic shader fixtures. See the [1:22 stall investigation and prewarm verification](../mac-film-startup-gap/evidence/2026-12-08-82s-gap.md).

```sh
BOO_TEST_EXTENDED_GLASS_DIR=<batch-build-dir> bash platform/mac-film-integration/verify.sh
```

The offscreen test enables generated source cities and the original opaque overlay throughout, and turns particles off for the measurements above. It compares a missing glass binding map against its matching prior path. A second control forces failure after the source draws have already been encoded. Both controls reproduced the matching prior frame byte-for-byte at every sample. The 90 s and 275 s boundaries, disabled dawn glass and 86 s repeat after resize were exact. The whole-frame figures measure routing on the incomplete Mac scene. Only the isolated source fixtures have matched Windows inputs. No interactive player or performance comparison is part of this test.
