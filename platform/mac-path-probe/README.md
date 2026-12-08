# Metal diffuse-path prototype

`bash platform/mac-path-probe/run.sh /tmp/boo-path.png` renders an offscreen
experiment with the authored 48-second camera and 101,180 original orchid and
cathedral triangles. The requested image uses 1024 temporal samples;
`/tmp/boo-path.png.one-sample.png` shows one sample. Without an argument the
images and temporary build are removed automatically.

The source is `traceDiffusePath`, `pathRandom`, `sampleDiffuseDirection` and
`sampleIblEnv` in `assets/shaders/m2_mesh.hlsl`. The probe uses the original
BC7 sRGB albedo and BC7 linear ORMT texture arrays, per-submesh material slice,
interpolated mesh UVs, and source distance-based mip and reflectance formula.
It also samples the original RGBA16F equirectangular night-environment layer
at roughness 0.18 and multiplies that component by 0.55. Its selected source
key is the act 1, daylight-zero direction and radiance, with cloud transmission
fixed at 1. These are controlled source-derived inputs, not a claim that all
actual scene conditions at 48 seconds have been reproduced.

The procedural sky component, time-varying night factor, scene flags, emissive
term, cloud transmission, alpha cutouts, glass and animated or missing scene
geometry remain unimplemented. The source uses an anisotropic wrap sampler
with a -0.25 mip bias; this probe uses trilinear wrap at the shader-specified
mip and has not established parity with Direct3D's anisotropic sampling.
Primary and secondary normals are geometric, and there is no original primary
raster shading, denoising or player integration. This is not full-film path
tracing, and the isolated image is not a faithful frame of the film.

The diagnostic mode retains fixed material, sky and key so a separately
written scalar CPU Möller–Trumbore intersector and path sampler can check the
transport. It checks 48 spatially distributed single paths including primary
misses, bounce misses and bounce hits, plus 16 four-path averages. The RNG,
seed mix, cosine hemisphere, key and environment visibility, 3200-unit far
distance, and 0.010 / 0.008 / 0.012 / 0.016 origin and minimum distances
follow the source. One M6 run had a maximum diagnostic CPU/GPU color error of
0.0000001 and distance error of 0.0000014 units.

For source inputs, 32 authored-geometry UV/material test samples compare GPU
filtered BC7 values to independently calculated CPU bilinear and mip
interpolation of individual GPU-decoded texels: maximum RGB error 0.0002289.
The CPU check depends on Metal's BC7 decompression and is not an independent
BC7 decoder or a Direct3D comparison. Another 64 background directions compare
the GPU environment samples to a scalar CPU interpolation of the original
RGBA16F bytes, with maximum RGB error 0.0000217. This tests texture sampling
separately; the complete source-input path has not been compared to an
independent CPU radiance reference. The source-input frame is also checked for
finite, repeatable output.

At 160×90, source-input images at 1, 4, 16, 64 and 256 accumulated temporal
seeds had RGB RMS errors of 0.034341, 0.017004, 0.008619, 0.004357 and
0.002366 against a **disjoint** 1024-seed reference on visible geometry. The
reference is itself sampled and the incomplete lighting makes this a noise
convergence test, not an image-quality measurement against the Windows film.

Set `BOO_PATH_PROFILE_1440=1` to time 30 warmed 2560×1440 isolated GPU path
dispatches. On the M6 the source-input probe measured 5.60 ms p95 at one path
and 20.48 ms p95 at four paths. These timings omit acceleration-structure
creation, the rest of the graph, display, and motion and do not represent full
frame time or sustained playback. Do not use them to select release defaults.
The prototype uses Apple's documented [Metal acceleration structures](https://developer.apple.com/documentation/metal/ray-tracing-with-acceleration-structures).
