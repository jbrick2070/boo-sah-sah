# Animated film ray-scene snapshot

This is an **isolated experimental geometry component** for the existing Mac
film renderer, not a player feature. It builds a world-space triangle snapshot
for `90 <= t < 245` from the original checked-in BMESH assets, using the current
Mac raster graph's active cathedral parts and translations, the main orchid
transform, and both source-derived moving planter orchid transforms. It retains
one actor, part and material ID per triangle. Unsupported or non-finite times
clear the output and return an error instead of leaving an old scene available.

`BooFilmRayScene` uploads a snapshot and synchronously builds a Metal primitive
acceleration structure, plus buffers for its vertices and primitive metadata.
Build it on a worker, not the render or audio thread; retain the object while
any encoded GPU work uses it and coordinate accesses on the caller's queue.
It is deliberately a simple, unindexed, immutable snapshot and rebuild: it does
not refit, cache, stream or establish a viable per-frame runtime budget. Scene
construction assumes the current Family full-motion raster settings. It is not
wired into the graph or player.

`bash platform/mac-film-ray-scene/verify.sh` checks the accepted interval,
scene-clearing on unsupported times, per-actor topology and changing planter
transforms, then compares actual Metal ray intersections with an independent
CPU Möller–Trumbore reference at 105 and 196 seconds. It also validates the
GPU-returned actor, part and material metadata against the actual triangle, and
compares 77 camera rays at each time with the subset mesh renderer's actual
320×180 linear-distance output. This raster check draws the same opaque orchid,
planter and cathedral subset; it does not exercise deferred glass or the rest
of the graph. The test builds in a temporary directory and removes build files.

On the M6, the 105-second snapshot contained 144,340 triangles; 109 test rays
produced 61 hits and 48 misses, with all four actors hit and a maximum CPU/GPU
hit-distance difference of 0.00003910 scene units. At 196 seconds 130,548
triangles produced 42 hits and 67 misses, again covering all actors, with a
maximum difference of 0.00000143. Of the 77 raster-camera samples, 29 hits and
48 background samples agreed at 105 seconds (maximum distance difference
0.00011587), and 10 hits and 67 background samples agreed at 196 seconds
(maximum difference 0.00021648). The 196-to-197 snapshots changed all 34,156
triangles in each moving planter, while the currently static hero did not move.
These are sparse samples, not whole-frame or continuous-film validation.

The snapshot omits city buildings, other kits and characters, particles, the
background, loose petals and source hero-orchid deformation. It treats glass,
cutouts and all other triangles as ordinary opaque intersections: the metadata
does not implement transparency, alpha testing, material shading or ray
visibility rules. The Mac hero itself is not yet fully posed like the Windows
source, and reduced motion, Midnight, cinematic effects and other scene modes
are not represented. No reflections, shadows, diffuse irradiance, path tracing,
image-quality comparison or frame-time measurement is provided here. Do not use
this partial snapshot as the whole film scene or infer that its geometry is
ready for a production ray-lighting pass. The existing diffuse-path experiment
still needs the separately evaluated material and lighting terms described in
`../mac-film-path-split/README.md`.

Apple API references: [Metal acceleration structures](https://developer.apple.com/documentation/metal/mtlaccelerationstructure) and [ray tracing with acceleration structures](https://developer.apple.com/documentation/metal/ray-tracing-with-acceleration-structures).
