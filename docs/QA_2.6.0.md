# BOO SAH SAH 2.6.0 QA, 22 December 2026

Windows 2.6.0.0 follows Microsoft Store submission 18 (2.5.1.0). macOS 2.6.0 build 10 replaces 2.4.4 build 8, which was still waiting for Apple's review. Build 9 was submitted first and replaced the same day, because of the slowdown described below. See [CHANGELOG.md](../CHANGELOG.md), [the camera flights record](QA_camera_flights_2026-12-22.md) and [the graphics record](QA_graphics_2026-12-22.md).

## Windows

| Check | Result |
| --- | --- |
| Hardware preset (Streamline, DLSS, Ray Reconstruction) | 16 of 17 passed. `BooResultsDialog` ran out of time while shaders for the Mac compiled on the same PC; alone it passed 6 of 6 times |
| Base preset | 17 of 17 passed |
| CI on `50697e8` | All four GitHub builds passed |
| Shader databases | 40 of 40 built and audited against the packaged shaders: 78 pipelines each, 70 for NVIDIA |
| Package | `BooSahSah_2.6.0.0_x64.msix`, 509,470,439 of 511,000,000 bytes, strict verification passed. Same files as 2.5.1 plus `motion_blur.hlsl` and `motion_blur_cs.cso`. The limit was raised from 508,000,000 with the owner's approval (`e1275da`) |
| Player from the unpacked MSIX | 6 hidden runs exited cleanly without warnings, 70 of 79 shaders from the database, package files unchanged. Lite takes 1.12 ms at 1:28, as in 2.5.1 |
| Microsoft Store | Submission 19 sent 22 December 2026, in certification. It publishes as soon as it passes |

SHA-256 of the package: `a28917084d2b68f05c2a70198cdbfe324c124164f10dc40c926ede328b4f91b3`

### Found and fixed before the release

**Hidden surfaces were shaded.** The heron's mirror code (`c4b4ea5`) was inserted between `[earlydepthstencil]` and `PSMain`. The attribute then stood on a helper function, where the compiler ignores it without a warning. The scene shader writes UAVs, so without it the GPU shades surfaces that lie behind others. The three scene shaders without ray tracing were affected: Lite, graphics cards without ray tracing, and the Mac. The ray tracing shaders were not. The first 2.6.0 package showed it, because Lite took 2.47 ms at 1:28 instead of 1.12 ms. The compiled shaders have the flag again, and the unit test `SceneShadersTestDepthFirst` checks its place.

GPU median of the Lite preset at 720p on the RTX 5080 laptop, in ms:

| Film time | 2.5.1 | Before the fix | After the fix |
| --- | --- | --- | --- |
| 10 s | 1.09 | 1.53 | 1.10 |
| 88 s | 0.98 | 1.20 | 0.98 |
| 100 s | 1.15 | 2.49 | 1.17 |
| 160 s | 1.40 | 3.09 | 1.43 |
| 205 s | 1.21 | 2.34 | 1.32 |
| 234 s | 1.07 | 1.76 | 1.07 |
| 300 s | 1.08 | 1.60 | 1.07 |

## macOS

The App Store app is the parity build, so that build was tested, packaged and timed.

| Check | Result |
| --- | --- |
| Self-tests of the parity build | 25 of 27 passed. The other two need a visible window; see below |
| `check.sh` | Passed |
| Packaged app | Sandbox and dashboard in English and Arabic, clean output, transport, captions, soundtrack, film core and motion blur passed. Same files as build 8 |
| Signed package | `BOO-SAH-SAH-2.6.0-10.pkg`, 329,839,774 bytes. Apple's validation found no errors |
| Mac App Store | Build 10 submitted 22 December 2026, waiting for review. It releases itself after approval |

SHA-256 of the package: `a0758a92bc653d7f05dc62fb5d683771e0f815dec5087c9f50b7b591bd6dc13b`

### Found and fixed on the Mac

The Mac had the same depth test fault as Windows, above. Build 9 went to Apple with it.

`--selftest-film-codec` timed out. The motion history kept the last frame's command buffer alive. Since motion blur, that history changes on every frame, so a frame that was recorded and then dropped never gave back the codec surface it had reserved. The history now follows a frame without owning it (`d414a3e`).

### Frame time at 1440p against build 8

GPU median and 95th percentile on an Apple M6 Mac mini, in ms, drawn off screen without upscaling. Build 9 lacks the early depth test; build 10 is the release. Build 8 has the old camera flights, so the difference from it is the cost of the whole release.

| Film time | Build 8 | Build 9 | Build 10 |
| --- | --- | --- | --- |
| 8 s | 8.34 / 9.00 | 9.20 / 9.90 | 9.13 / 9.84 |
| 60 s | 7.47 / 8.18 | 10.50 / 11.52 | 10.47 / 11.61 |
| 105 s | 11.87 / 12.59 | 14.49 / 15.38 | 14.14 / 15.10 |
| 143 s | 13.53 / 14.23 | 15.13 / 15.90 | 14.30 / 15.03 |
| 205 s | 11.23 / 12.00 | 14.51 / 15.21 | 14.12 / 14.82 |
| 225 s | 11.53 / 12.34 | 13.76 / 14.53 | 13.36 / 14.13 |
| 250 s | 12.23 / 13.03 | 13.20 / 13.95 | 13.18 / 13.91 |
| 284 s | 15.67 / 15.89 | 18.90 / 20.42 | 15.06 / 15.92 |
| 306 s | 10.82 / 11.53 | 13.44 / 14.15 | 13.12 / 13.83 |

A frame has 16.67 ms at 60 fps. Auto quality starts upscaling when the 95th percentile passes 14 ms.

## After submission: the Mac on its screen

Build 10, muted, on an unlocked 60 Hz display. `--selftest-live-hud` passed 12 of 12 checks in English and in right-to-left Arabic. `--selftest-live-input` and `--selftest-live-interpolation` passed. The interpolation test can only confirm here that a 60 Hz display bypasses it.

Playback at 88, 150, 234 and 284 s, 10 seconds each, presented 59.8 to 59.9 frames per second at 1920×1080. The longest gap between frames was 33 to 50 ms. GPU medians were 13.9 to 14.3 ms.

## After submission: RTX 4060 Laptop

The Store files, hidden and muted, with the laptop on its lock screen. Every run exited 0 and loaded 64 of 71 shaders from the database. The first start took 49.1 s and later ones about 10 s. For 2.5.1 these were 45.3 s and about 10 s. The GPU ran at up to 1,455 MHz in every run. Medians of GPU time in ms, one run each:

| Preset | Film time | 2.5.1 | 2.6.0 |
| --- | --- | --- | --- |
| Lite | 10 s | 2.31 | 2.33 |
| Lite | 100 s | 3.09 | 3.15 |
| Lite | 160 s | 3.13 | 3.32 |
| Lite | 205 s | 2.53 | 2.75 |
| Lite | 234 s | 2.02 | 2.30 |
| Lite | 300 s | 2.64 | 2.76 |
| Showcase | 88 s | 28.53 | 29.52 |
| Showcase | 150 s | 65.48 | 66.44 |
| Showcase | 234 s | 37.39 | 38.54 |
| Showcase | 300 s | 5.03 | 5.01 |

Ten of the early runs had one frame of about 500 ms, 1 to 3 s after the film started: six with 2.6.0 and four with 2.5.1. The player has no 500 ms wait of its own. The last one came about 15 minutes after the first 2.6.0 start on this laptop. None of the 20 runs after it had one, ten with each version, eight of them in mixed order. The likely cause is the driver settling its shader work after new files arrive, which was not proven.

After some runs the hidden process stayed for up to 90 s after closing, in both versions. NVIDIA's driver finishes its own shader work while the device is released. The window and sound are already gone by then.

## Not covered

- The Iris Xe laptop, and a visible window on the RTX 4060.
