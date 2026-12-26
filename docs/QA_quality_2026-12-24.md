# Quality pass, 24 December 2026: progress and evidence

Branches `quality-2026-12-24` and then `deep-review-fixes`, from 2.6.0 (`4fe6bd8`). Released as 2.7.0 on 26 December; see [QA_2.7.0.md](QA_2.7.0.md). The packages and tests below came before that release and still carry the number 2.6.0. Windows results are from the RTX 5080 laptop, Mac results from the M6 Mac mini.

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

- With the switch off, the film is 2.6.0's. Measured on the final shader at 19 moments from 0:10 to 5:59, with and without rays: every pixel is within 1/255, except single stray pixels, at most 67 of 3.7 million in one picture.
- `KeepsakeLightAcrossTheCut` renders the film from just before 5:33 to just after 5:45.5, on both sides of the cut and at the end of the glow, for Family, Midnight, Reduced Motion, Reduced Flash and Lite. It does so six times without ray tracing and five times with it. The light changes a frame's mean brightness by at most 0.063 on a scale of 0 to 1, and the flower's own by at most 0.039. The step across the cut is 0.014. Nothing is left of it at 5:45.6, and a replay after a seek is identical.
- `KeepsakeRoomMatchesMesh` compares every shape the shader uses for the bathroom with the real model: planter, leaves, tumbler, bottle, vase, basin, towel, faucet, mirror, cabinet, windows and wall lamp.
- Playback of 5:34 to 5:44 shows no more flicker than 2.6.0.

Not done: the plan's viewing test with five fresh people. A still cannot show whether viewers notice the transfer.

## Independent reviews

Three models reviewed the diff without seeing each other's findings: Gemini Helium, Claude Sonnet 5.5 and Codex Sol. Every finding was checked in the source before anything changed. Helium and Sonnet led to `70b9ee7`; one of Helium's findings was wrong and was left alone. Sol then reviewed that code and found three more, all real, fixed in `7ae751e`:

1. Opening the window menu stops the camera, so a dialog chosen from it no longer waited and opened over the frozen last picture.
2. Two dialogs asked for while loading opened over the loading screen instead of after the first frame.
3. On the Mac, growing a small window in the middle of a shot could count as a cut and change the resolution there.

Sol tried and failed to break the Solo transport, the orbital cut, the CUDA and Tensor comparisons, Mac film time, the blur worker, the shader lists and the light's constants.

Sonnet then reviewed `7ae751e` and the smaller shader, `8024742`, in a fresh session. It confirmed no defect that affects the film or the dialogs. It checked every place that chooses a leaf pipeline and found no other material that can reach one. It named one narrow case, a dialog request lost when graphics fail for good before the next frame. That is fixed since; see Deep review.

## Performance

Times are GPU milliseconds a frame. Lower is better.

**Windows, light off against on, RTX 5080 laptop.** `--keepsake-cost` alternates 24 frames without the light and 24 with it, so clock changes reach both sides. Each figure is the median of three runs. The film's default upscaling was on: DLSS Quality drew Lite at 640 × 360 for 960 × 540 and Showcase at 1707 × 960 for 2560 × 1440. The sizes below are output sizes. The figures are from before the deep-review fixes; afterwards the test was run again for its labels only, because the PC was busy and its graphics card held to 65 of 175 W.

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

The final test package was built from `d426ea0` with all 40 shader databases. It is **482,976,873 bytes, 26.5 MB smaller than 2.6.0** (509,470,439), and 28.0 MB under the limit of 511,000,000. The smaller city shader is in every database and accounts for 10.7 MB: the package before it, from `bbfc437`, had 472,248,483 bytes. It still carries version 2.6.0.0 and has not been uploaded, so it is for testing only.

| Part, compressed | 2.6.0 | Test package | Change |
| --- | --- | --- | --- |
| 16 AMD databases | 89.6 MB | 69.0 MB | −20.7 MB |
| Three Intel databases | 36.3 MB | 27.4 MB | −8.9 MB |
| 21 NVIDIA databases | 86.8 MB | 90.5 MB | +3.7 MB |
| Shader files | 4.1 MB | 3.5 MB | −0.6 MB |
| Everything else | 292.7 MB | 292.6 MB | 0.0 MB |

| Check | Result |
| --- | --- |
| Database audit, and strict package check with the limit unchanged | Passed, 40 databases with 2,992 pipelines |
| Files in the package | The same list as 2.6.0, and `m2_mesh_city_ps.cso` |
| Installer and ZIP tests | Passed |
| Player from the package: six Showcase runs, one Lite, one with software rendering | All eight exit cleanly, no window was seen, and the package files are unchanged. Showcase takes 72 of its 81 pipelines from the database. In an earlier package, built from `fa08ea9`, the first three players logged a clean shutdown but were still in memory when the 170 s limit ended them. That did not happen again in 38 later runs of the new players. The project's own note describes the driver finishing its shader work at that point after a cold start |

**Speed of the first test package at 1:28, Showcase with rays, RTX 5080.** Eight alternating runs each with the quality locked gave a median of 23.3 ms for the new package and 23.6 ms for 2.6.0. That scene is close to the point where the app lowers its quality by itself. In another eight runs each without the lock, both versions did so twice.

### The estimate before it

The risk was the 40 shader databases, because each holds its own copy of every scene shader. To estimate them, 2.6.0's recorded pipelines were given the new shaders and compiled for five kinds of GPU:

| Database | Compressed, 2.6.0 | First version of the light | Now |
| --- | --- | --- | --- |
| NVIDIA RTX 50 (GB203) | 4.11 MB | +0.12 MB | −0.16 MB |
| AMD Navi 48 | 5.49 MB | +0.04 MB | −1.45 MB |
| AMD Navi 31 | 5.45 MB | +0.07 MB | −1.42 MB |
| Intel BMG | 12.22 MB | +0.18 MB | −3.29 MB |
| Intel PTL | 10.51 MB | not measured | −3.24 MB |

The first version would have grown the package by about 4 MB, past the limit. The shader files themselves are 0.8 MB smaller. Scaled to all 40 databases, the estimate was about 37 MB less than 2.6.0. The test packages confirmed it.

The saving comes from the pipelines for leaves. They compiled all 42 materials and only ever draw two. Sixty frames, thirty moments of the film with and without ray tracing, were compared before and after: 54 are identical, five differ by 1/255 and one has a single different pixel. The first step, which gave the bathroom mirror a cheaper sky, changed only the mirror's bright rim.

## Validation

**RTX 5080 PC**, on `d426ea0`, 25 December. Both builds hold the DirectX Agility SDK and the Shader Model 6.10 shaders, as the package does:

| Check | Result |
| --- | --- |
| Both builds, `x64-release` and `x64-hardware` | Built without errors |
| Unit tests | 82 of 82 in each build |
| `ctest`, both builds | 18 of 18 in each, every test on the first try |

An earlier round that day does not count. The links to the two DirectX packages were missing when CMake last ran, so both builds lacked those two parts. CMake reports that, but does not stop. The capture for the shader databases failed on it, both builds were made again, and every test was repeated.

In the rounds before, on `fa08ea9`, three tests with time limits did not always pass: `BooWorkerIsolation`, `BooResultsDialog` and `BooResultsWorker`. They start other programs and give each step from about one to a few seconds. On this PC, Windows itself stalled meanwhile: at times it took 9 to 13 s to start any program, its own `cmd` and `whoami` included, where 0.05 s is normal. In one such moment over 300 threads waited while the processor was 8 % busy. In `x64-release`, `BooResultsWorker` missed its first three tries and then passed two of five; `BooResultsDialog` passed four of eight and `BooWorkerIsolation` six of seven. Ten more runs, five in each build, recorded a timeline while a shader database was compiling. All ten missed a limit, eight of them the 2 s for starting the helper. The code of the benchmark's helper is that of 2.6.0, and no limit was changed.

The player gives that helper 5 s to start, as in 2.6.0. A stall like this can therefore also end a benchmark in the player with a time limit message.

**Mac**, on `d426ea0`: both editions built, 40 of 40 self-tests without a window passed with Metal's own validation on, and `check.sh` met every reference frame. The window and command-line tests were not repeated, because the Mac's code did not change except for one checksum. The full round before, on `fa08ea9`, with much other work running on the Mac:

| Check | Result |
| --- | --- |
| Plain and parity builds | Built without errors. Type check without errors or warnings |
| Self-tests without a window | 40 of 40, with Metal's own validation switched on and no error from it |
| Command-line checks | 74 of 74 |
| `check.sh --reuse-build` | Passed, with every reference frame met |
| Window tests: live input in both editions, live interpolation | Passed |
| Window test: live dashboard | Not reliable on the busy Mac. Of eight runs, four stopped at the neural comparison and four got past it. Two of those four were followed to the end, and passed |

The dashboard test gives the neural comparison 5 s. That includes the time macOS takes to prepare the model for the Neural Engine. On its own the comparison took about 2.5 s in four runs and 17.3 s in a fifth, with the same picture quality (32.35 dB). Its code is that of 2.6.0. The limit was not changed.

`--selftest-ray-lighting` cannot check 342 or 347 s, because it needs visible sky. 2.6.0 has the same limit.

**RTX 4060 laptop** (RTX 4060 Laptop GPU and Intel Iris Xe), with the Windows builds of `fa08ea9`. A live stream was running on it, so the tests ran on a Windows desktop that is never shown. **Its speed figures do not count.**

| Check | Result |
| --- | --- |
| Unit tests | 82 of 82 in each build |
| GPU suite, one process for each test | 27 tests in each build, none failed. `CodecPicturesStayInStep` had no late picture to judge in `x64-hardware` and passed in `x64-release`. The Spout and stress tests were left out because of the stream; they ran later, see below |
| Film, trilogy and interactive captures | Passed, `x64-hardware` |
| `StreamlineClosesWhileItsThreadSleeps`, on the code of `bbfc437` before its last small changes | Passed twice |

**The same laptop with nothing streaming**, on 25 December, evening. The two packages, and the test programs of the final code (`bbfc437`), again on a desktop that is never shown. Nothing of it appeared on screen.

| Check | Result |
| --- | --- |
| Spout: send, receive, compare | Passed twice in each build |
| The new player with Spout on | Sent pictures in all four runs. Lite took 2.71 ms with it and 2.70 ms without. In Showcase the runs differ too much to say |
| `BooFilmStress` | **Failed in both builds** on its limit of 64 more open handles, at round 64 to 80 of 224. See below |

*The stress test.* One kind of lock and shared memory, named `{2627E361-24E2-4F14-99ED-A20D0685D8DD}_v23`, grows by about one pair every second round. Of the graphics driver's files, the system's NVIDIA files and ours, only `nvspcap64.dll` contains that name. It is the recording part of the NVIDIA overlay, which is on there, and it was loaded into the test. On the RTX 5080 PC no overlay program was running, and its last run kept a level count for all 224 rounds. A copy of the test with only this limit lifted passed all 224 rounds on the laptop: recovery in 8.7 s, memory level near 2,510 MiB, and every other kind of handle level. So the growth comes from the overlay and not from this program. The test and its limit are unchanged, so it will go on failing there while the overlay is on. A run with the overlay off has not been made, because that is the owner's setting.

Median GPU time for a frame, 2.6.0 against the new package in turns, quality locked, 1280 × 720 window:

| Card, preset and moment | Runs each | 2.6.0 | New |
| --- | --- | --- | --- |
| RTX 4060, Lite, 1:28 | 3 | 2.63 ms | 2.70 ms |
| RTX 4060, Lite, 5:42 | 3 | 2.51 ms | 2.45 ms |
| RTX 4060, Showcase with rays, 1:28 | 3 | 30.3 ms | 29.8 ms |
| RTX 4060, Showcase with rays, 5:42 | 3 | 40.0 ms | 40.1 ms |
| Intel Iris Xe, Lite, 1:28 | 2 | 17.6 ms | 18.7 ms |
| Intel Iris Xe, Lite, 5:42, runs of 15 s | 4 | 15.7 ms | 15.7 ms |

Lite at 1:28 takes slightly longer in the new version, by 3 % on the RTX 4060 and 6 % on the Iris Xe, and every run agrees. The RTX 5080 showed 4 % there. It does not change the frame rate: the median time between frames is 8.3 ms on the RTX 4060 and 31.7 ms on the Iris Xe with both versions. The other figures show no slowdown.

*The cause, and the fix (`d426ea0`).* The code of the keepsake light slowed the city although it does not run there, mostly `mirroredRoom()`, the bathroom mirror's reflection. With only that taken out of the main scene shader, the RTX 4060 was back at 2.63 to 2.64 ms. Moving the code elsewhere in the shader did not help. Windows now also compiles the shader without the light, as `m2_mesh_city_ps.cso`, and draws every scene with it that does not have the light. The full shader is byte for byte the one from before. If the smaller one is missing or cannot be made, the full one draws everything. The finished player, three runs each, in turns:

| Card, preset and moment | 2.6.0 | Before the fix | With the fix |
| --- | --- | --- | --- |
| RTX 4060, Lite, 1:28 | 2.64 ms | 2.70 ms | 2.65 ms |
| Intel Iris Xe, Lite, 1:28 | 17.70 ms | 18.64 ms | 17.79 ms |
| RTX 4060, Lite, 5:31 to 5:37 | 3.45 ms | 3.50 ms | 3.44 ms |
| Intel Iris Xe, Lite, 5:31 to 5:37 | 22.33 ms | 23.21 ms | 23.15 ms |

One of the three Iris Xe runs with the fix took 18.81 ms at 1:28; the other two took 17.77 and 17.79 ms. The last two rows cross the point at 5:33 where the player changes to the full shader. The longest frames there are no longer than in the other two versions. The gain cannot be seen: the frame rate is the same in all three.

Fourteen moments of the film, each without rays and as the player chooses, are identical to the last bit before and after the fix, in both builds. The Mac does not use the smaller shader. Of its 20 raster shaders, 19 were compiled from the old and the new source and are identical; the last one does not read the changed file.

The keepsake light on the RTX 4060, off against on, median of three runs, upscaling as on the RTX 5080:

| Path | 336 s | 340 s | 347 s | 354 s |
| --- | --- | --- | --- | --- |
| Lite, 540p | 3.80 → 3.81 | 2.65 → 2.84 | 2.36 → 2.43 | 2.34 → 2.40 |
| Showcase raster, 1440p | 14.60 → 14.63 | 13.82 → 14.85 | 12.08 → 12.52 | 11.99 → 12.36 |
| Showcase with rays, 1440p | 79.73 → 80.04 | 42.51 → 42.59 | 39.09 → 39.12 | 38.32 → 38.32 |

**Speed against 2.6.0**, the players of the two packages in turns on the RTX 5080 PC, quality locked, 1280 × 720 window, hidden. Median GPU time for a frame:

| Preset and moment | Runs each | 2.6.0 | New |
| --- | --- | --- | --- |
| Lite, 1:28 | 6 | 1.13 ms | 1.18 ms |
| Lite, 5:42 | 6 | 1.02 ms | 0.98 ms |
| Showcase with rays, 1:28 | 3 | 28.3 ms | 26.7 ms |
| Showcase with rays, 5:42 | 3 | 24.0 ms | 22.1 ms |

Single runs differ far more than the two versions do, in Showcase from 19 to 50 ms, because of the stalls and because the card is held to about 65 W of its 175. So these figures show no slowdown, and prove no gain. The new package was built from `fa08ea9`; the one later change only touches closing.

## Deep review

After the test package, the finished work (`b4ec025`) went to two more reviewers that had not seen it: Codex (gpt-6.3-astra) and Gemini Neon. Each read four areas on its own: the Windows app, the renderer and scene shader, the Mac player, and tests, tools, packaging and documents. Codex reported 87 findings and about two dozen shorter notes; Neon reported 49 in five reports. Many are the same finding twice.

Nothing was taken on trust. Six readers then went through every Codex claim in the source and compared it with 2.6.0. Neon's claims, and the claims that weigh most, were read by hand.

**Result.** Two findings weighed medium, and both came from this change. No finding was worse. Most of the rest were small, were already in 2.6.0, or concerned what a test proves. Three claims were wrong.

**Everything that was confirmed is fixed, new or old,** on the branch `deep-review-fixes`, except the points under "Left as designed". The fixes themselves were then read in five rounds, one after the other, each by a reviewer that had not written them: Sonnet, Gemini Carbon, Sonnet, Codex and Sonnet. What each round confirmed was fixed and tested before the next. A last code review of the whole change, in two passes, found no important issues. Fable then read the same range on its own and called it ready to ship. The one fix made after that, for the crash while closing (`bbfc437`), was read twice by Sonnet; the first reading led to a stricter test, the second found nothing.

### Fixed: new in this change

| What went wrong | Now | Proof |
| --- | --- | --- |
| **Medium.** The Store package checks took their shader names only from a search of the source. The list was longer than 2.6.0's, but no name was guaranteed any more, and the strict check no longer named the three SM 6.10 shaders (Codex D14, D15) | The 47 names that 2.6.0 listed by hand are pinned in `tools/shader_inventory.py`. The tool fails if its search loses one or an optional shader is empty. `verify_store_package.ps1 -Strict` names the three SM 6.10 shaders again | Tool tests 9 of 9. The strict check fails on a copy of the package folder with an SM 6.10 shader, a pinned shader, or a shader 2.6.0 never listed taken out |
| **Medium.** With ray tracing, the city's windows dimmed when seen directly (5:34 to 5:38.5) but kept their full light in reflections and through the orchid's glass. Reflected petals had no lit veins, and the counter seen through the vase had no warm pool (Codex B2; Neon) | Every traced hit gets the same light as the surface seen directly, the path-traced bounce light included. The Mac's optional ray path uses the same shader | Pictures at 5:36, 5:38, 5:40 and 5:43 before and after. The source test `KeepsakeLightReachesTracedHits` fails if one of the calls is dropped. `KeepsakeLightAcrossTheCut` now runs with rays as well |
| A controller's first benchmark request with the camera on only switched the camera off (Codex A6, D4; Neon) | The request waits for the clean frame, is checked again and then runs. The dialog opens once, however often it was asked for meanwhile (Carbon; Neon) | By reading. The waiting rule and the single opening have unit tests; no test drives the main loop with a camera |
| After a menu had stopped the camera, one more frame could show its last picture (Codex A1, D2; Neon). A dialog could be released by a frame that Windows reported as hidden (Codex A-U1) | The frame drawn after a stop never holds the picture. A hidden frame releases a dialog only if no camera picture is on the glass | Unit tests for `CameraSession` and `DialogsAfterCleanFrame` |
| A controller's exit prompt that waited for a clean frame could appear later, out of place (Neon). Ctrl+L twice while loading opened the portal twice, and two dialogs could swap (Codex A7; Neon). A dialog accepted just before a permanent graphics failure was lost (Codex A8) | The prompt is dropped when focus, full screen, Explore or a comparison has changed. Each request opens one dialog, in the order asked, also after a failure | Unit tests for the order and for asking twice |
| A camera start that was refused at once could reopen on a waiting W (Codex A5) | It stays refused until the next frame | Unit test |
| Bathroom without ray tracing: the vanity shaded a wedge of floor it does not cover and let sun onto the wall under it, the counter's front edge had a dark line, and the round vase jumped where its bent view left the screen (Codex B6, B8; Neon). With the sun moved by hand, leaves, the mirror and things on the counter threw wrong shadows (Codex B7; Neon) | The vanity shadows as the box it is, the line and the jump are gone, and the drawn shadows follow a hand-moved sun or stay away | Pictures before and after. `KeepsakeRoomMatchesMesh` compares the box with the model |
| The copied area behind glass was padded for the old bending reach, 11.4 % of the height, while the new reach is up to 18.2 % (Codex; Neon) | Padded for the full reach | `GlassSnapshotCoversRefractionReach` reads both numbers from the source |
| The petals' soft glow was not smoothed where a petal is a few pixels wide (Neon) | It is filtered like the bright strand | By reading |
| The end of a hardware Solo could move the picture back by up to 1/60 s (Codex A12, D9; Neon) | Ending or stepping forward never shows an earlier picture | Unit test |
| Mac: full size could return in the middle of an act, and frames in flight at the old size counted towards the new one (Codex C2, C3; Neon). Full size could also return with ray tracing, with interpolation, while paused or while the window was being resized, where nothing is measured that could bring it down again (Neon) | Full size returns only at a change of act and only where frames are measured. Old-size frames do not count | Self-test for motion blur and resolution |
| Mac, Terminal only: `--seconds 359.99999` played from 0:00, and `--profile <height> --seconds 1e15` stopped the process (Codex C12, C-T3, D10) | Out-of-range times are refused before anything is drawn, and so is an unknown word, also in the self-tests and profiles, which used to ignore both (Carbon). An empty language is refused too (Sonnet) | 74 command-line checks |

### Fixed: already in 2.6.0

| What went wrong | Now | Proof |
| --- | --- | --- |
| A camera bookmark (F2 to F7) inside the Codec Solo kept the Solo's hidden range: F2 showed 4:13.5 instead of 5:43.5 (Codex A10, D7; Neon). The number keys kept a dashboard Solo's switched-off engines (Codex A13) | Both leave the dashboard Solo completely | By reading; the clock's part has unit tests |
| A Solo that had ended started by itself after the NPU comparison (Codex A14). `--start-seconds` could start outside a Solo (Codex A11) | It comes back where it stopped, at rest. The start stays inside the Solo | Unit tests of the clock |
| The built-in score drifted from the picture across pauses and Explore, and could miss a seek while the audio device changed (Codex A15, A16) | It is lined up again whenever play resumes. Songs play on as before | By reading |
| Closing the window while graphics work was running left the camera on behind a hidden window (Codex A3). A W meant to stop the camera could be dropped by a drag or a lost focus (Codex A4, D1). A device could be switched on just after a stop (Codex A2) | Closing stops the camera at once. A dropped W stops it too. The stop is checked before and after the device is switched on | Unit tests with a fake camera |
| In rare cases the player crashed while closing. NVIDIA's Streamline waits one second for a background thread, then unloads its library either way; on a stalled PC that thread woke up in code that was gone. Found while comparing with 2.6.0, whose player crashed this way once in 25 runs | The library stays loaded until exit when that wait may have run out | `StreamlineClosesWhileItsThreadSleeps`. The old code crashes in it every time |
| The motion blur pipeline was looked up in the shader database after its root signature existed, the order the project's own note says must miss (Neon) | It is looked up like the others | In the new capture the blur has its own pipeline. The player now finds 71 of 80 pipelines in the database; 2.6.0 found 70 of 79 |
| A start-up worker that could not be started sent the film to its fallback (Codex B3; Neon) | That pipeline compiles in place | `PipelineCompilerInlineFallbackWhenThreadFails` |
| The Earth shot made the caustic field while paused and claimed baked cloth (Codex B4, B9; Neon). The Solo Tensor wipe and the neural "shading solo" view cancelled each other (Codex B11). The off-screen helper that draws the director comparison had its own copy of the player's rules (Codex B10; Carbon) | Fixed; the helper asks the player's own function | `OrbitalShotLeavesCityWorkIdle` for the field; the rest by reading |
| A video of the viewer's own was given up after 3.5 s. Found while testing: on this PC 12 of 878 openings took longer, the slowest 19.9 s, because Windows had parked 22 of the 24 cores | A file gets 30 s, a camera 3.5 s as before. The film plays on meanwhile, and a file that opens late does not replace what the viewer has chosen since (Sonnet) | Unit tests of both limits and of the viewer's choice |
| One late picture from the video encoder made the live encoder view flicker to its substitute | The last picture stays until it is 0.4 s old | `CodecPicturesStayInStep`. Four versions of the source broken on purpose all fail it |
| Absurd start times and cue lengths could overflow (Codex A18) | Capped at a day, or refused | Unit test |
| Neither package check refused an extra shader file (Codex D13; Neon) | Both do, in any folder of the package, and an empty shader for tensor cores as well | A copy of the package folder with one leftover shader was packed again on the final code. It was refused by name, and no package was left behind |
| A dropped file was handled apart from the keys, so it could overtake one pressed before it. A view chosen while a video was still opening could be replaced by the video (Codex) | A drop waits in line with the keys. A chosen view stays | Unit tests; the choice in the main loop by reading |
| In Explore without rays, with the sun below the horizon, the counter cast no shadow on what stands above it (Codex). The first fix missed points far above the counter, the things on it and the tap (Sonnet) | All of them do, up to the ceiling. In the film the sun never stands there | Pictures at 5:47 with the sun forced below the horizon. Of 20 film pictures, with and without rays, 19 are the same byte for byte with the old and the new shader; the 20th shows live figures, which differ in every run |
| Mac: playback stopped by something else in the last 50 ms still counted as the end, and `--bphys-dump` accepted a time just past the film (Codex) | Fixed | Transport self-test, command-line check |
| Mac playback: Next Act could skip an act just before a boundary (Codex C10), `.` on the finished film stepped back (C4, C9), a pause, Reduce Motion, Reduce Flashing or a change of edition could leave a streak (C7, C8; Neon), and an interruption in the last half second counted as the end (C11; Neon) | Fixed | Transport, temporal and interpolation self-tests |
| Mac sound: a song longer than six minutes stopped driving the picture (Codex C17), a replaced file kept its old analysis (C16), a damaged song of up to six minutes drove nothing, and one lookup in 53 read the block before (C15) | Up to 60 minutes are followed, starting as soon as the first six are read. A replaced file is analysed again. What can be read of a damaged song is used | Soundtrack self-test, with a FLAC that really fails while reading |
| Mac: the C++ scene leaked when start-up failed late (C20), the technology display kept itself alive (C-T6), captures named a caustic source for the Earth shot (C-T5), a lead before the film's start was accepted (C-T4), and an unknown word after `--scene` became a file name (D11) | Fixed | Command-line checks; the rest by reading |

### Tests that proved less than this document said

None of these changed the film. Each was a place where a later mistake could pass unnoticed.

| Test or tool | The gap | Now |
| --- | --- | --- |
| Three window tests | Loosened in this change so that the PC's owner can switch windows during a run. They also passed if a test window took the front and lost it again (Codex D26; Neon) | They count every activation and focus message on their own windows. On a hidden desktop, a window opened in front and a window that takes the focus and gives it back both fail |
| Both test programs | A mistyped `--only` name in a dedicated suite, or `--part 80/80`, ran no test and exited 0 (Codex D16, A21, B13; Neon) | A run without a test exits 2 with a message. 19 bad command lines checked. Every result now shows how long the test took |
| `KeepsakeLightAcrossTheCut` | Rays were off, the step at the cut itself and the end at 5:45.5 were not checked, and Reduced Flash was tested only together with Reduced Motion (Codex B-T1, D27; Neon) | Six looks without rays and five with them, measured on the flower itself. It fails when the light goes out at the cut, when Reduced Flash alone is ignored, and when a benchmark shows the light |
| `--keepsake-cost` | Printed "with rays" from what was asked, not from what ran, and no size (Codex D23, B12; Neon) | Prints the real sizes, the upscaling that ran, and Lite where the asked preset did not fit. It fails if a card that can trace rays did not |
| `OrbitalShotLeavesCityWorkIdle` | Its workout setting released no birds, and "idle" was read from a flag (Codex D25, B-T2, B-T3; Neon) | Releases 24 extra birds and counts the caustic field's updates. The film enters the shot from a working city and leaves it for one, once playing and once paused. Four versions of the renderer broken on purpose all fail it |
| `ComparisonsChangeOneThing` | Tested a copy of the live player's rules, and passed without CUDA or tensor cores (Codex D24; Neon) | Player and test share one function, `planAbComparison`. The test requires the hardware the card has and asks CUDA about the card that draws. Without CUDA it still proves that equal producers give equal pictures, and reports the rest as skipped |
| `KeepsakeRoomMatchesMesh` | Did not check the faucet's place, the mirror's shadow, the cabinet or the windows (Codex D28; Neon) | Checks all of them. 29 copies of the shader with one shape moved or resized by 1 or 2 cm were tried, and each fails |
| Camera and sound unit tests | A late answer could reach a fake camera that was already gone (Codex A19, D18, D19; Neon) | The fakes own what they use, and the late answer is proved to have come |
| Hero video capture | A start between 286 and 300 s failed on the Earth shot, and the raster switch was not checked (Codex D22; Neon) | The Earth shot is expected there, and raster must report that rays are switched off |
| Pictures drawn off screen for tests and captures | They gave the video encoder 1.5 s to start and 3 s for a picture, which a PC with parked cores exceeds: a start has taken 32 s. After a late live picture, or after an encoder that keeps copies of its first picture, the next exact one could be an older picture | They wait up to two minutes, unless the player is closing. An exact picture after a late one or after such copies starts a new stream. `CodecPicturesStayInStep` reads the number off every picture |
| `BooFilmStress` | Its first run after a build failed on memory or on recovery time, because the graphics driver was still compiling in the background (recovery took 61 and 86 s against a limit of 30 s, or memory passed its limit) | Before it measures, it builds both of its renderers once, each on a device of its own as in the test, draws every act and gives the devices back, which waits for the driver. Iterations and limits are unchanged. The first run of a fresh build passes: shaders stored after 17.2 s, recovery in 7.1 s, memory 2,452 to 2,577 MiB. While Windows had parked most cores, recovery once took 37 s, and once a video did not open within 30 s. |
| Unit tests that wait for another thread | Several gave up after fractions of a second, too little when Windows has parked most cores | They end with the answer and give up after 60 s. Where a short limit is the point of the test, it is unchanged, and a call that the busy PC interrupted is measured again |
| Codec and director self-tests on the Mac | They waited for their worker after every frame, so one too slow for playback passed | They keep real time, and three attempts allow for another program holding the Mac up |
| Other Mac self-tests | Two frames a cut could not form an interpolation pair, live input printed its results without checking them, and the clean output accepted an older frame with the same picture (Codex C5, C6, C18, C19, C-T1, C-T2) | Each now fails when the thing it names is broken |
| Moving codec and director self-tests, live input, blur with interpolation, damaged song (Mac) | Ages ran in film time, so an answer too old for playback counted. A key test could pass with the sound stopped. Interpolation never drew a frame in the blur test. Two thirds of a second of song could go missing (Codex) | Ages are real, the film must play on after the keys, four frames in a row are drawn, and the song's length is compared exactly |
| Window, stress, comparison and cost tests (Windows) | Windows were watched only after their creation. The stress test did not store the shader for other programs' output. The comparisons left out the live half without CUDA. The cost test read rays and size once (Codex) | Watched from before creation, with a control window that must be noticed. Stored. Always run. Read every 24 frames on both sides |
| Package checks | They accepted the three SM 6.10 shaders beside a player that does not load them (Codex) | The packed player decides. Four cases tried on copies of the package |

### Left as designed

- **Bird Camera through the Earth shot.** Neon rated it high that Bird Camera keeps the city, the caustic field and the birds running from 4:55 to 5:01. Any camera of the viewer's own has always replaced that shot (`isOrbitalCutaway`, unchanged from 2.6.0), and the city then needs that work.
- **Moving or resizing the window leaves the camera on** while the picture stands still (Neon). The user guide says so.
- **Restart inside the NPU comparison** goes to the film's start, as every other jump there does (Codex A9, D8; Neon).
- **CUDA particles against their stand-in** are thinned, clipped and lit differently on purpose, because one side has 8,192 particles and the other at least 65,536 (Codex B1; Neon). Making them equal would understate the stand-in.
- **The bathroom mirror without ray tracing** shows the baked dawn in its window patch, a size trade noted in the code (Codex B5). From 5:38.5 to 5:46 the patch is at full dawn while the real sky is still rising. 2.6.0 drew the whole mirror from that baked dawn, so the patch is smaller now; by Neon's own reading the film's camera does not see the window in the mirror.
- **The vase without ray tracing** is tinted as solid glass, as in 2.6.0, although the light's path through its two thin walls is known (Neon). A choice of look.
- **The light's switch has no end time.** Only the glow and the pool end at 5:45.5; the bathroom changes run to 6:00 (Codex).
- **When the sound device changes during the film,** the picture holds for one long frame (Codex A17). Sound and picture go on from the same sample, so nothing drifts.
- **A webcam opened with `W` stays on when the view changes while it is still opening** (Fable). Its label shows, the picture does not, and `W` turns it off. 2.6.0 also keeps the camera on when the view changes.
- **Mac: the texture comparison stays open after a key that is refused** (Fable). Cosmetic.
- **Mac: with interpolation, captions lead the picture by one 120 Hz frame,** 8 ms (Codex C1). Not perceptible.

### Where the reviewers were wrong

- **Neon:** the README is wrong about which Mac build is in the App Store. It is right: the parity build ships. The Mac README was the stale one.
- **Neon:** a pause does not reset upscaling history on the Mac. It does, through `transport(seeking:)`.
- **Neon and Sonnet:** F12 can freeze the player for minutes, because it waits for the video encoder. It never uses the encoder. They mistook a test's picture function for the one behind F12.
- **Neon:** line endings can break the manifest. That came from the review copy, which lacks `.gitattributes`.
- **An earlier version of this document was wrong about Neon.** Neon said that Reduce Flashing can streak a frame like Reduce Motion. That is true: it slows the birds, the aircraft and the river camera. It is fixed.
- **Weights.** Codex called 11 of its 16 transport findings medium, and six on the Mac; after reading, none is above low. Neon called eight renderer findings high. One is the medium finding above, one is by design, one touches only a test helper, and five are low. Codex's reports did not say which findings were already in 2.6.0: in the app, renderer and Mac areas more than half were.
- **Details.** Codex asked to "restore the stored hardware preference" where none is stored, called a miss that heals at the next seek "permanent", and gave a wrong cause or an impossible example for three Mac test gaps. Its try/catch for the start-up worker would have hung start-up.

### Documents

Corrected in this pass: "five-second jumps" (2 and 10 s on Windows); "every cut" (the seven act starts); 44.1 kHz never drifted; the `motion_blur_cs.cso` example; what the two keepsake tests cover; "Lite, 720p" (540p); the off switch has no GPU test of its own; which Mac self-tests ran on the final shaders; the fog rule dates from 2.4.0. In `README.md`: the Lite stand-in has 2,048 particles, the parity build opens with the HUD on, it has one stage-director model, and nothing shows the clean output in a window. `CHANGELOG.md`, `PRIVACY.md` and the user guide said the camera switches off "before" a menu opens; it switches off when one opens, and only dialogs wait for a clean frame. The user guide now says the camera also stops when the window is minimized or smaller than 320 × 200. The changelog now says `--no-keepsake-light` is Windows only. On the Mac an unknown word is refused now; after `--scene` it used to become the picture's file name (Codex D11).

The closing messages of the two Mac package scripts describe the right build now (Neon). The Mac comments no longer cite Windows line numbers.

## Left for later

Before a release:

- [x] Build all 40 shader databases and the package again after the fixes, and read the real size. See Package size.
- [x] Run it on the RTX 4060 laptop and on an Intel Iris Xe. Done during a live stream; see Validation.
- [x] Measure speed on that laptop when nothing is streaming, and run the Spout test there. See Validation.
- [ ] Run `BooFilmStress` on that laptop with the NVIDIA overlay off.
- [ ] Watch 5:19 to 6:00 on a real display, in HDR too, and look for uneven frames. Every measurement here was of GPU time, not of what reached the screen.
- [ ] Press the controller's exit button with a real webcam running. The waiting rule has unit tests, but no test drives the main loop with a camera.
- [ ] Show the scene to five people who have not seen it, as the plan asks: do they notice the light moving into the flower?
- [x] Fix what the deep review found, then build, test and package again. See Deep review.
- [x] Run the Mac self-tests that draw the film on the final shaders.
- [ ] Repeat the Mac's live dashboard test when little else runs there. On a busy Mac it passed only in part, because macOS sometimes needs longer than the test's 5 s to prepare the neural model.
- [ ] Restart the RTX 5080 PC, or change its power setting for parked cores, and see whether Windows still stalls for 10 to 60 s. The stalls disturb every test with a time limit there.

Ideas, none of them urgent:

- [ ] Compile the city and the bathroom as separate shaders on the Mac, to win back most of the cost above.
- [ ] Share memory between CUDA and Direct3D 12.
- [ ] Ask Windows for a higher priority for the film's thread, or for its multimedia scheduling. On a PC that parks most cores the film then waits less. Not tried.
- [ ] Let the live encoder view catch up after several late pictures.
- [ ] The courier (2:46 to 2:57) and skyline (5:04 to 5:06) studies from the direction paper. Neither was started.

## Recommendation

Release this as the next feature version on both stores, after the open checks above. Two fixes are worth having soon: the webcam no longer keeps recording behind a menu or dialog, and the Mac no longer leaves motion blur on a paused picture. Without ray tracing, the bathroom is a clear step up.

The one real trade is speed: the bathroom costs 0.3 to 0.8 ms more without ray tracing. If a slower GPU cannot afford that, `--no-keepsake-light` brings back the 2.6.0 picture on Windows. The Mac has no such switch.
