# Certified Taipei duplicate in the shared renderer

The shared graph now compares the ordered source and fallback vertex streams
once, when constructing an original-ray renderer. It keeps the certified
mesh and submesh identity, so playback makes no per-frame geometry copy.
When a validated live scene and exact ray preparation are available, the
fallback omits only Taipei part 7 material 1. The source must encode exactly
one matching draw with the original indexed range and placement transform.
A missing or mismatched draw restores a complete fallback frame. Source
raster-only configurations keep their existing depth selection.

The M6 headless integration uses the production certificate, route and
rollback code. The recorded frames include a repeated shot after seeking
away and back.

| Film time and order | Additional source ray pixels at 360p | Additional source ray pixels at 1440p |
| --- | ---: | ---: |
| 2:34, first visit | 456 | 600 |
| 4:10 | 0 | 0 |
| 1:45 | 10 | 195 |
| 2:55 | 0 | 0 |
| 2:34, after seeking back | 101 | 2,214 |

Every newly shaded ray pixel coincided with a changed depth. The test lost
no previously shaded ray pixels. At both resolutions, a deliberately
corrupted construction certificate preserved the original color, depth and
ray coverage. A forced source-draw failure restored the exact independent
fallback color and depth on all active samples. The inactive 4:10 frame
matched its original color, depth and ray coverage. The
[360p](360p.json) and [1440p](1440p.json) records retain the exact comparison
hashes. The non-ray integration suite also passed with the source shader
and validated live camera.

These offscreen tests cover one confirmed duplicate. Other reported
occlusion artifacts and strict on-screen playback remain open.

The [1440p retest after cutout restoration](1440p-after-cutouts.json) also
passed. The guarded Taipei draw added 600 ray pixels at the first 2:34
sample and 2,769 after seeking back. Corrupted geometry and forced
source-draw rollback preserved the specified controls.
