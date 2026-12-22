# BOO SAH SAH 2.5.1.0 QA, 22 December 2026

Windows 2.5.1.0 follows Microsoft Store submission 17 (2.5.0.0). It contains one fix: later starts reuse the shaders the driver compiled the first time. The picture is unchanged. See [CHANGELOG.md](../CHANGELOG.md).

## Start-up time

Time from launch to the first film frame, Showcase preset, 1280×720 window, hidden and muted. All runs used the unpacked Store package except the 5080's "before" runs.

| PC | 2.5.0.0, first start | 2.5.0.0, later start | 2.5.1.0, first start | 2.5.1.0, later starts |
| --- | --- | --- | --- | --- |
| RTX 5080 Laptop | 34.2 s | 32.3 s | 34.8 s | 6.3 s |
| RTX 4060 Laptop | 45.3 s | 42.2 s | 45.2 s | 10.5 s, 10.5 s |

The first start after an update or a driver change still compiles the two ray-traced city shaders. On the 4060 laptop the later starts also commit less memory: 2.7 GB instead of 4.3 GB.

## Results

| Check | Result |
| --- | --- |
| Test suites | 16 of 17 passed on each preset with several tests running at once. `BooHardwareIntegrationTests` failed there, most likely because its video encoder check has a time limit, and passed 23 of 23 cases alone on both presets. It now always runs alone |
| Picture | 82 of 84 captures are byte-identical to 2.5.0. The other two differ only in the live timing text |
| Shaders | All 64 compiled shaders are identical to 2.5.0 |
| CI on `72cb57e` | Passed |
| Shader databases | 40 rebuilt for 2.5.1.0 (2,912 pipelines). All passed the audit |
| Package | `BooSahSah_2.5.1.0_x64.msix`, 507,192,877 of 508,000,000 bytes, strict verification passed. Same 224 files as 2.5.0 |
| Installer and ZIP from the same build | All packaging tests passed |
| Player from the unpacked MSIX | Six runs: four points in the film, Lite and software rendering. All exited cleanly, 70 of 79 start-up pipelines came from the packaged databases, and running changed no package file. One run lowered its quality by itself while other renders were using the GPU |
| Microsoft Store | Submission 18 sent for certification on 2026-12-22, set to publish as soon as it passes. "What's new" read back in all 25 languages |

SHA-256 of the package: `43cda11e4a3cfcab92bedb41cf3beb4191d4c2917017202b4ea5aaa426575f36`

## Not covered

- Integrated graphics (Iris Xe, AMD) were not timed. The fix is in code every GPU uses, but the saving was measured on NVIDIA only.
