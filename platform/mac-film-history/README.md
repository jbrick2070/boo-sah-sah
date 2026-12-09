# Source spatial resolve and progressive accumulation

This module runs the film’s original built-in HLSL fallback on Metal. It is an isolated render component and headless fixture. The default and optional player pipelines are unchanged.

## What the source actually filters

The [Windows shader](../../assets/shaders/m2_mesh.hlsl#L4840) and [Windows pass sequencing](../../src/render/trilogy_renderer.cpp#L4363) contain two independent operations.

* `PSDeterministicResolve` uses **only the current frame**. It filters split diffuse and specular radiance with 16 taps, using view depth, world-space normal, roughness and hit distance. It applies material modulation and adds radiance into the original material HDR base while preserving alpha. The source has explicit handling for far pixels, mirror roughness, bright outliers and protected materials.
* When progressive accumulation is requested for a **held image**, `PSAccumBlend` clips current luminance above 48 while preserving hue and alpha. The blend unit averages all four channels into an RGBA32F history with weight `1 / (min(priorSamples, 4095) + 1)`. `PSAccumResolve` writes the result back to scene-linear RGBA16F HDR. During convergence the Windows renderer reduces the spatial *filter radius* by multiplying by `1 / (1 + 0.35 × priorSamples)`. The sample ordinal continues advancing after the blend weight reaches 1/4096, preserving independent stochastic seeds. This leaves the path sample budget unchanged.

Neither shader samples motion vectors or previous depth. Moving-camera NRD REBLUR and its history reconstruction are a separate branch. There is no substitution or quality-level change in player output.

## Metal ownership and invalidation

[History.swift](History.swift) takes a verified four-stage Metal library and a single render owner’s command queue. The spatial inputs must be the original three RGBA16F guides and one RGBA32Uint modulation/view-depth guide from the **same split pass** as the material HDR base. Additive blending into a fully lit image would duplicate illumination.

For progressive sampling, use a timeline generation that changes at every seek, the held audio sample, revision identifiers covering the unjittered camera/projection and all sample-independent scene state, and the current mode. Advance the scene revision for any animated geometry, material, light or shader-constant change. Intentional path sampling seeds and subpixel jitter are sample-dependent. The owner must invalidate history when leaving progressive mode, changing render paths, presenting an untracked discontinuity, or abandoning a sample sequence. A new key or size clears the history on the next accepted command. A new CPU-side view or scene key discards the entire previous image.

The component does no GPU waits. A busy prior command rejects a new accumulation before encoding into the caller’s target. A failed prior GPU command invalidates history on the next use. The owner can query `priorSamples` before issuing geometry to select the path seed and the corresponding spatial scale. An accepted command must be committed, or explicitly discarded with `discardUncommitted` if its owner abandons it. The fixture checks queue mismatch, aliased/invalid guides, abandoned commands and uncommitted reuse. No frame pacing or live-player completion behavior is asserted. History storage is nominally 16 bytes per pixel plus Metal allocation overhead. The original split guides, HDR base and GPU work add separate costs.

## Identical-input results

At 105 seconds the fixture renders eleven original orchid packets with original textures, a matching triangle acceleration structure, and the original ray shader at High with three successive diffuse sampling seeds. The fixed camera has no Halton subpixel jitter in this fixture. Metal produces the three sets of split HDR/guide input bytes once. **Both GPU resolve runs consume those exact bytes**. Independent full geometry rendering on both GPUs is covered separately by the [original path test](../mac-film-original-path/). The other cases use synthetic inputs to isolate source branches.

| Check | Measured result |
| --- | --- |
| Paired image readbacks | 24 images and 385,536 paired pixels. Maximum RGB difference across all cases was 0.00390625 in scene-linear units. |
| Three-sample 320×180 orchid result | Mean absolute M6/RTX RGB difference 0.00000465, p99 0.000122, maximum 0.000488. Alpha matched exactly. |
| Independent CPU history equation | Both GPU readbacks stayed within one half-precision unit of the independently calculated rounded result, including the bright-pixel clamp. |
| Source depth and normal edges | Edge red was 1.829 on the coplanar, smooth case and 0.625 with either a depth step or opposed normals. Both GPUs preserved near-mirror specular detail and the far HDR base. |
| Protected materials | On M6 the center-clamped hotspot red was 1.935, versus 7.156 for the same hotspot marked protected. |
| Actual sample variation | With the two original seeds and matching per-sample spatial filter scales, 178 M6 pixels changed by more than 0.003. The three-sample history differed from the third sample at 165 pixels above that threshold. |
| Temporal motion negative control | Deliberately reusing a stale scene key across a moving stripe yielded red 5.25 where the current input was 0.5. The progressive shader can ghost. Separate seek, advancing sample, camera, scene, mode and resize cases each matched a clean single-frame result. |

![Single sample, three-sample average and amplified difference on the source orchid crop](evidence/orchid.png)

The panels show the third sample after spatial filtering, the three-sample result, and their absolute RGB difference amplified 16×, all using the same display curve. [Per-image numerical results and artifact hashes](evidence/comparison.json) are retained. No full-scene parity, NRD parity, temporal upscaling or 60 fps result follows from this fixture.

## Reproduction

On the M6 checkout with Xcode/Metal tools, Python 3, SPIRV-Cross, the existing [ray shader build](../mac-film-ray-query/) and [raster build with exported orchid packets](../mac-film-shader-batch/), run

```sh
platform/mac-film-history/verify-wired.sh \
  /absolute/path/to/ray/out /absolute/path/to/raster/build /new/evidence/directory
```

The script checks the wired key-only Windows route, builds the four original HLSL stages, verifies source hashes and reflected Metal slots/constant offsets, runs both GPU fixtures, compares them with the independent CPU accumulator and retains compact JSON and PNG only. It uses separate temporary directories on each machine. The Windows harness executes the original DXIL stages with the Windows source blend state and explicitly supplied expected sample indices. The Metal component independently decides when its own history is valid.

The next graph integration needs the source split MRTs, the corresponding base HDR, authoritative seek/scene/camera revisions and a held-image sample sequence. The current ray overlay supplies fully lit HDR. For moving playback, a motion-aware native implementation should be compared separately with matched source motion/depth, including disocclusion and fine glass details. Evaluate quality and 60 fps frame times on representative release playback before choosing any player behavior.
