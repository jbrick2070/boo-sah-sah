# NVIDIA Reflex on Windows

The Windows hardware preset uses NVIDIA Streamline 2.14.16. Follow the [Reflex guide](https://github.com/NVIDIA-RTX/Streamline/blob/main/docs/ProgrammingGuideReflex.md) and [PC Latency guide](https://github.com/NVIDIA-RTX/Streamline/blob/main/docs/ProgrammingGuidePCL.md) when changing marker order or support checks.

```powershell
python tools/fetch_streamline.py
./scripts/build.ps1 -Preset x64-hardware-release
./build/x64-hardware/boo_sah_sah.exe --reflex on --frame-generation off --export-diagnostics reflex.json
./scripts/package_release.ps1 -Preset x64-hardware-release
```

Use **Shift+8** or `--reflex off|on|boost`. The default request is On. The player checks the runtime, device, features and driver status. Unsupported systems keep ordinary presentation. Frame Generation needs active Reflex and independent driver support. `--no-streamline` bypasses the runtime entirely. The baseline build excludes it even when a developer has the SDK installed.

**Frame Warp** is unavailable in this integration. Older settings `warp`, `frame_warp`, `framewarp` and `reflex2` request ordinary Reflex On and retain the compatibility reason. D3D12 WARP in the software tests is Microsoft's software renderer.

## Reading a diagnostic

Look at `reflex_requested`, `reflex_effective`, `reflex` and `reflex_reason` together. The timing window covers up to 64 frame IDs within one mode. `reflex_sim_to_gpu_ms` measures from simulation start through GPU rendering. The corresponding `_avg_ms`, `_p95_ms` and `reflex_samples` describe the fresh sample set. Stale or unavailable data produces null timings and a zero count. A measured interval excludes the rest of the input and display chain. Compare identical scenes with Frame Generation off before drawing conclusions about latency.

For regression, test Off, On, Boost, legacy Warp, Frame Generation and the bypass on the same GPU. Test an integrated adapter, an absent runtime folder and an incomplete plugin set in isolated copies. Check the exit code, reported mode and fallback reason. Never remove DLLs from an installed copy.
