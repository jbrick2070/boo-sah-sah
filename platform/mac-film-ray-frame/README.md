# Ray-traced fragment framebuffer comparison

This offscreen fixture executes the original `PSMain` ray shader, its alpha-cutout variant and `PSSky` on Apple M6 and native D3D12 on a GeForce RTX 5080 Laptop GPU. It reads all eight source render targets and hardware depth at 320 × 180. Nothing is linked into the player.

**What went through the GPU.** The first frame uses the eleven source orchid packets and authored 105-second camera from the [raster batch](../mac-film-shader-batch/README.md). This includes opaque and glass submeshes in the original ray material shader. The other two use the 175-second source foliage submeshes, materials 29 and 36, with their diagnostic cameras. Both GPUs receive identical geometry, indexes, draw order, camera bytes, scene flags and transforms. All seven source BTEX files are verified against each other by SHA-256. The tensor and practical-light inputs are neutral on both devices.

Each submesh has one indexed triangle BLAS. Its TLAS instance uses the exported world transform and its actual packet index as the shader-visible instance ID. Opaque geometry uses mask 1 and transmissive geometry mask 2. Only materials 29 and 36 allow alpha candidate tests. The negative control sets every ray mask to zero while keeping the raster draw list, materials, camera and buffers unchanged.

The pass sequence matters. Both backends draw the solid or original alpha-tested depth prepass, then shade with depth-equal and no depth writes, and finally draw the far-depth original sky. An initial test exposed why the prepass is needed: the original early-depth fragment stage could update D32 before discarding a leaf, preventing the sky from filling the discarded pixels. The final harness requires every pixel to contain valid scene distance and checks both devices' foliage D32 images against their independently retained raster prepasses byte-for-byte.

## Measured output

The HDR figures below are absolute errors across RGB channels on pixels where both GPUs drew geometry. The ray-mask control counts pixels where the mean absolute RGB change exceeded 0.001. The sky and all shader guides are measured separately in the [comparison data](evidence/comparison.json).

| Frame | Covered pixels, M6 / RTX | Coverage mismatch | HDR error, mean / p99 / max | Pixels affected by ray hits, M6 / RTX |
| --- | ---: | ---: | ---: | ---: |
| Orchid, 105 s | 3,729 / 3,729 | 0 | 0.000372 / 0.00391 / 0.0231 | 3,448 / 3,445 |
| Foliage 29 | 8,355 / 8,357 | 6 | 0.000501 / 0.00470 / 0.1239 | 401 / 402 |
| Foliage 36 | 2,581 / 2,581 | 24 | 0.001180 / 0.00946 / 0.1026 | 678 / 678 |

The three sky backgrounds changed at 73, 123 and 228 pixels on each GPU when toggling ray visibility, exercising the sky shader's light-shaft shadow queries. On the foliage frames, both APIs exactly reproduced their prior raster cutout D32 images. The 6 and 24 cross-API coverage disagreements were already present in those prepasses.

[Frame comparison](evidence/ray-frame-comparison.png). From left to right the columns show masked M6, ray-enabled M6 and ray-enabled D3D12. Rows follow the table and share one fixed tone map. Under the source split-output mode, target 0 is the color passed into the denoiser workflow. It does not include a full denoised/composited film frame.

| Target | Native output and comparison |
| --- | --- |
| 0 | Linear RGBA16F HDR. Compare foreground RGB and sky RGB separately. |
| 1 | R32F linear scene distance. Check the foreground mask against D32. |
| 2 | RGBA16F world normal and roughness. Measure all four channels. |
| 3, 4 | RGBA16F diffuse and specular radiance. Measure RGB separately from alpha, which carries secondary-hit distance. |
| 5 | RGBA32Uint modulation and view-space depth. Decode the six binary16 values and binary32 depth, and compare the resolve-protection bit separately. |
| 6 | RGBA16F world motion. These static captures produce zero on both devices. Animated motion vectors are untested. |
| 7 | R32F focus distance. Check all foreground samples and the 3,200-unit sky distance. |

The source's expected sky constants are asserted for every auxiliary target. The M6 and RTX images are not pixel-identical. A few foliage differences are much larger than the aggregate figures: the maximum normal/roughness component difference was 1.87 on material 36, and the maximum specular radiance component difference was 0.753 on material 29. On pixels where both devices rasterized geometry, the largest material-36 primary distance difference was 0.446 scene units. These outliers remain visible in the JSON.

## Reproduce

Prepare a [ray shader output directory](../mac-film-ray-query/README.md) and its originating complete raster batch. The raster batch must include its D3D12 cutout depth captures. The command below runs Metal locally, draws D3D12 through the configured dedicated Ethernet link, compares every target and prints the evidence directory.

```sh
bash platform/mac-film-ray-frame/run-wired.sh <ray-work-dir>/out <raster-work-dir>/build
```

The D3D12 runner reuses the raster fixture's checked texture upload, samplers, vertex constants and GPU readback. The temporary generated C++ source adds the actual acceleration structure, source RT pixel stages and required pass state. Generation checks its source anchors before applying changes. The Metal fixture binds the converted fragment resources by reflected name. Both paths set the source split-denoiser-output bit, use static geometry, and exclude temporal history, a denoiser and postprocessing. Full-film parity, ray reconstruction, dynamic AS updates, path-traced convergence and playback performance are unverified.

Raw target files stay out of Git. A successful run deletes its raw framebuffer files by default. Set `BOO_KEEP_RAY_FRAME_RAW=1` to keep those files in its private temporary work directory for investigating outliers.
