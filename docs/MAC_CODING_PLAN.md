# BOO SAH SAH: Mac coding plan and Windows Reflex tasks

Planner: Opus, 2026-12-11. Executors: Sonnet subagents or the `agy` CLI. Read `MAC_VERSION_GUIDE.md` first for the scope and design reasons. This file holds only the work.

## 0. How to run this plan

**Executors and where they run**

| Executor | Machine | Use for | State on 2026-12-11 |
|---|---|---|---|
| Sonnet subagent | Mac (this checkout) | Every Mac card | Working |
| `agy -p` | Mac `~/boo-sah-sah` | Mac cards (**preferred**) | **Working** (credits upgraded, retested 2026-12-11) |
| `agy -p` | 5080 `D:\boo-sah-sah` | W cards, A3 | **Not signed in for SSH sessions**: the user must run `agy` once in a terminal on the 5080 |
| Test rig | 4060 (MRKT, 10.55.0.3) | W5 Reflex on a second GPU | Available. GUI runs need an interactive scheduled task, deleted afterwards |

**agy model per card** (the user's routing, 2026-12-11: **Neon by default on the Mac, Hydrogen only for very easy cards**, Carbon for mathematically complex code):

| Model (`--model`) | Cards |
|---|---|
| `gemini-4-neon-high` | Default: A1, A2, A3, B1, B2, B3, D2, E1, W0–W4 |
| `gemini-4-hydrogen-medium` | Very easy only: F1 (label strings), G1 (packaging script), W5 (test-run script) |
| `gemini-4-carbon-high` | Maths-heavy: C0 (BC formats), C1–C6 (camera and shader maths), D1 (transforms). Use Neon to retry a card that fails twice. |

Command: `agy -p "$(cat prompt.txt)" --model <model> --print-timeout 20m > card.log 2>&1`. Give agy one narrow card per run: broad briefs hit its time limit.

**Rules for every card**
- **One card, one executor, one commit** on branch `mac-port`, with a message that starts `[card-id]`.
- **Return only** `git diff --stat`, the check output, and up to 5 lines of notes. No file dumps.
- **The planner (Opus) reviews** the diff of the touched files plus the check output, then approves the commit or sends back exact fixes.
- **Shared C++** (`src/`, `include/`) may change only behind `#ifdef _WIN32` / `__APPLE__` guards. Any card that touches shared C++ also needs W-BUILD on the 5080.
- **Never change:** bird flight data (`src/render/bird_flight.hpp`), committed `.bmesh`/`.bphys`/`.btex` files, or anything under `third_party/`.
- **Filter build output:** `2>&1 | grep -E 'error|fatal' | head -30`.

**Executor prompt template** (paste the card below it):

```
You are implementing one task card in /Users/jab/boo-sah-sah (git branch mac-port).
Read docs/MAC_VERSION_GUIDE.md §3–4 and the card below. Change only the files the card names
(new files allowed where it says). Run the card's Check. Commit with message "[<card-id>] <summary>".
Reply with: git diff --stat, the Check output, and up to 5 lines of notes. Do not paste file contents.
```

**Order and parallelism.** Cards on the same line can run at the same time. They touch different files and machines.

```
A1 ‖ A3 ‖ W0      →  A2      →  B1  →  B2  →  B3
C0  →  C1 ‖ C2 ‖ C3 ‖ C4 ‖ C5 ‖ C6   (each needs B2, C0)
D1 ‖ D2  →  E1  →  F1  →  G1 (user signs)
W1 → W2 → W3 → W4 → W5 (4060 test)
```

---

## A. Foundation

### A1: Reproducible shader inputs (Mac + 5080) · S · ✅ done 2026-12-11
- Note: the SPIR-V-capable DXC 1.10 is in the 5080's git-ignored `platform/mac-taipei/.build/platform-tools/dxc`. Back it up or script its download before cleaning that folder.
- **New file** `platform/mac-taipei/fetch-spv.sh`. It runs `compile-shaders.ps1` on the 5080 with `ssh jeffr@10.55.0.1 "powershell -File D:\boo-sah-sah\platform\mac-taipei\compile-shaders.ps1 -Dxc <path>"`, then copies `*.spv` into `.build/` with scp.
  - Find the DXC path on the 5080 once (search `D:\boo-sah-sah\build\dependencies` and the Windows SDK bin folders), and keep it in a variable at the top of the script.
  - The 5080 copy must first be synced from the Mac commit. Push with `git bundle`, or note in the script that the HLSL on both sides must match.
- **Edit** `platform/mac-taipei/README.md`: replace the manual `.spv` steps with `bash fetch-spv.sh && bash build.sh`.
- **Delete** the stale `platform/mac-taipei/{vertex,fragment}.spv` from git. They are old names that build.sh doesn't use.
- **Check:** `rm -rf .build && bash fetch-spv.sh && bash build.sh && ".build/Taipei Preview.app/Contents/MacOS/TaipeiPreview" --technologies | grep -c Active` must print ≥ 3.

### A2: One-command Mac check (Mac) · S · ✅ done 2026-12-11
- **New file** `platform/mac-taipei/check.sh`. It builds, then prints one compact table:
  - `--technologies` status per row.
  - `--profile 1440` median and p95.
  - For each `tests/mac-ref/<scene>-<tt>.png`: render the same time at 960×540 and run ffmpeg PSNR/SSIM against the reference and against `tests/mac-ref/thresholds.json`.
  - A final line `CHECK PASS` or `CHECK FAIL (n)`.
- Output stays at or under 40 lines. Exit non-zero on FAIL.
- **New file** `tests/mac-ref/thresholds.json`. Seed it with `{"taipei_intro-30": {"psnr": 25.5, "ssim": 0.87}}`, a little below today's baseline of 26.1 / 0.884.
- **Check:** `bash check.sh` ends with `CHECK PASS`.

### A3: Reference frames from Windows (5080) · M
- On the 5080, find the Windows app's fixed-time capture path. Look in `docs/m1_verification_report.md` and `docs/HARDWARE_VALIDATION_2026-11-13.md`, and grep `src/app/settings.cpp` for capture or screenshot flags. Use it to render each of the 7 scenes in `assets/cues/film_360s.json` at 4 timecodes: 10%, 35%, 60% and 85% of each scene's sample range.
  - Settings: 960×540, grain and dither off if a flag exists, fixed seed, Family edition, raster fallback path (`fallback_visual`), since the Mac has no DXR.
- Copy them to the Mac as `tests/mac-ref/<scene-id>-<seconds>.png`, plus `tests/mac-ref/README.md` listing the exact command and flags used.
- **Check:** 28 PNGs at 960×540 (`sips -g pixelWidth`).
- **Executor:** agy on the 5080 after sign-in. Otherwise a Sonnet subagent driving the 5080 over SSH with one batched script per call.

## B. Film player

### B1: Cue timeline (Mac, shared C++ read-only) · M
- **New files** `platform/mac-taipei/timeline.{h,cpp}`. They parse `assets/cues/film_360s.json` with the existing neutral `src/core/json.cpp`. Cue fields: `scenes[] {id, start_sample, end_sample, visual, fallback_visual, audio_section, reveal_sample, preferred_engine}`, plus `sample_rate`, `duration_samples`, `edition` and `seed`.
  - API: `boo_timeline_load(path)`, `boo_timeline_scene_at(sample) -> index`, `boo_timeline_scene_count()`, `boo_timeline_scene(i) -> struct`.
  - Add the header to `PreviewBridging.h`.
- **Edit** `build.sh`: compile `timeline.cpp` and `../../src/core/json.cpp`, and copy `assets/cues/film_360s.json` into the app's Resources.
- **Check:** a new `--timeline` CLI flag in `main.swift` prints the 7 scene ids with start and end seconds. The ids must match the JSON and the times must add up to 360 s.

### B2: Full-length playback (Mac) · M
- **One film-renderer entry point** `FilmRenderer.encode(cmd, target, filmSeconds)` (new `FilmRenderer.swift`), not a per-scene protocol. Until the renderer layers above land it draws the existing M1 content plus a scene-id and progress overlay taken from the timeline.
- **Edit** `main.swift` / `TaipeiPipeline.swift`: the render loop asks the timeline for the scene at the audio-clock sample and calls that scene. Loop at 360 s, not 60 s. The `capture <seconds>` CLI uses film time.
- **Check:** `TaipeiPreview 30 a.png` still meets the A2 threshold. `TaipeiPreview 200 b.png` renders the placeholder for the scene at 200 s. `check.sh` passes.

### B3: Transport and editions (Mac) · S · ✅ done 2026-12-11
- Space toggles play and pause. Left and Right scrub 5 s (Shift for 30 s). The number keys 1–7 jump to scenes. The audio clock stays the master.
- Editions: find how Windows picks Family or Midnight (grep `edition` in `src/core/cues.cpp` and `src/app/settings.cpp`) and mirror it with a `--edition family|midnight` flag plus a menu item.
- **Check:** `--timeline --edition midnight` prints the Midnight variant's differences. A manual run shows scrubbing keeps the audio in sync, within 1 frame by the HUD timecode.

## C. Acts

### C0: Mesh and texture loading (Mac, shared C++ read-only) · M
- Bridge the neutral `src/render/bmesh.cpp` and `btex.cpp` into the app.
- **New file** `platform/mac-taipei/Assets.swift`. It turns `.bmesh` into `MTLBuffer`s and `.btex` into `MTLTexture`s. DXGI 83 maps to `.bc5_rgUnorm`, 98/99 to `.bc7_rgbaUnorm`/`_srgb`, plus RGBA8, RGBA16F and RG11B10F. Use storage mode private and upload through a blit.
- Copy each scene's assets into Resources with build.sh, and verify SHA-256 against `assets/manifest.json` at load.
- **Check:** `--assets` prints every mesh and texture from manifest.json with its vertex or mip count, and `OK` for each hash.

### Film renderer cards (rewritten 2026-12-11 after the scout: see `FILM_RENDERER_MAP.md`)
All 7 scenes run through **one** raster pipeline (`m1_taipei_slice.cpp` 6.4k LOC, `trilogy_renderer.cpp` 4.6k, `m1_scene.cpp` 1k; HLSL `m2_mesh` 5.1k, `m1_taipei_slice` 5.9k, `m2_facade_ps` 0.3k). The scenes differ only in which meshes are active at which film time (`isPartActiveInShow`) plus three small deltas (live particles, codec substitute, orbital cutaway). Port it by layer, not by scene. No DXR or wave intrinsics outside `M2_RT`.

- **C1: cross-compile spike (Carbon, Mac + 5080) · M · ✅ GO 2026-12-11 (see `SPIKE_C1_RESULT.md`).** *(original brief follows)* With `M2_RT` undefined, push `m2_mesh.hlsl` (`VSMain`, `PSDepthCutout`, `PSMain`, `VSSky`, `PSSky`), `m2_facade_ps.hlsl` (`PSMediaFacade`) and every `m1_taipei_slice.hlsl` entry point that `recordCanonicalScenePass` uses (and the preview doesn't already compile) through `fetch-spv.sh` into a linked metallib. First grep those files for blockers: `ResourceDescriptorHeap`, `SamplerDescriptorHeap`, unbounded `Texture2D x[]`, `NonUniformResourceIndex`, `globallycoherent`, 16-bit types. Check `compile-shaders.ps1` for `-fvk-use-dx-layout`; without it DXC packs cbuffers with Vulkan rules and D3D12-packed C++ structs feed wrong constants silently. Check: the metallib links, and `docs/shader-reflection/*.txt` holds a committed `spirv-cross --reflect` dump (cbuffer member offsets and bindings) for every stage. Report each blocker with its HLSL line and proposed fix.
- **C0: assets (Carbon) · M · ✅ done 2026-12-11 (42 assets OK, `--assets`).** As written above. DXGI 83/98/99 map to BC5/BC7.
- **C2: DROPPED (user decision 2026-12-11: "I want the Mac port, least local files").** The Windows source stays untouched. Instead the film logic needed by the Mac renderer (per-frame `SceneConstants` builder, `isPartActiveInShow` and the draw/part tables, camera and reveal timing) is **re-implemented in Mac-only C++** under `platform/mac-taipei/film/` (`film_core.{h,cpp}`), ported function by function from `src/render/trilogy_renderer.cpp`, `m1_scene.cpp` and `m1_taipei_slice.cpp` with a `// from <file>:<line>` comment on each function. Drift is caught by the acceptance gate (the 28 reference frames in `tests/mac-ref/film`), not by shared headers.
- **Batching rule (the user's, 2026-12-11): group graphics work by shared tech and test once per batch.** Each batch = one agy run, one `check.sh` over **all** 28 references, one fix round. Never one test round per scene.
  - **Batch R, raster (Carbon), run as three narrow agy runs (a broad brief times out, as C1's first attempt did), then ONE `check.sh` over all references:**
    - **R-a ✅ done 2026-12-11, film core, no rendering:** `platform/mac-taipei/film/film_core.{h,cpp}`: copy verbatim (names kept, `// from file:line`, D3D12 types stubbed) the `SceneConstants` builder (`trilogy_renderer.cpp:274` onward), `isPartActiveInShow` and the part/draw tables (`:1059-1106`), reveal and camera timing. Compile the already-neutral files directly (`m1_scene.cpp`, `city_modules.cpp`, `scripted_director.cpp`, `baked_physics.cpp`); copy only what lives in `trilogy_renderer.cpp` / `m1_taipei_slice.cpp`. `--constants-dump <t>` prints the 40 constants and the active parts; `--selftest-film-core` asserts the part windows from `FILM_RENDERER_MAP.md` (enamel_cathedral from 30.5 s, shanghai_trestle 82-90 s, shenzhen_evtol 245-275 s, dawn_alcove from 335.5 s, orbital cutaway 295-301 s). `static_assert(sizeof/offsetof)` for EVERY cbuffer and structured buffer the raster stages read (per-draw, materials, `city_lights.hlsli` cells), matching `docs/shader-reflection/*.json`, not only `Scene`.
    - **R-b ✅ done 2026-12-11 (structural SSIM 0.958 normal vs 0.152 flipped at taipei_intro-16), mesh and sky passes:** one frame at `film/taipei_intro-16`. **Shader binding indices must follow the HLSL binding decorations** (`spirv-cross --msl-decoration-binding`, minus the `-fvk` shifts) or be bound by name from the reflection JSON; never hand-typed (the glass and cutout `PSMain` variants can otherwise differ). **Pipeline state mirrored explicitly from the C++**, never Metal defaults: cull mode and front-face winding, depth compare (reverse-Z?), blend state, the root signature's static samplers (filter, address mode, anisotropy), vertex input layout against the `.bmesh` stride. Diagnostic: also score the Mac frame flipped vertically; if the flipped frame scores far better there is a Y-flip bug.
    - **R-c ✅ done 2026-12-11 (all 28 references pass the structural gate; lowest 0.704 neural_velvet-105, needs Batch X/P), the rest of the timeline:** facade pass and film-time gating across all 360 s.
    - **Gate for R is structural, not full-resolution PSNR:** the references carry the full film post chain, grain and dither that the Mac gets only after Batch P. Score luma downscaled to about 240x135, SSIM floor about 0.8 (`thresholds.json` entries `film/<name>` with `"mode": "structural"`; extend `check.sh` for that mode). Full-resolution PSNR/SSIM thresholds are set only after Batch P, and thresholds are only ever raised, never "first build minus 0.5 dB".
    - **Reference caveat:** particle_mutiny and signal_hijack frames were captured with CUDA on and codec hijack off (W6 would fix it but edits Windows test code, which the user declined for now). Those 8 stay on the structural gate only. Needs a yes before any harness-only change on `windows-reflex`.
  - **Batch P ✅ done 2026-12-11 (full-res thresholds set; 24/28 at PSNR >= 18.7 dB, the 4 neural_velvet frames wait for Batch X), post and present (Carbon):** bloom, composite, present/letterbox path, the codec substitute (`sampleShaderCodecSubstitute`) and the orbital cutaway: everything that lives in the shared post/present chain, tested together on the signal_hijack and silicon_rebellion frames.
  - **Batch X ✅ done 2026-12-11 (neural_velvet rows 35-52 dB, scalar fallback max diff 6/255), compute (Carbon):** HLSL live particles and the neural_velvet tensor path (`CSLiveTensorSub`, already in the preview): the two compute-driven effects, tested together on neural_velvet and particle_mutiny.
  - **Similar-tech reuse:** when a Mac preview or a sample elsewhere (Apple Metal samples, the repo's own `platform/mac-taipei` shaders) already does the same technique, copy its structure and keep the HLSL source as the single truth. Don't write a second version.
  - **Order:** C1 spike → C0 → Batch R → Batch P → Batch X. W6 (recapture the particle and codec references with the fallbacks on) runs on the 5080 in parallel with Batch R.
- **W6: capture with fallbacks (Neon, 5080) · S.** Pass the disable flags (`--disable-cuda`, `--disable-nvenc`, `--disable-npu`) through `boo_integration_tests --film-captures` (it hardcodes them off) and recapture the particle_mutiny and signal_hijack scenes. Check that a CanvasClean capture actually runs the present pass that holds the codec substitute. Blocks only those scenes' thresholds.
- Per-scene thresholds start at the first accepted build's score minus 0.5 dB, floor 22 dB / 0.80, and are added to `thresholds.json` as `film/<name>` entries by the card that makes that scene render correctly.

## D. Physics and birds

### D1: Baked physics playback (Mac) · M · ✅ done 2026-12-11 (5 tracks x 3 times bit-identical to the C++ evaluator)
- Bridge `src/core/baked_physics.cpp` and play `.bphys` tracks (parcel winch, iris gears, Taipei 101 damper, canopy cloth `.bphys` v2 grid tracks) in the scenes that use them.
- The committed files are the source of truth: no simulation on the Mac.
- **Check:** for each track, the transform at 3 timecodes matches the C++ reference evaluation exactly (`--bphys-dump`).

### D2: Bird identity (Mac) · S · ✅ done 2026-12-11 (byte-identical to the unchanged C++ at 9 timecodes; reference driver instead of a Windows edit)
- Make sure the authored birds come from `bird_flight.hpp` with no changes.
- **Check:** `--birds-dump <t>` prints bird positions at 5 timecodes. They must be byte-identical to the same dump from the Windows build (agy on the 5080 adds the equivalent `--birds-dump` there, guarded and read-only, if it doesn't exist).

## E–G. Finish

### E1: Performance budget (Mac) · M · ✅ done 2026-12-11 (--profile-film OK: worst p95 13.9 ms; MetalFX 1080p->1440p on heavy scenes)
- Profile the whole film: `--profile-film` samples 3 points per scene at 1440p. Where a scene's p95 is above 16.6 ms, render at 1080p internally and upscale with MetalFX temporal (needs motion vectors) or spatial.
- Older GPUs (below family 10): scalar caustics with a 1080p ceiling.
- **Check:** `--profile-film` p95 ≤ 16.6 ms on every row, and `check.sh` passes.

### F1: Honest labels (Mac) · S · ✅ done 2026-12-11 (17 honest rows; Mac strings in platform/mac-taipei/strings, merged at build, shared assets/strings untouched)
- The Technologies panel gets a row per Windows engine, marked "Apple equivalent: …" or "Windows only". Add a Mac section in `README.md`.
- UI strings come from `assets/strings/*.json` in all 25 languages (they already exist for the Windows rows; add only new keys).
- **Check:** `--technologies` shows no "Awaiting port" rows. Every row is Active, Apple equivalent, or Windows only.

### H1: One clean folder per machine (Claude; user asked 2026-12-11) · M · ✅ done 2026-12-11 *(brief kept for the record)*
Goal: exactly one `boo-sah-sah` folder per machine, outside `C:\fadester` (a different project). Nothing is permanently deleted: leftovers are moved to a dated archive the user can empty.
- **5080:** the repo root becomes `D:\boo-sah-sah` itself. **No archive: GitHub holds the history, so leftovers are deleted** (the user's decision, 2026-12-11).
  1. First copy what is not in git or is still needed: `mac-port-regression-20261208\Release\{boo_integration_tests.exe,boo_sah_sah.exe}` plus the files they load to `D:\boo-scratch\regression-release` (needed for W6), and the three promo files `boo-sah-sah-linkedin-1200x627.png`, `boo-sah-sah-thumbnail-1920x1080.png`, `reddit-post-2.4.2.md` (**not in any git repo**) to `D:\boo-scratch\promo`. Confirm the copied exe starts (`--help`) before deleting anything.
  2. Delete: `D:\boo-sah-sah-backups`, `C:\fadester\boo-sah-sah` (old 1.x, 0 commits ahead of origin), and everything in `D:\boo-sah-sah` except `mac-port-source`: `mac-port-regression-20261208`, `mac-ref-out` (the 28 frames are in `tests/mac-ref/film`), the loose Mac preview PNGs (`taipei-*.png`, `taipei-optics-*.png`), the agy scratch files and `spv-build`. Before each delete, list its size and last-write date. Do not touch `C:\fadester\release-drafts` or `C:\fadester\hand-test-kit`.
  3. Move the contents of `D:\boo-sah-sah` (including `.git` and `build`) up one level into `D:\boo-sah-sah`; remove the then-empty `mac-port-source`. Delete `build\CMakeCache.txt` and `build\CMakeFiles` only, so CMake reconfigures at the new path.
  4. Shader scratch moves out of the repo to `D:\boo-scratch\spv-build`. Update every path that names `mac-port-source` or `D:\boo-sah-sah\spv-build`: `platform/mac-taipei/fetch-spv.sh` defaults, `docs/SOURCE_OF_TRUTH.md`, `docs/MAC_CODING_PLAN.md`, and the agy prompt templates.
  5. The local-only commits (the `mac-port` branch, including the e4e70db WIP) exist only in the Mac and 5080 copies, so **never delete or re-clone those two repos** until the branch is pushed.
- **Mac:** the repo root becomes `~/boo-sah-sah` itself: move `~/boo-sah-sah` up one level (`.git` included), the Trash folder `~/.Trash/boo-cleanup-20261211` can be emptied by the user. Update the same docs and the plan's paths (`.../mac-port` becomes `~/boo-sah-sah`).
- **4060:** nothing to clean (no copy).
- **Check:** `git status` is clean on both machines at the new roots; the Mac `check.sh` ends with CHECK PASS; on the 5080 `git log -1` equals the Mac's HEAD; `D:\boo-sah-sah` holds only repo files; `dir C:\fadester` shows no `boo-sah-sah`.
- The Claude project memory folder name for the 5080 (`D--boo-sah-sah`) already matches the new root.

### S1: Film raster for the whole 0-360 s, HUD off by default ✅ done 2026-12-11 (advisor finding: default path below 60 s scored SSIM 0.09; now 0.996, two default-path rows in check.sh)

### G0: Code review gate before the store (Claude) · S · ✅ done 2026-12-11 (docs/G0_NOTE.md; findings 5 and 6 need the user's decision before any push)
- **The user requires this (2026-12-11):** run `/code-review` on branch `mac-port` against release `b01f460` before any App Store Connect upload. Fix every confirmed finding, rerun `check.sh` and W-BUILD, and only then do G1's upload step.

### G1: Mac App Store build and submission (Mac; user steps marked) · M · ✅ credential-free part done 2026-12-11 (ad-hoc sandboxed package builds and runs; signing, validation and upload wait for the user, see docs/G1_STORE_HANDOFF.md)
- **Target: Mac App Store** (the user decided this 2026-12-11).
- **New file** `platform/mac-taipei/BooSahSah.entitlements`: `com.apple.security.app-sandbox` true. No network, camera or file entitlements unless a feature needs one. Audio output needs no entitlement.
- **Edit** `Info.plist`: a real bundle id under the user's team, `CFBundleShortVersionString` 2.4.2, `CFBundleVersion` the build number, `LSApplicationCategoryType` `public.app-category.entertainment`, `LSMinimumSystemVersion` (26.0 if Metal 4 is required at launch; otherwise lower with the scalar fallback), `ITSAppUsesNonExemptEncryption` false. Add an AppIcon `.icns` from `assets/icons`.
- **New file** `platform/mac-taipei/package-appstore.sh`: release build, arm64, drop the `.mp3` duplicates, `codesign` with the "Apple Distribution" identity plus entitlements, `productbuild --component ... /Applications --sign "3rd Party Mac Developer Installer"` into a `.pkg`, then `xcrun altool --validate-app` (or `notarytool`-style API key validation).
- **User steps (Claude never enters these):** Apple Developer Program membership, the App Store Connect app record (name, bundle id, SKU, privacy answers, age rating, screenshots, description), the distribution and installer certificates in the keychain, an App Store Connect API key or app-specific password for upload, and the final "Submit for Review" click or an explicit yes for Claude to upload.
- **Check:** `pkgutil --check-signature` shows Apple distribution signing, `codesign -d --entitlements -` shows the sandbox, the sandboxed app plays the film and `check.sh` passes, and `altool --validate-app` reports no errors.

---

## W. Windows: Reflex (5080 code, 4060 test) **PARKED 2026-12-11: not needed for the Mac App Store; Reflex would be a separate Windows release (2.4.3). W0 is done; W1-W5 wait for the user.**

Details and evidence: `REFLEX_STATUS.md`. Every W card ends with **W-BUILD**: on the 5080, run `cmake --build --preset <release preset>` with output filtered to errors, then the unit tests. The Mac can't build Windows code.

- **W0 · Branch and build health · S · ✅ done 2026-12-11 (branch `windows-reflex`, build 0 errors, 65/65 unit tests).** Create `windows-reflex` off `main` on the 5080 and bring over only the Windows-side files from e4e70db (Reflex warp files and the edits to `frame_generation`, `d3d12_context`, `settings`, `window`, `render.hpp`, `api.hpp`, `CMakeLists.txt`; not `platform/`). Fix `include/boo/render.hpp` so `LateWarpFrameOutput` is declared before its use at line 381. Build e4e70db clean. Check: W-BUILD green.
- **W1 · Warp fallback · S.** With `BOO_HAS_STREAMLINE_LATEWARP` undefined, `--reflex warp` acts as On and logs one line. Leave Shift+8 at 3 modes. Check: a unit test plus the log line in a run.
- **W2 · Latency markers · S.** Send the PCL `eInputSample` marker at input poll (`src/app/main.cpp` input loop → `FrameGeneration`), and add `ePCLStatsPing` if Streamline needs it for the overlay. Check: W-BUILD, and the NVIDIA overlay or FrameView shows PC latency on the 5080.
- **W3 · Report latency · S.** Export `ReflexHardwareReport.totalPcLatencyMs` (avg and p95) into the diagnostics JSON at `src/app/diagnostics.cpp:261`, and show it on the HUD next to the Reflex state at `main.cpp:4522`. Add new strings in all 25 languages. Check: the diagnostics JSON has the field after a 30 s run.
- **W4 · Tests · S.** Unit tests for: FG idle when Reflex is Off, the warp→On fallback, and parsing aliases. Rename `tests/integration/warp_playback.cmake` to `d3d12_warp_adapter_playback.cmake`. Check: unit tests green.
- **W5 · Second-machine test on the 4060 · S.** Copy the release build to MRKT. Run 60 s each at `--reflex off`, `on` and `boost` through a one-off interactive scheduled task, then collect the three diagnostics JSONs and delete the task and test folder. Check: one table with mode, avg and p95 PC latency, and fps. Expect On and Boost lower than Off. Also confirm DLSS-G turns itself off when Reflex is Off.
- **Frame Warp:** parked until NVIDIA publishes the Streamline Latewarp SDK. The remaining steps are in `REFLEX_STATUS.md`.
