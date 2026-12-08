# Offscreen Metal ray-traced shadow prototype

Run `bash platform/mac-shadow-probe/run.sh /tmp/boo-shadow.png` on a Mac with
Metal ray tracing and Xcode's Metal toolchain. Supplying a PNG path preserves
the image; without one the script removes it with the temporary build directory.

The prototype uses the authored 48-second full-film camera, the original
CRC-validated Glass Orchid mesh with its authored placement, and the original
Enamel Cathedral mirror and enamel parts 200–215 selected by the Windows film
at that time. It combines 101,180 static triangles in a Metal acceleration
structure, traces primary camera rays, then casts directional-light visibility
rays. A neutral analytic ground plane, diagnostic palette, and a single test
light make the shadows visible; those are not the film's authored materials or
lighting. The image is a diagnostic render, not a film frame.

The test compares shadows enabled and disabled and requires a visible change.
It selects 16 spatially distributed pixels from each of five categories:
background, lit mesh, shadowed mesh, lit receiver, and shadowed receiver. An
independent brute-force CPU triangle intersector checks each selected primary
hit or miss and each applicable shadow result. In a run on the M6, all 80
checks passed, the largest primary-distance error was 0.0000038 scene units,
and shadows changed 42,215 of 230,400 pixels. That run measured a GPU
acceleration build at 8.482 ms and single 640×360 frames at 0.213 ms without
shadow rays and 0.358 ms with them. These isolated measurements exclude scene
updates, post-processing, display and other film work; they are not sustained
frame timings or a 60 fps result.

This prototype does not include the whole scene, mesh animation, original PBR
materials, film cues, denoising, path tracing, or renderer integration. It uses
Apple's documented [Metal ray-tracing acceleration structures](https://developer.apple.com/documentation/metal/ray-tracing-with-acceleration-structures).
