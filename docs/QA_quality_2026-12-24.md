# Quality pass, 24 December 2026: progress and evidence

Branch `quality-2026-12-24`, from 2.6.0 (`4fe6bd8`). Nothing is pushed, published or submitted, and no version number has changed. Windows results are from the RTX 5080 laptop, Mac results from the M6 Mac mini.

The starting points were `review_2026-12-24.md`, `sprint_2026-12-24.md` and `graphics_direction_2026-12-24.md`. Every claim taken from them was checked in the source first.

## Engineering fixes

| Item | What was wrong | Status | Proof |
| --- | --- | --- | --- |
| E1 Camera | The webcam kept recording behind file pickers, menus and message boxes | Fixed, `21f2dbb`, `70b9ee7`, `7ae751e` | Unit tests for `CameraSession` and `DialogsAfterCleanFrame` |
| E2 Solo range | Steps, five-second jumps and Restart could leave a hardware Solo's range; looping changed the film's own setting | Fixed, `21f2dbb` | Unit tests |
| E3 Mac film time | Film time passed through `Float`, which cannot name every 60 fps frame late in the film | Fixed, `7a8cfb5` | All 21,601 frames and both sides of every cut |
| E4 Mac paused blur | A paused or sought frame kept motion blur from the last move | Fixed, `7a8cfb5` | Motion-blur self-test |
| E5 Orbit | The caustic field and the bird workload ran in a shot that shows neither | Fixed, `ad6ba50` | `OrbitalShotLeavesCityWorkIdle` fails without the fix |
| E6 Comparisons | CUDA and Tensor A/B also changed the lighting: at 30 s, 38 % of the pixels differed with CUDA on both sides | Fixed, `ad6ba50` | `ComparisonsChangeOneThing` fails without the fix |
| Mac band timing | Blocks of a custom track drifted at 22.05, 32 and 44.1 kHz | Fixed, `7a8cfb5` | Self-test |
| Load-sensitive tests | A lost wake-up in the fake camera, and time limits that a busy PC failed | Fixed, `55267e1` | Repeated runs |

## Code quality and optimization

| Item | Finding | Decision |
| --- | --- | --- |
| Shader lists | The two Store package checks had missed 23 and 15 shaders that the player loads | Fixed, `b95d719`. A stage without `motion_blur_cs.cso` now fails; it passed before |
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
- `KeepsakeLightAcrossTheCut` renders one frame before 5:33, both sides of the cut, and 20 and 90 frames after it, for Family, Midnight, Reduced Motion and Lite. The light never changes a frame's mean brightness by more than 0.057 on a scale of 0 to 1. It adds no jump from the cut frame to the next one, and a replay after a seek is identical.
- `KeepsakeRoomMatchesMesh` compares the shapes that cast the shadows with the real model, so moving an object without its shadow fails the test.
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

**Windows, light off against on, RTX 5080 laptop.** `--keepsake-cost` alternates 24 frames without the light and 24 with it, so clock changes reach both sides. Each figure is the median of three runs.

| Path | 336 s | 340 s | 347 s | 354 s |
| --- | --- | --- | --- | --- |
| Lite, 720p, median | 1.73 → 1.74 | 0.82 → 0.97 | 0.66 → 0.76 | 0.65 → 0.69 |
| Lite, 720p, p95 | 2.23 → 2.23 | 1.11 → 1.26 | 0.96 → 1.12 | 1.00 → 1.02 |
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
| Off switch, comparisons, orbit, motion blur, the light across the cut | Each has its own test in the GPU suite |

`BooFilmStress` failed once earlier in the day. On the first run after a shader change, recovering from a lost GPU took 34.5 s against a limit of 30 s, because the driver compiled the new shaders in the middle of it. Every later run passed; the first of them recovered in 5.4 s. 2.6.0 also failed its own first run on the same day, for memory growth. The limit was not changed.

**Mac**, on the same shaders:

| Check | Result |
| --- | --- |
| Plain and parity builds | Built without errors |
| `check.sh` | Passed. 1440p profile: median 10.7 ms, p95 13.5 ms |
| Windows frames at 336, 342 and 347 s | Matched at 46.9, 47.5 and 50.4 dB |
| The other 27 reference frames | Not touched, all still met |
| Self-tests that depend on the shader | Passed: dashboard, fog, temporal, director, and the ray gates for receivers, lighting, city, high path, deformation, glass and split |
| Self-tests that do not | Passed on `7ae751e`: transport, captions, soundtrack, clean output, motion blur, film codec, sandbox, denoising, interpolation, live dashboard and live input in both editions |

`--selftest-ray-lighting` cannot check 342 or 347 s, because it needs visible sky. 2.6.0 has the same limit.

**RTX 4060 laptop** (RTX 4060 Laptop GPU and Intel Iris Xe), with the same Windows build. A live stream was running on that laptop, so the tests ran at low priority on a Windows desktop that is never shown. **Its speed figures do not count.**

| Check | Result |
| --- | --- |
| Unit tests | 79 of 79 |
| GPU suite, one process for each test | 26 of 26. The Spout test was left out, because OBS on that laptop could have shown its picture |
| Player on the RTX 4060 | Lite at 1:40, 5:36 and 5:47, and Showcase with rays at 5:36 and 5:47: no warnings or errors |
| Player on the Iris Xe | Lite at 5:36 and 5:47, both versions: no errors. One warning, that `--lock-quality` is ignored on integrated graphics, as intended |
| Pictures at 336, 339, 342 and 347 s, with and without rays, against the RTX 5080 | Seven of eight match at 67 dB or better. The eighth, 336 s with rays, is slightly brighter on the 4060 (35.7 dB) |

- The brighter frame is not a fault. Volumetric fog is on by default only for the RTX 5080, a rule from 2.4.2. With `--no-froxel-fog` on the 5080, that frame matches the 4060 at 78.9 dB.
- The first start took 118 s with 2.6.0 and 95 s with this version, while the driver compiled the shaders. Later starts took 15 to 18 s. After its first run, each version also stayed in memory for more than a minute after closing, past the test's time limit, so the script ended both. Later runs were gone after a second.
- On the Iris Xe in Lite at 347 s, four alternating rounds gave a median of 8.8 ms for 2.6.0, 8.8 ms with the light off and 9.8 ms with it on. At 336 s there was no difference. This is a hint of the cost, not a measurement.
- Not done there: pictures from the Iris Xe, and speed on an idle laptop.

## Left for later

Before a release:

- [x] Build all 40 shader databases and the package, and read the real size. See Package size.
- [x] Run it on the RTX 4060 laptop and on an Intel Iris Xe. Done during a live stream; see Validation.
- [ ] Measure speed on that laptop when nothing is streaming, and run the Spout test there.
- [ ] Watch 5:19 to 6:00 on a real display, in HDR too, and look for uneven frames. Every measurement here was of GPU time, not of what reached the screen.
- [ ] Press the controller's exit button with a real webcam running. The waiting rule has unit tests, but no test drives the main loop with a camera.
- [ ] Show the scene to five people who have not seen it, as the plan asks: do they notice the light moving into the flower?

Ideas, none of them urgent:

- [ ] Compile the city and the bathroom as separate shaders on the Mac, to win back most of the cost above.
- [ ] Share memory between CUDA and Direct3D 12.
- [ ] The courier (2:46 to 2:57) and skyline (5:04 to 5:06) studies from the direction paper. Neither was started.
- [ ] About 60 comments in `FilmMeshPass.swift` cite Windows line numbers that have moved.

## Recommendation

Release this as the next feature version on both stores, after the open checks above. Two fixes are worth having soon: the webcam no longer keeps recording behind a menu or dialog, and the Mac no longer leaves motion blur on a paused picture. Without ray tracing, the bathroom is a clear step up.

The one real trade is speed: the bathroom costs 0.3 to 0.8 ms more without ray tracing. If a slower GPU cannot afford that, `--no-keepsake-light` brings back the 2.6.0 picture on Windows. The Mac has no such switch.
