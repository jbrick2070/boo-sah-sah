# Taipei Metal preview

This native macOS prototype loops the 60-second M1 Taipei sequence from Boo Sah Sah 2.4.2.0. It reuses the raster shader, camera path, procedural score, six-level HDR bloom, and Sanctuary film grade. The audio playhead drives playback.

On Apple GPU family 10 and later, the caustic field runs the PC version's 64-layer SIREN model using Metal 4 tensor operations. The original scalar caustic shader is available through `--scalar` and serves as the fallback on earlier devices.

From Windows, compile the preview shaders with a DXC release that supports SPIR-V.

```powershell
.\compile-shaders.ps1 -Dxc C:\path\to\dxc.exe
```

In the Mac copy of the same checkout, put the generated `.spv` files in this directory's `.build` folder. With Xcode, the Metal toolchain, and SPIRV-Cross available, run:

```sh
bash build.sh
open ".build/Taipei Preview.app"
```

Use Command-T to open Technologies and Command-Shift-M to toggle mute. To open the Technologies panel with the score muted:

```sh
open ".build/Taipei Preview.app" --args --muted --show-technologies
```

The ray-tracing line runs a Metal acceleration-structure hit-and-miss test. The neural line compares GPU caustic samples with a CPU evaluation of the same weights. Rasterization, bloom, and compositing run in the film. The film's ray-traced lighting, path tracing, particles, and NPU-driven effects still have porting work.

To render a PNG at a fixed time in the preview loop, run:

```sh
".build/Taipei Preview.app/Contents/MacOS/TaipeiPreview" 4 taipei-04.png
```

Print the technology report and measure both caustic paths from the command line:

```sh
".build/Taipei Preview.app/Contents/MacOS/TaipeiPreview" --technologies
".build/Taipei Preview.app/Contents/MacOS/TaipeiPreview" --profile 1080 1440 2160
".build/Taipei Preview.app/Contents/MacOS/TaipeiPreview" --scalar --profile 1080 1440 2160
```

The M6 measured 10.54 ms at the 95th percentile for the neural path at 2560×1440, versus 22.05 ms at 3840×2160. Each resolution used 60 measured frames across 12 timeline positions. The window targets 60 fps with a 1440p render ceiling based on those results.
