# Experimental partial film ray shadows

The optional `FilmRayShadowRenderer` is connected to the experimental film
graph and player with `--ray-shadow`, and is **off by default**. It currently
falls back even when requested: the hero orchid now moves while the old mask
and split-light prepass use a static orchid snapshot. Initialization detects
that mismatch and reports `Animated orchid geometry needs an updated ray-shadow
acceleration structure`; the graph retains its baseline image. The Technologies
panel reports the fallback. Animated acceleration-structure updates and a
matching prepass must be implemented and verified before re-enabling it.

The preceding static experiment covered 45–82 seconds and split ambient from
direct light for orchid and cathedral geometry. The historical results below
are from that earlier static geometry, not the current animated film.

Only the orchid and active cathedral parts participate. Other meshes and the
procedural background neither cast nor receive these shadows; transparent
materials, animated geometry, original lighting parity, soft shadows and
emissive material handling are not implemented. The component checks that the
selected cathedral parts remain static throughout the interval and falls back
if that assumption changes. It duplicates material resources and raster work,
so it is a prototype for evaluating integration rather than a release design.

Before the animated pose change, the former mesh-only verifier checked supported
interval boundaries, unchanged alpha and foreground occlusion.
`bash platform/mac-film-ray-shadow/verify.sh` now checks the explicit fallback.
At 48 seconds the test found 18,529 changed 640×360 pixels and no RGB channel
brightening greater than 0.01 HDR units. Its 30 warmed mesh-plus-shadow GPU
frames measured 1.480 ms p95 in one M6 run; that excludes the procedural
background, bloom, display and other film work.

The current graph verifier checks that requesting the option preserves the
baseline at 48 and 82 seconds and reports the fallback. The earlier static
graph changed 12,702 pixels at 48 seconds; that result no longer describes the
active renderer.
The player must still be visibly tested, including playback, quality, and its
technology report. Full film ray tracing and path tracing remain unfinished.
