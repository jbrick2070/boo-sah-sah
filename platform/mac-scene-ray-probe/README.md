# Metal ray intersections with original film geometry

Run `bash platform/mac-scene-ray-probe/run.sh` on a Mac with Xcode's Metal
toolchain and Metal ray tracing support. The script builds in a temporary
directory and removes it on exit.

The test loads the original Glass Orchid BMESH with the upstream CRC-checking
loader, applies the authored full-film static orchid transform used at 48 and
72 seconds, and builds a Metal primitive acceleration structure from its
34,156 indexed triangles. For each of those two original film cameras it fires
a 19×11 grid of rays through the structure. An independent CPU
Möller–Trumbore implementation checks every GPU hit or miss and compares
closest hit distances with tolerance `max(0.001, distance * 0.0001)`.

On the M6, one run passed all 418 rays: 68 hits and 350 misses, with a maximum
CPU/GPU hit-distance difference of 0.0000007 scene units. One diagnostic GPU
build took 2.914 ms and the 418-ray dispatch took 0.040 ms; those are single
measurements and do not represent full-scene or film frame time.

This is a static-mesh ray intersection foundation. It does not include the
other scene geometry, moving parts, materials, ray-traced lighting, shadows,
reflections, path tracing, or film renderer integration. The sample uses
Apple's documented [Metal ray tracing acceleration structures](https://developer.apple.com/documentation/metal/ray-tracing-with-acceleration-structures).
