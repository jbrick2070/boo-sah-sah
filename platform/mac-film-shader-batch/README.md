# Full-film raster shader batch pilot

This isolated check compiles four **complete, unmodified** shader entries in `assets/shaders/m2_mesh.hlsl` with their raster profiles from the Windows CMake build. The Windows compiler consumes a copy of this checkout's shader directory. No player is launched or modified.

## Run

On the wired Mac used for this port, run `bash platform/mac-film-shader-batch/run-wired.sh`. The wrapper checks the direct link and uses one multiplexed, key-only SSH connection bound to en0 / 10.55.0.2 and the pinned Windows address 10.55.0.1. It creates a unique temporary Windows compilation directory and removes it on exit. Local evidence is kept at the printed temporary path. The Mac requires Python 3.9+, SPIRV-Cross, and the Apple Metal and Swift compilers. The script uses the existing SPIR-V-capable DXC on Windows; it neither installs software nor needs an interactive desktop.

To run manually, put `stages.json` and `compile.ps1` together on the compiler host and pass this exact checkout's shader directory:

```powershell
./compile.ps1 -Dxc <path-to-SPIR-V-capable-dxc.exe> -Shaders <assets/shaders> -Output <output-folder>
```

Copy the output folder back to the Mac. Run `python3 platform/mac-film-shader-batch/verify.py <output-folder> <local-build-folder>`. The verifier checks SHA-256 hashes for all upstream shader inputs, the stage manifest, and each SPIR-V binary before translating. Local output contains intermediate reflection JSON, MSL, AIR, linked libraries, a compact stage-specific `metal-bindings.json`, and the fixture executable. Generated shaders and binaries are intentionally outside source control.

## What passed on M6

On 2026-12-08, DXC 1.10.2611.19, SPIRV-Cross 1.4.363.0 and Apple metalfe 32023.922.4 compiled VSSky, PSSky, VSMain and PSMain. The full sky and mesh render pipeline states both linked. PSSky generated two harmless unused-variable compiler warnings. Each stage uses disjoint resource class ranges within spaces 0 and 1; reflection checks for collisions and verifies the upstream Scene (160 bytes) and Draw (20 bytes) member offsets when present. Both pixel shaders write HDR color to 0, scene distance to 1 and depth-of-field distance to 7. Compact resource slots differ per Metal stage; the fixture takes slots by name from the generated binding map.

The fixture rendered four 320×180 sky frames. At 295.5, 298.0 and 300.5 seconds it compared the complete sky entry against the previously extracted `mac-film-orbital/orbital.metal` entry with identical time, viewport and motion settings. RGB mean absolute errors were 0.000000746, 0.000000755 and 0.000000792 in linear HDR. The 99th-percentile error was zero for all three. Maximum absolute error was 0.000977. Both distance targets returned 3200 at every pixel. A fourth draw exercised the non-orbital sky branch using synthetic textures and verified finite, varying color and distance coverage.

These are native GPU draws and a comparison between two Mac implementations sharing upstream equations. The test does not draw an original mesh, compare against Windows pixels, establish production lighting or measure frame rate.

## Next batch

1. Add an original mesh fixture with the Windows instance/material IDs, exact transforms and original material maps. Use the stage-specific reflected binding table. Capture identical Windows raster inputs for the same draw, including HDR/depth outputs before post-processing. Keep the existing player path unchanged until that check passes.
2. Use optional `name` and `defines` in the stage manifest for the CMake depth/cutout, glass, and façade variants. Multiple variants can share a DXC entry. The verifier uses each unique manifest name as its Metal entry name. The four pilot entries already have distinct names. Extend the ABI/output checks for variants with different interfaces, particularly motion buffers or additional outputs. Each shader needs the matching pass state and texture inputs.
3. Share the CPU scene evaluator and instance packets across backends. Acceleration structures, inline ray queries, neural inputs and vendor runtime features require separate validation; the pilot ran only the SM 6.0 raster pipeline.
