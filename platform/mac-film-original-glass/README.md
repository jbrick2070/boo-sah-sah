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

The [identical-input D3D12 comparisons](../mac-film-shader-batch/README.md#raster-glass-and-transparent-focus) cover isolated curved orchid and flat window draws. The integrated numbers above measure the effect of switching paths in the Mac graph. They do not compare the final frame to Windows. In particular, the graph's background, overlapping opaque geometry, director and lighting inputs are incomplete. The [separate shader fixtures](../mac-film-shader-batch/README.md#canopy-crystal-two-sided-glass-and-cropped-snapshots) verify Shanghai two-sided glazing, materials 18 and 35, and cropped snapshots on both native APIs. This graph still routes only the orchid and dawn window listed above and uses a full snapshot for both. Ray-traced transmission, player presentation and playback performance are unverified.


The attachment helper also accepts a validated copy region for future callers. Its original method retains the full-copy behavior. GPU tests check that a regional copy preserves the previous HDR/distance outside the rectangle and seeds the entire focus target. The bounds tests cover jitter, projection, near-plane intersections, invalid bounds, the area cutoff and explicit full-copy requests for tiles or deforming geometry.
