# BOO SAH SAH release QA, 19 December 2026

The release uses the working tree based on `0ff1996`. The Windows candidate is 2.4.3.0, following Microsoft Store submission 15 (2.4.2.0). Apple already had 2.4.3 build 7 waiting for review, so the Mac distribution package uses 2.4.4 build 8.

## Mac App Store

Apple validated the 329,737,593-byte signed package and processed build 8 as valid. After confirming the prior submission contained only build 7, we withdrew that submission and attached build 8 to the updated macOS version. Apple confirmed Waiting for Review at 08:38 UTC on 19 December, with automatic release after approval.

- The distribution package is `BOO-SAH-SAH-2.4.4-8.pkg`, SHA-256 `82f4cb5e76fff60edd6317373bf1939efefef6d4974e96825e65c37f8e04cb0a`. Its bundle ID is `org.boosahsah.grafx`. Signing, nested code verification, package expansion and delivery ran on the Mac.
- The distribution-signed app did not launch directly for local testing. A sandboxed ad hoc copy passed the local tests. Its resources matched the package, and the binaries matched after removing signatures and accounting for the code-signing change to the Mach-O link-edit segment size.
- The release includes the full technology dashboard. All 24 controls passed in English and Arabic. The sandbox checked 26 assets and 25 languages. All four songs played and paused with the film. Transport, captions, film core and clean output passed, including the private XPC receiver and 60/60 moving MetalFX GPU reads.
- The HUD package used explicit version and build overrides. The preview metadata and standard packaging defaults now match those values.

## Microsoft Store

Microsoft validated Windows 2.4.3.0 x64 and accepted submission 16 for certification on 19 December. It replaces the older package for the same desktop devices. Automatic publishing, availability, pricing and listing settings were retained. Partner Center flagged the existing Win32 `runFullTrust` capability for certification review.

- The submitted `BooSahSah_2.4.3.0_x64.msix` is 506,850,257 bytes, SHA-256 `94fc5d3a224dcc867b3621de039f8a0211b657ab7fcd93ce2a7385a079717ab8`. The strict stage and MSIX checks passed, including all 40 shader databases and the existing 508,000,000-byte limit.
- The initial MakeAppx package measured 508,423,444 bytes. [Maximum compression](PACKAGING.md#compressing-a-large-windows-store-build) preserved all 243 manifest and payload files, content types and uncompressed block hashes. Microsoft MakeAppx unpacked the final package successfully.
- All 2,912 offline pipeline entries passed the database audit. Each of 21 NVIDIA families has 69 entries. Eight ray-query pipelines per family still compile live. Each of 19 AMD and Intel families has 77 entries. The offline compilation tests cover more GPUs than we had for playback.
- All 13 retail tests passed across the suite and a targeted rerun. The initial targeted build left out the reset fixture. CMake now builds the player and fixture with the dialog test. One local dialog startup exceeded its four-second limit under load. The unchanged dialog test subsequently passed on MRKT and locally.
- The 5080 presented 13,323 frames in a muted 360-second run with zero effect faults. The player logged slow frames and switched to the scripted director after 212 NPU completions during offline shader compilation. Once local compilation stopped, a 30-second repeat recorded 278 live NPU completions, 2,894 presented frames, 11.24 ms GPU p95 and no warnings. Startup took 30.58 seconds in that run.

## Results

| Check | Result |
| --- | --- |
| Source and assets | 81 provenance digests on each checkout, 7 mesh geometry checks, 7 Windows cue validations, 35 Python comparison tests |
| Windows baseline and hardware Release | 13/13 standard CTests in each final run, including software playback and hardware integration. Both PE import audits passed. The hardware configuration included Streamline, DLSS and Ray Reconstruction. |
| Windows installer | Silent installation, upgrade, config preservation, rollback and removal passed in a temporary folder. The CI MSIX passed base verification. Negative tests rejected a mismatched player version and a dirty SQLite journal. |
| Windows retail staging | Compiled with retail Agility 1.621.0 and SM 6.10. The initial stage lacked the 40 required shader databases. The retail player loaded the generated NVIDIA caches, with 70/79 startup hits on the 5080 and 64/71 on the 4060. The Iris Xe player used raster fallback and presented 572 frames in ten seconds. |
| Apple M6 | 31 image comparisons passed. The 21-shot offscreen profile recorded a 10.95 ms median of shot medians and 13.69 ms worst p95 against 16.6 ms. The final tensor/scalar comparison differed by at most 6/255. |
| Mac preview | Local sandbox tests passed for 22 assets, transport, soundtrack, captions and film core. Bird and physics fixtures passed. The Metal validation split test passed at 105 and 250 seconds after correcting the shader pin. The separate preview installer was never submitted. |

## Repeat seeks on Windows

The 2560×1440 Showcase gate compared a reset frame to the same sample after a backward seek. It compares every packed RGB10A2 pixel. The baseline executable was tested without a precompiled shader database. The RTX 4060 repeat included the later diagnostic changes. The comparison and its exact-match requirement stayed unchanged.

| Adapter | Driver | Exact matches | Exceptions |
| --- | --- | --- | --- |
| RTX 5080 Laptop | 32.0.16.2147 | 15/15 | None |
| MRKT Intel Iris Xe | 32.0.101.5542 | 15/15 | Raster fallback with device removal diagnostics enabled |
| MRKT RTX 4060 Laptop | 32.0.16.2147 | 14/15 | Shenzhen at 258 s differed by 7 pixels |
| MRKT RTX 4060 Laptop, repeat | 32.0.16.2147 | 13/15 | Kites at 235 s differed by 8 pixels and trilogy Taipei at 176 s by 389 pixels |

The differences in these two 4060 baseline runs were at most one 10-bit color step. A later test alongside the retail files still used the system runtime and missed the cache. Three shots differed, including 28,967 pixels at 298 seconds with a maximum delta of 852. That shot uses the orbital sky without DLSS or ray tracing.

The test executable lacked the retail player's Agility SDK exports. After adding the same exports to the integration target, logs confirmed that the test loaded the GB203 and AD107 databases. The exact pixel criterion and production shaders remained unchanged.

| Retail fixture | Driver profiling frozen | Exact matches | Notes |
| --- | --- | --- | --- |
| RTX 5080 | Yes | 15/15 | Active GB203 cache |
| RTX 4060 | No | 15/15, then 14/15 | On the second run, Taipei at 8 seconds differed in 5,602 pixels by at most 16/1023. The replay and settled hashes matched across runs. |
| RTX 4060 | Yes | 15/15 twice | All reset, replay and settled hashes also matched across the two independent launches. |

The [D3D12 profiling freeze](https://learn.microsoft.com/en-us/windows/win32/api/d3d12/ne-d3d12-d3d12_background_processing_mode) is a Developer Mode test control. MRKT temporarily enabled Developer Mode for each controlled test, then restored the original absent setting. No QA tasks remain registered. The 4060's owner reported a roughly 30 W power setting for Folding. Its timing data should not be treated as full-power results. The ordinary driver runs still show intermittent first-frame differences. These tests do not isolate the precise cause.

Previous runs on the main PC recorded two Intel graphics driver resets with a DX12 compute page fault. We did not rerun the forced hardware fixture on that GPU. The player disables ray tracing on integrated adapters at startup, and that fixture bypasses the player's startup policy. The Iris Xe run exercised a different GPU and raster fallback. The original fixture failure remains open.

## Changes and release checks

- Failed configuration loads discard partial settings, including camera opt-in. Numeric options reject malformed input. JSON serialization preserves numeric precision, and benchmark and diagnostics exports report write failures.
- GPU cleanup now retires failed synchronous submissions before callers release temporary buffers. Startup checks initialization and warm-up failures. City captures log readback stages and support `--dred` for device removal evidence.
- The reset-dialog test previously timed out after the window had closed. It now checks the actual close-viewer decision within 1.8 seconds, then allows up to eight seconds for post-save process cleanup. The stalled-worker case still requires process exit within 1.8 seconds. All six targeted reruns passed across the two builds.
- Mac now loads BC4 height textures, binds them in raster and ray passes, and checks new shader bindings. The standard Mac player keeps its previous surface-relief setting. The packaging script validates its version and provisioning inputs before replacing staging files.
- The optional Windows stress suite and long bird workload were outside the standard test set. The first 5080 smoke test shared CPU and memory with offline shader compilation, so its timings are unsuitable as performance baselines.

Local logs are under `build/qa1219/`. See `release-regression.log`, `hardware-regression.log`, the manifests in `city5080`, `iris`, `nvidia`, `repeat4060`, `prod4060`, `agility5080` and `agility4060`, the cache generation notes in `cachegen/REPRODUCE.md` and the Apple receipts in `mac/`.
