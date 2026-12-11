# NVIDIA Reflex on Windows: status and next steps

Status 2026-12-11, branch `mac-port` (e4e70db = release b01f460 + Dec 8–10 work). Survey by a scout agent; the key claims were spot-checked against the source.

## Bottom line

- **Reflex Low Latency already ships in 2.4.2.** It runs through Streamline `sl.reflex` + `sl.pcl`, with Off/On/Boost, default On (`include/boo/api.hpp:64,315`, `config/default.toml:40`).
  - CLI `--reflex`, Shift+8 cycles it, and the HUD shows its state.
  - DLSS Frame Generation correctly requires Reflex (`frame_generation.cpp`, `s.fg = s.reflex && ...`).
- **Reflex 2 Frame Warp (the Dec 8–10 WIP) is a scaffold and doesn't work yet.** `--reflex warp` parses, but nothing feeds it:
  - `src/app/main.cpp:3032` still calls the 2-argument `beginSimulation`, so warp never turns on (checked).
  - Shift+8 uses `% 3u` (`main.cpp:3383`), so it never reaches FrameWarp (checked).
  - `setLateWarpCallbacks`, `recordInputSample`, `recordCameraConstructed` and `flushSceneAndWaitForLateWarp` are declared or defined but never called.
  - `render.hpp:381` uses `LateWarpFrameOutput` before its declaration at line 479 (checked). This is probably a compile error, so check the Dec 10 build.
  - There is no GPU warp pass. `reflex_warp.cpp` is CPU math only.
  - The code guesses the SDK names (`sl_latewarp.h`, `sl.latewarp.dll`, "once the SDK drops"). Confirm NVIDIA actually publishes these for Streamline before building on them.

## Recommendation

1. **Polish Low Latency now.** This is small, safe, and shippable in 2.4.3. See R1–R4 in `MAC_CODING_PLAN.md` §W.
2. **Park Frame Warp behind a compile flag** until the SDK is confirmed. Keep the WIP, but make sure it builds and that `--reflex warp` falls back to On with a log line instead of silently doing nothing.

## Low Latency polish (R-tasks)

| Task | File | Change |
|---|---|---|
| R0 | `include/boo/render.hpp` | Fix the declaration order (move `LateWarpFrameOutput` above first use) so e4e70db builds. |
| R1 | `src/render/frame_generation.cpp`, `src/app/main.cpp` | Send `eInputSample` PCL markers on input poll (and `ePCLStatsPing` if the overlay needs it), so the NVIDIA overlay and FrameView report PC latency. |
| R2 | `src/app/diagnostics.cpp:261`, `main.cpp:4522` | Export `ReflexHardwareReport.totalPcLatencyMs` to the diagnostics JSON and show it on the HUD. |
| R3 | `src/app/settings.cpp` / `frame_generation.cpp` | Map `--reflex warp` to On while `BOO_HAS_STREAMLINE_LATEWARP` is undefined, and log it once. |
| R4 | `tests/unit/unit_main.cpp` | Unit tests: FG off when Reflex is Off, the warp→On fallback, and parsing aliases. Also rename `tests/integration/warp_playback.cmake` (it is about the D3D12 WARP adapter, not Frame Warp). |

## Frame Warp, if the SDK is confirmed later

Define the callbacks in `d3d12_context.cpp`. Pass `exploreActive`/`reflexAbCompare`/`pausedAccumulating` from `main.cpp`. Call `recordInputSample`/`recordCameraConstructed` each frame. Handle the 4 new `TransportCommand`s. Change `CycleReflex` to `% 4u`. Add HUD strings in all 25 languages, add `sl.latewarp.dll` to `scripts/package_release.ps1` and `packaging/msix/make-msix.ps1`, and add tests for `reflex_warp.cpp`.
