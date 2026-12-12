# Spike C1 Result — Full-Film HLSL -> SPIR-V -> Metal 4.0 Pipeline

**Overall Verdict: GO** — All 12 new film shader stages compile via DXC (`-spirv`), transpile via `spirv-cross --msl`, compile with `xcrun metal -std=metal4.0 -c`, and link into `.build/film-spike.metallib`.

## Per-Stage Verdict

| Stage | Entry / Source | Verdict | Notes |
| --- | --- | --- | --- |
| `m2-mesh-vs` | `VSMain` (`m2_mesh.hlsl:3015`) | **GO** | Clean MSL + Metal 4.0 |
| `m2-depth-cutout-ps` | `PSDepthCutout` (`m2_mesh.hlsl:3122`) | **GO** | `-DBOO_DEPTH_CUTOUT_PS=1` |
| `m2-mesh-ps` | `PSMain` (`m2_mesh.hlsl:3199`) | **GO** | Clean MSL + Metal 4.0 |
| `m2-mesh-glass-ps` | `PSMain` -> `PSMainGlass` (`m2_mesh.hlsl:3199`) | **GO** | `-DBOO_GLASS_REFRACTION=1`; renamed for link |
| `m2-mesh-cutout-ps` | `PSMain` -> `PSMainCutout` (`m2_mesh.hlsl:3199`) | **GO** | `-DBOO_ALPHA_CUTOUT=1`; renamed for link |
| `m2-sky-vs` | `VSSky` (`m2_mesh.hlsl:4768`) | **GO** | Clean MSL + Metal 4.0 |
| `m2-sky-ps` | `PSSky` (`m2_mesh.hlsl:4787`) | **GO** | 2 harmless unused-var MSL warnings |
| `m2-facade-ps` | `PSMediaFacade` (`m2_facade_ps.hlsl:237`) | **GO** | Clean MSL + Metal 4.0 |
| `particles-compute` | `CSLiveParticlesSub` (`m1_taipei_slice.hlsl:5318`) | **GO** | Clean MSL + Metal 4.0 |
| `particles-vertex` | `VSLiveParticles` (`m1_taipei_slice.hlsl:5517`) | **GO** | 2 harmless unused-var MSL warnings |
| `particles-fragment` | `PSLiveParticles` (`m1_taipei_slice.hlsl:5727`) | **GO** | Clean MSL + Metal 4.0 |
| `present-fragment` | `PSPresentLetterboxHud` (`m1_taipei_slice.hlsl:5238`) | **GO** | Clean variant (`BOO_PRESENT_CLEAN`); 20 unused-var warnings |

## Blockers & Fixes

1. **Full-HUD `PSPresentLetterboxHud` DXC `-spirv` hang (`assets/shaders/m1_taipei_slice.hlsl:3304-5204`, `5238`):** Compiling without `BOO_PRESENT_CLEAN` stalls DXC SPIR-V codegen for 30+ CPU-minutes in the overlay-only HUD branches. **Fix:** Mirror Windows `m1_present_clean` (`CMakeLists.txt:231`) with `-DBOO_M1_PRESENT_PS -DBOO_PRESENT_CLEAN` (compiles in seconds; full 19-stage DXC run finishes in ~40 s). Verified in HLSL and compiled MSL that the clean variant **retains** `sampleShaderCodecSubstitute` (`assets/shaders/m1_taipei_slice.hlsl:2224`, called via `presentFilm` `:3096-3180` -> `sampleCodecView` `:3080-3088`). If overlay HUD is needed later, split it into `PSHudCache` + `PSPresentCached` (`:5209`).
2. **Duplicate `PSMain` symbol at `metallib` link (`assets/shaders/m2_mesh.hlsl:3199`):** `m2-mesh-ps`, `m2-mesh-glass-ps`, and `m2-mesh-cutout-ps` all export `PSMain`, causing `LLVM ERROR: multiple symbols ('PSMain')`. **Fix:** Rename variants during transpilation via `spirv-cross --rename-entry-point PSMain PSMainGlass frag` and `--rename-entry-point PSMain PSMainCutout frag` (applied in `spike-film-shaders.sh`; apply the same in `build.sh` when integrating).
3. **Vulkan descriptor shift collision (`assets/shaders/m2_mesh.hlsl:40-60`):** `m2_mesh.hlsl` binds `t0..t16+`, colliding with the old `-fvk-t-shift 16` / `-fvk-s-shift 32`. **Fix:** Widened shifts in `compile-shaders.ps1` to `-fvk-b-shift 0 0 -fvk-t-shift 32 0 -fvk-s-shift 64 0 -fvk-u-shift 96 0` (preview shaders unaffected since `spirv-cross --msl` remaps sequentially per resource class).

## Constant Buffer Layout Verdict

**MATCH (160 bytes / 40 dwords):** Reflected `cbuffer Scene` in `docs/shader-reflection/m2-mesh-vs.json` and `m2-mesh-ps.json` (`-fvk-use-dx-layout`) matches `struct SceneConstants` in `src/render/trilogy_renderer.cpp:274` (`static_assert(kSceneDwords == 40)`) at every member offset, with no 16-byte boundary straddling:
- `eye`(0), `fov`(12), `right`(16), `aspect`(28), `up`(32), `time`(44), `forward`(48), `reveal`(60), `width`(64), `height`(68), `act`(72), `canonical`(76), `daylight`/`day`(80), `pulse`(84), `showFlags`(88), `moodAccent`(92), `moodBloom`(96), `moodLight`(100), `moodCut`(104), `audioPacked`/`pad`(108), `sunOverrideDir`/`sunDir`(112), `sunOverrideScale`/`sunScale`(124), `accumFrame`(128), `interFlags`(132), `jitterNdc`/`jitter`(136), `courierLamp`(144).
- Generated MSL emits `packed_float3` for `vec3` fields, keeping exact 160-byte alignment on Metal.

## Changes Made

- `platform/mac-taipei/compile-shaders.ps1`: kept 12 new film stages and widened `-fvk-*-shift` flags; added 180 s per-stage `Start-Process` timeout (`TIMEOUT <stage>`, non-zero exit on timeout/failure); switched `present-fragment` to `BOO_M1_PRESENT_PS` + `BOO_PRESENT_CLEAN`.
- `platform/mac-taipei/spike-film-shaders.sh`: new script running `fetch-spv.sh`, `spirv-cross --msl`, `timeout 300 xcrun metal -std=metal4.0 -c`, and `xcrun metallib` into `.build/film-spike.metallib`.
- `docs/shader-reflection/*.json` (12 stages) and `docs/shader-reflection/README.md`.
- `docs/SPIKE_C1_RESULT.md` (this report).
