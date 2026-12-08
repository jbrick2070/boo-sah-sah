# Taipei Metal preview

This native macOS prototype loops the 60-second M1 Taipei sequence from Boo Sah Sah 2.4.2.0. It reuses the raster shader, camera path, procedural score, six-level HDR bloom, and Sanctuary film grade. The audio playhead drives playback.

On Apple GPU family 10 and later, the caustic field runs the PC version's 64-layer SIREN model using Metal 4 tensor operations. The original scalar caustic shader is available through `--scalar` and serves as the fallback on earlier devices.

With Xcode and the Metal toolchain installed, build the native preview on the Mac:

```sh
bash build.sh
open ".build/Taipei Preview.app"
```

The checked-in `generated/*.metal` files are SPIRV-Cross output from the verified prototype, compiled from the original HLSL. They allow Mac builds without DXC or SPIRV-Cross. When the source shaders change, regenerate and compare them explicitly: on Windows run `compile-shaders.ps1` with a DXC release that supports SPIR-V, transfer the seven generated `.spv` files over the direct link, and on the Mac run:

```sh
for stage in fullscreen tensor scene bloom-down bloom-up composite-vertex composite-fragment; do
  spirv-cross ".build/$stage.spv" --msl --output "generated/$stage.metal"
done
```

Do not assume generated shaders are in sync after changing HLSL; they must be regenerated and revalidated. The prototype's support headers and guarded audio source are kept here for the Mac preview; the Windows build remains unchanged.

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
".build/Taipei Preview.app/Contents/MacOS/TaipeiPreview" --muted --measure-playback 60
```

The GPU profile renders offscreen frames at fixed timeline positions. The playback measurement uses a 1280×720-point window (1440p on a 2× Retina display) and reports submitted drawables, presentation callbacks, resolution, frame rate, and presentation intervals; it can be affected by display refresh and other GPU workloads. A zero presentation timestamp is counted as unpresented. The window targets 60 fps with a 1440p render ceiling.

On December 8, 2026, an M6 mini driving a 60 Hz display presented 3,593 measured frames at 2560×1440 over 59.92 seconds: 59.95 fps average, 16.67 ms p95 interval, and 50.00 ms maximum interval. Of 3,598 submitted drawables, 3,595 callbacks arrived before reporting, including two zero timestamps; three callbacks were still pending. This run was muted and covered the Taipei loop with neural caustics; it does not establish performance for the full film or every workload. On the same machine an offscreen neural profile at 1440p measured 9.92 ms median and 11.89 ms p95 across 60 frames after closing other preview processes.
