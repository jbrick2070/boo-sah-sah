# Experimental partial film ray shadows

The optional `FilmRayShadowRenderer` is connected to the experimental film
graph and player with `--ray-shadow`. It is **off by default**. From 45 seconds
inclusive to 82 seconds exclusive, it builds a visibility mask from the static
original orchid and cathedral geometry, splits their existing material shading
into ambient and direct terms, and applies the mask only to direct light. A
visible-mesh prepass tests against the combined scene distance; other visible
geometry and background pixels retain their original HDR values. Unsupported
times pass through unchanged. If setup fails, the graph reports a fallback and
continues without this pass.

Only the orchid and active cathedral parts participate. Other meshes and the
procedural background neither cast nor receive these shadows; transparent
materials, animated geometry, original lighting parity, soft shadows and
emissive material handling are not implemented. The component checks that the
selected cathedral parts remain static throughout the interval and falls back
if that assumption changes. It duplicates material resources and raster work,
so it is a prototype for evaluating integration rather than a release design.

`bash platform/mac-film-ray-shadow/verify.sh /tmp/boo-shadow.png` checks the
mesh-only path, supported interval boundaries, four interval samples, unchanged
alpha, and exact preservation of an artificially foreground-occluded image.
At 48 seconds the test found 18,529 changed 640×360 pixels and no RGB channel
brightening greater than 0.01 HDR units. Its 30 warmed mesh-plus-shadow GPU
frames measured 1.480 ms p95 in one M6 run; that excludes the procedural
background, bloom, display and other film work.

The film graph verifier also compares the final 48-second image with and
without the option and checks that the 82-second image is byte-identical. In
one M6 run, 12,702 final pixels changed at 640×360. With
`BOO_PROFILE_SHADOW=1`, 30 serial offscreen 2560×1440 full-graph GPU frames at
48 seconds measured 12.45 ms p95 without the option and 13.53 ms with it. This
is one scene sample, excludes presentation and is not proof of sustained 60 fps.
The player must still be visibly tested, including playback, quality, and its
technology report. Full film ray tracing and path tracing remain unfinished.
