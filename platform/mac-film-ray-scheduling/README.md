# Authored diffuse paths in separate Metal compute passes

This headless fixture captures each visible High-path receiver's origin,
normal, random seed and branch inputs from the source raster invocation.
It evaluates the same four paths on the same acceleration structure,
textures and scene constants. One compute pass performs all four paths on
one thread per receiver. The alternate schedule assigns one thread to each
path and combines the results in the original order. Both use the documented
[Metal compute acceleration structure bindings](https://developer.apple.com/documentation/Metal/MTLComputeCommandEncoder).

On the M6, both schedules matched the original per-receiver irradiance sum,
hit-distance sum and logical query count bit for bit at 154 and 250 seconds
at 360p and 1440p. Capture also preserved every final BGRA byte. The High
four-path marker was observed in every measured original and capture draw.
The original and capture draws reused the exact prefetched ray snapshot.

| 1440p scene | Unique receivers | Four paths per thread | One path per thread | Combine |
| --- | ---: | ---: | ---: | ---: |
| 2:34 | 2,412,977 | 96.262 ms | 130.008 ms | 1.860 ms |
| 4:10 | 2,318,541 | 58.465 ms | 74.904 ms | 9.780 ms |

The table reports the median of three instrumented GPU spans per stage
within each captured command. The capture command also rendered the full
original fragment, and the compute outputs had no effect on the film image.
These measurements locate the cost of the diffuse paths. They do not
predict a 60 fps player or establish that separating the passes will speed up
the complete graph.

The captured first receiver produced an exact comparison even where two
fragments passed depth at the same pixel. There were 689 such pixels in
the 2:34 sample and 2,150 at 4:10. A renderer using replayed paths needs
to match the actual receiving fragment as well as the pixel coordinate.
The [report](evidence/four-path-replay.json) includes the stage samples,
capture and control hashes, input provenance, and receiver counts.
The production path remains unchanged.

To rerun, prepare a verified `PSRay.metal` with the
[ray profile inputs](../mac-film-ray-profile/README.md):

```sh
D=platform/mac-film-ray-scheduling
python3 "$D/build.py" "$TRANSLATION/PSRay.metal" "$VARIANT"
bash "$D/run.sh" "$RAY" "$RASTER" "$HISTORY" "$VARIANT/capture.metallib" "$REPORT"
```

The runner builds a private mirrored graph and removes it on exit. It
records compact comparisons in the supplied new folder and uses no window.

## Using compute results in the complete graph

The optional reuse mode compiles receiver and lighting variants using Metal
[function constants](https://developer.apple.com/documentation/metal/mtlfunctionconstantvalues).
Both use the original vertex shader and equal-depth test. The receiver
pass records path inputs without writing color or depth. The compute pass
evaluates all four authored paths for a pixel with one receiver. Lighting
uses those results only when the receiver count is one and the origin,
normal, seed and branch state match bit for bit. The fragment shader
evaluates the original paths wherever that check fails.

The run warms both variants and alternates their order across four pairs
at each shot and resolution. It records every final BGRA comparison,
the reuse and fallback counts, the whole command time, and the Metal
stage timestamps. Both variants use the same scene inputs and
post-processing.

On the M6, all final BGRA bytes matched across 16 pairs with Metal API
validation enabled and another 16 with validation disabled. At 1440p
the lighting pass reused about 2.47 million receivers at 2:34 and
2.32 million at 4:10. It evaluated the original shader for 1,399 and
4,316 ambiguous fragments, respectively.

| 1440p scene | Original ray fragment | Reuse ray fragment | Receiver pass | Compute paths | Original whole graph | Reuse whole graph |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 2:34 | 156.11 ms | 100.09 ms | 17.02 ms | 64.36 ms | 185.20 ms | 201.27 ms |
| 4:10 | 109.26 ms | 64.79 ms | 12.48 ms | 41.45 ms | 134.72 ms | 139.79 ms |

The table reports medians with validation disabled. Stage intervals can
overlap. The whole command took longer at both resolutions, so the
production renderer continues to evaluate the paths in its fragment
shader. The [paired report](evidence/guarded-path-reuse.json) contains
frame hashes, fallback counts, stage timestamps and input provenance.

```sh
python3 "$D/build.py" --reuse "$TRANSLATION/PSRay.metal" "$VARIANT"
BOO_PATH_REUSE=1 bash "$D/run.sh" "$RAY" "$RASTER" "$HISTORY" "$VARIANT/capture.metallib" "$REPORT"
```
