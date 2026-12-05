# RTX 5080 Laptop GPU reference measurements

The results card uses measurements from the maintainer’s NVIDIA GeForce RTX 5080 Laptop GPU on mains power (`PCI 10DE:2C59`, Windows x64, Intel Core Ultra 9 275HX, Intel AI Boost `8086:AD1D`).

- **Protocol 4 (`2.4.2.0`, current):** captured on 5 December 2026 with display driver `32.0.16.2147`. Protocol 4 reflects the `2.4.2.0` Living-City Craft & Story Pack (`rasterOnly` tail-append architecture leaving `m2_mesh.hlsl` untouched, Taipei basin low-poly horizon belt, story-synced conformal media facades via dedicated `m2_facade_ps.cso`, Huangpu river cruiser + wake, Shenzhen patrol cutter + 4 IALA channel buoys + 22 gap-only road traffic capsules, layered Shanghai/Taipei/Shenzhen airspace corridors, and 17 synchronized `0.5 Hz` warm-amber rooftop aviation warning beacons).
- **Protocol 3 (`2.4.1.0`, historical):** captured on 5 December 2026 with display driver `32.0.16.2147`. Protocol 3 reflects the `2.4.1.0` visual pipeline (tap-aware defocused CA fade, Shenzhen skyline staging, cloud shadow injection in froxel fog + startup fog PSO prewarming, pane-masked glass rivulets + porous sill wicking, brushed-metal anisotropic GGX, conductor multi-scattering GGX LUT, Shanghai & Shenzhen box-projected local HDR probes, `PSDeterministicResolve` firefly clamp, and Xe/RTX register-pressure tuning).
- **Protocol 2 (`2.4.0.0`, historical):** captured on 4 December 2026 with display driver `32.0.16.2147`. Protocol 2 reflects the `2.4.0.0` visual pipeline (6-level Karis bloom, asymptotic OkLab tone mapper, city practical lights cell grid with Karis tube spill, stateless `96 × 54 × 48` HG-Draine froxel fog with far-field handoff, Wetness v2, JCGT Eq. 13 specular anti-aliasing, exterior glass rivulets, and unified floor clusters).
- **Protocol 1 (`2.0.0.0`–`2.3.1.0`, historical):** captured on 28 November 2026 with display driver `32.0.16.2140` (`2.1.0.0` reference rows with `2.0.0.0` figures shown below for comparison). Protocol-1, Protocol-2, and Protocol-3 references remain immutable so saved runs never compare across protocols.

Each fixed-shot reference is the first completed mains-powered run of that protocol that passed every execution, timing and process-exit check (after shader warm-up). Only completed runs with 30 warm-up frames and all 180 measurements qualify. GPU time includes the clean film shot at 1280 × 720 output and excludes viewer startup, preparation and presentation.

| Build | Protocol | Driver | Input | Output | Typical GPU frame (ms) | Worst GPU frame (ms) |
| --- | --- | --- | ---: | ---: | ---: | ---: |
| 2.4.2.0 | RC4 raster | 32.0.16.2147 | 1280 × 720 | 1280 × 720 | 0.7552 | 0.7848 |
| 2.4.2.0 | PT4 High path tracing | 32.0.16.2147 | 1280 × 720 | 1280 × 720 | 6.8709 | 10.3137 |
| 2.4.2.0 | DLSS-Q4 Super Resolution Quality | 32.0.16.2147 | 853 × 480 | 1280 × 720 | 1.3811 | 2.1685 |
| 2.4.1.0 | RC3 raster | 32.0.16.2147 | 1280 × 720 | 1280 × 720 | 0.7304 | 1.3397 |
| 2.4.1.0 | PT3 High path tracing | 32.0.16.2147 | 1280 × 720 | 1280 × 720 | 5.4236 | 9.6172 |
| 2.4.1.0 | DLSS-Q3 Super Resolution Quality | 32.0.16.2147 | 853 × 480 | 1280 × 720 | 1.0740 | 2.0114 |
| 2.4.0.0 | RC2 raster | 32.0.16.2147 | 1280 × 720 | 1280 × 720 | 0.8135 | 1.5665 |
| 2.4.0.0 | PT2 High path tracing | 32.0.16.2147 | 1280 × 720 | 1280 × 720 | 6.9582 | 9.5294 |
| 2.4.0.0 | DLSS-Q2 Super Resolution Quality | 32.0.16.2147 | 853 × 480 | 1280 × 720 | 1.1690 | 2.1181 |
| 2.1.0.0 | RC1 raster | 32.0.16.2140 | 1280 × 720 | 1280 × 720 | 0.5819 | 0.6006 |
| 2.1.0.0 | PT1 High path tracing | 32.0.16.2140 | 1280 × 720 | 1280 × 720 | 4.0999 | 5.0287 |
| 2.1.0.0 | DLSS-Q1 Super Resolution Quality | 32.0.16.2140 | 853 × 480 | 1280 × 720 | 0.9440 | 1.3090 |
| 2.0.0.0 | RC1 raster | 32.0.16.2140 | 1280 × 720 | 1280 × 720 | 0.6371 | 1.9685 |
| 2.0.0.0 | PT1 High path tracing | 32.0.16.2140 | 1280 × 720 | 1280 × 720 | 4.3686 | 6.0994 |
| 2.0.0.0 | DLSS-Q1 Super Resolution Quality | 32.0.16.2140 | 853 × 480 | 1280 × 720 | 0.9998 | 2.6600 |

### 1440p CLI benchmark reference (`2.4.2.0`, Protocol 4; historical `2.4.1.0`, Protocol 3)

Captured on 5 December 2026 via `--verify-film-benchmark <mode> --no-activate --mute` (mains-powered off-screen worker, 30 warm-up + 180 measured frames, RTX 5080 Laptop GPU, driver `32.0.16.2147`). These 1440p CLI workloads are documented for engineering regression tracking and do not replace the 720p in-app Results card references.

| Build | CLI Mode | Driver | Input | Output | Typical GPU frame (ms) | Worst GPU frame (ms) |
| --- | --- | --- | ---: | ---: | ---: | ---: |
| 2.4.2.0 | `raster-1440p` (RC4 raster) | 32.0.16.2147 | 2560 × 1440 | 2560 × 1440 | 3.0194 | 4.8686 |
| 2.4.2.0 | `path-1440p` (PT4 High path tracing) | 32.0.16.2147 | 2560 × 1440 | 2560 × 1440 | 21.4121 | 27.8477 |
| 2.4.2.0 | `dlss-1440p` (DLSS-Q4 SR Quality) | 32.0.16.2147 | 1707 × 960 | 2560 × 1440 | 4.1005 | 7.9884 |
| 2.4.2.0 | `dlss-rr-1440p` (PT4 High + DLSS-Q4 + RR) | 32.0.16.2147 | 1707 × 960 | 2560 × 1440 | 19.3106 | 27.6356 |
| 2.4.1.0 | `raster-1440p` (RC3 raster) | 32.0.16.2147 | 2560 × 1440 | 2560 × 1440 | 2.7866 | 3.9502 |
| 2.4.1.0 | `path-1440p` (PT3 High path tracing) | 32.0.16.2147 | 2560 × 1440 | 2560 × 1440 | 19.9689 | 27.7313 |
| 2.4.1.0 | `dlss-1440p` (DLSS-Q3 SR Quality) | 32.0.16.2147 | 1707 × 960 | 2560 × 1440 | 3.6453 | 5.9692 |
| 2.4.1.0 | `dlss-rr-1440p` (PT3 High + DLSS-Q3 + RR) | 32.0.16.2147 | 1707 × 960 | 2560 × 1440 | 18.4571 | 30.4436 |

### Render test and Film tour references

- **Render test (1920 × 1080, 24 spp, 510 tiles, path-traced):**
  - **Protocol 4 (`2.4.2.0`, 5 December 2026, driver `32.0.16.2147`):** median of three runs (`63.7374 s`, `31.4830 s`, `32.5016 s`) = **`32.5016 s`** (`32.5 s`) and **`1.5312 Msamples/s`** (`1.5 Msamples/s`).
  - **Protocol 3 (`2.4.1.0`, 5 December 2026, driver `32.0.16.2147`):** median of three runs (`31.2178 s`, `30.3898 s`, `31.2711 s`) = **`31.2178 s`** (`31.2 s`) and **`1.5942 Msamples/s`** (`1.6 Msamples/s`).
  - **Protocol 2 (`2.4.0.0`, 4 December 2026, driver `32.0.16.2147`):** median of three runs (`31.3780 s`, `31.4446 s`, `28.5914 s`) = **`31.3780 s`** (`31.4 s`) and **`1.5860 Msamples/s`** (`1.6 Msamples/s`).
  - **Protocol 1 (`2.1.1.0`, 28 November 2026, driver `32.0.16.2140`):** median of three runs (`25.0 s`, `23.3 s`, `23.0 s`) = **`23.3 s`** and **`2.1 Msamples/s`**.
  - Comparisons use elapsed render time, where lower is faster. The raster Render test and reduced-resolution fallback do not have reference measurements.
- **Film tour (1280 × 720, 6 scenes × 105 frames = 630 frames, raster):**
  - **Protocol 4 (`2.4.2.0`, 5 December 2026, driver `32.0.16.2147`):** middle of three runs (`0.7297 ms`, `0.7474 ms`, `0.7598 ms`) = **`0.7474 ms`** (`0.7 ms`), scene medians `{0.8697, 1.8947, 1.1687, 0.7000, 0.1662, 0.7776}` ms, scene worst `{1.8772, 2.7811, 2.2438, 2.0097, 0.1811, 1.7184}` ms.
  - **Protocol 3 (`2.4.1.0`, 5 December 2026, driver `32.0.16.2147`):** middle of three runs (`0.7244 ms`, `0.7424 ms`, `0.7425 ms`) = **`0.7424 ms`** (`0.7 ms`), scene medians `{0.8501, 1.9933, 1.1078, 0.6863, 0.1600, 0.8121}` ms, scene worst `{1.7697, 2.9820, 2.0452, 1.5427, 0.1820, 1.2363}` ms.
  - **Protocol 2 (`2.4.0.0`, 4 December 2026, driver `32.0.16.2147`):** middle of three runs (`0.7599 ms`, `0.7955 ms`, `0.8097 ms`) = **`0.7955 ms`** (`0.8 ms`), scene medians `{0.9225, 2.4312, 1.2459, 0.7098, 0.1562, 0.8177}` ms, scene worst `{1.8183, 3.2983, 2.2623, 1.5769, 0.1775, 1.5863}` ms.
  - **Protocol 1 (`2.2.0.0`, 28 November 2026, driver `32.0.16.2140`):** middle of three runs (`0.5445 ms`, `0.5461 ms`, `0.5493 ms`) = **`0.5461 ms`** (`0.5 ms`), scene medians `{0.6928, 1.1889, 0.8103, 0.5055, 0.1405, 0.5590}` ms, scene worst `{1.0172, 1.5664, 0.8580, 0.5749, 0.1761, 0.6084}` ms.

### Matching rules & hardware context

The app matches workload protocol, mode, input and output sizes, native Windows/app architecture, stable power source (mains for fixed-shot and Render test; any power state for Film tour) and observed rendering path before displaying a reference. Each bundled reference carries an immutable `protocol` (`1` for `2.0.0.0`–`2.3.1.0`, `2` for `2.4.0.0`, `3` for `2.4.1.0`, `4` for `2.4.2.0`), and each run stamps `kBenchmarkProtocol`. Any protocol without a bundled reference displays `—`. Both columns use the same precision and units; lower frame or render time is faster.

The reference machine has an **Intel Core Ultra 9 275HX** CPU and an **Intel AI Boost** NPU (public PCI model `8086:AD1D`). The independent RTX 4060 Laptop GPU machine (`10DE:28A0`) has an **Intel Core i9-13900H** CPU with no present NPU. In all four fixed-shot protocols, the CPU supplies the scripted director and the NPU is off by preset. Cold/warm viewer startup reference times remain `36.7 s` cold / `7.4 s` warm (28 November 2026 RTX 5080 baseline).
