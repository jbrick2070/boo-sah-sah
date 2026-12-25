# Quality pass, 24 December 2026: progress and evidence

Branch `quality-2026-12-24`, from 2.6.0 (`4fe6bd8`). Nothing is pushed, published or submitted, and no version number has changed. Windows results are from the RTX 5080 laptop, Mac results from the M6 Mac mini.

The starting points were `review_2026-12-24.md`, `sprint_2026-12-24.md` and `graphics_direction_2026-12-24.md`. Every claim taken from them was checked in the source first.

## Engineering fixes

| Item | What was wrong | Status | Proof |
| --- | --- | --- | --- |
| E1 Camera | The webcam kept recording behind file pickers, menus and message boxes | Fixed, `21f2dbb`, `70b9ee7`, `7ae751e` | Unit tests for `CameraSession` and `DialogsAfterCleanFrame` |
| E2 Solo range | Steps, 2- and 10-second jumps and Restart could leave a hardware Solo's range; looping changed the film's own setting | Fixed, `21f2dbb` | Unit tests |
| E3 Mac film time | Film time passed through `Float`, which cannot name every 60 fps frame late in the film | Fixed, `7a8cfb5` | The C++ film core gives back the exact sample for all 21,601 frame positions and for one sample either side of the seven act starts |
| E4 Mac paused blur | A paused or sought frame kept motion blur from the last move | Fixed, `7a8cfb5` | Motion-blur self-test |
| E5 Orbit | The caustic field and the bird workload ran in a shot that shows neither | Fixed, `ad6ba50` | `OrbitalShotLeavesCityWorkIdle` fails without the fix |
| E6 Comparisons | CUDA and Tensor A/B also changed the lighting: at 30 s, 38 % of the pixels differed with CUDA on both sides | Fixed, `ad6ba50` | `ComparisonsChangeOneThing` fails without the fix |
| Mac band timing | Blocks of a custom track drifted where 1/60 s is not a whole number of samples: by 490 ms at 22.05 kHz and 225 ms at 32 kHz over the film. 44.1 and 48 kHz never drifted | Fixed, `7a8cfb5` | Self-test, with 44.1 and 48 kHz as controls |
| Load-sensitive tests | A lost wake-up in the fake camera, and time limits that a busy PC failed | Fixed, `55267e1` | Repeated runs |

## Code quality and optimization

| Item | Finding | Decision |
| --- | --- | --- |
| Shader lists | The two Store package checks had missed 23 and 15 shaders that the player loads | Fixed, `b95d719`. A package without `neural_nrc_infer_cs.cso` or `m8_spout_blit.cso` now fails both checks; 2.6.0 passed it. The names 2.6.0 listed by hand are pinned again; see Deep review |
| Motion blur start | Its pipeline was compiled on the render thread, inside the first moving frame | Fixed, `0ed45ec`. A start-up worker compiles it |
| Mac automatic scaling | A scene scaled down once stayed at 1080p until the app closed | Fixed, `18efb28`, `7ae751e`. It can return at a cut, twice at most |
| Shader size | The new light grew every shader database, and the package had 1.5 MB left under its limit | Fixed, `8024742`. The scene shaders are now smaller than in 2.6.0; see Package size |
| CUDA and Tensor results | They pass through system memory on their way to Direct3D. The README said "GPU-resident" | Wording corrected. Sharing memory between the two would be a project of its own |
| Ray tracing surfaces | Five surfaces of 48 bytes a pixel in total (177 MB at 1440p, by arithmetic) are created whenever ray tracing is available, also while it is switched off | Left alone. Creating them on demand would move the wait into the moment someone switches it on |

## Picture: the last light in the orchid

Commit `149fcaa`, film time 5:34 to 6:00. The camera, the cut at 5:38.5, the music and the skyline are unchanged. `--no-keepsake-light` turns it off on Windows, and benchmarks always run without it.

| Film time | What changed |
| --- | --- |
| 5:34–5:37.4 | Two in five city rooms go dark one after another. They keep a fifth of their light, so the skyline still reads |
| 5:34.4–5:38.4 | Warm light runs down the petals' veins into the heart. Petals bend the view at their edges |
| 5:38.5–5:45.5 | The flower's light lies on the counter round the vase until the sun outshines it |
| 5:38.5–6:00 | The bathroom without ray tracing gets window sunlight, object shadows, contact lines, a round glass vase and a mirror that shows the room. Mirror steam clears in uneven patches |

With Reduced Motion the light rises and falls in place instead of travelling.

![5:36, 5:39, 5:42 and 5:47 without ray tracing: 2.6.0 on the left, this branch on the right](images/keepsake_light_raster.jpg)

![The same frames with ray tracing](images/keepsake_light_rt.jpg)

What was proved about it:

- With the switch off, frames match 2.6.0 to within 1/255.
- `KeepsakeLightAcrossTheCut` renders one frame before 5:33, 90 frames before the cut, both sides of it, and 20 and 90 frames after it, for Family, Midnight, Reduced Motion together with Reduced Flash, and Lite. It runs without ray tracing. The light never changes a frame's mean brightness by more than 0.057 on a scale of 0 to 1. It adds no jump from the cut frame to the next one, and a replay after a seek is identical.
- `KeepsakeRoomMatchesMesh` compares the planter, tumbler, bottle, vase, basin, towel and leaf shapes that the shader uses with the real model, and the height of the spout. It does not check where the faucet stands, the mirror's shadow, the cabinet or the windows.
- Playback of 5:34 to 5:44 shows no more flicker than 2.6.0.

Not done: the plan's viewing test with five fresh people. A still cannot show whether viewers notice the transfer.

## Independent reviews

Three models reviewed the diff without seeing each other's findings: Gemini Helium, Claude Sonnet 5.5 and Codex Sol. Every finding was checked in the source before anything changed. Helium and Sonnet led to `70b9ee7`; one of Helium's findings was wrong and was left alone. Sol then reviewed that code and found three more, all real, fixed in `7ae751e`:

1. Opening the window menu stops the camera, so a dialog chosen from it no longer waited and opened over the frozen last picture.
2. Two dialogs asked for while loading opened over the loading screen instead of after the first frame.
3. On the Mac, growing a small window in the middle of a shot could count as a cut and change the resolution there.

Sol tried and failed to break the Solo transport, the orbital cut, the CUDA and Tensor comparisons, Mac film time, the blur worker, the shader lists and the light's constants.

Sonnet then reviewed `7ae751e` and the smaller shader, `8024742`, in a fresh session. It confirmed no defect that affects the film or the dialogs. It checked every place that chooses a leaf pipeline and found no other material that can reach one. It named one narrow case that stays as it is: if graphics fail for good between asking for a dialog and the next frame, that request is lost, and asking again works.

## Performance

Times are GPU milliseconds a frame. Lower is better.

**Windows, light off against on, RTX 5080 laptop.** `--keepsake-cost` alternates 24 frames without the light and 24 with it, so clock changes reach both sides. Each figure is the median of three runs. The test leaves the film's default upscaling requested (DLSS Quality and Ray Reconstruction) and does not record whether the card used it, so the sizes below are output sizes.

| Path | 336 s | 340 s | 347 s | 354 s |
| --- | --- | --- | --- | --- |
| Lite, 540p, median | 1.73 → 1.74 | 0.82 → 0.97 | 0.66 → 0.76 | 0.65 → 0.69 |
| Lite, 540p, p95 | 2.23 → 2.23 | 1.11 → 1.26 | 0.96 → 1.12 | 1.00 → 1.02 |
| Showcase raster, 1440p, median | 8.81 → 8.68 | 5.85 → 6.62 | 4.53 → 4.95 | 4.61 → 4.96 |
| Showcase raster, 1440p, p95 | 9.81 → 9.93 | 6.27 → 7.10 | 4.96 → 5.36 | 4.96 → 5.37 |
| Showcase with rays, 1440p, median | 32.00 → 32.07 | 19.48 → 19.45 | 19.52 → 19.52 | 19.06 → 19.10 |

Earlier runs showed up to 4 ms more at p95 at 336 s. That was the test and not the light: a new window has a slow patch about 70 frames in, and it always fell on a turn with the light on. Runs with the light off on both sides, and repeats of 336 s in the same window, showed no such gap. The test now lets the window settle first.

**Mac mini (M6), 2.6.0 against this branch.** Alternating runs of 120 frames on an idle Mac, median of three. No figure moved by more than 0.1 ms between runs.

| Size | 330 s | 336 s | 340 s | 347 s | 354 s |
| --- | --- | --- | --- | --- | --- |
| 1440p, median | 12.12 → 12.29 | 18.03 → 18.31 | 11.59 → 12.39 | 10.08 → 10.67 | 9.92 → 10.37 |
| 1440p, p95 | 12.94 → 13.14 | 18.98 → 19.53 | 12.52 → 13.71 | 10.81 → 11.40 | 10.65 → 11.11 |
| 1080p, median | 8.16 → 8.30 | 12.00 → 12.33 | 7.48 → 8.04 | 6.58 → 6.89 | 6.44 → 6.69 |
| 1080p, p95 | 8.99 → 9.18 | 12.86 → 13.27 | 8.28 → 8.94 | 7.33 → 7.64 | 7.21 → 7.47 |

**The plan's cost target was missed.** It asked for at most 0.20 ms more at p95, and for no extra cost where 2.6.0 was already over budget.

- On the RTX 5080 without ray tracing, the light costs nothing measurable at 336 s and 0.4 to 0.8 ms more at p95 in the bathroom. With ray tracing it costs nothing measurable, and Lite pays at most 0.2 ms.
- On the M6 at 1440p the light costs 0.5 to 1.2 ms more at p95. At 336 s the M6 was already over 16.7 ms, at 18.0 ms. It is now 18.3 ms.
- Playback on the Mac should not look slower. Automatic scaling treats 4:35 to 6:00 as one scene, and 2.6.0 already passed its 14 ms limit there, so the Mac plays this shot at 1080p with MetalFX in both versions. At that size the highest p95 is 13.3 ms. Someone who jumps straight to 5:40 at 1440p also stays under the limit, at 13.7 ms.
- Most of what is left on the M6 comes from bathroom code that does not run at 336 s but makes the shader larger. Compiling the bathroom as a shader of its own would remove most of it.

**2.6.0 against this version, RTX 5080, 336 s with rays.** One early run looked 3.5 ms slower. Three alternating rounds did not repeat it: median 29.4, 29.9 and 25.9 ms for 2.6.0, and 29.3, 25.7 and 27.1 ms for this version.

**First start.** With the driver's cache defeated on purpose, the ray-traced leaf pipeline compiles in 2.8 s instead of about 22 s. The start still takes 52 s, as in 2.6.0, because the main ray-traced pipeline compiles beside it and needs 22 to 24 s.

## Package size

A test package was built from `6c5c6d9` with all 40 shader databases. It is **471,596,262 bytes, 37.9 MB smaller than 2.6.0** (509,470,439), and 39.4 MB under the limit of 511,000,000. It still carries version 2.6.0.0 and has not been uploaded, so it is for testing only. A release needs a new version number and new databases.

| Part, compressed | 2.6.0 | Test package | Change |
| --- | --- | --- | --- |
| 16 AMD databases | 89.6 MB | 66.2 MB | −23.4 MB |
| Three Intel databases | 36.3 MB | 26.1 MB | −10.2 MB |
| 21 NVIDIA databases | 86.8 MB | 83.4 MB | −3.4 MB |
| Shader files | 4.1 MB | 3.3 MB | −0.8 MB |
| Everything else | 292.7 MB | 292.6 MB | −0.1 MB |

| Check | Result |
| --- | --- |
| Database audit, and strict package check with the limit unchanged | Passed, 40 databases with 2,952 pipelines |
| Files in the package | The same list as 2.6.0 |
| Installer and ZIP tests | Passed |
| Player from the package: six Showcase runs, one Lite, one with software rendering | All exit cleanly. Showcase takes 71 of its 80 pipelines from the database. The first start took 33 s and later ones about 7 s, as in 2.6.0. One run took 6.6 s to close; it did not happen again |

**Speed of the two packages at 1:28, Showcase with rays, RTX 5080.** Eight alternating runs each with the quality locked gave a median of 23.3 ms for the new package and 23.6 ms for 2.6.0. That scene is close to the point where the app lowers its quality by itself. In another eight runs each without the lock, both versions did so twice.

### The estimate before it

The risk was the 40 shader databases, because each holds its own copy of every scene shader. To estimate them, 2.6.0's recorded pipelines were given the new shaders and compiled for five kinds of GPU:

| Database | Compressed, 2.6.0 | First version of the light | Now |
| --- | --- | --- | --- |
| NVIDIA RTX 50 (GB203) | 4.11 MB | +0.12 MB | −0.16 MB |
| AMD Navi 48 | 5.49 MB | +0.04 MB | −1.45 MB |
| AMD Navi 31 | 5.45 MB | +0.07 MB | −1.42 MB |
| Intel BMG | 12.22 MB | +0.18 MB | −3.29 MB |
| Intel PTL | 10.51 MB | not measured | −3.24 MB |

The first version would have grown the package by about 4 MB, past the limit. The shader files themselves are 0.8 MB smaller. Scaled to all 40 databases, the estimate was about 37 MB less than 2.6.0. The test package confirmed it.

The saving comes from the pipelines for leaves. They compiled all 42 materials and only ever draw two. Sixty frames, thirty moments of the film with and without ray tracing, were compared before and after: 54 are identical, five differ by 1/255 and one has a single different pixel. The first step, which gave the bathroom mirror a cheaper sky, changed only the mirror's bright rim.

## Validation

**Windows**, on `8024742`:

| Check | Result |
| --- | --- |
| Both builds, `x64-release` and `x64-hardware` | Built without errors |
| Unit tests | 79 of 79 |
| `ctest` on the hardware build | 18 of 18, including the full GPU suite, captures and the film stress test |
| Comparisons, orbit, motion blur, the light across the cut | Each has its own test in the GPU suite. The off switch is checked by the unit test `KeepsakeLightSwitch` and inside `KeepsakeLightAcrossTheCut` |

`BooFilmStress` failed once earlier in the day. On the first run after a shader change, recovering from a lost GPU took 34.5 s against a limit of 30 s, because the driver compiled the new shaders in the middle of it. Every later run passed; the first of them recovered in 5.4 s. 2.6.0 also failed its own first run on the same day, for memory growth. The limit was not changed.

**Mac**, on the same shaders:

| Check | Result |
| --- | --- |
| Plain and parity builds | Built without errors |
| `check.sh` | Passed. 1440p profile: median 10.7 ms, p95 13.5 ms |
| Windows frames at 336, 342 and 347 s | Matched at 46.9, 47.5 and 50.4 dB |
| The other 27 reference frames | Not touched, all still met |
| Self-tests run on the final shaders | Passed: dashboard, fog, temporal, director, and the ray gates for receivers, lighting, city, high path, deformation, glass and split |
| Self-tests last run on `7ae751e`, one shader change earlier | Passed then: transport, captions and soundtrack, which draw nothing; and clean output, motion blur, film codec, sandbox, denoising, interpolation, live dashboard and live input in both editions, which draw the film and are to be run again before a release |

`--selftest-ray-lighting` cannot check 342 or 347 s, because it needs visible sky. 2.6.0 has the same limit.

**RTX 4060 laptop** (RTX 4060 Laptop GPU and Intel Iris Xe), with the same Windows build. A live stream was running on that laptop, so the tests ran at low priority on a Windows desktop that is never shown. **Its speed figures do not count.**

| Check | Result |
| --- | --- |
| Unit tests | 79 of 79 |
| GPU suite, one process for each test | 26 of 26. The Spout test was left out, because OBS on that laptop could have shown its picture |
| Player on the RTX 4060 | Lite at 1:40, 5:36 and 5:47, and Showcase with rays at 5:36 and 5:47: no warnings or errors |
| Player on the Iris Xe | Lite at 5:36 and 5:47, both versions: no errors. One warning, that `--lock-quality` is ignored on integrated graphics, as intended |
| Pictures at 336, 339, 342 and 347 s, with and without rays, against the RTX 5080 | Seven of eight match at 67 dB or better. The eighth, 336 s with rays, is slightly brighter on the 4060 (35.7 dB) |

- The brighter frame is not a fault. Volumetric fog is on by default only for the RTX 5080, a rule from 2.4.0. With `--no-froxel-fog` on the 5080, that frame matches the 4060 at 78.9 dB.
- The first start took 118 s with 2.6.0 and 95 s with this version, while the driver compiled the shaders. Later starts took 15 to 18 s. After its first run, each version also stayed in memory for more than a minute after closing, past the test's time limit, so the script ended both. Later runs were gone after a second.
- On the Iris Xe in Lite at 347 s, four alternating rounds gave a median of 8.8 ms for 2.6.0, 8.8 ms with the light off and 9.8 ms with it on. At 336 s there was no difference. This is a hint of the cost, not a measurement.
- Not done there: pictures from the Iris Xe, and speed on an idle laptop.

## Deep review

After the test package, the finished work (`b4ec025`) went to two more reviewers that had not seen it: Codex (gpt-6.3-astra) and Gemini Neon. Each read four areas on its own: the Windows app, the renderer and scene shader, the Mac player, and tests, tools, packaging and documents. Codex reported 87 findings and about two dozen shorter notes; Neon reported 49 in five reports (its renderer area was split in two after the first run ended with nothing after 40 minutes). Many are the same finding twice.

Nothing was taken on trust. Six readers then went through every Codex claim in the source and compared it with 2.6.0. Neon's claims, and the claims that weigh most, were read by hand. Nothing was built or run for this section except the checks named under "Fixed in this pass", so a finding marked "by reading" has not been seen on screen.

**Result.** Two findings weigh medium, and both come from this change. No finding is worse. Most of the rest are small, were already in 2.6.0, or concern what a test proves. Four claims were wrong.

### Fixed in this pass

| Finding | What was done | Proof |
| --- | --- | --- |
| **Medium, new.** The Store package checks took their shader names only from a search of the source. The list was longer than 2.6.0's, but no name was guaranteed any more, and the strict check no longer named the three SM 6.10 shaders (Codex D14) | The 47 names that 2.6.0 listed by hand are pinned in `tools/shader_inventory.py` and stay required whatever the search finds. The tool fails if its search loses one. `verify_store_package.ps1 -Strict` names the three SM 6.10 shaders again | Tool tests 9 of 9. The strict check passes on the test package (471,596,262 bytes) and on its staged folder. On a copy of that folder it fails when an SM 6.10 shader, a pinned shader, or a shader 2.6.0 never listed is taken out |
| The inventory tool accepted an empty SM 6.10 or test-rig shader (Codex D15) | It now reports one | Tool test |
| Neon then reviewed this fix itself. It confirmed that the 47 names equal 2.6.0's lists and that no package 2.6.0 refused can pass now, and found four small gaps | All four are closed: the two scripts check the tool's exit code before they read its answer and no longer count an empty answer as one name, the tool reads only files, and two tests were added | `make-msix.ps1` packed the staged folder again and its own check passed (473,070,218 bytes before Store compression, the same as before). The strict check still fails on a copy with a shader taken out |
| Wrong or too strong sentences in this document, `README.md`, `CHANGELOG.md`, `docs/USER_GUIDE.md`, `PRIVACY.md` and the Mac README | Corrected in place; the list is under "Documents" below | Each new sentence was checked against the code line it describes |

### New in this change, still open

| What goes wrong | Where | Weight |
| --- | --- | --- |
| **With ray tracing, the city's windows dim when seen directly (5:34 to 5:38.5) but keep their full light in reflections and through the orchid's glass.** The dimming is applied only to the surface the camera sees. The same holds for the flower's lit veins and for the warm pool on the counter: a reflection of the flower has no veins, and the counter seen through the vase has no pool. The same shader is the Mac's optional ray path. `KeepsakeLightAcrossTheCut` runs without rays, so no test sees it (Codex B2; Neon) | `assets/shaders/m2_mesh.hlsl:2676–2699`, `:2816–2826`, `:2530`; the single calls are at `:3990`, `:4975`, `:4789` | Medium for the windows, low for the veins and the pool |
| With the webcam picture on and the film paused, the first benchmark gesture on a controller only switches the camera off. The request is then dropped; a second gesture works (Codex A6, D4; Neon) | `src/app/main.cpp:3179–3180`: two values are reset every frame | Low, certain |
| After a menu has stopped the camera, one more frame can show the last camera picture with its red label (Codex A1, D2; Neon) | `src/app/main.cpp:4622–4662` | Low |
| A controller's exit prompt that waited for a frame without the camera can appear later, after the situation it was asked in has gone (Neon) | `src/app/main.cpp:4759–4769` | Low |
| Ctrl+L pressed again while the first frame is being drawn opens the world portal twice in a row (Codex A7; Neon) | `src/app/window.cpp:787–795`, `include/boo/camera_session.hpp:100–109` | Low |
| A camera start that is refused at once does not mark the request as refused (Codex A5). Needs four stuck camera sessions and two presses in one frame | `include/boo/camera_session.hpp` | Low |
| Bathroom without ray tracing, the drawn shadows: the vanity shades a wedge of floor that its real shape does not cover, and lets sun onto the wall under it that its underside would block; the top 4 mm of the counter's front edge is 35 % darker, with a hard step; the round vase switches abruptly to the room's reflection when its bent view leaves the screen (Codex B6, B8; Neon) | `assets/shaders/m2_mesh.hlsl:3602–3610`, `:3639`, `:3366–3372` | Low. Whether a frame of the film shows any of them is not settled |
| The same shadows with the sun moved by hand in Explore: leaf shadows come loose from the plant, things on the counter can shade the drawers through the marble, and the mirror can shade a wall the sun reaches (Codex B7; Neon) | `assets/shaders/m2_mesh.hlsl:3588–3600`, `:3554`, `:3582–3587` | Low. Explore only |
| Without ray tracing, the vase's glass length through its two thin walls is worked out and then overruled by the older minimum of 28 mm, so the vase is still tinted as solid glass, as in 2.6.0 (Neon) | `assets/shaders/m2_mesh.hlsl:4906–4907` | Low. A choice of look, not a fault on screen |
| The copied area behind glass is padded for the old bending reach (11.4 % of the height) and the new reach is up to 18.2 % for the vase and 14.8 % at a petal's edge. Past the copied area the shader reads an older picture (Codex; Neon, which rated it high) | `src/render/trilogy_renderer.cpp:4223` | Low, and not shown to reach the screen. One constant |
| Mac: full size can return in the middle of an act if the window was being resized, or 120 Hz interpolation dropped out, when the act began. Frames still in flight at the old size use up to two of the five warm-up frames (Codex C2, C3; Neon) | `platform/mac-taipei/FilmMeshPass.swift:404–411` | Low. Only above 1080 lines |
| Mac, Terminal only: `--seconds 359.99999` plays from 0:00, and `--profile <height> --seconds 1e15` stops the process. 2.6.0 refused both (Codex C12, D10) | `platform/mac-taipei/main.swift:2038`, `FilmRenderer.swift:265` | Low. By reading, not run |

### Already in 2.6.0

None of these is a regression. The first seven are worth fixing with the list above.

| What goes wrong | Where | Weight |
| --- | --- | --- |
| Click the CODC pill, then press a camera bookmark (F2 to F7): the bookmark's camera sits over the wrong part of the film (F2 gives 253.5 s, not 343.5 s) and the film loops 245 to 275 s underneath (Codex A10, D7; Neon) | `src/app/main.cpp:1114–1118` | Low, the most visible |
| Closing the window while a resize or quality change is still working hides the window and leaves the camera on until that work ends (Codex A3) | `src/app/window.cpp:571–576` | Low |
| A `W` meant to stop the camera is dropped if the window is dragged or loses focus in the same frame. The label stays on, so the viewer can see it (Codex A4, D1) | `src/app/window.cpp:461–466`, `:859–860` | Low |
| Motion blur is the only compute pipeline created root signature first. `include/boo/d3d12_psdb_helpers.hpp` says that order makes the bundled shader database miss, so it is probably compiled again at every start (Neon) | `src/render/motion_blur.cpp:76–83` | Low. By reading; the miss was not measured |
| Mac: with your own song longer than six minutes, the picture stops answering the music after the song's sixth minute, until the song loops (Codex C17) | `platform/mac-taipei/Soundtrack.swift:371–372` | Low |
| Mac: a song file replaced on disk and opened again in the same session is drawn from the old analysis (Codex C16) | `platform/mac-taipei/Soundtrack.swift:301–303` | Low |
| Mac: Next Act skips an act when pressed within 10 ms of a boundary. Paused on the last frame of an act, that is the usual case (Codex C10) | `platform/mac-taipei/Transport.swift:313–317` | Low |
| Mac: `.` on the finished film steps the picture back one frame, and a refused step still resets motion history. 2.6.0 stepped back too (Codex C4, C9; Neon) | `platform/mac-taipei/Transport.swift` | Low |
| Mac: switching Reduce Motion off during playback can streak one frame when temporal upscaling or ray denoising is on (Neon; Codex C7) | `platform/mac-taipei/main.swift:466–467` | Low |
| A device can be activated just after a stop was asked for. No picture is published (Codex A2) | `src/media/media_foundation_input.cpp:570–588` | Low |
| The number keys do not clear a pill's Solo, so the CUDA Solo can run with CUDA switched off. A Solo that had ended starts playing by itself after the NPU comparison when looping is on (Codex A13, A14) | `src/app/main.cpp:3831–3845`, `:2751–2758` | Low |
| The built-in score moves on for 12 ms after a pause and during Explore, so it can drift from the picture (Codex A15) | `src/audio/engine.cpp:1079`, `:2307–2321` | Low |
| The dashboard says BAKED CLOTH during the Earth shot (Codex B9; Neon) | `src/render/trilogy_renderer.cpp:4517–4531` | Low |
| The Solo Tensor wipe and the neural "shading solo" view cancel each other, and the left half is then labelled NEURAL ON without it (Codex B11). The Store package does carry the SM 6.10 shader this needs | `src/render/m1_taipei_slice.cpp:214–218` | Low |
| A start-up worker that cannot be started sends the film to its fallback (Codex B3; Neon). The same unguarded start is made more than a dozen times earlier in the same start-up | `src/core/pipeline_compiler.cpp:46–55` | Low |
| Neither package check refuses an extra shader file (Codex D13; Neon) | `scripts/verify_store_package.ps1` | Low |

About twenty more were confirmed by reading and change nothing a viewer can see, or need a command line no one uses: Codex A8, A11, A16, A17, A18, A20, B4, B10, C1, C8, C11, C13, C14, C15, C20, the Mac notes T4 to T6, D12 and D32, and Neon's out-of-range times on the Mac.

### Tests that prove less than this document said

None of these changes the film. Each is a place where a later mistake could pass unnoticed.

| Test or tool | The gap |
| --- | --- |
| Three window tests (`neverTookForeground`) | Relaxed in this change so that the PC's owner can switch windows during a run. They now also pass if a test window took the foreground and lost it to another program (Codex D26; Neon). The proof to restore: count activations of the test's own windows |
| Both test programs | A dedicated suite with a mistyped `--only` name, or `--part 80/80`, runs no test and exits 0 (Codex D16, A21, B13; Neon). The registered runs pass neither option |
| `KeepsakeLightAcrossTheCut` | Rays are off. Its 0.01 limit compares the cut frame with the next one, not the frame before with the cut. Nothing checks the end at 5:45.5. Reduced Flash is tested only together with Reduced Motion (Codex B-T1, D27; Neon) |
| `KeepsakeLightCost` | Prints "with rays" from what was asked, not from what ran, and prints no size (Codex D23, B12; Neon). On this PC the rows with rays are 19 to 32 ms against 4.5 to 8.8 ms, so rays did run |
| `OrbitalShotLeavesCityWorkIdle` | Its workout setting releases no birds, and "idle" is read from a flag (Codex D25, B-T2, B-T3; Neon). The check on the four authored birds does fail without the fix |
| `ComparisonsChangeOneThing` | Tests the off-screen copy of the fix, not the live player's three lines, and passes where CUDA or the tensor path is missing (Codex D24; Neon) |
| `KeepsakeRoomMatchesMesh` | Does not check the faucet's place, the mirror's shadow, the cabinet or the windows (Codex D28; Neon) |
| Camera unit tests | A late cancel can reach a fake camera whose settings have left the stack. The test can crash or fail now and then; the player is not affected (Codex A19, D18, D19; Neon) |
| Hero video capture | A start between 286 and 300 s fails on the Earth shot, as in 2.6.0, and the raster switch has no positive check (Codex D22; Neon) |
| Mac self-test gates | Two frames a cut cannot form an interpolation pair; live-input prints its results and does not check them; the clean-output gate accepts an older acknowledgement with the same hash (Codex C5, C6, C18, C19, C-T1, C-T2). All but one were in 2.6.0 |

### Left as designed

- **Bird Camera through the Earth shot.** Neon rated it high that Bird Camera keeps the city, the caustic field and the birds running from 4:55 to 5:01. Any camera of the viewer's own has always replaced that shot (`src/render/m1_scene.cpp:27–31`, unchanged from 2.6.0), and the city then needs that work.
- **Moving or resizing the window leaves the camera on** while the picture stands still (Neon). The user guide says so.
- **Restart inside the NPU comparison** goes to the film's start, as every other jump there does (Codex A9, D8; Neon).
- **CUDA particles against their stand-in** are thinned, clipped and lit differently on purpose, because one side has 8,192 particles and the other at least 65,536 (Codex B1; Neon). Making them equal would understate the stand-in.
- **The bathroom mirror without ray tracing** shows the baked dawn in its window patch, a size trade noted in the code (Codex B5). Neon adds that from 5:38.5 to 5:46 the patch is at full dawn while the real sky is still rising, and that it is darkened like a room wall. 2.6.0 drew the whole mirror from that baked dawn, so the patch is smaller now; by Neon's own reading the film's camera does not see the window in the mirror.
- **The light's switch has no end time.** Only the glow and the pool end at 5:45.5; the bathroom changes run to 6:00 (Codex).
- **A Solo that does not loop stops on its own last frame.** At that end, and on a forward step or jump there, the picture can therefore go back by at most one sixtieth of a second (`src/core/clock.cpp:167–175`; Codex A12, D9; Neon). Not visible.

### Where the reviewers were wrong

- **Neon:** the README is wrong about which Mac build is in the App Store. It is right: the parity build ships. The Mac README was the stale one.
- **Neon:** a pause does not reset upscaling history on the Mac. It does, through `transport(seeking:)`.
- **Neon:** Reduce Flashing streaks a frame like Reduce Motion. The poses do not change, so nothing can streak.
- **Neon:** line endings can break the manifest. That came from the review copy, which lacks `.gitattributes`.
- **Weights.** Codex called 11 of its 16 transport findings medium, and six on the Mac; after reading, none is above low. Neon called eight renderer findings high. One is the medium finding above, one is by design, one touches only a test helper, and five are low. Codex's reports did not say which findings were already in 2.6.0: in the app, renderer and Mac areas more than half were.
- **Details.** Codex asked to "restore the stored hardware preference" where none is stored, called a miss that heals at the next seek "permanent", and gave a wrong cause or an impossible example for three Mac test gaps. Its try/catch for the start-up worker would have hung start-up.

### Not settled without running

- Whether a dialog released after a present that Windows reported as hidden leaves an old camera picture on the glass (Codex).
- Whether any frame of the film shows the vanity's floor wedge, the line on the counter's edge, the vase's step or a stale strip inside glass.
- Whether the veins' soft glow, which is not smoothed for small petals as the strand is, shimmers on the small flower in the bathroom (Neon; `assets/shaders/m2_mesh.hlsl:3708`).
- Whether the motion blur pipeline really misses the shader database, and what that costs at start-up.
- Whether DLSS was active in the Showcase cost rows.
- The two Mac command lines, which were read and not run.

### Documents

Corrected in this pass: "five-second jumps" (2 and 10 s on Windows); "every cut" (the seven act starts); 44.1 kHz never drifted; the `motion_blur_cs.cso` example; what the two keepsake tests cover; "Lite, 720p" (540p); the off switch has no GPU test of its own; which Mac self-tests ran on the final shaders; the fog rule dates from 2.4.0. In `README.md`: the Lite stand-in has 2,048 particles, the parity build opens with the HUD on, it has one stage-director model, and nothing shows the clean output in a window. `CHANGELOG.md`, `PRIVACY.md` and the user guide said the camera switches off "before" a menu opens; it switches off when one opens, and only dialogs wait for a clean frame. The user guide now says the camera also stops when the window is minimized or smaller than 320 × 200. The changelog now says `--no-keepsake-light` is Windows only: on the Mac an unknown word after `--scene` becomes the picture's file name, as in 2.6.0 (Codex D11).

Still stale, and left alone because they are release scripts that were not run here: `package-hud-local.sh` ends by printing "Local HUD test only", and `package-appstore.sh` prints upload steps for the plain build. The parity build made with `--hud` is the one that ships (Neon).

The test package was built before these corrections, so it still carries the older changelog and user guide. Nothing else in it is affected: this pass changed no product code.

## Left for later

Before a release:

- [x] Build all 40 shader databases and the package, and read the real size. See Package size.
- [x] Run it on the RTX 4060 laptop and on an Intel Iris Xe. Done during a live stream; see Validation.
- [ ] Measure speed on that laptop when nothing is streaming, and run the Spout test there.
- [ ] Watch 5:19 to 6:00 on a real display, in HDR too, and look for uneven frames. Every measurement here was of GPU time, not of what reached the screen.
- [ ] Press the controller's exit button with a real webcam running. The waiting rule has unit tests, but no test drives the main loop with a camera.
- [ ] Show the scene to five people who have not seen it, as the plan asks: do they notice the light moving into the flower?
- [ ] Fix what the deep review found in this change, the ray-traced reflections first, then build, test and package again. See Deep review.
- [ ] Run the eight Mac self-tests that draw the film once more on the final shaders.

Ideas, none of them urgent:

- [ ] Compile the city and the bathroom as separate shaders on the Mac, to win back most of the cost above.
- [ ] Share memory between CUDA and Direct3D 12.
- [ ] The courier (2:46 to 2:57) and skyline (5:04 to 5:06) studies from the direction paper. Neither was started.
- [ ] About 60 comments in `FilmMeshPass.swift` cite Windows line numbers that have moved.

## Recommendation

Release this as the next feature version on both stores, after the open checks above and the fixes the deep review asks for. With ray tracing, which is how the film plays on an RTX card, the city's windows do not yet dim in reflections as they do when seen directly. Two fixes are worth having soon: the webcam no longer keeps recording behind a menu or dialog, and the Mac no longer leaves motion blur on a paused picture. Without ray tracing, the bathroom is a clear step up.

The one real trade is speed: the bathroom costs 0.3 to 0.8 ms more without ray tracing. If a slower GPU cannot afford that, `--no-keepsake-light` brings back the 2.6.0 picture on Windows. The Mac has no such switch.
