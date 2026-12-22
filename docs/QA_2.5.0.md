# BOO SAH SAH 2.5.0.0 QA, 22 December 2026

Windows 2.5.0.0 follows Microsoft Store submission 16 (2.4.3.0). It adds the cinematic camera flights and the fixes listed in [CHANGELOG.md](../CHANGELOG.md). The graphics findings are in [graphics_review_2026-12-21.md](graphics_review_2026-12-21.md).

## Results

| Check | Result |
| --- | --- |
| Base preset tests | 15 of 17 passed in the first run. The two failures are explained below, and both tests pass now |
| Hardware preset tests (Streamline, DLSS, Ray Reconstruction) | 17 of 17 passed in one run |
| Retail build after the second review (Agility 1.621.0, SM 6.10) | 17 of 17 passed. The new stage-light test needed one correction to its own comparison, then passed on both builds |
| Camera, new against old | Every 0.1 s at three motion settings. Different only inside the new flights at full motion. Benchmark moments and Reduced Motion are bit-identical |
| Flight clearance and smoothness | Unit tests check every flight against the shipped meshes. Closest approach is 0.52 m, in the one-take flight |
| Film captures | 36 moments at 2560×1440, ray traced and raster. All repeat exactly after a seek, with no invalid values |
| Installer | Clean install, upgrade, kept settings, rollback, removal, refusal of a foreign folder, and cancel from the window |
| Shader interfaces | All 12 reflection files unchanged |
| Mac on Apple M6 | 31 image references passed after recapture, as did the transport, film core and caption self-tests |
| Display stays awake | Windows: the player's own system calls were traced through play, pause, resume, minimize and restore. Mac: `pmset` lists the hold only during playback |

## Store release

| Check | Result |
|---|---|
| CI on `b00440f` | All four jobs passed: SM 6.10 shaders, base release, base debug and hardware release. The software benchmark check ran for real for the first time |
| Shader databases | 40 rebuilt for 2.5.0.0 (21 NVIDIA, 16 AMD, 3 Intel; 2,912 pipelines). All passed the audit, and the 64 packaged shader files are identical to the captured ones |
| Package | `BooSahSah_2.5.0.0_x64.msix`, 507,171,063 of 508,000,000 bytes, strict verification passed. Same 224 files as 2.4.3 |
| Installer and ZIP from the same build | All packaging tests passed, including reinstalling over leftover settings |
| Player from the unpacked MSIX | Six runs: four points in the film, Lite and software rendering. All exited cleanly with no warnings, 70 of 79 start-up pipelines came from the packaged databases, and running changed no package file |
| Compared with 2.4.3 on the RTX 5080, at 300 s | Start-up 31.6 s in both runs, against 31.3 s and 32.6 s. Median GPU frame 14.0 and 14.3 ms, against 13.9 and 14.5 ms |
| Microsoft Store | Submission 17 sent for certification on 2026-12-22, set to publish as soon as it passes. "What's new" read back in all 25 languages |

SHA-256 of the package: `d45c7c43f05a1e5e0d5cd85b82689e778db2fe657386da65d7030703035f1a18`

About 25 of the start-up seconds go into compiling the two ray-traced city shaders, on every start and not only the first. That began in 2.4.2 and is fixed after this release; see "Unreleased" in [CHANGELOG.md](../CHANGELOG.md).

## Second review

A fresh Sonnet 5.6 review of the finished change found six points, all confirmed in the code and fixed before the release was built:

- Rooms behind tower windows had turned upside down with the new surface direction. A unit test now checks that every window wall in both cities points up.
- With Reduced Flash on, the kite flight looked for the birds at their full-speed position. It now keeps the earlier shot, and a unit test checks that a bird is in frame at both speeds.
- One misspelled setting discarded the whole configuration file. It is now reported and skipped.
- The stage-light fade also darkened the start and end of Madame N's own loop. An integration test now compares the loop with the film at both edges, and requires identical frames in between.
- Setup could refuse a custom folder that held only settings left by an earlier version. The packaging test now covers this.
- Two lines of the documentation claimed too much, about banking and about minimizing on the Mac.

## The two first-run failures

- **`BooFilmStress`** stopped on a memory limit at round 80 of 224. That was the first run after the shaders changed. The next run, with the driver's shader cache filled, passed all 224 rounds with memory flat near 1,700 MB, matching the old build. The test also passed in the hardware run.
- **`BooHardwareIntegrationTests`** compared mid-grey against the old grain formula. The test now computes the new one. Its tolerance is unchanged.

## Mac references

All 28 film references were recaptured, because the grain changed everywhere and the camera changed in 14 of them. They are now captured with `--no-surface-relief`, matching the Mac player's default. Thresholds changed only for the 14 moved frames, using the measured result minus 1 dB and 0.02 SSIM: seven became stricter and seven looser. The 200 s frame is much looser because Windows draws CUDA particles, the Mac simulates its own, and the camera now flies close to them. The same difference is visible between the previous versions. Details are in `tests/mac-ref/film/CAPTURE.txt`.

## Not covered

- The PhysX changes (`physx_fluid.cpp`, `physx_rigid.cpp`, `physx_soft.cpp`) were reviewed but not compiled. The PhysX SDK is no longer on this PC. That code is only in the test rig, never in a Store build.
- The RTX 4060 and Iris Xe laptop was not retested for this version.
