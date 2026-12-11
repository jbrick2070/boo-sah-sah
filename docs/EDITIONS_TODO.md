# Editions (`family` vs `midnight`) TODO for Mac Player

Both editions use the same cue timeline JSON (`assets/cues/film_360s.json`). In the Windows app, `--edition family|midnight` (default `family`, `config/default.toml:6`, `src/app/settings.cpp:403-408`, `src/core/api.cpp:88-91,198-201`) selects `boo::Edition::Family` or `boo::Edition::Midnight`.

Card B3 wires CLI `--edition family|midnight`, the View menu pair, and the overlay indicator, while leaving rendered pixels and audio unchanged. Below are the Windows per-edition differences to wire in future cards.

## Already rendered by the Mac preview (deferred from B3)

### 1. M1 Taipei scene palette, fog, and reflections (`PSRasterTaipeiScene`)
- `src/render/m1_taipei_slice.cpp:3889,3908` — Sets bit 0 (`1u`) of `GpuM1SceneConstants::sceneFlags` when `ctx.edition == Edition::Midnight`. (`platform/mac-taipei/camera.cpp:21` currently zeros row 4, leaving `gSceneFlags == 0`.)
- `assets/shaders/m1_taipei_slice.hlsl:1498` — `PSRasterTaipeiScene` reads `const bool isMidnight = (gSceneFlags & 1u) != 0u;` and passes it through lines `1559-1599`.
- `assets/shaders/m1_taipei_slice.hlsl:274-285` (`evalTaipeiSkyAndBeams`) — Shifts night sky base `colMidnight` (`float3(0.004, 0.007, 0.016)` vs `float3(0.006, 0.010, 0.022)`) and `colOrchid` (`float3(0.92, 0.16, 0.74)` vs `float3(0.84, 0.22, 0.88)`).
- `assets/shaders/m1_taipei_slice.hlsl:391-394` — Shifts surface lighting `colOrchid` (`float3(0.94, 0.18, 0.76)` vs `float3(0.86, 0.24, 0.90)`).
- `assets/shaders/m1_taipei_slice.hlsl:731` — Shifts Taipei atmospheric distance fog color `fogCol` (`float3(0.008, 0.013, 0.028)` vs `float3(0.011, 0.018, 0.036)`).
- `assets/shaders/m1_taipei_slice.hlsl:1439-1460` (`evalAnalyticRoadReflection`) — Passes `isMidnight` to sky/beam reflections and shifts reflected `colOrchid`.
- `src/render/m1_taipei_slice.cpp:4147` & `assets/shaders/m1_taipei_slice.hlsl:5781` — Passes `gMidnight` to `CSLiveTensorSub` (currently unused in the scalar fallback body; see tensor caustic phase shift below).

### 2. Procedural 48 kHz audio score (`src/audio/engine.cpp`)
- `src/audio/engine.cpp:588-592,609` — `AudioSynthesizer48k::setEdition(Edition)` drives `editionMidnightMix_` (`platform/mac-taipei/score.cpp` currently renders only the default Family score).
- `src/audio/engine.cpp:776-777,832-860` — Blends between the Family chord progression (`Dmaj9 -> Bm11 -> Gmaj9(#11) -> A13sus4`) and the Midnight progression (`Bm9 -> Gmaj7(#11) -> Em9 -> F#7sus4(b9)`).
- `src/audio/engine.cpp:1058-1060` — Smooth 12 ms harmonic crossfade when toggling editions live during playback (`src/app/main.cpp:2135,3463-3465`).
- `src/audio/engine.cpp:142-150` — `computeAnalyticalAudioBands` applies `midShift = 0.08` for Midnight.

## Future Mac cards (not yet rendered by the Mac preview)

- **Trilogy / full-film mesh shader palette, haze, and motion**
  - `src/render/trilogy_renderer.cpp:2985-2986` — Multiplies `orchidMotion` by `1.24f` for Midnight.
  - `src/render/trilogy_renderer.cpp:3850` — Sets `showFlags` bit 1 (`2u`) for Midnight.
  - `assets/shaders/m2_mesh.hlsl:847,895,1048-1049,1084,1961,1966,2947,2996,4099,4105,4185,4196,4366` — Midnight violet night sky, haze tint, lamp tint, flora/accent/caustics/biofilm palette shifts.
  - `assets/shaders/m2_facade_ps.hlsl:130,137` — Midnight media-facade lamp and haze tints.
- **Volumetric / analytic fog**
  - `assets/shaders/fog_common.hlsli:65,105` — Midnight `1.15x` fog medium extinction (`base *= 1.15f`) and fog scatter tint.
  - `assets/shaders/froxel_fog.hlsl:103` — Froxel fog Midnight color shift (`(gShowFlags & 2u) != 0u`).
- **Compute particles & neural caustics phase**
  - `assets/shaders/m1_taipei_slice.hlsl:5607,5674,5712` — Particle shader shifts `colOrchid` and `warm` colors when `(gSceneFlags & 1u) != 0u`.
  - `src/render/live_accelerators.cpp:2204,2306` — Midnight particle seed XOR (`0x9E3779B9u` vs `0x243F6A88u`) and tensor caustic phase shift (`+1.5707963f`).
- **Captions, HUD flag, and scripted director**
  - `src/core/cues.cpp:499-616` (`evaluateFilmCaption`) & `src/render/m1_taipei_slice.cpp:4879` — Separate Family and Midnight subtitle strings across all 7 acts.
  - `src/render/m1_taipei_slice.cpp:4776` & `assets/shaders/m1_taipei_slice.hlsl:4968` — `gHudFlags` bit 5 (`1u << 5`) for Midnight HUD/caption styling.
  - `src/inference/scripted_director.cpp:56,81,115,122` — Sets director feature slot 7 to `1.0f` and adds `editionBias = 0.08f` to `lightTension`.
