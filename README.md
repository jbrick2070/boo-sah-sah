# BOO SAH SAH — The Glass Orchid Protocol

A six-minute spy-noir film for Windows 11 x64 (Direct3D 12) and [Apple Silicon Macs](platform/mac-taipei/README.md) (Metal). Both players build from `main`.

The default presentation (`assets/cues/film_360s.json`) is the **six-minute (`360.000 s`, `17,280,000` samples @ `48 kHz`) seven-act film** spanning Shanghai, Shenzhen, Taipei, the Enamel Microcosm, and the Botanical Glass Orchid Sanctuary, with **Family** and **Midnight** editions, captions, four standalone Hardware Solos (`RT`, `CUDA`, `Tensor`, `NPU`), clean **Spout2** VJ texture sharing, and strictly opt-in **Signal Hijack** video/webcam compression art. The M2 180-second three-city trilogy (`assets/cues/m2_trilogy_180s.json`) and M1 60-second Taipei vertical slice (`assets/cues/m1_taipei_60s.json`) remain directly playable via `--cue`.

This is pure cinema: there is no gameplay or combat. Press **F** to leave the film's camera and fly freely (Explore mode).

---

## Build, Smoke Test, and Portable Packaging

Prerequisites: Visual Studio 2022 C++ x64 Build Tools, Windows 10/11 SDK (`10.0.26100.0+` with `dxc.exe`), CMake `3.28+`, and Ninja. `BASE_ONLY` builds require **zero** third-party toolkits (no CUDA, cuBLASLt, OpenVINO, NVENC, or Spout SDKs needed to compile or launch).

```powershell
# Baseline Release, independent of installed NVIDIA SDKs
./scripts/build.ps1 -Preset x64-base-release
./build/x64-release/boo_sah_sah.exe

# Run full automated CTest + PE import audit + multi-mode GUI smoke + benchmarks
./scripts/run_smoke.ps1 -Preset x64-base-release

# Debug verification (requests the D3D12 debug layer when installed)
./scripts/run_smoke.ps1 -Preset x64-base-debug -SkipBenchmarks

# Build single-app native Windows installer (build/dist/BooSahSah-Setup-win64.exe) + portable ZIP
./scripts/package_release.ps1

# Hardware Release with optional Reflex and Frame Generation
python tools/fetch_streamline.py
# Optional DLSS Super Resolution and Ray Reconstruction
python tools/fetch_dlss.py build/dependencies/nvidia_dlss
./scripts/build.ps1 -Preset x64-hardware-release
./build/x64-hardware/boo_sah_sah.exe --reflex on
./scripts/package_release.ps1 -Preset x64-hardware-release
```

Use [Reflex diagnostics](docs/REFLEX_STATUS.md) to check the effective mode. `--no-streamline` starts without the NVIDIA presentation plugins.

> **One App, One Installer (`BooSahSah-Setup-win64.exe`)**: Running `./scripts/package_release.ps1` packs the unified `boo_sah_sah.exe` application (including `--bench` and `--validate-cues`), compiled DXIL shaders, eight `.bmesh` meshes, cues, configs, and (when `.venv` OpenVINO is present) a compact `openvino\` Intel NPU runtime sidecar into a single LZMS-compressed per-user Windows installer (`%LOCALAPPDATA%\Programs\BooSahSah`, zero UAC elevation required, includes `Uninstall-BooSahSah.exe`). When OpenVINO DLLs are absent, playback uses the deterministic `ScriptedDirector`.

Setup runs extraction on a worker thread and keeps Cancel responsive. Cancellation waits for the current operation before rolling back. Upgrades preserve existing configuration by default; `--replace-config` explicitly installs the packaged defaults. Close the app before upgrading: setup rejects a running app or locked destination files. The application and native installer use the static MSVC runtime. Release and Debug CI build, validate cues, audit optional imports, and exercise packaging, upgrades, rollback, and native uninstallation.

All automated GUI launches must pass `--no-activate` so test windows never steal foreground focus.

### Film quality and robustness gates

```powershell
# 68 native 2560x1440 captures across both editions, hardware solos, and narrative cards
./build/x64-release/boo_integration_tests.exe --film-captures --no-activate --capture-dir diagnostics/film-quality

# 224 lifecycle iterations with memory, audio, and synthetic graphics-recovery receipts
./build/x64-release/boo_integration_tests.exe --film-stress --no-activate --capture-dir diagnostics/film-stress

# Require an active Windows Graphics Tools debug layer; fail if it is unavailable
./build/x64-debug/boo_integration_tests.exe --film-stress --no-activate --require-debug-layer --capture-dir diagnostics/film-stress-debug
```

The capture gate writes 68 clean/narrative PNGs, two additional full-stats layout PNGs, four labeled montages, and `manifest.json`; the stress gate writes `stress.json` under its `--capture-dir`. These are opt-in hardware gates, separate from the short smoke suite. Capture checks cover repeatable seeks, finite HDR output, verified RT status, and clean-feed isolation. The capture director is sample-derived `ScriptedDirector`, so these images do not establish NPU execution.

Capture on each GPU with `./scripts/capture_baseline.ps1 -Capture -Out <dir>`; add `-LowPowerGpu` for the integrated GPU. Compare each run with:

```powershell
./scripts/capture_baseline.ps1 -CompareTolerant -Run <dir> -Ref <reference dir> -Baseline diagnostics/golden/baseline.json
```

For a GPU without hardware RT, add `-Map '_preferred.png=_raster.png'`; RT and raster frames differ by about mean 12. To capture and compare as part of smoke testing, run `./scripts/run_smoke.ps1 -CompareRef <reference dir>`.

Debug-layer absence is recorded as unavailable, never as proof of zero warnings. The current RTX 5080 Laptop GPU / Intel AI Boost host lacks Windows Graphics Tools; strict debug validation requires another run with that component installed. See the [Film Quality & Robustness Report](docs/quality_upgrade_report.md) for measured results and remaining limits.

---

## Screening & VJ Controls

| Key | Action |
|---|---|
| `Space` | Play / Pause (`12 ms` clickless gain ramp) |
| `R` / `Home` | Restart current film or solo range |
| `N` / `P` | Next / Previous act |
| `Left` / `Right` | Seek `-2 s` / `+2 s` (`Shift` + `Left`/`Right`: `-10 s` / `+10 s`) |
| `,` / `.` (or `[` / `]`) | Step `-1` / `+1` frame (`800` samples @ `48 kHz`) while paused |
| `G` | Seek to narrative reveal pre-roll |
| `7` | Cycle particle density and fractal detail. The title bar shows the active level. Safe uses the lowest level. |
| `1` – `6` | `1` Full Film, `2` RT Solo, `3` Tensor Solo, `4` compare the live and scripted directors in the sanctuary (press again to return), `5` CUDA Solo, `6` Finale Loop |
| `L` | Toggle looping |
| `M` | Toggle mute |
| `-` / `=` (or `Down` / `Up`) | Trim master volume by `5%` (`0–100%`) |
| `Q` | Cycle quality preset (`Safe` -> `Balanced` -> `Showcase` -> `4K Experimental` -> `Lite`) |
| `E` | Toggle **Family** / **Midnight** edition |
| `K` | Toggle lower-third captions (`--captions` / `--no-captions`) |
| `X` | Toggle live **DXR RayQuery** / SM 6.0 raster substitute |
| `C` | Toggle live **CUDA PTX** (`65.5K–262K` particles) / `8.2K` HLSL substitute |
| `T` | Toggle live **Tensor Core PTX** `mma.sync` 64-layer SIREN field / scalar HLSL substitute |
| `U` | Toggle live **OpenVINO NPU/CPU** Madame N stage director / `ScriptedDirector` fallback |
| `V` | Toggle live **HW H.264 MFT** Encode+Decode round-trip / `SHADER SIGNAL` / clean bypass |
| `O` | Toggle **Spout2** clean-feed D3D12->D3D11 shared texture sender (`BooSahSah_Clean`) |
| `W` | Toggle / **One-Key Privacy Stop** for opt-in UVC webcam (`LIVE CAMERA`) |
| `A` | Cycle the split-screen comparison through RT, CUDA, Tensor, Codec, and the stage director. Press `4` to jump straight to the director comparison. |
| `Tab` / `F1` | Cycle HUD: `Full Telemetry` -> `Compact Strip` -> `A/B Split` -> `Clean Cinema` |
| `B` | Start asynchronous standalone numerical benchmark sweep (`BENCH [B]`) |
| `Ctrl+L` | Open a Demo-Verse world address from Film or Explore. Review the destination and choose the installed visitor or the browser landing page. |
| `F11` / `Alt+Enter` | Full screen on / off (also the **Full screen** button, top right) |
| `F12` | Export clean 8-bit `.bmp` + `.json` timing metadata under `diagnostics/captures/` |
| `Esc` | Leave full screen; from a window, clean exit |

---

## Hardware Orchestra Architecture & Truth in Advertising

Capability detection and verified execution are strictly separate across all five engines:

1. **RT (`X`, `solo_rt.json`)**: Dynamic multi-mesh BLAS/TLAS + DXR 1.1/1.2 inline `RayQuery` verified by per-slot GPU hit-counter readback; substitutes matching SM 6.0 raster when absent/disabled.
2. **CUDA (`C`, `solo_cuda.json`)**: Dynamic `nvcuda.dll` PTX `65,536–262,144` 16-substep 3D curl-vortex particles across 5 choreography formations. The kernel runs on the GPU; the results then pass through system memory to Direct3D, and the time shown is the kernel alone; substitutes `8,192 x 2`-step HLSL compute particles when absent/disabled (`2,048` on the Lite preset).
3. **Tensor (`T`, `solo_tensor.json`)**: Dynamic PTX `mma.sync.aligned.m16n8k16.row.col.f32.f16.f16.f32` 64-layer residual SIREN neural caustic & spectral dome field (`320x180`, `7.55 GFLOP/frame`); substitutes scalar HLSL compute when absent/disabled.
4. **NPU (`U`, `solo_npu.json`)**: Dynamic `openvino_c.dll` explicit `"NPU"` compilation + verified `5 Hz` asynchronous inference of `assets/models/madame_n_director.xml` on physical `Intel(R) AI Boost`, with transparent failover to OpenVINO `"CPU"` and deterministic `ScriptedDirector` (never using unqualified `"AUTO"`).
5. **Codec & Opt-In Media (`V`, `W`)**: In-memory Hardware H.264 MFT encode -> Annex-B verification -> H.264 decode round-trip (`1280x720 NV12`), with optional `--media-input <path>` and `--camera-input` (displaying an always-visible crimson `LIVE CAMERA` indicator when webcam is open) and `SHADER SIGNAL` substitute fallback.
6. **Spout2 Clean Sender (`O`, `--enable-spout`)**: Publishes Pass-3 `CanvasClean` (`16:9`) via LUID-matched shared `BGRA8` texture and `SpoutSenderNames` shared memory—completely free of Pass-4 HUD, captions, and A/B overlays.

The eight-mesh pipeline adds `enamel_cathedral`, `microbial_sanctuary`, `dawn_alcove`, and `taipei_basin_relief` to the four original city/orchid assets. The basin relief uses USGS SRTM terrain data distributed through Mapzen Terrain Tiles ([attribution](LICENSES.md)). Presentation typography uses 62 original capsule-SDF vector glyphs, including Latin lettering, 台北, and Chinese numerals 一 through 七 paired with Roman act numbers. This is a small title alphabet, not a general Chinese font.

Glass shading uses a single geometry refraction ray with an environment-dispersion approximation. It is not a multi-bounce spectral path tracer. The raster substitute preserves the film's composition and palette but cannot reproduce full DXR geometry reflections. The score integrates modulated oscillator phase and crossfades edition voices to avoid abrupt changes when seeking or switching editions.

Graphics failure triggers at most one teardown/recreation attempt while preserving the sample timeline. `--inject-device-lost` exercises this policy through a synthetic fault after queued GPU work has drained; it does not cause a physical GPU reset or validate recovery from a real driver TDR.

---

## CLI Examples

```powershell
./build/x64-release/boo_sah_sah.exe --help
./build/x64-release/boo_sah_sah.exe --edition midnight --preset showcase --width 2560 --height 1440
./build/x64-release/boo_sah_sah.exe --cue assets/cues/m2_trilogy_180s.json
./build/x64-release/boo_sah_sah.exe --cue assets/cues/solo_npu.json
./build/x64-release/boo_sah_sah.exe --enable-spout --spout-name BooSahSah_Clean --hide-overlay
./build/x64-release/boo_sah_sah.exe --media-input path/to/clip.mp4
./build/x64-release/boo_sah_sah.exe --camera-input
./build/x64-release/boo_sah_sah.exe --reduced-flash --reduced-motion --no-captions
./build/x64-release/boo_sah_sah.exe --force-warp --preset safe
./build/x64-release/boo_sah_sah.exe --validate-cues --no-activate
./build/x64-release/boo_sah_sah.exe --bench --no-activate --bench-iterations 30 --export-bench diagnostics/bench.json --export-bench-csv diagnostics/bench.csv
```

If a WARP device cannot retire its GPU queue safely, the application logs the device removal reason, writes a best-effort startup diagnostics snapshot when `--export-diagnostics` is set, and terminates with exit code 4319.

---

## Mac Version

The macOS build (`platform/mac-taipei/`) is a native Metal film player for Apple Silicon. It is not a port of the Windows application, and it says which Apple technology stands in for each Windows one. There are two editions: the **parity** build (`build.sh --parity-preview`), which is the app in the Mac App Store, and a plain build with only the film. A third build, `--codec-preview`, is the plain film with the hardware video round trip, for testing.

- **In both editions:**
  - The full **360 s (`6`-minute) seven-scene film** (`assets/cues/film_360s.json`) in both **Family** and **Midnight** editions, rendered via the unified film raster pipeline for the entire `0–360 s` timeline with playback driven by the `48 kHz` procedural stereo score via CoreAudio.
  - Unified Metal raster pipeline (cross-compiled from the same HLSL sources), 6-level HDR bloom, Sanctuary film compositing and orbital cutaway, **Metal 4 tensors** for the 64-layer SIREN neural caustic field on Apple GPU family 10+ (scalar Metal compute fallback on older GPUs or `--no-tensor`), **MetalFX** spatial upscaling (`1080p`/`900p` → `1440p`) to hold the `60 Hz` budget, HLSL compute particle substitute (`8,192` particles), Signal Hijack shader codec substitute, pre-baked `.bphys` physics playback (`5` tracks), deterministic `ScriptedDirector`, and bit-identical authored bird flights (`src/render/bird_flight.hpp`).
  - Live controls: `Space` play/pause, `Left`/`Right` scrub `±5 s` (`Shift` `±30 s`), `1`–`7` jump to scene, `H` toggle the HUD overlay (the plain build starts with it off and the parity build with it on; `--overlay` and `--no-overlay` choose), `V` toggle Signal Hijack, `Cmd-T` Technologies, and `Cmd-Shift-M` mute.
  - Honest **Technologies** panel (`Cmd-T` / `--technologies`) localized in all 25 languages from `assets/strings/*.json`.
- **Only in the parity edition**, each with its own switch in the dashboard:
  - Metal hardware ray tracing (M3 and later), with **MetalFX** temporal upscaling, ray denoising and frame interpolation.
  - The Madame N stage-director model in Core ML, froxel volumetric fog, neural shading and the neural radiance cache in Metal.
  - The Signal Hijack passage as a real H.264 round trip through VideoToolbox, and a clean output (the picture before the HUD and captions) handed to a private receiver process that the app brings along. No window shows that output yet.
- **Windows only:**
  - DXR path tracing, NVIDIA NRD, DLSS and Ray Reconstruction, Streamline frame generation and Reflex.
  - Live CUDA particles, live PhysX GPU simulation and NvFlow smoke.
  - The OpenVINO NPU director, webcam and video-file input, Spout2, the Explore camera, the benchmark dialog, Xbox controllers and Microsoft Store packaging.

### Build and verify on macOS

```sh
# On first build and after shader changes, refresh the verified stages (--rays also covers the parity edition)
bash platform/mac-taipei/fetch-spv.sh --rays
bash platform/mac-taipei/build.sh
bash platform/mac-taipei/build.sh --parity-preview

# Run the automated build, technology-label, performance, and reference-frame check
bash platform/mac-taipei/check.sh
```

---

## Documentation

- [User & Stage Operator Guide](docs/USER_GUIDE.md)
- [Authoritative v4 Specification](docs/SPEC_v4.md)
- [Architecture Overview](docs/architecture.md)
- [M2 Three-City Trilogy Visual Pipeline](docs/TRILOGY_PIPELINE.md)
- [Engineering Upgrade Report](docs/engineering_upgrade_report.md)
- [Film Quality & Robustness Report](docs/quality_upgrade_report.md)
- [Historical M1 Verification Report](docs/m1_verification_report.md)
- [Changelog (M0–M10)](CHANGELOG.md)
- [Licenses & Asset Provenance](LICENSES.md)
- License: code and shaders are [MIT](LICENSE); the original soundtrack and cue sheets are [CC BY-NC 4.0](LICENSE-ASSETS.md); Poly Haven scans are CC0.
