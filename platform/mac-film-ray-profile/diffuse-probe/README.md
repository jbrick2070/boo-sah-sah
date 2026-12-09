# Equal-distance diffuse ray hits at 4:10

Two different material surfaces win the same nearest-hit test at identical
ray distances in the captured M6 frame. The private probe records the existing
four diffuse paths for the 11 receivers identified by the
[attachment trace](../stage-repeat/README.md). It runs at 2560 × 1440 with
the frozen live inputs for 48 kHz audio frame 12,003,200. Each receiver had
one fragment claim. For six of the 44 recorded paths, the original
intersection query returned a different user instance ID and primitive ID on
a fresh TLAS. The ray origin, direction and random seed matched, as did the
bit pattern of the reported distance and the key and continuation visibility
statuses. The selected surface materially changed the sampled radiance.
[Metal intersection query identities](https://developer.apple.com/videos/play/wwdc2021/10149/)

| Source geometry | Material slices | Affected paths | Triangle plane separation |
| --- | --- | ---: | ---: |
| Shenzhen waterfront lift rail caps, part 182 | 11 and 38 | 5 | 0 |
| Ray-only city module 5 at placement 4, part 60 | 16 and 5 | 1 | 0 |

The eight recorded world-space triangles verify that each pair lies on the
same plane. Interpolating each intersection with its returned barycentrics
reconstructed the same point to within 0.00000139 scene units. The CPU scene
inputs, ordered instances, batch lists and default TLAS descriptor digests
matched. Both final BGRA image hashes occurred in the uninstrumented stock
renders and in the recorded renders. Those two images differ by one 8-bit
level at 14 pixels. All 16 repeats of one shared publication in the four runs
matched their respective published reference, including the individual ray
records. The other stock comparison that changed 30 final pixels did not
produce the alternate traced hits in that run.

Reversing just the order of the TLAS instance descriptors kept the user IDs,
BLAS references and shader instance buffer unchanged. All eight reversed
draws matched their local reference in the two runs. This evidence isolates
competing coplanar materials for the repeated-frame reproduction. Choosing
an authored surface precedence and verifying the reported flicker during
continuous playback are separate checks.
[Equal-distance paths and triangle geometry](evidence/m6.json)
[Per-command receipts](evidence/m6-commands.jsonl)

The [isolated Metal and DXR comparison](../surface-precedence/README.md)
checks the same six rays against the captured triangle pairs on both GPUs.

Build the trace fragment from the hash-pinned `PSRay.metal` from the
[parent profile](../README.md), then run with the verified renderer inputs.
The optional environment switches draw the traced frame first and add the
reversed descriptor comparison. Every command still runs the source High
path, neural field, glass and rotor wash. The runner operates on private
sources, writes compact receipts and opens no window.

```sh
D=platform/mac-film-ray-profile/diffuse-probe
python3 "$D/build.py" "$TRANSLATION/PSRay.metal" "$SHADER"
BOO_DIFFUSE_PROBE_TRACE_FIRST=1 BOO_DIFFUSE_PROBE_REORDER=1 \
  bash "$D/run.sh" "$RAY" "$RASTER" "$HISTORY" "$SHADER/diffuse-trace.metallib" "$REPORT"
```
