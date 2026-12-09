# Original city batches in the partial ray overlay

When `BOO_ORIGINAL_CITY_RAYS=1` and the source city raster pass is enabled with
`BOO_ORIGINAL_CITY=1`, the experimental original ray overlay can additionally
shade the eligible visible source city packets. The source and ray paths share
the same validated live sample, viewport, camera and scene constants. Atlas
instance IDs remain the exact TLAS user IDs even across skipped glass, cutouts
and offscreen ray-only packets. The source-city raster count must match the
snapshot before the ray encoder is created; a mismatch preserves the raster
frame. The city ray option defaults off.

Only mask-1 opaque visible city packets become primary ray draws. Glass,
cutouts and mask-2 materials keep their existing raster/glass handling.
Offscreen ray-only city packets remain in the acceleration structure without
being drawn as visible city geometry. The underlying ray scene is still partial,
with other geometry and lighting gaps; the practical-light compatibility guard
continues to retain the source raster frame when needed.

Run the isolated city-only GPU fixture and full graph check with prebuilt source
shader directories:

```sh
bash platform/mac-film-ray-city/probe.sh /path/to/raster/build /path/to/ray/out
BOO_BUILD_ORIGINAL_RAYS=1 BOO_TEST_ORIGINAL_RAYS=1 \
BOO_TEST_CITY_RESOLVE_DIR=/path/to/resolve/build \
BOO_ORIGINAL_OPAQUE_DIR=/path/to/raster/build \
BOO_ORIGINAL_RAY_DIR=/path/to/ray/out BOO_ALLOW_PARTIAL_RAY_SCENE=1 \
  bash platform/mac-film-integration/verify.sh
bash platform/mac-film-ray-atlas/verify.sh
```

The first command creates and removes an APFS-cloned scratch copy and routes
only the city's actual production atlas draw list through the existing shader
fixture. It verifies GPU-completed original shader queries, color changes,
unchanged depth/distance/focus and identity failure fallbacks. The full graph
check covers source city with original rays, scene selection mismatch and
recovery, and preservation of façade and motion signals. The optional resolve
directory runs the additional city plus source spatial-resolve check. [M6 evidence](evidence.txt)
records the sampled counts and limitations; these are functional checks, not
real-time playback or full-film image-parity measurements.
