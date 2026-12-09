# Baked cloth for the opening banner and canopy

The renderer's baked-cloth sampling now lives in the portable
`BakedClothPose` implementation. The Windows renderer uses it before uploading
current and previous vertices and building or refitting its cloth acceleration
structures. The shared implementation preserves the two authored banner
tracks, the two canopy spans, Tensor solo timing, reduced motion, grid
alignment, and the source position, normal and tangent calculations.

On the M6, eight banner poses and twelve canopy poses produced the same
vertex bytes as the pre-extraction Windows algorithm compiled from commit
`2d90b18`. The comparisons included seeks, halfway keys, the banner's
motion threshold and both sides of the canopy bake windows. Missing tracks
also preserved the original rest vertex values. The canopy range includes
interleaved static vertices, which remained in the comparison.
[M6 source and Metal results](evidence/m6.txt)

The Metal check gave the raster pipeline and the triangle acceleration
structure the same live indexed vertex buffer for each part. Each of the 15
offscreen 64 × 64 patches had 4,096 matching coverage samples. The largest
absolute difference in hit distance was 0.0000057 scene units and the
largest Euclidean difference in interpolated unit normals was 0.0000556.
Metal API validation was enabled. The patch probes use local orthographic
views and freshly built BLASes. Their timings are diagnostic and do not
measure player frame time.
[Metal triangle geometry descriptor](https://developer.apple.com/documentation/metal/mtlaccelerationstructuretrianglegeometrydescriptor?language=objc)

```sh
bash platform/mac-film-cloth/verify.sh
```

## Mac player integration

The Mac raster player draws the authored mast and animated banner during
Last Light. The existing Metal material path uses the source silk color,
roughness, sunset direction and backlighting formula. The banner's full
scene lighting and reflected and transmitted ray contributions remain
pending. The normal raster graph animates the four cathedral ribbons in
their authored cue windows. Where the source raster overlay participates, it
binds the same compact vertex and index buffers. Each command retains its
own current vertices and the immutable indices. The package manifest includes
both physics bakes. The enabled original ray overlay keeps the canopy at
rest until the ray acceleration structures and shading reads can share the
animated vertices. The Technologies panel reports the cloth route.

The M6 source raster and fallback graph passed a Metal API validation run
at 8, 105, 154 and 330 seconds. At 105 seconds the source pass encoded all
four animated ribbon draws using the fallback pass's current cloth buffers.
A backward seek to 8 seconds restored every final BGRA byte. The latest
development player also compiled with original ray support and passed
ad-hoc signature verification. These checks do not establish continuous
presentation or the High path's performance.
[Player graph receipt](evidence/mac-player.txt)

The [wired Windows Release retest](../../docs/mac-port-windows-regression.md)
includes film captures at 20, 125 and 330 seconds.
