# Metal BLAS build policy comparison

Metal can prioritize intersection performance when building a bottom-level
acceleration structure. This headless M6 fixture compares that option with
the default. The two graphs use the same verified shader libraries,
geometry, instances, live inputs and four diffuse paths. Both build a
fresh top-level acceleration structure on each measured frame using the
default descriptor. Only the cached bottom-level descriptor changes.
[Apple Metal usage documentation](https://developer.apple.com/documentation/metal/mtlaccelerationstructureusage/preferfastintersection)

Each shot contains eight warmup frames and eight consecutive 60 Hz
samples, with the graph order alternating before image readback. A third
draw repeats the default. When the policy comparison or the default repeat
differs, the fixture draws twice using one published exact TLAS.

| Scene | Resolution | Default whole GPU | Prefer intersections | Default ray fragment | Prefer intersections ray fragment | Policy image pairs exact |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 2:34 | 640 × 360 | 28.93 ms | 29.45 ms | 23.95 ms | 24.44 ms | 8/8 |
| 4:10 | 640 × 360 | 19.36 ms | 19.48 ms | 15.79 ms | 16.03 ms | 7/8 |
| 2:34 | 2560 × 1440 | 187.26 ms | 185.86 ms | 161.95 ms | 160.56 ms | 8/8 |
| 4:10 | 2560 × 1440 | 133.30 ms | 133.33 ms | 107.82 ms | 107.70 ms | 4/8 |

The table reports medians. Referenced BLAS sizes, current TLAS allocations
and logical path query counts matched across each pair. The small change
at 2:34 did not carry across both resolutions and shots. The current
renderer continues to use the default build policy.
[Per-frame timings, image hashes and geometry receipts](evidence/m6.json)

The 1440p default/default repeat at 4:10 differed on two samples
when each draw built a fresh TLAS. The differences affected 8 and 27
BGRA bytes, each by one level. The largest policy-pair difference affected
82 bytes with a maximum difference of 32 levels at sample 12,004,800.
All six follow-up pairs that reused the same published TLAS matched
every byte. A follow-up located the first differing attachment in the
original diffuse guide. The reported wall and texture artifacts still
need checks during playback. [Attachment trace](../stage-repeat/README.md)

Use the verified ray, raster and spatial-closure directories from the
[parent fixture](../README.md). Run from the repository root while the
GPU is idle. The new report folder contains compact receipts. The private
instrumented checkout and build are removed after the run.

```sh
bash platform/mac-film-ray-profile/as-usage/run.sh "$RAY" "$RASTER" "$HISTORY" "$REPORT"
```
