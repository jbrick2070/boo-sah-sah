# Editions (`family` vs `midnight`) Status for Mac Player

Both editions use the same cue timeline JSON (`assets/cues/film_360s.json`). In the Windows app, `--edition family|midnight` (default `family`, `config/default.toml:6`, `src/app/settings.cpp:403-408`, `src/core/api.cpp:88-91,198-201`) selects `boo::Edition::Family` or `boo::Edition::Midnight`.

## Implemented in the Mac Metal Film Player

### 1. Procedural 48 kHz audio score (`src/audio/engine.cpp`)
- `platform/mac-taipei/score.cpp` calls `AudioSynthesizer48k::setEdition(boo::Edition)` to synthesize both the Family (`Dmaj9 -> Bm11 -> Gmaj9(#11) -> A13sus4`) and Midnight (`Bm9 -> Gmaj7(#11) -> Em9 -> F#7sus4(b9)`) 360 s scores (`TaipeiScore-family.wav` and `TaipeiScore-midnight.wav`), bundled by `platform/mac-taipei/build.sh`.
- `platform/mac-taipei/main.swift` selects the matching score on `--edition family|midnight` at launch and swaps the `AVAudioPlayer` live via `FilmTransportClock.replacePlayhead(_:)` when switching editions in the View menu, preserving film time, play/pause state, and mute volume.
- `platform/mac-taipei/film/film_core.cpp:893` passes the active edition to `computeAnalyticalAudioBands` (`midShift = 0.08` for Midnight).

### 2. Full-film Metal raster pipeline & director (`platform/mac-taipei/film/`)
- **Mesh/facade palette, analytic fog, and motion:** `film/film_core.cpp:1107` sets `showFlags` bit 1 (`2u`) for Midnight (driving Midnight sky/haze/lamp/flora/caustics/biofilm shifts in `m2_mesh.hlsl`, `m2_facade_ps.hlsl`, and `1.15x` analytic fog extinction/tint in `fog_common.hlsli`), and `film/film_scene.cpp:1006` applies the `1.24x` Midnight `orchidMotion` multiplier.
- **Compute particles, neural caustics phase, HUD flag, and director:** `film/film_core.cpp:1445,1512,1556` sets `sceneFlags` bit 0 (`1u`) for Midnight particle colors, adds the `+1.5707963f` Midnight SIREN64 caustic phase shift, sets `gHudFlags` bit 5 (`1u << 5`), and feeds `edition` into `ScriptedDirector` (`src/inference/scripted_director.cpp`). The View menu and HUD overlay reflect the active edition.

### 3. Film captions

The Mac player evaluates the Family and Midnight cues in [Captions.swift](../platform/mac-taipei/Captions.swift) and draws the localized text in AppKit above the clean Metal image. The K key toggles the dialogue. The closing card remains visible from 351 s in either edition. The expanded HUD leaves caption space on the opposite side when needed.

## Still Windows-only (or legacy `--m1-slice`-only)

- **Live 12 ms synthesizer harmonic crossfade** — `src/audio/engine.cpp:1058-1060` (`src/app/main.cpp:2135,3463-3465`): Windows smoothly crossfades `editionMidnightMix_` in real time via WASAPI; Mac swaps between the two pre-rendered 360 s WAV files at the current film time.
- **Legacy `--m1-slice` 60 s Taipei renderer** — `platform/mac-taipei/camera.cpp:21` leaves `gSceneFlags == 0`, so the legacy 60 s M1 slice (`PSRasterTaipeiScene` in `assets/shaders/m1_taipei_slice.hlsl`) renders the Family palette/fog/reflections only (the default 360 s film raster pipeline implements Midnight visuals).
- **Froxel 3D compute volumetric fog** — `assets/shaders/froxel_fog.hlsl:103` is Windows D3D12 only (Mac uses analytic shader fog from `fog_common.hlsli`, which already applies the Midnight fog shift).
- **CUDA particle seed XOR** — `src/render/live_accelerators.cpp:2204` (`0x9E3779B9u` vs `0x243F6A88u`) is Windows CUDA only (Mac uses the cross-compiled HLSL particle substitute, which applies the Midnight `sceneFlags` color shift).
