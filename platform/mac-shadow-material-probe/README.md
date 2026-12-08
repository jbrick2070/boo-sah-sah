# Direct-light-only ray-shadow prepass prototype

Run `bash platform/mac-shadow-material-probe/verify.sh /tmp/boo-shadow-material.png`
on a Mac with Metal ray tracing, BC texture compression and Xcode's Metal
toolchain. Omit the PNG path to remove the image with the temporary build.

This isolated experiment renders the original orchid and active cathedral
parts using the existing film mesh vertex, normal-map and GGX functions and
original albedo, normal and ORMT texture arrays. A split-light mesh pass writes
ambient, direct light and linear camera distance separately. The reusable
`FilmShadowMask` consumes the distance and matching world-space geometry; a
separate compositor produces `ambient + emission + visibility * direct`.
The emission input is a deliberately nonzero **synthetic** test signal; the
current film mesh shader does not yet provide an authored emissive channel.
Only the direct-light term is multiplied by visibility.

The test uses authored 130- and 131-second cameras and scene visibility, with
76,028 original triangles including 13,792 cathedral ribbon triangles. It
applies the original time-varying ribbon transforms to both the raster pass
and the rebuilt acceleration structure. Ribbon part 216 moves 0.065335 scene
units between the two snapshots. For every pixel, it compares unshadowed
ambient plus direct against `FilmMeshRenderer` with the same geometry and
materials, and compares the composed result against a scalar CPU calculation.
It also validates 32 stratified primary and shadow rays per snapshot with an
independent CPU triangle intersector.

In one M6 run, all checks passed. The unshadowed split differed from the
current renderer by at most 0.0003066 and 0.0023931 RGB units at 130s and
131s respectively, with RMS errors 0.0000018 and 0.0000099. Differences are
not zero because separate render targets alter floating-point evaluation.
The composition matched the CPU calculation at the reported precision, and
maximum CPU/raster depth differences were 0.0000377 and 0.0000390 scene units.
The shadow mask removed a nonzero direct term at 12,934 and 12,005 pixels;
ambient and the synthetic emission remained present.

At 320×180, a static snapshot's split+mask+compose command measured over 30
warmed GPU samples had p95 values of 1.100 ms and 0.907 ms at 130s and 131s,
with maxima of 6.115 ms and 5.887 ms. The separate acceleration-structure
setup took 9.320 ms and 6.712 ms wall time in those individual runs, including
pipeline setup and synchronous build. These measurements exclude full-scene
geometry, animated updates within the timing loop, the rest of the film graph,
display, and higher resolutions. They do not establish a 60 fps film budget.

This is not wired into the film app. It covers only the orchid and cathedral
subset over a neutral far background, uses a hard directional light and fixed
bias, and does not port the full film lighting, emissive materials, sky,
particles, transparency, reflection or path-tracing behavior. Correct scene
integration needs authoritative shared geometry and visibility, efficient
acceleration-structure updates, material handling, temporal quality checks,
and comparisons across all acts and target resolutions.
