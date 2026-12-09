# Original diffuse path shading

The converted Windows `PSMain -DM2_RT` already contains the original diffuse path integrator. The test and the optional player path select it inside the material shader. Every receiver uses the shader's own surface properties, emissive term, light, texture mips, ray masks and material exclusions. There is no additive post-effect. The existing [48-second experiments](../mac-film-path-split/) established several equations with a simplified radiance source. The tests here run the original HLSL translated to Metal and the native DXIL version.

## Source behavior

[The Windows renderer](../../src/render/trilogy_renderer.cpp) requires ray tracing, a non-orbital scene, the beauty AOV and a requested path level. It resets temporal history at editorial cuts and when the level changes. It encodes Low, Medium and High in bits 15–16. In [`m2_mesh.hlsl`](../../assets/shaders/m2_mesh.hlsl), `PSMain` applies the original material, distance and metallic gates. It takes one, two or four cosine-weighted samples per eligible pixel. `traceDiffusePath` returns environment radiance on a miss. On a hit it reconstructs the triangle, samples the surface material and emission, and may trace a direct-light shadow and a diffuse continuation. The shader blends the resulting irradiance into diffuse IBL and applies the source material response. Other eligible lighting paths can change too, including contact AO. A lower path budget can therefore issue fewer total shader queries than the ordinary ray shader.

## M6 and RTX 5080 Laptop GPU

Both native APIs rendered the same eleven orchid packets at 105 seconds, the same scene constants, identical source BTEX maps, and the same BLAS/TLAS triangle ranges, transforms, masks and instance IDs. A secondary test used the original material-29 alpha-cutout stage and foliage packet at 175 seconds with its diagnostic camera. Both tests use a solid or alpha-tested depth prepass, equal-depth shading and the original sky. The color compared here is **unsplit, scene-linear HDR** before denoising and presentation. The canonical flag enables original query counters. Source benchmark bit 19 permits the original `verified[2]` evidence marker; only a four-path receiver on its sparse 16-pixel grid sets bit 0.

| Orchid comparison, 320×180 | M6 | RTX |
| --- | ---: | ---: |
| Pixels changed by Low / Medium / High against path-off | 222 / 221 / 222 | 222 / 221 / 222 |
| Pixels changed by switching High's seed | 219 | 219 |
| Pixels whose path contribution changed by more than 0.001 when secondary geometry was removed | 43 | 43 |
| Unchanged seed replay | Bit-identical | Bit-identical |
| High marker in regular / foliage-cutout draw | Set / clear | Set / clear |

On the 222 High-changed pixels, the mean absolute cross-GPU difference in **High minus Off** was 0.0000348 per RGB channel, p99 was 0.000305 and maximum was 0.00130. The overall foreground HDR difference was larger, with mean 0.000380, p99 0.00403 and maximum 0.0231, across all 3,729 covered pixels. Per-device primary depth and distance were invariant under path-level changes. The two cutout prepasses differ at six coverage pixels across devices; enabling High has no effect on either cutout image. The source query counter totals also differ across devices, so they establish execution and budget changes within each GPU only. [Full measurements](evidence/cross-gpu.json).

![Orchid comparison crop](evidence/orchid-path.png)

From left to right, the panels show M6 path-off, M6 High, the absolute M6 change amplified 8×, and the corresponding RTX change at the same amplification. All panels use the same tone curve. Many of the orchid's visible glass surfaces are ineligible as primary diffuse-path receivers.

## Current source scene packets on Metal

A separate test uses the [graph's existing source renderer](../mac-film-original-graph/) for material resources and the [asynchronous packet atlas](../mac-film-ray-coordinator/) for current authored and generated geometry. It compares the ordinary original ray shader with the same shader under Low and High. The table counts changed HDR pixels. The source four-path marker was set on all four High draws. Hardware depth, linear scene distance and focus distance remained byte-identical at every level. High query counts include all ray activity in the shader.

| Film time | Authored opaque instances drawn | Low pixels changed | High pixels changed | High shader queries |
| --- | ---: | ---: | ---: | ---: |
| 86 s | 40 | 32,430 | 32,430 | 342,118 |
| 105 s | 96 | 23,269 | 23,267 | 419,319 |
| 175 s | 134 | 46,248 | 46,245 | 396,197 |
| 250 s | 96 | 34,236 | 34,168 | 261,677 |

The test verifies exact seed replay at 105 seconds and confirms that a cached Low request cannot satisfy a new High request. Stale source identity and a full-scene request preserve the fallback. [M6 output](evidence/m6-scenes.txt). These larger packet scenes have no matched RTX captures in this test.

[`PathSampling.hpp`](PathSampling.hpp) prepares level, seed and optional evidence bits from a validated canonical Scene. It rejects jitter, split output, unsupported lighting and history modes. `scene-probe.py` builds a test harness against the production request and overlay. Both prefetch and draw apply the selected mode independently to the same source inputs. The draw checks the result against the stored scene key. The worker key contains all 160 Scene bytes, including path options. The test waits offscreen and makes no claim about real-time scheduling. Generated cities and vehicles may be hit as secondary geometry. Coverage remains partial, including missing birds, boats, dynamic physics, petals and deforming cloth. Full-scene tracing, glass and cutouts as primary path receivers, temporal accumulation, denoising, ray reconstruction, motion history, and presentation are outside these results. Seed variation uses source bit 17 without a history buffer. It demonstrates repeatability and variation only.

## Reproduce

Use the [original raster](../mac-film-shader-batch/) and [ray](../mac-film-ray-query/) shader outputs, including the orchid and `cut29` packets. Run from the repository root. The first command uses the dedicated wired Windows host for an offscreen D3D12 draw. It verifies shader provenance and the seven source texture hashes. It creates a new evidence directory and removes its private local and Windows build/readback files. The second command runs entirely on the Mac.

```sh
bash platform/mac-film-original-path/run-wired.sh /path/to/ray/out /path/to/raster/build /path/to/new-evidence
bash platform/mac-film-original-path/scene.sh /path/to/raster/build /path/to/ray/out
```

The [player and package](../mac-film-ray-player/) expose Off, Low, Medium and High only with optional native ray support. High uses a separate counter for each encoded command. The UI can confirm the original four-path marker only after that exact command successfully completes. The player keeps raster fallback while the matching ray scene is unavailable and retains practical-lit raster when those tables are active. A moving-camera temporal path still needs split guides, motion, history and cut/seek resets.
