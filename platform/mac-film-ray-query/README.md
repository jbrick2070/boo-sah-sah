# Original hardware ray queries on Metal and D3D12

The original SM 6.5 HLSL ray variants compile natively for M6 with the same DXC and SPIRV-Cross toolchain as the raster shader batch. All three fragment pipeline states were created using the eight source color formats and D32 depth. Two compute entry points exercise the original ray functions on real geometry. The player and shared graph are unchanged.

| Original entry | DXC configuration | Verified on Metal |
| --- | --- | --- |
| `PSMain` | `ps_6_5 -DM2_RT` | Native library and render pipeline state |
| `PSMain` | `ps_6_5 -DM2_RT -DBOO_ALPHA_CUTOUT=1` | Native library and render pipeline state |
| `PSSky` | `ps_6_5 -DM2_RT` | Native library and render pipeline state |
| `traceAmbientRay` | Compute driver includes original HLSL unchanged | Masked, forced-opaque nearest hit and distance |
| `traceShadow` | Compute driver includes original HLSL unchanged | Candidate triangles, interpolated source UV, source alpha sample and hit acceptance |

The compile probe uses DXC's [SPIR-V ray-query support](https://github.com/microsoft/DirectXShaderCompiler/blob/main/docs/SPIR-V.rst) and `-fspv-target-env=vulkan1.2`. SPIRV-Cross produces MSL 3.0 with native `intersection_query` operations. Apple describes render and compute traversal using [Metal acceleration structures](https://developer.apple.com/documentation/metal/ray-tracing-with-acceleration-structures?language=objc). This path requires no edits to the original shader. The run checks the device's compute and render ray-tracing capabilities separately. It also reflects the stage-specific resource slots, including the acceleration structure, and verifies shader source and compiler-output hashes before translation.

## Actual traversal comparison

Both GPUs receive the same 64 × 36 ray grid, finite distance, row-major world transform, indexed BMESH and original BC7 sRGB albedo/alpha slice including its mip chain. The two fixtures use the 175-second microbial submeshes and close diagnostic cameras from the existing shader batch. Each API builds its own triangle BLAS and one-instance TLAS. The geometry is marked nonopaque so the original candidate handler performs its mip-1, 0.44 alpha test. The ambient routine independently forces opaque traversal with its own ray interval. Setting the instance mask to 2 excludes the mesh from both source functions, which request mask 1.

| Material | Source triangles | Rays | Geometry hits on each GPU | Accepted shadow hits on each GPU | Geometry rays with no accepted alpha hit |
| --- | ---: | ---: | ---: | ---: | ---: |
| 29 | 7,920 | 2,304 | 340 | 332 | 8 |
| 36 | 17,656 | 2,304 | 132 | 94 | 38 |

Across the two materials, the hit and shadow masks agreed pixel-for-pixel between the Apple M6 and GeForce RTX 5080 Laptop GPU. Every ray missed when its mask excluded the instance. Maximum absolute error in the ambient routine's normalized distance weight between GPUs was `1.20e-7`. A separate double-precision CPU triangle loop agreed with both GPU geometry masks.

[Measured output](evidence/comparison.json) and [coverage comparison](evidence/ray-coverage.png). The image's top and bottom rows represent materials 29 and 36. Metal appears on the left and D3D12 on the right. Teal means an accepted shadow hit, amber means a geometry hit with no accepted alpha hit, and navy means no geometry hit.

## Reproduce

The complete command requires the prior [raster batch](../mac-film-shader-batch/README.md)'s build directory with the converted vertex library and exported `cut29` and `cut36` geometry, Xcode/Metal, SPIRV-Cross, and the configured dedicated Ethernet link to the Windows DXC/D3D12 host. It builds into fresh temporary directories and leaves its Mac evidence path in the output.

```sh
bash platform/mac-film-ray-query/run-wired.sh <raster-batch-build-dir>
```

With no argument the runner only converts the five shader entries. To rerun the Metal draws and CPU oracle from a retained ray work directory, use `bash platform/mac-film-ray-query/verify-metal.sh <ray-work-dir> <raster-batch-build-dir>`. The measured tool versions were DXC 1.10.2611.19, SPIRV-Cross 1.4.363.0 and Apple Metal 32023.922.

The compute drivers execute the exact two source functions. These checks do not execute full fragment shading, compare seven-act images, exercise glass-mask rays, validate multi-instance user IDs, measure dynamic AS update cost, run a denoiser or establish playback performance. The next useful fixture can bind this tested TLAS, the original practical lights and textures, and all eight output targets to the converted fragment stage, then compare matched D3D12 and Metal output with rays enabled and disabled.
