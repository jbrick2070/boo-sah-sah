# Windows and Mac verification, 12 December 2026

The unified source includes the nine opt-in Mac renderer changes through `f02bccd`, Windows and shader work in `8b034a2`, and Mac playback in `e3cf332`. The staged Mac 2.4.2 build 5 package remains separate.

## Windows

The test PC used an RTX 5080 Laptop GPU with driver 32.0.16.2147 and integrated Intel graphics. Baseline Release built with the SDK installed but excluded. Hardware Release used Streamline 2.14.16. Both passed the PE dependency audit. Six hardware-build unit checks, Results Card, both interactive software tests, seven cues, the WARP benchmark protocol and the hardware integration suite passed during the batch. WARP verifies the protocol only. The media tests used synthetic content and injected failures. No live webcam was opened.

The 1440p Family regression captured 20, 82, 105, 125, 154, 250, 330 and 350 seconds. The initial rendering comparison produced 16 matching RGB10A2 hashes and the exact baseline manifest SHA-256 `3e120fde29d65ffe8712cee6b229f871c3b49f12fc1014a456e8120b8eb53f54`. The baseline was `b01f460`.

### Driver observations

These are separate five-second, 1280×720 windowed launches with Frame Generation off. They are short diagnostic windows, unsuitable for estimating an end-to-end latency reduction.

| Request | Effective | Samples | Simulation start to GPU end, mean | p95 |
| --- | --- | ---: | ---: | ---: |
| Off | Off | 59 | 28.47 ms | 30.10 ms |
| On | On | 60 | 16.70 ms | 20.56 ms |
| Boost | Boost | 60 | 12.91 ms | 14.44 ms |
| Legacy Warp | On | 61 | 16.60 ms | 20.95 ms |

The Intel adapter, startup bypass, missing PCL DLL and absent Streamline directory all presented frames and shut down cleanly with Reflex off, no samples and null timings. The 2× Frame Generation request reported supported but idle in that run. No generated frames or Reflex 2 Frame Warp are claimed. Driver failure simulations also covered refused deactivation and rollback. See [Reflex status](REFLEX_STATUS.md) for the build and diagnostic controls.

The hardware packaging script exercised setup, upgrade, rollback and uninstall. The staged base verification passed and the staged NVIDIA DLLs had valid signatures. This is local QA. Strict Store approval remains separate.

## Apple M6

- The shared shader transfer verified 15 inputs and 26 stages. The two-cue Metal API Validation split test passed at 640×360. At 105 s all 233 opaque batches used ray shading. At 250 s 196 used ray shading and 10 retained raster coverage. The four-path marker, clean image, guide, distance, focus and fallback checks passed. High spatial remains opt-in for diagnosis.
- The transport, soundtrack, captions, film core, 15 baked-physics samples, bird fixtures and 32 image comparisons passed. Each of the 25 Mac languages has 107 keys and matching format tokens. Sandbox tests checked Family in Arabic and Midnight in French with all four songs.
- The raster profile used 21 samples across seven acts, 60 warm-up and 240 timed frames per sample. At 2560×1440 output with Metal 4 SIREN, five samples were native and 16 used 1080p input with MetalFX. The median of shot medians was 9.74 ms. Worst GPU p95 was 14.07 ms, at 284 s. These are offscreen GPU times.
- A separate diagnostic copy dispatched Command-T through the AppKit menu and constructed the Technologies panel without ordering it onscreen. Song switching preserved mute and both comfort toggles changed state.
- An offscreen diagnostic sampled 61 consecutive frames at 60 Hz around each of 8, 75, 105, 150, 154, 195, 197, 250, 294, 330 and 350 s. All 671 frames had finite HDR values and each return seek reproduced the same 640×360 output bytes. The 154 s and 197 s views show the orchid through the columns. The shot changes at 150 s and 195 s are distinct from those times. Sparse, brief changes at 250 s warrant a visible review.

## Local Mac parity preview

The [single-page technology demo](../platform/mac-taipei/README.md#full-technology-demo) has separate evidence from the standard app and the Store build. Its optional paths leave the standard rendering defaults intact.

- At `f0bb7b4` the hardware-only VideoToolbox round trip reached the film and monitor. At `b92517c` the Core ML director matched 1,024 reference inputs with zero category changes. It has no verified Neural Engine execution. At `5b6ae67` the separate Glass Orchid comparison had 101 of 101 automatic predictions overlap a Neural Engine hardware interval. The GPU and CPU controls each had zero overlaps.
- At `4cf6744` clean output sent RGB10A2 frames to a bundled XPC service. Metal API Validation in Family and a separately signed App Sandbox run in Midnight each matched 15 independent SHA-256 comparisons across the seven acts, including both 2560×1440 native and MetalFX output. The hardware H.264 full-screen and monitor paths preserved that clean image. Busy, paused retry, seek, edition, resize, in-flight stop, unsupported format, timeout and late completion checks passed. Removing the bundled receiver from a separate sandbox test copy produced the expected unavailable diagnostic.
- The receiver completed 60 of 60 moving GPU reads with 14.59 ms producer GPU p95 in the sandbox. Metal API Validation measured 17.40 ms p95. An earlier sandbox sample delivered 59 of 60. Saturation can drop frames. These are one-second offscreen measurements. Private XPC does not establish external application interoperability.
- Refine on pause passed in Family with Metal API Validation and in Midnight under App Sandbox. The 640×360 checks covered all seven acts and exact first-sample restores, including 154 and 197 s. At 105 and 250 s the weighted RGBA32F means matched the independent double-precision reference within 2×10⁻⁷ scaled error for eight samples. The gate also verified luminance clamping, the 1/4096 blend weight and rejected ray publications. The 1440p profile at 105 s measured 132.25 ms GPU p95 for held samples and 12.52 ms for moving raster. The sandbox clean-output regression completed 60/60 reads at 14.47 ms p95.
- Both English and Arabic offscreen HUD checks passed with 16 switches, including the O shortcut, repeated-key suppression, acknowledgement in Technologies, paused sample count, ray-traced glass, seek and moving restore. The 25 Mac catalogs have 164 matching keys and format tokens. The standard build omitted the XPC service, passed the film core checks and exactly reproduced the previous 960×540 PNGs at 154 and 250 s.
- The [primary glass test](../platform/mac-taipei/README.md#ray-traced-glass) isolated glass ray queries and saw a clean image change at all 11 cues in both editions. At 640×360 in Family, glass issued 92,616 queries at 154 s and 25,128 at 197 s. Every repeated capture and switch-off restore matched exactly. Omitting one pane from the acceleration structure preserved High spatial lighting elsewhere and matched snapshot glass. Stale and missing structures restored the raster image. At 105 and 250 s the spatial pass left all 70,766 and 26,346 excluded pixels unchanged. The previous split test still passed with 233 ray batches at 105 s and 196 ray plus 10 raster batches at 250 s.

### Walls and flicker

The original prototype combined a procedural flower and background with the mesh. The current film uses the mesh renderer across the cuts at 150 and 195 s. In the offscreen captures at 95, 154 and 197 s, the skyline remains open between the columns and the central orchid has no upper duplicate. The small flower at left in the wider 197 s view is one of the side planters authored on both platforms. Verify these shots in motion on the display.

Around 250 s a diagnostic build held only the six Shenzhen rotor angles at frame 14,984. All other motion, including camera tracking, kept advancing. The original rotation is 38 rad/s on both platforms. Across frames 14,970–15,030 at 60 Hz, the test counted a one-frame reversal when the final green channel differed from the middle sample by more than 48 levels and returned within six levels of the first. Each cell totals 59 overlapping three-frame comparisons.

| Output | Original motion | Fixed rotor angles | Reduction |
| --- | ---: | ---: | ---: |
| 640×360 | 47,164 | 740 | 98.43% |
| 1080p → 1440p MetalFX | 624,003 | 20,406 | 96.73% |
| Native 1440p | 728,552 | 28,647 | 96.07% |

The original 360p peak of 947 pixels ending at frame 14,985 fell to 19. The center image matched exactly in both runs. The experiment isolates rapid blade motion as the main source of that local peak. It leaves other highlights and reported flicker elsewhere unresolved. Production rotor motion and filtering remain unchanged.

The `7dc6114` follow-up used six 61-frame offscreen runs at 640×360. It reproduced exactly 47,164 whole-frame reversals with moving blades and 740 with the angles held. The freeze-anchor frame at 14,984 matched byte for byte. The two quay boxes outside the aircraft had 269 and 57 reversals with moving blades and 240 and 54 with held angles. The brightest water patch below the aircraft had zero reversals by this threshold in all six runs. Its mean adjacent-frame green difference was 1.32 levels with all effects active. This metric measures one-frame changes above 48 green levels and can miss smaller or slower variations.

Disabling bloom raised whole-frame reversals to 47,449 and lowered the water patch from 180 to one pixel at or above green level 210 in the center frame. Disabling particles reduced whole-frame reversals to 46,120, with the reduction concentrated around the aircraft. It left both quay counts and the 180 bright water pixels unchanged. Neither diagnostic change addressed the quay reversals, so the renderer keeps the authored effects. This comparison used static screen regions and offscreen output. Visible shimmer remains a separate review.

#### Motion near the orchid cuts

The M6 sampled 1,824 offscreen frames at 2560×1440 across Family and Midnight. Each edition used native 1440p, spatial MetalFX at 1080p → 1440p and opt-in temporal MetalFX at the same scale. It measured 31 frames centered on each cut at 150 and 195 s and 121 frames each around 154 and 197 s. Four preceding frames warmed each sequence. Across all routes and both editions the largest adjacent-frame change in each cut window landed on the authored cut. Temporal history reset on the exact cut and stayed continuous throughout the two longer windows after warm-up.

The inspection sheets show the authored canopy arches in the shot ending at 150 s, then the close orchid through the open columns. In the wide shot around 195 and 197 s the smaller left orchid stays attached to its own planter, and the skyline remains open behind both. The sampled frames show no reappearance of the prototype walls or upper duplicate.

Reversal counts below use every other row and column of the 1440p output. The measurement excludes triples spanning each cut. Detail uses mean horizontal green difference between those sampled pixels at the center playhead. The archived diagnostic also reports per-region peak counts and mean frame-to-frame changes.

| Edition and time | Native reversals | Spatial reversals | Temporal reversals | GPU p95 in ms, native / spatial / temporal |
| --- | ---: | ---: | ---: | ---: |
| Family 154 s | 7,736 | 13,253 | 1,662 | 16.230 / 11.631 / 14.143 |
| Midnight 154 s | 7,836 | 12,240 | 1,740 | 16.084 / 11.585 / 14.117 |
| Family 197 s | 28,822 | 26,446 | 6,532 | 11.840 / 8.844 / 10.979 |
| Midnight 197 s | 22,647 | 21,110 | 6,632 | 11.826 / 8.834 / 11.017 |

At 154 s temporal reduced reversals by 86–87% against spatial. At 197 s the total fell by 69–75%, driven by the center of the shot. In Family the two outer regions together increased from 309 to 1,874 reversals. The native-to-temporal detail measure decreased from 6.016 to 3.323 at 154 s and from 5.043 to 2.971 at 197 s. These results support keeping temporal opt-in and preserving the authored scene. See `.build/qa-orchid-motion-769ccf1.zip` for both editions' tables, inspection sheets and probe source. The desktop was locked during this batch, so on-display motion and full-film cadence remain pending.

## Full moving-frame QA on M6

Two isolated Family test builds rendered all 21,600 frames at 1/60 s spacing and an additional end frame at sample 17,280,000. A simulated playhead supplied time and the bundled score supplied the reactive bands. The test checked the active scene against the cue manifest, a one-sample tolerance on time conversion, command completion, GPU timing and output dimensions. It read 11 horizontal strips of each 2560×1440 image. Neither run contained a repeated or black strip set. This sparse test cannot detect every artifact. It does not play audio or present to a monitor.

| Automatic resolution | Native 1440p | 1080p → 1440p | GPU median | GPU p95 | GPU p99 | GPU maximum |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Before, `f5e4a85` | 6,120 | 15,480 | 9.335 ms | 12.554 ms | 13.184 ms | 23.286 ms |
| Warmed measurements per output height | 11,610 | 9,990 | 10.461 ms | 13.122 ms | 13.760 ms | 17.858 ms |

In both runs only frame zero exceeded 16.67 ms of GPU time. The second run kept 5,490 more native frames. A single cold frame no longer reduces the whole scene's resolution. Exact counts can vary with GPU load. These offscreen measurements exclude display waits, window compositing and CPU time. The revised test used the same renderer and Auto policy as the candidate, before the final paused-frame retry reset and expanded layout assertions.

The [live presentation audit](../platform/mac-taipei/README.md#live-presentation-audit) records drawable presentation timestamps separately from GPU completions, including in clean playback. Automated tests cover missing, invalid, duplicate and out-of-order timestamps, a one-second gap, a rewind and the final sample. Physical display cadence still requires the unlocked desktop.

### Regression checks on the revised player

- The separately built standard app passed all 32 image checks. It matched the previous 960×540 PNGs at 154 and 250 s byte for byte. At 118 s the largest difference between tensor and scalar SIREN output was 6/255 against the 10/255 limit. No shared film or Windows files changed since the tested Windows baseline at `e9531eb`. Windows results above are from that earlier run.
- The original H.264 test sampled hardware on 58 of 60 frames when Auto switched to MetalFX during measurement. A controlled switch at constant 720p output reproduced the lost frame. The codec now keys its input on the clean texture and output dimensions. Native → MetalFX → native retained hardware video. A changed output size, seek, content change, expiry or missing kernel still triggered fallback. The moving 1440p retest sampled hardware on 60 of 60 frames with 58 distinct decoded images, a maximum age of 33.34 ms and 14.97 ms GPU p95. The clean receiver completed 60 of 60 reads at 14.55 ms producer p95.
- The English Metal validation and sandboxed Arabic Midnight HUD tests exercised all 16 controls. AppKit measured all 23 caption strings in 25 languages, four window sizes and both panel positions. The tests also checked restored centering, delayed presentation accounting, native resolution, MetalFX, Catmull-Rom fallback, and the fixed 1440p timed drawable. The sandbox test exercised all four songs, a jump and a scrub. The 154 s diagnostic flip matched the vertically reversed reference exactly. CLI capture at 360 s stayed in the last scene.
- The 11-cue glass test, held-frame restarts across all acts, transport checks, score and song checks and both director routes passed. Sixty moving 1440p frames used director predictions with 14.81 ms GPU p95. The director's Neural Engine status remains unverified.

## Neural shading in the parity preview

The [two dashboard controls](../platform/mac-taipei/README.md#neural-shading) run the original 16→32→32→3 model and its HDR comparison. The M6 ran Family with Metal API Validation and Midnight with an ad-hoc App Sandbox signature. The full dashboard fits the initial 960×540 window. The offscreen English and Arabic checks exercised 18 controls, including active and idle badges, completed-frame PSNR and restoring the underlying setting after comparison. All 25 Mac catalogs have 166 keys.

- An independent FP32 evaluation used the pinned Windows weights and the actual ungraded scene and linear distance at 8, 65, 95, 105, 154, 197, 213, 228, 250 and 333 s. The checks covered all pixels on 176×99 and 171×96 canvases and 640×360 at 250 s. Across both editions the largest tone-mapped RGB component error was 0.000387 with Metal 4 tensors. The forced FP32 route stayed below 0.000121 including the separate Family `--no-tensor` run.
- The live quality calculation compares the predicted RGB with the analytic grade before the split. GPU scores ranged from 54.48 to 63.46 dB. Recomputing from the stored half-float image on CPU agreed within 0.06 dB. The archived Windows film captures cover the default path. Matched Windows images with neural shading enabled remain open.
- Both halves, the centre stripe, alpha and both depth attachments passed. The orbital cutaway bypassed inference. Resizes and seeks preserved earlier submission counters. Disabling the grade restored the original HDR, clean canvas and output exactly. Combining the grade with ray glass and High spatial resolve changed the picture and restored the previous output exactly on disable.
- Each edition passed 18 independent receiver hashes. The neural grade appeared in the clean texture and the broadcast monitor stayed out of it. The hardware H.264 and receiver fallback tests passed. With grading off, the sandbox receiver read 60 of 60 moving frames at 14.39 ms producer p95.
- The default parity route passed 32 image checks before the final pipeline caching and expanded test changes. The final standard and parity builds passed the film core checks and reproduced the old 154 and 250 s PNGs byte for byte. The standard app still has 15 controls and omits the neural shading library and receiver. No Windows or shared assets changed.

The table reports whole-frame GPU p95 for 60 moving Family frames per cell after five warmups, with a 2560×1440 offscreen target. The two native tensor samples fit the 16.67 ms GPU budget. The FP32 fallback exceeded it. Neural shading remains opt-in, and Auto learns its resolution independently.

| Route | Starting at 105 s | Starting at 250 s |
| --- | ---: | ---: |
| Raster baseline | 12.500 ms | 12.803 ms |
| Metal 4 tensor grade, native | 13.812 ms | 14.059 ms |
| Metal 4 tensor grade, 1080p with MetalFX | 9.726 ms | 9.395 ms |
| FP32 grade, native | 19.588 ms | 19.801 ms |

## Presented M6 audit at `2e51230`

One uninterrupted, windowed Family run with `--no-overlay --duration 360 --height 1440` reached the end of both the score and the picture. The preview submitted 21,592 commands, all completed. Metal reported 21,590 distinct positive presentation timestamps, one skipped presentation, one duplicate timestamp and zero missing callbacks. The display averaged 59.95 fps with a 16.67 ms p95 gap and 66.67 ms maximum gap. The largest step in the film was 55 ms. GPU median was 13.22 ms, p95 14.59 ms and maximum 35.74 ms. Auto used a 2560×1440 output drawable with variable internal resolution. The window was smaller than the drawable.

The live views near 95, 154 and 197 s showed the original central orchid, open skyline and smaller side planter in the wide shot. No floating duplicate or solid wall obscured the scene in those samples. The 228 s caption and end card appeared. The waterfront still showed bright highlights at 250 s. The sampled views leave temporal flicker and subjective audio quality open. The local log is in `platform/mac-taipei/.build/qa-live-2e51230/`.

## M6 radiance cache

The [radiance cache](../platform/mac-taipei/README.md#radiance-cache) uses the Windows training pattern, multilayer network, four feature grids and optimizer. The background pass leaves the image unchanged. Only the amber comparison replaces the right half of the scene. Tests used Family with Metal API Validation and Midnight under an ad-hoc App Sandbox signature.

- In both editions the first GPU training loss agreed with a CPU evaluation of all 16,384 samples within 0.000001. The first update changed more than 42,000 grid parameters and at least 440 network parameters by more than 0.0001. At 105 s the mean loss over redraws 89–96 was under 1.34% of the mean over redraws 2–9. This is learning on a fixed input.
- The independent CPU evaluation used the updated parameters to check every predicted pixel at steps 1, 96 and 98. Maximum component error divided by max(1, reference) stayed under 0.0015 for FP16 tensor inference and 0.00047 for FP32. A separate `--no-tensor` launch used FP32. Training always used FP32. No Windows screenshot with this mode enabled was available for comparison.
- The checks covered odd and even canvas dimensions, the centre stripe, ungraded left side, bilinear reconstruction, alpha and depth. A secondary view left the parameters and prediction unchanged. The cache persisted through cuts, a seek, temporary disable and a resize. Orbital bypass, clean image restoration and explicit reset passed.
- English and Arabic offscreen HUD checks passed with 20 controls and one expanded panel. The Mac catalogs have 168 matching keys in 25 locales. The two comparisons were mutually exclusive and restored the previous settings. Both editions passed 21 receiver SHA-256 comparisons including background learning, visible comparison and exact restore. The hardware codec checks and the shared neural shading tensor path passed. The sandbox receiver read 60 of 60 moving frames with a 14.21 ms producer p95 in its separate test.

Each cell below reports the whole frame's GPU p95 over 60 moving Family frames after five warmups. Output was 2560×1440 offscreen. The display audit above precedes the cache work.

| Cache mode | Starting at 105 s | Starting at 250 s |
| --- | ---: | ---: |
| Training and FP16 inference, native | 13.067 ms | 12.937 ms |
| FP16 comparison, native | 14.085 ms | 13.668 ms |
| FP16 comparison, 1080p with MetalFX | 9.784 ms | 9.152 ms |
| FP32 comparison, native | 14.373 ms | 14.287 ms |

### Live HUD and regression checks

The [muted live check](../platform/mac-taipei/README.md#live-hud-check) passed in English Family and sandboxed Arabic Midnight. The first diagnostic waited for key-window focus even though drawable callbacks can arrive without it. The revised check requires actual positive presentation timestamps and successful control actions. The initial 1920×1080 HUD samples reported 61.03 render and 60.00 presented fps in Family and 60.92 render and 58.95 presented fps in Midnight. These are brief samples during startup.

- AppKit mouse events reached the training and grading rows, both A/B buttons and the 720p ceiling. Switching comparisons and restoring the underlying grade succeeded in both layout directions. The compact, docked and expanded views, Command-T panel, Glass Orchid, resume and native full-screen round trip passed.
- At 95, 105, 154 and 197 s the selected ray glass path reported 11 glass batches per shot in each edition. Held High refinement reached at least two samples, then resumed moving spatial rendering. Core ML director inference, hardware video in the monitor and full-screen V, O receiver acknowledgement and reset passed. These tests used mute and cannot establish audible quality.
- The separate standard build omitted both neural libraries and the receiver, passed the 15-control HUD and film core checks, and matched the prior standard PNGs at 154 and 250 s. The parity preview with its experiments off matched the same PNGs. No Windows code or shared assets changed.

### Volumetric fog

The [froxel fog switch](../platform/mac-taipei/README.md#froxel-volumetric-fog) passed offscreen on the M6 in English Family with Metal API Validation and Arabic Midnight with ad hoc App Sandbox signing. Both previews ran the production draw path and the 21-control dashboard test. The 960×540 panel fit without scrolling. All 25 catalogs had the same 169 keys. The standard app omitted the fog library, passed its 15-control HUD check and matched the prior standard and disabled parity PNGs at 154 and 250 s. Both film core checks passed.

- At 8, 25, 38, 85, 250 and 315 s the grid changed the clean image and preserved physical depth, focus depth and HDR alpha. At 250 s the GPU counted 248,832 shadow queries and 56,552 occlusions. At 85 s the Shanghai skylight used zero shadow queries and 417,885 nonzero local light samples. The 11-cue primary glass test also passed with Metal validation.
- A double-precision CPU check started from the GPU's filtered volume and integrated all 5,184 columns. A separate check used the GPU's integrated volume and reconstructed 2,405 composite pixels per shot. Maximum component error divided by max(1, absolute reference) stayed below 0.000246 and 0.000776 respectively. These comparisons cover integration and compositing. They do not independently validate the injected light.
- The first and last frames in each of the four windows used the volume. The first frame after each window returned to analytic fog. Orbital cuts, resize, seek, switch-off, allocation failure and retry, snapshot glass, stale or rejected ray scenes, held refinement and return to moving High passed. Repeat renders matched exactly. Across 12 adjacent pairs at 60 Hz starting at 250 s, RGB10 RMS change divided by the same pair's analytic change ranged from 0.942 to 0.950 for Family and 0.923 to 0.933 for Midnight. The test isolated fog by disabling particles. A wider flicker review remains open.
- Both editions passed 24 receiver SHA-256 checks. They included a 1080p scene scaled to 1440p through MetalFX with fog and the local monitor enabled. Disabling fog restored the analytic feed exactly. The 60-frame moving receiver test used the default scene settings.

For native 2560×1440 Family, the Windows preferred DXR values come from `wincap.json` in the saved `qa-e9531eb.zip`. The Mac uses the same clean RGB10-to-8 conversion and luma weights. The iDream capture directory was no longer present over wired SSH. Only hashes and summary statistics were available. These measurements compare brightness, without establishing pixel parity or which fog path Windows used.

| Film time | Windows mean luma | Mac rays and glass, analytic | Mac rays and glass, volume |
| --- | ---: | ---: | ---: |
| 20 s | 0.611577 | 0.646658 | 0.611604 |
| 82 s | 0.240862 | 0.264959 | 0.241839 |
| 250 s | 0.232562 | 0.257188 | 0.233775 |
| 330 s | 0.257864 | 0.263210 | 0.257888 |

Whole-frame GPU p95 over 21 moving frames after three warmups per mode, native 1440p Family offscreen, with particles, scene rays and primary glass enabled.

| Start | Analytic | Volume |
| --- | ---: | ---: |
| 16 s | 23.147 ms | 20.522 ms |
| 85 s | 28.780 ms | 26.259 ms |
| 250 s | 45.778 ms | 45.378 ms |
| 315 s | 46.726 ms | 41.373 ms |

Even the fastest volume sample group exceeded the 16.67 ms budget. Raster lighting and analytic haze remain the defaults. The later unlocked live checks passed the fog row at 250 s, held bypass and moving restore in English Family and sandboxed Arabic Midnight, first with the original 21 controls and again with temporal scaling added.

### Temporal MetalFX

The M6 ran [the temporal scaler](../platform/mac-taipei/README.md#temporal-metalfx) offscreen with Metal API Validation in English Family and ad hoc App Sandbox signing in Arabic Midnight. The new motion pass reuses scene geometry, identity keys, previous transforms and baked cloth. It draws after the main depth and glass passes. The scaler receives unjittered current-to-previous motion, normalized camera depth and a mask for unreliable history. At `2bf320a` the HUD listed 10 of the 12 supported hardware checks as implemented. The [subsequent ray denoising checks](#metalfx-ray-denoising) cover the eleventh.

- At 640×360 the CPU check examined 8, 38, 85, 105, 154, 197, 250 and 315 s and their next frames. Motion depth covered every identified physical surface pixel. All 14,242 Family and 14,251 Midnight clear disocclusion candidates rejected prior history, as did the 2,189 and 2,199 offscreen reprojections. In Family, 9,608 unmasked moving pixels differed from camera-only reprojection by more than 0.25 px plus rounding tolerance. Each edition supplied 55,284 previous deforming vertices across the samples.
- The checks covered cuts at 82, 90, 150, 195, 245 and 331 s, rewind, resize, secondary draws, edition changes, orbital and held bypass, native resolution and forced spatial fallback. Three submitted command buffers reproduced the serialized sequence byte for byte. The forced fallback restored the spatial result exactly. Reversing the jitter sign in a diagnostic increased 540p green reversals at 154 s from 477 to 6,889. The selected sign matches the projected pixel displacement.
- Both editions passed 30 clean receiver SHA-256 comparisons. They included 1080p to 1440p temporal reconstruction, monitor isolation, seek and exact spatial restore, then motion with primary ray glass and fog. In the separate default moving test the receiver read 60 of 60 frames under validation and 59 of 60 in the sandbox. The receiver can drop a busy frame.
- Both final muted live HUD checks passed with 22 controls in one page. The mouse reached Temporal MetalFX at 720p on a 1080p drawable and restored spatial scaling. Both comparisons, the compact and docked views, full screen, Command-T, Glass Orchid, ray glass, fog, held refinement, Core ML, H.264 and clean output worked. The initial short samples measured about 58 distinct presentations per second. They do not replace the earlier full-film audit. The 25 catalogs have 171 matching keys.
- Both builds passed the film core checks. The standard build passed the 15-control HUD and all 32 image checks including the scalar SIREN comparison at 118 s. Its maximum channel difference was 6/255 against the 10/255 limit. The prior standard, new standard and default parity previews produced identical PNGs at 154 and 250 s. Windows sources and shared assets were unchanged.

The Family comparison used native 1440p and the same 1080p input size for both upscalers. It sampled 21 moving frames around each orchid shot and 61 around 250 s after three warmups. The table gives whole-frame offscreen GPU p95 and total green reversals using the criterion above. PSNR uses all final RGB channels at the center playhead against the matching native frame.

| Time | GPU p95 in ms, native / spatial / temporal | Green reversals, native / spatial / temporal | PSNR in dB, spatial / temporal |
| --- | ---: | ---: | ---: |
| 105 s | 13.154 / 9.808 / 11.609 | 7,268 / 9,491 / 3,035 | 27.990 / 30.701 |
| 154 s | 16.390 / 12.020 / 14.300 | 5,067 / 8,741 / 1,169 | 29.088 / 32.128 |
| 197 s | 12.194 / 9.428 / 11.337 | 18,142 / 16,733 / 4,421 | 28.422 / 30.876 |
| 250 s | 14.510 / 18.770 / 11.111 | 728,552 / 624,003 / 637,565 | 24.727 / 27.140 |

Temporal reduced reversals against spatial by 87% at 154 s and 74% at 197 s, but raised them by 2.17% around the rapidly rotating blades at 250 s. It also softened fine detail. At 154 s the mean absolute horizontal green difference was 4.54 levels native, 5.94 spatial and 2.06 temporal. In the 360p to 540p diagnostic the temporal route increased reversals at all three orchid shots. Leave temporal opt-in and preserve the authored rotor motion. A wider shimmer and highlight review remains open.

### Hardware codec shutdown

An early live reset crashed on the Metal completion queue in `CVMetalTextureCache::bufferBackingNotInUse` during release of a decoded surface. Each input and output surface now retains its own cache through the release of its Core Video mapping. The regression test stopped the codec and confirmed destruction of the worker session before submitting an already recorded GPU read. Twelve such stops passed in each edition. Both moving runs sampled verified hardware on all 60 frames. The sandbox run saw 58 distinct frames, maximum age 33.34 ms and GPU p95 14.84 ms. The final live resets exited cleanly.

### MetalFX ray denoising

The M6 parity preview filters moving four-path ray lighting in linear HDR at 1:1. The [ray denoising switch](../platform/mac-taipei/README.md#metalfx-ray-denoising) is opt-in. This was the eleventh implementation. The [interpolation tests](#metalfx-frame-interpolation) cover the twelfth.

English Family passed Metal API Validation and Arabic Midnight passed in an ad hoc App Sandbox. Each denoising run used eight consecutive frames at each of 8, 85, 95, 105, 154, 197, 250 and 315 seconds. The independent CPU check read back each last frame at 640×360. It checked world normals, both albedos, roughness, camera projection, visible depth, motion, material coverage and the exclusion mask. The history mask rejected all 6,231 detected disocclusions in Family and all 6,238 in Midnight. The bypass preserved 740,988 and 740,651 pixels respectively, including glass, sky and cutouts. Alpha stayed exact. The samples contained zero invalid guides and zero nonfinite filtered results.

At 250 s the Family pass included 198 opaque ray batches, 10 raster batches and 1,273,192 ray queries. At 154 s the high-frequency luma response at 19,474 silhouette pixels fell from 0.02538 to 0.01537. The orchid and pane boundaries stayed visible, though the image still has noise around the glass. At 250 s the initial unblended filter softened emissive windows and reduced PSNR to 34.113 dB. The final blend in scene-linear RGB uses one third filtered light for curtain walls, 45% for water and 85% elsewhere. The skyline retains more detail, with residual softness around the quay and rotor. A reduction in high-frequency response alone cannot establish improved detail or motion stability.

The Family measurements compare the last moving frame against eight held High samples at the same instant. Each RGB channel uses x/(1+x) after clamping negative values to zero. PSNR covers only eligible pixels before fog, particles and postprocessing. The raw column uses the input to MetalFX. Spatial High uses its own lighting weights and 16-tap filter. These figures measure agreement with a local reference. Windows image matching and longer moving comparisons remain open.

| Time | Raw dB | Spatial High dB | MetalFX denoised dB |
| --- | ---: | ---: | ---: |
| 105 s | 32.523 | 36.073 | 37.583 |
| 154 s | 30.907 | 35.187 | 37.026 |
| 197 s | 31.681 | 35.388 | 36.900 |
| 250 s | 37.062 | 37.591 | 38.941 |
| 315 s | 34.601 | 35.316 | 37.271 |

All twelve shots improved by 1.350–2.117 dB over spatial High, including four additional checks at 120, 218, 266 and 327 s. An initial cold replay gave different pixels after a held frame. Synchronous initialization of the MetalFX scaler made all tested replays exact. Seek, cut, held restart, orbital bypass, resize, rejection and forced spatial and raster fallback passed. The temporal upscaler now also preserves the High path when selected separately. Both temporal modes cannot run together.

The M6 offscreen timing runs included ray-traced glass and particles, with 21 moving frames after three warmups per group. The table gives whole-frame GPU p95 at 1440p output. Even the reduced input exceeded 16.67 ms. Keep raster lighting as the playback default.

| Time | Spatial High 1440p | Denoised 1440p | Denoised 720p with spatial scaling |
| --- | ---: | ---: | ---: |
| 105 s | 132.159 ms | 149.865 ms | 53.755 ms |
| 250 s | 122.881 ms | 134.343 ms | 42.994 ms |

Both editions passed the temporal scaling regression and 35 exact clean receiver comparisons, including denoising with glass, volumetric fog and 1080p scaled to 1440p. The separate moving receiver check read 60/60 default frames under validation and 59/60 in the sandbox. Both muted live checks passed the 23-control single-page HUD, real denoising click, held bypass, moving restart, Command-T, full screen, mini and docked layouts, comparisons, director, hardware video and clean output. The 25 catalogs contain 172 matching keys. The standard HUD retained its 15 controls. Both builds passed film core checks and their default 154 and 250 s PNGs matched the preserved standard preview byte for byte. The Windows sources and shared assets did not change.

### MetalFX frame interpolation

After the display change and restart, macOS reported an Odyssey G80SD at 3840×2160 and 240 Hz. The former LS32D80xU reported 60 Hz. The [opt-in interpolation control](../platform/mac-taipei/README.md#frame-interpolation) requests 120 callbacks per second on a compatible screen. The film remains on the audio clock. A single command queue renders each new source and computes an intermediate image. The next refresh presents the saved source. Only a positive, distinct drawable timestamp counts as a presentation. A native presentation wins a tie. Late, zero, duplicate and expired evidence passed the counter tests.

The first 1080p test showed 231 real and 225 generated images, with a recent rate of 110.61 Hz. Allowing 7 ms minimum spacing between presentations reduced the risk of rounding two 240 Hz refreshes up to three. Each subsequent muted window ran for about four seconds around the orchid at 105 s. Counts cover the full measurement including warmup. Rates use the most recent two seconds before draining callbacks.

| Render → output | Real shown | Generated shown | Distinct source Hz | Combined Hz | p95 gap |
| --- | ---: | ---: | ---: | ---: | ---: |
| 720p → 720p | 248 | 245 | 57.94 | 115.40 | 12.500 ms |
| 1080p → 1080p | 243 | 240 | 58.21 | 115.91 | 12.501 ms |
| 1080p → 1440p | 253 | 250 | 58.79 | 117.08 | 12.501 ms |

All submitted commands completed and all drawable callbacks arrived, with zero skipped or duplicate timestamps. Each test paused, resumed with fresh history and restored 60 Hz. These observations leave a gap to sustained 120 Hz. No 240 fps claim follows from the screen refresh rate.

The offscreen gate rendered real frames at ±1/120 s from a matching midpoint. An initial cold result copied an endpoint, so the player discards the reset image and the following two intervals. Each tested midpoint after warmup differed from both inputs. Depth and motion use the film geometry, including actors and cloth, or the temporal upscaler's existing pass. The gate verifies six cuts, held and orbital bypass, seek, dropped ticks, resize, HUD isolation, endpoint presentation, exact fallback and disable. The two editions passed nine comparisons each at 640×360. Four Family checks at larger sizes compared all clean RGB channels, coded at ten bits. The average column measures a simple pixel average of the endpoints.

| Time | Render → output | Hold dB | Average dB | MetalFX dB |
| --- | --- | ---: | ---: | ---: |
| 105 s | 1080p → 1080p | 38.243 | 41.540 | 40.850 |
| 154 s | 1440p → 1440p | 34.468 | 38.082 | 36.747 |
| 197 s | 1080p → 1440p | 34.668 | 38.469 | 37.830 |
| 250 s | 1440p → 1440p | 27.088 | 29.316 | 30.244 |

MetalFX improved agreement over a held frame in all 13 Family shots. Endpoint averaging scored higher on the three large orchid samples. At 250 s MetalFX preserved more of the moving rotor than a hold by this measure, with visible residual ghosting and softer skyline lights. At 85 s about 11.5% of pixels on the small image differed by over 10% of full scale in at least one channel. Keep interpolation opt-in.

The single HUD now contains 24 controls with 174 keys in each of 25 catalogs. Both live mouse tests reached the new row and restored 60 Hz. The English Family preview showed 80 original and 75 generated frames during this part of the test. The sandboxed Arabic Midnight app showed 68 and 66. Both also passed full screen, dock, compact, Command-T, the two comparisons, glass, fog, held refinement, denoising, hardware video, director and clean output. Each edition passed 39 exact receiver hashes, including a displayed midpoint while the receiver held the real source, and 60/60 reads in a separate moving test.

For each offscreen configuration the M6 rendered three warmups and 21 measured moving pairs. The table measures GPU time for the whole source draw including midpoint generation. The extra screen refresh for the saved source is outside this measurement.

| Time | 720p p95 | 1080p p95 | 1080p → 1440p p95 | Native 1440p p95 |
| --- | ---: | ---: | ---: | ---: |
| 105 s | 8.037 ms | 13.118 ms | 15.303 ms | 19.668 ms |
| 250 s | 7.149 ms | 12.080 ms | 14.397 ms | 19.746 ms |

### Local HUD installer

The [local HUD packaging mode](../platform/mac-taipei/README.md#local-sandbox-package-for-the-full-hud) used version 2.4.2 build 6 as provisional local metadata. It embedded `org.boosahsah.hudlocal.clean` inside `org.boosahsah.hudlocal`. Both ad hoc signatures verified with hardened runtime and sandbox entitlements. The receiver has no file grants. The local installer was unsigned. After expansion, deep signature verification passed and every file matched the sandbox app used for the live test. The test did not install into Applications. Both an attempt to reuse the test stage and an attempt to select the reserved Store stage were refused before writing. The SHA-256 of the original build 5 installer remained unchanged.

The lightweight build kept its 15-control HUD, passed film core and the full reference check, and produced identical default PNGs to the earlier preview and the full HUD build at 154 and 250 s. The changes are Mac-only. No Windows regression rerun was required for these files.

## Remaining release checks

The muted soundtrack regression advanced a simulated film clock to sample 10,944,000 at 228 s, then let AVAudioPlayer play through the final 100 ms of Neon Orchid at zero volume. The real completion callback started track two at zero volume without moving the film clock. Injected completion and decode errors from the retired player had no effect. A five-second seek and a simulated score playhead swap kept the new song and mute state. The English and Arabic App Sandbox soundtrack runs and the transport suite passed. The December 13 live results below cover picker cancellation and the audible transition.

The bundled Neon Orchid FLAC ends at 228.000 s. Decoding both FLAC boundaries at 48 kHz gave final Neon Orchid samples of 131/115 and initial Acid Lotus samples of 486/−531 in signed 16-bit stereo. Those values characterize the source files. Actual handoff timing and audibility depend on player scheduling. Both generated score WAVs had smaller adjacent-sample steps at 228 s than their respective local two-second 95th percentiles.

### Offline clean-frame interchange

The Mac CLI can now export a single packed little-endian RGB10A2 frame from the same pre-presentation stage as its bundled receiver. At 250 s the 656×369 and native 2560×1440 Family exports matched the archived receiver's whole-frame SHA-256 exactly. The lightweight app and parity preview also matched each other at native 1440p. With scalar caustics the export reported 2560×1440 with MetalFX and 1920×1080 when the presentation pass would have scaled the source with Catmull-Rom. The ordinary 250 s PNG matched the previous preview byte for byte.

The App Sandbox test wrote to its own container. Metal API Validation accepted the padded readback and the exported file held tightly packed rows. FFmpeg independently read all 242,064 pixels in the 656×369 file and wrote a 16-bit RGB PNG. Its maximum normalized channel difference from the packed source was 0.0000141. FFmpeg ignores the alpha bits in this import. This verifies offline import by an independent application. Third-party live texture interoperability remains open.

### Matched Family feature captures

A new diagnostic linked the clean `e9531eb` Windows source in an isolated D3D12 and DXR build on the RTX 5080 Laptop GPU. The existing build library was older and did not activate the requested neural pass, so its images were discarded. The Mac diagnostic used the `7dc6114` renderer and shader cache. Both sides rendered native 2560×1440 Family frames at the same authored playheads without HUD or upscaling. The cue, asset manifest and neural weights matched by SHA-256. All six Windows captures matched their reset repeats.

- **105 s, neural grade with raster lighting.** Both platforms used FP32 GPU shader inference. Windows reported shading active only in the requested image. The Mac grade produced 59.92 dB against its analytical reference.
- **250 s, froxel fog with scene rays.** Windows reported two fog dispatches across the two captures with fog enabled, and zero in the control. The Mac reported 248,832 fog queries, with 56,552 shadowed.
- **154 s, orchid with scene rays and primary glass.** Windows verified scene DXR in the enabled capture. The Windows switch changes the whole ray path, including glass. The Mac captured that same transition and a separate hybrid-to-primary-glass comparison with 2,105,724 primary glass queries. There is no glass-only Windows counter in this diagnostic. Both enabled views show refraction through the petals and the open skyline.

Metrics below use RGB8 levels after area-downsampling each native capture to 640×360. The Windows images are clean canvas exports. The Mac PNGs pass through the output conversion. The within-platform RMS columns measure each effect against its own control. The last column measures the difference between those two signed changes at each pixel.

| Feature | Mac effect RMS | Windows effect RMS | Mac vs Windows PSNR with effect on | Effect difference RMS |
| --- | ---: | ---: | ---: | ---: |
| Neural grade | 6.889 | 6.861 | 44.32 dB | 0.554 |
| Froxel fog | 9.062 | 9.090 | 38.72 dB | 0.746 |
| Scene rays and orchid glass | 16.957 | 16.639 | 39.58 dB | 2.623 |

This gives one matched playhead per feature. It leaves motion comparisons and independent Windows glass attribution open. The local `.build/qa-matched-94db807.zip` archive contains the contact sheets, capture manifest, code, hashes and metrics. Windows native PNGs are in `D:\boo-scratch\matched-94db807\captures-exact`.

High ray rendering remains opt-in and exceeds the 60 fps budget. Review wider shimmer and longer interpolation cadence on the new display. Distribution signing and Store validation remain open.

The 1440p muted six-minute audit on the Odyssey began with the desktop unlocked. macOS locked during the run, and the test window was closed after 2 minutes 52 seconds. That run produced no full-film timing report.

### December 13 full playback at 60 Hz

The current `769ccf1` parity app completed the full Family film in a muted window with the HUD hidden. The M6 reported the 4K display as LS32D80xU at 60 Hz. The output drawable was 2560×1440 with Auto internal resolution. All 21,565 submitted frames completed. Metal recorded 21,562 distinct presentations, three skipped timestamps, zero duplicates and zero missing callbacks. It averaged 59.90 fps. The display gap was 16.67 ms at p95 and 66.67 ms at maximum. The film reached 360.000 s and GPU time was 14.58 ms at p95. A live orchid view showed the central flower with the skyline visible through and around its petals.

The separate 1080p HUD run showed the expanded dashboard on one page. Command-O opened the native audio file sheet. Clicking Cancel returned focus to the player with Neon Orchid still selected and playback active. Live views at 2:34 and 3:18 showed the original central orchid and open skyline. The soundtrack advanced to Acid Lotus with audio response active. The listener reported no obvious interruption and heard a possible tick or drum hit at the start of Acid Lotus. The bundled Acid Lotus file peaks at 3,780 out of 32,768 in its first 50 ms and at nine over the following 50 ms, which is consistent with a brief attack in the source. The listening check did not capture system audio.

The HUD run finished at 245.489 s with 14,655 distinct presentations, four skipped timestamps and zero missing callbacks. Its p95 display gap was 16.67 ms. This interactive run included the native file sheet and had a maximum gap of 616.67 ms. The local logs are in `platform/mac-taipei/.build/qa-live-769ccf1.rxUd0kcj/`.
