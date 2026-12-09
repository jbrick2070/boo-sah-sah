# Authored alpha coverage in the Mac fallback renderer

The static sanctuary parts identified by the [depth attribution](../2026-12-09-microbial-parts/README.md)
contain the two authored alpha-cutout materials, slices 29 and 36. The previous
Mac fallback treated their transparent texels as solid. The player now
uses the source's 0.44 alpha threshold with repeat addressing and full
anisotropic sampling before those fragments can write color, distance or
depth. The ordinary, depth-aware and split-light fallback shaders share
the same coverage check. Opaque materials and all mesh triangles remain
available.

The matched 2560 × 1440 captures used the same live camera and prefetched
ray snapshot. The private control disabled only the fallback alpha test and
reproduced the previous solid silhouettes. Enabling the authored mask
restored the expected edges of the foreground foliage in the
[2:34 comparison](154s-masked.jpg). The [solid control](154s-solid.jpg) has
opaque regions between some of the leaves. These JPEGs are viewing copies,
and the [GPU receipts](1440p.json) preserve hashes of the original BGRA
and D32 buffers.

| Film time | Pixels whose depth changed | Source ray pixels gained |
| --- | ---: | ---: |
| 1:45 | 1,484 | 1,048 |
| 2:34 | 125,946 | 58,043 |
| 2:55 | 74,265 | 42,118 |
| 3:17 | 1,256 | 744 |
| 4:10 | 0 | 0 |

No prior ray coverage was lost and no changed depth moved closer in these
five samples. Returning to the authored mask reproduced the exact color,
depth and ray coverage. The focused GPU test checked alpha samples on
either side of the threshold, both material slices, the opaque control
and the write behavior of all three fallback fragment programs.

This fixes one source of incorrect foreground occlusion on the Mac.
The large wall transitions and temporal flickering still need a separate
on-screen playback check.
