# BOO SAH SAH — Mac Metal Film Player

This native macOS player renders the full 360-second seven-scene film (`assets/cues/film_360s.json`) in both **Family** and **Midnight** editions through the unified Metal raster pipeline across the entire 0–360 s timeline. Separate 48 kHz procedural stereo scores (`TaipeiScore-family.wav` and `TaipeiScore-midnight.wav`) are rendered at build time and bundled; CoreAudio drives playback once from `0:00` to `6:00` (stopping on the last frame, where `Space` restarts from `0:00` and scrubbing/jumping remain active), swapping to the matching score at the current film time when switching editions. The HUD overlay is off by default. See [`docs/EDITIONS_TODO.md`](../../docs/EDITIONS_TODO.md) for the full Mac vs Windows edition breakdown (real-time 12 ms WASAPI crossfade, froxel volumetric fog, per-edition film subtitles, CUDA particle seed XOR, and legacy `--m1-slice` edition flags remain Windows-only).

On Apple GPU family 10 and later, the caustic field runs the PC version's 64-layer SIREN model using Metal 4 tensor operations. The scalar Metal compute shader is available through `--no-tensor` / `--scalar` and serves as the fallback on earlier devices.

With Xcode, the Metal toolchain, SPIRV-Cross, and the configured wired DXC host available, compile and fetch the `.spv` shaders and build:

```sh
bash fetch-spv.sh && bash build.sh
open ".build/Taipei Preview.app"
```

The Film menu includes **Reduce Flashing** and **Reduce Motion**. Both start off. Switching songs preserves mute. The player measures frequency bands in the current audio file for live effects and leaves reference captures independent of playback.

Use `Space` to play/pause, `Left`/`Right` scrub ±5 s (`Shift` ±30 s), `N`/`P` next/previous act, `R` restart, `,`/`.` step one frame while paused, `Up`/`Down` app volume, `1`–`7` jump to scene, `K` captions (on by default; the closing card always shows), `Z` / `Shift-Z` next / previous soundtrack (four songs, then the generated film score; also in the Soundtrack menu), `Command-O` play your own song (looped; not remembered after quitting), `H` toggle the HUD overlay (off by default; `--overlay` starts with it on), `V` toggle Signal Hijack, `Cmd-T` open Technologies, and `Cmd-Shift-M` toggle mute. To open the Technologies panel with the score muted:

```sh
open ".build/Taipei Preview.app" --args --muted --show-technologies
```

To render a PNG at a fixed film time (default film raster, HUD off) or check CLI options:

```sh
".build/Taipei Preview.app/Contents/MacOS/TaipeiPreview" --help
".build/Taipei Preview.app/Contents/MacOS/TaipeiPreview" --scene taipei_intro --seconds 16 --out taipei-16.png
".build/Taipei Preview.app/Contents/MacOS/TaipeiPreview" --m1-slice 30 m1-30.png 540
```

Print the technology report, profile the 21-sample 1440p budget, and run the automated check:

```sh
".build/Taipei Preview.app/Contents/MacOS/TaipeiPreview" --technologies
".build/Taipei Preview.app/Contents/MacOS/TaipeiPreview" --profile-film
bash check.sh
```

Third-party attributions and credits appear in **About BOO SAH SAH** (app menu), at the bottom of the **Technologies** panel (`Cmd-T`), and via `TaipeiPreview --credits`.

## Shader provenance and ray diagnostics

`bash fetch-spv.sh` snapshots the local shader sources, compiles in an isolated directory on the wired Windows host, verifies input and returned stage hashes and removes the remote temporary directory. `build.sh` refuses a stale or damaged cache. Run `bash fetch-spv.sh --rays` for the additional opt-in ray material and history libraries. The normal film player keeps the raster path.

```sh
bash fetch-spv.sh --rays
python3 -I shader-cache.py --rays
bash build.sh
bin=".build/Taipei Preview.app/Contents/MacOS/TaipeiPreview"
MTL_DEBUG_LAYER=1 "$bin" --selftest-ray-split .build/ray-materials/boo-ray-materials.metallib .build/ray-materials/conversion.json .build/ray-history --out "$TMPDIR/boo-split-check"
```

The split gate compares the four-path High draw, guide buffers, spatial resolve, depth and fallback. It exercises diagnostic scene rendering. It cannot establish a 60 fps presentation rate.
