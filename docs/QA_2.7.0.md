# BOO SAH SAH 2.7.0 QA, 26 December 2026

Windows 2.7.0.0 follows Microsoft Store submission 19 (2.6.0.0). macOS 2.7.0 build 11 replaces 2.6.0 build 10, which was still waiting for Apple's review. Both come from `84a12a8`, whose code is that of `d426ea0`; the commits after it change only the "What's new" texts. See [CHANGELOG.md](../CHANGELOG.md) and [the quality record](QA_quality_2026-12-24.md) for the changes, the reviews, the speed on three graphics cards and the pictures compared with 2.6.0.

## Windows

| Check | Result |
| --- | --- |
| Hardware preset (Streamline, DLSS, Ray Reconstruction) | 82 of 82 unit tests and 18 of 18 `ctest` programs, each on the first try |
| Base preset | 82 of 82 and 18 of 18, each on the first try |
| CI on `6185aec` | Passed |
| Shader databases | 40 of 40 built and audited against the packaged shaders, 2,992 pipelines |
| Package | `BooSahSah_2.7.0.0_x64.msix`, 482,990,546 of 511,000,000 bytes, 26.5 MB smaller than 2.6.0. Strict verification passed. Same files as 2.6.0 plus `m2_mesh_city_ps.cso`. Installer and ZIP tests passed |
| Player from the unpacked MSIX | 8 hidden runs exited with code 0, 72 of 81 shaders from the database, package files unchanged. Other work kept the graphics card at up to 100 % during these runs, so their speeds say nothing. See below for two slow closings |
| Microsoft Store | Submission 20, sent 26 December 2026, in certification. It goes live by itself after passing |

SHA-256 of the package: `61847730c4de48b8ead8336cf2c798a3fe6caecda62c9e9b07108c878f02507a`

**Two runs closed slowly.** Releasing the graphics device took 103 s in one run and 17.6 s in another; in the other five runs on the RTX 5080 it took 0.10 to 0.17 s. Both slow runs were among the three in which other programs loaded the graphics card most. The test package with the same code, on a quiet PC an hour earlier, took 0.10 to 0.11 s in all seven. A busy PC is therefore the likely cause, but it is not proven: the runs were not repeated on a quiet PC.

## macOS

The App Store app is the parity build, so that build was tested and packaged.

| Check | Result |
| --- | --- |
| Self-tests of the parity build | 27 of 27 passed, among them the dashboard, keys and interpolation in a window |
| `check.sh` | Passed |
| Packaged app | Sandbox and dashboard in English and Arabic, clean output, transport, captions, soundtrack, film core and motion blur passed. Same files as build 8 |
| Signed package | `BOO-SAH-SAH-2.7.0-11.pkg`, 329,193,166 bytes. Apple's validation found no errors |
| Mac App Store | Build 11 submitted 26 December 2026, waiting for review. It releases itself after approval |

SHA-256 of the package: `6530f2bd5e839d5c5cb592e5c34d2a2a5b710497c1a6a668e49d9d0321daab8f`

## Store texts

"What's new" is in [store-update-2.7.0.md](../packaging/store-update-2.7.0.md). A second reviewer checked all 24 translations. All 25 languages were read back from the Store's pages and match.

## Not checked

- Nobody has watched the new scene (5:19 to 6:00) on a screen, or in HDR.
- The controller's exit button with a real webcam switched on.
- The speed of this exact build on the RTX 4060 laptop. The build with the same code was timed there on 25 December.
