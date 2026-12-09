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

The production Mac player still needs to bind these current vertex buffers in
its source opaque, glass and ray passes, rebuild or refit the relevant BLAS
before TLAS publication, and retain each frame's buffers until GPU completion.
The local bundle also needs the two bake assets once the production path
uses them. This check covers the deformed fabric and leaves the rigid banner
mast for the source geometry integration. The
[wired Windows Release retest](../../docs/mac-port-windows-regression.md)
includes film captures at 20, 125 and 330 seconds.
