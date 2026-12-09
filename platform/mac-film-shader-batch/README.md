# Full-film raster shader batch pilot

This isolated check compiles eight raster stage variants from complete, unmodified upstream HLSL files with their profiles and defines from the Windows CMake build. The Windows compiler consumes a copy of this checkout's shader directory. No player is launched or modified.

## Run

On the wired Mac used for this port, run `bash platform/mac-film-shader-batch/run-wired.sh`. The wrapper checks the direct link and uses one multiplexed, key-only SSH connection bound to en0 / 10.55.0.2 and the pinned Windows address 10.55.0.1. It creates a unique temporary Windows compilation directory and removes it on exit. Local evidence is kept at the printed temporary path. The Mac requires Python 3.9+, SPIRV-Cross, and the Apple Metal and Swift compilers. The script uses the existing SPIR-V-capable DXC on Windows. The comparison additionally uses the existing Windows Visual C++ Build Tools and the hardware D3D12 adapter. It neither installs software nor needs an interactive desktop.

To run manually, put `stages.json` and `compile.ps1` together on the compiler host and supply this checkout’s shader directory as shown below.

```powershell
./compile.ps1 -Dxc <path-to-SPIR-V-capable-dxc.exe> -Shaders <assets/shaders> -Output <output-folder>
```

Copy the output folder back to the Mac. Run `python3 platform/mac-film-shader-batch/verify.py <output-folder> <local-build-folder>`. The verifier checks SHA-256 hashes for all upstream shader inputs, the stage manifest, and each SPIR-V binary before translating. Local output contains intermediate reflection JSON, MSL, AIR, linked libraries, a compact stage-specific `metal-bindings.json`, and the fixture executable. Generated shaders and binaries are intentionally outside source control.

## Sky and shader conversion

On 2026-12-08, DXC 1.10.2611.19, SPIRV-Cross 1.4.363.0 and Apple metalfe 32023.922.4 compiled VSSky, PSSky, VSMain and PSMain. The full sky and mesh render pipeline states both linked. PSSky generated two harmless unused-variable compiler warnings. Each stage uses disjoint resource class ranges within spaces 0 and 1. Reflection checks for collisions and verifies the upstream Scene (160 bytes) and Draw (20 bytes) member offsets when present. Both pixel shaders write HDR color to 0, scene distance to 1 and depth-of-field distance to 7. Compact resource slots differ per Metal stage. The fixture takes slots by name from the generated binding map.

The fixture rendered four 320×180 sky frames. At 295.5, 298.0 and 300.5 seconds it compared the complete sky entry against the previously extracted `mac-film-orbital/orbital.metal` entry with identical time, viewport and motion settings. RGB mean absolute errors were 0.000000746, 0.000000755 and 0.000000792 in linear HDR. The 99th-percentile error was zero for all three. Maximum absolute error was 0.000977. Both distance targets returned 3200 at every pixel. A fourth draw exercised the non-orbital sky branch using synthetic textures and verified finite, varying color and distance coverage.

## Original mesh drawn on M6 and RTX 5080 Laptop GPU

The fixed test shot is the Family hero orchid at 105 seconds and 320×180. The portable scene evaluator supplies all 11 hero packets with their original BMESH indices, material and part IDs, and animated transforms. The fixture uses the source film camera and the upstream 160-byte Scene, 20-byte Draw, and 112-byte instance layouts. It draws 34,156 original triangles through the full VSMain and PSMain. All seven source BTEX assets are bound with original formats and mip chains. The Windows run checks their SHA-256 against the Mac copies. A zero tensor and disabled practical-light and optional quality paths make the inputs deterministic.

The mesh renders offscreen on the M6 first. The wired script copies its geometry and scene, instance, and draw selection data to Windows. The D3D12 runner compiles the same source into native DXIL, binds the matching maps and raster state, and draws the exact packet there. Raw linear HDR RGB, scene distance, and depth-of-field distance are compared before postprocessing. The [stored comparison](evidence/mesh-comparison.json) records one run with DXC 1.10.2611.19, SPIRV-Cross 1.4.363.0 and Apple metalfe 32023.922.4.

| Measurement | Result |
| --- | ---: |
| Visible pixels on each GPU | 3,729 |
| Pixels where geometry coverage disagrees | 0 |
| Mean / p99 / max absolute linear HDR RGB difference on covered pixels | 0.000286 / 0.00281 / 0.02295 |
| Mean / p99 / max scene-distance difference | 0.00000235 / 0.0000353 / 0.00201 |
| CPU ray checks on covered Metal pixels | 76, max error 0.000196 scene units |
| Pixels changed by replacing original material IDs in the albedo diagnostic | 3,729, with identical distance |

Both backends returned identical scene and depth-of-field distance within each individual draw. The Metal negative draw returned only the clear value. Two repeated beauty draws matched exactly. The image below shows M6 on the left and D3D12 on the right with the same diagnostic tone mapping. The cropped blossom is the result of retaining the authored camera while isolating the hero.

![Original orchid rendered with Metal on the left and D3D12 on the right](evidence/orchid-m6-left-d3d-right.png)

This verifies one original mesh through the shared raster family. Both fixtures use two-sided draws, neutral tensor input, neutral sampler LOD bias and the ordinary opaque shader across all eleven submeshes, including glass-class materials. The separate glass fixture below verifies raster refraction on selected geometry. Full scene lighting, glass interaction throughout the film and dynamic neural inputs still need verification. This capture does not establish full-scene parity or sustained performance.

## Variants and the next batch

The cutout and depth-cutout entries now draw two original sanctuary foliage batches from part 224. The source evaluator provides the transforms at 175 seconds. The fixture places a diagnostic camera near each batch so both the leaf interior and the gaps are measurable. Vertices, indices, UVs, material IDs, mip chains, texture formats and anisotropic sampling are supplied identically. Each backend first draws the source depth-only alpha test into a cleared D32 surface, then draws the full alpha-tested material with depth equal and writes disabled. Both stages use the source shader's 0.44 alpha threshold. The verifier reads the hardware depth surface independently and requires the prepass mask and shaded coverage to agree **at every pixel on each backend**.

| Original material | M6 covered / discarded versus opaque | Windows covered | Coverage intersection over union | Covered RGB mean error | Covered depth p99 / maximum, scene units |
| --- | ---: | ---: | ---: | ---: | ---: |
| Calathea, 29 (7,920 triangles) | 8,355 / 220 | 8,357 | 99.93% | 0.000823 | 0.00000095 / 0.459 |
| Fern, 36 (17,656 triangles) | 2,581 / 832 | 2,581 | 99.07% | 0.00201 | 0.00193 / 0.446 |

Six mask pixels differed on the Calathea and 24 on the fern. At a small number of shared pixels the two devices selected surfaces at different depths. This produces much larger maximum errors than the p99 values. The observed results establish similar coverage on this fixture and do not establish identical alpha decisions at every edge. The [Calathea comparison](evidence/cut29-comparison.json) and [fern comparison](evidence/cut36-comparison.json) include both full shared-mask statistics and color on depth-matched surfaces.

![Calathea draw on M6 and D3D12](evidence/cut29-m6-left-d3d-right.png)
![Fern draw on M6 and D3D12](evidence/cut36-m6-left-d3d-right.png)

## Story-synced media façades

The same comparison now draws an original display and bezel for each city using the source `buildCityMediaFacades` constructor. It uses the first CRC-validated mount from each authored city BMESH, the original city-to-world placement, and the seed fields for cue mode, fade, aspect and phase. The comparison uses close oblique diagnostic cameras to make both materials measurable. A solid depth prepass precedes the source `PSMediaFacade` color pass with depth equal and writes disabled. The default raster mode has eight color attachments, including unsigned-integer attachment 5. The test separately reads hardware depth and all eight outputs.

| City and source cue | Covered pixels, both GPUs | Pixels changed when enabling emission on M6 | Mean / maximum covered linear HDR RGB error |
| --- | ---: | ---: | ---: |
| [Shanghai, 85s](evidence/facade0-comparison.json) | 23,338 | 20,570 | 0.0000101 / 0.000488 |
| [Shenzhen, 250s](evidence/facade1-comparison.json) | 22,964 | 19,520 | 0.0000128 / 0.000977 |
| [Taipei, 280s](evidence/facade2-comparison.json) | 24,779 | 20,276 | 0.0000143 / 0.00654 |

Coverage masks matched exactly for all three. The diffuse and specular auxiliary targets, packed emissive sentinel, and zero world motion matched exactly on common pixels. The maximum normal/roughness difference for matching materials was 0.000488. At one Taipei silhouette pixel the RTX chose bezel and the M6 chose display. The maximum raw normal difference there was 1.080, recorded in the full metrics. The comparison checks any material disagreement against its local material or silhouette boundary and retains its contribution to the unfiltered RGB and distance results. It does not assume the classification is identical everywhere.

[Shanghai images](evidence/facade0-m6-left-d3d-right.png) · [Shenzhen images](evidence/facade1-m6-left-d3d-right.png) · [Taipei images](evidence/facade2-m6-left-d3d-right.png). M6 is on the left and D3D12 on the right. The existing player and its normal cameras are unchanged. These checks cover the ordinary raster cue modes with neutral audio. They do not measure playback performance, establish the full scene's occlusion, or validate ray-reconstruction auxiliary values.

## Raster glass and transparent focus

The glass fixture runs the original `PSGlass` in two cases. The first uses the hero orchid's curved glass (materials 3 and 4) at the authored 105-second camera. The second uses flat window material 40 and the matching opaque window frame from dawn part 237 at 350 seconds. The pane uses a close diagnostic camera directed along the normal of a source triangle so the pane covers enough pixels to measure. Foliage, other actors, and the rest of the full city or room are excluded.

Both native GPU paths encode the same sequence.

1. Separate materials 3, 4, 18, 35, and 40 from the ordinary opaque list, preserving draw order. Submit the solid depth prepass and the opaque color pass with a depth-equal test.
2. Draw the original full sky at far depth without writing hardware depth. Copy the complete pre-glass RGBA16F color and R32F linear scene distance into separate snapshot textures.
3. Draw the original curved or flat glass batches against the preserved D32 attachment, with back-face culling, a less-or-equal depth comparison, and depth writes enabled. The measured cases use the full-frame copy and share one snapshot across all glass batches.
4. Replay the exact Mac snapshot bytes on D3D12 as a separate comparison. A rejection control on both devices replaces the sampled distance with zero while retaining the same HDR input. This forces the original shader to reject a foreground sample.

| Case | Glass-covered pixels on each GPU | Over original opaque geometry | Mean / max RGB error with native snapshots | Mean / max RGB error with identical snapshots |
| --- | ---: | ---: | ---: | ---: |
| [Curved orchid](evidence/glass-comparison.json) | 3,252 | 57 | 0.000143 / 0.00537 | 0.000142 / 0.00537 |
| [Flat dawn window](evidence/pane-comparison.json) | 46,080 | 180 | 0.0000189 / 0.00781 | 0.000000099 / 0.00391 |

Geometry coverage matched exactly for both cases. On every one of the 46,080 flat-pane pixels, depth of field used the copied background distance on both native paths. The identical-snapshot D3D12 replay also used the supplied background distance at those pixels. With the invalid near-distance control, both GPUs used the pane surface for focus. The control changed visible color on 3,091 M6 / 3,088 D3D12 orchid pixels, and 10,920 / 11,038 window pixels under the stated threshold. The test also checks that pixels with unmodified geometry retain their original opaque/sky RGB exactly.

[Curved glass comparison](evidence/glass-snapshot-m6-d3d.png) · [Flat pane comparison](evidence/pane-snapshot-m6-d3d.png). Each strip shows the pre-glass M6 scene, the M6 result, and the native D3D12 result with the same diagnostic tone map.

The two measurements above cover the orchid and window draws at ordinary raster quality. The additional glass cases below cover the other material IDs, Shanghai two-sided rendering and regional snapshots. Whole-scene overlap, ray-traced transmission and presentation performance remain unverified.

The compact stage-specific resource map comes from the generated Metal source. The manifest supports multiple variants of a shared HLSL entry using unique names and preprocessor defines. Treat any new input or output layout as an explicit ABI change. Generated shader binaries are temporary. Only diagnostic comparison images and metrics are checked in.


## Canopy, crystal, two-sided glass and cropped snapshots

Four further 320 × 180 fixtures use source mesh data and poses, with close diagnostic cameras. They isolate Shenzhen aircraft part 100 at 250 s, dawn part 233 at 350 s, and the police cabin at 86 s. The police cabin is generated by the shared Windows `buildShanghaiPoliceHelicopter` function. The dawn case omits material 4 to isolate material 35. All fixtures otherwise retain the selected assembly's solid submeshes as occluders.

| Assembly and comparison strip | Glass material | Glass pixels on each GPU | Snapshot pixels copied out of 57,600 | Mean / max HDR RGB error with identical snapshots |
| --- | ---: | ---: | ---: | ---: |
| [Shenzhen canopy](evidence/canopy-snapshot-m6-d3d.png) | 18 | 1,193 | 11,097 | 0.0000650 / 0.02197 |
| [Dawn crystal](evidence/crystal-snapshot-m6-d3d.png) | 35 | 9,504 | 28,260 | 0.0000937 / 0.02344 |
| [Shanghai police exterior](evidence/police-snapshot-m6-d3d.png) | 18 | 6,299 | 31,968 | 0.00000115 / 0.00073 |
| [Shanghai police interior](evidence/policeInside-snapshot-m6-d3d.png) | 18 | 57,600 | 57,600 | 0.00000676 / 0.00061 |

All four glass coverage masks agreed pixel for pixel across Metal and D3D12. Switching the police glazing to back-face culling changed zero depth pixels from outside, then changed all 57,600 pixels from inside on both GPUs. The two views distinguish merely setting the cull mode from exercising the back-face path.

The crop helper projects each glass submesh's eight local bounding-box corners through its actual placement and camera, applies source jitter, pads each edge by `ceil(0.114 × height) + 2`, and keeps the full frame for invalid or near-plane bounds or a rectangle above 60% of the frame. The interior police view took the full-frame fallback. The Mac exports the chosen rectangle so the Windows runner can issue the identical region copy. Each cropped run pre-fills its snapshots with deliberately different HDR and depth outside the rectangle. Every final HDR RGB value, linear distance, focus distance and hardware depth matched its full-copy control on each GPU. No timing or speedup was measured.

Run `bash platform/mac-film-shader-batch/run-wired.sh` to reproduce the Metal render, native Windows render, identical-snapshot replay, rejected-depth control, cropped render and police culling controls. The [per-case metrics](evidence/extended-glass-comparison.json) include coverage, depth and color errors. Each image strip shows pre-glass Metal, final Metal and final D3D12. The partial experimental graph has separate routing and acceptance checks.
