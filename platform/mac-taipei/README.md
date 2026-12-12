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

## Optional hardware Signal Hijack preview

With the normal shader cache available, build the separate preview and run its offscreen test.

```sh
bash build.sh --codec-preview
codec=".build/Taipei Codec Preview.app/Contents/MacOS/TaipeiPreview"
"$codec" --selftest-film-codec
```

For interactive playback use `"$codec" --hardware-codec --seconds 250 --overlay`. The HUD shows the broadcast monitor from 245 s up to 275 s on a canvas at least 640 pixels wide. Press **V** for the full-screen effect. The normal build and a preview launched without `--hardware-codec` keep the original shader effect.

The preview samples the graded RGB10A2 texture after optional MetalFX and before the HUD. Metal writes Rec. 709 video-range NV12 directly into one of two reserved input surfaces. A serial worker requests hardware H.264 encode and decode at 1280×720 and checks both hardware properties for every decoded image. The next presentation can sample an image at most 100 ms old in both film and elapsed time. A seek, content change or resize invalidates previous images. The shader handles startup, paused playback and missing or late images. Command-T reports hardware use only after a GPU command that sampled a verified result completes.

The test compares clean RGB10A2 words and presented BGRA pixels with the original path, checks the decoded image against the full-screen output within the presentation dither, and checks the inset interior separately from its label and border. It also exercises abandoned commands, stale work, missing resources, mode and edition changes, resizing, the cue boundaries and paused playback. The moving test reports distinct decoded images over 60 samples at 1440p output. Its offscreen timings exclude display presentation.

### Apple M6 offscreen checks, 12 December 2026

The sandboxed preview at 250 s measured 31.44 dB RGB PSNR between the clean 720p canvas and the first decoded image. The presented full-screen image matched the decoder to within one 8-bit step. The inset changed 29,562 interior pixels and zero pixels outside the monitor. The clean canvas was byte-identical. The missing-kernel message during the test is intentional.

The 60 moving samples after warmup all used MetalFX for 1440p output. The sandbox run sampled verified hardware on all 60, with 59 distinct decoded images, a maximum film-time delay of 33.34 ms, 9.27 ms worker p95 and 15.46 ms GPU p95. With Metal API Validation enabled, a separate run sampled hardware on all 60 with 58 distinct images and 19.59 ms GPU p95. The GPU and asynchronous worker timings overlap. These are short offscreen tests. Continuous 60 Hz presentation and visible playback still require an unlocked display.

A build without codec support passed the film-core test and reproduced the original `e9531eb` 720p PNGs byte for byte at 250 s with `--overlay` and with `--enable-signal-hijack` separately.

## Optional Madame N director

The parity preview adds the film's original Madame N model to the hardware codec preview. Each feature has its own launch flag. Both the normal build and the parity preview without `--coreml-director` retain the scripted director.

```sh
bash build.sh --parity-preview
preview=".build/Taipei Parity Preview.app/Contents/MacOS/TaipeiPreview"
"$preview" --selftest-film-director
"$preview" --coreml-director --seconds 154
```

The build pins the SHA-256 of the XML, BIN and converted Core ML asset. `MadameN.mlmodel` is the original 14,495-byte converted model from `archive/mac-native-port-ae984f5` at `platform/mac-director-probe/madame_n_director.mlmodel`. Xcode compiles it locally. The numerical check independently evaluates the four dense layers, ReLU, softmax and sigmoid against the FP32 weights in [the Windows model](../../assets/models/madame_n_metadata.json).

The shared scripted director advances once before producing the 16 input features. The Mac takes the measured mono RMS of the current song or score before playback volume and follower smoothing, applies the Windows 2.2 gain, and uses the analytical envelope while analysis is unavailable. The Windows mixer combines the song and synth, so the live envelopes can differ.

A serial worker admits one prediction at a time, at most five per second. A seek or edition change retires the previous result. The worker drops obsolete predictions. The player holds the current pose on pause and eases back toward scripted controls if an active sample expires after one second. One snapshot drives baked iris transforms, camera, stage lighting and bloom. Signal Hijack keeps its authored lock from 245 s until 275 s. The opening before the Last Light handoff, the Shanghai river and orbital cutaways, and the completed Dawn move also keep the scripted path.

Command-T reports Core ML activity after a Metal frame using predicted controls completes. Apple's [CPU and Neural Engine setting](https://developer.apple.com/documentation/coreml/mlcomputeunits/cpuandneuralengine) allows either device. The [compute plan](https://developer.apple.com/documentation/coreml/mlcomputeplan) reports preferred devices. Runtime Neural Engine attribution requires separate evidence.

### Apple M6 director checks, 12 December 2026

Family with Metal API Validation and Midnight under an ad-hoc App Sandbox signature both passed 1,024 numerical comparisons with zero category differences and maximum absolute error `1.073e-6`. The 640×360 live graph changed pixels at 38, 75, 105, 154, 175, 197 and 275 s. Every pixel matched scripted output at 20, 82, 245, 250, 274.9, 295 and 350 s. The missing-model error in this check is deliberate. Cold startup, seek during a prediction, holding, expiry, edition, invalid output and the locked cut all passed. The normal build passed the film-core checks and reproduced the original 154 s and 250 s 720p PNGs byte for byte.

In a moving shot beginning at 154 s, each run completed eight predictions over 90 frames. After 30 warmup frames, all 60 measured frames used the inferred controls and MetalFX at 1440p output. GPU p95 was 14.92 ms with validation and 15.06 ms in the sandbox. The sandbox model-call p95 on the separate numerical test was 0.014 ms. These tests used an offscreen target and a synthetic envelope for the moving shot. Visible presentation and live music still need a separate playback check.

The compute plan preferred CPU on all seven layers. A targeted Instruments run recorded zero Neural Engine hardware intervals and zero Core ML signpost rows, leaving execution-device attribution unresolved. The preview makes no Neural Engine claim.
