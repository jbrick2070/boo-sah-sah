# BOO SAH SAH — Mac Metal Film Player

This native macOS player renders the full 360-second seven-scene film (`assets/cues/film_360s.json`) in both **Family** and **Midnight** editions through the unified Metal raster pipeline across the entire 0–360 s timeline. The 48 kHz procedural stereo score drives playback via CoreAudio, and the HUD overlay is off by default.

On Apple GPU family 10 and later, the caustic field runs the PC version's 64-layer SIREN model using Metal 4 tensor operations. The scalar Metal compute shader is available through `--no-tensor` / `--scalar` and serves as the fallback on earlier devices.

With Xcode, the Metal toolchain, SPIRV-Cross, and SSH access to the Windows build host available (with matching HLSL on both checkouts), compile and fetch the `.spv` shaders and build:

```sh
bash fetch-spv.sh && bash build.sh
open ".build/Taipei Preview.app"
```

Live controls: `Space` play/pause, `Left`/`Right` scrub ±5 s (`Shift` ±30 s), `1`–`7` jump to scene, `H` toggle the HUD overlay (off by default; `--overlay` starts with it on), `V` toggle Signal Hijack, `Cmd-T` open Technologies, and `Cmd-Shift-M` toggle mute. To open the Technologies panel with the score muted:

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
