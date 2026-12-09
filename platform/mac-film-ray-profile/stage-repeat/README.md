# First differing attachment at 4:10

A repeated-frame probe on the M6 reproduced the small output difference
at 4:10 and located its first occurrence in the **original ray pass's
diffuse guide**. This probe used three frozen live samples at native
2560 × 1440. The four-path shader and SIREN caustics ran in every captured
command. Source glass and rotor wash stayed active.

Two runs each compared a fresh default TLAS with four fresh default and
four fresh prefer-intersection draws, then compared three repeats of one
shared published TLAS. The shader libraries, geometry and live inputs
were identical for each sample. Two fresh default repeats differed in the first run and one in the second.
All 18 shared-TLAS repeats across the two runs matched every recorded
attachment byte for byte. Attachment copies run between render stages
and make these captures unsuitable for frame-time measurement.
[Readback API](https://developer.apple.com/documentation/metal/mtlblitcommandencoder)

| Audio frame | First changed attachment | Changed diffuse pixels | Changed resolved HDR pixels | Changed final color pixels |
| --- | --- | ---: | ---: | ---: |
| 12,002,400 | Ray diffuse | 14 | 151 | 29 |
| 12,003,200 | Ray diffuse | 9 | 109 | 14 |
| 12,003,200 | Ray diffuse | 11 | 140 | 30 |

All reproduced final color differences were one 8-bit level. The second
run recorded identical source Scene, ordered instance data, draw batch and
fresh TLAS descriptor digests. The original tensor, hardware depth,
opaque HDR, scene distance, ray base, normal/roughness, specular and
modulation/depth matched. All 11 affected diffuse pixels changed RGB
while their stored mean first-hit distance was identical. The
logical ray-query count was unchanged. Differences first appeared
before spatial filtering, glass, rotor wash and bloom. The large
single-pixel delta seen in the earlier BLAS policy test at 12,004,800
did not recur under either attachment capture. Per-ray hit identity,
secondary visibility and the reported presented texture flicker still
need their own checks.
[Run summary](evidence/m6.json)
[Scene and attachment receipts](evidence/m6-frames.jsonl)

Run from the repository root with the verified ray, raster and spatial
shader directories from the [original profile](../README.md). The
runner keeps attachment bytes in memory, writes only compact digests,
coordinates and differences, and removes the private build. It opens
no window.

```sh
bash platform/mac-film-ray-profile/stage-repeat/run.sh "$RAY" "$RASTER" "$HISTORY" "$REPORT"
```

The [per-ray follow-up](../diffuse-probe/README.md) captured six paths in
which two coplanar triangles at the same hit distance selected different
materials. The key and continuation visibility flags were identical in
those pairs.
