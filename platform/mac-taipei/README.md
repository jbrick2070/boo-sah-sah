# BOO SAH SAH — Mac Metal Film Player

This native macOS player renders all seven scenes of the 360-second film (`assets/cues/film_360s.json`) in **Family** and **Midnight** editions. The build bundles separate 48 kHz procedural stereo scores (`TaipeiScore-family.wav` and `TaipeiScore-midnight.wav`). Core Audio drives playback once from `0:00` to `6:00`. At the last frame, `Space` restarts from `0:00` and the seek controls remain active. Switching editions changes the score and captions at the current film time. The standard player starts with a clean picture. For the interactive hardware demo use the [parity preview](#full-technology-demo).

On Apple GPU family 10 and later, the caustic field runs the PC version's 64-layer SIREN model using Metal 4 tensor operations. The scalar Metal compute shader is available through `--no-tensor` / `--scalar` and serves as the fallback on earlier devices.

With Xcode, the Metal toolchain, SPIRV-Cross, and the configured wired DXC host available, compile and fetch the `.spv` shaders and build:

```sh
bash fetch-spv.sh && bash build.sh
open ".build/Taipei Preview.app"
```

The Film menu includes **Reduce Flashing** and **Reduce Motion**. Both start off. Switching songs preserves mute. The player measures frequency bands in the current audio file for live effects and leaves reference captures independent of playback. It follows a song of your own for up to an hour, and a damaged song as far as it can be read.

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

`--lead <n>` with `--out` draws n 60 fps frames first, so the picture shows motion blur. `--selftest-motion-blur` checks when the film blurs.

`--profile <heights> --seconds <t>` plays 120 frames from one film time and prints GPU and CPU times. The profile modes and
timed runs (`--duration`) also list the start-up stages. A first start compiles the Metal shaders and later starts reuse
them from `$(getconf DARWIN_USER_CACHE_DIR)<bundle id>/com.apple.metal`; to measure a first start, give a copy of the
app its own bundle identifier.

Third-party attributions and credits appear in **About BOO SAH SAH** (app menu), at the bottom of the **Technologies** panel (`Cmd-T`), and via `TaipeiPreview --credits`.

## Package for the full HUD

Since 2.6.0 the app in the Mac App Store is the parity build, staged with `--hud`; signing for distribution, Apple validation and upload are separate steps outside this repository. Without `--hud` the packaging script builds the lightweight player, which is not what ships. `--hud` packages the full dashboard, the stage-director model, hardware video and the bundled clean receiver together. This path consumes the verified parity preview. It never rebuilds or replaces either preview or the staged Store app. Choose a new directory directly under `.build` for each run. The following uses an isolated test identifier and local version numbers.

```sh
BOO_HUD_SOURCE_APP=".build/Taipei Parity Preview.app" \
BOO_HUD_STAGE=".build/hud-test-$(date +%Y%m%d-%H%M%S)" \
BOO_BUNDLE_ID=org.boosahsah.hudlocal BOO_VERSION=2.4.2 BOO_BUILD_NUMBER=6 \
bash package-appstore.sh --hud
```

The command signs the nested XPC service and then the app with ad hoc signatures, App Sandbox and the hardened runtime. It also builds an unsigned installer for local payload checks. Run the staged app directly for testing. Release identities and provisioning profiles are ignored in this mode. Distribution signing, Apple validation and submission remain separate.

## Live presentation audit

On an unlocked desktop with no second player running, run the following from this directory after building the parity preview.

```sh
bin=".build/Taipei Parity Preview.app/Contents/MacOS/TaipeiPreview"
"$bin" --no-overlay --duration 360 --height 1440
```

During a timed run, `--height` fixes the drawable size independently of window size. A 1440p drawable is 2560×1440. The physical window can be smaller and Auto can use a lower internal resolution. Omit `--height` to follow window size. Live starts must be earlier than 360 s. Use `--seconds 360 --out end.png` for an endpoint capture.

The display report counts distinct positive drawable timestamps, skipped and duplicate timestamps, missing callbacks, display gaps and the film times those frames carried. It stays active when the HUD is hidden. A full audit waits for the score and final presented frame, then drains pending work with bounded timeouts. An interrupted run, absent timestamps, outstanding callbacks, a rewind or a gap of a second or more in film coverage fails the audit. The input test deliberately seeks and skips the linear coverage check. GPU times and actual display cadence are reported separately. Check both the frame rate and the longest gap before claiming sustained 60 fps.

## Full technology demo

The Mac parity preview has one player and one HUD. Build it from this directory with the verified ray cache. If the cache needs refreshing, run `bash fetch-spv.sh --rays` on the wired development setup first.

```sh
python3 -I shader-cache.py --rays
bash build.sh --parity-preview
open ".build/Taipei Parity Preview.app" --args --overlay
```

Double-clicking the parity app starts with the full HUD. **H** switches between the full panel and clean cinema. **Tab** or **F1** cycles through the panel, a compact strip with clickable abbreviations, a docked **+ HUD** tab and a clean picture. Minus collapses a level, plus restores the panel and the sidebar button switches sides. **F**, **Control-Command-F**, or the diagonal arrows enter or leave native macOS full screen. The View menu includes the HUD, neural comparison and full-screen commands. Start the parity player with `--no-overlay` for clean playback. Timed runs and CLI captures keep their original defaults.

**I** restores the full Windows-style dashboard with hardware, effects, neural textures, statistics and resolution together. Backtick cycles through full, mini and the docked tab. The bottom bar has previous act, play or pause, next act, mute, song selection, restore defaults and technology details. Select Auto or set a render ceiling of 720p, 900p, 1080p or 1440p. A smaller window still limits the drawable. The resolution readout shows the completed frame’s render size → output size. Display reports the window's pixel area. Auto maintains separate resolution budgets for scalar and tensor caustics. Manual resolutions and ray experiments leave those budgets alone.

Auto tracks each scene, caustics path, neural shading state, radiance cache state, temporal scaling request and output height separately. It warms up for five frames, then uses the most recent 20 to 30 moving GPU samples. A p95 above 14 ms selects a lower internal resolution for that workload. One slow frame cannot trigger the change alone. The Technologies panel reports the completed frame's native, spatial MetalFX, temporal MetalFX or Catmull-Rom route.

The last two seconds of samples show completed frames per second, distinct Metal presentation timestamps per second, median CPU encode time, median GPU time and GPU p95. A dash means that a measurement is unavailable. App physical footprint and Metal allocation may overlap on unified memory. Select the device-support footer or press Command-T for the Mac technology report. The report shows GPU p95 as a share of the 60 fps source-frame budget. The display row identifies SDR presentation separately from the screen's maximum refresh and EDR headroom. A LIVE badge identifies activity in the film. A supported feature can stay IDLE until the relevant cue, resolution or effect is selected.

Click a row to switch an effect, including while paused. Clicking an IDLE row disables the pending request. Clicking OFF enables it. The header reports frame dimensions, render rate and median GPU duration, falling back to the last valid frame duration when held. **⌘T** opens the detailed technology report. **Restore defaults** clears the experiments, retaining the launch settings for tensor caustics and MetalFX. **Esc** backs out of a comparison or closes the HUD. These controls stay in the local view above the clean texture.

| Switch | What changes |
| --- | --- |
| Ray tracing | Builds the acceleration structures in the background, then lights covered batches with Metal rays. The player keeps raster lighting during preparation, on unsupported shots and on failure. First-time Metal pipeline compilation can take over a minute. |
| Ray-traced glass | Enables scene rays and traces refraction through the original glass materials. Switching just the glass off restores snapshot refraction and keeps the selected ray quality. Disabling ray tracing clears this switch too. |
| Froxel volumetric fog | Enables scene rays and ray-traced glass. Shows the number of shadow rays in the fog, or the grid size during Shanghai's skylight shot. Switch it off to compare with analytic fog. |
| Path tracing | Enables rays and four diffuse paths in eligible opaque draws. |
| Spatial resolve | Enables both dependencies and applies the authored 16-tap spatial filter. Disabling a dependency disables the stages that require it. |
| Refine on pause | Enables the full High ray path. Press **Space** on a shot to accumulate samples. The row shows the number of samples per pixel (SPP). Resume to return to the moving spatial filter. |
| Spatial MetalFX | Upscales when the internal resolution is lower than the output. Native shots show Idle. Turning this off also clears the temporal request. |
| Temporal MetalFX | Reconstructs the higher resolution using motion, depth and previous frames. Enables spatial scaling for fallback. Turn temporal off to compare against spatial at the same render ceiling. |
| MetalFX ray denoising | Selects High ray lighting and filters moving HDR frames. The counter shows how many eligible pixels changed. Switch it off to compare with the 16-tap spatial resolve. |
| Frame interpolation | Requests a MetalFX midpoint between successive rendered frames. On a high-refresh display the row reports original and generated presentations separately. The compact button is **FG**. |
| Neural caustics | Switches the same 64-layer SIREN between Metal 4 tensors and the scalar GPU implementation. |
| GPU particles | Toggles simulation and drawing, including rotor wash. Some shots have no particle draw. |
| HDR bloom | Toggles downsampling, upsampling and the bloom inputs to the lens effects. |
| Depth of field | Toggles autofocus and authored bokeh. |
| Film grade | Switches the shot grade to neutral without changing the filmic tone map. |
| Neural shading | Applies the original learned HDR grade before bloom. The row shows the GPU path and the completed frame's quality score. Turning it off also closes the split. |
| Compare shading | Shows the original on the left and neural shading on the right. Turn comparison off to restore the previous setting. |
| Radiance cache | Trains on the current HDR frame. The normal picture stays unchanged. The counter shows training steps and the score shows the fit to the input samples. |
| Compare cache | Displays the original on the left and the learned reconstruction on the right. A new view starts blurry and sharpens as the model learns it. |
| Madame N | Toggles the original Core ML director and the scripted director. The authored locks stay in effect. |
| Audio response | Controls how measured frequency bands drive the image, without muting the song. |
| Signal Hijack | **V** toggles the full-screen broadcast effect. |
| H.264 | Selects hardware VideoToolbox for Signal Hijack or the HUD monitor at 245–275 s. Enable **V** for an immediate full-screen test while playing. The shader takes over during startup, on pause or when the hardware frame is late. |
| Clean output · XPC | **O** sends the film texture to the bundled Metal receiver. The row shows its height and acknowledged frame count. **⌘O** still opens a song. |

The lightweight player built with plain `bash build.sh` omits XPC output, neural shading, the radiance cache, volumetric fog, temporal scaling, ray denoising and frame interpolation. It leaves the optional ray, director and VideoToolbox controls unavailable. The release defaults stay on raster lighting and the scripted director. The original 60-second slice retains its own overlay.

### Temporal MetalFX

For a direct comparison, play the film with a 1440p output and choose **1080p** in the expanded dashboard. Enable **Temporal MetalFX** or **TFX** in the compact view. On a 1080p output choose **720p** instead. The active scaler shows **LIVE** and **⌘T** identifies the completed frame's route. At native resolution both scalers are idle. A render ceiling below half the output size on either axis uses the existing Catmull-Rom fallback.

This option uses Apple's [temporal scaler](https://developer.apple.com/documentation/metalfx/mtlfxtemporalscaler) on the graded RGB10A2 canvas. The renderer projects the visible geometry again against the stored depth buffer. It matches objects by mesh and actor and carries forward the cloth vertex positions, camera and previous depth. It sends current-to-previous motion in render pixels, normalized depth and a reactive mask. The mask excludes glass, unmapped objects and newly exposed surfaces from history. Sky motion uses camera rotation. The sampling sequence follows the Windows base-2 and base-3 Halton pattern and excludes jitter from motion vectors.

Seeks, shot boundaries, large camera jumps, a new edition and resizing reset history. The orbital insert, paused High refinement and unavailable motion resources keep the spatial path. Temporal scaling stays off by default. The [M6 measurements](../../docs/UNIFIED_QA.md#temporal-metalfx) show a softer picture and fewer one-frame reversals in several shots at 1440p. Results vary with the shot and scale factor.

```sh
bin=".build/Taipei Parity Preview.app/Contents/MacOS/TaipeiPreview"
MTL_DEBUG_LAYER=1 "$bin" --selftest-temporal
BOO_TEMPORAL_PROFILE=1 "$bin" --selftest-temporal
```

The first command checks the motion inputs, cuts, replay, three frames in flight, fallback and 540p image comparisons. The second measures the same playheads at native 1440p and 1080p scaled to 1440p using both scalers. Set `BOO_HUD_CAPTURE_DIR` to an existing directory for the 540p comparison PNGs. Use `--selftest-clean-output` to check the receiver with temporal scaling, including a shot with ray-traced glass and volumetric fog.

### MetalFX ray denoising

Click **MetalFX ray denoising** or **DNR** in the parity preview. Wait for ray preparation. **⌘T** shows changed and eligible pixels from the completed frame. The dashboard shows the 16-tap spatial resolve as idle during denoising. Turn on **Refine on pause** and press **Space** to compare the original held accumulation with the moving image. Resume to restart denoising. High lighting costs more than the 60 fps budget on the M6, even at 720p. [See the image and timing measurements](../../docs/UNIFIED_QA.md#metalfx-ray-denoising).

The [MetalFX temporal denoised scaler](https://developer.apple.com/documentation/metalfx/mtlfxtemporaldenoisedscaler) runs at the internal resolution before volumetric fog, particles, bloom and grading. The Windows shader's ray reconstruction branch writes full HDR radiance, signed world normals, linear roughness, diffuse and specular albedos and view depth. The motion pass supplies the final material coverage, normalized depth, pixel motion and history rejection mask. Four diffuse paths vary with film time. The camera keeps its original projection at 1:1. The [Apple guide](https://developer.apple.com/videos/play/wwdc2025/211/) describes these inputs.

The renderer preserves the original alpha and bypasses uncovered pixels, sky, glass, cutouts and stale guides. It blends less filtered light into curtain walls and water to preserve emissive detail and ripples. Camera cuts, seeks, resize, held refinement and fallback restart history. A failed denoiser uses spatial High when available. Selecting temporal upscaling turns denoising off and vice versa. Spatial upscaling can still enlarge the denoised picture.

```sh
bin=".build/Taipei Parity Preview.app/Contents/MacOS/TaipeiPreview"
MTL_DEBUG_LAYER=1 "$bin" --selftest-denoise
BOO_DENOISE_PROFILE=1 "$bin" --selftest-denoise
```

Set `BOO_HUD_CAPTURE_DIR` to an existing directory to save the 640×360 spatial, denoised and held comparisons. The profile adds four shots and measures full-frame GPU time at two playheads with ray-traced glass. Use `--selftest-clean-output` for the matching receiver checks and `--selftest-tech-hud` for the switch, evidence and fallback checks.

### Frame interpolation

On a 120 Hz or faster screen, choose **1080p** and enable **Frame interpolation** in the single dashboard. Leave ray tracing and the H.264 monitor off. The player targets 60 rendered frames and up to 60 intermediate frames each second. The film clock and audio keep their original speed. **Render FPS** counts completed renders. **Presented** counts distinct display timestamps. **⌘T** shows original and generated presentations for the current run. The row lights up only after real display callbacks. At 60 Hz it stays idle. A 240 Hz monitor can show the 120 Hz target with two refreshes per image.

The [MetalFX interpolator](https://developer.apple.com/documentation/metalfx/mtlfxframeinterpolator) reads the previous and current clean RGB10A2 canvases, camera, depth and motion. Temporal upscaling can supply the same geometry guides. The local player draws its progress indicator and dashboard separately. The receiver gets the original frames only. Following [Apple's presentation guidance](https://developer.apple.com/videos/play/wwdc2025/211/), the player shows each midpoint before its newer endpoint. It skips the first intervals after a reset to allow the effect to warm up. The next refresh reuses the saved endpoint without running the scene or learning passes again.

Pausing, seeking, changing displays, resizing, cuts, large time steps and the orbital insert discard pending history. A sustained low callback rate triggers a five-second return to ordinary playback before retrying. The effect is opt-in. Native 1440p with interpolation exceeded the M6 frame budget. The [display and quality tests](../../docs/UNIFIED_QA.md#metalfx-frame-interpolation) include the 1080p to 1440p case.

```sh
bin=".build/Taipei Parity Preview.app/Contents/MacOS/TaipeiPreview"
MTL_DEBUG_LAYER=1 "$bin" --selftest-interpolation
BOO_INTERPOLATION_PROFILE=1 "$bin" --selftest-interpolation
BOO_INTERPOLATION_HEIGHT=1440 "$bin" --selftest-live-interpolation
```

The first two tests run offscreen. For a comparison sheet set `BOO_HUD_CAPTURE_DIR` to an existing directory. The top row shows the actual midpoint and MetalFX result. The bottom row shows the preceding frame and the average of both endpoints. The live test opens a short muted window. It accepts 720, 1080 or 1440 for the display height and caps rendering at 1080p. Use an idle desktop with no other player.

### Neural shading

The parity preview starts with neural shading off. In the expanded dashboard click **Neural shading** or its **Compare shading** button. The comparison is the **A/B** button on the right of the row. In the compact view use **MLP** and **M A/B**. **H** clears the HUD for a closer look. The split happens in HDR, so subsequent lens effects can spread the centre line. The orbital cutaway skips this stage. **Shift-N** still opens the separate Glass Orchid texture comparison.

The 16→32→32→3 network uses the Windows weights from `assets/neural/neural_networks.bin`, the linear scene distance and the HDR image after particles. On Apple GPU family 10 the player uses Metal 4 tensor operations with half-precision matrices and FP32 biases. Earlier GPUs, a failed tensor pipeline or `--no-tensor` select FP32 Metal compute. Both paths preserve alpha, depth and the separate shot grade. If the pass cannot initialize or allocate its output, the film keeps the unmodified HDR frame.

The dB readout compares the network's tone-mapped RGB with the analytic dye, shadow, shoulder, haze and vignette reference across the internal frame, before the split, bloom and upscaling. Each GPU submission has its own counters. The HUD and **⌘T** show results after completion. The GPU timings measure the entire frame.

```bash
preview='.build/Taipei Parity Preview.app/Contents/MacOS/TaipeiPreview'
"$preview" --selftest-neural-shading
BOO_SHADING_PROFILE=1 "$preview" --selftest-neural-shading
```

### Radiance cache

Select **Radiance cache** to start learning or click the **A/B** button on that row to see the result immediately. The compact controls are **NRC** and **R A/B**. The two neural comparisons share the dashboard and only one split can be visible. The amber line marks the radiance comparison. Switch it off to restore the prior training setting and film grade. **Restore defaults** also clears learned parameters and optimizer state.

The Metal pass learns from the ungraded HDR image and linear depth after particles. Each primary draw samples 16,384 pixels and trains four bilinear feature grids and a 9→32→32→3 network with FP32 Adam. Metal 4 tensor operations or the scalar FP32 fallback predict an image at half the internal width and height. The cache estimates the visible picture. It does not contribute indirect light to the scene.

The dB score is −10 log₁₀ of mean squared error on log₂(1 + HDR) training samples, measured before that frame's update. The player reports the latest completed step. Smaller errors give higher scores. This score uses a different reference from neural shading. **⌘T** identifies the inference path.

As on Windows, the cache learns across cuts and retains its parameters through seeks, resizing, temporary disable and the orbital cutaway. A secondary view can reuse a prediction without an extra training step. Each new primary draw can train, including a paused redraw. An unchanged paused frame stays idle.

```bash
preview='.build/Taipei Parity Preview.app/Contents/MacOS/TaipeiPreview'
"$preview" --selftest-radiance-cache
BOO_CACHE_PROFILE=1 "$preview" --selftest-radiance-cache
```

### Live HUD check

On an unlocked desktop with no other player running, launch the parity preview with `--selftest-live-hud`. It opens one muted film window, uses AppKit mouse events inside that window to test the network rows, both A/B targets and the resolution control, then exercises the compact, docked and full views. It opens the Technologies panel through the Command-T menu shortcut and enters and exits native full screen. It also checks live frame rates, Glass Orchid, ray-traced glass, the fog switch at 250 s, paused refinement, Core ML, VideoToolbox and the clean receiver. The window closes at the end. Use `--edition midnight --lang ar-SA --selftest-live-hud` for the right-to-left layout. This test seeks deliberately. Use the [live presentation audit](#live-presentation-audit) to measure continuous playback.

### Private clean output

Enable the **Clean output** row or launch the parity preview with `--clean-output`. The player copies the graded RGB10A2 canvas after any MetalFX upscaling and before H.264, Signal Hijack, letterboxing, dithering, captions and HUD. With Catmull-Rom presentation the receiver gets the smaller source canvas. **⌘T** identifies the bundled receiver separately from Windows Spout2. This demo has no external discovery, Syphon or third-party receiver support.

The player sends a private [IOSurface](https://developer.apple.com/documentation/iosurface/iosurfacecreatexpcobject(_:)) to its [bundled XPC service](https://developer.apple.com/documentation/xpc/creating-xpc-services). Both processes create [Metal textures](https://developer.apple.com/documentation/metal/mtldevice/maketexture(descriptor:iosurface:plane:)) on the same device with the same explicit pixel format. One surface can be in flight. The producer signals only after its GPU copy finishes. The receiver acknowledges only after its own GPU read. A busy slot drops an input, and a skipped held picture gets another chance when the slot is ready. Seeks clear the current acknowledgement. A size change retires the surface. A failure or three-second timeout closes the connection and leaves the film playing. Toggle off and on to retry.

```sh
bin=".build/Taipei Parity Preview.app/Contents/MacOS/TaipeiPreview"
MTL_DEBUG_LAYER=1 "$bin" --selftest-clean-output
"$bin" --edition midnight --lang ar-SA --selftest-tech-hud
```

The offscreen gate compares SHA-256 over every packed row independently on each side, including a padded-width frame, native 1440p and MetalFX 1080p → 1440p. In a separate moving test the production receiver reads into private GPU memory with no CPU hash. Both the Metal validation run and the ad-hoc App Sandbox run on M6 delivered 60 of 60 moving samples at 250 s. Producer GPU p95 was 17.40 ms with validation and 14.59 ms in the sandbox. A previous sandbox trial delivered 59 of 60. These short runs measure GPU work and receiver acknowledgements. Display cadence and sustained output still need a live run.

For an offline handoff to another application, export one frame from the same pre-HUD stage. Use the dimensions printed by the export command for import. The dimensions can differ from the requested drawable when the canvas is scaled in the presentation pass.

```sh
bin=".build/Taipei Parity Preview.app/Contents/MacOS/TaipeiPreview"
"$bin" --export-clean --seconds 250 --height 1440 --out clean-250.rgb10a2
ffmpeg -f rawvideo -pixel_format x2bgr10le -video_size 2560x1440 \
  -i clean-250.rgb10a2 -frames:v 1 -pix_fmt rgb48be clean-250.png
```

The raw file has tightly packed rows in top-to-bottom order. Each little-endian 32-bit word holds ten bits each of red, green and blue starting at bits 0, 10 and 20, followed by two alpha bits. RGB is film-graded, tone-mapped sRGB. FFmpeg's importer above ignores alpha. The exporter is a single offscreen file write. Live texture sharing still uses the bundled receiver.

### Glass Orchid and the Neural Engine

**Shift-N** opens a solo comparison of the original, reconstruction and 4× error. The player holds the film, then restores the preceding play state. Choose **CPU + Neural Engine**, **CPU + GPU** or **CPU only** for a per-device comparison. If a model call fails on the first two routes, the player retries on CPU and displays the fallback. Click the magnifier to zoom all three views together. The decoder runs on demand and the comparison does not alter the film or its clean output.

The Mac uses the Windows 64×64×8 quantized texture, eight position features and the same 16 → 32 → 32 → 3 network. The 39,628-byte payload includes the grid, scales, offsets and FP32 decoder. The ratio compares that payload to a 512² RGBA8 image. The app bundles the original separately for scoring, so the ratio measures texture representation only. The HUD reports RGB PSNR on rounded 8-bit samples and the median of seven warm predictions. Feature preparation, model loading, readback and scoring are outside that timer.

`OrchidDecoder.mlmodel` is generated by `make-orchid-model.py` with coremltools 9.0 and NumPy 2.3.5. The build checks its SHA-256 and the original neural asset before Xcode compilation. No Python model dependencies are needed to build or run the player.

```sh
bin=".build/Taipei Parity Preview.app/Contents/MacOS/TaipeiPreview"
MTL_DEBUG_LAYER=1 "$bin" --selftest-tech-hud
BOO_HUD_PROFILE=1 "$bin" --selftest-tech-hud
xcrun xctrace record --template 'Core ML' --instrument 'Neural Engine' --instrument 'Points of Interest' --no-prompt --time-limit 15s --output "$TMPDIR/Orchid.trace" --launch -- "$PWD/$bin" --trace-orchid
```

Use the [Core ML and Neural Engine timelines](https://developer.apple.com/videos/play/wwdc2022/10027/) together. The HUD labels Core ML's preferred placement as a **compute plan**. For runtime attribution inspect the process's Core ML model-layer events and the hardware intervals contained in the `Orchid Auto`, `Orchid GPU` and `Orchid CPU` signposts. On the M6 with Xcode 27.2, the parity app reported `ANE_RUNTIME`, `MPS` and `BNNS` respectively for all three Glass Orchid layers in the Neural Engine, GPU and CPU runs. Each of 101 Neural Engine predictions contained a hardware interval. None of 101 CPU or 101 GPU predictions overlapped one. The ad-hoc App Sandbox run measured warm medians of 1.72 ms, 2.24 ms and 4.52 ms respectively. RGB PSNR was 32.35, 32.34 and 32.35 dB. These results apply to Glass Orchid only.

### Ray-traced glass

The Windows renderer draws primary glass with the opaque depth and ray passes when DXR is active. Only the raster path takes a later refraction snapshot. The matching Mac switch includes materials 3, 4, 18, 35 and 40 in the depth prepass and the original `PSRay` fragment in instance order. Material 21 shares the glass ray mask but keeps its original draw classification. The HUD reports the number of glass batches submitted on the last completed frame. The count includes panes that may be hidden by other geometry.

The Mac keeps a separate, frustum-culled snapshot list until it validates the frame’s acceleration structure and every primary pane. A missing or stale structure keeps the raster picture. Incomplete pane coverage keeps snapshot refraction. This option starts off and is independent of the four-path and spatial settings.

```sh
bin=".build/Taipei Parity Preview.app/Contents/MacOS/TaipeiPreview"
MTL_DEBUG_LAYER=1 "$bin" --selftest-ray-glass
```

The test counts queries from glass draws separately, compares the clean canvas with snapshot refraction, repeats the frame, and checks exact restoration after switching off. At 105 and 250 s it also compares unsplit High against the 16-tap resolve. Glass sets a far-depth sentinel to exclude its pixels from the spatial filter. The test compares every excluded RGB value before particles and checks physical and focus depth. This comparison uses two Mac routes. A matched Windows image comparison remains open.

### Froxel volumetric fog

Pause at 250 seconds and select **Froxel volumetric fog** or **FOG** in the compact HUD. Once the ray scene is ready the row shows **LIVE** and the last completed frame's volume shadow query count. Toggle fog to compare the same shot with analytic haze. Ray tracing and ray-traced glass stay enabled after this comparison. Switching either one off clears fog. Use **Restore defaults** to return to raster lighting.

The four exterior windows are 0–45, 82–90, 245–275 and 301–338.5 seconds, each ending before the listed end time. Shanghai uses broad skylight and local lamps, so the row shows **96×54×48** and **⌘T** reports zero shadow queries. The control is idle outside those windows and while refining a paused frame. If a draw lacks a current acceleration structure, complete pane coverage or volume resources, it keeps analytic fog. A missing library or failed pipeline makes the control unavailable.

The Metal kernels use the Windows `froxel_fog.hlsl` grid with logarithmic depth slices, directional shadows, cloud attenuation, city lights and the same phase functions. Three separable filters precede integration along the view ray. The scene keeps its distant haze. The volume covers the near segment once, after primary glass and before particles, neural processing and bloom. Each draw rebuilds the grid from scratch. On Mac the composite uses the internal scene resolution before spatial MetalFX. Windows with DLSS resolves before fog. Compare at native resolution.

```sh
bin=".build/Taipei Parity Preview.app/Contents/MacOS/TaipeiPreview"
MTL_DEBUG_LAYER=1 "$bin" --selftest-froxel-fog
BOO_FOG_PROFILE=1 "$bin" --selftest-froxel-fog
```

Set `BOO_HUD_CAPTURE_DIR` to an existing directory to save both versions of each shot. The profile compares native 1440p clean brightness and GPU time with the same ray and glass settings. The [M6 results](../../docs/UNIFIED_QA.md#volumetric-fog) exceed the 60 fps frame budget, so the effect starts off.

### Refine on pause

This optional control uses the original portable Windows accumulation shaders. While paused, the player jitters the projection using the 64-position Halton sequence, changes the path seed and narrows the spatial filter. It averages the HDR picture after glass and before particles, grading or the HUD. A persistent RGBA32F target holds the weighted mean of samples clamped to luminance 48. The blend weight is 1/N. Automatic refinement stops at 4,096 samples. Moving playback, the end card after playback stops, the orbital cutaway and a missing ray scene do not keep refining.

Seeks, resume, changed scene inputs, a changed canvas and rejected ray or spatial passes invalidate the history. Each sample uses the previous completed command on the film queue. Ordinary paused playback stays idle. With snapshot refraction, the Mac resolves spatial lighting before the glass pass. With ray-traced glass, the primary glass is already shaded when the resolve runs. Both paths accumulate the completed HDR picture. Live temporal denoising remains separate.

```sh
bin=".build/Taipei Parity Preview.app/Contents/MacOS/TaipeiPreview"
MTL_DEBUG_LAYER=1 "$bin" --selftest-held-history
BOO_HUD_PROFILE=1 "$bin" --selftest-tech-hud
```

The M6 gate checked every RGBA component of eight 640×360 samples against a double-precision sum at 105 and 250 s. The maximum error divided by max(1, absolute reference) was below 0.0000002 in both editions. The RMS change between consecutive graded 10-bit samples fell from 19.32 to 6.43 levels at 105 s and 18.60 to 6.52 at 250 s in Family. These figures compare the first two and last two changes. They measure settling on a paused image. They cannot establish motion stability. The first sample after reset reproduced the same HDR, distance, focus, clean canvas and final output at a cue in each of the seven acts.

### M6 shot at 105 s

Each row measures 21 consecutive 2560×1440 offscreen GPU frames after three warmups. Only the last row holds the film at 105 s. The others advance at 1/60 s per sample. The 540p comparison at 105 s drew 233 opaque ray batches with snapshot refraction and 244 with primary glass. Only the raster measurement meets the 16.67 ms budget in this specific shot. The ray modes remain opt-in.

| Route | Median | p95 |
| --- | ---: | ---: |
| Raster | 11.79 ms | 12.51 ms |
| Scene rays | 68.02 ms | 68.53 ms |
| Scene rays with ray-traced glass | 74.09 ms | 75.39 ms |
| Four diffuse paths | 125.54 ms | 128.66 ms |
| Four diffuse paths and 16-tap spatial resolve | 137.15 ms | 139.55 ms |
| Four diffuse paths, spatial resolve and ray-traced glass | 138.66 ms | 140.62 ms |
| Refine on pause, samples 4–24 | 129.72 ms | 131.73 ms |

### Remaining Windows comparisons

Track [Windows controls and comparisons](../../docs/USER_GUIDE.md) feature by feature. The M6 parity preview now has implementations for all 12 hardware checks. Gaps include matched scene comparisons and external clean texture sharing in the sandbox. The local clean RGB10A2 stage precedes the HUD. NVIDIA Reflex, DLSS, CUDA and NVENC are specific to Windows builds.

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

The preview samples the graded RGB10A2 texture after optional MetalFX and before the HUD. Metal writes Rec. 709 video-range NV12 directly into one of two reserved input surfaces. A serial worker requests hardware H.264 encode and decode at 1280×720 and checks both hardware properties for every decoded image. The next presentation can sample an image at most 100 ms old in both film and elapsed time. A seek, content change or resize of the clean texture or output invalidates previous images. Automatic changes to the internal resolution preserve the decoder when the clean and output dimensions stay the same. The shader handles startup, paused playback and missing or late images. Command-T reports hardware use only after a GPU command that sampled a verified result completes.

The test compares clean RGB10A2 words and presented BGRA pixels with the original path, checks the decoded image against the full-screen output within the presentation dither, and checks the inset interior separately from its label and border. It also exercises abandoned commands, stale work, missing resources, mode and edition changes, resizing, the cue boundaries and paused playback. The moving test reports distinct decoded images over 60 samples at 1440p output. Its offscreen timings exclude display presentation.

### Apple M6 offscreen checks, 12 December 2026

The sandboxed preview at 250 s measured 31.44 dB RGB PSNR between the clean 720p canvas and the first decoded image. The presented full-screen image matched the decoder to within one 8-bit step. The inset changed 29,562 interior pixels and zero pixels outside the monitor. The clean canvas was byte-identical. The missing-kernel message during the test is intentional.

The 60 moving samples after warmup all used MetalFX for 1440p output. The sandbox run sampled verified hardware on all 60, with 59 distinct decoded images, a maximum film-time delay of 33.34 ms, 9.27 ms worker p95 and 15.46 ms GPU p95. With Metal API Validation enabled, a separate run sampled hardware on all 60 with 58 distinct images and 19.59 ms GPU p95. The GPU and asynchronous worker timings overlap. These are short offscreen tests. Continuous 60 Hz presentation and visible playback still require an unlocked display.

A build without codec support passed the film-core test and reproduced the original `e9531eb` 720p PNGs byte for byte at 250 s with `--overlay` and with `--enable-signal-hijack` separately.

## Optional Madame N director

The parity preview includes the original Madame N model, the hardware codec and the scene ray pipelines. The director and codec can be selected in the HUD or by launch flag. Both the normal build and the parity preview without `--coreml-director` retain the scripted director.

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

The compute plan preferred CPU on all seven layers. A targeted Instruments run recorded zero Neural Engine hardware intervals and zero Core ML signpost rows, leaving execution-device attribution unresolved. The director makes no Neural Engine claim. The separate Glass Orchid decoder has its own runtime evidence above.
