# BOO SAH SAH for Mac: scope and build guide

Status 2026-12-11. Branch `mac-port` (from release 2.4.2.0, commit e4e70db). The Mac checkout is `~/boo-sah-sah/mac-port`, and the source of truth is `D:\boo-sah-sah\mac-port-source` on the 5080.

## 1. What the Mac version is

It is **a native Metal player for the film, not a port of the Windows app.** The Windows build shows off NVIDIA and Intel hardware (DXR, DLSS, Reflex, CUDA, PhysX GPU, the OpenVINO NPU). A Mac has none of that, so the Mac version shows the same film on Apple hardware and labels each technology honestly.

| Ship on Mac (v1) | Later (v1.x) | Not on Mac |
|---|---|---|
| All 7 acts of the 6-min film (`assets/cues/film_360s.json`), Family and Midnight editions | Metal compute particles (replacing the CUDA solo) | DLSS, Streamline frame generation, NRD |
| Raster, 6-level HDR bloom, Sanctuary grade, halation, grain | Froxel fog as Metal compute | Reflex (Low Latency and Frame Warp) |
| Procedural score through CoreAudio (48 kHz clock drives playback) | Codec "Signal Hijack" via VideoToolbox | Live PhysX: play the baked `.bphys` files instead |
| SIREN neural caustics: Metal 4 tensors on Apple GPU family 10+, scalar fallback | Syphon clean feed (replacing Spout2) | NvFlow smoke |
| Baked physics playback (`src/core/baked_physics.cpp`) | Core ML "Madame N" director (optional) | OpenVINO NPU director: use `ScriptedDirector` |
| Scripted director (`src/inference/scripted_director.cpp`) | Metal ray tracing beyond the probe | Explore studio, Win32 HUD, benchmark suite, MSIX/Store, XInput |
| MetalFX upscaling to fit the GPU budget | | Webcam and Media Foundation |
| Technologies panel (Cmd-T) that says "Apple equivalent" or "Windows only" per row | | |

The authored birds must stay bit-identical in their places and flights (black kites in Taipei, great egrets elsewhere, `src/render/bird_flight.hpp`). They are the hidden narrative.

## 2. What already works (verified today on the M6)

The Swift + Metal prototype in `platform/mac-taipei/` builds and runs from the synced tree:

```bash
cd ~/boo-sah-sah/mac-port/platform/mac-taipei && bash build.sh
```

- Build: clean. The only warnings are unused variables in SPIRV-Cross output.
- Tech report: Metal RT probe "GPU verified", SIREN caustics "Active" (CPU reference error ≤ 0.0003), bloom and compositing "Active", MetalFX "Available". Path tracing, particles, NPU, codec round trip and Spout are "Awaiting port".
- Performance: `--profile 1440` gives 2560×1440 at median 11.06 ms and p95 13.69 ms (neural caustics on). That is inside 60 Hz. The README's figure was p95 10.54 ms, so this machine was probably busy during my run.
- Image match: t=30 s at 960×540 against the 5080's `taipei-30.png` gives **PSNR 26.1 dB, SSIM 0.884**. This is the baseline, not a pass mark: grain and noise differ by design. Each act gets its own threshold from its first accepted build.

Toolchain on this Mac: macOS 27.2.1, Xcode 27.2, Metal toolchain 32023.922, `spirv-cross` and `cmake` from Homebrew. Ninja is not installed, and nothing needs it yet.

## 3. Architecture decision

**Grow the Swift preview into the player. Do not add a Metal backend to the D3D12 renderer.**

- `trilogy_renderer.cpp` and `d3d12_context.cpp` are deeply D3D12-coupled. Abstracting them would touch the Windows app, which is risky for the shipping product and expensive in tokens.
- The preview already shares the neutral C++ through `PreviewBridging.h`. Extend that list rather than forking logic.
- **Neutral C++ to reuse:** `src/render/{bmesh,btex,city_modules,m1_scene}.cpp`, `src/core/{json,baked_physics,health}.cpp`, `src/inference/scripted_director.cpp`, `src/audio/{engine,audio_reactive}.cpp`, and the headers `bird_flight.hpp`, `siren_weights.hpp` and `m1_post.hpp`.
- **Small Win32 uses to guard with `#ifdef _WIN32` when needed:** `src/core/{cues,clock,logging}.cpp`. Guard them, don't rewrite them.
- **Rule:** any change to shared C++ must leave the Windows build and `windows-ci.yml` green.

## 4. Shader pipeline (single HLSL source)

HLSL stays the only source. It goes through DXC (`-spirv`), then `spirv-cross --msl`, then `xcrun metal`, then `metallib`.

- Today the `.spv` files are made on Windows by `platform/mac-taipei/compile-shaders.ps1`, and they sit in the git-ignored `.build/`. **A fresh clone will not build.** Fix this first. Pick one:
  1. **(Recommended)** Add `fetch-spv.sh`. It runs `compile-shaders.ps1` on the 5080 over SSH and copies the `.spv` files into `.build/` with scp, one command and about 1 s on the cable.
  2. Commit the `.spv` files under `platform/mac-taipei/spv/`. This is simple, but the files can drift from the HLSL.
  3. Install DXC on the Mac. That is unscripted, so check that it builds and matches the Windows DXC version before relying on it.
- The 7 stages proven so far are fullscreen, tensor, scene, bloom-down, bloom-up, composite-vertex and composite-fragment.
- Not proven yet: `m2_mesh`, `m2_facade_ps`, `froxel_fog` and `neural_rendering`. DXR `RayQuery` will not cross-compile. Any act that needs it gets a raster path, or a hand-written MSL ray query later.

## 5. Milestones and acceptance tests

Every milestone ends with a numeric check. Nobody judges screenshots by eye unless a check fails.

| # | Milestone | Done when |
|---|---|---|
| M0 | Reproducible build | Fresh clone + `fetch-spv.sh` + `build.sh` succeeds. `--technologies` matches §2. |
| M1 | Cue-driven player | The app reads `film_360s.json` (not a hard-coded 60 s loop). Taipei plays at its real place in the film. Play, pause and scrub follow the audio clock. |
| M2 | Acts 2–7, raster | Each act's `.bmesh`/`.btex` loads (BC5/BC7 work on Apple Silicon). Frames at 4 timecodes per act score at or above that act's threshold against 5080 references. Birds are bit-identical with grain off. |
| M3 | Editions + baked physics | Family and Midnight editions both play. Baked `.bphys` tracks (winch, iris gears, Taipei 101 damper, canopy cloth) play back. |
| M4 | Budget | p95 ≤ 16.6 ms at 1440p on the M6 for the whole film, with MetalFX filling in where needed. Older GPUs (below family 10) run the scalar caustics at 1080p. |
| M5 | Honest labels | The Technologies panel and README Mac section list every Windows-only engine as such, with no fake substitutes. |
| M6 | Ship | Universal or arm64 `.app`, signed with Developer ID and notarized. Assets are SHA-256-checked against `manifest.json`. The duplicate `.mp3` set is dropped. |

**Pixel references:** render the 5080 references once per act at the same timecodes, flags, resolution, grain and seed, and store them under `tests/mac-ref/`. Compare with:

```bash
ffmpeg -hide_banner -i mac.png -i pc.png -lavfi "psnr;[0][1]ssim" -f null - 2>&1 | grep -E 'PSNR|SSIM'
```

## 6. Distribution

- **Signing and notarization** need your Apple Developer account. That is your step: Claude can script `codesign` and `notarytool`, but you enter the credentials.
- Size is about 390 MB of assets. Dropping the `.mp3` duplicates saves a little, since the film uses the procedural score.
- Check `LICENSES.md` and `LICENSE-ASSETS.md`. The NVIDIA NRD notice doesn't apply to a Mac build that leaves NRD out, but the Poly Haven CC0 and third-party notices still ship.
- Mac App Store is optional and later. Start with a direct download.

## 7. Risks

1. The larger shaders may not survive DXC → SPIR-V → MSL. Mitigation: prove one stage per act early (M2), and raster-only fallbacks are acceptable.
2. Seven acts in Swift could drift from the Windows scene logic. Mitigation: share neutral C++, and keep scene code out of Swift.
3. Metal 4 tensors need macOS 26+ and Apple GPU family 10+, so older Macs only get scalar caustics.
4. There is no automated Mac test yet. Mitigation: M0 adds a `make check` that runs `--technologies`, `--profile` and the PSNR/SSIM script.
5. Windows regressions from guarding shared C++. Mitigation: the Windows build and CI run on every shared-file change.

## 8. Working cheaply (tokens)

- Run one fresh session per milestone, and have each start by reading only this file and `MAC_PORT_PLAN.md`.
- Filter build logs: `bash build.sh 2>&1 | grep -E 'error|fatal' | head -30`.
- Compare images with ffmpeg numbers. Open a PNG only when a check fails.
- Use cheaper scout agents for code surveys and keep the main model for decisions and edits. That is how this guide was written.
- PC work: one batched SSH script per call. Mac: use the ControlMaster settings in CLAUDE.md.
