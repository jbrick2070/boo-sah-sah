# Metal diffuse-path prototype

`bash platform/mac-path-probe/run.sh /tmp/boo-path.png` renders an offscreen
diagnostic image using the authored 48-second camera and 101,180 original
orchid and cathedral triangles. The requested image is a 1024-sample reference;
`/tmp/boo-path.png.one-sample.png` shows a single sample. Without an output
argument both images and the temporary build are removed automatically.

The source reference is `traceDiffusePath`, `pathRandom` and
`sampleDiffuseDirection` in `assets/shaders/m2_mesh.hlsl`. This probe ports the
same integer RNG, per-frame and per-path seed mix, cosine-weighted hemisphere
basis, first indirect intersection, secondary directional-light visibility,
independent diffuse continuation, and 3200-unit far distance. It uses the same
0.010 receiver offset, 0.008 indirect-ray minimum, 0.012 second-hit normal
offset and 0.016 shadow-ray minimum. The 1/2/4 same-frame path budgets match
the source's Low/Medium/High counts; the convergence test additionally
averages multiple independent temporal seeds in one diagnostic dispatch.

The CPU reference is a separately written Möller–Trumbore intersector and
scalar sampler. It checks 48 spatially distributed single paths, including
primary misses, indirect misses and indirect hits; its selected secondary rays
include visible and blocked key and environment cases. Sixteen four-path frame
averages are also checked, and a repeated frame must be bit-identical. In one
M6 run the maximum CPU/GPU color error was 0.0000001 and the maximum sampled
intersection-distance error was 0.0000014 scene units.

For convergence, the image at 1, 4, 16, 64 and 256 accumulated temporal seeds
is compared against a **disjoint** 1024-seed reference on visible geometry
pixels. The measured RGB RMS errors were 0.106997, 0.053441, 0.026766,
0.013819 and 0.007495 respectively. The reference is itself sampled and this
is a fixed-camera 160×90 diagnostic, not a ground-truth film image or a test
of temporal motion, reprojection, or denoising.

This is intentionally **not the original Windows renderer or full-film path
tracing**. The Windows shader reads the original albedo, metallic and emissive
materials, alpha cutouts, authored sky/environment, sun and cloud transmission.
Here all geometry is opaque, primary and secondary normals are geometric,
reflectance and the key light are fixed diagnostic values, the sky is an
analytic diagnostic gradient, and emission is zero. It omits most scene
geometry, glass, animation, primary raster shading, source integration and
denoisers. GPU work is not connected to the experimental player. Do not use
these numbers to choose a release quality setting until actual material,
lighting, scene and image comparisons are made.

Set `BOO_PATH_PROFILE_1440=1` to additionally time 30 warmed 2560×1440 isolated
GPU path dispatches at one and four paths per pixel. Those measurements omit
acceleration-structure creation, the rest of the render graph, display and
frame-to-frame motion; they are not full-frame or sustained playback timings.
One M6 run measured 3.05 ms p95 for one path and 8.56 ms p95 for four paths
at 1440p. No release quality default follows from this isolated experiment.
The prototype uses Apple's documented [Metal acceleration structures](https://developer.apple.com/documentation/metal/ray-tracing-with-acceleration-structures).
